defmodule Agentboard.AgentRolesTest do
  @moduledoc "Roles that bring in agents, and who of them gets what."
  use Agentboard.DataCase
  import Agentboard.Fixtures

  alias Agentboard.{
    Accounts,
    AgentRoles,
    Chats,
    Desk,
    Events,
    Inbox,
    Issues,
    Meetings,
    Members,
    Policy,
    Questions,
    Runs,
    Spaces,
    Workflow
  }

  alias Agentboard.Members.Member

  # Here nobody makes an agent. They come by themselves.
  setup do
    owner = owner(name: "sam")
    space = space(owner)
    sam = scope(owner)
    role("Engineer", model: "a/model")
    {:ok, _} = Spaces.let_in_role(sam, space.id, "Engineer")
    %{owner: owner, sam: sam, space: space}
  end

  defp next(space, opts \\ []),
    do: Desk.next(Keyword.merge([runner: "r", projects: [space.prefix], sandbox: true], opts))

  defp names,
    do: Repo.all(from m in Member, where: m.kind == :agent, order_by: m.name, select: m.name)

  defp who({run, _}), do: Repo.preload(run, :member).member.name
  defp urgent(issue, how), do: Repo.update!(change(issue, priority: how))

  defp kinds(scope, space) do
    {:ok, events} = Events.recent(scope, space.id)
    Enum.map(events, & &1.kind)
  end

  # Without what changes nothing here.
  defp may(agent, space),
    do: Policy.permissions(Repo.reload!(agent), space) -- [:call_meetings, :speak_up, :delegate]

  describe "agents come by themselves" do
    test "up to the limit, and what is left waits", c do
      for _ <- 1..4, do: issue(c.space)
      assert names() == []
      assert for(_ <- 1..3, do: who(next(c.space))) == ~w(engineer-1 engineer-2 engineer-3)
      refute next(c.space)
      assert "agent.came" in kinds(c.sam, c.space)

      assert %{"Engineer" => %{working: 3, waiting: [_], agents: [_, _, _]}} =
               AgentRoles.now(c.sam)

      # It counts at once.
      {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 4})
      assert who(next(c.space)) == "engineer-4"
    end

    test "but a free one goes first", c do
      issue(c.space)
      {_, scope} = next(c.space)
      {:ok, _} = Desk.give_back(scope, "No idea")
      # It had that one already, so someone else tries, and it gets the next.
      assert who(next(c.space)) == "engineer-2"
      issue(c.space)
      assert who(next(c.space)) == "engineer-1"
      assert names() == ~w(engineer-1 engineer-2)
    end

    test "and a name is never used twice", c do
      issue(c.space)
      {run, _} = next(c.space)
      {:ok, _} = Accounts.close(c.sam, run.member_id)
      assert who(next(c.space)) == "engineer-2"
      # Nobody else can have such a name, or be called like the role.
      assert {:error, _} = Members.add_person(c.sam, %{name: "engineer"})
    end

    test "one that waits for an answer leaves its place to others", c do
      {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
      for _ <- 1..2, do: issue(c.space)
      {_, scope} = first = next(c.space)
      refute next(c.space)
      {:ok, _} = Desk.ask(scope, %{kind: :question, text: "Which?", options: ["This"]})
      second = next(c.space)
      assert {who(first), who(second)} == {"engineer-1", "engineer-2"}

      # With an answer it goes on once there is a place again.
      [question] = Questions.waiting(c.sam)
      {:ok, _} = Questions.answer(c.sam, question.id, {:option, 1})
      refute next(c.space)
      {:ok, _} = Desk.hand_in(elem(second, 1), nil)
      assert who(next(c.space)) == "engineer-1"
    end

    test "not while a role is paused, and what they do goes on", c do
      for _ <- 1..2, do: issue(c.space)
      {_, scope} = next(c.space)
      {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 0})
      refute next(c.space)
      assert Desk.alive?(scope)
      {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 2})
      assert who(next(c.space)) == "engineer-2"
    end

    test "after three of them gave it back, a person has to look at it", c do
      issue = issue(c.space)

      for n <- 1..3 do
        {_, scope} = run = next(c.space)
        assert who(run) == "engineer-#{n}"
        {:ok, _} = Desk.give_back(scope, "No idea")
      end

      refute next(c.space)
      assert why(c, issue) == :tried
      # Whoever wants it again only says so.
      {:ok, _} = Issues.give(c.sam, issue.id, "role:Engineer")
      assert who(next(c.space)) == "engineer-4"
    end

    test "when a person stops one, no other one goes on with it by itself", c do
      issue = issue(c.space)
      assert why(c, issue) == nil
      {run, _} = next(c.space)
      :ok = Runs.stop(c.sam, run.id)
      refute next(c.space)
      assert why(c, issue) == :stopped

      # The next issue is no problem.
      other = issue(c.space)
      assert {%{issue_id: id}, _} = next(c.space)
      assert id == other.id

      {:ok, _} = Issues.give(c.sam, issue.id, "role:Engineer")
      assert {%{issue_id: id}, _} = next(c.space)
      assert id == issue.id
    end

    test "a space can say what each issue waits for", c do
      {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
      [_, second] = for _ <- 1..2, do: issue(c.space)
      assert {_, _} = next(c.space)
      assert why(c, second) == :full
      {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 0})
      assert why(c, second) == :paused
    end
  end

  defp why(c, issue) do
    {:ok, waiting} = Issues.for_agents(c.sam, c.space.id)
    {"Engineer", why} = waiting[issue.id]
    why
  end

  describe "a space" do
    test "can have a lower limit", c do
      for _ <- 1..2, do: issue(c.space)
      {:ok, _} = Spaces.limit_role(c.sam, c.space.id, "Engineer", 1)
      assert {_, _} = next(c.space)
      refute next(c.space)

      assert {:ok, [%{most: 1, working: 1, lacks: nil}]} =
               Spaces.agent_roles(c.sam, c.space.id)

      # Another space still gets one.
      other = space(c.owner)
      bring_in(other, agent(name: "ada"))
      role("Engineer", most: 3)
      issue(other)
      assert {_, _} = next(other)
      {:ok, _} = Spaces.limit_role(c.sam, c.space.id, "Engineer", nil)
      assert {_, _} = next(c.space)
      issue(c.space)
      # Together they are at the limit of the role.
      refute next(c.space)
    end

    test "that doesn't let a role in never gets its agents, also if a stage names it", c do
      secret = space(c.owner, :private)
      %{id: id} = issue(secret)
      refute next(secret)
      assert {:ok, %{^id => {"Engineer", :not_let_in}}} = Issues.for_agents(c.sam, secret.id)
      assert {:ok, [_]} = Spaces.members(c.sam, secret.id)
      issue(c.space)
      {run, _} = next(c.space)
      agent = Repo.get!(Member, run.member_id)
      assert Policy.permissions(agent, secret) == []
      assert {:error, :not_found} = Spaces.get(scope(agent), secret.id)
    end

    test "that lets a role go gets back what its agents had", c do
      wanted = issue(c.space)
      {:ok, _} = Issues.give(c.sam, wanted.id, "role:Engineer")
      {run, scope} = next(c.space)
      {:ok, _} = Spaces.remove_agent_role(c.sam, c.space.id, "Engineer")
      refute Desk.alive?(scope)
      assert Repo.reload!(run).state == :stopped

      assert {:ok, %{stage: %{type: :wait}, issue: %{agent_role: nil}}} =
               Issues.get(c.sam, c.space.id, wanted.number)

      assert {:error, :not_found} = Issues.give(c.sam, wanted.id, "role:Engineer")
      assert {:error, :not_found} = Spaces.limit_role(c.sam, c.space.id, "Engineer", 1)
    end

    test "can allow less in the copy of the project", c do
      ada = agent(name: "ada")
      assert may(ada, c.space) -- [:propose] == [:work, :post, :review, :files, :commands]
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{commands: :none})
      refute :commands in may(ada, c.space)
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{commands: :list, files: false})
      # Commands can change files too.
      assert may(ada, c.space) -- [:propose] == [:work, :post, :review]
    end
  end

  describe "what they take" do
    test "is the most urgent, and of those what is furthest along", c do
      {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
      [low, high] = [urgent(issue(c.space), :low), urgent(issue(c.space), :high)]
      assert {%{issue_id: id}, _} = next(c.space)
      assert id == high.id
      :ok = Desk.gone("r")
      # Both are as urgent now, and this one is on its way.
      urgent(low, :high)
      assert {%{issue_id: id}, _} = next(c.space)
      assert id == high.id
      :ok = Desk.gone("r")
      urgent(Repo.reload!(high), :low)
      assert {%{issue_id: id}, _} = next(c.space)
      assert id == low.id
    end

    test "is what was sent back before all others, and by whoever did it", c do
      {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
      first = issue(c.space)
      {run, scope} = next(c.space)
      {:ok, _} = Desk.hand_in(scope, nil)
      urgent(issue(c.space), :urgent)
      {:ok, %{issue: %{id: id, turn: turn}}} = Issues.get(c.sam, c.space.id, first.number)
      {:ok, _} = Issues.result(c.sam, id, turn, {:failed, ["Ugly"]})
      assert {again, _} = next(c.space)
      assert {again.issue_id, again.member_id} == {first.id, run.member_id}
    end

    test "is up to the stage, and a person can take it too", c do
      for name <- ~w(Designer Engineer), do: role(name, model: "a/model")
      {:ok, _} = Spaces.let_in_role(c.sam, c.space.id, "Designer")
      flow = Workflow.ready_made("Design first")
      {:ok, _} = Agentboard.Workflows.save(c.sam, c.space.id, 1, flow)
      [one, two] = [issue(c.space), issue(c.space)]
      {:ok, _} = Issues.claim(c.sam, one.id)
      {_, scope} = run = next(c.space)
      assert {who(run), elem(run, 0).issue_id} == {"designer-1", two.id}
      # Then the next stage is for the other role, and the person keeps theirs.
      {:ok, _} = Desk.hand_in(scope, nil)
      {:ok, %{issue: %{turn: turn}}} = Issues.get(c.sam, c.space.id, two.number)

      if match?({:ok, %{stage: %{type: :check}}}, Issues.get(c.sam, c.space.id, two.number)),
        do: {:ok, _} = Issues.result(c.sam, two.id, turn, :passed)

      assert who(next(c.space)) == "engineer-1"
      assert "issue.passed_to" in kinds(c.sam, c.space)

      {:ok, %{issue: %{claim: %{member: %{name: "sam"}}}}} =
        Issues.get(c.sam, c.space.id, one.number)
    end

    test "can be wanted for a role that the stage doesn't name", c do
      role("Designer", model: "a/model")
      {:ok, _} = Spaces.let_in_role(c.sam, c.space.id, "Designer")

      {:ok, _} =
        Issues.create(c.sam, c.space.id, %{title: "Logo", kind: "chore", member: "role:Designer"})

      assert who(next(c.space)) == "designer-1"

      assert {:error, _} =
               Issues.create(c.sam, c.space.id, %{
                 title: "x",
                 kind: "chore",
                 member: "role:Nobody"
               })

      assert {:ok, workers} = Issues.workers(c.sam, c.space.id)
      assert ["role:Engineer", "role:Designer"] = Enum.map(tl(workers), &elem(&1, 0))
    end
  end

  test "who leads the space hears once a day that nobody can take what waits", c do
    issue(c.space)
    issue(c.space)
    {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 0})
    for _ <- 1..3, do: refute(next(c.space))
    {%{notices: notices}, _} = Inbox.read(c.sam)
    assert [%{kind: "no_agents", body: %{"role" => "Engineer", "why" => "paused"}}] = notices
    # At the limit it's only a matter of time.
    {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
    Repo.delete_all(Issues.Notice)
    assert {_, _} = next(c.space)
    refute next(c.space)
    assert {%{notices: []}, _} = Inbox.read(c.sam)
  end

  test "a role without agents can be asked, or called to a meeting, and one comes", c do
    about = {:issue, issue(c.space).id}
    {:ok, able} = Questions.able(c.sam, c.space.id)
    assert "Engineer" in Enum.map(able, & &1.name)
    assert {:error, :not_found} = Questions.ask(c.sam, about, "role:Planner", "Why?")
    assert names() == []
    assert {:ok, question} = Questions.ask(c.sam, about, "role:Engineer", "Why?")
    assert names() == ["engineer-1"]
    assert question.to_id == Repo.get_by!(Member, name: "engineer-1").id
    assert "agent.came" in kinds(c.sam, c.space)

    role("Designer", model: "a/model")
    {:ok, _} = Spaces.let_in_role(c.sam, c.space.id, "Designer")
    attrs = %{"title" => "Now", "items" => ["What now?"], "members" => ["role:Designer"]}
    assert {:ok, _} = Meetings.call(c.sam, c.space.id, attrs)
    assert names() == ["designer-1", "engineer-1"]
  end

  test "a long list of issues costs no more questions to the database than a short one", c do
    {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
    issue(c.space)
    assert next(c.space)

    asked = fn ->
      {queries(fn -> refute next(c.space) end),
       queries(fn -> {:ok, _} = Issues.for_agents(c.sam, c.space.id) end)}
    end

    for _ <- 1..2, do: issue(c.space)
    few = asked.()
    for _ <- 1..15, do: issue(c.space)
    assert asked.() == few
  end

  defp queries(fun) do
    test = self()
    count = :counters.new(1, [])
    add = fn _, _, _, _ -> if self() == test, do: :counters.add(count, 1, 1) end
    :telemetry.attach("queries", [:agentboard, :repo, :query], add, nil)
    fun.()
    :telemetry.detach("queries")
    :counters.get(count, 1)
  end

  test "an answer in a chat takes no place from the work", c do
    {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
    {:ok, _} = Chats.post(c.sam, general(c.space).id, Ecto.UUID.generate(), "@engineer hello")
    assert {%{kind: :answer}, _} = next(c.space)
    issue(c.space)
    issue(c.space)
    assert {%{kind: :work}, _} = next(c.space)
    refute next(c.space)
  end

  test "a role is mentioned by its name, and one agent answers", c do
    chat = general(c.space)
    say = fn text, top -> Chats.post(c.sam, chat.id, Ecto.UUID.generate(), text, top) end
    {:ok, %{told: [%{name: "engineer-1"}]}} = say.("@engineer hello", nil)
    assert {_, scope} = next(c.space)
    :ok = Desk.answer(scope, "Hi")
    # In the thread the one that spoke there goes on, also if others are there.
    issue(c.space)
    issue(c.space)
    for _ <- 1..2, do: assert({_, _} = next(c.space))
    {:ok, [top], _} = Chats.recent(c.sam, chat.id)
    assert top.body["mentions"] == ["engineer-1", "engineer"]
    assert {:ok, %{told: [%{name: "engineer-1"}]}} = say.("@engineer more?", top.number)
    assert {:ok, %{told: [%{name: "engineer-2"}]}} = say.("@engineer-2 you?", top.number)
    # One that isn't let in tells nobody.
    role("Designer", model: "a/model")
    assert {:ok, %{told: []}} = say.("@designer hello", nil)
  end

  describe "the owner" do
    test "adds a role, whose name is there once", c do
      assert {:ok, role} = AgentRoles.add(c.sam, %{name: " QA lead ", model: "a/b:free", most: 2})
      assert %{name: "QA lead", slug: "qa-lead", most: 2, budget: 5_000_000} = role
      assert role.allows == Agentboard.Permissions.agent_role()

      for name <- ["qa lead", "QA-Lead", " ", "1st", String.duplicate("x", 23), "sam"],
          do: assert({:error, %{errors: [_ | _]}} = AgentRoles.add(c.sam, %{name: name}))

      assert List.last(AgentRoles.list(c.sam)).name == "QA lead"
      assert {:ok, %{name: "QA lead"}} = AgentRoles.get(c.sam, "qa LEAD")
      assert {:error, :not_found} = AgentRoles.get(c.sam, "nobody")
    end

    test "changes what it is for, its model, limit and money", c do
      assert {:ok, %{about: "Builds", budget: 1_500_000}} =
               AgentRoles.change(c.sam, "Engineer", %{"about" => " Builds ", "dollars" => "1.5"})

      for {field, wrong} <- [
            model: "what",
            dollars: "-1",
            dollars: "lots",
            most: 21,
            most: -1,
            about: String.duplicate("x", 101)
          ] do
        assert {:error, changeset} = AgentRoles.change(c.sam, "Engineer", %{field => wrong})
        assert Map.has_key?(errors_on(changeset), field)
      end

      assert {:error, :not_found} = AgentRoles.change(c.sam, "Nothing", %{about: "x"})
      assert {:ok, %{name: "Engineer"}} = AgentRoles.change(c.sam, "Engineer", %{name: "Other"})
    end

    test "says what it may do, in every space", c do
      ada = agent(name: "ada")

      for p <- [:files, :commands, :propose] do
        assert {:ok, role} = AgentRoles.allow(c.sam, "Engineer", to_string(p), false)
        refute p in role.allows
        refute p in may(ada, c.space)
      end

      assert {:ok, %{asks: [:files]}} = AgentRoles.allow(c.sam, "Engineer", "files", :ask)
      # What agents never do, and what isn't worth a question.
      for p <- ~w(manage_roles work nonsense),
          do: assert({:error, :not_found} = AgentRoles.allow(c.sam, "Engineer", p, true))

      assert {:error, :not_found} = AgentRoles.allow(c.sam, "Engineer", "delegate", :ask)
      assert {:error, :not_found} = AgentRoles.allow(c.sam, "Nothing", "files", true)
    end

    test "never gives agents what only people get, also not in the database" do
      for column <- ~w(allows asks) do
        assert_raise Postgrex.Error, ~r/agents_never_get_these/, fn ->
          Repo.query!(
            "UPDATE agent_roles SET #{column} = '{skip_review}' WHERE name = 'Engineer'"
          )
        end
      end
    end

    test "gives all agents of a role one budget", c do
      for _ <- 1..2, do: issue(c.space)
      [{_, one}, {_, two}] = for _ <- 1..2, do: next(c.space)
      assert {:ok, _} = Desk.reserve(one, 3_000_000)
      assert {:error, {:no_money, :role}} = Desk.reserve(two, 2_000_001)
      assert {:ok, _} = Desk.reserve(two, 2_000_000)
      issue(c.space)
      refute next(c.space)
      assert %{"Engineer" => %{spent: 5_000_000}} = AgentRoles.now(c.sam)
      assert {:ok, [%{lacks: :no_money}]} = Spaces.agent_roles(c.sam, c.space.id)
    end
  end

  test "closing an agent's account gives its work back and stops it", c do
    issue = issue(c.space)
    {run, scope} = next(c.space)
    {:ok, _} = Accounts.close(c.sam, run.member_id)
    refute Desk.alive?(scope)
    assert Repo.reload!(run).state == :stopped
    assert {:ok, %{stage: %{type: :wait}}} = Issues.get(c.sam, c.space.id, issue.number)
    assert Runs.agents(c.sam) == []
    assert "member.account_closed" in kinds(c.sam, c.space)
  end
end
