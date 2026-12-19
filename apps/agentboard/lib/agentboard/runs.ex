defmodule Agentboard.Runs do
  @moduledoc """
  What agents do, and what they did. `Agentboard.Desk` is the other side of it, for the
  runner that makes them work.

  Someone can follow an agent in the spaces that they can read. From the others they only
  learn that it's running. Each read asks `Agentboard.Policy`, so losing access to a space
  ends the log there at once.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Members.Member
  alias Agentboard.{Issues, Policy, Repo, Scope}
  alias Agentboard.Issues.{Asking, Moves, Planning, Question}
  alias Agentboard.Meetings.Flow
  alias Agentboard.Runs.{Cost, Run, Runner, Share, Step}

  @page 200

  @doc "Sends `{:agentboard, :runs_changed}` when agents may have started or stopped."
  def subscribe(%Scope{}), do: Phoenix.PubSub.subscribe(Agentboard.PubSub, Log.runs_topic())
  def subscribe(nil), do: {:error, :forbidden}

  @doc "Sends `{:agentboard, {:step, member_id}}` for each new line in a log."
  def follow(%Scope{}), do: Phoenix.PubSub.subscribe(Agentboard.PubSub, Log.steps_topic())
  def follow(nil), do: {:error, :forbidden}

  @doc "How many agents that a member knows are running."
  def running(scope) do
    Policy.with_actor(scope, 0, fn actor ->
      Repo.one(
        from r in Run.going_on(),
          join: m in subquery(Policy.known_members(actor)),
          on: m.id == r.member_id,
          select: count(r.member_id, :distinct)
      )
    end)
  end

  @doc """
  The agents that a member knows, the running ones first. Each is a map with:

    * `member`
    * `running?`
    * `hidden?` - whether it runs in a space they can't read. Then there is no more to see
    * `run` - the newest run that they can see, with its issue, space and chat
    * `step` - the newest line of that run
    * `spent` - what it cost today, in the spaces they can read
    * `handed` - what it handed over today there, which comes out of the same money
  """
  def agents(scope) do
    Policy.with_actor(scope, fn actor ->
      members =
        Repo.all(from m in Policy.known_members(actor), where: m.kind == :agent, order_by: m.name)

      running = MapSet.new(Repo.all(from r in Run.going_on(), select: r.member_id))

      runs = Map.new(newest_runs(actor, members), &{&1.member_id, &1})
      steps = newest_steps(Map.values(runs))
      spent = spent(actor)

      members
      |> Enum.map(fn m ->
        run = runs[m.id]
        running? = m.id in running

        %{
          member: m,
          running?: running?,
          hidden?: running? and (run == nil or run.state != :running),
          run: run,
          step: run && steps[run.id],
          spent: Map.get(spent, m.id, 0),
          handed: Share.handed_today(m, Policy.readable_spaces(actor))
        }
      end)
      |> Enum.sort_by(&(not &1.running?))
    end)
  end

  defp visible(actor) do
    from r in Run,
      as: :run,
      join: s in subquery(Policy.readable_spaces(actor)),
      on: s.id == r.space_id,
      # Tests and merges are nobody's work.
      where: not is_nil(r.member_id)
  end

  # A running one first, because an agent can answer someone while it works. The newest of
  # each is looked up by itself, because there are ever more of them.
  defp newest_runs(actor, members) do
    ids = Enum.map(members, & &1.id)

    newest =
      from r in visible(actor),
        where: r.member_id == parent_as(:agent).id,
        order_by: [desc: r.inserted_at],
        limit: 1

    newest =
      from m in Member,
        as: :agent,
        where: m.id in ^ids,
        inner_lateral_join: r in subquery(newest),
        on: true,
        select: r

    running =
      from r in visible(actor),
        where: r.state == :running and r.member_id in ^ids,
        distinct: r.member_id,
        order_by: [r.member_id, desc: r.inserted_at]

    (Repo.all(newest) ++ Repo.all(running))
    |> Map.new(&{&1.member_id, &1})
    |> Map.values()
    |> preload()
  end

  defp preload(runs) do
    runs = Repo.preload(runs, [:space, :chat, :meeting, question: [:chat, :member]])
    issues = Moves.by_id(Enum.map(runs, & &1.issue_id))
    for r <- runs, do: %{r | issue: issues[r.issue_id]}
  end

  defp newest_steps(runs) do
    newest =
      from s in Step, where: s.run_id == parent_as(:run).id, order_by: [desc: s.id], limit: 1

    from(r in Run,
      as: :run,
      where: r.id in ^Enum.map(runs, & &1.id),
      inner_lateral_join: s in subquery(newest),
      on: true,
      select: {r.id, s}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp spent(actor) do
    Repo.all(
      from c in Cost,
        join: s in subquery(Policy.readable_spaces(actor)),
        on: s.id == c.space_id,
        where: c.at >= ^Cost.midnight(),
        group_by: c.member_id,
        select: {c.member_id, type(sum(coalesce(c.cost, c.highest)), :integer)}
    )
    |> Map.new()
  end

  @doc """
  The newest lines in the log of an agent, oldest first, from every space that a member
  can read.

  ## Options

    * `:after` - only lines with a larger id
    * `:only` - `:thinking`, or `:actions` for everything else
  """
  def log(scope, member_id, opts \\ []) do
    Policy.with_actor(scope, fn actor ->
      case Ecto.UUID.cast(member_id) do
        {:ok, id} ->
          from(s in Step,
            join: r in subquery(visible(actor)),
            on: r.id == s.run_id,
            where: r.member_id == ^id and s.id > ^(opts[:after] || 0),
            order_by: [desc: s.id],
            limit: @page
          )
          |> only(opts[:only])
          |> Repo.all()
          |> Enum.reverse()

        :error ->
          []
      end
    end)
  end

  defp only(query, nil), do: query
  defp only(query, :thinking), do: where(query, [s], s.kind == :thinking)
  defp only(query, :actions), do: where(query, [s], s.kind != :thinking)

  @doc """
  Stops what an agent is doing. The issue it has is Ready again, with its notes and
  its copy of the project. What it was checking goes to a person, and nobody waits for a plan
  that it was making. A question goes to a person too, and in a meeting the next one speaks.
  Needs `:take_back` in that space.
  """
  def stop(scope, run_id) do
    with {:ok, actor, _, run} <- Policy.record(scope, :take_back, Run, run_id) do
      cond do
        run.state != :running -> {:error, :ended}
        # Tests and merges belong to nobody, and end by themselves.
        run.member_id == nil -> {:error, :forbidden}
        run.kind == :review -> stop_review(scope, run)
        run.kind == :plan -> stop_plan(scope, run)
        run.kind == :advise -> stop_advice(scope, run)
        run.kind == :turn -> stop_turn(scope, run)
        run.issue_id -> with {:ok, _} <- Issues.release(scope, run.issue_id), do: :ok
        true -> stop_answer(actor, run)
      end
    end
  end

  defp stop_review(scope, run),
    do: stop_and(scope, run, fn c -> Moves.ask_person(c, Asking.issue(run), nil) end)

  defp stop_plan(scope, run) do
    stop_and(scope, run, fn c ->
      case Planning.pending(%{id: run.issue_id}) do
        nil -> {nil, []}
        plan -> Planning.failed(c, plan, "#{c.actor.name} stopped it.")
      end
    end)
  end

  # A person answers instead.
  defp stop_advice(scope, run) do
    stop_and(scope, run, fn c ->
      question = Repo.get!(Question, run.question_id)
      reason = "#{c.actor.name} stopped #{Repo.get!(Member, run.member_id).name}."
      Asking.to_person(c, Asking.issue(question), question, reason)
    end)
  end

  # The next one speaks.
  defp stop_turn(scope, run),
    do: stop_and(scope, run, fn c -> Flow.skip(c, Flow.read(run.meeting_id)) end)

  defp stop_and(scope, run, fun) do
    with {:ok, _} <-
           Log.write(run.space_id, fn ->
             with {:ok, actor, space} <- Policy.space(scope, :take_back, run.space_id) do
               if Run.finish(run.id, :stopped) do
                 {result, events} = fun.(Moves.context(space, actor))
                 {:ok, result, events}
               else
                 {:unchanged, run}
               end
             end
           end),
         do: :ok
  end

  defp stop_answer(actor, run) do
    with {:ok, _} <-
           Log.write(run.space_id, fn ->
             member = Repo.get!(Member, run.member_id)

             if Run.finish(run.id, :stopped),
               do: {:ok, run, {actor.id, "run.stopped", %{"member" => member.name}}},
               else: {:unchanged, run}
           end),
         do: :ok
  end

  @doc """
  What a space needs for agents to work: `:ready`, `:no_runner`, `:no_sandbox` or
  `:no_project`.
  """
  def readiness(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      runners = Runner.alive()
      safe = Enum.filter(runners, & &1.sandbox)

      {:ok,
       cond do
         runners == [] -> :no_runner
         safe == [] -> :no_sandbox
         not Enum.any?(safe, &(space.prefix in &1.projects)) -> :no_project
         true -> :ready
       end}
    end
  end

  @doc "Whether a runner is there to make agents work."
  def runner?(), do: Runner.alive() != []
end
