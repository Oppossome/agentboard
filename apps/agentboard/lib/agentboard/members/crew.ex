defmodule Agentboard.Members.Crew do
  @moduledoc """
  The agents of a role, and who of them does something. Nobody adds an agent by hand: a free
  one goes first, and if there is none, a new one is added, up to the limit of the role.
  They stay members, so the history says who did what.

  Like `Agentboard.Issues.Moves` it doesn't ask policy. What changes something expects to run
  inside `Agentboard.Events.Log`, and returns events.

  Only those that work count for the limit, and not what they do beside their work, see
  `Agentboard.Runs.Run.beside/0`. One that waits for an answer or for a part leaves its place
  to others. Otherwise all of them could wait for a part that nobody may start on.
  """
  import Ecto.Query
  alias Agentboard.Issues.{Claim, Handing, Issue, Moves, Order, Plan}
  alias Agentboard.Members.{AgentRole, Member}
  alias Agentboard.{Repo, Workflow}
  alias Agentboard.Runs.{Run, Runner, Share}
  alias Agentboard.Spaces.Settings

  # After so many agents of a role gave an issue back, somebody has to look at it.
  @most_tries 3

  ## Where they may work

  @doc "The roles that a space lets in, the first one first, each with how many may work `here`."
  def let_in(space) do
    Repo.all(
      from r in AgentRole,
        join: l in "space_agent_roles",
        on: l.role == r.name,
        where: l.space_id == type(^space.id, :binary_id),
        order_by: [l.inserted_at, r.inserted_at],
        select: {r, l.most}
    )
    |> Enum.map(fn {role, here} -> {AgentRole.load(role), here} end)
  end

  @doc "How many of a role may work in a space at once, or `nil` if it isn't let in."
  def most(role, space) do
    here =
      Repo.one(
        from l in "space_agent_roles",
          where: l.space_id == type(^space.id, :binary_id) and l.role == ^role.name,
          select: {l.most}
      )

    with {here} <- here, do: min(here || role.most, role.most)
  end

  @doc "How many of a role work right now, everywhere or in one space."
  def working(role, space \\ nil) do
    query =
      from r in Run.at_work(),
        join: m in assoc(r, :member),
        where: m.job == ^role.name

    Repo.aggregate(if(space, do: where(query, [r], r.space_id == ^space.id), else: query), :count)
  end

  @doc """
  Why no agent of a role ever starts on something in a space, or `nil` if one does. A person
  has to change that, or wait for tomorrow. `for` is the type of the stage: whoever works
  needs files, and whoever checks only reads them.

    * `:unknown` - there is no such role
    * `:not_let_in`, `:no_model`, `:no_files`, `:no_money`
    * `:paused`, everywhere, or `:paused_here`
  """
  def lacks(name, space, type) when is_binary(name) or is_nil(name) do
    case AgentRole.get(name) do
      nil -> :unknown
      role -> lacks(role, space, type)
    end
  end

  def lacks(role, space, type) do
    most = most(role, space)

    cond do
      most == nil -> :not_let_in
      role.model == nil -> :no_model
      role.most == 0 -> :paused
      most == 0 -> :paused_here
      type == :work and not files?(role, space) -> :no_files
      Share.today(role) >= role.budget -> :no_money
      true -> nil
    end
  end

  @doc """
  The same for work on issues, with one more reason: `:no_money_here`, if the space has nothing
  left for today.
  """
  def held_up(name, space),
    do: lacks(name, space, :work) || if(not Share.afford?(space), do: :no_money_here)

  defp files?(role, space),
    do: :files in role.allows and elem(Settings.newest(space), 0).files

  @doc "Whether no more of a role may start right now, `:everywhere` or `:here`, or `nil`."
  def full(role, space) do
    cond do
      working(role) >= role.most -> :everywhere
      working(role, space) >= (most(role, space) || 0) -> :here
      true -> nil
    end
  end

  @doc """
  Keeps others from starting one of this role, until the transaction ends. `pick/2` and
  `anyone/2` do it by themselves. Whoever checks something about its agents first calls this
  before.
  """
  def hold(name) do
    from(r in AgentRole, where: r.name == ^name, lock: "FOR NO KEY UPDATE")
    |> Repo.one!()
    |> AgentRole.load()
  end

  ## What waits for them

  @doc "The name of the role that takes an issue which is Ready, or `nil` if people do."
  def wanted(issue, flow) do
    case Workflow.first_work(flow) do
      _ when issue.agent_role != nil -> issue.agent_role
      %{who: :agent, job: name} -> name
      _ -> nil
    end
  end

  @doc """
  The issues that agents could take in these spaces, a query, as `{role, issue}` with the name
  of the role. The most urgent first, and of those the oldest.
  """
  def waiting(spaces) do
    issues =
      Repo.all(
        from [issue: i] in Moves.query(),
          join: s in subquery(spaces),
          on: s.id == i.space_id,
          where: is_nil(i.finished_at) and is_nil(i.for_id),
          where:
            i.id not in subquery(from c in Claim, where: is_nil(c.ended_at), select: c.issue_id),
          where: i.id not in subquery(Order.waiting()),
          order_by: [i.priority, i.inserted_at, i.number],
          preload: :space
      )

    flows =
      for %{space: space} <- Enum.uniq_by(issues, & &1.space_id),
          into: %{},
          do: {space.id, elem(Settings.newest(space), 0).workflow}

    came_in = Moves.flows(issues)

    for issue <- issues,
        Moves.stage(issue, came_in).type == :wait,
        name = wanted(issue, flows[issue.space_id]),
        do: {name, issue}
  end

  @doc "The ids of those who had an issue, unless they proposed to split it. It's for others now."
  def had(issue), do: Repo.all(from c in gave_up([issue.id]), distinct: true, select: c.member_id)

  @doc """
  Why no agent of a role takes an issue by itself, although it's for this role: a person took
  it from one, which is `:stopped`, or so many gave it back, which is `:tried`. Somebody has to
  want the role for it again. `nil` if they do take it. Whoever asks about many issues gets
  their `tries/1` first.
  """
  def off(issue, name, tries \\ nil) do
    stopped = issue.role_stopped_at

    cond do
      stopped && DateTime.after?(stopped, issue.role_asked_at || issue.inserted_at) -> :stopped
      Map.get(tries || tries([issue.id]), {issue.id, name}, 0) >= @most_tries -> :tried
      true -> nil
    end
  end

  @doc "How many agents of each role gave these issues back, by the id and the name of the role."
  def tries(ids) do
    Repo.all(
      from c in gave_up(ids),
        join: i in assoc(c, :issue),
        join: m in assoc(c, :member),
        where: c.inserted_at >= coalesce(i.role_asked_at, i.inserted_at),
        group_by: [c.issue_id, m.job],
        select: {{c.issue_id, m.job}, count(c.member_id, :distinct)}
    )
    |> Map.new()
  end

  defp gave_up(ids) do
    split =
      from p in Plan, where: p.state == :approved and not is_nil(p.claim_id), select: p.claim_id

    from c in Claim, where: c.issue_id in ^ids and c.id not in subquery(split)
  end

  ## Who does it

  @doc "The agents of a role, the first one first. Not those whose account is closed."
  def agents(role) do
    Repo.all(
      from m in Member, where: m.kind == :agent and m.job == ^role.name and is_nil(m.closed_at)
    )
    |> Enum.sort_by(&number/1)
  end

  @doc "For sorting: `engineer-10` comes after `engineer-9`."
  def number(member) do
    case Regex.run(~r/\A(.*?)-?(\d*)\z/, member.name) do
      [_, name, ""] -> {name, 0}
      [_, name, number] -> {name, String.to_integer(number)}
    end
  end

  @doc """
  One that has nothing to do, or a new one if fewer have something to do than may work.
  Returns `{member, events}`, or `nil`. Not those with these ids. Whoever knows that there is
  a place right now says so with `place?`, and always gets one.
  """
  def free(role, not_these \\ [], place? \\ false) do
    all = agents(role)
    free(role, all, load(all), not_these, place?)
  end

  defp free(role, all, load, not_these, place?) do
    free =
      all
      |> Enum.filter(
        &(load[&1.id].now == 0 and load[&1.id].stuck == 0 and &1.id not in not_these)
      )
      # One that waits for a check of its work can start on more, but others go first.
      |> Enum.min_by(&load[&1.id].handed_in, fn -> nil end)

    cond do
      free -> {free, []}
      place? or Enum.count(all, &(load[&1.id].now > 0)) < role.most -> added(role)
      true -> nil
    end
  end

  @doc """
  Whoever does something that can't wait for a place, such as a part or a check. One in
  `first` if there is one, then one from `free/2`, and then whoever has the least to do.
  """
  def pick(role, opts \\ []) do
    hold(role.name)
    not_these = opts[:not] || []
    all = agents(role)
    able = Enum.reject(all, &(&1.id in not_these))

    if first = first_of(able, opts[:first]) do
      {first, []}
    else
      load = load(all)

      cond do
        free = free(role, all, load, not_these, false) -> free
        able == [] -> added(role)
        true -> {least_loaded(able, load), []}
      end
    end
  end

  @doc """
  Someone of a role who can answer or say something. That goes on beside their work. One in
  `first` if there is one, and never one in `not`.
  """
  def anyone(role, opts \\ []) do
    hold(role.name)
    able = Enum.reject(agents(role), &(&1.id in (opts[:not] || [])))

    cond do
      first = first_of(able, opts[:first]) -> {first, []}
      able == [] -> added(role)
      true -> {least_loaded(able, load(able)), []}
    end
  end

  defp first_of(able, ids),
    do: Enum.find_value(ids || [], fn id -> Enum.find(able, &(&1.id == id)) end)

  defp least_loaded(agents, load),
    do: Enum.min_by(agents, &(load[&1.id].now + load[&1.id].stuck))

  @doc "The roles in a space that could do something, but have no agents yet, because none was needed."
  def nobody_yet(space) do
    for {role, _} <- let_in(space), lacks(role, space, nil) == nil, agents(role) == [], do: role
  end

  @doc "A member as it is, and for a role someone who can answer, with the events of that."
  def someone(%AgentRole{} = role), do: anyone(role)
  def someone(%Member{} = member), do: {member, []}

  # By the id of an agent: how many things it could go on with `now`, how many are `stuck`,
  # because it waits for others, and how many were `handed_in`.
  defp load(agents) do
    ids = Enum.map(agents, & &1.id)

    held =
      Repo.all(
        from c in Claim,
          join: i in assoc(c, :issue),
          join: s in assoc(i, :space),
          where: c.member_id in ^ids and is_nil(c.ended_at) and is_nil(i.finished_at),
          select:
            {c.member_id, s.prefix, i.waiting,
             i.id in subquery(Order.held()) or i.id in subquery(Handing.unfinished()) or
               i.id in subquery(Plan.pending_issues())}
      )

    projects = if held == [], do: [], else: Enum.flat_map(Runner.alive(), & &1.projects)

    held =
      for {id, prefix, waiting, stuck?} <- held do
        cond do
          waiting != nil -> {id, :handed_in}
          # Where no runner has the project, it can't go on either.
          stuck? or (projects != [] and prefix not in projects) -> {id, :stuck}
          true -> {id, :now}
        end
      end

    others =
      for {query, what} <- [
            {from(r in Run.at_work(), where: r.member_id in ^ids, select: r.member_id), :running},
            {from(i in Issue,
               where: i.reviewer_id in ^ids and i.waiting == :review,
               select: i.reviewer_id
             ), :now},
            {from(p in Plan,
               where: p.member_id in ^ids and p.state == :asked,
               select: p.member_id
             ), :now},
            {from(i in Issue,
               where: i.for_id in ^ids and is_nil(i.finished_at),
               select: i.for_id
             ), :stuck}
          ],
          id <- Repo.all(query),
          do: {id, what}

    counts = Enum.frequencies(held ++ others)

    Map.new(ids, fn id ->
      count = &Map.get(counts, {id, &1}, 0)
      # What it runs is one of those things, except at the very end.
      {id,
       %{
         now: max(count.(:now), count.(:running)),
         stuck: count.(:stuck),
         handed_in: count.(:handed_in)
       }}
    end)
  end

  # Its name is never used again, also after its account is closed.
  defp added(role) do
    names = Repo.all(from m in Member, where: like(m.name, ^"#{role.slug}-%"), select: m.name)

    last =
      for name <- names,
          [_, number] <- [Regex.run(~r/\A#{role.slug}-(\d{1,6})\z/, name)],
          reduce: 0,
          do: (last -> max(last, String.to_integer(number)))

    name = "#{role.slug}-#{last + 1}"
    member = Repo.insert!(%Member{kind: :agent, name: name, job: role.name})
    {member, [{nil, "agent.came", %{"member" => name, "role" => role.name}}]}
  end

  @doc "The ids of the spaces that let a role in, as a query."
  def space_ids(name),
    do: from(l in "space_agent_roles", where: l.role == ^name, select: l.space_id)
end
