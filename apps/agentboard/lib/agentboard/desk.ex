defmodule Agentboard.Desk do
  @moduledoc """
  Where the runner gets work for agents, and says how it goes. Only the runner may use
  this module: `boundary` keeps the web server away from it, because the first functions
  act for every agent.

  `next/1` starts a run and returns a scope for it. With that, everything goes through the
  same functions as for anyone else, and through `Agentboard.Policy`. The scope is worth
  nothing once the run has ended, whoever ended it.

  Nothing has to be put in a queue. An agent has something to do when it has an issue in a
  stage for work, when it was asked to check or to split one, when a person mentioned it, or
  when an issue is Ready for its role. What was sent back comes first, then the most urgent,
  and among those what is furthest along. While it works, it also answers questions, and
  speaks in a meeting when it's its turn.

  An agent role says how many of its agents may work at once. Whoever takes something new is
  chosen by `Agentboard.Members.Crew`, which adds an agent if none is free.

  Testing what was handed in and merging it is nobody's work in particular. The runner does
  that by itself, in a run without a member. Its scope only works here.
  """
  use Boundary, top_level?: true, exports: [], check: [out: false]
  import Ecto.Query
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Artifacts.{Artifact, Files, Publishing}
  alias Agentboard.Knowledge.{Entry, Find}
  alias Agentboard.{Artifacts, Chats, Issues, Knowledge, Meaning, Meetings, Policy, Repo, Scope}
  alias Agentboard.Notes.{Memory, Note}

  alias Agentboard.Issues.{
    Asking,
    Change,
    Handing,
    Handover,
    Issue,
    Making,
    Moves,
    Notice,
    Order,
    Plan,
    Planning,
    Question,
    Words
  }

  alias Agentboard.Meetings.{Flow, Meeting}
  alias Agentboard.Members.{AgentRole, Crew, Member}
  alias Agentboard.Runs.{Cost, Run, Runner, Secrets, Share, Step, TakeOver}
  alias Agentboard.Spaces.{Settings, Space}

  # After so many failures in a row, someone else has to look at it.
  @most_failures 3
  @wait_minutes 2
  # The brief shows the last so many top-level messages and the last so many replies
  # of the thread it answers in.
  @most_messages 30
  @most_thread 30
  @longest_wait 60
  @most_text 2_000
  # An agent listens once people are quiet for so long, and not long after that.
  @quiet_minutes 2
  @stale_minutes 60
  @most_details 50_000
  @most_advice 2_000
  # What comes back from one search, and how much of a file of an artifact.
  @most_entries 8
  @most_artifacts 50
  @longest_file 100_000
  # In millionths of a dollar. Less than a cent is enough for nobody.
  @least_money 10_000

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
  Starts the next run, if there is something to do. Returns `{run, scope}` or `nil`.

  ## Options

    * `:runner` - the name of the runner
    * `:projects` - the prefixes of the spaces whose project it has
    * `:sandbox` - whether its sandbox works. Without one, agents only answer
  """
  def next(opts) do
    # First what others wait for, and what costs nothing.
    if(opts[:sandbox], do: task(opts)) || next_for_agent(opts)
  end

  defp next_for_agent(opts) do
    # Those without a model or without money do nothing.
    roles =
      for role <- AgentRole.all(), role.model != nil, Share.today(role) < role.budget, do: role

    agents = Enum.flat_map(roles, &Crew.agents/1)

    # What others wait for, then the work, and then what nobody asked for.
    Enum.find_value(
      called_upon(agents),
      &(reply(&1, opts) || give_advice(&1, opts) || take_turn(&1, opts))
    ) ||
      if(opts[:sandbox], do: work_of(roles, agents, opts)) || overhear(roles, opts)
  end

  # All that agents could go on with or start, and the first of it for which there is a place.
  defp work_of(roles, agents, opts) do
    spaces = from s in Space, where: s.prefix in ^opts[:projects]
    # Where all places are taken, nothing can start.
    free = for role <- roles, Crew.working(role) < role.most, into: %{}, do: {role.name, role}
    waiting = Crew.waiting(spaces)
    # The answer is the same for all issues of a space that wait for one role.
    pairs = Enum.uniq_by(waiting, fn {name, issue} -> {name, issue.space_id} end)
    held_up = for {n, i} <- pairs, into: %{}, do: {{n, i.space_id}, Crew.held_up(n, i.space)}
    tell_leads(pairs, held_up)

    open =
      for {n, i} <- pairs,
          is_map_key(free, n) and held_up[{n, i.space_id}] == nil,
          Crew.full(free[n], i.space) == nil,
          into: MapSet.new(),
          do: {n, i.space_id}

    waiting = for {n, i} <- waiting, {n, i.space_id} in open, do: {:take, n, i}

    held =
      for {_, agent, about} = one <- its_turn(agents) ++ reviews(agents) ++ plans(agents),
          is_map_key(free, agent.job) and about.space.prefix in opts[:projects],
          do: one

    (held ++ waiting)
    |> in_order()
    |> Enum.find_value(fn
      {:take, name, issue} -> take(free[name], issue, opts)
      {kind, agent, about} -> go_on(kind, agent, about, opts)
    end)
  end

  # Those that someone waits for, so the others needn't be asked one by one.
  defp called_upon(agents) do
    ids = Enum.map(agents, & &1.id)

    waited_for =
      [
        from(n in "mentions",
          join: e in Event,
          on: e.space_id == n.space_id and e.number == n.number,
          where: n.member_id in type(^ids, {:array, :binary_id}) and is_nil(n.seen_at),
          where: e.at > ^an_hour_ago(),
          select: type(n.member_id, :binary_id)
        ),
        from(q in Question.open(), where: q.to_id in ^ids, select: q.to_id),
        from(m in Meeting.open(), where: m.turn_id in ^ids, select: m.turn_id)
      ]
      |> Enum.flat_map(&Repo.all/1)
      |> MapSet.new()

    Enum.filter(agents, &(&1.id in waited_for))
  end

  defp an_hour_ago, do: DateTime.add(DateTime.utc_now(), -1, :hour)

  # What was sent back goes first, so whoever did it still knows. Then the most urgent, of
  # those what is furthest along, and what someone has already before something new.
  defp in_order(found) do
    back = Moves.sent_back(for {:work, _, issue} <- found, do: issue.id)

    found =
      for {kind, _, about} = one <- found,
          do: {one, if(kind == :plan, do: about.issue, else: about)}

    flows = found |> Enum.map(&elem(&1, 1)) |> Moves.flows()

    found
    |> Enum.sort_by(fn {{kind, _, _}, issue} ->
      urgent = Enum.find_index(Issue.priorities(), &(&1 == issue.priority))
      since = DateTime.to_unix(issue.inserted_at, :microsecond)
      far = how_far(issue, flows)
      {issue.id not in back, urgent, -far, kind == :take, since, issue.number}
    end)
    |> Enum.map(&elem(&1, 0))
  end

  defp how_far(issue, flows),
    do: Enum.find_index(Moves.flow_of(issue, flows).stages, &(&1.id == issue.stage)) || 0

  # If a role can't take what waits for it, somebody has to change something. Whoever leads
  # the space hears that once a day for each role. That the space has no money left isn't up to
  # the role.
  defp tell_leads(pairs, held_up) do
    for {name, %{space_id: space_id} = issue} <- pairs,
        lead = issue.space.lead_id,
        why = held_up[{name, space_id}],
        why != :no_money_here,
        not told?(lead, space_id, name) do
      Log.write(space_id, fn ->
        body = %{"role" => name, "why" => "#{why}"}
        c = Moves.nobody(Moves.context(issue.space, nil))
        Moves.notify(lead, issue, "no_agents", body)
        {:ok, :told, Moves.event(c, issue, "issue.no_agents", body)}
      end)
    end
  end

  defp told?(member_id, space_id, name) do
    Repo.exists?(
      from n in Notice,
        join: i in assoc(n, :issue),
        where: n.member_id == ^member_id and n.kind == "no_agents" and i.space_id == ^space_id,
        where: fragment("?->>'role'", n.body) == ^name and n.inserted_at >= ^Cost.midnight()
    )
  end

  ## Tests and merges

  defp task(opts) do
    Repo.all(
      from [issue: i, space: s] in Moves.query(),
        join: c in assoc(i, :claim),
        where: i.waiting in [:tests, :merge] and s.prefix in ^opts[:projects],
        order_by: i.updated_at,
        preload: [space: s, claim: c]
    )
    |> Enum.find_value(fn issue ->
      if task_rested?(issue) and not merging?(issue), do: start_task(issue, opts)
    end)
  end

  defp merging?(issue) do
    Repo.exists?(
      from r in Run,
        where: r.state == :running and is_nil(r.member_id),
        where: r.issue_id == ^issue.id or (r.space_id == ^issue.space_id and r.kind == :merge),
        where: r.issue_id == ^issue.id or ^(issue.waiting == :merge)
    )
  end

  # Something is wrong with the runner then, and it tries again for as long as it takes.
  defp task_rested?(issue) do
    failed =
      Repo.all(
        from r in Run,
          where: r.issue_id == ^issue.id and is_nil(r.member_id) and r.turn == ^issue.turn,
          where: r.kind == ^issue.waiting and r.state == :failed,
          order_by: [desc: r.inserted_at],
          select: r.ended_at
      )

    failed == [] or
      minutes_since(hd(failed)) >= min(@wait_minutes * length(failed), @longest_wait)
  end

  defp minutes_since(at), do: DateTime.diff(DateTime.utc_now(), at, :minute)

  defp start_task(issue, opts) do
    changeset =
      %Run{
        kind: issue.waiting,
        turn: issue.turn,
        space_id: issue.space_id,
        issue_id: issue.id,
        claim_id: issue.claim.id,
        runner: opts[:runner],
        state: :running
      }
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.unique_constraint(:issue_id, name: :runs_one_task)
      |> Ecto.Changeset.unique_constraint(:space_id, name: :runs_one_merge)

    result =
      Log.write(issue.space_id, fn ->
        now = Repo.get!(Issue, issue.id)

        if {now.turn, now.waiting} == {issue.turn, issue.waiting},
          do: with({:ok, run} <- Repo.insert(changeset), do: {:unchanged, run}),
          else: {:error, :moved}
      end)

    case result do
      {:ok, run} ->
        Log.announce_runs()
        {run, %Scope{member: nil, run_id: run.id}}

      {:error, _} ->
        nil
    end
  end

  ## Agents

  defp working?(agent) do
    Repo.exists?(from r in Run.at_work(), where: r.member_id == ^agent.id)
  end

  # Someone who mentions an agent gets an answer. Not when that's an agent too, or two of
  # them could go on forever. And not long afterwards, when nobody waits for it any more.
  defp reply(agent, opts) do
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
        where: a.kind == :person and e.at > ^an_hour_ago(),
        order_by: e.at,
        limit: 5,
        select: {c, e.number}
    )
    |> Enum.find_value(fn {chat, number} ->
      space = Repo.get!(Space, chat.space_id)

      if :post in Policy.permissions(agent, space) and Share.afford?(space) do
        about = %{kind: :answer, chat_id: chat.id, message_number: number}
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

  # What someone asked it. Also while it works, or two agents could wait for each other.
  defp give_advice(agent, opts) do
    Repo.all(
      from q in Question.open(),
        where: q.to_id == ^agent.id,
        order_by: q.inserted_at,
        preload: :space
    )
    |> Enum.find_value(fn question ->
      if may_start?(agent, question.space, :post, question, :advise) do
        about = %{kind: :advise, question_id: question.id, issue_id: question.issue_id}

        start(agent, question.space, about, opts, fn _ ->
          case Repo.get!(Question, question.id) do
            %{state: :open, to_id: id} when id == agent.id -> {:ok, []}
            _ -> {:error, :moved}
          end
        end)
      end
    end)
  end

  # When it's its turn in a meeting.
  defp take_turn(agent, opts) do
    Repo.all(
      from m in Meeting.open(),
        where: m.turn_id == ^agent.id,
        order_by: m.updated_at,
        preload: :space
    )
    |> Enum.find_value(fn meeting ->
      if may_start?(agent, meeting.space, :post, meeting, :turn) do
        about = %{
          kind: :turn,
          meeting_id: meeting.id,
          issue_id: meeting.issue_id,
          turn: meeting.turn
        }

        start(agent, meeting.space, about, opts, fn _ ->
          if Repo.get!(Meeting, meeting.id).turn == meeting.turn,
            do: {:ok, []},
            else: {:error, :moved}
        end)
      end
    end)
  end

  # In a chat that allows it, it reads what people said once they're quiet. Each time only
  # once, and not if an agent was mentioned or was the last to speak.
  # Only one agent of each role listens, because the others would say the same.
  defp overhear(roles, opts) do
    # The same for every role, so it's looked up once.
    chats =
      for chat <- if(roles == [], do: [], else: chats_to_hear()),
          number = quiet_since(chat),
          do: {chat, number}

    Enum.find_value(roles, fn role ->
      Enum.find_value(chats, fn {chat, number} ->
        # What was heard already is the usual case, and easy to find out.
        if :speak_up in role.allows and not heard?(role, chat, number) and
             may_speak_up?(role, chat.space) and Share.afford?(chat.space) do
          agent = someone(role, chat.space)
          about = %{kind: :listen, chat_id: chat.id, message_number: number}
          start(agent, chat.space, about, opts, fn _ -> {:ok, []} end)
        end
      end)
    end)
  end

  # A role that was never needed has nobody yet.
  defp someone(role, space) do
    {:ok, agent} =
      Log.write(space.id, fn ->
        {agent, came} = Crew.someone(role)
        {:ok, agent, came}
      end)

    agent
  end

  defp chats_to_hear do
    Repo.all(
      from c in Chat,
        where: c.speak_up and is_nil(c.archived_at),
        order_by: c.inserted_at,
        preload: :space
    )
  end

  # The number of the last message, if people said it to nobody in particular and are quiet now.
  defp quiet_since(chat) do
    with %{actor: %{kind: :person}} = last <- last_message(chat),
         minutes when minutes in @quiet_minutes..@stale_minutes <- minutes_since(last.at),
         false <- for_agent?(chat, last.number),
         do: last.number,
         else: (_ -> nil)
  end

  defp last_message(chat) do
    Repo.one(
      from e in Event,
        where: e.kind == "message.posted" and fragment("?->>'chat'", e.body) == ^chat.id,
        # What is said in a meeting is for those who take part.
        where: is_nil(fragment("?->>'meeting'", e.body)),
        order_by: [desc: e.number],
        limit: 1,
        preload: :actor
    )
  end

  defp for_agent?(chat, number) do
    Repo.exists?(
      from n in "mentions",
        join: m in Member,
        on: m.id == n.member_id and m.kind == :agent,
        where: n.space_id == type(^chat.space_id, :binary_id) and n.number == ^number
    )
  end

  defp heard?(role, chat, number) do
    Repo.exists?(
      from r in Run,
        join: m in assoc(r, :member),
        where: m.job == ^role.name and r.chat_id == ^chat.id and r.message_number == ^number
    )
  end

  defp may_speak_up?(role, space) do
    {settings, _} = Settings.newest(space)

    Crew.most(role, space) != nil and spoke_up(role, space) < settings.speak
  end

  # How often agents of a role did today.
  defp spoke_up(role, space) do
    Repo.aggregate(
      from(e in Event,
        join: m in assoc(e, :actor),
        where: e.space_id == ^space.id and m.job == ^role.name and e.at >= ^Cost.midnight(),
        where: e.kind == "message.posted" and fragment("?->>'spoke_up' = 'true'", e.body)
      ),
      :count
    )
  end

  # What agents were asked to check, as `{:review, agent, issue}`.
  defp reviews(agents) do
    ids = Enum.map(agents, & &1.id)

    issues =
      Repo.all(
        from [issue: i] in Moves.query(),
          join: c in assoc(i, :claim),
          where: i.reviewer_id in ^ids and i.waiting == :review,
          where: i.id not in subquery(Order.held()),
          preload: [:space, claim: c]
      )

    by_id = Map.new(agents, &{&1.id, &1})
    for issue <- issues, do: {:review, by_id[issue.reviewer_id], issue}
  end

  defp go_on(:review, agent, issue, opts) do
    cond do
      checking?(issue) -> nil
      not may_start?(agent, issue.space, :review, issue, :review) -> nil
      not working?(agent) -> start_review(agent, issue, opts)
      other = other_reviewer(agent, issue) -> start_review(other, issue, opts)
      true -> nil
    end
  end

  # What it was asked to split. Nobody can start on that before.
  defp go_on(:plan, agent, plan, opts) do
    if not working?(agent) and may_start?(agent, plan.space, :propose, plan, :plan),
      do: start_plan(agent, plan, opts)
  end

  defp go_on(:work, agent, issue, opts) do
    if not working?(agent) and may_start?(agent, issue.space, :work, issue, :work),
      do: work(agent, issue.space, issue, opts)
  end

  defp checking?(issue) do
    Repo.exists?(
      from r in Run,
        where: r.issue_id == ^issue.id and r.kind == :review and r.state == :running
    )
  end

  # Whoever was asked is busy with something else, and another one of the role has time.
  defp other_reviewer(agent, issue) do
    result =
      Log.write(issue.space_id, fn ->
        c = Moves.context(issue.space, nil)
        now = Moves.get!(issue.id)

        with true <- {now.turn, now.reviewer_id} == {issue.turn, agent.id},
             %{} = role <- Moves.checking_role(c, now),
             _ = Crew.hold(role.name),
             nil <- Crew.full(role, issue.space),
             {other, came} <- Crew.free(role, [agent.id | Crew.had(now)], true) do
          {_, events} = Moves.ask_other(c, now, other)
          {:ok, other, came ++ events}
        else
          _ -> {:error, :moved}
        end
      end)

    with {:ok, other} <- result, do: other, else: (_ -> nil)
  end

  defp start_review(agent, issue, opts) do
    about = %{kind: :review, issue_id: issue.id, claim_id: issue.claim.id, turn: issue.turn}

    start(agent, issue.space, about, opts, fn actor ->
      now = Repo.get!(Issue, issue.id)

      if {now.turn, now.waiting, now.reviewer_id} == {issue.turn, :review, agent.id} do
        c = Moves.context(issue.space, actor)
        {:ok, Moves.event(c, issue, "run.started", %{"review" => true})}
      else
        {:error, :moved}
      end
    end)
  end

  # What agents were asked to split, as `{:plan, agent, plan}`.
  defp plans(agents) do
    ids = Enum.map(agents, & &1.id)
    by_id = Map.new(agents, &{&1.id, &1})

    plans =
      Repo.all(
        from p in Plan,
          where: p.state == :asked and p.member_id in ^ids and not is_nil(p.issue_id),
          preload: [:space, :issue]
      )

    for plan <- plans, do: {:plan, by_id[plan.member_id], plan}
  end

  defp start_plan(agent, plan, opts) do
    about = %{kind: :plan, issue_id: plan.issue_id}

    start(agent, plan.space, about, opts, fn actor ->
      now = Repo.get!(Plan, plan.id)

      if {now.state, now.version} == {:asked, plan.version} do
        issue = Moves.get!(plan.issue_id)
        c = Moves.context(plan.space, actor)
        {:ok, Moves.event(c, issue, "run.started", %{"plan" => true})}
      else
        {:error, :moved}
      end
    end)
  end

  # The issues where agents have to do something, as `{:work, agent, issue}`. Not those that
  # someone checks or decides about, or where the agent waits for an answer, a meeting or
  # what it handed over.
  defp its_turn(agents) do
    ids = Enum.map(agents, & &1.id)
    by_id = Map.new(agents, &{&1.id, &1})

    issues =
      Repo.all(
        from [issue: i] in Moves.query(),
          join: c in assoc(i, :claim),
          where: c.member_id in ^ids and is_nil(i.waiting),
          where: i.id not in subquery(Order.held()),
          where: i.id not in subquery(Handing.unfinished()),
          where: i.id not in subquery(Plan.pending_issues()),
          preload: [:space, claim: c]
      )

    flows = Moves.flows(issues)

    for issue <- issues,
        Moves.stage(issue, flows).type == :work,
        do: {:work, by_id[issue.claim.member_id], issue}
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

  defp may_start?(agent, space, permission, about, kind) do
    permission in Policy.permissions(agent, space) and Share.afford?(space) and
      rested?(agent, about, kind)
  end

  # After a failure it waits a while, and longer each time. After running out of money it
  # waits for the next day, or until someone changes how much there is.
  defp rested?(agent, about, kind) do
    runs =
      case about do
        %Plan{} -> for_plan(about)
        %Issue{} -> from(r in Run, where: r.claim_id == ^about.claim.id)
        %Question{} -> from(r in Run, where: r.question_id == ^about.id)
        %Meeting{} -> from(r in Run, where: r.meeting_id == ^about.id)
      end

    case Repo.one(
           from r in runs,
             where: r.member_id == ^agent.id and r.kind == ^kind,
             order_by: [desc: r.inserted_at],
             limit: 1
         ) do
      %{state: :failed} = run ->
        minutes_since(run.ended_at) >= @wait_minutes * length(failures(run))

      %{state: :paused} = run ->
        DateTime.to_date(run.ended_at) != Date.utc_today() or
          DateTime.after?(AgentRole.get(agent.job).updated_at, run.ended_at) or
          DateTime.after?(settings_at(about.space_id), run.ended_at)

      _ ->
        true
    end
  end

  # An earlier plan for the same issue has nothing to do with it.
  defp for_plan(nil), do: from(r in Run, where: false)

  defp for_plan(plan),
    do: from(r in Run, where: r.issue_id == ^plan.issue_id and r.inserted_at >= ^plan.updated_at)

  defp settings_at(space_id) do
    Repo.one!(
      from s in "space_settings",
        where: s.space_id == type(^space_id, :binary_id),
        select: type(max(s.inserted_at), :utc_datetime_usec)
    )
  end

  # Those since it last finished something.
  defp failures(run) do
    runs =
      case run.kind do
        :plan -> for_plan(Planning.pending(%{id: run.issue_id}))
        :advise -> from(r in Run, where: r.question_id == ^run.question_id)
        :turn -> from(r in Run, where: r.meeting_id == ^run.meeting_id)
        _ -> from(r in Run, where: r.claim_id == ^run.claim_id)
      end

    Repo.all(
      from r in runs,
        where: r.member_id == ^run.member_id and r.kind == ^run.kind,
        where: r.state in [:failed, :finished],
        order_by: [desc: r.inserted_at],
        select: r.state
    )
    |> Enum.take_while(&(&1 == :failed))
  end

  # An issue that is Ready goes to an agent of its role that never had it and has nothing to do,
  # or to a new one. One that was given back, or taken away, is for someone else.
  defp take(role, issue, opts) do
    if Crew.off(issue, role.name) == nil do
      result =
        Log.write(issue.space_id, fn ->
          Crew.hold(role.name)
          now = Moves.get!(issue.id)

          with true <- ready?(now),
               nil <- Crew.full(role, issue.space),
               {member, came} <- Crew.free(role, Crew.had(now), true),
               {:ok, actor, space} <-
                 Policy.space(%Scope{member: member}, :work, issue.space_id) do
            {_, events} = Making.give(Moves.context(space, actor), now, actor)
            {:ok, actor, came ++ events}
          else
            _ -> {:error, :moved}
          end
        end)

      with {:ok, agent} <- result,
           {_, _, issue} <- Enum.find(its_turn([agent]), fn {_, _, i} -> i.id == issue.id end),
           do: go_on(:work, agent, issue, opts),
           else: (_ -> nil)
    end
  end

  defp ready?(issue) do
    Moves.stage(issue).type == :wait and Moves.holder(issue) == nil and issue.for_id == nil and
      not Order.waits?(issue)
  end

  defp start(agent, space, about, opts, fun) do
    run =
      struct!(
        %Run{
          member_id: agent.id,
          space_id: space.id,
          model: AgentRole.get(agent.job).model,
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
      |> Ecto.Changeset.unique_constraint(:question_id, name: :runs_one_advice)
      |> Ecto.Changeset.unique_constraint(:meeting_id, name: :runs_one_turn)

    result =
      Log.write(space.id, fn ->
        with {:ok, actor, _} <- Policy.space(%Scope{member: agent}, :read, space.id),
             :ok <- place(agent, space, run.kind),
             {:ok, event} <- fun.(actor),
             {:ok, run} <- Repo.insert(changeset),
             do: {:ok, run, event}
      end)

    case result do
      {:ok, run} ->
        # Not all of them are events.
        if run.kind in Run.beside(), do: Log.announce_runs()
        {run, %Scope{member: agent, run_id: run.id}}

      {:error, _} ->
        nil
    end
  end

  # Others wait here, so two of them can't both get the last place.
  defp place(agent, space, kind) do
    if kind in Run.beside() or Crew.full(Crew.hold(agent.job), space) == nil,
      do: :ok,
      else: {:error, :full}
  end

  ## During a run

  @doc "Sends `{:agentboard, :runs_changed}` when a run may have ended, or there is work."
  def listen, do: Phoenix.PubSub.subscribe(Agentboard.PubSub, Log.runs_topic())

  @doc "Whether a run goes on."
  def alive?(%Scope{member: nil} = scope), do: run(scope).state == :running
  def alive?(scope), do: match?({:ok, _}, Policy.actor(scope))

  @doc "Whether there is a run with this id, of any runner, that goes on."
  def running?(run_id) do
    case Ecto.UUID.cast(run_id) do
      {:ok, id} -> Repo.exists?(from r in Run, where: r.id == ^id and r.state == :running)
      :error -> false
    end
  end

  @doc "Whether a run was ended by someone else. Then the runner has to stop it at once."
  def stopped?(scope),
    do: not alive?(scope) and run(scope).state not in [:finished, :paused, :failed]

  @doc """
  What an agent may do now in its copy of the project. Asked before each call of a tool,
  because it can change at any time. A map with:

    * `files` - `:change`, `:read`, or `:none`. It only reads what it checks or plans, and
      when it answers in a chat
    * `commands` - `:any`, `:none` or a list
    * `once` - commands that a person allowed for one time, each as a list of words
    * `ask` - what it can ask for: `:files`, `:command` or a `:question`
    * `meet` - whether it can call a meeting about its issue
    * `delegate` - whether it can hand parts of its issue to others
    * `propose` - whether it can propose knowledge
    * `split` - whether it can propose issues
    * `remember` - whether it can add to what its role remembers, and correct that
    * `publish` - whether it can publish artifacts
  """
  def tools(scope) do
    run = run(scope)

    needs =
      case run.kind do
        :review -> :review
        :listen -> :speak_up
        kind when kind in [:answer, :advise, :turn] -> :post
        _ -> :work
      end

    with {:ok, agent, space} <- Policy.space(scope, needs, run.space_id) do
      may = Policy.permissions(agent, space)
      {settings, _} = Settings.newest(space)
      first = AgentRole.asks(agent.job)

      commands =
        commands(run.kind not in Run.beside() and :commands in may, :commands in first, settings)

      files = files(run, :files in may, :files in first, settings)

      ask =
        if(run.kind != :work,
          do: [],
          else:
            [:question] ++
              if(files == :read, do: [:files], else: []) ++
              if(is_list(commands), do: [:command], else: [])
        )

      meet = run.kind == :work and :call_meetings in may
      delegate = run.kind == :work and :delegate in may and deep_enough?(run, settings)

      {:ok,
       %{
         files: files,
         commands: commands,
         once: once(run),
         ask: ask,
         meet: meet,
         delegate: delegate,
         propose: run.kind in [:work, :review, :answer] and :post in may,
         split: run.kind in [:work, :plan, :answer] and :propose in may,
         remember: run.kind in [:work, :review, :plan, :answer],
         publish: run.kind in [:work, :answer] and :post in may
       }}
    end
  end

  # Work can't be handed on for ever.
  defp deep_enough?(run, settings),
    do: Handing.depth(Repo.get!(Issue, run.issue_id)) < settings.deep

  # With "ask first" the list of the space has what nobody needs to ask for, also where
  # others can run anything.
  defp commands(false, _, _), do: :none
  defp commands(true, false, %{commands: :any}), do: :any
  defp commands(true, _, settings), do: settings.command_list

  # Only who works on an issue changes anything. The others don't need the permission to read.
  defp files(%{kind: kind}, _, _, settings) when kind != :work,
    do: if(settings.files, do: :read, else: :none)

  defp files(_, false, _, _), do: :none
  defp files(_, true, false, _), do: :change

  defp files(run, true, true, _) do
    case newest_answer(run, :files) do
      %{allowed: true} -> :change
      _ -> :read
    end
  end

  # What was allowed for this issue counts until the agent doesn't have it any more.
  defp newest_answer(run, kind) do
    Repo.one(
      from q in Question,
        where: q.claim_id == ^run.claim_id and q.kind == ^kind and q.state == :answered,
        order_by: [desc: q.answered_at],
        limit: 1
    )
  end

  defp once(%{kind: :work} = run), do: Repo.all(from q in allowed_once(run), select: q.words)
  defp once(_), do: []

  defp allowed_once(run) do
    from q in Question,
      where: q.claim_id == ^run.claim_id and q.kind == :command and q.allowed,
      where: q.answer == "once" and is_nil(q.used_at)
  end

  @doc "Uses up a command that a person allowed for one time. Says whether there was one."
  def use_once(scope, words) do
    one = from q in allowed_once(run(scope)), where: q.words == ^words, limit: 1, select: q.id
    used = [used_at: DateTime.utc_now()]
    {count, _} = Repo.update_all(from(q in Question, where: q.id in subquery(one)), set: used)
    count == 1
  end

  @doc "Whether a command, as a list of words, is one that `tools/1` allows."
  def allowed?(:any, _words), do: true
  def allowed?(:none, _words), do: false
  # An argument with a space in it would look like two.
  def allowed?(list, words),
    do: Settings.command(words) in list and not Enum.any?(words, &(&1 =~ ~r/\s/))

  @doc """
  What an agent needs to know to start. For an issue that is the issue, its stage, what was
  found the last time, and what was written about it. For a review also the `commit`, and
  all that was found before. For an answer, the end of the chat and the thread it answers
  in, marked with `in_thread`.

  Whoever can propose issues also learns who works here, in `workers`, and what became of
  what it proposed before, in `plan`. In `notes` is what its role remembers that fits.
  """
  def brief(scope) do
    run = run(scope)

    with {:ok, agent, space} <- Policy.space(scope, :read, run.space_id) do
      brief = %{
        agent: agent.name,
        job: agent.job,
        # What the owner says the role is for.
        job_about: (AgentRole.get(agent.job) || %AgentRole{}).about,
        space: space.name,
        prefix: space.prefix
      }

      case run.kind do
        :advise -> about_question(scope, run, brief)
        :turn -> about_meeting(scope, run, brief)
        kind when kind in [:answer, :listen] -> about_chat(scope, run, brief)
        _ -> about_issue(scope, run, brief)
      end
    end
  end

  # The question, and what it's about.
  defp about_question(scope, run, brief) do
    question = Question |> Repo.get!(run.question_id) |> Repo.preload([:member, :chat])

    brief =
      Map.merge(brief, %{
        question: %{
          from: question.member.name,
          kind: question.member.kind,
          text: question.text,
          why: question.why,
          options: question.options
        },
        commit: nil
      })

    if question.issue_id do
      about_issue(scope, run, brief)
    else
      place = %{run | chat_id: question.chat_id, message_number: question.message_number}
      about_chat(scope, place, brief)
    end
  end

  # What the meeting is for, how far it is, what was said and what the thread was about before.
  defp about_meeting(scope, run, brief) do
    meeting = Flow.read(run.meeting_id)

    with {:ok, %{marks: marks}} <- Meetings.get(scope, meeting.id),
         {:ok, %{top: top, replies: replies}} <-
           Chats.thread(scope, meeting.chat_id, meeting.message_number) do
      called = Enum.find_value(marks, 0, &(&1.kind == "meeting.called" && &1.number))
      {before, said} = Enum.split_with([top | replies], &(&1.number < called))
      # The reason is in `why` already. The message on top says what the thread is about.
      before = Enum.reject(before, &(&1.body["meeting"] == meeting.id))
      before = Enum.uniq(Enum.take(before, 1) ++ Enum.take(before, 1 - @most_thread))
      agreed = for s <- meeting.seats, s.member_id in meeting.agreed, do: s.member.name

      brief =
        Map.merge(brief, %{
          meeting: %{
            title: meeting.title,
            why: meeting.why,
            agenda: for(i <- meeting.items, do: %{point: i["text"], result: i["result"]}),
            now: Meeting.item(meeting)["text"],
            proposal: meeting.proposal,
            agreed: agreed,
            turns_left: max(meeting.most - meeting.said, 1),
            with: for(s <- meeting.seats, do: Map.take(s.member, [:name, :kind, :job]))
          },
          before: for(e <- before, do: spoken(e)),
          said: for(e <- said, do: Map.put(spoken(e), :what, e.body["what"] || "said")),
          commit: nil
        })

      if run.issue_id, do: about_issue(scope, run, brief), else: {:ok, brief}
    end
  end

  # Without an actor it's from an automation, such as the reason for a meeting it called.
  defp spoken(%{actor: nil} = message),
    do: %{from: "An automation", kind: :automation, text: message.body["text"]}

  defp spoken(%{actor: actor} = message),
    do: %{from: actor.name, kind: actor.kind, text: message.body["text"]}

  defp about_issue(scope, run, brief) do
    issue = issue(run)
    space = Repo.get!(Space, run.space_id)

    with {:ok, %{issue: issue, stage: stage} = found} <-
           Issues.get(scope, run.space_id, issue.number),
         {:ok, artifacts} <- Artifacts.of_issue(scope, issue.id) do
      last = List.last(issue.results)
      problems = if last && not last.passed && not last.skipped, do: last.problems, else: []
      change = Moves.handed_in(issue)

      {:ok,
       Map.merge(brief, %{
         issue: %{
           id: issue.id,
           ref: issue.ref,
           title: issue.title,
           text: issue.text,
           kind: issue.kind,
           priority: issue.priority,
           checklist: issue.checklist,
           epic: issue.epic && Map.take(issue.epic, [:name, :goal]),
           part_of: found.parent && Map.take(found.parent, [:ref, :title, :text]),
           parts: for(p <- found.parts, do: short(p)),
           comes_after: for(f <- found.first, do: short(f)),
           version: issue.version
         },
         stage: %{name: stage.name, text: stage.text},
         problems: problems,
         # So it can bring what is new into its copy, if its work didn't fit any more.
         not_merged: last != nil and last.how == :merge,
         messages: issue_messages(run),
         answers: answers(issue, run),
         meetings: results(issue),
         knowledge: knowledge(space, run, issue),
         notes: notes(brief.job, space, {:record, issue.id}),
         # Where an entry of its own could go.
         folders: Find.paths(space),
         artifacts:
           for(
             a <- artifacts,
             do: %{id: a.id, title: a.title, version: a.version, by: a.member.name}
           )
       })
       |> Map.merge(more(run, issue, change, found.plan))}
    end
  end

  # What the team learned about the same before.
  defp knowledge(space, run, issue) do
    entries = Find.fitting(space, issue)
    Find.used(entries, run.id)
    Enum.map(entries, &entry/1)
  end

  # What agents of its role learned before, here or in a space that everyone can read.
  defp notes(role, space, about) do
    notes = Memory.fitting(role, space, about)
    Memory.used(notes)
    for n <- notes, do: %{id: n.id, text: n.text, edits: n.edits}
  end

  defp short(issue),
    do: %{
      ref: issue.ref,
      title: issue.title,
      finished: issue.finished_at != nil and issue.dropped == nil
    }

  defp more(%{kind: :review}, issue, change, _plan), do: to_review(issue, change)

  # Others look at what was handed in, if there is something.
  defp more(%{kind: kind}, _issue, change, _plan) when kind in [:advise, :turn],
    do: %{commit: change && change.commit}

  # Only what someone said about its own plan. It knows nothing about one by someone else.
  defp more(run, issue, _change, plan) do
    mine = plan && plan.member_id == run.member_id && plan.state in [:asked, :declined] && plan

    %{
      workers: workers(run),
      plan: if(mine, do: %{parts: parts(plan), state: plan.state, they_said: plan.reason})
    }
    |> Map.merge(if(run.kind == :work, do: handing(run, issue), else: %{}))
  end

  # Who it can hand parts to, how much money there is for that, and what came of the parts
  # it handed over before.
  defp handing(run, issue) do
    space = Repo.get!(Space, run.space_id)
    agent = Repo.get!(Member, run.member_id)
    given = Repo.all(from h in Handover, where: h.parent_id == ^issue.id, order_by: h.inserted_at)

    %{
      helpers: for(role <- Handing.helpers(space), do: %{name: role.name, about: role.about}),
      dollars: in_dollars(Share.can_give(agent, issue)),
      from: with(%{from_id: id} <- Handing.open(issue), do: member_name(id)),
      handed_over: given |> Enum.uniq_by(& &1.issue_id) |> Enum.map(&came_of(&1)),
      # What others made is in the project, and not yet in the copy of whoever waited for it.
      made_by_others: made_by_others?(given)
    }
  end

  defp in_dollars(millionths), do: Float.floor(millionths / 1_000_000, 2)

  defp came_of(handover) do
    part = Moves.get!(handover.issue_id)

    said =
      Repo.one(
        from e in Event,
          join: l in "event_links",
          on: l.log_id == e.log_id and l.number == e.number,
          where: l.record_id == type(^part.id, :binary_id) and e.kind == "issue.message",
          order_by: [desc: e.number],
          limit: 1,
          select: fragment("?->>'text'", e.body)
      )

    short(part)
    |> Map.merge(%{to: member_name(handover.to_id), last_message: said})
    |> Map.merge(if(part.dropped, do: %{nobody_does_it: part.dropped}, else: %{}))
  end

  defp made_by_others?(given) do
    ids = Enum.map(given, & &1.issue_id)
    Repo.exists?(from c in Change, where: c.issue_id in ^ids and not is_nil(c.merged))
  end

  defp workers(run) do
    for worker <- Making.workers(Repo.get!(Space, run.space_id)) do
      case worker do
        %AgentRole{} = role -> %{name: role.name, kind: :agent_role, about: role.about}
        person -> %{name: person.name, kind: :person, about: person.job}
      end
    end
  end

  defp parts(plan), do: Enum.map(plan.parts, &Map.delete(&1, "member"))

  defp to_review(issue, change) do
    earlier =
      for r <- issue.results do
        %{
          version: r.version,
          stage: r.stage_name,
          passed: r.passed,
          skipped: r.skipped,
          by: checked_by(r),
          problems: r.problems,
          summary: r.summary
        }
      end

    %{
      commit: change.commit,
      by: change.member_id |> member_name(),
      earlier: earlier,
      # Then what is handed in isn't all that was done for it.
      handed_over: Handing.parts?(issue),
      # After any earlier version, because what was brought together is still in this one.
      brought_together: Enum.any?(issue.results, &(&1.how == :merge))
    }
  end

  defp checked_by(%{how: :tests}), do: "the tests"
  defp checked_by(%{how: :merge}), do: "the merge"
  defp checked_by(result), do: result.member.name

  defp member_name(id), do: Repo.one!(from m in Member, where: m.id == ^id, select: m.name)

  # Everyone else who handed in work for the issue, in the order they first did.
  defp helped(issue, but) do
    Repo.all(
      from c in Change,
        join: m in Member,
        on: m.id == c.member_id,
        where: c.issue_id == ^issue.id and c.member_id != ^but,
        group_by: [m.id, m.name],
        order_by: min(c.inserted_at),
        select: m.name
    )
  end

  defp answers(issue, run) do
    # What someone was allowed to do is only theirs.
    for %{state: :answered} = q <- issue.questions,
        q.kind == :question or q.member_id == run.member_id,
        do: %{
          question: q.text,
          asked_by: if(q.automation, do: "an automation", else: q.member.name),
          about: if(q.kind == :command, do: Enum.join(q.words, " ")),
          answer: q.answer,
          by: if(q.answered_by, do: q.answered_by.name, else: "nobody in time, so your own")
        }
  end

  # What meetings about the issue settled, and those where it's still open.
  defp results(issue) do
    for m <- issue.meetings,
        do: %{
          title: m.title,
          ended: m.state == :ended,
          results: for(i <- m.items, do: %{point: i["text"], result: i["result"]})
        }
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
      # The end of the chat and the thread it answers in, with that thread marked.
      thread = thread(scope, run)
      in_thread = MapSet.new(thread, & &1.number)

      messages =
        (Enum.take(messages, -@most_messages) ++ thread)
        |> Enum.uniq_by(& &1.number)
        |> Enum.sort_by(& &1.number)
        |> Enum.map(&Map.put(spoken(&1), :in_thread, MapSet.member?(in_thread, &1.number)))

      {:ok,
       Map.merge(brief, %{
         chat: chat.name,
         purpose: chat.purpose,
         messages: messages,
         notes: about_message(brief, run, messages),
         has: its_issues(run)
       })
       |> Map.merge(to_propose(scope, run))}
    end
  end

  defp about_message(brief, run, messages) do
    text = messages |> Enum.filter(& &1.in_thread) |> Enum.map_join("\n", & &1.text)
    text = if text == "", do: List.last(messages, %{text: ""}).text, else: text
    notes(brief.job, Repo.get!(Space, run.space_id), text)
  end

  # The messages of the thread the mention is in that go into the brief: the top
  # message and its last replies, with the mention when it is older than those.
  defp thread(scope, run) do
    case Chats.thread(scope, run.chat_id, run.message_number) do
      {:ok, %{top: top, replies: replies}} -> [top | kept_replies(replies, run)]
      _ -> []
    end
  end

  defp kept_replies(replies, run) do
    kept = Enum.take(replies, -@most_thread)
    mention = Enum.find(replies, &(&1.number == run.message_number))

    replies =
      if mention && not Enum.any?(kept, &(&1.number == mention.number)),
        do: [mention | Enum.take(kept, -(@most_thread - 1))],
        else: kept

    Enum.sort_by(replies, & &1.number)
  end

  # What it needs to write down what they talk about as issues, if it may.
  defp to_propose(_scope, %{kind: kind}) when kind != :answer, do: %{can_propose: false}

  defp to_propose(scope, run) do
    case Policy.space(scope, :propose, run.space_id) do
      {:ok, _, space} ->
        open =
          Repo.all(
            from [issue: i] in Moves.query(),
              where: i.space_id == ^space.id and is_nil(i.finished_at),
              order_by: [desc: i.number],
              limit: 100
          )

        before =
          Repo.one(
            from p in Planning.before(run),
              where: p.state == :open,
              order_by: [desc: p.inserted_at],
              limit: 1
          )

        %{
          can_propose: true,
          workers: workers(run),
          open_issues: for(i <- open, do: %{ref: i.ref, title: i.title}),
          proposed: if(before, do: parts(before))
        }

      _ ->
        %{can_propose: false}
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

  ## Knowledge

  @doc """
  Looks for accepted knowledge in the space of the run, in any words. If there's nothing, people
  see what it looked for, so someone can write it down.
  """
  def look_up(scope, question) do
    run = run(scope)

    with {:ok, agent, space} <- Policy.space(scope, :read, run.space_id) do
      question = question |> Secrets.clean() |> Find.question()
      found = Find.find(space, question, [:accepted])
      entries = Enum.take(found.ranked, @most_entries)
      Find.used(entries, run.id)

      # Only then it's certain that nothing means the same.
      if entries == [] and found.vector do
        Log.write(space.id, fn ->
          {:ok, nil, Find.missed(space, agent, question, found.vector)}
        end)
      end

      {:ok, Enum.map(entries, &entry/1)}
    end
  end

  defp entry(entry) do
    %{
      title: entry.title,
      folder: entry.folder && entry.folder.path,
      text: entry.text
    }
  end

  @doc """
  Proposes an entry with a `title`, a `text` and the path of a `folder`, which can be empty.
  Nobody relies on it before it's accepted. If there is one like it already, the answer is
  `{:error, {:alike, title}}`, unless `anyway?`.
  """
  def propose_entry(scope, attrs, anyway?) do
    run = run(scope)

    with {:ok, _, space} <- Policy.space(scope, :post, run.space_id),
         {:ok, title} <- tidy(attrs.title, 200),
         {:ok, text} <- tidy(attrs.text, Entry.longest()),
         nil <- if(anyway?, do: nil, else: Find.like(space, title, text)) do
      folder = attrs.folder && Find.at(space, String.trim(attrs.folder))
      attrs = %{title: title, text: text, folder: folder && folder.id, issue: run.issue_id}
      Knowledge.create(scope, space.id, attrs)
    else
      %Entry{} = entry -> {:error, {:alike, entry.title}}
      error -> error
    end
  end

  ## What a role remembers

  @doc """
  Remembers something for every agent of its role, without anyone's approval. If there is a
  note like it already, the answer is `{:error, {:alike, note}}`, so it can correct that one,
  unless `anyway?`.
  """
  def remember(scope, text, anyway? \\ false) do
    run = run(scope)

    with {:ok, %{remember: true}} <- tools(scope),
         {:ok, agent, space} <- Policy.space(scope, :read, run.space_id),
         {:ok, text} <- tidy(text, Note.longest()),
         nil <- if(anyway?, do: nil, else: Memory.like(agent.job, space, text)) do
      Log.write(space.id, fn ->
        with {:ok, agent, space} <- Policy.space(scope, :read, space.id),
             do: Memory.add(space, agent, agent.job, text, run.issue_id && issue(run))
      end)
    else
      {:ok, _} -> {:error, :forbidden}
      %Note{} = note -> {:error, {:alike, Map.take(note, [:id, :text, :edits])}}
      error -> error
    end
  end

  @doc """
  Corrects a note of its role, that this one or another agent learned. `edits` is the one of
  the note in its brief. If someone else corrected it since, the answer is
  `{:error, {:changed, note}}`.
  """
  def correct_note(scope, id, text, edits) do
    run = run(scope)

    with {:ok, %{remember: true}} <- tools(scope),
         {:ok, text} <- tidy(text, Note.longest()),
         {:ok, note} <- its_note(scope, run, id) do
      # The history of a note is in the space where it was learned.
      result =
        Log.write(note.space_id, fn ->
          with {:ok, agent, _} <- Policy.space(scope, :read, run.space_id),
               do: Memory.correct(note, agent, text, edits)
        end)

      with {:error, :changed} <- result do
        now = Repo.get!(Note, note.id)
        {:error, {:changed, Map.take(now, [:id, :text, :edits])}}
      end
    else
      {:ok, _} -> {:error, :forbidden}
      error -> error
    end
  end

  defp its_note(scope, run, id) do
    with {:ok, agent, space} <- Policy.space(scope, :read, run.space_id),
         {:ok, id} <- Ecto.UUID.cast(id),
         %Note{} = note <- Repo.one(from n in Memory.usable(agent.job, space), where: n.id == ^id) do
      {:ok, note}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  @doc "The open issues that seem to be about the same as one of `parts`, as `{title, issue}`."
  def like_open(scope, parts) do
    run = run(scope)

    with {:ok, _, space} <- Policy.space(scope, :read, run.space_id) do
      open =
        from i in Issue, where: i.space_id == ^space.id and is_nil(i.finished_at), select: i.id

      found = closest_to(parts, open)
      issues = found |> Enum.map(&elem(&1, 1)) |> Moves.by_id()
      for {title, id} <- found, do: {title, short(issues[id])}
    end
  end

  defp closest_to([], _), do: []

  defp closest_to([part | parts], open) do
    case Meaning.of("#{part["title"]}\n#{part["text"]}") do
      # Without the model there is no use in asking for the others.
      nil ->
        []

      vector ->
        found =
          for {id, _} <- Meaning.closest(open, vector, Meaning.same(), 1), do: {part["title"], id}

        found ++ closest_to(parts, open)
    end
  end

  ## Artifacts

  @doc """
  Publishes a page as an artifact, with a `title`, what it's `about` and its `files`, a map from
  paths to what's in them. It's for the issue of the run, or for the answer that it gives in a
  chat. Says what is wrong in words, if it can't be published.
  """
  def publish(scope, attrs, files) do
    with_files(scope, files, fn agent, space, run, files ->
      Publishing.publish(space, agent, run, attrs, files)
    end)
  end

  @doc """
  Publishes the next version of an artifact that belongs to the agent. `from` is the version
  that it started with, and if that isn't the newest any more, the answer is
  `{:error, {:newer, version}}`. `files` change or add to those that are there, and those in
  `gone` are left out. `attrs` can have another `title` and `about`.
  """
  def change_artifact(scope, id, from, attrs, files, gone, note) do
    with {:ok, artifact} <- its_artifact(scope, id) do
      files = artifact.id |> Files.all(artifact.version) |> Map.drop(gone) |> Map.merge(files)

      with_files(scope, files, fn agent, _space, run, files ->
        case Repo.get!(Artifact, artifact.id) do
          %{removed_at: at} when at != nil -> {:error, :not_found}
          %{version: ^from} = now -> Publishing.change(now, agent, run, attrs, files, clean(note))
          %{version: newest} -> {:error, {:newer, newest}}
        end
      end)
    end
  end

  defp with_files(scope, files, fun) do
    run = run(scope)

    # What is wrong with the files is said before anyone has to wait for it.
    with {:ok, _, _} <- Policy.space(scope, :post, run.space_id),
         {:ok, files} <- Files.read(files) do
      Log.write(run.space_id, fn ->
        with {:ok, agent, space} <- Policy.space(scope, :post, run.space_id),
             do: fun.(agent, space, run, files)
      end)
    end
  end

  defp its_artifact(scope, id) do
    case artifact(scope, id) do
      {:ok, %{member_id: member} = artifact} when member == scope.member.id -> {:ok, artifact}
      {:ok, _} -> {:error, :not_yours}
      error -> error
    end
  end

  # An agent works in one space at a time, and takes nothing along from the others.
  defp artifact(scope, id) do
    run = run(scope)

    case Policy.record(scope, :read, Artifact, id) do
      {:ok, _, %{id: space}, %{removed_at: nil} = a} when space == run.space_id -> {:ok, a}
      {:error, :forbidden} -> {:error, :forbidden}
      _ -> {:error, :not_found}
    end
  end

  @doc "The newest artifacts of the space of the run."
  def artifacts(scope) do
    with {:ok, artifacts} <- Artifacts.list(scope, run(scope).space_id) do
      {:ok,
       for a <- Enum.take(artifacts, @most_artifacts) do
         %{
           id: a.id,
           title: a.title,
           about: a.about,
           version: a.version,
           by: a.member.name,
           yours: a.member_id == scope.member.id,
           issue: a.issue && a.issue.ref
         }
       end}
    end
  end

  @doc "The files of the newest version of an artifact, and what is in one of them."
  def read_artifact(scope, id, path) do
    with {:ok, a} <- artifact(scope, id) do
      files = for f <- Files.list(a.id, a.version), do: Map.put(f, :text, Files.text?(f.path))
      shown = path || Files.first()

      content =
        if Files.text?(shown),
          do: a.id |> Files.content(a.version, shown) |> cut(@longest_file)

      {:ok,
       %{
         title: a.title,
         about: a.about,
         version: a.version,
         files: files,
         file: shown,
         content: content
       }}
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

    if scope.member, do: Log.announce_step(scope.member.id)
    :ok
  end

  defp cut(nil, _), do: nil

  defp cut(text, most),
    do: if(String.length(text) > most, do: String.slice(text, 0, most) <> "…", else: text)

  @doc """
  Asks whether there is money for a request that costs at most `highest`, in millionths of a
  dollar, and sets that aside. Returns an id for `spent/2`, or `{:error, :no_money}` and
  whose it was: `:role`, `:space`, or `:part` if the agent got the work from another one,
  with some money.
  """
  def reserve(scope, highest) do
    run = run(scope)

    Repo.transact(fn ->
      # Others wait here, so two requests at once can't both use the last of it.
      Repo.one!(from s in Space, where: s.id == ^run.space_id, lock: "FOR NO KEY UPDATE")
      name = Repo.one!(from m in Member, where: m.id == ^run.member_id, select: m.job)
      role = Crew.hold(name)

      with {:ok, agent, space} <- Policy.space(scope, :read, run.space_id) do
        {settings, _} = Settings.newest(space)

        cond do
          not within_share?(run, agent, highest) ->
            {:error, {:no_money, :part}}

          Share.today(role) + highest > role.budget ->
            {:error, {:no_money, :role}}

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

  # The other things that an agent does for others are its own expense.
  defp within_share?(%{kind: :work} = run, agent, highest) do
    share = Share.governing(agent, Repo.get!(Issue, run.issue_id))
    share == nil or highest <= Share.left(share)
  end

  defp within_share?(_, _, _), do: true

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
        %{
          change
          | files: for(f <- change.files, do: Map.new(f, fn {k, v} -> {k, clean(v)} end)),
            paths: Enum.map(change.paths, &clean/1)
        }

    Issues.result(scope, issue.id, issue.turn, :passed, change)
  end

  defp clean(value) when is_binary(value), do: Secrets.clean(value)
  defp clean(value), do: value

  @doc """
  Says what an agent found when it checked an issue: `{:passed, summary}`, or
  `{:failed, problems}` with a list of texts. It only counts for what it looked at, so it
  says `{:error, :moved}` if that isn't what waits any more. That ends the run.
  """
  def reviewed(scope, {:passed, summary}),
    do: send_review(scope, {:passed, Secrets.clean(summary)})

  def reviewed(scope, {:failed, problems}),
    do: send_review(scope, {:failed, Enum.map(problems, &Secrets.clean/1)})

  defp send_review(scope, result) do
    %{kind: :review} = run = run(scope)
    Issues.result(scope, run.issue_id, run.turn, result)
  end

  @doc "Lets a person check the issue instead, and says why. That ends the run."
  def pass_on(scope, reason) do
    run = run(scope)

    with {:ok, reason} <- tidy(reason, 1_000) do
      Log.write(run.space_id, fn ->
        with {:ok, agent, space} <- Policy.space(scope, :review, run.space_id) do
          Run.finish(run.id, :finished)
          {issue, events} = Moves.ask_person(Moves.context(space, agent), issue(run), reason)
          {:ok, issue, events}
        end
      end)
    end
  end

  @doc """
  Hands parts of the issue to other agents. `parts` is like in `read_parts/2`, and each also
  names an agent role as its `"member"`, and how many `"dollars"` it can cost. An agent of that
  role gets it at once, and starts when there is a place.
  The agent keeps the issue and goes on when all of them are finished, so this ends the run.

  No person has to approve that: each part gets the same checks as any other issue, and the
  money comes out of what the agent has. Returns the parts, or `{:error, text}` that says
  what's wrong.
  """
  def hand_over(scope, parts) do
    run = run(scope)

    with {:ok, %{delegate: true}} <- tools(scope),
         {:ok, read} <- read_parts(scope, parts) do
      Log.write(run.space_id, fn ->
        # Its money can't be set aside twice, also not from another space.
        Crew.hold(scope.member.job)

        with {:ok, agent, space} <- Policy.space(scope, :delegate, run.space_id),
             {:ok, issue, _} <- held_issue(run),
             {:ok, read} <- with_money(read, parts, space, agent, issue) do
          Run.finish(run.id, :finished)
          with_events(Handing.hand_over(Moves.context(space, agent), issue, read))
        end
      end)
    else
      {:ok, _} -> {:error, :forbidden}
      error -> error
    end
  end

  defp with_money(read, parts, space, agent, issue) do
    able = for role <- Handing.helpers(space), do: AgentRole.key(role)
    most = Share.can_give(agent, issue)
    read = for {part, raw} <- Enum.zip(read, parts), do: Map.put(part, "budget", millionths(raw))
    wrong = Enum.find_index(read, &(&1["member"] not in able))
    poor = Enum.find_index(read, &(&1["budget"] < @least_money))

    cond do
      wrong ->
        {:error, "Issue #{wrong + 1}: member has to be one of helpers."}

      poor ->
        {:error, "Issue #{poor + 1}: dollars has to be a number, and at least 0.01."}

      read |> Enum.map(& &1["budget"]) |> Enum.sum() > most ->
        {:error, "You can hand over at most $#{in_dollars(most)} in all."}

      true ->
        {:ok, read}
    end
  end

  defp millionths(%{"dollars" => dollars}) when is_number(dollars) and dollars < 1_000_000,
    do: round(dollars * 1_000_000)

  defp millionths(_), do: 0

  @doc """
  The money that another agent gave with this part is used up, so that agent decides what
  happens now. That ends the run. The changes stay.
  """
  def used_up(scope) do
    give_back(
      scope,
      "The money that I got for this is used up. What I changed is still in the copy."
    )
  end

  @doc "Says that something on the checklist of the issue is done, by its text."
  def tick(scope, text), do: Issues.tick(scope, run(scope).issue_id, text, true)

  @doc """
  Reads issues that an agent wrote, see `Agentboard.Issues.Plan`. Returns `{:ok, parts}`, or
  `{:error, text}` that tells it what's wrong.
  """
  def read_parts(scope, parts) do
    run = run(scope)

    with {:ok, _, space} <- Policy.space(scope, :work, run.space_id) do
      parts |> clean_all() |> Plan.read(Making.workers(space))
    end
  end

  defp clean_all(%{} = map), do: Map.new(map, fn {k, v} -> {k, clean_all(v)} end)
  defp clean_all(list) when is_list(list), do: Enum.map(list, &clean_all/1)
  defp clean_all(value), do: clean(value)

  @doc """
  Proposes to split the issue into `parts`, and says why. A person decides about that, so it
  ends the run. Answers like `read_parts/2` if they can't be right.
  """
  def propose(scope, why, parts) do
    run = run(scope)

    with {:ok, why} <- why(why),
         {:ok, parts} <- read_parts(scope, parts),
         :ok <- if(length(parts) > 1, do: :ok, else: {:error, "One part isn't a split."}) do
      Log.write(run.space_id, fn ->
        with {:ok, agent, space} <- Policy.space(scope, :propose, run.space_id) do
          propose(Moves.context(space, agent), run, why, parts)
        end
      end)
    end
  end

  defp propose(c, %{kind: :plan} = run, why, parts) do
    case Planning.pending(%{id: run.issue_id}) do
      %{state: :asked, member_id: id} = plan when id == run.member_id ->
        Run.finish(run.id, :finished)
        with_events(Planning.made(c, plan, why, parts))

      _ ->
        {:error, :moved}
    end
  end

  defp propose(c, %{kind: :work} = run, why, parts) do
    with {:ok, issue, claim} <- held_issue(run),
         {:ok, _, _} = proposed <- Planning.propose(c, issue, claim, why, parts) do
      Run.finish(run.id, :finished)
      proposed
    end
  end

  defp why(text) do
    with {:error, _} <- tidy(text, @most_text),
         do: {:error, "Say why, in at most #{@most_text} letters."}
  end

  @doc """
  Asks someone, and ends the run. The agent goes on after the answer, which is then in its
  brief. `question` has:

    * `kind` - `:question`, `:command` or `:files`
    * `text` and `why`
    * `options` - the answers to pick from, the recommended one first. Only for a question
    * `words` - the command
    * `who` - the name of who should answer: a person, an agent or an agent role. Only for a
      question.
      Otherwise the agent that handed the work over, or the person who knows best

  Returns `{:ok, question}`, or `{:error, reason}` if that can't be asked.
  """
  def ask(scope, question) do
    run = run(scope)

    with {:ok, %{ask: can}} <- tools(scope),
         true <- question.kind in can || {:error, :forbidden},
         {:ok, text} <- tidy(question.text, 1_000),
         {:ok, options} <- options(question) do
      attrs = [
        kind: question.kind,
        text: text,
        why: question |> Map.get(:why, "") |> Secrets.clean() |> cut(@most_text),
        options: options,
        words: Map.get(question, :words, [])
      ]

      Log.write(run.space_id, fn ->
        with {:ok, agent, space} <- Policy.space(scope, :work, run.space_id),
             {:ok, issue, claim} <- held_issue(run),
             {:ok, to, came} <- who(agent, space, issue, question),
             c = Moves.context(space, agent),
             {:ok, question, event} <- Asking.ask(c, issue, claim, [{:to, to} | attrs]) do
          Run.finish(run.id, :finished)
          {:ok, question, [came, event]}
        end
      end)
    end
  end

  defp who(agent, space, _, %{kind: :question, who: name}) when is_binary(name) do
    asking = %Question{kind: :question, member_id: agent.id}
    able = Asking.people(space, :question) ++ Asking.agents(space, asking)
    called(able, agent, space, name)
  end

  # Only a person can allow something.
  defp who(_, space, issue, %{kind: :question}), do: {:ok, Handing.giver(space, issue), []}
  defp who(_, _, _, _), do: {:ok, nil, []}

  # Someone by name, or whoever has time of an agent role. Never the one who asks.
  defp called(members, agent, space, name) do
    role =
      Enum.find_value(Crew.let_in(space), fn {role, _} ->
        if AgentRole.called?(role, name) and role.model != nil, do: role
      end)

    name = name |> String.trim_leading("@") |> Member.normalize()

    cond do
      member = Enum.find(members, &(&1.name == name)) ->
        {:ok, member, []}

      role ->
        {member, came} = Crew.anyone(role, not: [agent.id])
        {:ok, member, came}

      true ->
        {:error, {:not_here, name}}
    end
  end

  @doc """
  Calls a meeting about the issue, and ends the run. The agent goes on after it, and what
  came of it is in its brief then. `with` are the names of the others, at least one agent. A
  person can come too. `items` is the agenda.
  """
  def call_meeting(scope, %{title: title, why: why, items: items, with: names}) do
    run = run(scope)

    with {:ok, %{meet: true}} <- tools(scope),
         {:ok, agenda} <-
           Flow.agenda(
             Secrets.clean(title),
             Secrets.clean(why),
             Enum.map(items, &Secrets.clean/1)
           ) do
      Log.write(run.space_id, fn ->
        with {:ok, agent, space} <- Policy.space(scope, :call_meetings, run.space_id),
             {:ok, issue, _} <- held_issue(run),
             {:ok, others, came} <- others(agent, space, names) do
          Run.finish(run.id, :finished)
          about = Map.merge(agenda, %{issue_id: issue.id, claim_id: run.claim_id})

          c = Moves.context(space, agent)
          {meeting, events} = Flow.call(c, [agent | others], about)
          {:ok, meeting, came ++ events}
        end
      end)
    else
      {:ok, _} -> {:error, :forbidden}
      error -> error
    end
  end

  defp others(agent, space, names) do
    able = Flow.able(space, agent)
    found = for name <- names, do: called(able, agent, space, name)

    case Enum.find(found, &match?({:error, _}, &1)) do
      nil ->
        others = found |> Enum.map(&elem(&1, 1)) |> Enum.uniq_by(& &1.id)
        came = Enum.flat_map(found, &elem(&1, 2))

        if Enum.any?(others, &(&1.kind == :agent)),
          do: {:ok, others, came},
          else: {:error, :no_other_agent}

      error ->
        error
    end
  end

  ## Questions, meetings and listening

  @doc "Answers the question of someone else. That ends the run."
  def advise(scope, text) do
    with {:ok, text} <- tidy(text, @most_advice) do
      on_question(scope, fn c, question, agent ->
        Asking.answered(c, Asking.issue(question), question, text, agent)
      end)
    end
  end

  @doc """
  Lets someone else answer instead, and says why: the agent that this one has its own work
  from, or a person. That ends the run.
  """
  def pass_question(scope, reason) do
    with {:ok, reason} <- tidy(reason, 1_000) do
      on_question(scope, fn c, question, agent ->
        Asking.to_above(c, Asking.issue(question), question, agent, reason)
      end)
    end
  end

  defp on_question(scope, fun) do
    %{kind: :advise} = run = run(scope)

    Log.write(run.space_id, fn ->
      with {:ok, agent, space} <- Policy.space(scope, :post, run.space_id),
           %{state: :open, to_id: id} = question when id == agent.id <-
             Repo.get!(Question, run.question_id) do
        Run.finish(run.id, :finished)
        with_events(fun.(Moves.context(space, agent), question, agent))
      else
        {:error, reason} -> {:error, reason}
        _ -> {:error, :moved}
      end
    end)
  end

  @doc """
  Uses the turn in a meeting, which ends the run: `:said` something, `:proposed` a result for
  the open point, or `:agreed` to the one that was proposed last, see
  `Agentboard.Meetings.Flow.say/5`.
  """
  def speak(scope, what, text) when what in [:said, :proposed, :agreed] do
    with {:ok, text} <-
           if(what == :agreed,
             do: {:ok, text |> Secrets.clean() |> cut(@most_advice)},
             else: tidy(text, @most_advice)
           ) do
      on_turn(scope, fn c, meeting, run ->
        if what == :agreed and meeting.proposal == nil,
          do: {:error, :no_proposal},
          else: {:ok, fn -> Flow.say(c, meeting, run.id, what, text) end}
      end)
    end
  end

  @doc "Lets a person decide about the open point of a meeting. That ends the run."
  def let_decide(scope, why) do
    with {:ok, why} <- tidy(why, @most_text),
         do: on_turn(scope, fn c, meeting, _ -> {:ok, fn -> Flow.ask(c, meeting, why) end} end)
  end

  defp on_turn(scope, fun) do
    %{kind: :turn} = run = run(scope)

    Log.write(run.space_id, fn ->
      with {:ok, agent, space} <- Policy.space(scope, :post, run.space_id),
           %{turn: turn, state: :open} = meeting when turn == run.turn <-
             Flow.read(run.meeting_id),
           {:ok, go} <- fun.(Moves.context(space, agent), meeting, run) do
        Run.finish(run.id, :finished)
        with_events(go.())
      else
        {:error, reason} -> {:error, reason}
        _ -> {:error, :moved}
      end
    end)
  end

  @doc """
  Says something without being mentioned, under the last message it read. That ends the run.
  Not if someone else said something in the meantime, or if it did too often today.
  """
  def speak_up(scope, text) do
    %{kind: :listen} = run = run(scope)

    with {:ok, agent, space} <- Policy.space(scope, :speak_up, run.space_id),
         {:ok, chat} <- Chats.get(scope, run.chat_id),
         true <-
           (chat.speak_up and may_speak_up?(AgentRole.get(agent.job), space)) ||
             {:error, :forbidden},
         true <- last_message(chat).number == run.message_number || {:error, :moved},
         {:ok, _} <-
           Chats.speak_up(scope, chat.id, run.id, Secrets.clean(text), run.message_number),
         do: quietly_done(run)
  end

  @doc "It has nothing to add. That ends the run, and nobody sees more than its log."
  def stay_silent(scope), do: quietly_done(run(scope))

  defp quietly_done(run) do
    Run.finish(run.id, :finished)
    Log.announce_runs()
    :ok
  end

  defp options(%{kind: :question, options: options}) do
    tidy = for o <- options, {:ok, text} <- [tidy(o, 300)], do: text

    if length(tidy) == length(options) and length(tidy) <= 6,
      do: {:ok, tidy},
      else: {:error, :invalid}
  end

  defp options(%{kind: :command}), do: {:ok, ~w(once always no)}
  defp options(_), do: {:ok, ~w(yes no)}

  @doc """
  What a run for `:tests` or a `:merge` is about: the `issue`, its `commit`, who made it,
  the others who handed in work for it as `helped`, the `prefix` of the project, and the
  command that runs the `tests`, or `nil`.
  """
  def brief_task(scope) do
    run = run(scope)
    issue = issue(run)
    space = Repo.get!(Space, run.space_id)
    {settings, _} = Settings.newest(space)
    change = Moves.handed_in(issue)

    if run.state == :running and change != nil do
      {:ok,
       %{
         kind: run.kind,
         prefix: space.prefix,
         issue: %{id: issue.id, ref: issue.ref, title: issue.title},
         commit: change.commit,
         by: member_name(change.member_id),
         helped: helped(issue, change.member_id),
         tests: if(settings.tests != "", do: settings.tests)
       }}
    else
      {:error, :moved}
    end
  end

  @doc """
  Says how a run for `:tests` or a `:merge` went, and ends it:

    * `{:tested, problems}` - the list is empty if the tests passed
    * `{:merged, commit}` - the commit on the main branch
    * `{:not_merged, problems}`
  """
  def done(%Scope{member: nil} = scope, result) do
    run = run(scope)

    Log.write(run.space_id, fn ->
      issue = issue(run)
      c = Moves.context(Repo.get!(Space, run.space_id), nil)

      cond do
        {issue.turn, issue.waiting} != {run.turn, run.kind} -> {:error, :moved}
        not Run.finish(run.id, :finished) -> {:error, :moved}
        true -> finished(c, issue, run.kind, result)
      end
    end)
  end

  defp finished(c, issue, :tests, {:tested, problems}),
    do: with_events(Moves.tested(c, issue, tidy_problems(problems)))

  defp finished(c, issue, :merge, {:merged, commit}),
    do: with_events(Moves.merged(c, issue, commit))

  defp finished(c, issue, :merge, {:not_merged, [_ | _] = problems}),
    do: with_events(Moves.not_merged(c, issue, tidy_problems(problems)))

  defp with_events({issue, events}), do: {:ok, issue, events}

  defp tidy_problems(problems), do: for(p <- problems, do: p |> Secrets.clean() |> cut(5_000))

  @doc "Gives the issue back, and says why. That ends the run."
  def give_back(scope, reason) do
    run = run(scope)

    with {:ok, reason} <- tidy(reason, 10_000),
         {:ok, _} <- Issues.write(scope, run.issue_id, reason),
         do: Issues.release(scope, run.issue_id)
  end

  @doc """
  Answers in the chat where the agent was mentioned, in the thread it was mentioned
  in or under the message when that was a top message. That ends the run. With
  `draft`, as `{why, parts}`, it proposes these issues, for a person to approve.
  """
  def answer(scope, text, draft \\ nil) when is_binary(text) do
    run = run(scope)

    with {:ok, _} <-
           Chats.post(scope, run.chat_id, run.id, Secrets.clean(text), run.message_number),
         {:ok, _} <- draft(scope, run, draft) do
      Run.finish(run.id, :finished)
      Log.announce_runs()
      :ok
    end
  end

  defp draft(_scope, _run, nil), do: {:ok, nil}

  # Whoever mentioned it decides, if they may.
  defp draft(scope, run, {why, parts}) do
    with {:ok, why} <- why(why),
         {:ok, parts} <- read_parts(scope, parts) do
      Log.write(run.space_id, fn ->
        with {:ok, agent, space} <- Policy.space(scope, :propose, run.space_id) do
          asked =
            Repo.one(
              from e in Event,
                where: e.space_id == ^space.id and e.number == ^run.message_number,
                select: e.actor_id
            )

          people = Asking.people(space, :question)

          case Enum.find(people, List.first(people), &(&1.id == asked)) do
            nil -> {:error, :nobody}
            to -> with_events(Planning.draft(Moves.context(space, agent), run, to.id, why, parts))
          end
        end
      end)
    end
  end

  @doc """
  Ends a run that can't go on: `:failed` or `:paused`, with a reason in words. After
  #{@most_failures} failures in a row the agent gives the issue back, or a person checks it
  or answers instead, nobody waits for its plan any more, or the next one speaks.
  """
  def give_up(scope, state, reason) when state in [:failed, :paused] do
    run = run(scope)
    reason = reason |> Secrets.clean() |> cut(1_000)

    Log.write(run.space_id, fn ->
      if Run.finish(run.id, state, reason) do
        space = Repo.get!(Space, run.space_id)
        body = %{"reason" => reason, "run" => "#{run.kind}"}
        c = Moves.context(space, scope.member)
        issue = run.issue_id && issue(run)

        event =
          cond do
            issue -> [Moves.event(c, issue, "run.#{state}", body)]
            # Nobody waited for anything.
            run.kind == :listen -> []
            true -> [{run.member_id, "run.#{state}", body}]
          end

        {:ok, :ended, event ++ after_failure(c, %{run | reason: reason}, state)}
      else
        {:unchanged, :ended}
      end
    end)

    Log.announce_runs()
    :ok
  end

  # The program tries again by itself, see `task_rested?/1`.
  defp after_failure(_c, %{member_id: nil}, _state), do: []
  # Nobody's work waits for what it says in a chat.
  defp after_failure(_c, %{kind: kind}, _state) when kind in [:answer, :listen], do: []

  defp after_failure(c, run, :failed) do
    if length(failures(run)) < @most_failures,
      do: [],
      else: TakeOver.events(c, run, run.reason)
  end

  defp after_failure(_c, _run, _state), do: []

  defp run(scope), do: Repo.get!(Run, scope.run_id)

  defp issue(run), do: Moves.get!(run.issue_id)

  # The issue of a run for work, as long as its agent has it.
  defp held_issue(run) do
    issue = issue(run)

    case Moves.holder(issue) do
      %{claim: %{id: id} = claim} when id == run.claim_id -> {:ok, issue, claim}
      _ -> {:error, :forbidden}
    end
  end

  # What an agent wrote, without secrets.
  defp tidy(text, most), do: text |> Secrets.clean() |> Words.tidy(most)
end
