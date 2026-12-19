defmodule Agentboard.Runs.Share do
  @moduledoc """
  How agents share their money, in millionths of a dollar.

  What an agent hands over comes out of its own money. All of it is set aside at that
  moment, and what nobody spent is free again at the end. So nobody can pass on more than
  they were given, and an agent can't get around its budget by letting others work.

  Whoever gets a part still can't spend more in a day than the owner allows them. The money
  of the space counts each request once, see `Agentboard.Runs.Cost`.
  """
  import Ecto.Query
  alias Agentboard.Issues.{Handover, Issue}
  alias Agentboard.Repo
  alias Agentboard.Runs.{Cost, Run}

  @doc "What an agent spent and handed over today, which starts at midnight UTC."
  def today(agent), do: Cost.today(member_id: agent.id) + handed_today(agent)

  @doc """
  What counts as spent today for what an agent handed over. With `spaces`, a query, only
  what it handed over there.
  """
  def handed_today(agent, spaces \\ nil) do
    given = from h in Handover, where: h.from_id == ^agent.id
    given = if spaces, do: where(given, [h], h.space_id in subquery(ids(spaces))), else: given

    recent =
      from h in given, where: is_nil(h.ended_at) or h.ended_at >= ^midnight()

    recent |> Repo.all() |> Enum.map(&charged_today/1) |> Enum.sum()
  end

  defp ids(spaces), do: from(s in subquery(spaces), select: s.id)

  # What was set aside yesterday counted then, as far as it was spent.
  defp charged_today(%{ended_at: nil} = handover),
    do: max(handover.budget - spent(handover, before: midnight()), 0)

  defp charged_today(handover), do: spent(handover, since: midnight())

  @doc "What can't be used any more of the money for a part: spent, or handed on."
  def used(handover) do
    passed_on =
      for child <- children(handover),
          do: if(child.ended_at, do: used(child), else: child.budget)

    own(handover, []) + Enum.sum(passed_on)
  end

  @doc "How much is left for a part."
  def left(handover), do: max(handover.budget - used(handover), 0)

  @doc "How much an agent can hand over now from the work on an issue."
  def can_give(agent, issue) do
    own = agent.budget - today(agent)
    share = governing(agent, issue)
    max(if(share, do: min(own, left(share)), else: own), 0)
  end

  @doc """
  The money that the work of an agent on an issue comes from: the handover of that issue, or
  of one that it's a part of. `nil` if it only has its own.
  """
  def governing(agent, issue) do
    open =
      Repo.one(from h in Handover.open(), where: h.issue_id == ^issue.id and h.to_id == ^agent.id)

    cond do
      open -> open
      issue.parent_id -> governing(agent, Repo.get!(Issue, issue.parent_id))
      true -> nil
    end
  end

  # What was really spent on it, by everyone it was passed on to.
  defp spent(handover, range),
    do:
      own(handover, range) + (handover |> children() |> Enum.map(&spent(&1, range)) |> Enum.sum())

  # By whoever got it, also on parts of it that came back to them.
  defp own(handover, range) do
    costs =
      from c in Cost,
        join: r in Run,
        on: r.id == c.run_id,
        where: r.member_id == ^handover.to_id and r.kind == :work,
        where: r.issue_id in subquery(tree(handover.issue_id)),
        where: c.at >= ^handover.inserted_at

    # Someone can give it to them once more later, and that isn't this money.
    costs = if handover.ended_at, do: where(costs, [c], c.at <= ^handover.ended_at), else: costs

    costs =
      case range do
        [] -> costs
        [since: at] -> where(costs, [c], c.at >= ^at)
        [before: at] -> where(costs, [c], c.at < ^at)
      end

    Cost.total(costs)
  end

  defp children(handover) do
    Repo.all(
      from h in Handover,
        where: h.from_id == ^handover.to_id and h.inserted_at >= ^handover.inserted_at,
        where: h.parent_id in subquery(tree(handover.issue_id))
    )
  end

  # The ids of an issue and all of its parts.
  defp tree(issue_id) do
    top = from i in Issue, where: i.id == ^issue_id, select: %{id: i.id}
    below = from i in Issue, join: t in "tree", on: i.parent_id == t.id, select: %{id: i.id}

    "tree"
    |> recursive_ctes(true)
    |> with_cte("tree", as: ^union_all(top, ^below))
    |> select([t], type(t.id, :binary_id))
  end

  defp midnight, do: DateTime.new!(Date.utc_today(), ~T[00:00:00.000000])
end
