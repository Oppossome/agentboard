defmodule AgentboardWeb.NotificationsBrowserTest do
  @moduledoc """
  From the click that turns notifications on to the one on the screen, and until it goes away.
  Only the push service in between is played by the test.
  """
  use AgentboardWeb.BrowserCase
  alias Agentboard.{Meetings, Notifications}
  alias AgentboardWeb.{Browser, PushService}

  @shown "navigator.serviceWorker.getRegistration().then(r => r.getNotifications()).then(all => all.map(n => n.title + '|' + n.data.path).join())"

  setup %{browser: browser, server: port} do
    [sam, dana] = [person(name: "sam"), person(name: "dana")]
    space = space(dana, :private, [sam])
    page = logged_in(browser, port, sam)
    origin = "http://localhost:#{port}"
    Browser.allow_notifications(page, origin)
    {said, secrets} = PushService.browser()
    go(page, port, "/notifications")
    Browser.wait(page, "document.querySelector('#this-browser:not([disabled])')")

    Browser.eval(page, """
    window.mine = null
    PushManager.prototype.getSubscription = async () => window.mine
    PushManager.prototype.subscribe = async ({applicationServerKey: key}) => window.mine = {
      key,
      unsubscribe: async () => window.mine = null,
      toJSON: () => ({endpoint: "#{said["endpoint"]}", keys: {p256dh: "#{said["p256dh"]}", auth: "#{said["auth"]}"}})
    }
    document.querySelector("#this-browser").click()
    """)

    Browser.wait(page, "document.querySelector('#this-browser[data-on=true]')")

    %{
      page: page,
      origin: origin,
      port: port,
      sam: sam,
      dana: dana,
      space: space,
      secrets: secrets
    }
  end

  defp meet(c, title) do
    attrs = %{"title" => title, "items" => ["Which?"], "members" => [c.sam.id]}
    {:ok, meeting} = Meetings.call(scope(c.dana), c.space.id, attrs)
    meeting
  end

  # A real one comes seconds later. Until the open page knows about it too, it would take it away.
  defp wait_for_page(c),
    do: Browser.wait(c.page, "document.getElementById('still').dataset.still")

  # What the server sends now, brought to the browser.
  defp arrive(c) do
    PushService.answer(201)
    in_a_minute = DateTime.add(DateTime.utc_now(), 60)
    Oban.drain_queue(queue: :push, with_scheduled: in_a_minute, with_recursion: true)
    assert_received {:sent, _, body}
    Browser.push(c.page, c.origin, PushService.decrypt(body, c.secrets))
  end

  defp wait_for(c, shown), do: Browser.wait(c.page, "#{@shown}.then(all => all === '#{shown}')")

  test "shows what needs someone, and takes it away once it doesn't", c do
    {:ok, %{key: key}} = Notifications.get(scope(c.sam))

    assert Browser.eval(c.page, "btoa(String.fromCharCode(...window.mine.key))") ==
             key |> Base.url_decode64!(padding: false) |> Base.encode64()

    colors = meet(c, "Colors")
    wait_for_page(c)
    arrive(c)
    first = "Something needs you|#{AgentboardWeb.MeetingParts.meeting_path(colors)}"
    wait_for(c, first)

    # Answered on another device, and this page is still open.
    {:ok, _} = Meetings.answer(scope(c.sam), colors.id, :minutes)
    wait_for(c, "")

    # And nothing stays when someone logs out.
    meet(c, "Shapes")
    wait_for_page(c)
    arrive(c)
    Browser.wait(c.page, "#{@shown}.then(all => all !== '')")
    go(c.page, c.port, "/account")
    Browser.eval(c.page, "document.querySelector('#log-out').click()")
    Browser.wait(c.page, "document.querySelector('#login-form')")
    wait_for(c, "")
    assert {:ok, %{browsers: []}} = Notifications.get(scope(c.sam))
  end

  test "a new one takes away what was answered while no page was open", c do
    colors = meet(c, "Colors")
    arrive(c)
    Browser.wait(c.page, "#{@shown}.then(all => all !== '')")
    # A page of the same address, but without any of agentboard on it.
    Browser.visit(c.page, c.origin <> "/robots.txt")
    Browser.wait(c.page, "location.pathname === '/robots.txt'")
    {:ok, _} = Meetings.answer(scope(c.sam), colors.id, :minutes)
    shapes = meet(c, "Shapes")
    arrive(c)
    wait_for(c, "Something needs you|#{AgentboardWeb.MeetingParts.meeting_path(shapes)}")
  end

  test "one that arrives late takes nothing newer away", c do
    message = fn at, tag ->
      Jason.encode!(%{title: tag, body: "", path: "/", tags: [tag], still: [tag], at: at})
    end

    Browser.visit(c.page, c.origin <> "/robots.txt")
    Browser.wait(c.page, "location.pathname === '/robots.txt'")
    Browser.push(c.page, c.origin, message.(2, "new"))
    Browser.wait(c.page, "#{@shown}.then(all => all === 'new|/')")
    Browser.push(c.page, c.origin, message.(1, "old"))
    Browser.wait(c.page, "#{@shown}.then(all => all === 'new|/,old|/')")
    Browser.push(c.page, c.origin, message.(3, "newest"))
    Browser.wait(c.page, "#{@shown}.then(all => all === 'newest|/')")
  end

  test "is turned off again in the browser as well", c do
    Browser.eval(c.page, "document.querySelector('#this-browser').click()")
    Browser.wait(c.page, "document.querySelector('#this-browser[data-on=false]')")
    Browser.wait(c.page, "window.mine === null")
    assert {:ok, %{browsers: []}} = Notifications.get(scope(c.sam))
  end
end
