defmodule Agentboard.Plans do
  @moduledoc """
  What agents propose to do, see `Agentboard.Issues.Plan`. Someone asks an agent to split an
  issue, or it proposes that itself, or it writes down what was said in a chat as issues.
  Only `Agentboard.Desk` proposes. Here a person decides.

  Nothing that an agent proposes is work before a person approves it. Anyone who may work in
  the space can, and not only who was asked.
  """
  import Ecto.Query
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Issues.{Issue, Making, Moves, Plan, Planning, Words}
  alias Agentboard.Members.{AgentRole, Crew}
  alias Agentboard.{Chats, Policy, Repo}

  @longest 2_000

  @doc "The plans that wait for this member, the oldest first."
  def waiting(scope) do
    Policy.with_actor(scope, fn actor ->
      Repo.all(
        from p in Plan,
          join: s in subquery(Policy.own_spaces(actor)),
          on: s.id == p.space_id,
          where: p.state == :open and p.to_id == ^actor.id,
          order_by: p.updated_at
      )
      |> load()
    end)
  end

  @doc "One plan."
  def get(scope, id) do
    with {:ok, plan} <- find(scope, id), do: {:ok, hd(load([plan]))}
  end

  @doc "What agents proposed in a chat, by the number of the message that it belongs to."
  def in_chat(scope, chat_id) do
    with {:ok, chat} <- Chats.get(scope, chat_id) do
      plans =
        load(Repo.all(from p in Plan, where: p.chat_id == ^chat.id and p.state != :withdrawn))

      {:ok, Map.new(plans, &{&1.message_number, &1})}
    end
  end

  # With the issue and its own name, and the message. A message has the id of its run.
  defp load(plans) do
    plans = Repo.preload(plans, [:space, :chat, :member, :to, :answered_by])
    issues = Moves.by_id(Enum.map(plans, & &1.issue_id))
    messages = messages(for p <- plans, p.chat_id != nil, do: p)
    for p <- plans, do: %{p | issue: issues[p.issue_id], message_number: messages[p.run_id]}
  end

  # The numbers of the messages that came with these plans, by run.
  defp messages([]), do: %{}

  defp messages(plans) do
    Map.new(
      Repo.all(
        from e in Event,
          join: l in "event_logs",
          on: l.id == e.log_id,
          # The index on the ids of messages starts with the log and who wrote them.
          where: l.space_id in type(^Enum.map(plans, & &1.space_id), {:array, :binary_id}),
          where: e.actor_id in ^Enum.map(plans, & &1.member_id),
          where: fragment("?->>'id'", e.body) in ^Enum.map(plans, & &1.run_id),
          where: e.kind == "message.posted",
          select: {fragment("?->>'id'", e.body), e.number}
      )
    )
  end

  @doc "The agent roles that can be asked for a plan in a space, the Planner first."
  def roles(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id),
         do: {:ok, Planning.roles(space)}
  end

  @doc """
  Asks an agent with this role to split an issue into parts. Only where nobody has it, because
  whoever works on it can propose that themselves.
  """
  def ask(scope, issue_id, role) do
    with {:ok, _, _, issue} <- Policy.record(scope, :read, Issue, issue_id),
         {:ok, _, space} <- Policy.space(scope, :work, issue.space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- person(scope, space.id) do
          c = Moves.context(space, actor)
          issue = Moves.get!(issue.id)
          role = Enum.find(Planning.roles(space), &(&1.name == role))

          cond do
            issue.finished_at -> {:error, :finished}
            holder = Moves.holder(issue) -> {:error, {:taken, holder.member.name}}
            plan = Planning.pending(issue) -> {:unchanged, plan}
            role == nil -> {:error, :not_found}
            true -> ask_one(c, issue, role)
          end
        end
      end)
    end
  end

  defp ask_one(c, issue, role) do
    {agent, came} = Crew.pick(role)
    {plan, events} = Planning.ask(c, issue, agent)
    {:ok, plan, came ++ events}
  end

  @doc """
  Changes a plan before it's approved: `{:member, number, id}` says who does a part, as in
  `Agentboard.Issues.workers/2`, or `nil` for whoever the workflow says, and `{:remove, number}` takes one out. Parts are counted from 1.

  `version` is the one that someone saw, here and below. If it changed since, the answer is
  `{:error, :moved}`.
  """
  def change(scope, id, version, change) do
    decide(scope, id, version, fn c, plan ->
      with {:ok, parts} <- changed(c, plan.parts, change) do
        {:ok, plan} = Planning.change_open(plan, %{parts: parts})
        {:ok, plan, Planning.event(c, plan, "plan.changed", %{"count" => length(parts)})}
      end
    end)
  end

  defp changed(_c, [_, _ | _] = parts, {:remove, n}) when n in 1..length(parts)//1,
    do: {:ok, Plan.without(parts, n)}

  defp changed(c, parts, {:member, n, member_id}) when n in 1..length(parts)//1 do
    if member_id == nil or Enum.any?(Making.workers(c.space), &(AgentRole.key(&1) == member_id)),
      do: {:ok, List.update_at(parts, n - 1, &Map.put(&1, "member", member_id))},
      else: {:error, :not_found}
  end

  defp changed(_, _, _), do: {:error, :invalid}

  @doc "Makes the issues of a plan. Those that don't wait for others can start at once."
  def approve(scope, id, version),
    do: decide(scope, id, version, &with_events(Planning.approved(&1, &2)))

  @doc "Says no to a plan, maybe with a reason. Then the issue is one piece of work."
  def decline(scope, id, version, reason \\ "") do
    decide(scope, id, version, fn c, plan ->
      case Words.tidy(reason, @longest) do
        {:ok, reason} -> with_events(Planning.declined(c, plan, reason))
        _ when reason in [nil, ""] -> with_events(Planning.declined(c, plan, nil))
        error -> error
      end
    end)
  end

  @doc """
  Says what has to be different, and the agent makes a new plan. One from a chat is changed
  there instead, by telling the agent.
  """
  def again(scope, id, version, text) do
    decide(scope, id, version, fn c, plan ->
      with true <- plan.issue_id != nil || {:error, :invalid},
           {:ok, text} <- Words.tidy(text, @longest),
           do: with_events(Planning.again(c, plan, text))
    end)
  end

  defp decide(scope, id, version, fun) do
    with {:ok, plan} <- find(scope, id),
         {:ok, _, space} <- Policy.space(scope, :work, plan.space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- person(scope, space.id) do
          plan = Repo.get!(Plan, id)

          if {plan.state, plan.version} == {:open, version},
            do: fun.(Moves.context(space, actor), plan),
            else: {:error, :moved}
        end
      end)
    end
  end

  # No agent asks another for a plan, or approves one.
  defp person(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :work, space_id),
         do: if(actor.kind == :person, do: {:ok, actor, space}, else: {:error, :forbidden})
  end

  defp with_events({plan, events}), do: {:ok, plan, events}

  defp find(scope, id) do
    with {:ok, _, _, plan} <- Policy.record(scope, :read, Plan, id), do: {:ok, plan}
  end
end
