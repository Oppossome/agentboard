defmodule Agentboard.ReviewTest do
  @moduledoc "How agents check the work of others, and how it gets into the project."
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{AgentRoles, Desk, Events, Issues, Runs, Spaces, Workflow, Workflows}
  alias Agentboard.Issues.Result
  alias Agentboard.Runs.Run

  setup do
    owner = owner(name: "sam")
    ada = agent(name: "ada", model: "a/model")
    rex = agent(name: "rex", model: "a/model", job: "Reviewer")
    %{sam: scope(owner), owner: owner, ada: ada, rex: rex, space: space(owner, :open, [ada, rex])}
  end

  defp next(space),
    do: Desk.next(runner: "r", projects: [space.prefix], sandbox: true)

  defp commit(letter, paths \\ ["lib/a.ex"]) do
    files = for p <- paths, do: %{"path" => p, "added" => 1, "removed" => 0, "patch" => "+1"}
    commit = String.duplicate(letter, 40)
    %{commit: commit, branch: "agentboard/as-1", files: files, paths: paths}
  end

  # Ada builds it, and hands in a commit of this letter.
  defp build(space, letter, paths \\ ["lib/a.ex"]) do
    {%{kind: :work, member_id: id}, scope} = next(space)
    {:ok, issue} = Desk.hand_in(scope, commit(letter, paths))
    {issue, id}
  end

  # Someone else who builds, while the first one waits for what it handed in.
  defp another_builder(c) do
    bob = agent(name: "bob", model: "a/model")
    bring_in(c.space, bob)
    bob
  end

  defp now(c, number \\ 1) do
    {:ok, found} = Issues.get(c.sam, c.space.id, number)
    found
  end

  defp settings(c, attrs), do: {:ok, _} = Spaces.change_settings(c.sam, c.space.id, attrs)

  defp use_workflow(c, name) do
    {:ok, %{version: version}} = Workflows.get(c.sam, c.space.id)
    {:ok, _} = Workflows.use_ready_made(c.sam, c.space.id, version, name)
  end

  defp long_ago(run) do
    then = DateTime.add(DateTime.utc_now(), -1, :day)
    Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [ended_at: then])
  end

  describe "a whole round" do
    test "goes from one agent to another and back, and then into the project", c do
      issue(c.space)
      {_, ada} = build(c.space, "a")
      assert ada == c.ada.id
      assert %{issue: %{waiting: :review, reviewer: %{name: "rex"}}} = now(c)

      # The reviewer sees what was handed in, and can't change it.
      assert {%{kind: :review} = run, scope} = next(c.space)
      assert run.member_id == c.rex.id
      assert {:ok, %{files: :read, commands: :any, ask: []}} = Desk.tools(scope)
      assert {:ok, brief} = Desk.brief(scope)
      assert %{commit: commit, by: "ada", earlier: [], brought_together: false} = brief
      assert commit == String.duplicate("a", 40)

      assert {:error, :no_problems} = Desk.reviewed(scope, {:failed, []})
      assert {:ok, _} = Desk.reviewed(scope, {:failed, ["No test", "TOKEN=abcdefgh1"]})
      assert Repo.reload!(run).state == :finished
      assert {:error, :forbidden} = Desk.reviewed(scope, {:passed, "Fine"})

      assert {%{kind: :work}, scope} = next(c.space)
      assert {:ok, %{problems: ["No test", "TOKEN=[removed]"]}} = Desk.brief(scope)
      {:ok, _} = Desk.hand_in(scope, commit("b"))

      assert {%{kind: :review, member_id: id}, scope} = next(c.space)
      assert id == c.rex.id
      assert {:ok, %{earlier: [%{passed: false, version: 1, by: "rex"}]}} = Desk.brief(scope)
      assert {:ok, _} = Desk.reviewed(scope, {:passed, "I ran the tests"})

      # Nobody has it while it's merged, and nobody can finish it another way.
      assert %{issue: %{waiting: :merge, turn: turn} = issue, skipping: :no} = now(c)
      assert {:error, :forbidden} = Issues.result(c.sam, issue.id, turn, :passed)
      assert {%{kind: :merge, member_id: nil} = run, scope} = next(c.space)
      refute next(c.space)
      assert {:ok, task} = Desk.brief_task(scope)
      assert %{commit: commit, by: "ada", helped: [], tests: nil} = task
      assert commit == String.duplicate("b", 40)

      assert {:ok, _} = Desk.done(scope, {:merged, String.duplicate("c", 40)})
      assert Repo.reload!(run).state == :finished
      assert {:error, :moved} = Desk.done(scope, {:merged, String.duplicate("d", 40)})
      assert %{issue: %{stage: "done"} = issue} = now(c)
      assert [%{merged: nil}, %{merged: "ccc" <> _}] = issue.changes

      assert [
               %{version: 1, passed: false, commit: "aaa" <> _},
               %{version: 2, passed: true, commit: "bbb" <> _, summary: "I ran the tests"}
             ] = issue.results

      {:ok, events} = Events.recent(c.sam, c.space.id)
      assert ["stage.entered", "issue.merged", "issue.passed" | _] = Enum.map(events, & &1.kind)
      assert %{actor: nil} = hd(events)
    end

    test "waits for its runner, and tries again after a failure", c do
      use_workflow(c, "No review")
      issue(c.space)
      build(c.space, "a")
      assert {%{kind: :merge} = run, scope} = next(c.space)
      Desk.step(scope, :did, "Trying")
      :ok = Desk.give_up(scope, :failed, "No disk")
      assert %{state: :failed, reason: "No disk"} = Repo.reload!(run)
      assert %{issue: %{waiting: :merge}} = now(c)
      refute next(c.space)
      long_ago(run)
      assert {%{kind: :merge}, _} = next(c.space)
    end

    test "only one thing is merged at a time", c do
      use_workflow(c, "No review")
      issue(c.space)
      build(c.space, "a")
      assert {%{kind: :merge} = first, scope} = next(c.space)
      issue(c.space)
      # Ada waits until hers is merged.
      another_builder(c)
      build(c.space, "b")
      refute next(c.space)
      {:ok, _} = Desk.done(scope, {:merged, String.duplicate("d", 40)})
      assert {%{kind: :merge} = second, _} = next(c.space)
      assert first.issue_id != second.issue_id
    end

    test "comes back if it doesn't fit, and after three times a person decides", c do
      use_workflow(c, "No review")
      issue(c.space)

      for letter <- ~w(a b) do
        build(c.space, letter)
        {%{kind: :merge}, scope} = next(c.space)
        {:ok, _} = Desk.done(scope, {:not_merged, ["a.ex was changed in the meantime"]})
        assert %{issue: %{waiting: nil, stage: "build"}} = now(c)
      end

      {_, scope} = next(c.space)
      assert {:ok, %{not_merged: true, problems: ["a.ex" <> _]}} = Desk.brief(scope)
      {:ok, _} = Desk.hand_in(scope, commit("c"))
      {%{kind: :merge}, scope} = next(c.space)
      {:ok, _} = Desk.done(scope, {:not_merged, ["Again"]})
      assert %{issue: %{waiting: :stuck, reviewer: %{name: "sam"}} = issue} = now(c)
      refute next(c.space)
      assert %{skipping: :no} = now(c)
      {:ok, _} = Issues.decide(c.sam, issue.id, issue.turn, :once_more)
      assert {%{kind: :work}, _} = next(c.space)
    end
  end

  describe "an approval" do
    test "only counts for the version it was about", c do
      {:ok, _} = Workflows.require_person(c.sam, "security", true)
      issue(c.space, "security")
      build(c.space, "a")
      {_, scope} = next(c.space)
      {:ok, _} = Desk.reviewed(scope, {:passed, "Fine"})
      %{issue: issue} = now(c)
      assert %{stage: "final", reviewer: %{name: "sam"}} = issue
      {:ok, _} = Issues.result(c.sam, issue.id, issue.turn, :passed)

      {%{kind: :merge}, scope} = next(c.space)
      {:ok, _} = Desk.done(scope, {:not_merged, ["It doesn't fit"]})

      # It has to pass both checks again, because it's another commit.
      build(c.space, "b")
      {%{kind: :review}, scope} = next(c.space)

      # Whoever checks it is told that it had to be brought together with something else.
      assert {:ok, %{brought_together: true, earlier: earlier}} = Desk.brief(scope)
      assert %{by: "the merge", version: 1, problems: ["It doesn't fit"]} = List.last(earlier)

      {:ok, _} = Desk.reviewed(scope, {:passed, "Fine"})
      assert %{issue: %{stage: "final", waiting: :review}} = now(c)
    end

    test "doesn't count when something moved in the meantime", c do
      issue(c.space)
      build(c.space, "a")
      {run, scope} = next(c.space)
      %{issue: issue} = now(c)
      {:ok, _} = Issues.skip_review(c.sam, issue.id, issue.turn, "In a hurry")
      assert Repo.reload!(run).state == :stopped
      assert Desk.stopped?(scope)
      assert {:error, _} = Desk.reviewed(scope, {:failed, ["Bad"]})
      assert %{issue: %{waiting: :merge}} = now(c)
    end
  end

  describe "who checks" do
    test "is never the agent that built it, and a person if there's no other", c do
      let_go(c.space, c.rex)
      issue(c.space)
      build(c.space, "a")
      assert %{issue: %{reviewer: %{name: "sam"}}, agents: []} = now(c)

      # Once there is one, a person can give it to them.
      bring_in(c.space, c.rex)
      assert %{issue: issue, agents: [%{name: "rex"}]} = now(c)
      assert issue.reviewer.name == "sam"
      assert {:error, :own_work} = Issues.ask_someone(c.sam, issue.id, c.ada.id)
      {:ok, _} = Issues.ask_someone(c.sam, issue.id, c.rex.id)
      assert {%{kind: :review}, _} = next(c.space)
    end

    test "is another one of the role, if that built it too", c do
      role("Reviewer", allows: ["files"])
      {:ok, _} = Issues.give(c.sam, issue(c.space).id, "role:Reviewer")
      build(c.space, "a")
      # Nobody is there yet who could, so one comes.
      assert %{issue: %{claim: %{member: %{name: "rex"}}, reviewer: %{name: "reviewer-1"}}} =
               now(c)

      assert {%{kind: :review}, _} = next(c.space)
    end

    test "is whoever has time, if the one that was asked is busy", c do
      role("Engineer", most: 2)
      for _ <- 1..2, do: issue(c.space)
      scopes = for _ <- 1..2, do: elem(next(c.space), 1)

      for {scope, letter} <- Enum.zip(scopes, ~w(a b)),
          do: {:ok, _} = Desk.hand_in(scope, commit(letter))

      assert %{issue: %{reviewer: %{name: "rex"}}} = now(c, 1)
      assert {%{kind: :review}, _} = next(c.space)
      assert %{issue: %{reviewer: %{name: "rex"}}} = now(c, 2)
      # There is only a place for one of them.
      refute next(c.space)
      role("Reviewer", most: 2)
      assert {%{kind: :review}, _} = next(c.space)
      assert %{issue: %{reviewer: %{name: "reviewer-1"}}} = now(c, 2)
    end

    test "can be any agent of the role again, when a person says so", c do
      issue(c.space)
      build(c.space, "a")
      {run, _} = next(c.space)
      :ok = Runs.stop(c.sam, run.id)
      assert %{issue: %{reviewer: %{name: "sam"}} = issue} = now(c)
      assert {:error, :own_work} = Issues.ask_someone(c.sam, issue.id, "role:Engineer")
      assert {:ok, _} = Issues.ask_someone(c.sam, issue.id, "role:Reviewer")
      assert {%{kind: :review}, _} = next(c.space)
    end

    test "is a person when an agent can't, for whatever reason", c do
      for {stop, start} <- [
            {fn -> AgentRoles.change(c.sam, "Reviewer", %{model: ""}) end,
             fn -> AgentRoles.change(c.sam, "Reviewer", %{model: "a/model"}) end},
            {fn -> AgentRoles.change(c.sam, "Reviewer", %{most: 0}) end,
             fn -> AgentRoles.change(c.sam, "Reviewer", %{most: 1}) end},
            {fn -> Spaces.limit_role(c.sam, c.space.id, "Reviewer", 0) end,
             fn -> Spaces.limit_role(c.sam, c.space.id, "Reviewer", nil) end},
            {fn -> Spaces.remove_agent_role(c.sam, c.space.id, "Reviewer") end,
             fn -> Spaces.let_in_role(c.sam, c.space.id, "Reviewer") end},
            {fn -> Spaces.change_settings(c.sam, c.space.id, %{files: false}) end,
             fn -> Spaces.change_settings(c.sam, c.space.id, %{files: true}) end}
          ] do
        %{number: number} = issue(c.space)
        build(c.space, "a")
        assert {%{kind: :review} = run, scope} = next(c.space)
        {:ok, _} = stop.()
        assert %{issue: %{reviewer: %{name: "sam"}} = issue} = now(c, number)
        assert Repo.reload!(run).state == :stopped
        refute Desk.alive?(scope)
        {:ok, _} = start.()
        {:ok, _} = Issues.result(c.sam, issue.id, issue.turn, :passed)
        {%{kind: :merge}, scope} = next(c.space)
        {:ok, _} = Desk.done(scope, {:merged, String.duplicate("f", 40)})
      end
    end

    test "can be passed on by the agent, or by a person who stops it", c do
      issue(c.space)
      build(c.space, "a")
      {run, scope} = next(c.space)
      {:ok, _} = Desk.pass_on(scope, "I can't judge the design")
      assert Repo.reload!(run).state == :finished
      assert %{issue: %{reviewer: %{name: "sam"}} = issue} = now(c)
      {:ok, [event | _]} = Events.recent(c.sam, c.space.id)
      assert %{"asked" => "sam", "reason" => "I can't judge the design"} = event.body

      {:ok, _} = Issues.ask_someone(c.sam, issue.id, c.rex.id)
      {run, _} = next(c.space)
      :ok = Runs.stop(c.sam, run.id)
      assert Repo.reload!(run).state == :stopped
      # Ada still has it.
      assert %{issue: %{reviewer: %{name: "sam"}, claim: %{member: %{name: "ada"}}}} = now(c)
    end

    test "is a person after three runs that failed", c do
      issue(c.space)
      build(c.space, "a")

      for n <- 1..3 do
        {%{kind: :review} = run, scope} = next(c.space)
        :ok = Desk.give_up(scope, :failed, "Nonsense #{n}")
        long_ago(run)
      end

      assert %{issue: %{reviewer: %{name: "sam"}, claim: %{ended_at: nil}}} = now(c)
    end

    test "decides a person after too many failures, and never an agent", c do
      issue(c.space)

      for letter <- ~w(a b c) do
        build(c.space, letter)
        {%{kind: :review}, scope} = next(c.space)
        {:ok, _} = Desk.reviewed(scope, {:failed, ["Still wrong"]})
      end

      assert %{issue: %{waiting: :stuck, reviewer: %{name: "sam"}} = issue, agents: []} = now(c)
      rex = scope(c.rex)
      assert {:error, :forbidden} = Issues.decide(rex, issue.id, issue.turn, :once_more)
      assert {:error, :forbidden} = Issues.ask_someone(rex, issue.id, c.rex.id)
      assert {:error, :own_work} = Issues.ask_someone(c.sam, issue.id, c.rex.id)
    end

    test "work without files goes to a person", c do
      {:ok, _} = AgentRoles.allow(c.sam, "Engineer", "files", false)
      issue = issue(c.space)
      {:ok, _} = Issues.give(c.sam, issue.id, c.ada.id)
      {_, scope} = next(c.space)
      {:ok, _} = Desk.hand_in(scope, nil)
      assert %{issue: %{reviewer: %{name: "sam"}} = issue} = now(c)
      {:ok, %{stage: "done"}} = Issues.result(c.sam, issue.id, issue.turn, :passed)
    end
  end

  describe "the tests" do
    setup c do
      settings(c, %{tests: " mix test "})
      :ok
    end

    test "run first, and send back what fails without a reviewer", c do
      issue(c.space)
      build(c.space, "a")
      assert %{issue: %{waiting: :tests, reviewer: nil}} = now(c)
      assert {%{kind: :tests}, scope} = next(c.space)
      assert {:ok, %{tests: "mix test"}} = Desk.brief_task(scope)
      {:ok, _} = Desk.done(scope, {:tested, ["1 test, 1 failure"]})
      assert %{issue: %{stage: "build", results: [result]}} = now(c)
      assert %{how: :tests, member_id: nil, passed: false} = result

      build(c.space, "b")
      {%{kind: :tests}, scope} = next(c.space)
      {:ok, _} = Desk.done(scope, {:tested, []})
      assert %{issue: %{waiting: :review, reviewer: %{name: "rex"}}} = now(c)
      assert {%{kind: :review}, scope} = next(c.space)
      assert {:ok, %{earlier: [%{by: "the tests"}, %{passed: true}]}} = Desk.brief(scope)
    end

    test "count as failures, and can be enough for small things", c do
      issue(c.space, "chore")
      build(c.space, "a")
      {%{kind: :tests}, scope} = next(c.space)
      {:ok, _} = Desk.done(scope, {:tested, []})
      # "Build and review" only tests chores.
      assert %{issue: %{waiting: :merge}} = now(c)

      settings(c, %{money: 21})
      {%{kind: :merge}, scope} = next(c.space)
      assert {:ok, %{tests: "mix test"}} = Desk.brief_task(scope)
      {:ok, _} = Desk.done(scope, {:merged, String.duplicate("c", 40)})

      issue(c.space, "chore")

      for letter <- ~w(a b c) do
        build(c.space, letter)
        {%{kind: :tests}, scope} = next(c.space)
        {:ok, _} = Desk.done(scope, {:tested, ["Red"]})
      end

      assert %{issue: %{waiting: :stuck, reviewer: %{name: "sam"}}} = now(c, 2)
    end

    test "never count as a person where one is required", c do
      {:ok, _} = Workflows.require_person(c.sam, "security", true)
      {:ok, %{workflow: flow, version: version}} = Workflows.get(c.sam, c.space.id)

      {:ok, flow} =
        Workflow.add_automation(flow, %Workflow.Automation{
          on: :enter,
          at: "review",
          kind: "security",
          action: :tests
        })

      {:ok, _} = Workflows.save(c.sam, c.space.id, version, flow)
      issue(c.space, "security")
      build(c.space, "a")
      {%{kind: :tests}, scope} = next(c.space)
      {:ok, _} = Desk.done(scope, {:tested, []})
      assert %{issue: %{stage: "final", reviewer: %{name: "sam"}}} = now(c)
    end

    test "aren't waited for any more when there are none", c do
      issue(c.space)
      build(c.space, "a")
      {%{kind: :tests} = run, scope} = next(c.space)
      settings(c, %{tests: ""})
      assert Repo.reload!(run).state == :stopped
      assert {:error, :moved} = Desk.done(scope, {:tested, []})
      assert %{issue: %{waiting: :review, reviewer: %{name: "rex"}}} = now(c)
    end

    test "the scope of such a run can't do anything else", c do
      issue(c.space)
      build(c.space, "a")
      {_, scope} = next(c.space)
      assert {:error, :forbidden} = Issues.board(scope, c.space.id)
      assert {:error, :forbidden} = Desk.tools(scope)
      assert [] = Spaces.list(scope)
      assert Desk.alive?(scope)
    end
  end

  describe "work that touches logins" do
    test "goes to a person in the usual workflow", c do
      issue(c.space)
      build(c.space, "a", ["README.md", "lib/App/LogIn_Controller.ex", "lib/Auth/x.ex"])
      assert %{kinds: ["feature", "touch"]} = now(c)
      {_, scope} = next(c.space)
      {:ok, _} = Desk.reviewed(scope, {:passed, "Fine"})
      assert %{issue: %{stage: "final", reviewer: %{name: "sam"}}} = now(c)
    end

    test "is what the space says it is", c do
      settings(c, %{touch: [" Billing "]})
      issue(c.space)
      build(c.space, "a", ["lib/auth/login.ex"])
      assert %{kinds: ["feature"]} = now(c)
      settings(c, %{touch: ["auth/"]})
      assert %{kinds: ["feature", "touch"]} = now(c)
    end
  end

  test "labelled as security while it waits to be merged, it goes to a person", c do
    {:ok, _} = Workflows.require_person(c.sam, "security", true)
    use_workflow(c, "Build and review")
    issue(c.space)
    build(c.space, "a")
    {_, scope} = next(c.space)
    {:ok, _} = Desk.reviewed(scope, {:passed, "Fine"})
    {%{kind: :merge} = run, scope} = next(c.space)
    %{issue: issue} = now(c)
    {:ok, _} = Issues.change_kind(c.sam, issue.id, "security")
    assert %{issue: %{stage: "final", waiting: :review}} = now(c)
    assert Repo.reload!(run).state == :stopped
    assert {:error, :moved} = Desk.done(scope, {:merged, String.duplicate("c", 40)})

    # The same when the owner decides it only now.
    issue(c.space)
    another_builder(c)
    build(c.space, "b")
    {%{kind: :review}, scope} = next(c.space)
    {:ok, _} = Desk.reviewed(scope, {:passed, "Fine"})
    assert %{issue: %{waiting: :merge}} = now(c, 2)
    Repo.update_all(from(i in Issues.Issue, where: i.number == 2), set: [kind: :data])
    {:ok, _} = Workflows.require_person(c.sam, "data", true)
    assert %{issue: %{stage: "final", waiting: :review}} = now(c, 2)
  end

  test "the database keeps a test run apart from a person's approval", c do
    issue(c.space)
    build(c.space, "a")
    %{issue: issue} = now(c)

    result = %Result{
      issue_id: issue.id,
      claim_id: issue.claim.id,
      stage: "review",
      stage_name: "Review",
      version: 1,
      passed: true
    }

    assert_raise Ecto.ConstraintError, ~r/only_a_review_is_by_someone/, fn ->
      Repo.insert!(result, mode: :savepoint)
    end
  end
end
