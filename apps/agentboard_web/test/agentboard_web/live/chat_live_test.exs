defmodule AgentboardWeb.ChatLiveTest do
  @moduledoc "What the server does. `AgentboardWeb.ChatBrowserTest` covers the message box."
  use AgentboardWeb.ConnCase
  import Ecto.Query
  import Phoenix.LiveViewTest
  alias Agentboard.Events.Event
  alias Agentboard.{Chats, Repo, Spaces}

  defp say(member, space, text) do
    id = Ecto.UUID.generate()
    {:ok, _} = Chats.post(scope(member), general(space).id, id, text)
    Repo.one!(from(e in Event, where: fragment("?->>'id'", e.body) == ^id, select: e.number))
  end

  defp reply(member, space, text, top) do
    id = Ecto.UUID.generate()
    {:ok, _} = Chats.post(scope(member), general(space).id, id, text, top)
    Repo.one!(from(e in Event, where: fragment("?->>'id'", e.body) == ^id, select: e.number))
  end

  defp open(conn, member, space), do: conn |> log_in(member) |> live(~p"/spaces/#{space.id}")

  test "what someone says appears for everyone in the space, and nowhere else", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    other = space(lead)
    {:ok, mine, _} = open(conn, lead, space)
    {:ok, theirs, _} = open(conn, member, space)
    {:ok, elsewhere, _} = open(conn, lead, other)
    assert has_element?(mine, "#chat-empty")

    id = Ecto.UUID.generate()

    for _ <- 1..2,
        do: mine |> element("#composer") |> render_hook("post", %{id: id, text: "<b>Hi"})

    assert has_element?(mine, "#messages > [data-sent='#{id}'] .said", "<b>Hi")
    assert has_element?(theirs, "#messages > .msg:only-child .said", "<b>Hi")
    refute has_element?(theirs, "[data-sent]")
    refute has_element?(theirs, "#chat-empty")
    assert has_element?(elsewhere, "#chat-empty")
  end

  test "the message box knows who may be mentioned here", %{conn: conn} do
    lead = person()
    [dana, coder] = [person(name: "dana"), agent(name: "coder-1")]
    person(name: "mei")
    space = space(lead, :private, [dana, coder])
    {:ok, view, _} = open(conn, lead, space)

    composer = view |> element("#composer") |> render()

    [members] =
      composer
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#composer")
      |> LazyHTML.attribute("data-members")

    assert Jason.decode!(members) == [
             %{"name" => "dana", "kind" => "person", "initials" => "da"},
             %{"name" => "engineer", "kind" => "agent", "initials" => "en", "any" => true},
             %{"name" => "coder-1", "kind" => "agent", "initials" => "c1"}
           ]

    assert has_element?(view, "#composer #mentions[role=listbox]")
  end

  test "a message whose news got lost comes along with the next one", %{conn: conn} do
    lead = person()
    space = space(lead)
    {:ok, view, _} = open(conn, lead, space)
    first = say(lead, space, "First")
    assert has_element?(view, "#message-#{first}")
    lost = first + 1

    # Saved like any other, but nobody is told.
    event = Repo.get_by!(Event, space_id: space.id, number: first)
    body = %{event.body | "id" => Ecto.UUID.generate(), "text" => "Lost"}
    Repo.insert!(%{event | number: lost, body: body, __meta__: %Event{}.__meta__})
    Repo.update_all(from(l in "event_logs", where: not is_nil(l.space_id)), inc: [last_number: 1])
    refute has_element?(view, "#message-#{lost}")

    next = say(lead, space, "Next")
    assert has_element?(view, "#message-#{first} + #message-#{lost} + #message-#{next}")
  end

  test "earlier messages are behind a button", %{conn: conn} do
    lead = person()
    space = space(lead)
    [first | _] = numbers = for n <- 1..60, do: say(lead, space, "#{n}")
    {:ok, view, _} = open(conn, lead, space)
    refute has_element?(view, "#message-#{first}")
    assert has_element?(view, "#message-#{List.last(numbers)}:last-child")

    view |> element("#earlier") |> render_click()
    assert has_element?(view, "#message-#{first}:first-child + #message-#{first + 1}")
    refute has_element?(view, "#earlier")
  end

  test "what can't be sent is refused, and the page stays", %{conn: conn} do
    lead = person()
    space = space(lead)
    {:ok, view, _} = open(conn, lead, space)

    for params <- [%{}, %{id: "1", text: "Hi"}, %{id: Ecto.UUID.generate(), text: " "}] do
      view |> element("#composer") |> render_hook("post", params)
      assert_reply view, %{sent: false}
    end

    assert has_element?(view, "#chat-empty")
  end

  test "someone who isn't in an open space reads, and writes after joining", %{conn: conn} do
    [lead, visitor] = [person(), person()]
    space = space(lead)
    number = say(lead, space, "Hello")
    {:ok, view, _} = open(conn, visitor, space)
    assert has_element?(view, "#message-#{number}")
    refute has_element?(view, "#composer")

    render_hook(view, "post", %{id: Ecto.UUID.generate(), text: "Sneaky"})
    assert {:ok, [_], false} = Chats.recent(scope(lead), general(space).id)

    view |> element("#join-space") |> render_click()
    assert has_element?(view, "#composer")
  end

  test "someone who is removed has to leave the page", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    {:ok, view, _} = open(conn, member, space)
    {:ok, _} = Spaces.remove(scope(lead), space.id, member.id)
    assert_redirect(view, ~p"/spaces")
  end

  test "a member starts a chat, changes it, puts it away and brings it back", %{conn: conn} do
    lead = person()
    space = space(lead)
    {:ok, view, _} = open(conn, lead, space)

    {:ok, view, _} =
      view |> element("#new-chat") |> render_click() |> follow_redirect(log_in(conn, lead))

    view |> form("#chat-form", chat: %{name: "general"}) |> render_submit()
    assert has_element?(view, "#chat-form .error")

    {:ok, view, _} =
      view
      |> form("#chat-form", chat: %{name: "Beta", purpose: "The beta"})
      |> render_submit()
      |> follow_redirect(log_in(conn, lead))

    {:ok, [_, beta]} = Chats.list(scope(lead), space.id)
    assert has_element?(view, "#menu-chat-#{beta.id}[aria-current=page]", "Beta")
    assert has_element?(view, "#composer")

    {:ok, view, _} =
      view |> element("#change-chat") |> render_click() |> follow_redirect(log_in(conn, lead))

    view |> element("#archive-chat") |> render_click()
    assert_redirect(view, ~p"/spaces/#{space.id}")

    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/chats/#{beta.id}")
    refute has_element?(view, "#composer")
    refute has_element?(view, "#menu-chat-#{beta.id}")
    view |> element("#bring-back") |> render_click()
    assert has_element?(view, "#composer")
    assert has_element?(view, "#menu-chat-#{beta.id}")
  end

  test "General keeps its name", %{conn: conn} do
    lead = person()
    space = space(lead)
    path = ~p"/spaces/#{space.id}/chats/#{general(space).id}/change"
    {:ok, view, _} = conn |> log_in(lead) |> live(path)
    assert has_element?(view, "#chat-form [name='chat[name]'][readonly]")
    refute has_element?(view, "#archive-chat")
  end

  test "a chat only opens in its own space", %{conn: conn} do
    lead = person()
    [space, other] = [space(lead), space(lead)]
    conn = log_in(conn, lead)

    for chat <- [general(other).id, Ecto.UUID.generate(), "nonsense"],
        do:
          assert(
            {:error, {:live_redirect, %{to: "/spaces"}}} =
              live(conn, "/spaces/#{space.id}/chats/#{chat}")
          )
  end

  test "someone who isn't in the space can't arrange chats", %{conn: conn} do
    space = space(person())
    {:ok, view, _} = open(conn, person(), space)
    refute has_element?(view, "#new-chat")
    refute has_element?(view, "#change-chat")

    for path <- ["new", "#{general(space).id}/change"],
        do:
          assert(
            {:error, {:live_redirect, _}} =
              conn |> log_in(person()) |> live("/spaces/#{space.id}/chats/#{path}")
          )
  end

  test "numbers show what is new, until it was seen", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    {:ok, beta} = Chats.create(scope(lead), space.id, %{name: "Beta"})
    {:ok, view, _} = open(conn, member, space)
    refute has_element?(view, ".num")

    {:ok, _} = Chats.post(scope(lead), beta.id, Ecto.UUID.generate(), "Hello")
    assert has_element?(view, "#rail-space-#{space.id} .num", "1")
    assert has_element?(view, "#menu-chat-#{beta.id} .num", "1")

    number = say(lead, space, "And here")
    assert has_element?(view, "#rail-space-#{space.id} .num", "2")
    view |> element("#seen") |> render_hook("seen", %{number: number, mentions: []})
    assert has_element?(view, "#rail-space-#{space.id} .num", "1")
  end

  test "a mention stands out, and its writer hears who wasn't told", %{conn: conn} do
    [lead, dana] = [person(), person(name: "dana")]
    person(name: "mei")
    space = space(lead, :open, [dana])
    {:ok, view, _} = open(conn, lead, space)
    {:ok, theirs, _} = open(conn, dana, space)

    view
    |> element("#composer")
    |> render_hook("post", %{id: Ecto.UUID.generate(), text: "Hi @dana and <i>@mei"})

    assert has_element?(view, ".said .at", "@dana")
    refute has_element?(view, ".said .at", "@mei")
    refute has_element?(view, ".said i")
    refute has_element?(view, ".forme")
    assert has_element?(view, ".flash", "mei")
    assert has_element?(theirs, ".forme[data-mention]")
  end

  test "a message shows as markdown, while the log keeps the plain text", %{conn: conn} do
    [lead, dana] = [person(), person(name: "dana")]
    space = space(lead, :open, [dana])
    {:ok, view, _} = open(conn, lead, space)

    text =
      "**`mix format`** and *[link](https://example.com)* for @dana\n\n" <>
        "- one\n- two\n\n" <>
        "<script>alert(1)</script> [bad](javascript:alert(1)) ![pic](https://example.com/pic.png)"

    id = Ecto.UUID.generate()
    view |> element("#composer") |> render_hook("post", %{id: id, text: text})
    fragment = view |> element("#messages > [data-sent='#{id}'] .said") |> render()

    assert has_element?(view, ".said strong code", "mix format")

    assert has_element?(
             view,
             ".said em a[href='https://example.com'][rel='noopener noreferrer']",
             "link"
           )

    assert has_element?(view, ".said ul li", "one")
    assert has_element?(view, ".said .at", "@dana")
    assert fragment =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute fragment =~ "<script"
    refute fragment =~ "<img"
    assert fragment =~ "[bad](javascript:alert(1))"
    assert fragment =~ "![pic](https://example.com/pic.png)"

    event = Repo.one!(from(e in Event, where: fragment("?->>'id'", e.body) == ^id))
    assert event.body["text"] == text
    assert event.body["mentions"] == ["dana"]
  end

  test "a reply is shown in its thread", %{conn: conn} do
    lead = person()
    space = space(lead)
    top = say(lead, space, "The question")
    answer = reply(lead, space, "The answer", top)
    {:ok, view, _} = open(conn, lead, space)

    assert view |> element("#replies-#{top}") |> render() =~ "1 reply"
    refute has_element?(view, "#messages > #message-#{answer}")

    view |> element("#replies-#{top}") |> render_click()
    assert_patch(view, ~p"/spaces/#{space.id}/chats/#{general(space).id}?at=#{top}")
    assert has_element?(view, "#thread #thread-message-#{top}.top", "The question")
    assert has_element?(view, "#thread #thread-message-#{answer} .said", "The answer")
  end

  test "opening at a reply shows its thread's top, with the reply marked", %{conn: conn} do
    lead = person()
    space = space(lead)
    top = say(lead, space, "The question")
    for n <- 1..60, do: say(lead, space, "#{n}")
    answer = reply(lead, space, "The answer", top)

    path = ~p"/spaces/#{space.id}/chats/#{general(space).id}?at=#{answer}"
    {:ok, view, _} = conn |> log_in(lead) |> live(path)

    assert has_element?(view, "#message-#{top}.msg.here")
    assert has_element?(view, "#thread-message-#{top}.top")
    assert has_element?(view, "#thread-message-#{answer}.here .said", "The answer")
    refute has_element?(view, "#thread-message-#{top}.here")
  end

  test "opening at an old message shows it, with what was around it", %{conn: conn} do
    lead = person()
    space = space(lead)
    numbers = for n <- 1..130, do: say(lead, space, "#{n}")
    [at, before, hidden] = for i <- [69, 19, 18], do: Enum.at(numbers, i)
    path = ~p"/spaces/#{space.id}/chats/#{general(space).id}?at=#{at}"
    {:ok, view, _} = conn |> log_in(lead) |> live(path)

    assert has_element?(view, "#message-#{at}.here")
    assert has_element?(view, "#message-#{before}:first-child")
    refute has_element?(view, "#message-#{hidden}")
    assert has_element?(view, "#message-#{List.last(numbers)}:last-child")
    assert has_element?(view, "#earlier")

    for nonsense <- ["x", "0", "99999999999999999999"] do
      path = "/spaces/#{space.id}/chats/#{general(space).id}?at=#{nonsense}"
      assert {:ok, _, _} = conn |> log_in(lead) |> live(path)
    end
  end

  test "someone who mentions an agent hears why it won't answer", %{conn: conn} do
    lead = person()

    [awake, other, asleep] = [
      agent(name: "ada", model: "a/model"),
      agent(name: "cara", model: "a/model"),
      agent(name: "bob", job: "Designer")
    ]

    space = space(lead, :open, [awake, other, asleep])
    {:ok, view, _} = open(conn, lead, space)

    post = fn text ->
      view |> element("#composer") |> render_hook("post", %{id: Ecto.UUID.generate(), text: text})
    end

    post.("@bob hello")
    assert has_element?(view, ".flash", "No answer without a model yet: bob")
    post.("@cara hello")
    assert has_element?(view, ".flash", "the program for them isn't ready")

    :ok = Agentboard.Desk.seen("r", [], false)
    {:ok, view, _} = open(build_conn(), lead, space)

    id = Ecto.UUID.generate()
    view |> element("#composer") |> render_hook("post", %{id: id, text: "@ada hi"})

    number =
      Repo.one!(from(e in Event, where: fragment("?->>'id'", e.body) == ^id, select: e.number))

    refute has_element?(view, ".flash.info")

    {_, scope} = Agentboard.Desk.next(runner: "r", projects: [], sandbox: false)
    :ok = Agentboard.Desk.answer(scope, "Hi @#{lead.name}")
    assert view |> element("#replies-#{number}") |> render() =~ "1 reply"

    view |> element("#replies-#{number}") |> render_click()
    assert has_element?(view, "#thread-replies .msg.forme .said", "Hi")
  end

  test "a message's replies show beside the chat, under their count", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    chat = general(space)
    top = say(lead, space, "root")
    id = Ecto.UUID.generate()
    {:ok, _} = Chats.post(scope(member), chat.id, id, "first back", top)

    reply =
      Repo.one!(from(e in Event, where: fragment("?->>'id'", e.body) == ^id, select: e.number))

    {:ok, view, _} = open(conn, lead, space)
    assert has_element?(view, "#replies-#{top}")
    assert view |> element("#replies-#{top}") |> render() =~ "1 reply"
    assert has_element?(view, "#replies-#{top} time")

    view |> element("#reply-#{top}") |> render_click()
    assert_patch(view, ~p"/spaces/#{space.id}/chats/#{chat.id}?at=#{top}")
    assert has_element?(view, "#thread #thread-message-#{top}")
    assert has_element?(view, "#thread-message-#{reply} .said", "first back")
    assert has_element?(view, "#thread-composer")

    view |> element("#close-thread") |> render_click()
    refute has_element?(view, "#thread")
  end

  test "new replies come into the open thread and into the count", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    chat = general(space)
    top = say(lead, space, "root")

    {:ok, view, _} =
      conn
      |> log_in(lead)
      |> live(~p"/spaces/#{space.id}/chats/#{chat.id}?at=#{top}")

    assert has_element?(view, "#thread-message-#{top}")

    view
    |> element("#thread-composer")
    |> render_hook("post", %{id: Ecto.UUID.generate(), text: "mine", reply_to: top})

    assert has_element?(view, "#thread-replies .said", "mine")
    assert view |> element("#replies-#{top}") |> render() =~ "1 reply"

    {:ok, _} = Chats.post(scope(member), chat.id, Ecto.UUID.generate(), "theirs", top)
    assert has_element?(view, "#thread-replies .said", "theirs")
    assert view |> element("#replies-#{top}") |> render() =~ "2 replies"

    # The time under the count moves with the last reply, so a patch has to reach it.
    last =
      Repo.one!(
        from(e in Event,
          where: fragment("?->>'reply_to'", e.body) == ^Integer.to_string(top),
          order_by: [desc: e.number],
          limit: 1,
          select: e.at
        )
      )

    assert has_element?(view, ~s(#last-reply-#{top}[datetime="#{DateTime.to_iso8601(last)}"]))
    refute has_element?(view, "#last-reply-#{top}[phx-update]")
  end

  test "a lost reply comes along with the next top message, into the open thread", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    chat = general(space)
    top = say(lead, space, "root")

    {:ok, view, _} =
      conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/chats/#{chat.id}?at=#{top}")

    event = Repo.get_by!(Event, space_id: space.id, number: top)
    lost = top + 1

    body =
      Map.merge(event.body, %{
        "id" => Ecto.UUID.generate(),
        "text" => "Lost back",
        "reply_to" => top
      })

    Repo.insert!(%{event | number: lost, body: body, __meta__: %Event{}.__meta__})
    Repo.update_all(from(l in "event_logs", where: not is_nil(l.space_id)), inc: [last_number: 1])
    refute has_element?(view, "#thread-message-#{lost}")

    next = say(lead, space, "Next")
    assert has_element?(view, "#message-#{top} + #message-#{next}")
    assert has_element?(view, "#thread-message-#{lost} .said", "Lost back")
    assert view |> element("#replies-#{top}") |> render() =~ "1 reply"
  end

  test "a mention in a reply opens its thread, and is seen once on the screen", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    chat = general(space)
    top = say(lead, space, "root")
    id = Ecto.UUID.generate()
    {:ok, _} = Chats.post(scope(lead), chat.id, id, "@#{member.name} in the thread", top)

    reply =
      Repo.one!(from(e in Event, where: fragment("?->>'id'", e.body) == ^id, select: e.number))

    assert Enum.any?(Chats.mentions(scope(member)), &(&1.message.number == reply))

    {:ok, view, _} =
      conn |> log_in(member) |> live(~p"/spaces/#{space.id}/chats/#{chat.id}?at=#{reply}")

    assert has_element?(view, "#thread-message-#{reply}.here[data-mention]")

    view |> render_hook("seen", %{number: 0, mentions: [reply]})
    refute Enum.any?(Chats.mentions(scope(member)), &(&1.message.number == reply))
  end

  test "a reply shows markdown, mentions and issue links", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    chat = general(space)
    top = say(lead, space, "root")
    id = Ecto.UUID.generate()

    {:ok, _} =
      Chats.post(scope(lead), chat.id, id, "**bold** and `code` for @#{member.name} #1", top)

    reply =
      Repo.one!(from(e in Event, where: fragment("?->>'id'", e.body) == ^id, select: e.number))

    {:ok, view, _} =
      conn |> log_in(member) |> live(~p"/spaces/#{space.id}/chats/#{chat.id}?at=#{top}")

    assert has_element?(view, "#thread-message-#{reply} strong", "bold")
    assert has_element?(view, "#thread-message-#{reply} code", "code")
    assert has_element?(view, "#thread-message-#{reply} .at", "@#{member.name}")

    assert has_element?(
             view,
             ~s(#thread-message-#{reply} a[href="/spaces/#{space.id}/board/1"]),
             "#1"
           )
  end

  test "a thread opens on a page of its own, with its messages and a reply box", %{conn: conn} do
    lead = person()
    space = space(lead)
    chat = general(space)
    top = say(lead, space, "root")
    answer = reply(lead, space, "back", top)

    {:ok, view, _} =
      conn
      |> log_in(lead)
      |> live(~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{top}")

    assert has_element?(view, "#thread.thread-panel.thread-page")
    assert has_element?(view, "#thread-message-#{top}.top", "root")
    assert has_element?(view, "#thread-message-#{answer} .said", "back")
    assert has_element?(view, "#thread-composer")
    refute has_element?(view, "#talk")
    refute has_element?(view, "#messages")
  end

  test "replies posted on the thread page show for others, and theirs show here", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    chat = general(space)
    top = say(lead, space, "root")
    reply(lead, space, "back", top)

    {:ok, view, _} =
      conn
      |> log_in(lead)
      |> live(~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{top}")

    id = Ecto.UUID.generate()

    view
    |> element("#thread-composer")
    |> render_hook("post", %{id: id, text: "mine", reply_to: top})

    assert has_element?(view, "#thread-replies [data-sent='#{id}'] .said", "mine")

    {:ok, _} = Chats.post(scope(member), chat.id, Ecto.UUID.generate(), "theirs", top)
    assert has_element?(view, "#thread-replies .said", "theirs")
  end

  test "an agent's answer to a ping in the thread shows on its page", %{conn: conn} do
    lead = person()
    awake = agent(name: "ada", model: "a/model")
    space = space(lead, :open, [awake])
    chat = general(space)
    top = say(lead, space, "root")

    {:ok, view, _} =
      conn
      |> log_in(lead)
      |> live(~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{top}")

    :ok = Agentboard.Desk.seen("r", [], false)
    id = Ecto.UUID.generate()

    view
    |> element("#thread-composer")
    |> render_hook("post", %{id: id, text: "@ada hi", reply_to: top})

    {_, scope} = Agentboard.Desk.next(runner: "r", projects: [], sandbox: false)
    :ok = Agentboard.Desk.answer(scope, "Hi @#{lead.name}")
    assert has_element?(view, "#thread-replies .msg.forme .said", "Hi")
  end

  test "the chat links to a thread's page, and the page goes back to the thread", %{conn: conn} do
    lead = person()
    space = space(lead)
    chat = general(space)
    top = say(lead, space, "root")
    answer = reply(lead, space, "back", top)
    page_path = ~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{top}"

    {:ok, view, _} = open(conn, lead, space)
    assert has_element?(view, ~s(#thread-page-#{top}[href="#{page_path}"]))

    {:ok, page, _} =
      view
      |> element("#thread-page-#{top}")
      |> render_click()
      |> follow_redirect(log_in(conn, lead))

    assert has_element?(page, "#thread.thread-panel.thread-page")
    assert has_element?(page, "#thread-message-#{answer} .said", "back")

    {:ok, back, _} =
      page
      |> element("#back-to-chat")
      |> render_click()
      |> follow_redirect(log_in(conn, lead))

    assert has_element?(back, "#message-#{top}.msg.here")
    assert has_element?(back, "#thread #thread-message-#{top}.top")
    assert has_element?(back, "#thread #thread-page")

    {:ok, page, _} =
      back
      |> element("#thread-page")
      |> render_click()
      |> follow_redirect(log_in(conn, lead))

    assert has_element?(page, "#thread.thread-panel.thread-page")
  end

  test "a thread page opened at a reply shows its thread, and goes back to its top", %{conn: conn} do
    lead = person()
    space = space(lead)
    chat = general(space)
    top = say(lead, space, "root")
    answer = reply(lead, space, "back", top)

    {:ok, view, _} =
      conn
      |> log_in(lead)
      |> live(~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{answer}")

    assert has_element?(view, "#thread-message-#{top}.top")
    assert has_element?(view, "#thread-message-#{answer}.here .said", "back")
    refute has_element?(view, "#thread-message-#{top}.here")

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element("#back-to-chat") |> render_click()

    assert to == ~p"/spaces/#{space.id}/chats/#{chat.id}?at=#{top}"
  end

  test "a mention in a reply stands out on the thread's page and is seen there", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    chat = general(space)
    top = say(lead, space, "root")
    answer = reply(lead, space, "hey @#{member.name}", top)

    assert Enum.any?(Chats.mentions(scope(member)), &(&1.message.number == answer))

    {:ok, view, _} =
      conn
      |> log_in(member)
      |> live(~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{top}")

    assert has_element?(view, "#thread-message-#{answer}.forme[data-mention]")
    assert has_element?(view, "#seen")

    view |> render_hook("seen", %{number: 0, mentions: [answer]})
    refute Enum.any?(Chats.mentions(scope(member)), &(&1.message.number == answer))
  end

  test "the panel and the page share the same thread draft", %{conn: conn} do
    lead = person()
    space = space(lead)
    chat = general(space)
    top = say(lead, space, "root")
    key = "thread:#{lead.id}:#{chat.id}:#{top}"

    {:ok, panel, _} =
      conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/chats/#{chat.id}?at=#{top}")

    {:ok, page, _} =
      conn
      |> log_in(lead)
      |> live(~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{top}")

    assert has_element?(panel, ~s(#thread-body[data-keep="#{key}"]))
    assert has_element?(page, ~s(#thread-body[data-keep="#{key}"]))
  end

  test "a thread page only opens in its own space, and an unknown thread goes to the chat", %{
    conn: conn
  } do
    lead = person()
    space = space(lead, :private, [])
    chat = general(space)
    top = say(lead, space, "root")
    url = fn number -> ~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{number}" end

    assert {:error, {:live_redirect, %{to: "/spaces"}}} =
             conn |> log_in(person()) |> live(url.(top))

    assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
             conn |> log_in(lead) |> live(url.(999))

    assert to == ~p"/spaces/#{space.id}/chats/#{chat.id}"
    assert flash["error"] == "That thread doesn't exist."
  end
end
