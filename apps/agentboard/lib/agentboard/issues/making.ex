defmodule Agentboard.Issues.Making do
  @moduledoc """
  Puts new issues on the board. Like `Agentboard.Issues.Moves` it doesn't ask policy,
  expects to run inside `Agentboard.Events.Log`, and returns events.

  Nobody chooses an agent role for an issue. A person can have it, or else it's for whoever
  the workflow says.
  """
  import Ecto.Query
  alias Agentboard.Issues.{Issue, Moves, Order}
  alias Agentboard.{Policy, Repo}

  @doc "Adds an issue. `member` has it at once, or nobody for `nil`."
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

  @doc "Gives an issue that is Ready to a member. If it waits for others, they get it after that."
  def give(_c, issue, nil), do: {issue, []}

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
        if actor.id, do: Moves.notify(member.id, issue, "given", %{"by" => actor.name})
        {issue, [Moves.event(c, issue, "issue.given", %{"member" => member.name}) | entered]}
    end
  end

  defp later(c, issue, member) do
    issue = issue |> Ecto.Changeset.change(for_id: member.id) |> Repo.update!()
    {issue, [Moves.event(c, issue, "issue.planned_for", %{"member" => member.name})]}
  end

  @doc """
  Makes the issues of a plan that was approved. With an issue in `origin`, they take its
  place: they are in its epic, and come after what it came after. What came after it comes
  after all of them. Ending the issue itself is up to the caller. Returns them in the same
  order, with the events.
  """
  def from_plan(c, plan, origin) do
    # What it waited for, they wait for too.
    before = if origin, do: Enum.filter(Order.first(origin), &is_nil(&1.finished_at)), else: []

    base = %Issue{
      split_from_id: origin && origin.id,
      epic_id: origin && origin.epic_id,
      chat_id: plan.chat_id
    }

    {issues, events} = make(c, base, origin, plan.parts)
    for issue <- issues, other <- before, do: Order.add(issue, other)

    if origin do
      for other <- Order.later(origin) do
        Order.remove(other, origin)
        for issue <- issues, do: Order.add(other, issue)
      end
    end

    # Someone who left since it was proposed doesn't get any.
    people = Map.new(Repo.all(Policy.people_who(c.space, :work)), &{&1.id, &1})

    # Only now, because nobody gets one that waits for another.
    given =
      for {issue, part} <- Enum.zip(issues, plan.parts),
          member = people[part["member"]],
          {_, events} =
            if(Order.waits?(issue), do: later(c, issue, member), else: give(c, issue, member)),
          event <- events,
          do: event

    {issues, events ++ given}
  end

  @doc """
  Makes sub-issues of `parent` for whoever the workflow says. They are read and checked
  already. Returns them in the same order, with the events.
  """
  def parts(c, parent, parts) do
    make(c, %Issue{parent_id: parent.id, epic_id: parent.epic_id}, parent, parts)
  end

  # Security or data work stays that, so each of them gets the same checks.
  defp make(c, base, like, parts) do
    {issues, events} =
      Enum.map_reduce(parts, [], fn part, events ->
        issue = %{
          base
          | checklist: for(t <- part["checklist"], do: %{"text" => t, "done" => false})
        }

        attrs = Map.update!(part, "kind", &Order.kind_of_part(like, &1))
        # It was checked when it was proposed.
        {:ok, issue, more} = add(c, issue, attrs)
        {issue, events ++ more}
      end)

    for {issue, part} <- Enum.zip(issues, parts),
        n <- part["after"],
        do: Order.add(issue, Enum.at(issues, n - 1))

    {issues, events}
  end

  @doc "Who can be given an issue in a space: the people, the lead first."
  def workers(space), do: Repo.all(Policy.people_who(space, :work))
end
