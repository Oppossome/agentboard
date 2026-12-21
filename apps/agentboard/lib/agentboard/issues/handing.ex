defmodule Agentboard.Issues.Handing do
  @moduledoc """
  Agents that hand parts of their work to other agents, see `Agentboard.Issues.Handover`.
  Like `Agentboard.Issues.Moves` it doesn't ask policy, expects to run inside
  `Agentboard.Events.Log`, and returns events.

  A part is an issue like any other, with its own checks. Whoever handed it over keeps the
  whole, waits until all parts are finished, and then goes on with what others made.

  A part that someone can't finish goes back to the agent that handed it over, which does
  it itself, hands over smaller parts of it, or gives it back too. That goes up until
  nobody is left, and then it's Ready for anyone.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Issues.{Claim, Handover, Issue, Making, Moves}
  alias Agentboard.Members.{AgentRole, Crew, Member}
  alias Agentboard.{Policy, Repo}
  alias Agentboard.Runs.Share

  ## Reading

  @doc "The handover of an issue that goes on, or `nil`."
  def open(issue), do: Repo.one(from h in Handover.open(), where: h.issue_id == ^issue.id)

  @doc "The ids of the issues with a part that was handed over and isn't finished, as a query."
  def unfinished do
    from h in Handover,
      join: i in assoc(h, :issue),
      where: is_nil(i.finished_at),
      select: h.parent_id
  end

  # The same, where someone has that part. What someone only gets later doesn't count, because
  # it can wait for something that nobody does.
  defp underway do
    from [h, i] in unfinished(),
      join: c in Claim,
      on: c.issue_id == i.id and is_nil(c.ended_at)
  end

  def underway?(issue),
    do: Repo.exists?(from i in Issue, where: i.id == ^issue.id and i.id in subquery(underway()))

  @doc "Whether parts of it were ever handed over."
  def parts?(issue), do: Repo.exists?(from h in Handover, where: h.parent_id == ^issue.id)

  @doc "The roles that an agent can hand parts of an issue to, in the order they were let in."
  def helpers(space) do
    for {role, _} <- Crew.let_in(space), Crew.lacks(role, space, :work) == nil, do: role
  end

  @doc "How many times the work on an issue was handed on by now."
  def depth(issue), do: length(givers(issue))

  # The ids of those who handed it over, or what it's a part of, the nearest first.
  defp givers(nil), do: []

  defp givers(issue) do
    here = with(%{from_id: id} <- open(issue), do: [id]) || []
    here ++ givers(issue.parent_id && Repo.get!(Issue, issue.parent_id))
  end

  @doc "The agent that handed an issue to its holder, if it can be asked something."
  def giver(space, issue) do
    with %{from_id: id} <- open(issue), do: able(space, :post, id)
  end

  @doc """
  Who can answer in place of an agent that was asked about an issue: whoever gave that agent
  its own work, of which the issue is a part.
  """
  def above(space, issue, agent) do
    with %{from_id: id} <- Share.governing(agent, issue), do: able(space, :post, id)
  end

  defp able(space, permission, id),
    do: Repo.one(from m in Policy.agents_who(space, permission), where: m.id == ^id)

  @doc """
  The handovers of parts that went back to the agent that handed them over, and that it does
  itself now.
  """
  def returned do
    from h in Handover,
      join: c in Claim,
      on: c.issue_id == h.issue_id and c.member_id == h.from_id and is_nil(c.ended_at),
      where: h.outcome == :back,
      distinct: h.issue_id,
      order_by: [h.issue_id, desc: h.ended_at]
  end

  @doc """
  The issue and what was handed over from it, over any number of steps, the top first. What
  came back and is still done is part of that.
  """
  def branch(issue) do
    ids =
      for query <- [Handover.open(), subquery(returned())],
          id <- Repo.all(from h in query, where: h.parent_id == ^issue.id, select: h.issue_id),
          do: id

    parts = Repo.all(from [issue: i] in Moves.query(), where: i.id in ^ids, order_by: i.number)
    [issue | Enum.flat_map(parts, &branch/1)]
  end

  ## Handing over

  @doc """
  Makes `parts` of an issue and gives them to others, each with its `"budget"`. They are
  read and checked already, see `Agentboard.Desk.hand_over/2`. Each names a role as its
  `"member"`, and one of its agents gets the part, a new one if nobody is free.
  """
  def hand_over(c, issue, parts) do
    # The parts have no place on the board yet, so each one that is chosen has to count.
    {parts, came} =
      Enum.map_reduce(parts, [], fn part, came ->
        {member, more} = share_out(c, issue, part, Enum.map(came, &elem(&1, 0)))
        {%{part | "member" => member.id}, came ++ [{member.id, more}]}
      end)

    came = Enum.flat_map(came, &elem(&1, 1))
    {made, events} = Making.from_plan(c, %{parts: parts, chat_id: nil}, issue)

    for {part, %{"member" => to, "budget" => budget}} <- Enum.zip(made, parts) do
      Repo.insert!(%Handover{
        space_id: c.space.id,
        issue_id: part.id,
        parent_id: issue.id,
        from_id: c.actor.id,
        to_id: to,
        budget: budget
      })
    end

    Moves.stop_time(issue)
    names = Map.new(Repo.all(from m in Member, select: {m.id, m.name}))

    list =
      for {part, p} <- Enum.zip(made, parts),
          do: %{"ref" => part.ref, "member" => names[p["member"]], "budget" => p["budget"]}

    {made, came ++ [Moves.event(c, issue, "issue.handed_over", %{"parts" => list}) | events]}
  end

  # Not one that gets another part already, unless all of them do.
  defp share_out(c, issue, %{"member" => "role:" <> name}, chosen) do
    role = AgentRole.get(name)
    Crew.hold(name)
    not_these = [c.actor.id | givers(issue)]

    Crew.free(role, chosen ++ not_these) ||
      Crew.pick(role, not: not_these, first: least_chosen(role, not_these, chosen))
  end

  defp least_chosen(role, not_these, chosen) do
    times = Enum.frequencies(chosen)

    for(m <- Crew.agents(role), m.id not in not_these, do: m.id)
    |> Enum.sort_by(&Map.get(times, &1, 0))
  end

  @doc "Another agent has the issue now, because it got to a stage of another role."
  def now_with(issue, member) do
    if handover = open(issue), do: handover |> change(to_id: member.id) |> Repo.update!()
  end

  ## How it ends

  @doc "The part is finished, or nobody will do it."
  def over(issue) do
    outcome = if issue.dropped, do: :dropped, else: :finished
    finish(open(issue), outcome)
  end

  @doc """
  An issue is Ready again. If it was handed over, it goes back to the agent that did that,
  unless a plan splits it now. Returns the issue and events.
  """
  def back(c, issue) do
    handover = open(issue)
    finish(handover, if(c[:split], do: :split, else: :back))
    to = if handover && !c[:split], do: back_to(c.space, handover)

    if to do
      nobody = Moves.nobody(c)
      {issue, [_given | events]} = Making.give(nobody, issue, to)
      # It can wait for parts of its own that nobody has.
      wait_no_longer(issue)
      {issue, [Moves.event(nobody, issue, "issue.handed_back", %{"member" => to.name}) | events]}
    else
      wait_no_longer(issue)
      {issue, []}
    end
  end

  @doc """
  Who gets a part back that someone can't finish: the agent that handed it over, if it still
  has the whole and can work.
  """
  def back_to(space, handover) do
    case Moves.holder(%{id: handover.parent_id}) do
      %{member: %{id: id}} when id == handover.from_id -> able(space, :work, id)
      _ -> nil
    end
  end

  # Nobody has the part now. So the time of whoever has the whole starts again, or it could
  # wait for ever.
  defp wait_no_longer(%{parent_id: nil}), do: :ok

  defp wait_no_longer(issue) do
    parent = Repo.get!(Issue, issue.parent_id)
    if parts?(parent), do: Moves.go_on(parent)
  end

  defp finish(nil, _), do: :ok

  defp finish(handover, outcome),
    do: handover |> change(ended_at: DateTime.utc_now(), outcome: outcome) |> Repo.update!()

  @doc """
  Someone may do more or less than before. What an agent should get later, and can't do any
  more, goes back too. What it has already was released before this.
  """
  def settle(c) do
    workers = from m in Policy.members_who(c.space, :work), select: m.id

    lost =
      Repo.all(
        from [issue: i] in Moves.query(),
          join: h in subquery(Handover.open()),
          on: h.issue_id == i.id and h.to_id == i.for_id,
          where: i.space_id == ^c.space.id and i.for_id not in subquery(workers)
      )

    Enum.flat_map(lost, fn issue ->
      issue = issue |> change(for_id: nil) |> Repo.update!()
      elem(back(c, issue), 1)
    end)
  end

  @doc """
  Makes an issue Ready again and everything that was handed over from it. What is finished
  stays, and so do the notes and the changes. Returns the issues and events.
  """
  def stop(c, issue) do
    # The top first. Then nobody is left that a part could go back to.
    {issues, events} = issue |> branch() |> Enum.map(&stop_one(c, &1.id)) |> Enum.unzip()
    # Unless someone above it still waits for this. Then others have to go on with it.
    left? = Enum.all?(issues, &(&1.for_id == nil and Moves.holder(&1) == nil))
    issues = if left?, do: Enum.map(issues, &Moves.stop_role(c, &1)), else: issues
    {issues, List.flatten(events)}
  end

  defp stop_one(c, id) do
    issue = Moves.get!(id)

    case Moves.holder(issue) do
      %{member: member} ->
        {issue, events} = Moves.release(c, issue)
        {issue, [Moves.event(c, issue, "issue.released", %{"member" => member.name}) | events]}

      nil ->
        # It waited for another part.
        issue = issue |> change(for_id: nil) |> Repo.update!()
        back(c, issue)
    end
  end
end
