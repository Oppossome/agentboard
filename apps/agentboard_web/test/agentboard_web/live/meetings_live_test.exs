defmodule AgentboardWeb.MeetingsLiveTest do
  @moduledoc "Meetings and questions on the pages, for the people who take part or read along."
  use AgentboardWeb.ConnCase
  import AgentboardWeb.MeetingParts, only: [meeting_path: 1]
  import Phoenix.LiveViewTest
  alias Agentboard.{Chats, Desk, Issues, Meetings, Questions, Spaces, Workflows}

  setup %{conn: conn} do
    [sam, dana] = [owner(name: "sam"), person(name: "dana")]
    ada = agent(name: "ada", model: "a/model")
    bob = agent(name: "bob", model: "a/model")
    space = space(sam, :open, [dana, ada, bob])

    %{
      conn: log_in(conn, sam),
      theirs: log_in(build_conn(), dana),
      sam: scope(sam),
      dana: dana,
      ada: ada,
      bob: bob,
      space: space
    }
  end

  defp next(c), do: Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)

  defp turn(c) do
    {%{kind: :turn}, scope} = next(c)
    scope
  end

  defp call(c, members, attrs \\ %{}) do
    attrs = Map.merge(%{"title" => "Colors", "items" => ["Which color?", "Which size?"]}, attrs)
    ids = Enum.map(members, & &1.id)
    {:ok, meeting} = Meetings.call(c.sam, c.space.id, Map.put(attrs, "members", ids))
    meeting
  end

  # Says something there, as the message box does.
  defp say(view, meeting, text) do
    message = %{id: Ecto.UUID.generate(), text: text, reply_to: meeting.message_number}
    render_hook(element(view, "#thread-composer"), "post", message)
  end

  # Ada has an issue and calls a meeting with Bob about it.
  defp between(c) do
    issue = issue(c.space)
    {%{kind: :work}, scope} = next(c)
    attrs = %{title: "Colors", why: "Two ways", items: ["Which color?"], with: ["bob"]}
    {:ok, meeting} = Desk.call_meeting(scope, attrs)
    {issue, meeting}
  end

  describe "a meeting with people" do
    test "is called with an agenda, and its invitation is in the inbox", c do
      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}")

      {:ok, view, _} =
        view |> element("#call-meeting") |> render_click() |> follow_redirect(c.conn)

      assert has_element?(view, "#meeting-place", "It starts a thread in General")
      attrs = %{title: "Colors", why: "We can't agree", items: "Which color?\n\nWhich size?"}
      view |> form("#meeting-form", meeting: attrs) |> render_change()
      view |> form("#meeting-form", meeting: attrs) |> render_submit()
      # Nobody else was chosen, and what they typed is still there.
      assert has_element?(view, "#meeting-form input[value=Colors]")

      {:ok, view, _} =
        view
        |> form("#meeting-form", meeting: Map.put(attrs, :members, [c.dana.id, c.ada.id]))
        |> render_submit()
        |> follow_redirect(c.conn)

      # It's a thread in the chat, with the agenda on top.
      assert has_element?(view, "#thread .agenda li.now", "Which color?")
      assert has_element?(view, "#thread-replies .msg.top", "We can't agree")
      assert has_element?(view, "#thread-replies .starts", "Meeting starts: Colors")
      refute has_element?(view, "#call-meeting-here")
      {:ok, [meeting]} = Meetings.in_chat(c.sam, general(c.space).id)
      card = "#messages #card-of-#{meeting.id}"
      assert has_element?(view, card, "Item 1 of 2: Which color?")
      assert has_element?(view, "#meeting-now-#{meeting.id}", "Colors")

      {:ok, inbox, _} = live(c.theirs, ~p"/?show=meetings")

      assert has_element?(
               inbox,
               "#invited-#{meeting.id} a[href='#{meeting_path(meeting)}']",
               "Colors"
             )

      assert has_element?(inbox, "#rail-inbox .num", "1")
      inbox |> element("#invited-#{meeting.id} button") |> render_click()
      assert has_element?(inbox, "#inbox-empty")
    end

    test "people speak and settle it, agents take turns, and the minutes stay", c do
      meeting = call(c, [c.dana, c.ada])
      # One has it beside the chat, and the other on a page of its own.
      {:ok, view, _} = live(c.conn, meeting_path(meeting))
      page = ~p"/spaces/#{c.space.id}/chats/#{meeting.chat_id}/threads/#{meeting.message_number}"
      {:ok, theirs, _} = live(c.theirs, page)
      refute has_element?(view, "#invitation")
      refute has_element?(theirs, "#finishing")
      theirs |> element("#join") |> render_click()
      refute has_element?(theirs, "#invitation")

      say(theirs, meeting, "I like green")
      assert has_element?(view, "#thread-replies .msg", "I like green")
      assert has_element?(view, "#turn", "ada")

      {:ok, _} = Desk.speak(turn(c), :proposed, "Green")
      assert has_element?(view, "#proposal", "Green")
      assert has_element?(theirs, "#thread-replies .msg .chip", "Proposes")

      view |> element("#settling") |> render_click()
      assert has_element?(view, "#settle-form textarea", "Green")
      view |> form("#settle-form", settle: %{result: "Dark green"}) |> render_submit()
      assert has_element?(theirs, "#thread-replies .settled", "Dark green")
      assert has_element?(theirs, "aside.agenda li.now", "Which size?")
      assert has_element?(view, "#messages .nowbox", "Item 2 of 2: Which size?")

      view |> element("#finishing") |> render_click()
      view |> element("#confirm-finish button.danger") |> render_click()
      assert has_element?(theirs, "#thread-replies .msg:last-child li", "Not settled")
      assert has_element?(view, "#messages .nowbox", "Settled: Dark green")
      for id <- ~w(proposal turn settling finishing), do: refute(has_element?(view, "##{id}"))
      assert has_element?(view, "#call-meeting-here")

      # The thread goes on.
      say(theirs, meeting, "Thanks")
      assert has_element?(view, "#thread-replies .msg:last-child", "Thanks")
      # Dana reads them here, so they aren't in her inbox.
      assert [] = Meetings.waiting(scope(c.dana))
      {:ok, activity, _} = live(c.conn, ~p"/spaces/#{c.space.id}/activity")
      assert has_element?(activity, ".item", "The meeting Colors is over")
    end

    test "can come from a message, and its results go there", c do
      chat = general(c.space)
      {:ok, _} = Chats.post(c.sam, chat.id, Ecto.UUID.generate(), "Which color?")
      {:ok, [message], _} = Chats.recent(c.sam, chat.id)

      at = ~p"/spaces/#{c.space.id}/chats/#{chat.id}?at=#{message.number}"
      {:ok, view, _} = live(c.conn, at)

      {:ok, form, _} =
        view |> element("#call-meeting-here") |> render_click() |> follow_redirect(c.conn)

      assert has_element?(form, "#meeting-place", "in the thread that you came from")
      attrs = %{title: "Colors", items: "Which color?", members: [c.dana.id]}

      {:ok, room, _} =
        form
        |> form("#meeting-form", meeting: attrs)
        |> render_submit()
        |> follow_redirect(c.conn)

      {:ok, view, _} = live(c.conn, at)
      assert has_element?(view, ".strip", "Colors")
      assert has_element?(view, "#thread .agenda", "Colors")
      room |> element("#settling") |> render_click()
      room |> form("#settle-form", settle: %{result: "Green"}) |> render_submit()
      refute has_element?(view, ".strip")
      assert has_element?(view, "#thread-replies", "Minutes of")
    end

    test "keeps its chat from being archived, and its old address leads to the thread", c do
      {:ok, chat} = Chats.create(c.sam, c.space.id, %{"name" => "Design"})
      meeting = call(c, [c.dana], %{"chat" => chat.id})
      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/chats/#{chat.id}/change")
      assert view |> element("#archive-chat") |> render_click() =~ "A meeting is open here"
      {:ok, theirs, _} = live(c.theirs, ~p"/spaces/#{c.space.id}")
      assert has_element?(theirs, "#menu-chat-#{chat.id} .num", "1")

      old = ~p"/spaces/#{c.space.id}/meetings"
      to = meeting_path(meeting)
      assert {:error, {:live_redirect, %{to: ^to}}} = live(c.conn, "#{old}/#{meeting.id}")
      to = ~p"/spaces/#{c.space.id}"
      assert {:error, {:live_redirect, %{to: ^to}}} = live(c.conn, old)
    end

    test "only the first few stand above the chat, and those of the reader first", c do
      for n <- 1..3, do: call(c, [c.ada], %{"title" => "Other #{n}"})
      mine = call(c, [c.dana])
      {:ok, view, _} = live(c.theirs, ~p"/spaces/#{c.space.id}")
      assert has_element?(view, ".strip:first-of-type#meeting-now-#{mine.id}", "Go to it")
      assert has_element?(view, ".strip", "Other 2")
      refute has_element?(view, ".strip", "Other 3")
      assert has_element?(view, "#more-meetings", "1 more meeting")
    end

    test "nobody calls one, joins or sees it whose role or space doesn't allow it", c do
      meeting = call(c, [c.ada])
      {:ok, hidden} = Spaces.create(c.sam, %{name: "Hidden", access: :private})

      for path <- ["", "/new", "/#{meeting.id}"], space <- [hidden.id] do
        assert {:error, {:live_redirect, %{to: "/spaces"}}} =
                 live(c.theirs, ~p"/spaces/#{space}/meetings" <> path)
      end

      stranger = log_in(build_conn(), person(name: "eve"))
      {:ok, view, _} = live(stranger, meeting_path(meeting))
      assert has_element?(view, ".agenda", "Colors")

      for id <- ~w(thread-composer settling finishing call-meeting call-meeting-here),
          do: refute(has_element?(view, "##{id}"))

      render_click(view, "finish", %{"about" => meeting.id})
      render_click(view, "answer-invitation", %{"meeting" => meeting.id, "answer" => "joined"})
      assert {:ok, %{meeting: %{state: :open, seats: [_, _]}}} = Meetings.get(c.sam, meeting.id)

      to = ~p"/spaces/#{c.space.id}"
      assert {:error, {:live_redirect, %{to: ^to}}} = live(stranger, to <> "/meetings/new")
      assert {:error, {:live_redirect, %{to: ^to}}} = live(stranger, to <> "/meetings/nothing")
    end
  end

  describe "a meeting between agents" do
    test "is in the chat and on its issue, and a person decides if they can't agree", c do
      {issue, meeting} = between(c)
      {:ok, board, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{issue.number}")
      assert has_element?(board, "#card-1 .chip", "In a meeting")
      assert has_element?(board, "#panel #meeting-#{meeting.id}", "Meeting now: Colors")
      refute has_element?(board, "#agent-now")
      refute has_element?(board, "#call-meeting")

      {:ok, general, _} = live(c.conn, ~p"/spaces/#{c.space.id}")
      assert has_element?(general, "#meeting-now-#{meeting.id} button, .strip a", "See it")
      {:ok, between, _} = live(c.conn, ~p"/spaces/#{c.space.id}/between")
      assert has_element?(between, "#nothing-between")

      {:ok, view, _} = live(c.conn, meeting_path(meeting))
      {:ok, _} = Desk.speak(turn(c), :said, "Green is calm")
      assert has_element?(view, "#thread-replies .msg", "Green is calm")
      say(view, meeting, "It is")
      assert has_element?(view, ".agenda .seats", "sam")
      assert has_element?(view, "#settling")

      {:ok, _} = Desk.let_decide(turn(c), "Both are fine")
      {:ok, inbox, _} = live(c.conn, ~p"/")
      assert has_element?(inbox, "a.row[href='#{meeting_path(meeting)}']", "Which color?")
      view |> form(".own-answer", answer: %{text: "Green"}) |> render_submit()
      assert has_element?(view, "#thread-replies .msg:last-child", "Minutes of “Colors”")
      assert has_element?(board, "#panel .meeting-results", "Green")
      assert has_element?(board, "#agent-now")
    end

    test "one that an automation calls has nobody's name on it", c do
      {:ok, %{workflow: flow}} = Workflows.get(c.sam, c.space.id)
      work = Enum.find(flow.stages, &(&1.type == :work))
      {:ok, form, _} = live(c.conn, ~p"/spaces/#{c.space.id}/workflow/automation")
      chosen = %{when: "enter:#{work.id}", then: "meet", kind: ""}
      form |> form("#automation-form", automation: chosen) |> render_change()
      more = Map.merge(chosen, %{text: "How big?", job: "Engineer"})
      form |> form("#automation-form", automation: more) |> render_submit()

      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}")
      issue(c.space)
      # Someone takes it, and that calls the meeting.
      next(c)
      {:ok, [meeting]} = Meetings.in_chat(c.sam, general(c.space).id)
      assert meeting.by == nil
      assert has_element?(view, "#message-#{meeting.message_number} .by", "An automation")
      {:ok, theirs, _} = live(c.theirs, meeting_path(meeting))
      assert has_element?(theirs, "#thread-replies .msg.top", "An automation")
      assert has_element?(theirs, ".agenda", "Called by an automation")
      {:ok, running, _} = live(c.theirs, ~p"/spaces/#{c.space.id}/activity")
      assert has_element?(running, ".item")
    end

    test "what they ask each other is on a page of its own", c do
      issue = issue(c.space)
      {%{kind: :work}, scope} = next(c)
      {:ok, view, _} = live(c.theirs, ~p"/spaces/#{c.space.id}/between")

      question = %{
        kind: :question,
        text: "Which color?",
        why: "",
        options: [],
        words: [],
        who: "bob"
      }

      {:ok, _} = Desk.ask(scope, question)
      assert has_element?(view, ".round .chip.warn", "Waits for an answer")
      assert has_element?(view, ".round a[href$='/board/#{issue.number}']")
      {%{kind: :advise}, scope} = next(c)
      {:ok, _} = Desk.advise(scope, "Green")
      assert has_element?(view, ".round b", "Green")
      refute has_element?(view, ".round .chip")
    end
  end

  describe "asking someone" do
    test "about an issue goes to an agent, and the answer comes to the inbox", c do
      {:ok, issue} = Issues.create(c.sam, c.space.id, %{title: "A cart", kind: "feature"})
      {:ok, issue} = Issues.claim(c.sam, issue.id)
      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{issue.number}")
      view |> element("#asking-someone") |> render_click()
      ask = %{member: c.ada.id, text: "How long does it take?"}
      view |> form("#ask-form", ask: ask) |> render_change()
      view |> form("#ask-form", ask: ask) |> render_submit()
      refute has_element?(view, "#ask-form")
      [question] = Questions.asked(c.sam)
      assert has_element?(view, "#question-#{question.id}", "Waiting for ada")
      refute has_element?(view, "#question-#{question.id} .myself")
      # Nothing waits for it, so the card says nothing.
      refute has_element?(view, "#card-1 .chip.warn")

      {:ok, inbox, _} = live(c.conn, ~p"/?show=asked")
      assert has_element?(inbox, "#menu-inbox-asked .num", "1")
      assert has_element?(inbox, "a#asked-#{question.id}", "How long")
      refute has_element?(inbox, "#rail-inbox .num")

      {%{kind: :advise}, scope} = next(c)
      {:ok, running, _} = live(c.conn, ~p"/running/#{c.ada.id}")
      assert has_element?(running, ".loghead", issue.ref)
      {:ok, _} = Desk.advise(scope, "A day")
      assert has_element?(view, "#answered", "A day")
      assert has_element?(inbox, "#rail-inbox .num", "1")
      inbox |> element("#asked-#{question.id} button") |> render_click()
      assert has_element?(inbox, "#asked-empty")
    end

    test "about a message is in its thread, and can be passed on to an agent", c do
      chat = general(c.space)
      {:ok, _} = Chats.post(c.sam, chat.id, Ecto.UUID.generate(), "The shop is slow")
      {:ok, [message], _} = Chats.recent(c.sam, chat.id)
      at = ~p"/spaces/#{c.space.id}/chats/#{chat.id}?at=#{message.number}"
      {:ok, view, _} = live(c.conn, at)
      view |> element("#asking-someone") |> render_click()
      ask = %{member: c.dana.id, text: "Since when?"}
      view |> form("#ask-form", ask: ask) |> render_submit()
      [question] = Questions.asked(c.sam)
      assert has_element?(view, "#messages .nowbox", "Waiting for dana")

      {:ok, inbox, _} = live(c.theirs, ~p"/")
      assert has_element?(inbox, "#question-#{question.id}", "sam asks in A space, General")
      {:ok, theirs, _} = live(c.theirs, at)

      theirs
      |> form("#pass-question-#{question.id}", to: %{question.id => c.bob.id})
      |> render_change()

      assert has_element?(view, "#messages .nowbox", "Waiting for bob")
      assert has_element?(inbox, "#menu-inbox-asked .num", "1")
      {%{kind: :advise}, scope} = next(c)
      {:ok, running, _} = live(c.conn, ~p"/running/#{c.bob.id}")
      assert has_element?(running, ".loghead a", "A question in General")
      {:ok, _} = Desk.advise(scope, "Since Monday")
      assert has_element?(view, "#messages .nowbox", "Since Monday")
      assert has_element?(view, "#thread-answered", "Since Monday")
    end
  end

  test "a chat can let agents speak up, and the rules say how often", c do
    chat = general(c.space)
    {:ok, form, _} = live(c.conn, ~p"/spaces/#{c.space.id}/chats/#{chat.id}/change")

    {:ok, view, _} =
      form
      |> form("#chat-form", chat: %{speak_up: true})
      |> render_submit()
      |> follow_redirect(c.conn)

    assert has_element?(view, ".foot", "may speak up 3 times a day")
    {:ok, rules, _} = live(c.conn, ~p"/spaces/#{c.space.id}/rules")
    rules |> element("#speak-more") |> render_click()
    assert has_element?(rules, "#speak", "4 times")
    for _ <- 1..4, do: rules |> element("#speak-less") |> render_click()
    assert has_element?(rules, "#speak-less[disabled]")
    assert render(view) =~ "Agents only answer when someone mentions them."
    {:ok, activity, _} = live(c.conn, ~p"/spaces/#{c.space.id}/activity")
    assert has_element?(activity, ".item", "Agents may speak up in the chat General")
    assert has_element?(activity, ".item", "Agents don't speak up here any more")
  end

  test "automations ask someone or call a meeting", c do
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/workflow/automation")
    refute has_element?(view, "#automation-form input[name='automation[text]']")
    {:ok, %{workflow: flow}} = Workflows.get(c.sam, c.space.id)
    check = Enum.find(flow.stages, &(&1.type == :check and &1.who == :agent))
    work = Enum.find(flow.stages, &(&1.type == :work))

    chosen = %{when: "stuck:#{check.id}", then: "meet", kind: ""}
    view |> form("#automation-form", automation: chosen) |> render_change()
    more = Map.merge(chosen, %{text: "Is the goal right?", job: "Engineer"})
    view |> form("#automation-form", automation: more) |> render_submit()
    assert has_element?(view, ".rules", "too often, call a meeting: “Is the goal right?”")

    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/workflow/automation")
    chosen = %{when: "enter:#{work.id}", then: "ask", kind: ""}
    view |> form("#automation-form", automation: chosen) |> render_change()
    more = Map.merge(chosen, %{text: "Which color?", job: ""})
    view |> form("#automation-form", automation: more) |> render_submit()
    assert has_element?(view, ".rules", "ask the person who knows best: “Which color?”")

    {:ok, %{workflow: flow}} = Workflows.get(c.sam, c.space.id)

    assert [%{action: :meet, job: "Engineer"}, %{action: :ask, job: ""}] =
             for(%{action: a} = new when a in [:ask, :meet] <- flow.automations, do: new)
             |> Enum.sort_by(& &1.action, :desc)
  end

  describe "the results as issues" do
    defp over(c) do
      meeting = call(c, [c.dana])
      {:ok, _} = Meetings.settle(c.sam, meeting.id, 1, "Green")
      {:ok, meeting} = Meetings.finish(c.sam, meeting.id)
      meeting
    end

    test "an agent proposes them, and the page shows how that goes until they're made", c do
      meeting = over(c)
      {:ok, view, _} = live(c.conn, meeting_path(meeting))
      [make, asked] = ["#make-issues-#{meeting.id}", "#asked-for-issues-#{meeting.id}"]
      assert has_element?(view, "#{make} option", "Ask ada")
      view |> form(make, to: %{meeting.id => c.ada.id}) |> render_change()
      assert has_element?(view, asked, "ada")
      refute has_element?(view, make)

      {%{kind: :answer}, scope} = next(c)
      parts = [%{"title" => "Paint it"}, %{"title" => "Show it"}]
      :ok = Desk.answer(scope, "Like this?", {"Two steps", parts})
      {:ok, %{asked: %{plan: plan}}} = Meetings.get(c.sam, meeting.id)
      assert has_element?(view, "#thread-replies #plan-#{plan.id}", "Paint it")
      refute has_element?(view, asked)

      who = %{plan.id => %{plan.version => %{"1" => c.dana.id}}}
      view |> form("#who-#{plan.id}-1", who: who) |> render_change()
      view |> element("#remove-#{plan.id}-2") |> render_click()
      view |> element("#approve-#{plan.id}") |> render_click()
      assert {:ok, %{issues: [%{title: "Paint it"}]}} = Issues.board(c.sam, c.space.id)
      refute has_element?(view, "#approve-#{plan.id}")
      refute has_element?(view, make)
    end

    test "a guest can't ask, and neither can anyone before it's over or without an agent", c do
      meeting = over(c)
      {:ok, role} = Spaces.add_role(c.sam, c.space.id, %{"name" => "Guest"})
      {:ok, _} = Spaces.give_role(c.sam, c.space.id, c.dana.id, role.key)
      {:ok, view, _} = live(c.theirs, meeting_path(meeting))
      assert has_element?(view, "#thread-replies", "Minutes of")
      refute has_element?(view, "#make-issues-#{meeting.id}")
      render_change(view, "make-issues", %{"to" => %{meeting.id => c.ada.id}})
      assert {:ok, %{asked: nil}} = Meetings.get(c.sam, meeting.id)

      open = call(c, [c.ada])
      {:ok, view, _} = live(c.conn, meeting_path(open))
      refute has_element?(view, "#make-issues-#{open.id}")

      for agent <- [c.ada, c.bob], do: {:ok, _} = Spaces.remove(c.sam, c.space.id, agent.id)
      {:ok, view, _} = live(c.conn, meeting_path(meeting))
      assert has_element?(view, "#no-writers-#{meeting.id}")
    end
  end
end
