defmodule Agentboard.Issues.Making do
  @moduledoc """
  Puts new issues on the board. Like `Agentboard.Issues.Moves` it doesn't ask policy,
  expects to run inside `Agentboard.Events.Log`, and returns events.
  """
  import Ecto.Query
  alias Agentboard.Issues.{Issue, Moves, Order}
  alias Agentboard.Members.{AgentRole, Crew}
  alias Agentboard.{Policy, Repo}

  @doc """
  Adds an issue. `member` has it at once, or nobody for `nil`. It can be an agent role too, and
  then one of its agents takes it.
  """
  def insert(c, issue, attrs, member) do
    with {:ok, issue, events} <- add(c, issue, attrs) do
      {issue, taken} = give(c, issue, member)
      {:ok, issue, events ++ taken}
    end
  end

  defp add(c, issue, attrs) do
    ready = hd(c.flow.stages)
    last = Repo.one(from i in Issue, where: i.space_id == ^c.space.id, select: max(i.number)) || 0

    issue = %{
      issue
      | space_id: c.space.id,
        by_id: c.actor.id,
        number: last + 1,
        stage: ready.id,
        settings_version: c.version
    }

    with {:ok, issue} <- Repo.insert(Issue.changeset(issue, attrs)) do
      issue = %{issue | ref: "#{c.space.prefix}-#{issue.number}"}
      body = %{"kind" => to_string(issue.kind), "message" => issue.message_number}

      parent =
        issue.parent_id &&
          Moves.get!(issue.parent_id)

      body = if parent, do: Map.put(body, "parent", parent.ref), else: body
      {issue, entered} = Moves.enter(c, issue, ready)
      {:ok, issue, [Moves.event(c, issue, "issue.created", body) | entered]}
    end
  end

  @doc """
  Gives an issue that is Ready to a member. If it waits for others, they get it after that.
  With an agent role it stays Ready, and an agent takes it when there is a place for one.
  """
  def give(_c, issue, nil), do: {issue, []}

  def give(c, issue, %AgentRole{} = role) do
    changes = [agent_role: role.name, role_asked_at: DateTime.utc_now(), for_id: nil]
    issue = issue |> Ecto.Changeset.change(changes) |> Repo.update!()
    {issue, [Moves.event(c, issue, "issue.for_role", %{"role" => role.name})]}
  end

  def give(%{actor: actor} = c, issue, member) do
    cond do
      # A person who takes it themselves doesn't have to wait.
      (member.id != actor.id or actor.kind == :agent) and Order.waits?(issue) ->
        later(c, issue, member)

      member.id == actor.id ->
        {issue, entered} = Moves.take(c, issue, member)
        {issue, [Moves.event(c, issue, "issue.claimed") | entered]}

      true ->
        {issue, entered} = Moves.take(c, issue, member)
        # Nobody did it, if a part goes back to the agent that handed it over.
        if actor.id, do: Moves.notify(member.id, issue, "given", %{"by" => actor.name})
        {issue, [Moves.event(c, issue, "issue.given", %{"member" => member.name}) | entered]}
    end
  end

  defp later(c, issue, member) do
    issue = issue |> Ecto.Changeset.change(for_id: member.id) |> Repo.update!()
    {issue, [Moves.event(c, issue, "issue.planned_for", %{"member" => member.name})]}
  end

  @doc """
  Makes the issues of a plan that was approved, as parts of `parent` unless that's `nil`.
  Returns them in the same order, with the events.
  """
  def from_plan(c, plan, parent) do
    # They wait for what the whole waited for.
    before = if parent, do: Enum.filter(Order.first(parent), &is_nil(&1.finished_at)), else: []

    {issues, events} =
      Enum.map_reduce(plan.parts, [], fn part, events ->
        issue = %Issue{
          parent_id: parent && parent.id,
          epic_id: parent && parent.epic_id,
          chat_id: plan.chat_id,
          checklist: for(t <- part["checklist"], do: %{"text" => t, "done" => false})
        }

        attrs = Map.update!(part, "kind", &Order.kind_of_part(parent, &1))
        # It was checked when it was proposed.
        {:ok, issue, more} = add(c, issue, attrs)
        for other <- before, do: Order.add(issue, other)
        {issue, events ++ more}
      end)

    for {issue, part} <- Enum.zip(issues, plan.parts),
        n <- part["after"],
        do: Order.add(issue, Enum.at(issues, n - 1))

    # An agent can be named too, if another one hands parts of its work over.
    members = Repo.all(Policy.members_who(c.space, :work))
    workers = Map.new(members ++ workers(c.space), &{AgentRole.key(&1), &1})

    # Only now, because nobody gets one that waits for another. Someone who left since it was
    # proposed doesn't get any.
    given =
      for {issue, part} <- Enum.zip(issues, plan.parts),
          member = workers[part["member"]],
          {_, events} =
            if(Order.waits?(issue) and not is_struct(member, AgentRole),
              do: later(c, issue, member),
              else: give(c, issue, member)
            ),
          event <- events,
          do: event

    {issues, events ++ given}
  end

  @doc "Who can be given an issue in a space: the people, the lead first, and the agent roles."
  def workers(space),
    do: Repo.all(Policy.people_who(space, :work)) ++ Enum.map(Crew.let_in(space), &elem(&1, 0))
end
