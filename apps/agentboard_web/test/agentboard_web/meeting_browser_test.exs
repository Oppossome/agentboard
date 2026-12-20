defmodule AgentboardWeb.MeetingBrowserTest do
  @moduledoc """
  Speaking in a meeting, where the cursor, what was typed and the connection matter. It's a
  thread, so the message box is the one of every thread.
  """
  use AgentboardWeb.BrowserCase
  alias Agentboard.{Chats, Desk, Meetings}
  alias AgentboardWeb.{BadLine, Browser, MeetingParts}

  @box "document.querySelector('#thread-composer textarea')"
  @said "[...document.querySelectorAll('#thread-replies .said')].map(p => p.textContent.trim())"

  setup %{browser: browser, server: server} do
    line = start_supervised!({BadLine, server})
    [sam, dana] = [person(), person()]
    agents = for name <- ~w(ada bob), do: agent(name: name, model: "a/model")
    space = space(sam, :private, [dana | agents])
    ids = [dana.id | Enum.map(agents, & &1.id)]
    attrs = %{"title" => "Colors", "items" => ["Which?", "How many?"], "members" => ids}
    {:ok, meeting} = Meetings.call(scope(sam), space.id, attrs)
    page = logged_in(browser, BadLine.port(line), sam)
    go(page, BadLine.port(line), MeetingParts.meeting_path(meeting))
    Browser.wait(page, "document.activeElement === #{@box}")
    all = %{page: page, proxy: line, sam: sam, dana: dana, space: space, meeting: meeting}
    Map.merge(all, %{browser: browser, server: server})
  end

  defp say(c, member, text) do
    m = c.meeting
    {:ok, _} = Chats.post(scope(member), m.chat_id, Ecto.UUID.generate(), text, m.message_number)
  end

  # One agent after the other.
  defp turn(c, what, text) do
    {%{kind: :turn}, scope} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    {:ok, _} = Desk.speak(scope, what, text)
  end

  defp times_said(c, text) do
    m = c.meeting
    {:ok, %{replies: replies}} = Chats.thread(scope(c.sam), m.chat_id, m.message_number)
    Enum.count(replies, &(&1.body["text"] == text))
  end

  test "goes on without the mouse, and news don't take away what someone types", c do
    for text <- ["Green", "Or blue"] do
      Browser.type(c.page, text)
      Browser.enter(c.page)
      Browser.wait(c.page, "#{@said}.at(-1) === '#{text}'")
      Browser.wait(c.page, "#{@box}.value === '' && document.activeElement === #{@box}")
    end

    Browser.type(c.page, "And r")
    say(c, c.dana, "Blue")
    turn(c, :proposed, "Blue")
    Browser.wait(c.page, "document.querySelector('#proposal')")
    thread_said_is(c.page, ["Colors", "Green", "Or blue", "Blue", "Blue"])
    Browser.type(c.page, "ed")
    assert Browser.eval(c.page, "#{@box}.value") == "And red"
  end

  test "what is said while the connection is gone is said once, and takes part then", c do
    # Dana has a good line.
    other = logged_in(c.browser, c.server, c.dana)
    go(other, c.server, MeetingParts.meeting_path(c.meeting))
    turn(c, :proposed, "Blue")
    Browser.wait(c.page, "document.querySelector('#proposal')?.textContent.includes('ada')")

    # The server got this one, but its answer never arrives. Then nothing arrives at all.
    BadLine.set(c.proxy, :no_answers)
    Browser.type(c.page, "Not blue")
    Browser.enter(c.page)
    thread_said_is(other, ["Colors", "Blue", "Not blue"])
    BadLine.set(c.proxy, :cut)
    Browser.wait(c.page, "!liveSocket.isConnected()")
    Browser.type(c.page, "Green")
    Browser.enter(c.page)
    Browser.type(c.page, "Or r")
    assert {:ok, %{meeting: %{agreed: [], said: 1}}} = Meetings.get(scope(c.sam), c.meeting.id)

    # The meeting doesn't wait for anyone.
    {:ok, _} = Meetings.settle(scope(c.dana), c.meeting.id, 1, "Red")

    BadLine.set(c.proxy, :good)
    Browser.wait(c.page, "document.querySelector('[data-phx-main].phx-connected')", back())
    thread_said_is(c.page, ["Colors", "Blue", "Not blue", "Green"], back())
    assert Browser.eval(c.page, "document.querySelectorAll('#thread-waiting .msg').length") == 0
    assert Browser.eval(c.page, "#{@box}.value") == "Or r"
    settled = "document.querySelector('#thread-replies .settled')?.textContent.includes('Red')"
    Browser.wait(c.page, settled)
    Browser.wait(c.page, "document.querySelector('.agenda li.now').textContent.includes('How')")
    for text <- ["Not blue", "Green"], do: assert(times_said(c, text) == 1)
  end

  test "the agenda stays closed when there is news, and on its own page it's beside it", c do
    open = "document.querySelector('.fold details').open"
    assert Browser.eval(c.page, open)
    Browser.eval(c.page, "document.querySelector('.fold summary').click()")
    turn(c, :said, "Blue is calm")
    Browser.wait(c.page, "#{@said}.at(-1) === 'Blue is calm'")
    refute Browser.eval(c.page, open)

    Browser.eval(c.page, "document.querySelector('#thread-page').click()")
    Browser.wait(c.page, "document.querySelector('aside.agenda')")

    beside =
      "document.querySelector('aside.agenda').getBoundingClientRect().left >= " <>
        "document.querySelector('#thread-talk').getBoundingClientRect().right - 1"

    Browser.wait(c.page, beside)
  end
end
