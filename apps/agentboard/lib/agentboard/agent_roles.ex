defmodule Agentboard.AgentRoles do
  @moduledoc """
  The roles that bring in agents, see `Agentboard.Members.AgentRole`. The owner sets them up,
  and never a single agent. `Agentboard.Spaces` lets them into a space.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Claim, Moves}
  alias Agentboard.Members.{AgentRole, Crew}
  alias Agentboard.{Permissions, Policy, Repo}
  alias Agentboard.Runs.{Cost, Run}
  alias Agentboard.Spaces.Settings

  @doc "All of them, the oldest first. Anyone can see them."
  def list(scope), do: Policy.with_actor(scope, fn _ -> AgentRole.all() end)

  @doc "One role by its name, in any spelling of capitals."
  def get(scope, name) do
    with {:ok, _} <- Policy.actor(scope) do
      case Enum.find(AgentRole.all(), &(String.downcase(&1.name) == String.downcase(name))) do
        nil -> {:error, :not_found}
        role -> {:ok, role}
      end
    end
  end

  @doc """
  How each role does right now, by its name: how many of its agents are `working`, what they
  `spent` today, which `agents` it has that this member knows, and which issues are `waiting`
  for one in a space they can read. The numbers count all spaces, also those they can't see.
  `states` says of each agent by its id whether it's `:running`, `:waiting` with work that takes
  no place, such as for an answer or for others, or `:free`.
  """
  def now(scope) do
    Policy.with_actor(scope, %{}, fn actor ->
      agents =
        Repo.all(from m in Policy.known_members(actor), where: m.kind == :agent)
        |> Enum.sort_by(&Crew.number/1)
        |> Enum.group_by(& &1.job)

      waiting = Crew.waiting(Policy.readable_spaces(actor))
      states = states(agents |> Map.values() |> List.flatten() |> Enum.map(& &1.id))

      Map.new(AgentRole.all(), fn role ->
        {role.name,
         %{
           working: Crew.working(role),
           spent: Cost.of_role(role),
           agents: Map.get(agents, role.name, []),
           states: states,
           waiting: for({name, issue} <- waiting, name == role.name, do: issue)
         }}
      end)
    end)
  end

  defp states(ids) do
    running = Repo.all(from r in Run.at_work(), where: r.member_id in ^ids, select: r.member_id)

    holding =
      Repo.all(
        from c in Claim,
          join: i in assoc(c, :issue),
          where: c.member_id in ^ids and is_nil(c.ended_at) and is_nil(i.finished_at),
          select: c.member_id
      )

    Map.new(ids, fn id ->
      cond do
        id in running -> {id, :running}
        id in holding -> {id, :waiting}
        true -> {id, :free}
      end
    end)
  end

  @doc """
  Where a role works, of the spaces that this member can read. Each is a map with the `space`,
  the names of the `stages` that the role has there, and why it `lacks` something, see
  `Agentboard.Members.Crew.lacks/3`.
  """
  def places(scope, name) do
    Policy.with_actor(scope, fn actor ->
      spaces =
        from s in Policy.readable_spaces(actor),
          where: s.id in subquery(Crew.space_ids(name)),
          order_by: s.name

      for space <- Repo.all(spaces) do
        {settings, _} = Settings.newest(space)

        %{
          space: space,
          stages:
            for(s <- settings.workflow.stages, s.who == :agent and s.job == name, do: s.name),
          lacks: Crew.lacks(name, space, nil)
        }
      end
    end)
  end

  @doc """
  Adds one, with a `name`, what it's `about`, its `model`, how many may work at once as `most`,
  and the `dollars` for a day.
  """
  def add(scope, attrs) do
    with {:ok, _} <- Policy.organisation(scope, :change_agent_roles) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :change_agent_roles),
             {:ok, role} <- Repo.insert(AgentRole.new(attrs)),
             do:
               {:ok, AgentRole.load(role), {actor.id, "agent_role.added", %{"role" => role.name}}}
      end)
    end
  end

  @doc """
  Changes all but the name: what it's `about`, its `model`, `most` or `dollars`. It counts at
  once, for new runs. What agents work on goes on, also if there are more than may work now.
  """
  def change(scope, name, attrs) do
    everywhere(scope, name, fn actor, role ->
      with {:ok, new} <- Repo.update(AgentRole.changeset(role, attrs)) do
        changes =
          for field <- [:about, :model, :most, :budget],
              {old, new} = {Map.get(role, field), Map.get(new, field)},
              old != new,
              do: %{"field" => "#{field}", "old" => old, "new" => new}

        body = %{"role" => role.name, "changes" => changes}
        # Without a model they do nothing, so others have to check what they were asked to.
        other? = is_nil(new.model) != is_nil(role.model) or new.most == 0 != (role.most == 0)
        settled = if other?, do: Moves.settle_everywhere(actor), else: []

        if changes == [],
          do: {:ok, AgentRole.load(new), []},
          else:
            {:ok, AgentRole.load(new), [{nil, {actor.id, "agent_role.changed", body}} | settled]}
      end
    end)
  end

  @doc """
  Says whether the agents of a role may do something: `true`, `false`, or `:ask` if they have
  to ask a person first. It's the same in every space, and counts at once.
  """
  def allow(scope, name, permission, how) when how in [true, false, :ask] do
    everywhere(scope, name, fn actor, role ->
      # Some things aren't worth a question.
      known = if how == :ask, do: Permissions.ask(), else: Permissions.agent_role()

      case Permissions.load([permission], known) do
        [permission] ->
          name_of = to_string(permission)
          allows = List.delete(role.allows, name_of) ++ if(how, do: [name_of], else: [])
          asks = List.delete(role.asks, name_of) ++ if(how == :ask, do: [name_of], else: [])
          new = role |> Ecto.Changeset.change(allows: allows, asks: asks) |> Repo.update!()
          body = %{"role" => name, "permission" => name_of, "on" => how != false}
          body = if how == :ask, do: Map.put(body, "ask", true), else: body

          events = [
            {nil, {actor.id, "agent_role.allowed", body}} | Moves.settle_everywhere(actor)
          ]

          {:ok, AgentRole.load(new), events}

        [] ->
          {:error, :not_found}
      end
    end)
  end

  defp everywhere(scope, name, fun) do
    with {:ok, _} <- Policy.organisation(scope, :change_agent_roles) do
      Log.write_everywhere(fn ->
        with {:ok, actor} <- Policy.organisation(scope, :change_agent_roles),
             %AgentRole{} = role <- Repo.get(AgentRole, name) do
          fun.(actor, role)
        else
          nil -> {:error, :not_found}
          error -> error
        end
      end)
    end
  end
end
