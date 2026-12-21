defmodule Agentboard.MeetingsTest do
  @moduledoc "Meetings of people and agents, in the threads of chats."
  use Agentboard.DataCase
  use Oban.Testing, repo: Agentboard.Repo
  import Agentboard.Fixtures
  alias Agentboard.{Accounts, AgentRoles}
  alias Agentboard.{Chats, Desk, Events, Issues, Meetings, Plans, Questions, Runs, Spaces}
  alias Agentboard.Meetings.TurnTime
  alias Agentboard.Runs.Run

  setup do
    [sam, dana] = [owner(name: "sam"), person(name: "dana")]
    ada = agent(name: "ada", model: "a/model")
    bob = agent(name: "bob", model: "a/model", job: "Reviewer")
    space = space(sam, :open, [dana, ada, bob])
    %{sam: scope(sam), dana: scope(dana), ada: ada, bob: bob, space: space}
  end

  defp next(c), do: Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)

  # The next run, which has to be the turn of this agent.
  defp turn(c, agent) do
    assert {%{kind: :turn} = run, scope} = next(c)
    assert run.member_id == agent.id
    scope
  end

  defp call(c, members, attrs \\ %{}) do
    attrs =
      Map.merge(%{"title" => "Colors", "items" => ["Which color?", "Which size?"]}, attrs)

    Meetings.call(c.sam, c.space.id, Map.put(attrs, "members", Enum.map(members, & &1.id)))
  end

  defp now(c, meeting) do
    {:ok, found} = Meetings.get(c.sam, meeting.id)
    found
  end

  # Says something in the thread of a meeting.
  defp say(who, meeting, text, id \\ Ecto.UUID.generate()),
    do: Chats.post(who, meeting.chat_id, id, text, meeting.message_number)

  # What is in its thread, as who said it and what it was.
  defp talk(c, meeting) do
    {top, replies} = thread(c.sam, meeting.chat_id, meeting.message_number)
    for m <- [top | replies], do: {m.actor && m.actor.name, m.body["what"]}
  end

  defp in_chat(c, meeting), do: Meetings.in_chat(c.dana, meeting.chat_id)
  defp in_thread(c, m), do: Meetings.in_thread(c.dana, m.chat_id, m.message_number)

  defp kinds(c) do
    {:ok, events} = Events.recent(c.sam, c.space.id)
    Enum.map(events, & &1.kind)
  end

  # Ada has an issue, and calls a meeting about it.
  defp between(c, items \\ ["Which color?"]) do
    issue = issue(c.space)
    {%{kind: :work} = run, scope} = next(c)
    attrs = %{title: "Colors", why: "TOKEN=abcdefgh1 and more", items: items, with: ["@Bob"]}
    {:ok, meeting} = Desk.call_meeting(scope, attrs)
    assert %{state: :finished} = Repo.reload!(run)
    %{issue: issue, meeting: meeting}
  end

  describe "a meeting between agents" do
    test "settles what all of them agree on, and its issue waits for that", c do
      %{issue: issue, meeting: meeting} = between(c)
      assert "TOKEN=[removed]" <> _ = meeting.why
      {:ok, %{issue: %{claim: claim}}} = Issues.get(c.sam, c.space.id, issue.number)
      assert claim.until == nil
      {:ok, board} = Issues.board(c.sam, c.space.id)
      assert MapSet.member?(board.meeting, issue.id)
      refute MapSet.member?(board.asking, issue.id)

      # Ada called it, so she speaks first. She does nothing else in the meantime.
      ada = turn(c, c.ada)
      refute next(c)
      assert {:ok, %{files: :read, commands: :none, ask: []}} = Desk.tools(ada)
      assert {:ok, brief} = Desk.brief(ada)
      assert %{issue: %{title: "Work"}, commit: nil, said: []} = brief
      assert %{now: "Which color?", proposal: nil, turns_left: 12} = brief.meeting
      assert {:error, :no_proposal} = Desk.speak(ada, :agreed, "")
      assert {:error, :invalid} = Desk.speak(ada, :said, " ")
      assert {:ok, _} = Desk.speak(ada, :said, "I like blue")
      assert {:error, :forbidden} = Desk.speak(ada, :said, "And red")

      assert {:ok, _} = c |> turn(c.bob) |> Desk.speak(:proposed, "Blue")
      ada = turn(c, c.ada)
      assert {:ok, %{meeting: %{proposal: "Blue", agreed: ["bob"]}, said: said}} = Desk.brief(ada)
      assert [%{from: "ada", what: "said"}, %{from: "bob", what: "proposed"}] = said
      assert {:ok, %{state: :ended}} = Desk.speak(ada, :agreed, "Yes")

      # All of it is a thread in General, where everyone can read it.
      assert %{meeting: meeting, marks: marks, question: nil, minutes: minutes} = now(c, meeting)
      assert ["meeting.called", "meeting.settled"] = Enum.map(marks, & &1.kind)
      assert meeting.chat_id == general(c.space).id

      assert [
               {"ada", "opened"},
               {"ada", "said"},
               {"bob", "proposed"},
               {"ada", "agreed"},
               {"ada", "minutes"}
             ] = talk(c, meeting)

      assert {%{body: %{"text" => "TOKEN=[removed]" <> _}}, replies} =
               thread(c.sam, meeting.chat_id, meeting.message_number)

      assert List.last(replies).number == minutes

      assert [%{"result" => "Blue", "by" => nil}] = meeting.items
      assert ["issue.released" | _] = ["issue.released" | kinds(c)]
      assert ["meeting.ended", "meeting.settled", "meeting.called" | _] = kinds(c)
      {:ok, about} = Events.about(c.sam, c.space.id, issue.id)
      assert "meeting.settled" in Enum.map(about, & &1.kind)

      # She goes on, and knows what came of it. What they said mentions nobody.
      {:ok, %{issue: %{claim: claim}}} = Issues.get(c.sam, c.space.id, issue.number)
      assert claim.until
      assert {%{kind: :work}, scope} = next(c)
      assert {:ok, %{meetings: [%{ended: true, results: results}]}} = Desk.brief(scope)
      assert results == [%{point: "Which color?", result: "Blue"}]
      assert Chats.mentions(c.sam) == []
      refute Repo.exists?("mentions")
    end

    test "asks a person if they don't agree, and that decides it", c do
      %{meeting: meeting, issue: issue} = between(c, ["Which color?", "Which size?"])
      {:ok, _} = c |> turn(c.ada) |> Desk.speak(:proposed, "Blue")
      assert {:ok, _} = c |> turn(c.bob) |> Desk.let_decide("She wants blue, and I want red")
      refute next(c)

      assert %{question: %{due: nil} = question} = now(c, meeting)

      assert [%{text: "Which color?", options: ["Blue"], meeting: %{title: "Colors"}}] =
               Questions.waiting(c.sam)

      # It's only for people, and an agent can't be asked.
      assert {:ok, []} = Questions.agents(c.sam, question.id)
      assert {:error, :not_found} = Questions.give(c.sam, question.id, c.bob.id)
      assert {:ok, _} = Questions.answer(c.sam, question.id, "Green")

      assert %{meeting: %{items: items, state: :open, proposal: nil}} = now(c, meeting)
      assert [%{"result" => "Green", "by" => "sam"}, %{"text" => "Which size?"}] = items
      assert {%{kind: :turn}, _} = next(c)

      # Nobody needs it once the issue is finished.
      {:ok, _} = Issues.drop(c.sam, issue.id, "No")
      assert %{meeting: %{state: :ended}} = now(c, meeting)
      assert {"ada", "minutes"} = c |> talk(meeting) |> List.last()
      refute Repo.exists?(from r in Run, where: r.state == :running)
    end

    test "ends after a number of turns, and goes on without an agent that is silent", c do
      %{meeting: meeting} = between(c)
      assert meeting.most == 12
      ada = turn(c, c.ada)
      job = %{"meeting" => meeting.id, "turn" => meeting.turn}
      assert_enqueued(worker: TurnTime, args: job)
      assert :ok = perform_job(TurnTime, job)
      refute Desk.alive?(ada)
      # Once is enough.
      assert :ok = perform_job(TurnTime, job)
      assert {:error, :forbidden} = Desk.speak(ada, :said, "Wait")

      for agent <- Enum.take(Stream.cycle([c.bob, c.ada]), 11),
          do: {:ok, _} = c |> turn(agent) |> Desk.speak(:said, "Hm")

      refute next(c)
      assert [%{text: "Which color?", options: []}] = Questions.waiting(c.sam)
    end

    test "can be read by people, who speak in it and end it", c do
      %{meeting: meeting} = between(c)
      assert {:ok, [%{id: id, issue: %{ref: "ASP-1"}}]} = in_chat(c, meeting)
      assert id == meeting.id
      ada = turn(c, c.ada)
      assert {:ok, %{told: []}} = say(c.dana, meeting, "Not red, @bob")
      refute Desk.alive?(ada)

      # Bob reads it on his turn, so he doesn't answer it as well.
      refute Repo.exists?("mentions")
      ada = turn(c, c.ada)
      assert {:ok, %{said: [%{from: "dana", kind: :person, what: "said"}]}} = Desk.brief(ada)
      assert %{meeting: %{seats: [_, _, %{member: %{name: "dana"}}]}} = now(c, meeting)

      assert {:error, :forbidden} = Meetings.finish(c.dana, meeting.id)
      assert {:ok, %{state: :ended}} = Meetings.finish(c.sam, meeting.id)
      assert {:error, :finished} = Meetings.finish(c.sam, meeting.id)
      assert {%{kind: :work}, _} = next(c)

      # The thread goes on without it.
      assert {:ok, %{told: [%{name: "bob"}]}} = say(c.dana, meeting, "Thanks, @bob")
      assert {:ok, [%{id: ^id}]} = in_chat(c, meeting)
    end

    test "someone without a seat can be asked in the thread, and answers there", c do
      eve = agent(name: "eve", model: "a/model", job: "Planner")
      bring_in(c.space, eve)
      %{meeting: meeting} = between(c)
      assert {:ok, %{told: [%{name: "eve"}]}} = say(c.dana, meeting, "@eve what do you think?")
      {:ok, _} = c |> turn(c.ada) |> Desk.speak(:proposed, "Blue")
      assert {%{kind: :answer}, scope} = next(c)
      bob = turn(c, c.bob)
      :ok = Desk.answer(scope, "I like it")

      # That isn't a turn, so it changes nothing for the others. They can read it.
      assert Desk.alive?(bob)
      assert %{meeting: %{said: 1, proposal: "Blue"}} = now(c, meeting)
      assert {:ok, %{said: said}} = Desk.brief(bob)
      assert %{from: "eve", text: "I like it", what: "said"} = List.last(said)

      # It isn't a wish for issues either.
      {:ok, _} = Meetings.finish(c.sam, meeting.id)
      assert %{asked: nil} = now(c, meeting)
    end

    test "an agent in it answers while a person has to decide", c do
      %{meeting: meeting} = between(c)
      {:ok, _} = c |> turn(c.ada) |> Desk.let_decide("Hard")
      assert {:ok, %{told: [%{name: "bob"}]}} = say(c.dana, meeting, "@bob why?")
      assert {%{kind: :answer}, _} = next(c)
    end

    test "needs another agent, an agenda and the permission", c do
      issue(c.space)
      {_, scope} = next(c)
      attrs = %{title: "T", why: "", items: ["Which?"], with: ["bob"]}
      assert {:ok, %{meet: true}} = Desk.tools(scope)
      assert {:error, :no_other_agent} = Desk.call_meeting(scope, %{attrs | with: ["sam"]})
      assert {:error, {:not_here, "eve"}} = Desk.call_meeting(scope, %{attrs | with: ["eve"]})
      assert {:error, :invalid} = Desk.call_meeting(scope, %{attrs | items: [" "]})
      {:ok, _} = AgentRoles.allow(c.sam, "Engineer", "call_meetings", false)
      assert {:ok, %{meet: false}} = Desk.tools(scope)
      assert {:error, :forbidden} = Desk.call_meeting(scope, attrs)
    end

    test "goes on when someone in it can't speak any more", c do
      eve = agent(name: "eve", model: "a/model", job: "Reviewer")
      bring_in(c.space, eve)
      issue(c.space)
      {_, scope} = next(c)
      attrs = %{title: "T", why: "", items: ["Which?"], with: ["bob", "eve"]}
      {:ok, meeting} = Desk.call_meeting(scope, attrs)
      {:ok, _} = c |> turn(c.ada) |> Desk.speak(:proposed, "Blue")
      {:ok, _} = Accounts.close(c.sam, c.bob.id)
      {:ok, _} = c |> turn(eve) |> Desk.speak(:agreed, "")
      assert %{meeting: %{state: :ended, items: [%{"result" => "Blue"}]}} = now(c, meeting)
    end

    test "passes the turn on when a person stops an agent or it fails often", c do
      %{meeting: meeting} = between(c)
      {run, _} = next(c)
      assert [%{run: %{meeting: %{title: "Colors"}}} | _] = Runs.agents(c.sam)
      assert :ok = Runs.stop(c.sam, run.id)

      for _ <- 1..3 do
        scope = turn(c, c.bob)
        :ok = Desk.give_up(scope, :failed, "No answer")

        Repo.update_all(from(r in Run, where: r.state == :failed),
          set: [ended_at: ~U[2026-01-01 00:00:00.000000Z]]
        )
      end

      turn(c, c.ada)
      assert %{meeting: %{said: 2}} = now(c, meeting)
    end
  end

  describe "a meeting with people" do
    test "invites them, and they speak and settle when they like", c do
      {:ok, meeting} = call(c, [c.dana.member, c.ada, c.bob])
      assert [%{id: id}] = Meetings.waiting(c.dana)
      assert [] = Meetings.waiting(c.sam)
      assert {:ok, _} = Meetings.answer(c.dana, id, :joined)
      assert [] = Meetings.waiting(c.dana)

      # It's not the turn of anyone who is a person.
      ada = turn(c, c.ada)
      {:ok, _} = Desk.speak(ada, :proposed, "Blue")
      bob = turn(c, c.bob)

      # What a person says stops whoever was about to speak, and they think again.
      message = Ecto.UUID.generate()
      assert {:ok, _} = say(c.dana, meeting, "Not blue, please", message)
      assert %{meeting: %{turn: turn}} = now(c, meeting)
      assert {:ok, _} = say(c.dana, meeting, "Not blue, please", message)
      assert %{meeting: %{agreed: [], proposal: "Blue", turn: ^turn}} = now(c, meeting)
      refute Desk.alive?(bob)
      assert [{"sam", _}, {"ada", "proposed"}, {"dana", "said"}] = talk(c, meeting)
      {:ok, _} = c |> turn(c.bob) |> Desk.speak(:proposed, "Red")

      assert {:error, :moved} = Meetings.settle(c.dana, id, 2, "Large")
      assert {:ok, _} = Meetings.settle(c.dana, id, 1, "Green")
      assert {:ok, %{state: :ended}} = Meetings.settle(c.dana, id, 2, "Large")

      # The minutes go to the thread, and to everyone who was invited.
      {_, replies} = thread(c.sam, meeting.chat_id, meeting.message_number)
      minutes = List.last(replies)
      assert minutes.number == now(c, meeting).minutes
      assert minutes.actor_id == c.sam.member.id
      assert minutes.body["text"] =~ "**Green**"
      assert [%{state: :ended}] = Meetings.waiting(c.sam)
      assert [] = Meetings.waiting(c.dana)
      assert :ok = Meetings.close(c.sam, id)
      assert [] = Meetings.waiting(c.sam)
    end

    test "with one agent it only speaks after a person did", c do
      {:ok, meeting} = call(c, [c.ada])
      refute next(c)
      {:ok, _} = say(c.sam, meeting, "What do you think?")
      {:ok, _} = c |> turn(c.ada) |> Desk.speak(:proposed, "Blue")
      # Nobody agreed with it yet.
      refute next(c)
      assert %{meeting: %{state: :open, proposal: "Blue"}} = now(c, meeting)
    end

    test "can come from a thread and be about an issue, one at a time", c do
      chat = general(c.space)
      {:ok, _} = Chats.post(c.dana, chat.id, Ecto.UUID.generate(), "Blue or red?")
      {:ok, [%{number: number}], _} = Chats.recent(c.dana, chat.id)
      issue = issue(c.space)
      about = %{"issue" => issue.id, "chat" => chat.id, "message" => number}
      {:ok, meeting} = call(c, [c.bob], about)
      assert {:error, :there_already} = call(c, [c.bob], about)
      assert {:error, :meeting_here} = call(c, [c.bob], Map.delete(about, "issue"))
      assert {:ok, [%{meeting: %{id: id}, minutes: nil}]} = in_thread(c, meeting)
      assert id == meeting.id
      # Without a reason there is nothing to say at the start.
      assert [{"dana", nil}] = talk(c, meeting)
      # Agents leave the issue alone until then.
      refute next(c)
      {:ok, _} = Meetings.finish(c.sam, id)
      assert {_, [%{body: %{"text" => "Minutes of" <> _}}]} = thread(c.dana, chat.id, number)
      assert {%{kind: :work}, _} = next(c)

      # A second one there, with a reason. Who takes part knows what was said before.
      {:ok, second} =
        call(c, [c.ada, c.bob], %{"chat" => chat.id, "message" => number, "why" => "Again"})

      assert [{"dana", nil}, {_, "minutes"}, {"sam", "opened"}] = talk(c, second)
      assert {:ok, [%{meeting: %{id: ^id}}, %{meeting: %{state: :open}}]} = in_thread(c, second)
      assert {:ok, %{before: before, said: []}} = c |> turn(c.ada) |> Desk.brief()
      assert [%{from: "dana", text: "Blue or red?"}, %{text: "Minutes of" <> _}] = before
    end

    test "starts in the chat it's called from, which can't be archived then", c do
      {:ok, design} = Chats.create(c.sam, c.space.id, %{"name" => "Design"})
      {:ok, meeting} = call(c, [c.dana.member], %{"chat" => design.id, "why" => "Hard"})
      assert meeting.chat_id == design.id
      assert {:ok, [%{body: %{"text" => "Hard"}}], _} = Chats.recent(c.dana, design.id)
      assert {:error, :meeting_open} = Chats.archive(c.sam, design.id)
      {:ok, _} = Meetings.finish(c.sam, meeting.id)
      assert {:ok, _} = Chats.archive(c.sam, design.id)
      assert {:error, :archived} = call(c, [c.dana.member], %{"chat" => design.id})
    end

    test "what is said in it doesn't wake agents that listen", c do
      chat = general(c.space)
      {:ok, _} = Chats.change(c.sam, chat.id, %{"speak_up" => true})
      {:ok, meeting} = call(c, [c.dana.member])
      {:ok, _} = say(c.dana, meeting, "Hm")
      quiet()
      refute next(c)

      # Something else in the same chat still does.
      {:ok, _} = Chats.post(c.dana, chat.id, Ecto.UUID.generate(), "What now?")
      quiet()
      assert {%{kind: :listen}, _} = next(c)
    end

    # Everything was said a while ago. Events never change, so only a test can do that.
    defp quiet do
      at = DateTime.add(DateTime.utc_now(), -5, :minute)
      Repo.query!("SET LOCAL session_replication_role = replica")
      Repo.update_all(Events.Event, set: [at: at])
      Repo.query!("SET LOCAL session_replication_role = origin")
    end

    test "needs someone else, and things of the same space", c do
      other = space(c.sam.member)
      assert {:error, :nobody} = call(c, [c.sam.member])
      assert {:error, :nobody} = call(c, [person()])
      assert {:error, :not_found} = call(c, [c.ada], %{"issue" => issue(other).id})

      assert {:error, :not_found} =
               call(c, [c.ada], %{"chat" => general(other).id, "message" => 1})

      assert {:error, :invalid} = call(c, [c.ada], %{"items" => []})
      assert {:error, :invalid} = call(c, [c.ada], %{"title" => ""})
    end

    test "someone who only wants the minutes gets them, and nobody else answers", c do
      {:ok, meeting} = call(c, [c.dana.member])
      assert {:ok, _} = Meetings.answer(c.dana, meeting.id, :minutes)
      eve = person()
      {:ok, _} = Spaces.join(scope(eve), c.space.id)
      assert {:error, :forbidden} = Meetings.answer(scope(eve), meeting.id, :joined)
      {:ok, _} = Meetings.finish(c.sam, meeting.id)
      assert [%{state: :ended}] = Meetings.waiting(c.dana)
    end
  end

  describe "the results as issues" do
    # Bob only reviews, so he can't do it.
    setup c do
      eve = agent(name: "eve", model: "a/model", job: "Planner")
      bring_in(c.space, eve)
      %{eve: eve}
    end

    defp over(c, attrs \\ %{}) do
      {:ok, meeting} = call(c, [c.dana.member], attrs)
      {:ok, _} = Meetings.settle(c.sam, meeting.id, 1, "Green, says @bob")
      {:ok, meeting} = Meetings.finish(c.sam, meeting.id)
      meeting
    end

    defp part(title), do: %{"title" => title, "checklist" => ["It works"]}

    defp answer(c, agent) do
      assert {%{kind: :answer} = run, scope} = next(c)
      assert run.member_id == agent.id
      scope
    end

    test "an agent proposes them under the minutes, and a person approves", c do
      meeting = over(c)
      assert %{asked: nil} = now(c, meeting)
      assert {:ok, %{name: "Engineer"}} = Meetings.make_issues(c.dana, meeting.id, "Engineer")
      assert %{asked: %{waiting?: true, plan: nil}} = now(c, meeting)
      assert {:error, :asked_already} = Meetings.make_issues(c.sam, meeting.id, "Engineer")

      scope = answer(c, c.ada)
      assert %{asked: %{waiting?: true}} = now(c, meeting)
      assert {:ok, %{can_propose: true, messages: messages}} = Desk.brief(scope)
      assert [_, %{text: "Minutes of" <> results}, %{text: "@engineer" <> _}] = messages
      assert results =~ "Green"
      :ok = Desk.answer(scope, "Like this?", {"Two steps", [part("First"), part("Second")]})
      # A name in the results tells nobody.
      refute next(c)

      assert %{asked: %{waiting?: false, plan: plan}} = now(c, meeting)
      assert %{state: :open, to: %{name: "dana"}, parts: [_, _]} = plan
      assert {:ok, %{issues: []}} = Issues.board(c.sam, c.space.id)
      assert {:error, :asked_already} = Meetings.make_issues(c.sam, meeting.id, "Planner")

      # They talk about it, and the new proposal takes its place.
      [chat, top] = [meeting.chat_id, meeting.message_number]
      {:ok, _} = Chats.post(c.sam, chat, Ecto.UUID.generate(), "@ada only one", top)
      scope = answer(c, c.ada)
      assert {:ok, %{proposed: [_, _]}} = Desk.brief(scope)
      :ok = Desk.answer(scope, "So?", {"One step", [part("Only")]})
      assert %{asked: %{plan: %{parts: [%{"title" => "Only"}]} = plan}} = now(c, meeting)

      {:ok, _} = Plans.approve(c.sam, plan.id, plan.version)
      assert {:ok, %{issues: [%{title: "Only"}]}} = Issues.board(c.sam, c.space.id)
      assert %{asked: %{plan: %{state: :approved}}} = now(c, meeting)
      assert {:error, :asked_already} = Meetings.make_issues(c.sam, meeting.id, "Engineer")
    end

    test "those of one meeting don't replace those of another", c do
      [first, second] = [over(c), over(c)]

      for meeting <- [first, second] do
        {:ok, _} = Meetings.make_issues(c.sam, meeting.id, "Engineer")
        scope = answer(c, c.ada)
        assert {:ok, %{proposed: nil}} = Desk.brief(scope)
        :ok = Desk.answer(scope, "So?", {"Why", [part(meeting.id)]})
      end

      for meeting <- [first, second] do
        id = meeting.id
        assert %{asked: %{plan: %{state: :open, parts: [%{"title" => ^id}]}}} = now(c, meeting)
      end
    end

    test "can be asked for again when nothing came of it or nobody wanted them", c do
      meeting = over(c)
      {:ok, _} = Meetings.make_issues(c.sam, meeting.id, "Engineer")
      :ok = c |> answer(c.ada) |> Desk.answer("There is nothing to do")
      assert %{asked: %{waiting?: false, plan: nil}} = now(c, meeting)

      {:ok, _} = Meetings.make_issues(c.sam, meeting.id, "Planner")
      :ok = c |> answer(c.eve) |> Desk.answer("So?", {"Why", [part("First")]})
      %{asked: %{plan: plan}} = now(c, meeting)
      {:ok, _} = Plans.decline(c.sam, plan.id, plan.version)
      assert {:ok, _} = Meetings.make_issues(c.sam, meeting.id, "Engineer")
      assert %{asked: %{agent: %{name: "ada"}, waiting?: true, plan: nil}} = now(c, meeting)
    end

    test "also after a meeting that only had agents in it", c do
      %{meeting: meeting, issue: issue} = between(c)
      {:ok, _} = c |> turn(c.ada) |> Desk.speak(:proposed, "Blue")
      {:ok, _} = c |> turn(c.bob) |> Desk.speak(:agreed, "Yes")
      {:ok, _} = Meetings.make_issues(c.sam, meeting.id, "Planner")
      {_, replies} = thread(c.sam, meeting.chat_id, meeting.message_number)
      assert [%{body: %{"text" => minutes}}, wish] = Enum.take(replies, -2)
      assert minutes =~ "**Blue**"
      {:ok, %{issue: %{ref: ref}}} = Issues.get(c.sam, c.space.id, issue.number)
      assert wish.body["text"] =~ "It was about #{ref}."
    end

    test "go to the thread that the meeting came from", c do
      chat = general(c.space)
      {:ok, _} = Chats.post(c.dana, chat.id, Ecto.UUID.generate(), "Blue or red?")
      {:ok, [%{number: number}], _} = Chats.recent(c.dana, chat.id)
      meeting = over(c, %{"chat" => chat.id, "message" => number})
      {:ok, _} = Meetings.make_issues(c.sam, meeting.id, "Engineer")

      assert {_, [_minutes, %{body: %{"mentions" => ["ada", "engineer"]}}]} =
               thread(c.sam, chat.id, number)
    end

    test "can be asked for while the next meeting goes on in the same thread", c do
      first = over(c)
      place = %{"chat" => first.chat_id, "message" => first.message_number}
      {:ok, second} = call(c, [c.ada, c.bob], place)
      %{meeting: %{turn: turn}} = now(c, second)
      # Ada has a seat there, and still has to hear of it. It isn't said in the meeting.
      {:ok, _} = Meetings.make_issues(c.sam, first.id, "Engineer")
      assert %{meeting: %{turn: ^turn}, asked: nil} = now(c, second)
      assert %{asked: %{waiting?: true}} = now(c, first)
    end

    test "need a person who may, an agent that can, and a result", c do
      {:ok, open} = call(c, [c.dana.member])
      assert {:error, :not_over} = Meetings.make_issues(c.sam, open.id, "Engineer")
      {:ok, _} = Meetings.finish(c.sam, open.id)
      assert {:error, :nothing_settled} = Meetings.make_issues(c.sam, open.id, "Engineer")

      meeting = over(c)

      assert {:ok, [%{name: "Planner"}, %{name: "Engineer"}]} =
               Meetings.writers(c.sam, c.space.id)

      assert {:error, :forbidden} = Meetings.make_issues(scope(c.ada), meeting.id, "Planner")
      assert {:error, :not_found} = Meetings.make_issues(c.sam, meeting.id, "Reviewer")
      assert {:error, :forbidden} = Meetings.make_issues(scope(person()), meeting.id, "Engineer")
    end
  end
end
