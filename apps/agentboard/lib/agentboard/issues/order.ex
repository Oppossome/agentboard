defmodule Agentboard.Issues.Order do
  @moduledoc """
  Which issues wait for others. Like `Agentboard.Issues.Moves` it doesn't ask policy,
  expects to run inside `Agentboard.Events.Log`, and returns events.

  An issue waits for those that come first, for its own parts, while a plan for it isn't
  decided, and while a meeting talks about it. Agents leave it alone then. Someone who should do it gets it once it's free.

  With parts, it's done when the last of them is. If something on its checklist is still
  open, it's Ready instead, for someone to do what's missing.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Issues.{Handing, Issue, Moves, Plan, Question}
  alias Agentboard.Meetings.Meeting
  alias Agentboard.{Policy, Repo, Workflow}

  @doc "The ids of the issues that wait, as a query."
  def waiting do
    after_others =
      from a in "issue_after",
        join: i in Issue,
        on: i.id == a.after_id,
        where: is_nil(i.finished_at),
        select: %{id: a.issue_id}

    parts =
      from i in Issue,
        where: not is_nil(i.parent_id) and is_nil(i.finished_at),
        select: %{id: i.parent_id}

    plans = from p in Plan.pending(), where: not is_nil(p.issue_id), select: %{id: p.issue_id}

    meetings = from m in Meeting.open(), where: not is_nil(m.issue_id), select: %{id: m.issue_id}
    waiting = after_others |> union_all(^parts) |> union_all(^plans) |> union_all(^meetings)
    from w in subquery(waiting), select: w.id
  end

  @doc """
  The ids of the issues where the work or the check waits for an answer or a meeting, as a
  query.
  """
  def held do
    asked =
      from q in Question.open(),
        where: not is_nil(q.issue_id) and q.holds,
        select: %{id: q.issue_id}

    meetings = from m in Meeting.open(), where: not is_nil(m.issue_id), select: %{id: m.issue_id}
    from w in subquery(union_all(asked, ^meetings)), select: w.id
  end

  def held?(issue),
    do: Repo.exists?(from i in Issue, where: i.id == ^issue.id and i.id in subquery(held()))

  def waits?(issue),
    do: Repo.exists?(from i in Issue, where: i.id == ^issue.id and i.id in subquery(waiting()))

  @doc "The open issues that come before others, as pairs of ids and names, in a space."
  def waits_for(space_id) do
    Repo.all(
      from a in "issue_after",
        join: i in subquery(Moves.query()),
        on: i.id == a.after_id,
        where: i.space_id == ^space_id and is_nil(i.finished_at),
        order_by: i.number,
        select: {type(a.issue_id, :binary_id), i.ref}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  def first(issue),
    do: others(from a in "issue_after", where: a.issue_id == ^dump(issue), select: a.after_id)

  def later(issue),
    do: others(from a in "issue_after", where: a.after_id == ^dump(issue), select: a.issue_id)

  defp others(ids),
    do:
      Repo.all(from [issue: i] in Moves.query(), where: i.id in subquery(ids), order_by: i.number)

  defp dump(%{id: id}), do: Ecto.UUID.dump!(id)

  @doc """
  Whether `issue` can come after `other`. Not if that one waits for it already, also over
  others in between, or they would wait for ever.
  """
  def possible?(issue, other), do: issue.id not in reach([other.id], MapSet.new())

  defp reach([], seen), do: seen

  defp reach(ids, seen) do
    seen = MapSet.union(seen, MapSet.new(ids))

    first =
      Repo.all(
        from a in "issue_after",
          where: a.issue_id in type(^ids, {:array, :binary_id}),
          select: type(a.after_id, :binary_id)
      )

    parts = Repo.all(from i in Issue, where: i.parent_id in ^ids, select: i.id)
    reach(Enum.reject(Enum.uniq(first ++ parts), &(&1 in seen)), seen)
  end

  def add(issue, other) do
    Repo.insert_all("issue_after", [%{issue_id: dump(issue), after_id: dump(other)}],
      on_conflict: :nothing
    )
  end

  def remove(issue, other) do
    {count, _} =
      Repo.delete_all(
        from a in "issue_after",
          where: a.issue_id == ^dump(issue) and a.after_id == ^dump(other)
      )

    count == 1
  end

  ## Going on

  @doc "An issue is finished, so others may not have to wait any more. Returns their events."
  def after_done(c, issue) do
    parent =
      issue.parent_id &&
        Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^issue.parent_id)

    if(parent, do: go_on(c, parent), else: []) ++
      Enum.flat_map(later(issue), &go_on(c, &1))
  end

  @doc """
  Something about an issue changed that it may have waited for. It's finished if all of it
  was done in parts, or goes to whoever should do it.
  """
  def go_on(c, %{id: id}) do
    # Read again, because something before this may have moved it.
    issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^id)

    cond do
      issue.finished_at -> []
      Moves.holder(issue) -> goes_on(issue)
      waits?(issue) -> []
      done_in_parts?(issue) -> finish(c, issue)
      issue.for_id -> start(c, issue)
      true -> []
    end
  end

  # Whoever waited for parts that they handed over can go on, unless others still have some.
  defp goes_on(issue) do
    if Handing.parts?(issue), do: Moves.go_on(issue)
    []
  end

  defp done_in_parts?(issue) do
    parts =
      Repo.all(
        from i in Issue,
          where: i.parent_id == ^issue.id and is_nil(i.dropped),
          select: i.kind
      )

    # Something that was handed in for the issue itself has to pass its own checks. And what
    # an agent hands over isn't all that there is to do, or nobody has said so.
    parts != [] and issue.version == 0 and Enum.all?(issue.checklist, & &1["done"]) and
      not Handing.parts?(issue) and
      (issue.kind not in strict() or Enum.all?(parts, &(&1 in strict())))
  end

  # Work that a person may have to see was seen in its parts, if they were that kind too.
  defp strict, do: Enum.map(Workflow.strict_kinds(), &String.to_existing_atom/1)

  # Each part went through its own checks, and there's nothing else to look at.
  defp finish(c, issue) do
    c = nobody(c)
    {_, events} = Moves.enter(c, issue, List.last(c.flow.stages))
    [Moves.event(c, issue, "issue.parts_done") | events]
  end

  # Nobody did this at that moment, so nobody is named.
  defp nobody(c), do: %{c | actor: %{id: nil}}

  defp start(c, issue) do
    c = nobody(c)

    case Repo.one(from m in Policy.members_who(c.space, :work), where: m.id == ^issue.for_id) do
      nil ->
        issue |> change(for_id: nil) |> Repo.update!()
        []

      member ->
        {issue, entered} = Moves.take(c, issue, member)
        Moves.notify(member.id, issue, "free")
        body = %{"member" => member.name, "waited" => true}
        [Moves.event(c, issue, "issue.given", body) | entered]
    end
  end

  @doc "The parts of security or data work are that too, so each of them gets the same checks."
  def kind_of_part(nil, kind), do: kind

  def kind_of_part(parent, kind) do
    own = to_string(parent.kind)
    strict = Workflow.strict_kinds()
    if own in strict and kind not in strict, do: own, else: kind
  end
end
