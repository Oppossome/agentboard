defmodule AgentboardWeb.MeetingsLiveTest do
  @moduledoc "Meetings and questions on the pages, for the people who take part or read along."
  use AgentboardWeb.ConnCase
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
      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/meetings")
      assert has_element?(view, "#no-meetings")
      view |> element("#call-meeting") |> render_click()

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

      assert has_element?(view, ".agenda li.now", "Which color?")
      assert has_element?(view, "#menu-meetings[aria-current]")

      {:ok, [meeting]} = Meetings.now(c.sam, c.space.id)
      {:ok, inbox, _} = live(c.theirs, ~p"/?show=meetings")
      assert has_element?(inbox, "#invited-#{meeting.id}", "Colors")
      assert has_element?(inbox, "#rail-inbox .num", "1")
      inbox |> element("#invited-#{meeting.id} button") |> render_click()
      assert has_element?(inbox, "#inbox-empty")
    end

    test "people speak and settle it, agents take turns, and the minutes stay", c do
      meeting = call(c, [c.dana, c.ada])
      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/meetings/#{meeting.id}")
      {:ok, theirs, _} = live(c.theirs, ~p"/spaces/#{c.space.id}/meetings/#{meeting.id}")
      refute has_element?(view, "#invitation")
      refute has_element?(theirs, "#finishing")
      theirs |> element("#join") |> render_click()
      refute has_element?(theirs, "#invitation")

      theirs |> form("#speak", message: %{text: "I like green"}) |> render_submit()
      assert has_element?(view, "#meeting-messages .msg", "I like green")
      assert has_element?(view, "#turn", "ada")
      # Only the box is empty again.
      refute has_element?(theirs, "#speak input[value='I like green']")

      {:ok, _} = Desk.speak(turn(c), :proposed, "Green")
      assert has_element?(view, "#proposal", "Green")

      view |> element("#settling") |> render_click()
      assert has_element?(view, "#settle-form textarea", "Green")
      view |> form("#settle-form", settle: %{result: "Dark green"}) |> render_submit()
      assert has_element?(theirs, ".settled", "Dark green")
      assert has_element?(theirs, ".agenda li.now", "Which size?")

      view |> element("#finishing") |> render_click()
      view |> element("#confirm-finish button.danger") |> render_click()
      assert has_element?(theirs, "#minutes li", "Not settled")
      refute has_element?(theirs, "#speak")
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
        view |> element("#call-meeting") |> render_click() |> follow_redirect(c.conn)

      attrs = %{title: "Colors", items: "Which color?", members: [c.dana.id]}

      {:ok, room, _} =
        form
        |> form("#meeting-form", meeting: attrs)
        |> render_submit()
        |> follow_redirect(c.conn)

      {:ok, view, _} = live(c.conn, at)
      assert has_element?(view, "#meeting-now", "Colors")
      assert has_element?(view, "#thread .nowbox", "Colors")
      room |> element("#settling") |> render_click()
      room |> form("#settle-form", settle: %{result: "Green"}) |> render_submit()
      refute has_element?(view, "#meeting-now")
      assert has_element?(view, "#thread-replies", "Minutes of")
    end

    test "nobody calls one, joins or sees it whose role or space doesn't allow it", c do
      meeting = call(c, [c.ada])
      {:ok, hidden} = Spaces.create(c.sam, %{name: "Hidden", access: :private})

      for path <- ["", "/new", "/#{meeting.id}"], space <- [hidden.id] do
        assert {:error, {:live_redirect, %{to: "/spaces"}}} =
                 live(c.theirs, ~p"/spaces/#{space}/meetings" <> path)
      end

      stranger = log_in(build_conn(), person(name: "eve"))
      {:ok, view, _} = live(stranger, ~p"/spaces/#{c.space.id}/meetings/#{meeting.id}")

      for id <- ~w(speak settling finishing call-meeting),
          do: refute(has_element?(view, "##{id}"))

      to = ~p"/spaces/#{c.space.id}/meetings"
      assert {:error, {:live_redirect, %{to: ^to}}} = live(stranger, to <> "/new")
      assert {:error, {:live_redirect, %{to: ^to}}} = live(stranger, to <> "/nothing")
    end
  end

  describe "a meeting between agents" do
    test "can be read along, shows on its issue, and a person decides if they can't agree", c do
      {issue, meeting} = between(c)
      {:ok, board, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{issue.number}")
      assert has_element?(board, "#card-1 .chip", "In a meeting")
      assert has_element?(board, "#panel #meeting-#{meeting.id}", "Meeting now: Colors")
      refute has_element?(board, "#agent-now")
      refute has_element?(board, "#call-meeting")

      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/between")
      {:ok, _} = Desk.speak(turn(c), :said, "Green is calm")
      assert has_element?(view, "#meeting-messages .msg", "Green is calm")
      refute has_element?(view, "#speak")
      refute has_element?(view, "#settling")
      {:ok, general, _} = live(c.conn, ~p"/spaces/#{c.space.id}")
      refute has_element?(general, "#meeting-now")

      {:ok, _} = Desk.let_decide(turn(c), "Both are fine")
      {:ok, inbox, _} = live(c.conn, ~p"/")
      assert has_element?(inbox, "a.row[href$='/meetings/#{meeting.id}']", "Which color?")
      view |> form(".own-answer", answer: %{text: "Green"}) |> render_submit()
      assert has_element?(view, "#minutes", "Green")
      assert has_element?(board, "#panel .meeting-results", "Green")
      assert has_element?(board, "#agent-now")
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
      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/meetings/#{meeting.id}")
      assert has_element?(view, "#make-issues option", "Ask ada")
      view |> form("#make-issues", member: c.ada.id) |> render_change()
      assert has_element?(view, "#asked-for-issues", "ada")
      refute has_element?(view, "#make-issues")

      {%{kind: :answer}, scope} = next(c)
      parts = [%{"title" => "Paint it"}, %{"title" => "Show it"}]
      :ok = Desk.answer(scope, "Like this?", {"Two steps", parts})
      {:ok, %{asked: %{plan: plan} = asked}} = Meetings.get(c.sam, meeting.id)
      assert has_element?(view, "#plan-#{plan.id}", "Paint it")
      refute has_element?(view, "#asked-for-issues")

      # It's the same one under the minutes in the chat.
      path = ~p"/spaces/#{c.space.id}/chats/#{asked.chat_id}?at=#{asked.number}"
      assert has_element?(view, "#issues-from-it a[href='#{path}']")
      {:ok, chat, _} = live(c.theirs, path)
      assert has_element?(chat, "#plan-#{plan.id}", "Paint it")

      who = %{plan.id => %{plan.version => %{"1" => c.dana.id}}}
      view |> form("#who-#{plan.id}-1", who: who) |> render_change()
      view |> element("#remove-#{plan.id}-2") |> render_click()
      view |> element("#approve-#{plan.id}") |> render_click()
      assert {:ok, %{issues: [%{title: "Paint it"}]}} = Issues.board(c.sam, c.space.id)
      refute has_element?(view, "#approve-#{plan.id}")
      refute has_element?(view, "#make-issues")
    end

    test "a guest can't ask, and neither can anyone before it's over or without an agent", c do
      meeting = over(c)
      {:ok, role} = Spaces.add_role(c.sam, c.space.id, %{"name" => "Guest"})
      {:ok, _} = Spaces.give_role(c.sam, c.space.id, c.dana.id, role.key)
      {:ok, view, _} = live(c.theirs, ~p"/spaces/#{c.space.id}/meetings/#{meeting.id}")
      assert has_element?(view, "#minutes")
      refute has_element?(view, "#make-issues")
      render_change(view, "make-issues", %{"member" => c.ada.id})
      assert {:ok, %{asked: nil}} = Meetings.get(c.sam, meeting.id)

      open = call(c, [c.ada])
      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/meetings/#{open.id}")
      refute has_element?(view, "#make-issues")

      for agent <- [c.ada, c.bob], do: {:ok, _} = Spaces.remove(c.sam, c.space.id, agent.id)
      {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/meetings/#{meeting.id}")
      assert has_element?(view, "#no-writers")
    end
  end
end
