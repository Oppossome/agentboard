defmodule Agentboard.EscalationTest do
  @moduledoc "Who gets involved: agents that are asked, people who follow it, and automations."
  use Agentboard.DataCase
  use Oban.Testing, repo: Agentboard.Repo
  import Agentboard.Fixtures
  alias Agentboard.{Chats, Desk, Events, Issues, Meetings, Questions, Runs, Spaces, Workflow}
  alias Agentboard.Issues.{AnswerTime, Question, WaitAlarm}
  alias Agentboard.Runs.Run
  alias Agentboard.Workflow.Automation
  alias Agentboard.Workflows

  setup do
    [sam, dana] = [owner(name: "sam"), person(name: "dana")]
    ada = agent(name: "ada", model: "a/model")
    rex = agent(name: "rex", model: "a/model", job: "Reviewer")
    space = space(sam, :open, [dana, ada, rex])
    %{sam: scope(sam), dana: scope(dana), ada: ada, rex: rex, space: space}
  end

  defp next(c), do: Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)

  defp next(c, kind) do
    assert {%{kind: ^kind}, scope} = next(c)
    scope
  end

  defp now(c, number \\ 1) do
    {:ok, found} = Issues.get(c.sam, c.space.id, number)
    found
  end

  defp commit(letter) do
    files = [%{"path" => "lib/a.ex", "added" => 1, "removed" => 0, "patch" => "+1"}]
    commit = String.duplicate(letter, 40)
    %{commit: commit, branch: "agentboard/as-1", files: files, paths: ["lib/a.ex"]}
  end

  defp automate(c, attrs) do
    {:ok, %{workflow: flow, version: version}} = Workflows.get(c.sam, c.space.id)
    {:ok, flow} = Workflow.add_automation(flow, struct!(Automation, attrs))
    Workflows.save(c.sam, c.space.id, version, flow)
  end

  defp ask(scope, who),
    do:
      Desk.ask(scope, %{kind: :question, text: "Which?", why: "", options: ["A", "B"], who: who})

  describe "an agent asks another agent" do
    setup c do
      issue(c.space)
      %{scope: next(c, :work)}
    end

    test "by its role, which can bring a new one", c do
      assert {:ok, %{to_id: to}} = ask(c.scope, "@engineer")
      assert Repo.get!(Agentboard.Members.Member, to).name == "engineer-1"
      scope = next(c, :advise)
      assert {:ok, _} = Desk.advise(scope, "A")
      assert {:ok, %{to_id: to}} = c |> next(:work) |> ask("Reviewer")
      assert to == c.rex.id
    end

    test "which answers, also while it works on something else", c do
      assert {:error, {:not_here, "eve"}} = ask(c.scope, "eve")
      assert {:error, {:not_here, "ada"}} = ask(c.scope, "ada")
      assert {:ok, %{to_id: to, due: due}} = ask(c.scope, "@rex")
      assert to == c.rex.id
      assert DateTime.diff(due, DateTime.utc_now(), :minute) in 58..60
      # No person has to do anything.
      {:ok, board} = Issues.board(c.sam, c.space.id)
      assert Enum.empty?(board.asking)
      assert [] = Questions.waiting(c.sam)

      scope = next(c, :advise)
      refute next(c)
      assert {:ok, %{files: :read, commands: :none, ask: [], meet: false}} = Desk.tools(scope)
      assert {:ok, %{question: question, issue: %{title: "Work"}}} = Desk.brief(scope)
      assert %{from: "ada", text: "Which?", options: ["A", "B"]} = question
      assert {:ok, _} = Desk.advise(scope, "B, because")
      assert {:error, :forbidden} = Desk.advise(scope, "A")

      scope = next(c, :work)
      assert {:ok, %{answers: [answer]}} = Desk.brief(scope)
      assert %{answer: "B, because", by: "rex", asked_by: "ada"} = answer
    end

    test "which passes it on to a person, with the reason", c do
      {:ok, question} = ask(c.scope, "rex")
      assert {:ok, _} = c |> next(:advise) |> Desk.pass_question("I can't know that")
      assert [%{id: id, due: due}] = Questions.waiting(c.sam)
      assert id == question.id
      # From now on it's like any other question to a person.
      assert DateTime.diff(due, DateTime.utc_now(), :hour) in 3..4
      {:ok, [given | _]} = Events.about(c.sam, c.space.id, now(c).issue.id)
      assert %{kind: "issue.question_given", body: %{"reason" => "I can't know that"}} = given
    end

    test "and a person gets it if it's silent, stopped or fails", c do
      {:ok, question} = ask(c.scope, "rex")
      args = %{"question" => question.id, "due" => DateTime.to_iso8601(question.due)}
      scope = next(c, :advise)
      assert :ok = perform_job(AnswerTime, args)
      refute Desk.alive?(scope)
      assert %{to_id: to} = Repo.reload!(question)
      assert to == c.sam.member.id
      # The time of the agent isn't that of the person.
      assert :ok = perform_job(AnswerTime, args)
      assert %{state: :open} = Repo.reload!(question)

      # A person can let an agent answer, and follows it.
      assert {:ok, [%{name: "rex"}]} = Questions.agents(c.sam, question.id)
      assert {:ok, _} = Questions.give(c.sam, question.id, c.rex.id)
      assert [%{id: id, to: %{name: "rex"}}] = Questions.asked(c.sam)
      assert id == question.id
      {run, _} = next(c)
      assert :ok = Runs.stop(c.sam, run.id)
      assert [_] = Questions.waiting(c.sam)
      assert [] = Questions.asked(c.sam)

      {:ok, _} = Questions.give(c.sam, question.id, c.rex.id)

      for _ <- 1..3 do
        c |> next(:advise) |> Desk.give_up(:failed, "No answer")

        Repo.update_all(from(r in Run, where: r.state == :failed),
          set: [ended_at: ~U[2026-01-01 00:00:00.000000Z]]
        )
      end

      assert [%{id: ^id}] = Questions.waiting(c.sam)
    end

    test "but only a person allows something", c do
      command = %{kind: :command, text: "May I?", why: "", words: ["make"], who: "rex"}
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{commands: :list})
      assert {:ok, %{to_id: to} = question} = Desk.ask(c.scope, command)
      assert to == c.sam.member.id
      assert {:ok, []} = Questions.agents(c.sam, question.id)
      assert {:error, :not_found} = Questions.give(c.sam, question.id, c.rex.id)
    end
  end

  describe "a person asks" do
    test "about an issue, which doesn't wait, and follows it until it's read", c do
      issue = issue(c.space)
      assert {:ok, able} = Questions.able(c.sam, c.space.id)
      assert Enum.map(able, & &1.name) == ["dana", "ada", "rex"]

      assert {:error, :not_found} =
               Questions.ask(c.sam, {:issue, issue.id}, c.sam.member.id, "Hm?")

      assert {:error, :invalid} = Questions.ask(c.sam, {:issue, issue.id}, c.dana.member.id, " ")
      assert {:ok, question} = Questions.ask(c.sam, {:issue, issue.id}, c.dana.member.id, "Why?")
      assert %{holds: false, due: nil} = question
      assert [%{issue: %{ref: "ASP-1"}}] = Questions.waiting(c.dana)
      assert [_] = Questions.asked(c.sam)

      # Ada goes on, and moving the issue doesn't end the question.
      c |> next(:work) |> Desk.hand_in(commit("a"))
      {:ok, _} = Questions.give(c.dana, question.id, c.rex.id)
      assert [_] = Questions.asked(c.dana)
      {:ok, _} = c |> next(:advise) |> Desk.advise("Because")

      # The answer is for whoever asked.
      assert [] = Questions.asked(c.dana)
      assert [%{answer: "Because", answered_by: %{name: "rex"}}] = Questions.asked(c.sam)
      assert {:error, :forbidden} = Questions.close(scope(c.ada), question.id)
      assert :ok = Questions.close(c.sam, question.id)
      assert [] = Questions.asked(c.sam)

      assert {:ok, %{answers: [%{answer: "Because", asked_by: "sam"}]}} =
               c |> next(:review) |> Desk.brief()
    end

    test "in a thread, and the question stays there", c do
      chat = general(c.space)
      {:ok, _} = Chats.post(c.dana, chat.id, Ecto.UUID.generate(), "Blue or red?")
      {:ok, [%{number: number}], _} = Chats.recent(c.dana, chat.id)
      about = {:chat, chat.id, number}
      assert {:ok, _} = Questions.ask(c.dana, about, c.rex.id, "Which one?")
      assert {:error, :not_found} = Questions.ask(c.dana, {:chat, chat.id, 1}, c.rex.id, "Which?")
      scope = next(c, :advise)
      assert {:ok, %{question: %{from: "dana"}, messages: messages}} = Desk.brief(scope)
      assert [%{text: "Blue or red?"}] = messages
      {:ok, _} = Desk.advise(scope, "Blue")

      assert {:ok, [%{message_number: ^number, answer: "Blue"}]} =
               Questions.in_chat(c.sam, chat.id)

      {:ok, events} = Events.recent(c.sam, c.space.id)
      assert ["question.answered", "question.asked" | _] = Enum.map(events, & &1.kind)
    end

    test "and gets the reason if nobody else can answer", c do
      {:ok, _} = Spaces.remove(c.sam, c.space.id, c.dana.member.id)
      {:ok, question} = Questions.ask(c.sam, {:issue, issue(c.space).id}, c.rex.id, "Why?")
      next(c, :advise) |> Desk.pass_question("No idea")
      assert %{state: :answered, answer: "No idea"} = Repo.reload!(question)
    end

    test "someone else to decide about a review, and follows that", c do
      issue(c.space)
      c |> next(:work) |> Desk.hand_in(nil)
      %{issue: issue} = now(c)
      assert issue.reviewer_id == c.sam.member.id
      {:ok, _} = Issues.ask_someone(c.sam, issue.id, c.dana.member.id)
      assert [%{reviewer: %{name: "dana"}}] = Issues.passed_on(c.sam)
      assert [] = Issues.passed_on(c.dana)
      {:ok, _} = Issues.ask_someone(c.sam, issue.id, c.sam.member.id)
      assert [] = Issues.passed_on(c.sam)
      {:ok, _} = Issues.ask_someone(c.sam, issue.id, c.dana.member.id)
      {:ok, _} = Issues.result(c.dana, issue.id, issue.turn, :passed)
      assert [] = Issues.passed_on(c.sam)
    end
  end

  describe "an automation" do
    test "needs something to ask, and someone who waits for it", c do
      ask = %{on: :enter, at: "review", action: :ask, text: "Is it safe?"}
      assert {:error, {:problems, _}} = automate(c, %{ask | text: " "})
      assert {:error, {:problems, _}} = automate(c, %{ask | at: "ready"})
      assert {:error, {:problems, _}} = automate(c, %{ask | on: :pass})
      assert {:error, {:problems, _}} = automate(c, %{ask | on: :stuck, at: "build"})

      assert {:error, {:problems, _}} =
               automate(c, %{on: :enter, at: "build", action: :tell, text: "x"})

      assert {:ok, _} = automate(c, ask)
    end

    test "asks an agent when work arrives, and the work waits", c do
      {:ok, _} =
        automate(c, %{on: :enter, at: "build", action: :ask, job: "Reviewer", text: "Any traps?"})

      issue(c.space)
      # Ada takes it, which asks already.
      refute next(c)
      scope = next(c, :advise)
      assert {:ok, %{question: %{text: "Any traps?", from: "ada"}}} = Desk.brief(scope)
      refute next(c)
      {:ok, _} = Desk.advise(scope, "Mind the gap")
      scope = next(c, :work)
      assert {:ok, %{answers: [%{asked_by: "an automation", by: "rex"}]}} = Desk.brief(scope)
      {:ok, events} = Events.about(c.sam, c.space.id, now(c).issue.id)
      assert %{actor: nil} = Enum.find(events, &(&1.kind == "issue.asked"))
    end

    test "asks a person before a review, and it still needs the review", c do
      {:ok, _} = automate(c, %{on: :enter, at: "review", action: :ask, text: "Wanted?"})
      issue(c.space)
      c |> next(:work) |> Desk.hand_in(commit("a"))
      refute next(c)
      assert [%{text: "Wanted?", due: nil} = question] = Questions.waiting(c.sam)
      {:ok, _} = Questions.answer(c.sam, question.id, "Yes, approved")
      assert %{issue: %{waiting: :review}} = now(c)
      scope = next(c, :review)
      assert {:ok, %{answers: [%{answer: "Yes, approved"}]}} = Desk.brief(scope)
      {:ok, _} = Desk.reviewed(scope, {:failed, ["No"]})

      # Only once for whoever has it.
      c |> next(:work) |> Desk.hand_in(commit("b"))
      next(c, :review)
    end

    test "calls a meeting when it's stuck, and a person decides the next time", c do
      {:ok, _} =
        automate(c, %{on: :stuck, at: "review", action: :meet, job: "Reviewer", text: "What now?"})

      issue(c.space)

      for letter <- ~w(a b c) do
        c |> next(:work) |> Desk.hand_in(commit(letter))
        c |> next(:review) |> Desk.reviewed({:failed, ["No test"]})
      end

      # It's with Ada again, and waits for the meeting.
      assert %{issue: %{waiting: nil, stage: "build", meetings: [meeting]}} = now(c)
      assert %{by_id: nil, why: "- No test", title: "ASP-1 Work"} = meeting

      # Nobody wrote the message that opens it, and it's new to everyone.
      assert {:ok, [%{actor: nil} = top], _} = Chats.recent(c.sam, general(c.space).id)
      assert top.number == meeting.message_number
      assert [%{count: 1}] = Chats.unread(c.sam)
      assert Enum.map(meeting.seats, & &1.member.name) == ["ada", "rex"]
      {:ok, _} = c |> next(:turn) |> Desk.speak(:proposed, "Write one")
      {:ok, _} = c |> next(:turn) |> Desk.speak(:agreed, "")

      scope = next(c, :work)
      assert {:ok, %{meetings: [%{results: [%{result: "Write one"}]}]}} = Desk.brief(scope)
      Desk.hand_in(scope, commit("d"))
      scope = next(c, :review)
      assert {:ok, %{meetings: [_]}} = Desk.brief(scope)
      Desk.reviewed(scope, {:failed, ["Still none"]})
      assert %{issue: %{waiting: :stuck, reviewer: %{name: "sam"}}} = now(c)
    end

    test "asks a person in place of a meeting that nobody could hold", c do
      {:ok, _} = automate(c, %{on: :fail, at: "review", action: :meet, text: "What now?"})
      issue(c.space)
      # A person checks it then, and an agent doesn't meet alone.
      role("Reviewer", model: nil)
      c |> next(:work) |> Desk.hand_in(commit("a"))
      %{issue: issue} = now(c)
      {:ok, _} = Issues.result(c.sam, issue.id, issue.turn, {:failed, ["No"]})
      assert {:ok, []} = Meetings.in_chat(c.sam, general(c.space).id)
      assert [%{text: "What now?", why: "- No"}] = Questions.waiting(c.sam)
    end

    test "asks when something waits for long, and never approves it", c do
      {:ok, _} = automate(c, %{on: :wait, at: "build", action: :ask, text: "Still on it?"})
      %{id: id} = issue = taken(c.space, c.dana.member)
      job = %{"issue" => id, "turn" => issue.turn}
      assert_enqueued(worker: WaitAlarm, args: job)
      assert :ok = perform_job(WaitAlarm, job)
      assert :ok = perform_job(WaitAlarm, job)
      assert [%{member_id: dana}] = Repo.all(Question)
      assert dana == c.dana.member.id
      assert [_] = Questions.waiting(c.sam)
      # She waits for the answer as well, and sees it.
      assert [_] = Questions.asked(c.dana)
      assert %{issue: %{stage: "build", claim: %{until: nil}}} = now(c)
    end
  end

  describe "speaking up" do
    setup c do
      chat = general(c.space)
      {:ok, _} = Chats.change(c.sam, chat.id, %{speak_up: true})
      %{chat: chat}
    end

    defp said(c, text, minutes \\ 5) do
      {:ok, _} = Chats.post(c.sam, c.chat.id, Ecto.UUID.generate(), text)
      at = DateTime.add(DateTime.utc_now(), -minutes, :minute)
      # Events never change, so only the test can make one older.
      Repo.query!("SET LOCAL session_replication_role = replica")
      newest = from e in Events.Event, where: e.kind == "message.posted", select: max(e.number)
      Repo.update_all(from(e in Events.Event, where: e.number in subquery(newest)), set: [at: at])
      Repo.query!("SET LOCAL session_replication_role = origin")
    end

    test "happens once people are quiet, under what they said, or not at all", c do
      said(c, "Is the test slow?", 0)
      refute next(c)
      said(c, "Very slow")
      ada = next(c, :listen)
      rex = next(c, :listen)
      refute next(c)
      assert {:ok, %{files: :read, commands: :none}} = Desk.tools(ada)
      assert {:ok, %{can_propose: false, messages: messages}} = Desk.brief(ada)
      assert %{text: "Very slow"} = List.last(messages)
      assert :ok = Desk.speak_up(ada, "It waits for the network")
      # Someone spoke already, and that isn't a reason to start again.
      assert {:error, :moved} = Desk.speak_up(rex, "It waits")
      assert :ok = Desk.stay_silent(rex)
      refute next(c)
      {:ok, messages, _} = Chats.recent(c.sam, c.chat.id)

      assert {_, [%{body: %{"spoke_up" => true}}]} =
               thread(c.sam, c.chat.id, List.last(messages).number)
    end

    test "never in other chats, long afterwards, or when an agent was mentioned", c do
      said(c, "Old news", 90)
      refute next(c)
      said(c, "@rex what do you think?")
      assert {%{kind: :answer}, _} = next(c)
      refute next(c)
      {:ok, _} = Chats.change(c.sam, c.chat.id, %{speak_up: false})
      said(c, "Hello")
      refute next(c)
    end

    test "only so many times a day, and only if its role allows it", c do
      {:ok, _} = Agentboard.AgentRoles.allow(c.sam, "Reviewer", "speak_up", false)
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{speak: 1})
      said(c, "One")
      assert :ok = c |> next(:listen) |> Desk.speak_up("First")
      said(c, "Two")
      refute next(c)
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{speak: 2})
      scope = next(c, :listen)
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{speak: 0})
      assert {:error, :forbidden} = Desk.speak_up(scope, "Second")
      assert {:error, _} = Spaces.change_settings(c.sam, c.space.id, %{speak: 99})
    end
  end
end
