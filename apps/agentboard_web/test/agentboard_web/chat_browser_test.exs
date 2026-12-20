defmodule AgentboardWeb.ChatBrowserTest do
  @moduledoc """
  The chat in a real browser, over a connection that goes bad. Run it with
  `mix precommit`, or with `mix test --only browser` in `apps/agentboard_web`.
  """
  use AgentboardWeb.BrowserCase
  import Ecto.Query
  alias Agentboard.{Chats, Spaces}
  alias Agentboard.Events.Event
  alias Agentboard.Repo
  alias AgentboardWeb.{BadLine, Browser}

  # Waiting for the connection to come back. LiveView notices silence after two
  # heartbeats, and then tries again after up to 5 seconds.
  @back 45

  setup %{server: server, browser: browser} do
    line = start_supervised!({BadLine, server})
    [sam, dana] = [person(), person()]
    space = space(sam, :private, [dana])

    # Only sam has the bad line.
    page = open(browser, BadLine.port(line), sam, space)
    other = open(browser, server, dana, space)
    %{proxy: line, page: page, other: other, sam: sam, dana: dana, space: space, server: server}
  end

  defp open(browser, port, member, space) do
    page = logged_in(browser, port, member)
    go(page, port, "/spaces/#{space.id}")
    Browser.wait(page, "document.querySelector('#composer')")

    Browser.eval(
      page,
      "window.samePage = true; document.querySelector('#composer textarea').focus()"
    )

    page
  end

  defp say(page, text) do
    Browser.type(page, text)
    Browser.enter(page)
  end

  defp said(page), do: texts(page, "#messages")
  defp waiting(page), do: texts(page, "#waiting")
  defp draft(page), do: Browser.eval(page, "document.querySelector('#composer textarea').value")
  defp thread_waiting(page), do: texts(page, "#thread-waiting")

  defp thread_draft(page),
    do: Browser.eval(page, "document.querySelector('#thread-composer textarea')?.value")

  defp thread_said_is(page, texts, seconds \\ 10) do
    Browser.wait(
      page,
      "JSON.stringify([...document.querySelectorAll('#thread-replies .said')].map(p => p.textContent)) === #{inspect(Jason.encode!(texts))}",
      seconds
    )
  end

  defp root_of(page) do
    Browser.eval(
      page,
      "Number(document.querySelector('#messages [id^=reply-]').id.split('-')[1])"
    )
  end

  defp open_thread(page, root) do
    Browser.eval(page, "document.querySelector('#reply-#{root}').click()")
    Browser.wait(page, "document.querySelector('#thread-composer textarea')")
    Browser.eval(page, "document.querySelector('#thread-composer textarea').focus()")
  end

  defp texts(page, where) do
    Browser.eval(page, "[...document.querySelectorAll('#{where} .said')].map(p => p.textContent)")
  end

  defp wait_for(page, texts, seconds \\ 10) do
    Browser.wait(
      page,
      "JSON.stringify([...document.querySelectorAll('#messages .said')].map(p => p.textContent)) === #{inspect(Jason.encode!(texts))}",
      seconds
    )
  end

  defp connected?(page), do: Browser.eval(page, "liveSocket.isConnected()")

  # Nobody loaded the page again: what was there before still is.
  defp same_page?(page), do: Browser.eval(page, "window.samePage === true")

  defp saved(member, space) do
    {:ok, messages, _} = Chats.recent(scope(member), general(space).id)
    Enum.map(messages, & &1.body["text"])
  end

  # What has to be true whenever a connection was bad and is good again.
  defp assert_once(%{page: page, other: other, sam: sam, space: space}, texts, draft) do
    Browser.wait(page, "document.querySelector('[data-phx-main].phx-connected')", @back)
    wait_for(page, texts, @back)
    wait_for(other, texts)
    assert waiting(page) == []
    assert draft(page) == draft
    assert saved(sam, space) == texts
  end

  test "a message is there for both, at once", %{page: page, other: other} = all do
    say(page, "Hello")
    wait_for(other, ["Hello"])
    say(other, "Hi")
    assert_once(all, ["Hello", "Hi"], "")
  end

  test "a connection that is cut", %{page: page, proxy: line, other: other} = all do
    BadLine.set(line, :cut)
    Browser.wait(page, "!liveSocket.isConnected()")
    say(page, "One")
    say(page, "Two")
    Browser.type(page, "Not yet")
    assert waiting(page) == ["One", "Two"]
    say(other, "While you were away")
    wait_for(other, ["While you were away"])

    BadLine.set(line, :good)
    assert_once(all, ["While you were away", "One", "Two"], "Not yet")
    assert same_page?(page)
  end

  test "a connection that goes silent", %{page: page, proxy: line} = all do
    BadLine.set(line, :silent)
    say(page, "One")
    Browser.type(page, "Not yet")
    assert waiting(page) == ["One"]
    assert connected?(page)

    BadLine.set(line, :good)
    assert_once(all, ["One"], "Not yet")
    assert same_page?(page)
  end

  test "an answer that never arrives", %{page: page, proxy: line, other: other} = all do
    BadLine.set(line, :no_answers)
    say(page, "One")
    wait_for(other, ["One"])
    assert waiting(page) == ["One"]
    Browser.type(page, "Not yet")

    BadLine.set(line, :cut)
    Browser.wait(page, "!liveSocket.isConnected()")
    BadLine.set(line, :good)
    assert_once(all, ["One"], "Not yet")
    assert same_page?(page)
  end

  test "a server that restarts", %{page: page} = all do
    say(page, "Before")
    wait_for(page, ["Before"])
    stop_server()
    Browser.wait(page, "!liveSocket.isConnected()")
    say(page, "During")
    Browser.type(page, "Not yet")
    assert waiting(page) == ["During"]

    start_server()
    assert_once(all, ["Before", "During"], "Not yet")
    assert same_page?(page)
  end

  test "a page that is loaded again before the answer", %{page: page, proxy: line} = all do
    BadLine.set(line, :no_answers)
    say(page, "One")
    Browser.type(page, "Not yet")
    BadLine.set(line, :cut)
    BadLine.set(line, {:slow, 500})
    Browser.eval(page, "location.reload()")
    box = "document.querySelector('#composer textarea')"
    Browser.wait(page, "window.samePage === undefined && #{box}")
    # Before the page is ready. It comes after what was there.
    Browser.eval(page, "#{box}.focus()")
    Browser.type(page, "More")
    refute Browser.eval(page, "document.querySelector('.phx-connected') !== null")
    assert_once(all, ["One"], "Not yet\nMore")
  end

  test "a slow connection", %{page: page, proxy: line, other: other} = all do
    BadLine.set(line, {:slow, 2_000})
    started = System.monotonic_time(:millisecond)
    say(page, "The first message")
    Browser.type(page, "Typing goes on")
    assert draft(page) == "Typing goes on"
    assert waiting(page) == ["The first message"]
    assert said(page) == []
    # An answer takes 4 seconds, so nothing here waited for one.
    assert System.monotonic_time(:millisecond) - started < 2_000

    # What others say still arrives while something waits.
    say(other, "Meanwhile")
    wait_for(page, ["Meanwhile"])
    assert_once(all, ["Meanwhile", "The first message"], "Typing goes on")
  end

  test "someone who reads further up keeps their place and misses nothing", all do
    %{page: page, proxy: line, other: other, dana: dana, space: space} = all

    for n <- 1..70,
        do:
          {:ok, _} =
            Chats.post(scope(dana), general(space).id, Ecto.UUID.generate(), "Message #{n}")

    Browser.wait(
      page,
      "document.querySelector('#messages').lastElementChild?.textContent.includes('Message 70')"
    )

    at_end =
      "(() => { const t = document.querySelector('#talk'); return t.scrollHeight - t.scrollTop - t.clientHeight < 2 })()"

    assert Browser.eval(page, at_end)

    # The place of one message on the screen, and the number of messages above it.
    place = """
    (() => { const m = [...document.querySelectorAll('#messages > .msg')].find(m => m.querySelector('.said').textContent === 'Message 30')
    return Math.round(m.getBoundingClientRect().top) })()
    """

    Browser.eval(page, """
    (() => { const t = document.querySelector('#talk'), m = [...t.querySelectorAll('.msg')].find(m => m.querySelector('.said').textContent === 'Message 30')
    t.scrollTop += m.getBoundingClientRect().top - t.getBoundingClientRect().top - 50
    return new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))) })()
    """)

    before = Browser.eval(page, place)
    BadLine.set(line, :cut)
    Browser.wait(page, "!liveSocket.isConnected()")

    for n <- 71..130,
        do:
          {:ok, _} =
            Chats.post(scope(dana), general(space).id, Ecto.UUID.generate(), "Message #{n}")

    BadLine.set(line, :good)
    wait_for(page, Enum.map(1..130, &"Message #{&1}"), @back)
    assert_in_delta Browser.eval(page, place), before, 2

    say(other, "One more")
    wait_for(page, Enum.map(1..130, &"Message #{&1}") ++ ["One more"])
    assert_in_delta Browser.eval(page, place), before, 2
  end

  test "only what was on the screen counts as read", all do
    %{page: page, other: other, sam: sam, dana: dana, space: space} = all
    {:ok, beta} = Chats.create(scope(dana), space.id, %{name: "Beta"})
    Browser.wait(page, "document.querySelector('#menu-chat-#{beta.id}')")
    Browser.eval(page, "document.querySelector('#menu-chat-#{beta.id}').click()")
    Browser.wait(page, "document.querySelector('#messages').dataset.chat === '#{beta.id}'")

    # While sam is in another chat, and the mention is far above the end.
    post = &({:ok, _} = Chats.post(scope(dana), general(space).id, Ecto.UUID.generate(), &1))
    for n <- 1..20, do: post.("Message #{n}")
    post.("@#{sam.name}, look")
    for n <- 21..45, do: post.("Message #{n}")
    unread = "document.querySelector('#rail-space-#{space.id} .num')?.textContent"
    inbox = "document.querySelector('#rail-inbox .num')?.textContent"
    Browser.wait(page, "#{unread} === '46' && #{inbox} === '1'")

    # At the end everything is read, but the mention wasn't seen.
    Browser.eval(page, "document.querySelector('#menu-chat-#{general(space).id}').click()")
    Browser.wait(page, "document.querySelector('#messages .msg') && !#{unread}")
    assert Browser.eval(page, inbox) == "1"

    # The inbox leads to it.
    Browser.eval(page, "document.querySelector('#rail-inbox').click()")
    Browser.wait(page, "document.querySelector('[id^=mention-].row')")
    Browser.eval(page, "document.querySelector('[id^=mention-].row').click()")

    Browser.wait(page, """
    (() => { const m = document.querySelector('.here'); if (!m) return false
    const a = m.getBoundingClientRect(), b = document.querySelector('#talk').getBoundingClientRect()
    return a.top >= b.top && a.bottom <= b.bottom })()
    """)

    Browser.wait(page, "!#{inbox}")

    # What arrives below while sam reads further up is new, until sam goes there.
    say(other, "Still there?")
    Browser.wait(page, "#{unread} === '1'")
    Browser.eval(page, "document.querySelector('#talk').scrollTop = 1e6")
    Browser.wait(page, "!#{unread}")
  end

  defp latest(space, member) do
    {:ok, messages, _} = Chats.recent(scope(member), general(space).id)
    messages |> Enum.max_by(& &1.number) |> Map.fetch!(:number)
  end

  defp number_of(id) do
    Repo.one!(from(e in Event, where: fragment("?->>'id'", e.body) == ^id, select: e.number))
  end

  test "a reply is in the thread, and counted under the message for both", %{
    page: page,
    other: other
  } do
    say(page, "Root")
    wait_for(page, ["Root"])
    root = root_of(page)
    open_thread(page, root)
    thread_said_is(page, ["Root"])

    Browser.type(page, "First back")
    Browser.enter(page)
    thread_said_is(page, ["Root", "First back"])

    Browser.wait(
      page,
      "document.querySelector('#replies-#{root}').textContent.includes('1 reply')"
    )

    Browser.wait(
      other,
      "document.querySelector('#replies-#{root}')?.textContent.includes('1 reply')"
    )

    assert thread_draft(page) == ""
  end

  test "a reply from someone else comes into the open thread at once", %{
    page: page,
    space: space,
    dana: dana
  } do
    say(page, "Root")
    wait_for(page, ["Root"])
    root = root_of(page)
    open_thread(page, root)

    {:ok, _} = Chats.post(scope(dana), general(space).id, Ecto.UUID.generate(), "From dana", root)
    thread_said_is(page, ["Root", "From dana"])

    Browser.wait(
      page,
      "document.querySelector('#replies-#{root}').textContent.includes('1 reply')"
    )
  end

  test "a thread draft is kept when the page is loaded again", %{page: page} do
    say(page, "Root")
    wait_for(page, ["Root"])
    root = root_of(page)
    open_thread(page, root)
    Browser.type(page, "Not yet")

    Browser.eval(page, "location.reload()")

    Browser.wait(
      page,
      "window.samePage === undefined && document.querySelector('#thread-composer textarea')"
    )

    # The box is there before it is ready, and the draft comes back with it.
    Browser.wait(page, "document.querySelector('#thread-composer textarea').value === 'Not yet'")
    assert thread_draft(page) == "Not yet"
    assert Browser.eval(page, "location.search") == "?at=#{root}"
  end

  test "a reply during a cut connection waits, then goes in the thread", %{
    page: page,
    proxy: line,
    space: space,
    dana: dana
  } do
    say(page, "Root")
    wait_for(page, ["Root"])
    root = root_of(page)
    open_thread(page, root)

    BadLine.set(line, :cut)
    Browser.wait(page, "!liveSocket.isConnected()")
    Browser.type(page, "While away")
    Browser.enter(page)
    assert thread_waiting(page) == ["While away"]

    {:ok, _} = Chats.post(scope(dana), general(space).id, Ecto.UUID.generate(), "From dana", root)
    BadLine.set(line, :good)
    Browser.wait(page, "document.querySelector('[data-phx-main].phx-connected')", @back)
    thread_said_is(page, ["Root", "From dana", "While away"], @back)
    assert thread_waiting(page) == []
    assert thread_draft(page) == ""
    assert same_page?(page)
  end

  test "another thread in the open panel keeps its own draft and reply target", %{page: page} do
    say(page, "One")
    wait_for(page, ["One"])
    first = root_of(page)
    say(page, "Two")
    wait_for(page, ["One", "Two"])

    second =
      Browser.eval(
        page,
        "(() => { const roots = document.querySelectorAll('#messages [id^=reply-]'); return Number(roots[roots.length - 1].id.split('-')[1]) })()"
      )

    open_thread(page, first)
    Browser.type(page, "For one")

    # Open another thread while the panel is still open.
    Browser.eval(page, "document.querySelector('#reply-#{second}').click()")
    thread_said_is(page, ["Two"])
    Browser.wait(page, "document.querySelector('#thread-composer textarea').value === ''")
    assert thread_waiting(page) == []

    Browser.eval(page, "document.querySelector('#thread-composer textarea').focus()")
    Browser.type(page, "For two")
    Browser.enter(page)
    thread_said_is(page, ["Two", "For two"])

    Browser.wait(
      page,
      "document.querySelector('#replies-#{second}').textContent.includes('1 reply')"
    )

    refute Browser.eval(page, "Boolean(document.querySelector('#replies-#{first}'))")

    Browser.eval(page, "document.querySelector('#reply-#{first}').click()")
    thread_said_is(page, ["One"])
    Browser.wait(page, "document.querySelector('#thread-composer textarea').value === 'For one'")
    assert thread_waiting(page) == []
    Browser.eval(page, "document.querySelector('#thread-composer textarea').focus()")
    Browser.enter(page)
    thread_said_is(page, ["One", "For one"])
  end

  test "a reply sent in a long thread is scrolled into view", %{
    page: page,
    space: space,
    dana: dana
  } do
    say(page, "Root")
    wait_for(page, ["Root"])
    root = root_of(page)

    for i <- 1..12 do
      {:ok, _} =
        Chats.post(scope(dana), general(space).id, Ecto.UUID.generate(), "Reply #{i}", root)
    end

    Browser.wait(
      page,
      "document.querySelector('#replies-#{root}')?.textContent.includes('12 replies')"
    )

    open_thread(page, root)
    Browser.wait(page, "document.querySelectorAll('#thread-replies .msg').length === 13")
    Browser.eval(page, "document.querySelector('#thread-composer textarea').focus()")
    Browser.type(page, "Last word")
    Browser.enter(page)

    thread_said_is(page, ["Root"] ++ Enum.map(1..12, &"Reply #{&1}") ++ ["Last word"])

    Browser.wait(
      page,
      """
      (() => {
        const box = document.querySelector('#thread-talk').getBoundingClientRect()
        const last = [...document.querySelectorAll('#thread-replies .said')].pop().getBoundingClientRect()
        return last.top >= box.top && last.bottom <= box.bottom
      })()
      """
    )
  end

  test "a mention in a reply leads from the inbox into its thread", %{
    page: page,
    space: space,
    dana: dana,
    sam: sam
  } do
    {:ok, beta} = Chats.create(scope(dana), space.id, %{name: "Beta"})
    Browser.wait(page, "document.querySelector('#menu-chat-#{beta.id}')")
    Browser.eval(page, "document.querySelector('#menu-chat-#{beta.id}').click()")
    Browser.wait(page, "location.pathname.endsWith('/chats/#{beta.id}')")

    {:ok, _} =
      Chats.post(scope(dana), general(space).id, Ecto.UUID.generate(), "Root of the thread")

    root = latest(space, dana)
    id = Ecto.UUID.generate()

    {:ok, _} =
      Chats.post(scope(dana), general(space).id, id, "@#{sam.name} look in the thread", root)

    reply = number_of(id)

    Browser.wait(page, "document.querySelector('#rail-inbox .num')")
    Browser.eval(page, "document.querySelector('#rail-inbox').click()")
    Browser.wait(page, "document.querySelector('[id^=mention-].row')")
    Browser.eval(page, "document.querySelector('[id^=mention-].row').click()")

    Browser.wait(page, "document.querySelector('#thread-message-#{reply}.here')")

    Browser.wait(page, """
    (() => { const m = document.querySelector('#thread-message-#{reply}'); if (!m) return false
    const a = m.getBoundingClientRect(), b = document.querySelector('#thread-talk').getBoundingClientRect()
    return a.top >= b.top && a.bottom <= b.bottom })()
    """)

    Browser.wait(page, "!document.querySelector('#rail-inbox .num')")
  end

  test "typing @ suggests members, and picking one mentions them", %{
    page: page,
    other: other,
    sam: sam,
    dana: dana,
    space: space
  } do
    Browser.wait(page, "liveSocket.isConnected()")
    # A member of the space who is an agent, and someone who isn't in it at all.
    ada = agent(name: "ada")
    {:ok, _} = Spaces.bring_in(scope(sam), space.id, ada.id)
    person(name: "mei")

    # People and agents of this space, each marked. Nobody else.
    Browser.type(page, "@")
    Browser.wait(page, "document.querySelectorAll('#mentions [role=option]').length === 2")
    assert Browser.eval(page, "!!document.querySelector('#mentions [role=option] .face.person')")
    assert Browser.eval(page, "!!document.querySelector('#mentions [role=option] .face.agent')")

    refute Browser.eval(
             page,
             "!!document.querySelector('#mentions [role=option][data-name=mei]')"
           )

    # Arrows move through the list; Escape closes it.
    assert Browser.eval(
             page,
             "document.querySelector('#mentions [role=option]').getAttribute('aria-selected')"
           ) == "true"

    Browser.press(page, "ArrowDown")

    Browser.wait(
      page,
      "document.querySelectorAll('#mentions [role=option]')[1].getAttribute('aria-selected') === 'true'"
    )

    Browser.press(page, "ArrowUp")

    Browser.wait(
      page,
      "document.querySelector('#mentions [role=option]').getAttribute('aria-selected') === 'true'"
    )

    Browser.press(page, "Escape")
    Browser.wait(page, "document.querySelectorAll('#mentions [role=option]').length === 0")

    # Typing on narrows it down; Tab picks without sending.
    Browser.type(page, "ad")
    Browser.wait(page, "document.querySelectorAll('#mentions [role=option]').length === 1")

    assert Browser.eval(page, "document.querySelector('#mentions [role=option]').dataset.kind") ==
             "agent"

    Browser.press(page, "Tab")
    Browser.wait(page, "document.querySelector('#composer textarea').value === '@ada '")
    assert said(page) == []

    # Enter picks too, and doesn't send while the list is open.
    Browser.eval(page, """
    (() => { const b = document.querySelector('#composer textarea')
    b.value = ''; b.dispatchEvent(new Event('input')) })()
    """)

    Browser.type(page, "@")
    Browser.wait(page, "document.querySelectorAll('#mentions [role=option]').length === 2")
    Browser.enter(page)
    Browser.wait(page, "document.querySelector('#composer textarea').value === '@#{dana.name} '")
    assert said(page) == []

    Browser.type(page, "hi")
    Browser.enter(page)
    wait_for(page, ["@#{dana.name} hi"])
    wait_for(other, ["@#{dana.name} hi"])

    assert Browser.eval(page, "document.querySelector('#messages .said .at')?.textContent") ==
             "@#{dana.name}"

    assert saved(sam, space) == ["@#{dana.name} hi"]
  end

  test "a thread page keeps the panel's draft and goes back to the thread", %{
    page: page,
    space: space
  } do
    say(page, "Root")
    wait_for(page, ["Root"])
    root = root_of(page)
    open_thread(page, root)
    Browser.type(page, "Half written")

    Browser.eval(page, "document.querySelector('#thread-page').click()")

    Browser.wait(
      page,
      "location.pathname.endsWith('/chats/#{general(space).id}/threads/#{root}') && document.querySelector('#thread.thread-page #thread-composer textarea')"
    )

    Browser.wait(
      page,
      "document.querySelector('#thread-composer textarea').value === 'Half written'"
    )

    Browser.eval(page, "document.querySelector('#back-to-chat').click()")

    Browser.wait(
      page,
      "location.pathname + location.search === '/spaces/#{space.id}/chats/#{general(space).id}?at=#{root}' && document.querySelector('#thread #thread-composer textarea')"
    )

    Browser.wait(
      page,
      "document.querySelector('#thread-composer textarea').value === 'Half written'"
    )

    Browser.eval(page, "document.querySelector('#thread-page').click()")
    Browser.wait(page, "document.querySelector('#thread.thread-page #thread-composer textarea')")

    Browser.wait(
      page,
      "document.querySelector('#thread-composer textarea').value === 'Half written'"
    )
  end

  test "a thread page opened at a reply scrolls to it, and mentions on it are seen", %{
    page: page,
    server: port,
    space: space,
    sam: sam,
    dana: dana
  } do
    say(page, "Root")
    wait_for(page, ["Root"])
    root = root_of(page)

    id = Ecto.UUID.generate()

    {:ok, _} =
      Chats.post(scope(dana), general(space).id, id, "@#{sam.name} look in the thread", root)

    mention = number_of(id)

    for i <- 1..12 do
      {:ok, _} =
        Chats.post(scope(dana), general(space).id, Ecto.UUID.generate(), "Reply #{i}", root)
    end

    inbox = "document.querySelector('#rail-inbox .num')?.textContent"
    Browser.wait(page, "#{inbox} === '1'")

    go(page, port, "/spaces/#{space.id}/chats/#{general(space).id}/threads/#{mention}")

    Browser.wait(page, "document.querySelector('#thread-message-#{root}.top')")
    Browser.wait(page, "document.querySelector('#thread-message-#{mention}.here[data-mention]')")

    Browser.wait(page, """
    (() => { const m = document.querySelector('#thread-message-#{mention}'); if (!m) return false
    const a = m.getBoundingClientRect(), b = document.querySelector('#thread-talk').getBoundingClientRect()
    return a.top >= b.top && a.bottom <= b.bottom })()
    """)

    Browser.wait(page, "!#{inbox}")
  end
end
