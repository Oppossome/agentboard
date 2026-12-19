defmodule Agentboard.JobsTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Accounts, Events, Issues, Jobs, Members, Policy, Runs, Spaces}

  setup do
    owner = owner()
    agent = agent(model: "a/model")
    %{owner: scope(owner), agent: agent, space: space(owner, :open, [agent])}
  end

  # Without what came with meetings, which changes nothing here.
  defp may(agent, space),
    do: Policy.permissions(Repo.reload!(agent), space) -- [:call_meetings, :speak_up, :delegate]

  test "an agent can do what both its role and its job allow", %{owner: owner} = c do
    everything = [:work, :post, :files, :commands]
    assert may(c.agent, c.space) == everything

    # Its role allows no arranging of chats, and its job does.
    assert :arrange_chats in Enum.find(Jobs.list(owner), &(&1.name == "Engineer")).allows
    {:ok, _} = Spaces.allow_role(owner, c.space.id, "agent", "arrange_chats", true)
    assert may(c.agent, c.space) == [:work, :post, :arrange_chats, :files, :commands]

    for p <- [:arrange_chats, :commands, :files, :post] do
      assert {:ok, job} = Jobs.allow(owner, "Engineer", to_string(p), false)
      refute p in job.allows
      refute p in may(c.agent, c.space)
    end

    assert may(c.agent, c.space) == [:work]
    {:ok, _} = Jobs.allow(owner, "Engineer", "files", true)
    assert may(c.agent, c.space) == [:work, :files]

    # What nobody can give an agent can't come from its job either.
    for p <- ~w(manage_roles nonsense),
        do: assert({:error, :not_found} = Jobs.allow(owner, "Engineer", p, true))

    assert {:error, :not_found} = Jobs.allow(owner, "Nothing", "work", true)
  end

  test "a space can allow less in the copy of the project", %{owner: owner, space: space} = c do
    {:ok, _} = Spaces.change_settings(owner, space.id, %{commands: :none})
    assert may(c.agent, space) == [:work, :post, :files]
    {:ok, _} = Spaces.change_settings(owner, space.id, %{commands: :list, files: false})
    # Commands can change files too.
    assert may(c.agent, space) == [:work, :post]
    {:ok, _} = Spaces.change_settings(owner, space.id, %{files: true})
    assert may(c.agent, space) == [:work, :post, :files, :commands]
    # People don't work in a copy.
    {:ok, found} = Spaces.get(owner, space.id)
    refute :files in found.may
  end

  test "an agent that can't work any more gives its work back at once", %{owner: owner} = c do
    for change <- [
          fn -> Jobs.allow(owner, "Engineer", "work", false) end,
          fn -> Members.change_agent(owner, c.agent.id, %{job: "Reviewer"}) end
        ] do
      issue = taken(c.space, c.agent)
      {:ok, _} = change.()

      assert {:ok, %{stage: %{type: :wait}}} =
               Issues.get(owner, c.space.id, issue.number)

      assert {:error, :forbidden} = Issues.claim(scope(c.agent), issue.id)
      assert {:error, :not_found} = Issues.give(owner, issue.id, c.agent.id)
      {:ok, _} = Jobs.allow(owner, "Engineer", "work", true)
    end
  end

  test "a new job starts with everything, and its name is there once", %{owner: owner} do
    assert {:ok, %{name: "Tester", allows: allows}} = Jobs.add(owner, %{name: " Tester "})
    assert allows == Agentboard.Permissions.job()
    assert {:error, changeset} = Jobs.add(owner, %{name: "tester"})
    assert %{name: ["is already the name of a job"]} = errors_on(changeset)
    assert {:error, _} = Jobs.add(owner, %{name: " "})
    assert List.last(Jobs.list(owner)).name == "Tester"
  end

  test "what a job is for can be said anew", %{owner: owner} do
    assert {:ok, %{name: "Reviewer", about: "Finds what could be simpler"}} =
             Jobs.describe(owner, "Reviewer", " Finds what could be simpler ")

    assert {:ok, %{about: ""}} = Jobs.describe(owner, "Reviewer", "")
    assert {:error, changeset} = Jobs.describe(owner, "Reviewer", String.duplicate("x", 101))
    assert %{about: [_]} = errors_on(changeset)
    assert {:error, :not_found} = Jobs.describe(owner, "Nobody", "x")
    assert Enum.find(Jobs.list(owner), &(&1.name == "Reviewer")).about == ""
  end

  test "an agent has a job, a model and money", %{owner: owner} do
    assert {:ok, %{job: "Engineer", model: nil, budget: 5_000_000}} =
             Members.add_agent(owner, %{name: "one"})

    attrs = %{"name" => "two", "job" => "Planner", "model" => "a/b:free", "dollars" => "1.5"}
    assert {:ok, two} = Members.add_agent(owner, attrs)
    assert %{job: "Planner", model: "a/b:free", budget: 1_500_000} = two

    for {field, wrong} <- [job: "Boss", model: "what", dollars: "-1", dollars: "lots"] do
      attrs = %{"name" => "three", to_string(field) => wrong}
      assert {:error, changeset} = Members.add_agent(owner, attrs)
      assert Map.has_key?(errors_on(changeset), field)
      assert {:error, _} = Members.change_agent(owner, two.id, Map.delete(attrs, "name"))
    end

    # The name stays, and only an agent can be changed.
    assert {:ok, %{name: "two", budget: 2_000_000}} =
             Members.change_agent(owner, two.id, %{"name" => "x", "dollars" => "2"})

    assert {:error, :not_found} = Members.change_agent(owner, person().id, %{"dollars" => "2"})
  end

  test "closing an agent's account gives its work back and stops it", %{owner: owner} = c do
    issue = taken(c.space, c.agent)

    assert {run, scope} =
             Agentboard.Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)

    {:ok, _} = Accounts.close(owner, c.agent.id)
    refute Agentboard.Desk.alive?(scope)
    assert Repo.reload!(run).state == :stopped
    assert {:ok, %{stage: %{type: :wait}}} = Issues.get(owner, c.space.id, issue.number)
    assert Runs.agents(owner) == []
    assert {:ok, events} = Events.recent(owner, c.space.id)
    assert "member.account_closed" in Enum.map(events, & &1.kind)
    refute Agentboard.Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
  end
end
