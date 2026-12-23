defmodule Agentboard.PlansTest do
  @moduledoc "What agents propose, who decides about it, and the order of work."
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Chats, Desk, Events, Issues, Plans, Runs, Spaces, Workflow, Workflows}
  alias Agentboard.Runs.Run

  setup do
    owner = owner(name: "sam")
    person = person(name: "kim")
    agent = agent(name: "ada", model: "a/model")
    planner = agent(name: "pam", job: "Planner", model: "a/model")
    space = space(owner, :open, [person, agent, planner])
    # So that only the engineer takes work.
    {:ok, %{version: version}} = Workflows.get(scope(owner), space.id)

    flow = Workflow.ready_made("No review")

    flow =
      Workflow.change_stage(flow, Workflow.first_work(flow).id, %{who: :agent, job: "Engineer"})

    flow = with {:ok, flow} <- flow, do: flow
    {:ok, _} = Workflows.save(scope(owner), space.id, version, flow)

    %{sam: scope(owner), kim: scope(person), agent: agent, planner: planner, space: space}
  end

  defp next(c),
    do: Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)

  defp get(c, issue) do
    {:ok, found} = Issues.get(c.sam, c.space.id, issue.number)
    found
  end

  defp kinds(c, issue) do
    {:ok, events} = Events.about(c.sam, c.space.id, issue.id)
    Enum.map(events, & &1.kind)
  end

  defp create(c, attrs) do
    attrs = Map.merge(%{title: "Work", kind: "feature"}, Map.new(attrs))
    {:ok, issue} = Issues.create(c.sam, c.space.id, attrs)
    issue
  end

  defp parts(more \\ []),
    do: [%{"title" => "First"}, %{"title" => "Second", "after" => [1]}] ++ more

  # The issue, and the plan that the planner made for it.
  defp planned(c, parts \\ parts()) do
    issue = create(c, title: "Large")
    {:ok, _} = Plans.ask(c.sam, issue.id, "Planner")
    {%{kind: :plan}, scope} = next(c)
    {:ok, plan} = Desk.propose(scope, "Two steps", parts)
    {issue, plan}
  end

  defp long_ago(run) do
    then = DateTime.add(DateTime.utc_now(), -1, :day)
    Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [ended_at: then])
  end

  describe "asking for a plan" do
    test "the agent reads, proposes parts, and a person makes them issues", c do
      issue = create(c, title: "Large", checklist: ["It's all there"], priority: "high")
      assert {:ok, [%{name: "Planner"}, %{name: "Engineer"}]} = Plans.roles(c.sam, c.space.id)
      assert {:ok, %{state: :asked}} = Plans.ask(c.sam, issue.id, "Planner")

      # Nobody starts on it meanwhile, and only who was asked plans.
      assert {:error, :waits} = Issues.claim(scope(c.agent), issue.id)
      assert {%Run{kind: :plan, claim_id: nil} = run, scope} = next(c)
      assert run.member_id == c.planner.id
      refute next(c)

      assert {:ok, %{files: :read, ask: []}} = Desk.tools(scope)
      assert {:ok, brief} = Desk.brief(scope)
      assert %{priority: :high, checklist: [%{"text" => "It's all there"}]} = brief.issue
      assert Enum.map(brief.workers, & &1.name) == ~w(sam kim)

      parts =
        parts([%{"title" => "Third", "member" => "kim", "checklist" => ["a"], "kind" => "data"}])

      assert {:ok, %{state: :open}} = Desk.propose(scope, "Three steps", parts)
      refute Desk.alive?(scope)
      refute next(c)
      assert [%{why: "Three steps", issue: %{ref: ref}} = plan] = Plans.waiting(c.sam)
      assert ref == issue.ref
      # Nothing is on the board yet.
      assert {:ok, %{issues: [_], plans: plans}} = Issues.board(c.sam, c.space.id)
      assert [{id, %{state: :open, to: %{kind: :person}}}] = Map.to_list(plans)
      assert id == issue.id

      # Anyone who works there can decide.
      assert {:ok, %{state: :approved}} = Plans.approve(c.kim, plan.id, plan.version)

      # They take its place, and it ends.
      assert %{split_into: [first, second, third], parts: [], plan: %{state: :approved}} =
               get(c, issue)

      assert %{finished_at: %DateTime{}, dropped: nil} = get(c, issue).issue
      assert first.split_from_id == issue.id
      assert %{split_from: %{ref: ^ref}} = get(c, first)

      assert %{title: "First"} = first
      assert %{first: [%{title: "First"}], waits?: true} = get(c, second)
      assert %{kind: :data, checklist: [%{"text" => "a", "done" => false}]} = third
      # It could start at once.
      assert third.claim.member.name == "kim"

      # And now the engineer can begin with the first one.
      assert {%{kind: :work, issue_id: id}, _} = next(c)
      assert id == first.id
    end

    test "what isn't right goes back to the agent, in words", c do
      create(c, []) |> then(&Plans.ask(c.sam, &1.id, "Planner"))
      {_, scope} = next(c)

      for {parts, about} <- [
            {[], "no issues"},
            {"nonsense", "no issues"},
            {[%{"title" => "One"}], "isn't a split"},
            {["One", "Two"], "isn't an object"},
            {[%{"title" => ""}, %{"title" => "b"}], "Issue 1: the title"},
            {[%{"title" => "a", "after" => [2]}, %{"title" => "b"}], "Issue 1: after"},
            {[%{"title" => "a"}, %{"title" => "b", "after" => [2]}], "Issue 2: after"},
            {[%{"title" => "a"}, %{"title" => "b", "member" => "bob"}], "\"bob\""},
            {[%{"title" => "a"}, %{"title" => "b", "kind" => "fun"}], "kind has to be"},
            {[%{"title" => "a"}, %{"title" => "b", "priority" => 1}], "priority has to be"},
            {[%{"title" => "a"}, %{"title" => "b", "checklist" => [1]}], "checklist"},
            {List.duplicate(%{"title" => "a"}, 21), "more than 20"}
          ] do
        assert {:error, text} = Desk.propose(scope, "Why", parts)
        assert text =~ about
      end

      assert {:error, "Say why" <> _} = Desk.propose(scope, " ", parts())
      assert Desk.alive?(scope)
    end

    test "only where nobody has it, and never by an agent", c do
      issue = create(c, [])
      assert {:error, :forbidden} = Plans.ask(scope(c.agent), issue.id, "Planner")
      assert {:error, :not_found} = Plans.ask(c.sam, issue.id, "Reviewer")
      {:ok, _} = Issues.claim(c.kim, issue.id)
      assert {:error, {:taken, "kim"}} = Plans.ask(c.sam, issue.id, "Planner")
    end

    test "whoever takes the issue ends it", c do
      {issue, plan} = planned(c)
      {:ok, _} = Issues.claim(c.kim, issue.id)
      assert %{state: :withdrawn} = Repo.reload!(plan)
      assert {:error, :moved} = Plans.approve(c.sam, plan.id, plan.version)
    end

    test "after three failures nobody waits for it any more", c do
      issue = create(c, [])
      {:ok, _} = Plans.ask(c.sam, issue.id, "Planner")

      for left <- 2..0//-1 do
        {run, scope} = next(c)
        assert run.kind == :plan
        Desk.give_up(scope, :failed, "It broke.")
        if left > 0, do: refute(next(c))
        long_ago(run)
      end

      assert %{plan: %{state: :withdrawn}, waits?: false} = get(c, issue)
      assert [%{kind: "plan_failed", body: %{"reason" => "It broke."}}] = Issues.notices(c.sam)
      # Asked once more, it starts afresh.
      {:ok, _} = Plans.ask(c.sam, issue.id, "Planner")
      assert {%{kind: :plan}, _} = next(c)
    end

    test "someone can stop it, or the agent leaves", c do
      issue = create(c, [])
      {:ok, _} = Plans.ask(c.sam, issue.id, "Planner")
      {run, scope} = next(c)
      assert :ok = Runs.stop(c.sam, run.id)
      refute Desk.alive?(scope)
      assert %{plan: %{state: :withdrawn}} = get(c, issue)

      {:ok, _} = Plans.ask(c.sam, issue.id, "Planner")
      {_, scope} = next(c)
      let_go(c.space, c.planner)
      refute Desk.alive?(scope)
      assert %{plan: %{state: :withdrawn}, waits?: false} = get(c, issue)
    end
  end

  describe "deciding about a plan" do
    test "it can change first, and nobody approves what they didn't see", c do
      {issue, plan} = planned(c, parts([%{"title" => "Third", "after" => [2]}]))
      assert {:ok, new} = Plans.change(c.sam, plan.id, plan.version, {:remove, 2})
      # The third came after the second, which came after the first.
      assert [%{"title" => "First"}, %{"title" => "Third", "after" => [1]}] = new.parts
      assert {:error, :moved} = Plans.approve(c.kim, plan.id, plan.version)

      # Only people are named, and never an agent role.
      assert {:error, :not_found} =
               Plans.change(c.sam, plan.id, new.version, {:member, 2, "role:Engineer"})

      kim = c.kim.member.id
      assert {:ok, new} = Plans.change(c.sam, plan.id, new.version, {:member, 2, kim})
      {:ok, _} = Plans.approve(c.sam, plan.id, new.version)
      assert %{split_into: [_, %{for_id: ^kim, agent_role: nil}]} = get(c, issue)

      assert {:error, :moved} = Plans.change(c.sam, plan.id, new.version, {:remove, 1})
    end

    test "what can't be is refused", c do
      {_, plan} = planned(c)
      change = &Plans.change(c.sam, plan.id, plan.version, &1)
      assert {:error, :invalid} = change.({:remove, 3})
      assert {:error, :invalid} = change.({:remove, 0})
      assert {:error, :not_found} = change.({:member, 1, person().id})
      {:ok, new} = change.({:remove, 1})
      assert [%{"after" => []}] = new.parts
      assert {:error, :invalid} = Plans.change(c.sam, plan.id, new.version, {:remove, 1})
      assert {:error, :forbidden} = Plans.approve(scope(c.planner), plan.id, new.version)
    end

    test "no, and the issue is one piece of work", c do
      {issue, plan} = planned(c)
      {:ok, _} = Plans.decline(c.sam, plan.id, plan.version)
      assert %{waits?: false, parts: []} = get(c, issue)
      assert {%{kind: :work, issue_id: id}, _} = next(c)
      assert id == issue.id
    end

    test "it can come back once more with what has to change", c do
      {issue, plan} = planned(c)
      assert {:error, :invalid} = Plans.again(c.sam, plan.id, plan.version, "")
      {:ok, _} = Plans.again(c.sam, plan.id, plan.version, "Smaller steps")
      assert {%{kind: :plan}, scope} = next(c)
      assert {:ok, %{plan: %{they_said: "Smaller steps", parts: [_, _]}}} = Desk.brief(scope)
      {:ok, _} = Desk.propose(scope, "Smaller", parts([%{"title" => "Third"}]))
      assert %{plan: %{state: :open, parts: [_, _, _], why: "Smaller"}} = get(c, issue)
    end

    test "a part for someone who left is for anyone", c do
      {issue, plan} = planned(c, [%{"title" => "a", "member" => "kim"}, %{"title" => "b"}])
      {:ok, _} = Spaces.remove(c.sam, c.space.id, c.kim.member.id)
      {:ok, _} = Plans.approve(c.sam, plan.id, plan.version)
      assert %{split_into: [%{claim: nil, for_id: nil}, _]} = get(c, issue)
    end

    test "its issues wait for what it waited for, and what waited for it waits for them", c do
      {issue, plan} = planned(c)
      before = create(c, title: "Before")
      later = create(c, title: "Later")
      {:ok, _} = Issues.wait_for(c.sam, issue.id, before.id, true)
      {:ok, _} = Issues.wait_for(c.sam, later.id, issue.id, true)
      {:ok, _} = Plans.approve(c.sam, plan.id, plan.version)
      %{split_into: [first, _]} = get(c, issue)
      assert %{waits?: true, first: [%{title: "Before"}]} = get(c, first)
      assert %{waits?: true, first: [%{title: "First"}, %{title: "Second"}]} = get(c, later)
    end
  end

  describe "an agent that has an issue" do
    setup c do
      issue = create(c, title: "Large")
      {run, scope} = next(c)
      %{issue: issue, run: run, scope: scope}
    end

    test "can propose to split it, and doesn't have it after that", c do
      assert {:ok, plan} = Desk.propose(c.scope, "It's too much at once", parts())
      refute Desk.alive?(c.scope)
      refute next(c)
      # It doesn't run out while someone decides.
      assert %{issue: %{claim: %{until: nil}}} = get(c, c.issue)

      {:ok, _} = Plans.approve(c.sam, plan.id, plan.version)

      assert %{issue: %{claim: nil, finished_at: %DateTime{}}, split_into: [first, _]} =
               get(c, c.issue)

      assert "issue.split" in kinds(c, c.issue)
      assert {%{issue_id: id}, _} = next(c)
      assert id == first.id
    end

    test "goes on with it after a no, and knows why", c do
      {:ok, plan} = Desk.propose(c.scope, "It's too much at once", parts())
      {:ok, _} = Plans.decline(c.sam, plan.id, plan.version, "It's small")
      assert %{issue: %{claim: %{until: %DateTime{}}}} = get(c, c.issue)
      assert {%{kind: :work}, scope} = next(c)
      assert {:ok, %{plan: %{state: :declined, they_said: "It's small"}}} = Desk.brief(scope)
    end

    test "has nothing left of it after the plan, because the plan took its place", c do
      {:ok, plan} = Desk.propose(c.scope, "Too much", parts())
      {:ok, _} = Plans.approve(c.sam, plan.id, plan.version)

      for _ <- 1..2 do
        {_, scope} = next(c)
        {:ok, _} = Desk.hand_in(scope, nil)
      end

      refute next(c)
      assert get(c, c.issue).issue.finished_at
    end
  end

  describe "issues from a chat" do
    setup c do
      :ok = mention(c, c.kim, "@pam write that down")
      {%{kind: :answer} = run, scope} = next(c)
      %{run: run, scope: scope}
    end

    defp mention(c, who, text) do
      {:ok, _} = Chats.post(who, general(c.space).id, Ecto.UUID.generate(), text)
      :ok
    end

    test "are shown under the answer, and made when someone approves", c do
      issue = create(c, title: "There already")

      assert {:ok, %{can_propose: true, open_issues: [%{title: "There already"}]}} =
               Desk.brief(c.scope)

      assert :ok = Desk.answer(c.scope, "Like this?", {"You talked about two things", parts()})
      assert {:ok, plans} = Plans.in_chat(c.kim, general(c.space).id)
      assert [{message, plan}] = Map.to_list(plans)
      # The card belongs to that message.
      {:ok, messages, _} = Chats.recent(c.kim, general(c.space).id)
      assert [top] = messages
      {:ok, %{replies: [reply]}} = Chats.thread(c.kim, general(c.space).id, top.number)
      assert reply.number == message
      # Whoever mentioned it is asked.
      assert [%{issue: nil, chat: %{name: "General"}}] = Plans.waiting(c.kim)
      assert {:error, :invalid} = Plans.again(c.kim, plan.id, plan.version, "Smaller")

      {:ok, _} = Plans.approve(c.kim, plan.id, plan.version)
      {:ok, %{issues: issues}} = Issues.board(c.sam, c.space.id)
      assert ["There already", "First", "Second"] = Enum.map(issues, & &1.title)
      assert issue.id in Enum.map(issues, & &1.id)
      assert {:ok, made} = Issues.from_messages(c.kim, general(c.space).id)
      assert made == %{}
    end

    test "a new proposal takes the place of the one before", c do
      :ok = Desk.answer(c.scope, "Like this?", {"Why", parts()})
      :ok = mention(c, c.kim, "@pam no, only one")
      {_, scope} = next(c)
      assert {:ok, %{proposed: [%{"title" => "First"}, _]}} = Desk.brief(scope)
      :ok = Desk.answer(scope, "So?", {"Why", [%{"title" => "Only"}]})
      assert [%{parts: [%{"title" => "Only"}]}] = Plans.waiting(c.kim)
    end

    test "secrets don't get into them", c do
      key = "sk-or-v1-abcdefghij0123456789"
      :ok = Desk.answer(c.scope, "So?", {key, [%{"title" => "Use #{key}", "checklist" => [key]}]})
      assert [plan] = Plans.waiting(c.kim)
      refute inspect(Map.take(plan, [:why, :parts])) =~ "abcdefghij"
    end
  end

  describe "the order of work" do
    test "the most urgent first, then the oldest", c do
      create(c, title: "low", priority: "low")
      create(c, title: "old")
      create(c, title: "new")
      create(c, title: "urgent", priority: "urgent")

      titles =
        for _ <- 1..4 do
          {%{issue_id: id}, scope} = next(c)
          {:ok, _} = Desk.hand_in(scope, nil)
          Repo.get!(Issues.Issue, id).title
        end

      assert titles == ~w(urgent old new low)
    end

    test "also between two spaces", c do
      other = space(c.sam.member, :open, [c.agent])
      create(c, title: "here")

      {:ok, issue} =
        Issues.create(c.sam, other.id, %{title: "there", kind: "feature", priority: "high"})

      opts = [runner: "r", projects: [c.space.prefix, other.prefix], sandbox: true]
      assert {%{issue_id: id}, _} = Desk.next(opts)
      assert id == issue.id
    end

    test "what waits for something is left alone until that is done", c do
      [first, second] = [create(c, []), create(c, priority: "urgent")]
      {:ok, _} = Issues.wait_for(c.sam, second.id, first.id, true)
      assert {%{issue_id: id}, scope} = next(c)
      assert id == first.id
      {:ok, _} = Desk.hand_in(scope, nil)
      assert {%{issue_id: id}, _} = next(c)
      assert id == second.id
    end
  end

  test "the database has no approved plan without who approved it", c do
    {_, plan} = planned(c)

    assert_raise Ecto.ConstraintError, ~r/someone_approved_it/, fn ->
      plan |> change(state: :approved) |> Repo.update!(mode: :savepoint)
    end
  end
end
