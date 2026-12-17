defmodule Agentboard.Desk do
  @moduledoc """
  Where the runner gets work for agents, and says how it goes. Only the runner may use
  this module: `boundary` keeps the web server away from it, because the first functions
  act for every agent.

  `next/1` starts a run and returns a scope for it. With that, everything goes through the
  same functions as for anyone else, and through `Agentboard.Policy`. The scope is worth
  nothing once the run has ended, whoever ended it.

  Nothing has to be put in a queue. An agent has something to do when it has an issue in a
  stage for work, when a person mentioned it, or when it's free and an issue is Ready.
  """
  use Boundary, top_level?: true, exports: [], check: [out: false]
  import Ecto.Query
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.{Chats, Issues, Policy, Repo, Scope, Workflow}
  alias Agentboard.Issues.{Claim, Issue, Moves, Words}
  alias Agentboard.Members.Member
  alias Agentboard.Runs.{Cost, Run, Runner, Secrets, Step}
  alias Agentboard.Spaces.{Settings, Space}

  # After so many failures in a row, someone else has to look at it.
  @most_failures 3
  @wait_minutes 2
  @most_text 2_000
  @most_details 50_000

  ## The runner

  @doc """
  Says that a runner is there, with the prefixes of the spaces whose project it has, and
  whether its sandbox works. Work of a runner that is gone is free for others again.
  """
  def seen(runner, projects, sandbox?) do
    Runner.seen(runner, projects, sandbox?)
    there = from r in Runner, select: r.name
    lose(from r in Run, where: r.runner not in subquery(there))
  end

  @doc "Says that a runner stops. What it was doing goes on somewhere else."
  def gone(runner) do
    Repo.delete_all(from r in Runner, where: r.name == ^runner)
    lose(from r in Run, where: r.runner == ^runner)
  end

  defp lose(query) do
    {count, _} =
      Repo.update_all(from(r in query, where: r.state == :running),
        set: [state: :lost, ended_at: DateTime.utc_now()]
      )

    if count > 0, do: Log.announce_runs()
    :ok
  end

  ## Finding work

  @doc """
  Starts the next run, if an agent has something to do. Returns `{run, scope}` or `nil`.

  ## Options

    * `:runner` - the name of the runner
    * `:projects` - the prefixes of the spaces whose project it has
    * `:sandbox` - whether its sandbox works. Without one, agents only answer
  """
  def next(opts) do
    agents =
      Repo.all(
        from m in Member,
          where: m.kind == :agent and is_nil(m.closed_at) and not is_nil(m.model),
          order_by: m.name
      )

    agents = Enum.filter(agents, &(Cost.today(member_id: &1.id) < &1.budget))

    Enum.find_value(agents, &reply(&1, opts)) ||
      if(opts[:sandbox],
        do:
          agents
          |> Enum.reject(&working?/1)
          |> Enum.find_value(&(go_on(&1, opts) || take(&1, opts)))
      )
  end

  defp working?(agent) do
    Repo.exists?(
      from r in Run,
        where: r.member_id == ^agent.id and r.state == :running and not is_nil(r.claim_id)
    )
  end

  # Someone who mentions an agent gets an answer. Not when that's an agent too, or two of
  # them could go on forever. And not long afterwards, when nobody waits for it any more.
  defp reply(agent, opts) do
    recently = DateTime.add(DateTime.utc_now(), -1, :hour)

    Repo.all(
      from n in "mentions",
        join: c in Chat,
        on: c.id == n.chat_id and is_nil(c.archived_at),
        join: s in subquery(Policy.own_spaces(agent)),
        on: s.id == c.space_id,
        join: e in Event,
        on: e.space_id == s.id and e.number == n.number,
        join: a in assoc(e, :actor),
        where: n.member_id == type(^agent.id, :binary_id) and is_nil(n.seen_at),
        where: a.kind == :person and e.at > ^recently,
        order_by: e.at,
        limit: 5,
        select: {c, e.number}
    )
    |> Enum.find_value(fn {chat, number} ->
      space = Repo.get!(Space, chat.space_id)

      if :post in Policy.permissions(agent, space) and afford?(space) do
        about = %{chat_id: chat.id, message_number: number}
        body = %{"chat" => chat.name}

        start(agent, space, about, opts, fn _ ->
          Repo.update_all(
            from(n in "mentions",
              where: n.member_id == type(^agent.id, :binary_id) and n.number == ^number,
              where: n.space_id == type(^space.id, :binary_id)
            ),
            set: [seen_at: DateTime.utc_now()]
          )

          {:ok, {agent.id, "run.started", body}}
        end)
      end
    end)
  end

  defp go_on(agent, opts) do
    Enum.find_value(its_turn(agent), fn issue ->
      if issue.space.prefix in opts[:projects] and
           :work in Policy.permissions(agent, issue.space) and afford?(issue.space) and
           rested?(agent, issue),
         do: work(agent, issue.space, issue, opts)
    end)
  end

  # The issues where an agent has to do something, the oldest first. Not those that someone
  # checks or decides about.
  defp its_turn(agent) do
    Repo.all(
      from [issue: i] in Moves.query(),
        join: c in assoc(i, :claim),
        where: c.member_id == ^agent.id and is_nil(i.waiting),
        order_by: c.inserted_at,
        preload: [:space, claim: c]
    )
    |> Enum.filter(&(Moves.stage(&1).type == :work))
  end

  defp work(agent, space, issue, opts) do
    about = %{issue_id: issue.id, claim_id: issue.claim.id}

    start(agent, space, about, opts, fn actor ->
      # Someone may have taken it away in the meantime.
      case Moves.holder(issue) do
        %{claim: %{id: id}} when id == issue.claim.id ->
          {:ok, Moves.event(Moves.context(space, actor), issue, "run.started")}

        _ ->
          {:error, :moved}
      end
    end)
  end

  # After a failure it waits a while, and longer each time. After running out of money it
  # waits for the next day, or until someone changes how much there is.
  defp rested?(agent, issue) do
    case Repo.one(
           from r in Run,
             where: r.claim_id == ^issue.claim.id,
             order_by: [desc: r.inserted_at],
             limit: 1
         ) do
      %{state: :failed} = run ->
        wait = @wait_minutes * length(failures(run.claim_id))
        DateTime.diff(DateTime.utc_now(), run.ended_at, :minute) >= wait

      %{state: :paused} = run ->
        DateTime.to_date(run.ended_at) != Date.utc_today() or
          DateTime.after?(agent.updated_at, run.ended_at) or
          DateTime.after?(settings_at(issue.space_id), run.ended_at)

      _ ->
        true
    end
  end

  defp settings_at(space_id) do
    Repo.one!(
      from s in "space_settings",
        where: s.space_id == type(^space_id, :binary_id),
        select: type(max(s.inserted_at), :utc_datetime_usec)
    )
  end

  # Those since it last handed something in.
  defp failures(claim_id) do
    Repo.all(
      from r in Run,
        where: r.claim_id == ^claim_id and r.state in [:failed, :finished],
        order_by: [desc: r.inserted_at],
        select: r.state
    )
    |> Enum.take_while(&(&1 == :failed))
  end

  defp afford?(space) do
    {settings, _} = Settings.newest(space)
    Cost.today(space_id: space.id) < settings.money * 1_000_000
  end

  # An agent with nothing to do takes the oldest issue that it never had before. One that it
  # gave back, or that was taken from it, is for someone else. While someone checks what it
  # did, it has nothing to do.
  defp take(agent, opts) do
    spaces =
      if its_turn(agent) == [],
        do:
          Repo.all(
            from s in Policy.own_spaces(agent),
              where: s.prefix in ^opts[:projects],
              order_by: s.inserted_at
          ),
        else: []

    Enum.find_value(spaces, fn space ->
      with [] <- [:work, :files] -- Policy.permissions(agent, space),
           true <- afford?(space) and for_it?(agent, space),
           %Issue{} = issue <- ready(agent, space),
           {:ok, _} <- Issues.claim(%Scope{member: agent}, issue.id) do
        # With a run at once, or the next time this is asked.
        go_on(agent, opts)
      else
        _ -> nil
      end
    end)
  end

  defp for_it?(agent, space) do
    {%{workflow: flow}, _} = Settings.newest(space)

    case Workflow.first_work(flow) do
      %{who: :anyone} -> true
      %{who: :agent, job: job} -> job == agent.job
      _ -> false
    end
  end

  # Between Ready and Done an issue always has a holder.
  defp ready(agent, space) do
    had =
      from c in Claim, where: c.member_id == ^agent.id or is_nil(c.ended_at), select: c.issue_id

    Repo.one(
      from i in Issue,
        where: i.space_id == ^space.id and is_nil(i.finished_at) and i.id not in subquery(had),
        order_by: i.number,
        limit: 1
    )
  end

  defp start(agent, space, about, opts, fun) do
    run =
      struct!(
        %Run{
          member_id: agent.id,
          space_id: space.id,
          model: agent.model,
          runner: opts[:runner],
          state: :running
        },
        about
      )

    changeset =
      run
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.unique_constraint(:member_id, name: :runs_one_at_a_time)
      |> Ecto.Changeset.unique_constraint(:member_id, name: :runs_one_answer)

    result =
      Log.write(space.id, fn ->
        with {:ok, actor, _} <- Policy.space(%Scope{member: agent}, :read, space.id),
             {:ok, event} <- fun.(actor),
             {:ok, run} <- Repo.insert(changeset),
             do: {:ok, run, event}
      end)

    case result do
      {:ok, run} -> {run, %Scope{member: agent, run_id: run.id}}
      {:error, _} -> nil
    end
  end

  ## During a run

  @doc "Sends `{:agentboard, :runs_changed}` when a run may have ended, or there is work."
  def listen, do: Phoenix.PubSub.subscribe(Agentboard.PubSub, Log.runs_topic())

  @doc "Whether a run goes on."
  def alive?(scope), do: match?({:ok, _}, Policy.actor(scope))

  @doc "Whether a run was ended by someone else. Then the runner has to stop it at once."
  def stopped?(scope),
    do: not alive?(scope) and run(scope).state not in [:finished, :paused, :failed]

  @doc """
  What an agent may do now in its copy of the project: `:files`, and `:commands` as `:any`,
  `:none` or a list. Asked before each call of a tool, because it can change at any time.
  """
  def tools(scope) do
    run = run(scope)

    with {:ok, agent, space} <- Policy.space(scope, :work, run.space_id) do
      may = Policy.permissions(agent, space)
      {settings, _} = Settings.newest(space)

      commands =
        cond do
          :commands not in may -> :none
          settings.commands == :list -> settings.command_list
          true -> :any
        end

      {:ok, %{files: :files in may, commands: commands}}
    end
  end

  @doc "Whether a command, as a list of words, is one that `tools/1` allows."
  def allowed?(:any, _words), do: true
  def allowed?(:none, _words), do: false
  # An argument with a space in it would look like two.
  def allowed?(list, words),
    do: Settings.command(words) in list and not Enum.any?(words, &(&1 =~ ~r/\s/))

  @doc """
  What an agent needs to know to start. For an issue that is the issue, its stage, what was
  found the last time, and what was written about it. For an answer, the end of the chat.
  """
  def brief(scope) do
    run = run(scope)

    with {:ok, agent, space} <- Policy.space(scope, :read, run.space_id) do
      brief = %{agent: agent.name, job: agent.job, space: space.name, prefix: space.prefix}

      if run.issue_id,
        do: about_issue(scope, run, brief),
        else: about_chat(scope, run, brief)
    end
  end

  defp about_issue(scope, run, brief) do
    issue = issue(run)

    with {:ok, %{issue: issue, stage: stage}} <- Issues.get(scope, run.space_id, issue.number) do
      last = List.last(issue.results)
      problems = if last && not last.passed && not last.skipped, do: last.problems, else: []

      {:ok,
       Map.merge(brief, %{
         issue: %{
           id: issue.id,
           ref: issue.ref,
           title: issue.title,
           text: issue.text,
           kind: issue.kind,
           version: issue.version
         },
         stage: %{name: stage.name, text: stage.text},
         problems: problems,
         messages: issue_messages(run)
       })}
    end
  end

  defp issue_messages(run) do
    Repo.all(
      from e in Event,
        join: l in "event_links",
        on: l.log_id == e.log_id and l.number == e.number,
        join: a in assoc(e, :actor),
        where: l.record_id == type(^run.issue_id, :binary_id) and e.kind == "issue.message",
        order_by: [desc: e.number],
        limit: 50,
        select: %{from: a.name, kind: a.kind, text: fragment("?->>'text'", e.body)}
    )
    |> Enum.reverse()
  end

  defp about_chat(scope, run, brief) do
    with {:ok, chat} <- Chats.get(scope, run.chat_id),
         {:ok, messages, _} <- Chats.recent(scope, run.chat_id, before: run.message_number + 1) do
      messages =
        for m <- Enum.take(messages, -30),
            do: %{from: m.actor.name, kind: m.actor.kind, text: m.body["text"]}

      {:ok,
       Map.merge(brief, %{
         chat: chat.name,
         purpose: chat.purpose,
         messages: messages,
         has: its_issues(run)
       })}
    end
  end

  # What it has in this space and did last there, so it can say how that goes.
  defp its_issues(run) do
    issues =
      Repo.all(
        from [issue: i] in Moves.query(),
          join: c in assoc(i, :claim),
          where: c.member_id == ^run.member_id and i.space_id == ^run.space_id,
          order_by: c.inserted_at
      )

    for issue <- issues do
      log =
        Repo.all(
          from s in Step,
            join: r in assoc(s, :run),
            where: r.issue_id == ^issue.id and r.member_id == ^run.member_id,
            order_by: [desc: s.id],
            limit: 10,
            select: s.text
        )

      %{
        ref: issue.ref,
        title: issue.title,
        stage: Moves.stage(issue).name,
        log: Enum.reverse(log)
      }
    end
  end

  @doc """
  Adds a line to the log of a run, without keys and other secrets. Also after it ended,
  for how it ended.
  """
  def step(scope, kind, text, details \\ nil) do
    Repo.insert!(%Step{
      run_id: scope.run_id,
      kind: kind,
      text: text |> Secrets.clean() |> cut(@most_text),
      details: details |> Secrets.clean() |> cut(@most_details),
      at: DateTime.utc_now()
    })

    Log.announce_step(scope.member.id)
    :ok
  end

  defp cut(nil, _), do: nil

  defp cut(text, most),
    do: if(String.length(text) > most, do: String.slice(text, 0, most) <> "…", else: text)

  @doc """
  Asks whether there is money for a request that costs at most `highest`, in millionths of a
  dollar, and sets that aside. Returns an id for `spent/2`, or `{:error, :no_money}` and
  whose it was, `:agent` or `:space`.
  """
  def reserve(scope, highest) do
    run = run(scope)

    Repo.transact(fn ->
      # Others wait here, so two requests at once can't both use the last of it.
      Repo.one!(from s in Space, where: s.id == ^run.space_id, lock: "FOR NO KEY UPDATE")
      Repo.one!(from m in Member, where: m.id == ^run.member_id, lock: "FOR NO KEY UPDATE")

      with {:ok, agent, space} <- Policy.space(scope, :read, run.space_id) do
        {settings, _} = Settings.newest(space)

        cond do
          Cost.today(member_id: agent.id) + highest > agent.budget ->
            {:error, {:no_money, :agent}}

          Cost.today(space_id: space.id) + highest > settings.money * 1_000_000 ->
            {:error, {:no_money, :space}}

          true ->
            cost =
              Repo.insert!(%Cost{
                run_id: run.id,
                member_id: agent.id,
                space_id: space.id,
                highest: highest,
                at: DateTime.utc_now()
              })

            {:ok, cost.id}
        end
      end
    end)
  end

  @doc "Says what a request really cost."
  def spent(cost_id, cost) when is_integer(cost) and cost >= 0 do
    Repo.update_all(from(c in Cost, where: c.id == ^cost_id), set: [cost: cost])
    :ok
  end

  ## How it ends

  @doc "Writes about the issue, for whoever works on it or checks it."
  def write(scope, text), do: Issues.write(scope, run(scope).issue_id, Secrets.clean(text))

  @doc "Hands in the issue, with what was changed. That ends the run."
  def hand_in(scope, change) do
    issue = issue(run(scope))

    change =
      change &&
        Map.update!(change, :files, fn files ->
          for f <- files,
              do:
                Map.new(f, fn {k, v} -> {k, if(is_binary(v), do: Secrets.clean(v), else: v)} end)
        end)

    Issues.result(scope, issue.id, issue.turn, :passed, change)
  end

  @doc "Gives the issue back, and says why. That ends the run."
  def give_back(scope, reason) do
    run = run(scope)

    with {:ok, reason} <- Words.tidy(Secrets.clean(reason), 10_000),
         {:ok, _} <- Issues.write(scope, run.issue_id, reason),
         do: Issues.release(scope, run.issue_id)
  end

  @doc "Answers in the chat where the agent was mentioned. That ends the run."
  def answer(scope, text) when is_binary(text) do
    run = run(scope)

    with {:ok, _} <- Chats.post(scope, run.chat_id, run.id, Secrets.clean(text)) do
      Run.finish(run.id, :finished)
      Log.announce_runs()
      :ok
    end
  end

  @doc """
  Ends a run that can't go on: `:failed` or `:paused`, with a reason in words. After
  #{@most_failures} failures in a row the agent gives the issue back.
  """
  def give_up(scope, state, reason) when state in [:failed, :paused] do
    run = run(scope)
    reason = reason |> Secrets.clean() |> cut(1_000)

    Log.write(run.space_id, fn ->
      if Run.finish(run.id, state, reason) do
        space = Repo.get!(Space, run.space_id)
        body = %{"reason" => reason}

        if run.issue_id do
          c = Moves.context(space, scope.member)
          issue = issue(run)
          event = Moves.event(c, issue, "run.#{state}", body)
          {:ok, :ended, [event | give_back_after(c, issue, run, state)]}
        else
          {:ok, :ended, {run.member_id, "run.#{state}", body}}
        end
      else
        {:unchanged, :ended}
      end
    end)

    :ok
  end

  defp give_back_after(c, issue, run, :failed) do
    if length(failures(run.claim_id)) >= @most_failures do
      {_, events} = Moves.release(c, issue)
      [Moves.event(c, issue, "issue.released") | events]
    else
      []
    end
  end

  defp give_back_after(_c, _issue, _run, _state), do: []

  defp run(scope), do: Repo.get!(Run, scope.run_id)

  defp issue(run), do: Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^run.issue_id)
end
