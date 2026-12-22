defmodule Agentboard.Issues.Passing do
  @moduledoc """
  How agents get help from other agent roles with an issue. Like `Agentboard.Issues.Moves` it
  doesn't ask policy, expects to run inside `Agentboard.Events.Log`, and returns events.

  An agent passes its issue to another role, with a reason. The issue stays in its stage, and
  an agent of that role works on it. When that one hands it in, the issue doesn't move on: it
  goes back to the agent that passed it. It also goes back when nobody of that role goes on
  with it. If that agent can't work here any more, the issue is for whoever the workflow says.

  An agent can also split off sub-issues, which are issues like any other, and wait for them.
  They go to whoever the workflow says, and their role pays for them.

  Each role pays for the work of its own agents. Nothing is set aside for another one.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Issues.{Issue, Making, Moves}
  alias Agentboard.Members.{AgentRole, Crew}
  alias Agentboard.{Policy, Repo}

  ## Reading

  @doc "The roles that an agent can pass an issue to, in the order they were let in."
  def roles(space, agent) do
    for {role, _} <- Crew.let_in(space),
        role.name != agent.job,
        Crew.lacks(role, space, :work) == nil,
        do: role
  end

  @doc "How many issues above this one it is a sub-issue of."
  def depth(%{parent_id: nil}), do: 0
  def depth(issue), do: 1 + depth(Repo.get!(Issue, issue.parent_id))

  @doc "The ids of the issues with a sub-issue that isn't finished, as a query."
  def unfinished do
    from i in Issue, where: not is_nil(i.parent_id) and is_nil(i.finished_at), select: i.parent_id
  end

  @doc "Whether a sub-issue of it isn't finished."
  def open_parts?(issue),
    do: Repo.exists?(from i in Issue, where: i.parent_id == ^issue.id and is_nil(i.finished_at))

  @doc "Whether it ever had sub-issues."
  def parts?(issue), do: Repo.exists?(from i in Issue, where: i.parent_id == ^issue.id)

  @doc """
  The agent that can answer for whoever has an issue: the one that passed it on, or that has
  what it's a sub-issue of, and so on up. Not one of `not_these`, and only those further up
  than `past`, if that one is above it. `nil` if there is none.
  """
  def above(space, issue, not_these \\ [], past \\ nil) do
    ids = up(issue)
    ids = if past in ids, do: ids |> Enum.drop_while(&(&1 != past)) |> tl(), else: ids

    Enum.find_value(ids, fn id ->
      if id not in not_these, do: able(space, :post, id)
    end)
  end

  # The nearest first.
  defp up(nil), do: []

  defp up(issue) do
    parent = issue.parent_id && Repo.get!(Issue, issue.parent_id)
    holder = parent && with(%{member: member} <- Moves.holder(parent), do: member.id)
    Enum.reject([issue.back_to_id, holder], &is_nil/1) ++ up(parent)
  end

  @doc "The agent that gets a passed issue back, if it can still work here, or `nil`."
  def back_to(_space, %{back_to_id: nil}), do: nil
  def back_to(space, issue), do: able(space, :work, issue.back_to_id)

  defp able(space, permission, id),
    do: Repo.one(from m in Policy.agents_who(space, permission), where: m.id == ^id)

  ## Passing on

  @doc """
  The agent in `c` passes the issue it has to an agent of `role`, which takes it at once and
  starts when there's a place. `why` is checked already.
  """
  def pass(c, issue, %AgentRole{} = role, why) do
    changes = [
      agent_role: role.name,
      role_asked_at: DateTime.utc_now(),
      back_to_id: c.actor.id,
      pass_reason: why
    ]

    issue = issue |> change(changes) |> Repo.update!()
    {member, came} = Crew.pick(role, first: Crew.had(issue))
    passed = Moves.hand_to(c, issue, member)
    body = %{"role" => role.name, "why" => why}
    {Moves.get!(issue.id), came ++ [Moves.event(c, issue, "issue.passed_on", body) | passed]}
  end

  @doc """
  Gives a passed issue back to the agent that passed it, which goes on with it in the same
  stage. It doesn't wait for a place, because it had one.
  """
  def give_back(c, issue, member) do
    stage = Moves.stage(issue)
    role = if stage.who == :agent and member.job != stage.job, do: member.job

    issue =
      issue
      |> change(agent_role: role, back_to_id: nil, pass_reason: nil)
      |> Repo.update!()

    passed = Moves.hand_to(c, issue, member)
    event = Moves.event(c, issue, "issue.passed_back", %{"member" => member.name})
    {Moves.get!(issue.id), passed ++ [event]}
  end

  @doc "Forgets that it was passed on, because it moved or is for anyone now."
  def forget(%{back_to_id: nil} = issue), do: issue

  def forget(issue),
    do: issue |> change(agent_role: nil, back_to_id: nil, pass_reason: nil) |> Repo.update!()

  ## Sub-issues

  @doc """
  Makes sub-issues of the issue that the agent in `c` has, for whoever the workflow says. The
  agent keeps its issue, its time stops, and it goes on when all of them have ended. `parts`
  are read and checked already, see `Agentboard.Desk.split_off/2`.
  """
  def split_off(c, issue, parts) do
    {made, events} = Making.parts(c, issue, parts)
    Moves.stop_time(issue)
    body = %{"issues" => Enum.map(made, & &1.ref)}
    {made, [Moves.event(c, issue, "issue.split_off", body) | events]}
  end
end
