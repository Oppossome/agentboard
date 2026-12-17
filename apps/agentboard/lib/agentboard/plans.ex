defmodule Agentboard.Plans do
  @moduledoc """
  What agents propose to do, see `Agentboard.Issues.Plan`. Someone asks an agent to split an
  issue, or it proposes that itself, or it writes down what was said in a chat as issues.
  Only `Agentboard.Desk` proposes. Here a person decides.

  Nothing that an agent proposes is work before a person approves it. Anyone who may work in
  the space can, and not only who was asked.
  """
  import Ecto.Query
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Issues.{Issue, Moves, Plan, Planning, Words}
  alias Agentboard.{Policy, Repo}

  @longest 2_000

  @doc "The plans that wait for this member, the oldest first."
  def waiting(scope) do
    case Policy.actor(scope) do
      {:ok, actor} ->
        Repo.all(
          from p in Plan,
            join: s in subquery(Policy.own_spaces(actor)),
            on: s.id == p.space_id,
            where: p.state == :open and p.to_id == ^actor.id,
            order_by: p.updated_at
        )
        |> load()

      {:error, _} ->
        []
    end
  end

  @doc "One plan."
  def get(scope, id) do
    with {:ok, plan} <- find(scope, id), do: {:ok, hd(load([plan]))}
  end

  @doc "What agents proposed in a chat, by the number of the message that it belongs to."
  def in_chat(scope, chat_id) do
    with {:ok, _} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(chat_id),
         %Chat{} = chat <- Repo.get(Chat, id),
         {:ok, _, _} <- Policy.space(scope, :read, chat.space_id) do
      plans = load(Repo.all(from p in Plan, where: p.chat_id == ^id and p.state != :withdrawn))
      {:ok, Map.new(plans, &{&1.message_number, &1})}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  # With the issue and its own name, and the message. A message has the id of its run.
  defp load(plans) do
    plans = Repo.preload(plans, [:space, :chat, :member, :to, :answered_by])
    ids = for %{issue_id: id} when id != nil <- plans, do: id

    issues =
      Map.new(Repo.all(from [issue: i] in Moves.query(), where: i.id in ^ids), &{&1.id, &1})

    runs = for %{chat_id: id, run_id: run_id} when id != nil <- plans, do: run_id

    messages =
      Map.new(
        Repo.all(
          from e in Event,
            where: e.space_id in ^Enum.map(plans, & &1.space_id),
            where: fragment("?->>'id'", e.body) in ^runs and e.kind == "message.posted",
            select: {fragment("?->>'id'", e.body), e.number}
        )
      )

    for p <- plans, do: %{p | issue: issues[p.issue_id], message_number: messages[p.run_id]}
  end

  @doc "The agents that can be asked for a plan in a space, the planners first."
  def agents(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id),
         do: {:ok, Planning.agents(space)}
  end

  @doc """
  Asks an agent to split an issue into parts. Only where nobody has it, because whoever works
  on it can propose that themselves.
  """
  def ask(scope, issue_id, agent_id) do
    with {:ok, issue} <- find_issue(scope, issue_id),
         {:ok, _, space} <- Policy.space(scope, :work, issue.space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- person(scope, space.id) do
          c = Moves.context(space, actor)
          issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^issue.id)
          agent = Enum.find(Planning.agents(space), &(&1.id == agent_id))

          cond do
            issue.finished_at -> {:error, :finished}
            holder = Moves.holder(issue) -> {:error, {:taken, holder.member.name}}
            plan = Planning.pending(issue) -> {:unchanged, plan}
            agent == nil -> {:error, :not_found}
            true -> with_events(Planning.ask(c, issue, agent))
          end
        end
      end)
    end
  end

  @doc """
  Changes a plan before it's approved: `{:member, number, id}` says who does a part, `nil`
  for anyone, and `{:remove, number}` takes one out. Parts are counted from 1.

  `version` is the one that someone saw, here and below. If it changed since, the answer is
  `{:error, :moved}`.
  """
  def change(scope, id, version, change) do
    decide(scope, id, version, fn c, plan ->
      with {:ok, parts} <- changed(c, plan.parts, change) do
        {:ok, plan} = Planning.change_open(c, plan, %{parts: parts})
        {:ok, plan, Planning.event(c, plan, "plan.changed", %{"count" => length(parts)})}
      end
    end)
  end

  defp changed(_c, [_, _ | _] = parts, {:remove, n}) when n in 1..length(parts)//1,
    do: {:ok, Plan.without(parts, n)}

  defp changed(c, parts, {:member, n, member_id}) when n in 1..length(parts)//1 do
    workers = Repo.all(Policy.members_who(c.space, :work))

    if member_id == nil or Enum.any?(workers, &(&1.id == member_id)),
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

  defp find_issue(scope, id), do: find(scope, id, Issue)

  # One in a space that someone can't read looks the same as none.
  defp find(scope, id, schema \\ Plan) do
    with {:ok, _} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(id),
         %{space_id: space_id} = found <- Repo.get(schema, id),
         {:ok, _, _} <- Policy.space(scope, :read, space_id) do
      {:ok, found}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end
end
