defmodule Agentboard.QuestionsTest do
  @moduledoc "What agents ask people while they work, and what the answers allow."
  use Agentboard.DataCase
  use Oban.Testing, repo: Agentboard.Repo
  import Agentboard.Fixtures
  alias Agentboard.{Desk, Events, Issues, Jobs, Questions, Spaces}
  alias Agentboard.Issues.{AnswerTime, Claim, Question}

  setup do
    [sam, dana] = [owner(name: "sam"), person(name: "dana")]
    ada = agent(name: "ada", model: "a/model")
    space = space(sam, :open, [dana, ada])
    %{sam: scope(sam), dana: scope(dana), ada: ada, space: space}
  end

  defp next(c), do: Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)

  defp now(c, number \\ 1) do
    {:ok, found} = Issues.get(c.sam, c.space.id, number)
    found
  end

  defp settings(c, attrs), do: {:ok, _} = Spaces.change_settings(c.sam, c.space.id, attrs)

  @which %{kind: :question, text: "Which color?", why: "Both fit", options: ["Blue", "Red"]}
  @command %{kind: :command, text: "May I?", why: "To build it", words: ["make", "all"]}

  defp due(question), do: perform_job(AnswerTime, %{"question" => question.id})

  describe "a question" do
    setup c do
      issue(c.space)
      {run, scope} = next(c)
      %{run: run, scope: scope}
    end

    test "ends the run, and the agent goes on after the answer", c do
      assert {:ok, %{due: due} = question} = Desk.ask(c.scope, @which)
      assert due
      assert Repo.reload!(c.run).state == :finished
      assert %{issue: %{claim: %{until: nil, member: %{name: "ada"}}}} = now(c)
      refute next(c)
      {:ok, board} = Issues.board(c.sam, c.space.id)
      assert MapSet.member?(board.asking, question.issue_id)

      # Nobody gave it the issue, so the one who wrote it is asked.
      assert [%{text: "Which color?", issue: %{ref: "ASP-1"}}] = Questions.waiting(c.sam)
      assert [] = Questions.waiting(c.dana)
      assert {:error, :forbidden} = Questions.answer(c.dana, question.id, {:option, 1})
      assert {:error, :forbidden} = Questions.answer(scope(c.ada), question.id, {:option, 1})
      dana = c.dana.member.id
      assert {:error, :forbidden} = Questions.give(scope(c.ada), question.id, dana)
      assert {:error, :invalid} = Questions.answer(c.sam, question.id, {:option, 3})
      assert {:error, :invalid} = Questions.answer(c.sam, question.id, :yes)
      assert {:ok, %{answer: "Red"}} = Questions.answer(c.sam, question.id, {:option, 2})
      assert {:error, :moved} = Questions.answer(c.sam, question.id, {:option, 1})
      assert [] = Questions.waiting(c.sam)

      assert %{issue: %{claim: %{until: %DateTime{}}}} = now(c)
      assert {_, scope} = next(c)
      assert {:ok, %{answers: [answer]}} = Desk.brief(scope)
      assert %{question: "Which color?", answer: "Red", by: "sam"} = answer
      {:ok, events} = Events.recent(c.sam, c.space.id)
      assert ["run.started", "issue.answered", "issue.asked" | _] = Enum.map(events, & &1.kind)
    end

    test "can be answered in one's own words, by someone who takes it over", c do
      {:ok, question} = Desk.ask(c.scope, @which)
      assert {:ok, people} = Questions.people(c.dana, question.id)
      assert Enum.map(people, & &1.name) == ["sam", "dana"]
      assert {:error, :not_found} = Questions.give(c.dana, question.id, c.ada.id)
      assert {:ok, _} = Questions.give(c.dana, question.id, c.dana.member.id)
      assert {:ok, %{answer: "Green"}} = Questions.answer(c.dana, question.id, " Green ")
    end

    test "counts as the agent recommends when nobody answers in time", c do
      {:ok, question} = Desk.ask(c.scope, @which)
      assert_enqueued(worker: AnswerTime, scheduled_at: {question.due, delta: 1})
      assert :ok = due(question)
      assert %{answer: "Blue", answered_by_id: nil, allowed: nil} = Repo.reload!(question)
      assert {_, scope} = next(c)
      assert {:ok, %{answers: [%{answer: "Blue", by: "nobody" <> _}]}} = Desk.brief(scope)
      # Once is enough.
      assert :ok = due(question)
    end

    test "about serious work always waits for a person", c do
      {:ok, _} = Issues.change_kind(c.sam, now(c).issue.id, "security")
      assert {:ok, %{due: nil}} = Desk.ask(c.scope, @which)
    end

    test "waits for a person too if the work became serious later", c do
      {:ok, question} = Desk.ask(c.scope, @which)
      {:ok, _} = Issues.change_kind(c.sam, question.issue_id, "data")
      assert :ok = due(question)
      assert %{state: :open, due: nil} = Repo.reload!(question)
    end

    test "waits for as long as the space says, or forever", c do
      settings(c, %{answer_hours: 0})
      assert {:ok, %{due: nil} = question} = Desk.ask(c.scope, @which)
      {:ok, _} = Questions.answer(c.sam, question.id, "Any")
      {_, scope} = next(c)
      settings(c, %{answer_hours: 24})
      assert {:ok, %{due: due}} = Desk.ask(scope, @which)
      assert DateTime.diff(due, DateTime.utc_now(), :hour) in 23..24
      assert {:error, _} = Spaces.change_settings(c.sam, c.space.id, %{answer_hours: 999})
    end

    test "is over when the issue moves, and goes on when whoever was asked is gone", c do
      {:ok, _} = Issues.release(c.sam, now(c).issue.id)
      dana = c.dana.member
      {:ok, issue} = Issues.create(c.dana, c.space.id, %{title: "Second", kind: "chore"})
      {:ok, _} = Issues.give(c.dana, issue.id, c.ada.id)
      {%{issue_id: id}, scope} = next(c)
      assert id == issue.id

      {:ok, question} = Desk.ask(scope, @which)
      assert question.to_id == dana.id
      {:ok, _} = Spaces.remove(c.sam, c.space.id, dana.id)
      assert [_] = Questions.waiting(c.sam)

      {:ok, _} = Issues.release(c.sam, issue.id)
      assert Repo.reload!(question).state == :withdrawn
      assert {:error, :moved} = Questions.answer(c.sam, question.id, "Late")
      assert :ok = due(question)
      assert Repo.reload!(question).state == :withdrawn
    end

    test "doesn't let the claim run out", c do
      {:ok, _} = Desk.ask(c.scope, @which)
      [claim] = Repo.all(Claim)
      assert :ok = perform_job(Agentboard.Issues.Expiry, %{"claim" => claim.id})
      assert Repo.reload!(claim).ended_at == nil
    end

    test "never has a secret in it, and has to make sense", c do
      assert {:error, :invalid} = Desk.ask(c.scope, %{@which | text: " "})
      assert {:error, :invalid} = Desk.ask(c.scope, %{@which | options: ["a", " "]})
      assert Desk.alive?(c.scope)
      key = "sk-" <> String.duplicate("a1", 12)
      {:ok, question} = Desk.ask(c.scope, %{@which | text: "Use #{key}?", options: [key]})
      refute inspect(Repo.reload!(question)) =~ key
    end
  end

  describe "a command that isn't on the list" do
    setup c do
      settings(c, %{commands: :list, command_list: ["mix test"]})
      issue(c.space)
      {_, scope} = next(c)
      %{scope: scope}
    end

    test "can be allowed once", c do
      assert {:ok, %{ask: [:question, :command], once: []}} = Desk.tools(c.scope)
      {:ok, question} = Desk.ask(c.scope, @command)
      assert question.due == nil
      assert {:ok, %{allowed: true}} = Questions.answer(c.sam, question.id, :once)
      {_, scope} = next(c)
      assert {:ok, %{once: [["make", "all"]], commands: ["mix test"]}} = Desk.tools(scope)
      refute Desk.use_once(scope, ["make"])
      assert Desk.use_once(scope, ["make", "all"])
      refute Desk.use_once(scope, ["make", "all"])
      assert {:ok, %{once: []}} = Desk.tools(scope)
    end

    test "can be allowed always, or not", c do
      {:ok, question} = Desk.ask(c.scope, @command)
      {:ok, _} = Questions.answer(c.sam, question.id, :always)
      {_, scope} = next(c)
      assert {:ok, %{once: [], commands: ["mix test", "make all"]}} = Desk.tools(scope)

      {:ok, question} = Desk.ask(scope, %{@command | words: ["sh", "-c", "a b"]})
      # It would look like another command on the list.
      assert {:error, :invalid} = Questions.answer(c.sam, question.id, :always)
      {:ok, %{allowed: false}} = Questions.answer(c.sam, question.id, :no)
      {_, scope} = next(c)
      assert {:ok, %{once: []}} = Desk.tools(scope)
    end

    test "is only for who may change the list", c do
      {:ok, question} = Desk.ask(c.scope, @command)
      {:ok, people} = Questions.people(c.sam, question.id)
      assert Enum.map(people, & &1.name) == ["sam"]
      assert {:error, :forbidden} = Questions.answer(c.dana, question.id, :once)
      assert {:error, :forbidden} = Questions.give(c.dana, question.id, c.dana.member.id)
    end
  end

  describe "a job that asks first" do
    test "asks before it takes an issue", c do
      {:ok, %{asks: [:work]}} = Jobs.allow(c.sam, "Engineer", "work", :ask)
      [first, second] = [issue(c.space), issue(c.space)]
      refute next(c)
      refute next(c)
      assert [%{kind: :work, claim_id: nil} = question] = Questions.waiting(c.sam)
      assert question.issue_id == first.id
      {:ok, _} = Questions.answer(c.sam, question.id, :no)
      refute next(c)
      assert [%{kind: :work} = question] = Questions.waiting(c.sam)
      assert question.issue_id == second.id
      {:ok, _} = Questions.answer(c.sam, question.id, :yes)
      assert {%{issue_id: id}, _} = next(c)
      assert id == second.id
    end

    test "doesn't ask about what a person gives it", c do
      {:ok, _} = Jobs.allow(c.sam, "Engineer", "work", :ask)
      issue = issue(c.space)
      {:ok, _} = Issues.give(c.sam, issue.id, c.ada.id)
      assert {%{kind: :work}, _} = next(c)
    end

    test "asks once for an issue before it changes files", c do
      {:ok, _} = Jobs.allow(c.sam, "Engineer", "files", :ask)
      issue(c.space)
      {_, scope} = next(c)
      assert {:ok, %{files: :read, ask: [:question, :files]}} = Desk.tools(scope)
      assert {:ok, question} = Desk.ask(scope, %{kind: :files, text: "I'd change a.ex"})
      {:ok, _} = Questions.answer(c.sam, question.id, :yes)
      {_, scope} = next(c)
      assert {:ok, %{files: :change, ask: [:question]}} = Desk.tools(scope)
      assert {:error, :forbidden} = Desk.ask(scope, %{kind: :files, text: "Again?"})
    end

    test "only runs what's on the list without asking", c do
      {:ok, _} = Jobs.allow(c.sam, "Engineer", "commands", :ask)
      issue(c.space)
      {_, scope} = next(c)
      assert {:ok, %{commands: [], ask: [:question, :command]}} = Desk.tools(scope)
      # Some things can only be allowed or not.
      assert {:error, :not_found} = Jobs.allow(c.sam, "Engineer", "post", :ask)
      {:ok, %{asks: []}} = Jobs.allow(c.sam, "Engineer", "commands", true)
      assert {:ok, %{commands: :any}} = Desk.tools(scope)
    end
  end

  test "the database lets time allow nothing", c do
    issue = issue(c.space)

    question = %Question{
      space_id: c.space.id,
      issue_id: issue.id,
      member_id: c.ada.id,
      to_id: c.space.lead_id,
      kind: :command,
      text: "May I?",
      options: ["once"],
      state: :answered,
      answer: "once",
      answered_at: DateTime.utc_now()
    }

    assert_raise Ecto.ConstraintError, ~r/only_a_person_allows/, fn ->
      Repo.insert!(%{question | allowed: true}, mode: :savepoint)
    end
  end
end
