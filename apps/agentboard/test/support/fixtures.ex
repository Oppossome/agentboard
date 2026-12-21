defmodule Agentboard.Fixtures do
  @moduledoc """
  Made-up members and spaces for tests. An agent gets a name of its own here, and what is
  given for it goes to its role: its `model` and its `budget`. As many of the role may work
  as were made, unless `limit/2` says something else. So a test that makes `ada` and `bob`
  sees nobody else, until one of them can't do something.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  import Ecto.Query, only: [from: 2]
  alias Agentboard.{Repo, Scope, Spaces}
  alias Agentboard.Members.{AgentRole, Member}

  @password "correct horse battery"
  def password, do: @password

  def person(attrs \\ %{}), do: member(Map.merge(%{kind: :person}, Map.new(attrs)))
  def owner(attrs \\ %{}), do: person(Map.put(Map.new(attrs), :owner, true))

  def agent(attrs \\ %{}) do
    {theirs, own} = Map.split(Map.new(attrs), [:model, :budget])
    agent = member(Map.merge(%{kind: :agent}, own))
    count = Repo.aggregate(from(m in Member, where: m.job == ^agent.job), :count)
    role(agent.job, Map.put(theirs, :most, min(count, AgentRole.most())))
    agent
  end

  @doc "Changes an agent role, by its name."
  def role(name, changes) do
    AgentRole |> Repo.get!(name) |> Ecto.Changeset.change(changes) |> Repo.update!()
  end

  defp member(attrs) do
    hash = if attrs.kind == :person, do: Argon2.hash_pwd_salt(@password)

    defaults = %{
      name: "m#{System.unique_integer([:positive])}",
      job: if(attrs.kind == :agent, do: "Engineer", else: ""),
      password_hash: hash
    }

    Repo.insert!(struct!(Member, Map.merge(defaults, attrs)))
  end

  def scope(member), do: %Scope{member: member}

  @doc "Makes all vectors that are missing, as the server does by itself."
  def learn do
    case Agentboard.Meaning.Keeper.work() do
      {:more, _} -> learn()
      {:done, _} -> :ok
    end
  end

  @doc "The chat that every space has."
  def general(space), do: Repo.get_by!(Agentboard.Chats.Chat, space_id: space.id, name: "General")

  @doc """
  A space with this lead, these other people, and the roles of these agents. Its workflow is
  the usual one, also where nobody can do what's in it.
  """
  def space(lead, access \\ :open, others \\ []) do
    roles = ~w(Engineer Designer Reviewer Planner)
    attrs = %{name: "A space", access: access, agent_roles: roles}
    {:ok, space} = Spaces.create(scope(lead), attrs)

    Repo.delete_all(
      from l in "space_agent_roles", where: l.space_id == type(^space.id, :binary_id)
    )

    for other <- others, do: bring_in(space, other)
    space
  end

  @doc "Brings a person into a space, or lets in the role of an agent."
  def bring_in(space, member) do
    lead = scope(Repo.get!(Member, space.lead_id))

    if member.kind == :person,
      do: {:ok, _} = Spaces.bring_in(lead, space.id, member.id),
      else: {:ok, _} = Spaces.let_in_role(lead, space.id, member.job)
  end

  @doc "Lets the role of an agent work in a space no more."
  def let_go(space, agent) do
    lead = scope(Repo.get!(Member, space.lead_id))
    {:ok, _} = Spaces.remove_agent_role(lead, space.id, agent.job)
  end

  @doc "An issue in a space, that is Ready."
  def issue(space, kind \\ "feature") do
    lead = Repo.get!(Member, space.lead_id)
    {:ok, issue} = Agentboard.Issues.create(scope(lead), space.id, %{title: "Work", kind: kind})
    issue
  end

  @doc "The same issue, taken by this member."
  def taken(space, member, kind \\ "feature") do
    {:ok, issue} = Agentboard.Issues.claim(scope(member), issue(space, kind).id)
    issue
  end
end
