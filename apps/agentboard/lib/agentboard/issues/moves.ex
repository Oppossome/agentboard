defmodule Agentboard.Issues.Moves do
  @moduledoc """
  How an issue gets from one stage to the next. Other apps can't use this module: it
  doesn't ask policy, and expects to run inside `Agentboard.Events.Log`.

  Each function returns the issue and the events, in order. A `stage.entered` event is
  the only way into a stage.

  Between Ready and Done an issue always has a holder.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Members.Member
  alias Agentboard.Issues.{Claim, Expiry, Issue, Notice, Result, WaitAlarm}
  alias Agentboard.{Policy, Repo, Workflow, Workflows}
  alias Agentboard.Runs.Run
  alias Agentboard.Spaces.{Settings, Space}

  @claim_days 7

  def claim_days, do: @claim_days

  @doc "What moving needs to know. Only valid inside one transaction."
  def context(space, actor) do
    {settings, version} = Settings.newest(space)
    context(space, actor, settings.workflow, version)
  end

  def context(space, actor, workflow, version) do
    %{
      space: space,
      actor: actor,
      flow: workflow,
      version: version,
      required: Workflows.required()
    }
  end

  @doc "Issues with their name, such as AB-12."
  def query do
    from i in Issue,
      as: :issue,
      join: s in assoc(i, :space),
      as: :space,
      select_merge: %{ref: fragment("? || '-' || ?::text", s.prefix, i.number)}
  end

  @doc "The stage an issue is in, as it was when the issue came in."
  def stage(issue) do
    Workflow.stage(
      Settings.at_version(issue.space_id, issue.settings_version).workflow,
      issue.stage
    )
  end

  def event(c, issue, kind, body \\ %{}) do
    body =
      Map.merge(%{"ref" => issue.ref, "number" => issue.number, "title" => issue.title}, body)

    {c.actor.id, kind, body, [issue.id]}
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
    last = Repo.one(from x in Claim, where: x.issue_id == ^issue.id, select: max(x.number)) || 0
    Repo.insert!(%Claim{issue_id: issue.id, member_id: member.id, number: last + 1})
    enter(c, issue, Workflow.first_work(c.flow))
  end

  @doc "Starts the time of a claim again."
  def renew(claim) do
    until = DateTime.add(DateTime.utc_now(), @claim_days, :day)
    claim = claim |> change(until: until) |> Repo.update!()
    Expiry.plan(claim)
    claim
  end

  @doc "Puts an issue back in Ready. What was written and found stays with it."
  def release(c, issue), do: enter(c, issue, hd(c.flow.stages))

  # Whoever works on it stops at once, unless their run ended because of what they did.
  defp end_claim(issue) do
    Run.stop(issue)
    Repo.update_all(open_claim(issue), set: [ended_at: DateTime.utc_now(), until: nil])
  end

  ## Entering a stage

  @doc "Puts an issue in a stage, and starts what that stage does."
  def enter(c, issue, stage, automation \\ nil) do
    checked_before? = stage(issue).type == :check

    changes = %{
      stage: stage.id,
      settings_version: c.version,
      turn: issue.turn + 1,
      waiting: nil,
      reviewer_id: nil
    }

    {changes, body} =
      case stage.type do
        :wait ->
          end_claim(issue)
          {changes, %{}}

        :work ->
          renew(Repo.one!(open_claim(issue)))
          {changes, %{}}

        :check ->
          # Nobody loses an issue while someone else has to act.
          Repo.update_all(open_claim(issue), set: [until: nil])
          version = if checked_before?, do: issue.version, else: issue.version + 1
          {reviewer, body} = ask(c, issue, automation)
          review = %{waiting: :review, reviewer_id: reviewer && reviewer.id, version: version}
          {Map.merge(changes, review), Map.put(body, "version", version)}

        :done ->
          end_claim(issue)
          {Map.put(changes, :finished_at, DateTime.utc_now()), %{}}
      end

    issue = issue |> change(changes) |> Repo.update!()
    tell(c, issue, :enter, stage)
    if fitting(c.flow, :wait, stage, issue, :tell) != [], do: WaitAlarm.plan(issue)

    body =
      Map.merge(body, %{"stage" => stage.id, "name" => stage.name, "type" => "#{stage.type}"})

    {issue, [event(c, issue, "stage.entered", body)]}
  end

  ## Who decides

  @doc """
  The people who may check an issue, the lead first. Never someone who had it. If there
  is nobody, it waits until someone comes, or skips the check.
  """
  def reviewers(space, issue) do
    had = from c in Claim, where: c.issue_id == ^issue.id, select: c.member_id
    Repo.all(from m in Policy.people_who(space, :review), where: m.id not in subquery(had))
  end

  # Agents can't check anything yet, so a person does it, also where the stage asks for an agent.
  defp ask(c, issue, automation \\ nil) do
    reviewer = List.first(reviewers(c.space, issue))
    why = if reviewer && automation, do: "automation"
    {reviewer, %{"asked" => reviewer && reviewer.name, "why" => why}}
  end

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
          where: i.space_id == ^space.id and not is_nil(i.waiting),
          order_by: i.number
      )

    released = Enum.flat_map(stopped, &release_all(c, &1))

    asked =
      for %{id: id} <- waiting,
          # Read again, because it may be Ready now.
          issue = Repo.one!(from [issue: i] in query(), where: i.id == ^id),
          issue.waiting != nil,
          able = reviewers(space, issue),
          not Enum.any?(able, &(&1.id == issue.reviewer_id)),
          issue.reviewer_id != nil or able != [],
          event <- elem(ask_again(c, issue), 1),
          do: event

    released ++ asked
  end

  @doc """
  `settle/2` for every space, after agents may do more or less. Runs inside
  `Agentboard.Events.Log.write_everywhere/1`, and returns the events of each space.
  """
  def settle_everywhere(actor) do
    for space <- Repo.all(from s in Space, order_by: s.id),
        event <- settle(space, actor),
        do: {space.id, event}
  end

  @doc "Asks someone else, because whoever was asked is gone."
  def ask_again(c, issue) do
    {reviewer, body} = ask(c, issue)
    issue = issue |> change(reviewer_id: reviewer && reviewer.id) |> Repo.update!()
    {issue, [event(c, issue, "issue.review_given", body)]}
  end

  ## Results

  @doc "Someone handed in their work."
  def hand_in(c, issue) do
    stage = stage(issue)
    tell(c, issue, :pass, stage)
    {moved, events} = follow(c, issue, stage, :pass)
    {moved, [event(c, issue, "issue.handed_in", %{"stage" => stage.name}) | events]}
  end

  @doc "A check passed, or failed with a list of problems."
  def checked(c, issue, problems) do
    stage = stage(issue)
    claim = Repo.one!(open_claim(issue))
    passed? = problems == []

    Repo.insert!(%Result{
      issue_id: issue.id,
      claim_id: claim.id,
      member_id: c.actor.id,
      stage: stage.id,
      stage_name: stage.name,
      version: issue.version,
      passed: passed?,
      problems: problems
    })

    event =
      event(c, issue, if(passed?, do: "issue.passed", else: "issue.failed"), %{
        "stage" => stage.name,
        "version" => issue.version,
        "problems" => problems
      })

    tell(c, issue, if(passed?, do: :pass, else: :fail), stage)

    {issue, events} =
      cond do
        passed? -> follow(c, issue, stage, :pass)
        too_often?(issue, claim, stage) -> stuck(c, issue, stage)
        true -> follow(c, issue, stage, :fail)
      end

    {issue, [event | events]}
  end

  @doc """
  Moves an issue past its check without one. It isn't a pass: nothing counts it as one,
  and nobody is told that it passed.
  """
  def skip(c, issue, reason) do
    stage = stage(issue)

    Repo.insert!(%Result{
      issue_id: issue.id,
      claim_id: Repo.one!(open_claim(issue)).id,
      member_id: c.actor.id,
      stage: stage.id,
      stage_name: stage.name,
      version: issue.version,
      passed: false,
      skipped: true,
      reason: reason
    })

    body = %{
      "stage" => stage.name,
      "version" => issue.version,
      "reason" => reason,
      "required" => last_chance?(c, issue)
    }

    {next, automation} = onward(c, issue, stage, :pass)
    {moved, events} = enter(c, issue, next, automation)
    {moved, [event(c, issue, "issue.review_skipped", body) | events]}
  end

  @doc """
  Whether this check is the last one where a person could see work that the owner
  requires one for. To skip that takes a permission from the owner.
  """
  def last_chance?(c, issue) do
    kind = to_string(issue.kind)
    {next, _} = onward(c, issue, stage(issue), :pass)

    kind in c.required and not seen_by_person?(issue) and
      Workflow.unseen_to_end?(c.flow, next, kind)
  end

  @doc "A person lets someone try once more after too many failures."
  def once_more(c, issue) do
    stage = stage(issue)
    claim = Repo.one!(open_claim(issue))
    more = Map.update(claim.more_tries, stage.id, 1, &(&1 + 1))
    claim |> change(more_tries: more) |> Repo.update!()
    follow(c, issue, stage, :fail)
  end

  # Where it goes is in the newest workflow. A stage with issues can't be removed from
  # it, so the stage is still there.
  defp follow(c, issue, stage, result) do
    {next, automation} = onward(c, issue, stage, result)

    # The workflow has no way around a person. But an issue can be labelled when it's
    # already past that check, or the owner can decide it then.
    if next.type == :done and to_string(issue.kind) in c.required and not seen_by_person?(issue),
      do: enter(c, issue, Workflow.person_check(c.flow, to_string(issue.kind))),
      else: enter(c, issue, next, automation)
  end

  defp onward(c, issue, stage, result),
    do: Workflow.onward(c.flow, Workflow.stage(c.flow, stage.id), to_string(issue.kind), result)

  defp seen_by_person?(issue) do
    Repo.exists?(
      from r in Result,
        join: m in assoc(r, :member),
        where: r.issue_id == ^issue.id and r.version == ^issue.version,
        where: r.passed and m.kind == :person
    )
  end

  # Counted for each holder, so someone new starts afresh.
  defp too_often?(_issue, _claim, %{limit: nil}), do: false

  defp too_often?(issue, claim, stage) do
    failures =
      Repo.aggregate(
        from(r in Result,
          where: r.issue_id == ^issue.id and r.claim_id == ^claim.id,
          where: r.stage == ^stage.id and not r.passed and not r.skipped
        ),
        :count
      )

    failures >= stage.limit + Map.get(claim.more_tries, stage.id, 0)
  end

  defp stuck(c, issue, stage) do
    {reviewer, body} = ask(c, issue)
    changes = [waiting: :stuck, turn: issue.turn + 1, reviewer_id: reviewer && reviewer.id]
    issue = issue |> change(changes) |> Repo.update!()
    {issue, [event(c, issue, "issue.stuck", Map.put(body, "stage", stage.name))]}
  end

  ## Telling

  defp fitting(flow, on, stage, issue, action) do
    flow
    |> Workflow.automations(on, stage.id, to_string(issue.kind))
    |> Enum.filter(&(&1.action == action))
  end

  @doc "Tells the lead, if an automation says so."
  def tell(c, issue, on, stage) do
    if fitting(c.flow, on, stage, issue, :tell) != [] and c.actor.id != c.space.lead_id,
      do: notify(c.space.lead_id, issue, "told", %{"on" => "#{on}", "stage" => stage.name})
  end

  def notify(member_id, issue, kind, body \\ %{}),
    do: Repo.insert!(%Notice{member_id: member_id, issue_id: issue.id, kind: kind, body: body})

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
          where: not is_nil(i.waiting),
          order_by: i.number
      )

    released ++ Enum.flat_map(asked, &elem(ask_again(c, &1), 1))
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
