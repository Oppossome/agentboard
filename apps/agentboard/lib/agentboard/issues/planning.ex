defmodule Agentboard.Issues.Planning do
  @moduledoc """
  How a plan gets from one state to the next, see `Agentboard.Issues.Plan`. Like
  `Agentboard.Issues.Moves` it doesn't ask policy, expects to run inside
  `Agentboard.Events.Log`, and returns events.

  While a plan for an issue isn't decided, nobody loses that issue and no agent works on it.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Issues.{Asking, Claim, Issue, Making, Moves, Plan}
  alias Agentboard.{Policy, Repo}
  alias Agentboard.Runs.Run

  def event(c, %{issue_id: nil} = plan, kind, body) do
    chat =
      Repo.one!(from h in Agentboard.Chats.Chat, where: h.id == ^plan.chat_id, select: h.name)

    {c.actor.id, kind, Map.put(body, "chat", chat), [plan.id]}
  end

  def event(c, plan, kind, body), do: Moves.event(c, issue(plan), kind, body)

  defp issue(%{issue_id: nil}), do: nil
  defp issue(plan), do: Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^plan.issue_id)

  @doc "The plan for an issue that isn't decided yet, or `nil`."
  def pending(issue), do: Repo.one(from p in Plan.pending(), where: p.issue_id == ^issue.id)

  @doc "The agents that can plan in a space, those with that job first."
  def agents(space) do
    Repo.all(
      from m in Policy.members_who(space, :work),
        where: m.kind == :agent and not is_nil(m.model)
    )
    |> Enum.sort_by(&(&1.job != "Planner"))
  end

  @doc "A person asks an agent to split an issue."
  def ask(c, issue, agent) do
    plan =
      Repo.insert!(%Plan{
        space_id: c.space.id,
        issue_id: issue.id,
        member_id: agent.id,
        to_id: c.actor.id,
        state: :asked
      })

    {plan, [event(c, plan, "plan.asked", %{"asked" => agent.name})]}
  end

  @doc "An agent was asked for a plan, and this is it."
  def made(c, plan, why, parts) do
    {:ok, plan} = change_open(c, plan, %{state: :open, why: why, parts: parts, reason: nil})
    {plan, proposed(c, plan)}
  end

  @doc "An agent proposes to split an issue that it has, instead of doing it at once."
  def propose(c, issue, claim, why, parts) do
    case Asking.whom(c, issue, claim, :question) do
      nil ->
        {:error, :nobody}

      to ->
        plan =
          Repo.insert!(%Plan{
            space_id: c.space.id,
            issue_id: issue.id,
            claim_id: claim.id,
            member_id: c.actor.id,
            to_id: to.id,
            state: :open,
            why: why,
            parts: parts
          })

        Moves.stop_time(issue)
        {:ok, plan, proposed(c, plan)}
    end
  end

  @doc """
  An agent proposes issues in a chat, in the answer that `run` is. They take the place of
  those it proposed there before, if nobody has decided about them.
  """
  def draft(c, run, to_id, why, parts) do
    old =
      from p in Plan.pending(), where: p.chat_id == ^run.chat_id and p.member_id == ^c.actor.id

    Repo.update_all(old, set: [state: :withdrawn])

    plan =
      Repo.insert!(%Plan{
        space_id: c.space.id,
        chat_id: run.chat_id,
        run_id: run.id,
        member_id: c.actor.id,
        to_id: to_id,
        state: :open,
        why: why,
        parts: parts
      })

    {plan, proposed(c, plan)}
  end

  defp proposed(c, plan) do
    to = Repo.get!(Agentboard.Members.Member, plan.to_id)
    [event(c, plan, "plan.proposed", %{"count" => length(plan.parts), "asked" => to.name})]
  end

  @doc "Makes the issues. Whoever had the issue doesn't have it any more."
  def approved(c, plan) do
    {:ok, plan} = change_open(c, plan, %{state: :approved, answered_by_id: c.actor.id})
    parent = issue(plan)
    event = event(c, plan, "plan.approved", %{"count" => length(plan.parts)})

    {parent, released} =
      if parent && Moves.holder(parent),
        do: Moves.release(Map.put(c, :split, true), parent),
        else: {parent, []}

    {_, made} = Making.from_plan(c, plan, parent)
    {plan, [event | released ++ made]}
  end

  @doc "Nobody wants it. An agent that has the issue goes on with that, and knows why."
  def declined(c, plan, reason) do
    {:ok, plan} =
      change_open(c, plan, %{state: :declined, reason: reason, answered_by_id: c.actor.id})

    go_on(plan)
    body = if reason, do: %{"reason" => reason}, else: %{}
    {plan, [event(c, plan, "plan.declined", body)]}
  end

  @doc "It has to be different. The agent makes a new one."
  def again(c, plan, text) do
    {:ok, plan} = change_open(c, plan, %{state: :asked, reason: text})
    {plan, [event(c, plan, "plan.sent_back", %{"reason" => text})]}
  end

  @doc "The agent couldn't make one, or someone stopped it. Whoever asked for it hears of that."
  def failed(c, plan, reason) do
    {:ok, plan} = change_open(c, plan, %{state: :withdrawn, reason: reason})
    issue = issue(plan)
    Moves.notify(plan.to_id, issue, "plan_failed", %{"reason" => reason})
    go_on(plan)
    {plan, [event(c, plan, "plan.failed", %{"reason" => reason})]}
  end

  def change_open(_c, plan, changes) do
    plan |> change(Map.put(changes, :version, plan.version + 1)) |> Repo.update()
  end

  # The time of whoever has the issue starts again.
  defp go_on(%{claim_id: nil}), do: :ok

  defp go_on(plan) do
    claim = Repo.get!(Claim, plan.claim_id)
    if claim.ended_at == nil, do: Moves.renew(claim)
  end

  @doc "The issue moved or is finished, so nobody has to decide about its plan any more."
  def withdraw(%Issue{} = issue) do
    Repo.update_all(from(p in Plan.pending(), where: p.issue_id == ^issue.id),
      set: [state: :withdrawn]
    )
  end

  @doc """
  Someone may do more or less than before. A plan that was asked from someone who can't work
  any more won't come, and someone else decides in place of a person who can't.
  """
  def settle(c) do
    workers = from m in Policy.members_who(c.space, :work), select: m.id
    here = from p in Plan.pending(), where: p.space_id == ^c.space.id, order_by: p.inserted_at

    Repo.update_all(
      from(i in Issue,
        where: i.space_id == ^c.space.id and not is_nil(i.for_id),
        where: i.for_id not in subquery(workers)
      ),
      set: [for_id: nil]
    )

    never =
      Repo.all(from p in here, where: p.state == :asked and p.member_id not in subquery(workers))

    for plan <- never do
      plan |> change(state: :withdrawn) |> Repo.update!()
      Run.stop_plan(plan)
      go_on(plan)
    end

    people = Asking.people(c.space, :question)

    for plan <- Repo.all(here),
        not Enum.any?(people, &(&1.id == plan.to_id)),
        to = List.first(people),
        do: plan |> change(to_id: to.id) |> Repo.update!()

    for plan <- never,
        do: event(c, plan, "plan.failed", %{"reason" => "The agent doesn't work here any more."})
  end
end
