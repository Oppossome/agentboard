defmodule Agentboard.Issues.Moves do
  @moduledoc """
  How an issue gets from one stage to the next. Other apps can't use this module: it
  doesn't ask policy, and expects to run inside `Agentboard.Events.Log`.

  Each function returns the issue and the events, in order. A `stage.entered` event is
  the only way into a stage.

  Between Ready and Done an issue always has a holder. When it gets to a stage for work of
  another agent role, or of people, it goes on to one of those, see `right_holder/3`.

  Work that was handed in as a commit isn't finished before that is in the project. Only
  the runner does that, so the issue waits for it in its last stage, see `merged/2`.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Members.{AgentRole, Crew, Member}

  alias Agentboard.Issues.{
    Asking,
    Change,
    Claim,
    Expiry,
    Issue,
    Notice,
    Order,
    Passing,
    Planning,
    Question
  }

  alias Agentboard.Issues.{Result, WaitAlarm}
  alias Agentboard.Meetings.{Flow, Meeting}
  alias Agentboard.{Policy, Repo, Workflow, Workflows}
  alias Agentboard.Runs.Run
  alias Agentboard.Spaces.{Settings, Space}

  @claim_days 7
  # How often work may fail to fit into the project before a person is asked.
  @most_merges 3

  # Who did what nobody in particular did.
  @nobody %{id: nil, kind: nil}

  def claim_days, do: @claim_days

  @doc "What moving needs to know. Only valid inside one transaction."
  def context(space, actor) do
    {settings, version} = Settings.newest(space)
    context(space, actor, settings, version)
  end

  def context(space, actor, settings, version) do
    %{
      space: space,
      # Nobody did it, when it was the program itself.
      actor: actor || @nobody,
      settings: settings,
      flow: settings.workflow,
      version: version,
      required: Workflows.required()
    }
  end

  @doc "The same, for what nobody in particular did. Then the history names nobody."
  def nobody(c), do: %{c | actor: @nobody}

  @doc "Issues with their name, such as AB-12."
  def query do
    from i in Issue,
      as: :issue,
      join: s in assoc(i, :space),
      as: :space,
      select_merge: %{ref: fragment("? || '-' || ?::text", s.prefix, i.number)}
  end

  @doc "One issue as it is now, with its name."
  def get!(id), do: Repo.get!(query(), id)

  @doc "A record of this kind, if it's in this space, or `nil`. The id can be anything."
  def in_space(schema, space, id) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      Repo.one(from x in schema, where: x.id == ^id and x.space_id == ^space.id)
    else
      :error -> nil
    end
  end

  @doc "The issues with these ids, by id. `nil` can be among the ids."
  def by_id(ids) do
    case Enum.uniq(for id <- ids, id != nil, do: id) do
      [] -> %{}
      ids -> Map.new(Repo.all(from [issue: i] in query(), where: i.id in ^ids), &{&1.id, &1})
    end
  end

  @doc "How many issues are in each stage of a space, finished ones too."
  def counts(space) do
    Map.new(
      Repo.all(
        from i in Issue,
          where: i.space_id == ^space.id,
          group_by: i.stage,
          select: {i.stage, count()}
      )
    )
  end

  @doc "The stage an issue is in, as it was when the issue came in."
  def stage(issue) do
    Workflow.stage(
      Settings.at_version(issue.space_id, issue.settings_version).workflow,
      issue.stage
    )
  end

  @doc "The same for one of many, whose `flows/1` were read once."
  def stage(issue, flows), do: Workflow.stage(flow_of(issue, flows), issue.stage)

  @doc "The workflows that these issues came in with, for `stage/2` and `flow_of/2`."
  def flows(issues) do
    for {space_id, version} = key <- Enum.uniq(Enum.map(issues, &came_in/1)),
        into: %{},
        do: {key, Settings.at_version(space_id, version).workflow}
  end

  def flow_of(issue, flows), do: flows[came_in(issue)]

  defp came_in(issue), do: {issue.space_id, issue.settings_version}

  @doc "Which of these issues, as ids, were sent back the last time that someone checked them."
  def sent_back(ids) do
    Repo.all(
      from r in Result,
        where: r.issue_id in ^ids,
        distinct: r.issue_id,
        order_by: [r.issue_id, desc: r.inserted_at],
        select: {r.issue_id, r.passed or r.skipped}
    )
    |> Enum.reject(&elem(&1, 1))
    |> MapSet.new(&elem(&1, 0))
  end

  def event(c, issue, kind, body \\ %{}) do
    body =
      Map.merge(%{"ref" => issue.ref, "number" => issue.number, "title" => issue.title}, body)

    {c.actor.id, kind, body, [issue.id]}
  end

  @doc "What was handed in as this version, if that was files."
  def handed_in(issue) do
    Repo.one(newest_change(issue))
  end

  defp newest_change(issue) do
    from c in Change,
      where: c.issue_id == ^issue.id and c.version == ^issue.version,
      order_by: [desc: c.inserted_at],
      limit: 1
  end

  # Without its files, which can be large.
  defp commit(issue), do: Repo.one(from c in newest_change(issue), select: c.commit)

  @doc """
  What kind of work it is, for the workflow: the one that someone chose, and `"touch"` if
  it changes files that have to do with logins or permissions.
  """
  def kinds(c, issue) do
    paths =
      Repo.one(
        from x in Change,
          where: x.issue_id == ^issue.id,
          order_by: [desc: x.inserted_at],
          limit: 1,
          select: x.paths
      ) || []

    touches? =
      Enum.any?(paths, fn path ->
        path = String.downcase(path)
        Enum.any?(c.settings.touch, &String.contains?(path, &1))
      end)

    if touches?, do: [to_string(issue.kind), "touch"], else: [to_string(issue.kind)]
  end

  ## Claims

  def holder(issue),
    do:
      Repo.one(
        from c in open_claim(issue), join: m in assoc(c, :member), select: %{claim: c, member: m}
      )

  defp open_claim(issue),
    do: from(c in Claim, where: c.issue_id == ^issue.id and is_nil(c.ended_at))

  @doc "Gives a free issue to a member, who starts in the first stage where someone works."
  def take(c, issue, member) do
    stage = Workflow.first_work(c.flow)
    insert_claim(issue, member, c.actor.id)

    # Someone wanted this one, so the later stages of its work are for that role too.
    issue =
      if member.kind == :agent and stage.job != member.job,
        do: issue |> change(agent_role: member.job) |> Repo.update!(),
        else: issue

    enter(c, issue, stage)
  end

  defp insert_claim(issue, member, by_id) do
    last = Repo.one(from x in Claim, where: x.issue_id == ^issue.id, select: max(x.number)) || 0

    Repo.insert!(%Claim{issue_id: issue.id, member_id: member.id, by_id: by_id, number: last + 1})
  end

  # Whoever has it keeps it, if the stage is theirs. Otherwise it goes to someone of the role
  # that the stage names, first to one who had it before, or to a person. A person who has it
  # keeps it, because people can do the work of an agent too. Returns events.
  defp right_holder(c, issue, stage) do
    %{member: holder, claim: claim} = holder(issue)
    name = if stage.who == :agent, do: issue.agent_role || stage.job

    cond do
      stage(issue).type == :wait or issue.stage == stage.id -> []
      holder.kind == :person or holder.job == name -> []
      true -> pass_to(c, issue, stage, claim, next_holder(c, issue, claim, name))
    end
  end

  defp next_holder(c, issue, claim, name) do
    # At the limit, or without money for today, it waits for one of them.
    if name != nil and
         Crew.lacks(name, c.space, :work) in [nil, :no_money, :paused, :paused_here],
       do: Crew.pick(AgentRole.get(name), first: Crew.had(issue)),
       else: {Asking.whom(nobody(c), issue, claim, :question), []}
  end

  defp pass_to(_c, _issue, _stage, _claim, {nil, _}), do: []

  defp pass_to(c, issue, stage, claim, {member, came}) do
    end_claim(issue)
    insert_claim(issue, member, claim.by_id)
    if member.kind == :person, do: notify(member.id, issue, "yours", %{"stage" => stage.name})
    came ++ [event(nobody(c), issue, "issue.passed_to", %{"member" => member.name})]
  end

  @doc """
  Gives an issue that someone has to another member, who goes on with it in the same stage.
  Returns events.
  """
  def hand_to(c, issue, member) do
    %{claim: claim} = holder(issue)
    passed = pass_to(c, issue, stage(issue), claim, {member, []})
    renew(Repo.one!(open_claim(issue)))
    passed
  end

  @doc "Issues that someone wanted a role for, which isn't let in any more."
  def not_for(space, role) do
    Repo.update_all(
      from(i in Issue, where: i.space_id == ^space.id and i.agent_role == ^role.name),
      set: [agent_role: nil]
    )
  end

  @doc "Starts the time of a claim again."
  def renew(claim) do
    until = DateTime.add(DateTime.utc_now(), @claim_days, :day)
    claim = claim |> change(until: until) |> Repo.update!()
    Expiry.plan(claim)
    claim
  end

  @doc """
  Puts an issue back in Ready. What was written and found stays with it. If an agent passed it
  to another role, it goes back to that agent instead.
  """
  def release(c, issue) do
    case Passing.back_to(c.space, issue) do
      nil -> enter(c, issue, hd(c.flow.stages))
      member -> Passing.give_back(c, issue, member)
    end
  end

  @doc """
  Keeps other agents from taking an issue by themselves, that a person took from one. If someone
  else has it now, such as whoever handed it over, nothing changes.
  """
  def stop_role(%{actor: %{kind: :person}}, issue) do
    if holder(issue) do
      issue
    else
      now = DateTime.utc_now()
      Repo.update_all(from(i in Issue, where: i.id == ^issue.id), set: [role_stopped_at: now])
      %{issue | role_stopped_at: now}
    end
  end

  def stop_role(_, issue), do: issue

  @doc "Stops the time of a claim, while someone else has to act. So nobody loses an issue then."
  def stop_time(issue), do: Repo.update_all(open_claim(issue), set: [until: nil])

  @doc "Starts that time again when the holder can go on, after an answer or a meeting."
  def go_on(%{id: id}) do
    issue = Repo.get!(Issue, id)

    with %{waiting: nil, finished_at: nil} <- issue,
         %{claim: claim} <- holder(issue),
         false <- Order.held?(issue) or Passing.open_parts?(issue),
         do: renew(claim)
  end

  # Whoever works on it stops at once, unless their run ended because of what they did.
  defp end_claim(issue) do
    Run.stop(issue)
    Repo.update_all(open_claim(issue), set: [ended_at: DateTime.utc_now(), until: nil])
  end

  ## Entering a stage

  @doc "Puts an issue in a stage, and starts what that stage does."
  def enter(c, issue, stage, automation \\ nil) do
    came_from = stage(issue).type
    # Whoever passed it on doesn't get it back any more.
    issue = Passing.forget(issue)
    # What was about the stage it was in is over.
    Run.stop_checks(issue)
    Asking.withdraw(issue)
    Planning.withdraw(issue)

    changes = %{
      stage: stage.id,
      settings_version: c.version,
      turn: issue.turn + 1,
      waiting: nil,
      reviewer_id: nil,
      passed_on_by_id: nil,
      for_id: nil
    }

    {changes, body, came} =
      case stage.type do
        :wait ->
          end_claim(issue)
          {changes, %{}, []}

        :work ->
          passed = right_holder(c, issue, stage)
          renew(Repo.one!(open_claim(issue)))
          {changes, %{}, passed}

        :check ->
          stop_time(issue)
          # Moved there by someone who changed the workflow, it's a version too.
          new? = came_from != :check and not Map.get(c, :handed_in, false)
          version = if new?, do: issue.version + 1, else: issue.version

          {check, body, came} =
            start_check(c, %{issue | version: version, waiting: nil}, stage, automation)

          check = Map.put(check, :version, version)
          {Map.merge(changes, check), Map.put(body, "version", version), came}

        :done ->
          end_claim(issue)
          done = %{finished_at: DateTime.utc_now(), dropped: c[:dropped]}
          ended = for key <- [:dropped, :split], c[key], into: %{}, do: {"#{key}", true}
          {Map.merge(changes, done), ended, []}
      end

    issue = issue |> change(changes) |> Repo.update!()
    tell(c, issue, :enter, stage)
    if fitting(c, :wait, stage, issue, [:tell, :ask, :meet]) != [], do: WaitAlarm.plan(issue)

    body =
      Map.merge(body, %{"stage" => stage.id, "name" => stage.name, "type" => "#{stage.type}"})

    # Others may have waited for it. What is true of this issue isn't of them.
    plain = Map.drop(c, [:dropped, :split, :handed_in])
    entered = event(c, issue, "stage.entered", body)

    {issue, next} =
      case stage.type do
        :done ->
          {issue, Flow.over(plain, issue) ++ Order.after_done(plain, issue)}

        _ ->
          {issue, escalate(plain, issue, stage, :enter)}
      end

    {issue, came ++ [entered | next]}
  end

  @doc "Nobody will do it. It's finished, and nothing goes into the project."
  def drop(c, issue, reason),
    do: enter(Map.put(c, :dropped, reason), issue, List.last(c.flow.stages))

  # The tests come first, so nobody reads what doesn't work.
  defp start_check(c, issue, stage, automation) do
    if tests?(c, issue, stage) do
      {%{waiting: :tests, reviewer_id: nil}, %{"tests" => true}, []}
    else
      {reviewer, body, came} = ask(c, issue, stage, automation)
      {%{waiting: :review, reviewer_id: reviewer && reviewer.id}, body, came}
    end
  end

  # Without a commit there's nothing to test, and then someone has to look.
  defp tests?(c, issue, stage) do
    c.settings.tests != "" and stage.who == :agent and commit(issue) != nil and
      (stage.tests or only_tests?(c, issue, stage))
  end

  defp only_tests?(c, issue, stage), do: fitting(c, :enter, stage, issue, [:tests]) != []

  ## Who decides

  @doc """
  The people who may check an issue, the lead first. Never someone who had it. If there
  is nobody, it waits until someone comes, or skips the check.
  """
  def reviewers(space, issue) do
    had = from c in Claim, where: c.issue_id == ^issue.id, select: c.member_id
    Repo.all(from m in Policy.people_who(space, :review), where: m.id not in subquery(had))
  end

  @doc """
  The agents that can check an issue where it is: those of the role that the stage asks for,
  if it can work here and there are files to look at. Never one that had it. The one that
  checked it before comes first. The role can send others that aren't there yet.
  """
  def agents(c, issue) do
    case checking_role(c, issue) do
      nil ->
        []

      role ->
        had = Crew.had(issue)
        before = checked_by(issue)

        Crew.agents(role)
        |> Enum.reject(&(&1.id in had))
        |> Enum.sort_by(&(&1.id not in before))
    end
  end

  # The role that checks an issue in a stage, or `nil` if a person has to.
  defp checks(c, issue, stage) do
    if stage.type == :check and stage.who == :agent and c.settings.files and
         issue.waiting != :stuck and commit(issue) != nil and
         Crew.lacks(stage.job, c.space, :check) == nil,
       do: AgentRole.get(stage.job)
  end

  # The newest first.
  defp checked_by(issue) do
    Repo.all(
      from r in Result,
        where: r.issue_id == ^issue.id and r.how == :review and not is_nil(r.member_id),
        order_by: [desc: r.inserted_at],
        select: r.member_id
    )
  end

  # A person, where the stage asks for one or no agent can do it. Whoever is asked has it at
  # once, also if they are busy, see `Agentboard.Desk`.
  defp ask(c, issue, stage, automation \\ nil) do
    {reviewer, came} =
      case checks(c, issue, stage) do
        nil ->
          {List.first(reviewers(c.space, issue)), []}

        role ->
          pick_checker(role, issue)
      end

    why = if reviewer && automation, do: "automation"
    {reviewer, %{"asked" => reviewer && reviewer.name, "why" => why}, came}
  end

  @doc "An agent for `\"role:Reviewer\"`, if that role checks the issue where it is, with events."
  def checker(c, issue, key) do
    role = checking_role(c, issue)

    if role && AgentRole.key(role) == key, do: pick_checker(role, issue), else: {nil, []}
  end

  # Never one that had it, and first whoever checked it before.
  defp pick_checker(role, issue),
    do: Crew.pick(role, not: Crew.had(issue), first: checked_by(issue))

  @doc "Asks another agent of the role that checks an issue, because that one has time for it."
  def ask_other(c, issue, member) do
    c = nobody(c)
    give_review(c, issue, member, %{"asked" => member.name}, issue.waiting)
  end

  @doc "The role that checks an issue in the stage where it is, or `nil`."
  def checking_role(c, issue), do: checks(c, issue, stage(issue))

  @doc """
  Someone came into a space, or may do more or less there than before. Gives the work of
  those who can't do it any more back, and asks someone else for their reviews. What
  nobody could check goes to whoever can now. Returns events.
  """
  def settle(space, actor) do
    c = context(space, actor)
    workers = from m in Policy.members_who(space, :work), select: m.id

    stopped =
      Repo.all(
        from m in Member,
          join: sm in "space_members",
          on: sm.member_id == m.id,
          where: sm.space_id == type(^space.id, :binary_id),
          where: m.id not in subquery(workers)
      )

    waiting =
      Repo.all(
        from [issue: i] in query(),
          where: i.space_id == ^space.id and i.waiting in [:tests, :review, :stuck],
          order_by: i.number
      )

    released = Enum.flat_map(stopped, &release_all(c, &1))

    asked =
      for %{id: id} <- waiting,
          # Read again, because it may be Ready now.
          issue = get!(id),
          event <- settle_check(c, issue),
          do: event

    released ++ asked ++ settle_others(c)
  end

  defp settle_others(c),
    do: Asking.settle(c) ++ Planning.settle(c) ++ Flow.settle(c)

  # There are no tests to wait for any more.
  defp settle_check(%{settings: %{tests: ""}} = c, %{waiting: :tests} = issue),
    do: elem(ask_again(c, issue), 1)

  defp settle_check(c, %{waiting: waiting} = issue) when waiting in [:review, :stuck] do
    able = reviewers(c.space, issue) ++ agents(c, issue)

    if not Enum.any?(able, &(&1.id == issue.reviewer_id)) and
         (issue.reviewer_id != nil or able != [] or checking_role(c, issue) != nil),
       do: elem(ask_again(c, issue), 1),
       else: []
  end

  defp settle_check(_c, _issue), do: []

  @doc """
  `settle/2` for every space, after agents may do more or less. Runs inside
  `Agentboard.Events.Log.write_everywhere/1`, and returns the events of each space.
  """
  def settle_everywhere(actor) do
    for space <- Repo.all(from s in Space, order_by: s.id),
        event <- settle(space, actor),
        do: {space.id, event}
  end

  # Whoever was asked is gone, or there are no tests any more.
  defp ask_again(c, issue) do
    {reviewer, body, came} = ask(c, issue, stage(issue))
    waiting = if issue.waiting == :tests, do: :review, else: issue.waiting
    {issue, events} = give_review(c, issue, reviewer, body, waiting)
    {issue, came ++ events}
  end

  @doc "Asks a person instead of the agent that was asked, and says why."
  def ask_person(c, issue, reason) do
    reviewer = List.first(reviewers(c.space, issue))
    body = %{"asked" => reviewer && reviewer.name, "reason" => reason}
    give_review(c, issue, reviewer, body, issue.waiting)
  end

  @doc "Whoever was asked before can't answer any more."
  def give_review(c, issue, reviewer, body, waiting) do
    Run.stop_checks(issue)

    issue =
      issue |> change(reviewer_id: reviewer && reviewer.id, waiting: waiting) |> Repo.update!()

    {issue, [event(c, issue, "issue.review_given", body)]}
  end

  @doc "A person who let someone else decide can follow it, unless they take it back."
  def follow_review(issue, person) do
    by =
      cond do
        issue.reviewer_id != person.id -> person.id
        issue.passed_on_by_id == person.id -> nil
        true -> issue.passed_on_by_id
      end

    issue |> change(passed_on_by_id: by) |> Repo.update!()
  end

  ## Results

  @doc """
  Someone handed in their work, as a new version. What was found about another one doesn't
  count for it. With files, `change` has the fields of `Agentboard.Issues.Change`.
  """
  def hand_in(c, issue, change \\ nil) do
    # What another role did for an agent goes back to it, and the issue stays where it is. What
    # was changed is in the copy of the issue, for that agent to go on with.
    case Passing.back_to(c.space, issue) do
      nil -> hand_in_now(c, Passing.forget(issue), change)
      member -> Passing.give_back(c, issue, member)
    end
  end

  defp hand_in_now(c, issue, change) do
    stage = stage(issue)
    issue = issue |> change(version: issue.version + 1) |> Repo.update!()

    if change do
      of = %{issue_id: issue.id, member_id: c.actor.id, version: issue.version}
      Repo.insert!(struct!(Change, Map.merge(change, of)))
    end

    tell(c, issue, :pass, stage)
    {moved, events} = follow(Map.put(c, :handed_in, true), issue, stage, :pass)
    body = %{"stage" => stage.name, "version" => issue.version}
    body = if change, do: Map.put(body, "commit", change.commit), else: body
    {moved, [event(c, issue, "issue.handed_in", body) | events]}
  end

  @doc "Someone checked it. It passed, maybe with a `summary`, or failed with a list of problems."
  def checked(c, issue, problems, summary \\ nil) do
    stage = stage(issue)
    passed? = problems == []
    keep(issue, stage, member_id: c.actor.id, problems: problems, summary: summary)

    event =
      event(c, issue, if(passed?, do: "issue.passed", else: "issue.failed"), %{
        "stage" => stage.name,
        "version" => issue.version,
        "problems" => problems
      })

    {issue, events} = after_check(c, issue, stage, passed?)
    {issue, [event | events]}
  end

  @doc "The tests of the space ran, without a problem or with what they printed."
  def tested(c, issue, problems) do
    stage = stage(issue)
    passed? = problems == []
    keep(issue, stage, how: :tests, problems: problems)

    body = %{"stage" => stage.name, "version" => issue.version, "passed" => passed?}
    event = event(c, issue, "issue.tested", body)

    {issue, events} =
      if passed? and not only_tests?(c, issue, stage),
        do: ask_again(c, issue),
        else: after_check(c, issue, stage, passed?)

    {issue, [event | events]}
  end

  defp after_check(c, issue, stage, passed?) do
    tell(c, issue, if(passed?, do: :pass, else: :fail), stage)

    cond do
      passed? -> follow(c, issue, stage, :pass)
      too_often?(issue, stage, stage.limit, [:review, :tests]) -> stuck(c, issue, stage)
      true -> c |> back(issue, stage) |> and_escalate(c, stage, :fail)
    end
  end

  defp and_escalate({issue, events}, c, stage, on),
    do: {issue, events ++ escalate(c, issue, stage, on)}

  defp keep(issue, stage, fields) do
    result = %Result{
      issue_id: issue.id,
      claim_id: Repo.one!(open_claim(issue)).id,
      stage: stage.id,
      stage_name: stage.name,
      version: issue.version,
      commit: commit(issue)
    }

    Repo.insert!(struct!(result, [passed: fields[:problems] == []] ++ fields))
  end

  @doc "The runner brought it into the project, as the commit `sha`. Now it's finished."
  def merged(c, issue, sha) do
    change = issue |> handed_in() |> change(merged: sha) |> Repo.update!()
    {moved, events} = enter(c, issue, List.last(c.flow.stages))
    body = %{"commit" => change.commit, "merged" => sha, "version" => issue.version}
    {moved, [event(c, issue, "issue.merged", body) | events]}
  end

  @doc """
  It didn't fit what the project is by now, so its holder has to change it. That is a new
  version, which is checked again from the start.
  """
  def not_merged(c, issue, problems) do
    stage = stage(issue)
    keep(issue, stage, how: :merge, problems: problems)
    body = %{"stage" => stage.name, "version" => issue.version, "problems" => problems}

    {issue, events} =
      if too_often?(issue, stage, @most_merges, [:merge]),
        do: stuck(c, issue, stage),
        else: back(c, issue, stage)

    {issue, [event(c, issue, "issue.not_merged", body) | events]}
  end

  @doc """
  Moves an issue past its check without one. It isn't a pass: nothing counts it as one,
  and nobody is told that it passed.
  """
  def skip(c, issue, reason) do
    stage = stage(issue)

    keep(issue, stage, member_id: c.actor.id, passed: false, skipped: true, reason: reason)

    body = %{
      "stage" => stage.name,
      "version" => issue.version,
      "reason" => reason,
      "required" => last_chance?(c, issue)
    }

    {next, automation} = onward(c, issue, stage, :pass)
    {moved, events} = finish(c, issue, next, automation)
    {moved, [event(c, issue, "issue.review_skipped", body) | events]}
  end

  @doc """
  Whether this check is the last one where a person could see work that the owner
  requires one for. To skip that takes a permission from the owner.
  """
  def last_chance?(c, issue) do
    {next, _} = onward(c, issue, stage(issue), :pass)

    needs_person?(c, issue) and
      Workflow.unseen_to_end?(c.flow, next, kinds(c, issue))
  end

  @doc "A person lets someone try once more after too many failures."
  def once_more(c, issue) do
    stage = stage(issue)
    claim = Repo.one!(open_claim(issue))
    more = Map.update(claim.more_tries, stage.id, 1, &(&1 + 1))
    claim |> change(more_tries: more) |> Repo.update!()
    back(c, issue, stage)
  end

  # Where it failed someone worked, if there is no check after that.
  defp back(c, issue, %{type: :work} = stage), do: enter(c, issue, stage)
  defp back(c, issue, stage), do: follow(c, issue, stage, :fail)

  # Where it goes is in the newest workflow. A stage with issues can't be removed from
  # it, so the stage is still there.
  defp follow(c, issue, stage, result) do
    {next, automation} = onward(c, issue, stage, result)

    # The workflow has no way around a person. But an issue can be labelled when it's
    # already past that check, or the owner can decide it then.
    if next.type == :done and needs_person?(c, issue),
      do: enter(c, issue, Workflow.person_check(c.flow, to_string(issue.kind))),
      else: finish(c, issue, next, automation)
  end

  # What was handed in goes into the project before it's done.
  defp finish(c, issue, %{type: :done} = next, automation) do
    case Repo.one(from c in newest_change(issue), select: %{merged: c.merged}) do
      %{merged: nil} ->
        Run.stop_checks(issue)
        stop_time(issue)
        changes = [waiting: :merge, reviewer_id: nil, turn: issue.turn + 1]
        {issue |> change(changes) |> Repo.update!(), []}

      _ ->
        enter(c, issue, next, automation)
    end
  end

  defp finish(c, issue, next, automation), do: enter(c, issue, next, automation)

  @doc """
  It waits to be merged, but by now a person has to see work like this. Puts it where one
  does, if nobody has.
  """
  def hold(c, %{waiting: :merge} = issue) do
    if needs_person?(c, issue),
      do: enter(c, issue, Workflow.person_check(c.flow, to_string(issue.kind))),
      else: {issue, []}
  end

  def hold(_c, issue), do: {issue, []}

  defp onward(c, issue, stage, result),
    do: Workflow.onward(c.flow, Workflow.stage(c.flow, stage.id), kinds(c, issue), result)

  # The owner requires a person for this kind of work, and none has passed this version.
  defp needs_person?(c, issue),
    do: to_string(issue.kind) in c.required and not seen_by_person?(issue)

  defp seen_by_person?(issue) do
    Repo.exists?(
      from r in Result,
        join: m in assoc(r, :member),
        where: r.issue_id == ^issue.id and r.version == ^issue.version,
        where: r.passed and m.kind == :person
    )
  end

  # Counted for each holder, so someone new starts afresh.
  defp too_often?(_issue, _stage, nil, _how), do: false

  defp too_often?(issue, stage, limit, how) do
    claim = Repo.one!(open_claim(issue))

    failures =
      Repo.aggregate(
        from(r in Result,
          where: r.issue_id == ^issue.id and r.claim_id == ^claim.id and r.how in ^how,
          where: r.stage == ^stage.id and not r.passed and not r.skipped
        ),
        :count
      )

    failures >= limit + Map.get(claim.more_tries, stage.id, 0)
  end

  # An automation can get someone involved first. With what comes of it the holder tries once
  # more, and the next time a person decides.
  defp stuck(c, issue, stage) do
    if escalation(c, issue, stage, :stuck),
      do: c |> once_more(issue) |> and_escalate(c, stage, :stuck),
      else: let_decide(c, issue, stage)
  end

  defp let_decide(c, issue, stage) do
    Run.stop_checks(issue)
    reviewer = List.first(reviewers(c.space, issue))
    body = %{"asked" => reviewer && reviewer.name}
    reviewer_id = reviewer && reviewer.id
    changes = [waiting: :stuck, turn: issue.turn + 1, reviewer_id: reviewer_id]
    issue = issue |> change([{:passed_on_by_id, nil} | changes]) |> Repo.update!()
    {issue, [event(c, issue, "issue.stuck", Map.put(body, "stage", stage.name))]}
  end

  ## Telling

  defp fitting(c, on, stage, issue, actions) do
    c.flow
    |> Workflow.automations(on, stage.id, kinds(c, issue))
    |> Enum.filter(&(&1.action in actions))
  end

  @doc "Tells the lead, if an automation says so."
  def tell(c, issue, on, stage) do
    if fitting(c, on, stage, issue, [:tell]) != [] and c.actor.id != c.space.lead_id,
      do: notify(c.space.lead_id, issue, "told", %{"on" => "#{on}", "stage" => stage.name})
  end

  def notify(member_id, issue, kind, body \\ %{}),
    do: Repo.insert!(%Notice{member_id: member_id, issue_id: issue.id, kind: kind, body: body})

  ## Getting others involved

  @doc """
  Asks someone or calls a meeting, if an automation says so. The first that fits counts. The
  work on the issue waits for what comes of it. It never counts as a check. Returns events.
  """
  def escalate(c, issue, stage, on) do
    c = nobody(c)

    with false <- Order.held?(issue),
         {automation, key, claim, holder} <- escalation(c, issue, stage, on),
         {others, came} when others != nil <- others(c, issue, claim, holder, automation) do
      about = %{issue_id: issue.id, claim_id: claim.id, automation: key}
      why = found(issue, on)

      case others do
        %Member{} = to ->
          asking = %{c | actor: holder}
          attrs = [kind: :question, text: automation.text, why: why, to: to, automation: key]
          {:ok, _, event} = Asking.ask(asking, issue, claim, [{:asked_by, nil} | attrs])
          came ++ [event]

        members ->
          title = "#{issue.ref} #{issue.title}"
          attrs = Map.merge(about, %{title: title, why: why, items: [automation.text]})
          came ++ elem(Flow.call(c, members, attrs), 1)
      end
    else
      _ -> []
    end
  end

  # What would happen, or `nil`. Each time it fails is a new reason, and so is each long wait.
  # Otherwise once is enough for everyone who has it.
  defp escalation(c, issue, stage, on) do
    key =
      case on do
        :fail -> "fail:#{stage.id}:#{issue.version}"
        :wait -> "wait:#{stage.id}:#{issue.turn}"
        _ -> "#{on}:#{stage.id}"
      end

    with [automation | _] <- fitting(c, on, stage, issue, [:ask, :meet]),
         %{claim: claim, member: holder} <- holder(issue),
         false <- escalated?(claim, key),
         # There has to be someone who can help. A person can, if no agent does.
         true <- helped_by?(c, issue, claim, holder, automation) do
      {automation, key, claim, holder}
    else
      _ -> nil
    end
  end

  defp escalated?(claim, key) do
    Enum.any?([Question, Meeting], fn schema ->
      Repo.exists?(from x in schema, where: x.claim_id == ^claim.id and x.automation == ^key)
    end)
  end

  defp helped_by?(c, issue, claim, holder, automation) do
    asking = %Question{kind: :question, member_id: holder.id}

    helping_role(c, automation) != nil or
      Asking.whom(c, issue, claim, :question, asking) != nil
  end

  defp helping_role(_c, %{job: ""}), do: nil

  defp helping_role(c, %{job: name}),
    do: if(Crew.lacks(name, c.space, nil) == nil, do: AgentRole.get(name))

  # One member to ask, or several to meet. Where no agent can help, a person does. Returns
  # events too, because an agent can be new.
  defp others(c, issue, claim, holder, automation) do
    asking = %Question{kind: :question, member_id: holder.id}
    person = fn -> {Asking.whom(c, issue, claim, :question, asking), []} end
    {agent, came} = helper(helping_role(c, automation), holder)

    if automation.action == :ask do
      if agent, do: {agent, came}, else: person.()
    else
      members = [holder | List.wrap(agent)] ++ List.wrap(last_reviewer(c, issue))
      members = Enum.uniq_by(members, & &1.id)
      if length(speakers(c, members)) >= 2, do: {members, came}, else: person.()
    end
  end

  defp helper(nil, _holder), do: {nil, []}

  # The first one there is, and not whoever asks for help.
  defp helper(role, holder),
    do: Crew.anyone(role, not: [holder.id], first: Enum.map(Crew.agents(role), & &1.id))

  defp speakers(c, members) do
    can = Enum.map(Repo.all(Policy.agents_who(c.space, :post)), & &1.id)
    # One that has just come is among them, because its role is let in.
    for m <- members, m.id in can, do: m
  end

  defp last_reviewer(c, issue) do
    Repo.one(
      from r in Result,
        join: m in subquery(exclude(Policy.members_who(c.space, :post), :order_by)),
        on: m.id == r.member_id,
        where: r.issue_id == ^issue.id and r.how == :review,
        order_by: [desc: r.inserted_at],
        limit: 1,
        select: m
    )
  end

  defp found(issue, on) when on in [:fail, :stuck] do
    problems =
      Repo.one(
        from r in Result,
          where: r.issue_id == ^issue.id,
          order_by: [desc: r.inserted_at],
          limit: 1,
          select: r.problems
      )

    problems |> List.wrap() |> Enum.map_join("\n", &("- " <> &1)) |> String.slice(0, 2_000)
  end

  defp found(_, _), do: ""

  ## Leaving

  @doc """
  What someone still had in a space when they left it, inside the same transaction.
  Their issues are Ready again, and their reviews go to someone else. Returns events.
  """
  def hand_off(space, member, actor) do
    c = context(space, actor)
    released = release_all(c, member)

    asked =
      Repo.all(
        from [issue: i] in query(),
          where: i.space_id == ^space.id and i.reviewer_id == ^member.id,
          where: i.waiting in [:review, :stuck],
          order_by: i.number
      )

    released ++
      Enum.flat_map(asked, &elem(ask_again(c, &1), 1)) ++
      settle_others(c)
  end

  defp release_all(c, member) do
    had =
      Repo.all(
        from [issue: i] in query(),
          join: x in assoc(i, :claim),
          where: i.space_id == ^c.space.id and x.member_id == ^member.id,
          order_by: i.number
      )

    for issue <- had,
        {_, events} = release(c, issue),
        event <- [event(c, issue, "issue.released", %{"member" => member.name}) | events],
        do: event
  end
end
