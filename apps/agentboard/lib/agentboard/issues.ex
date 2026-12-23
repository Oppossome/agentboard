defmodule Agentboard.Issues do
  @moduledoc """
  The work of a space, on its board.

  Someone takes an issue and has it until they hand it in, give it back or their claim
  runs out. Only a result moves it on: whoever works hands it in, and whoever checks
  says that it passed or lists the problems. The workflow decides where that leads.

  A check can be done by an agent whose job it is, or by a person. Work that an agent handed
  in as a commit has to be in the project before it's done, see `Agentboard.Issues.Moves`.

  Nobody checks what they worked on. If nobody else can either, it waits, or someone whose
  role allows it skips the check. That needs a reason and is never shown as an approval.

  Agents take what the stages of the workflow give to their role, the most urgent issue
  first, and leave alone what waits for another one, see `Agentboard.Issues.Order`. People can
  take any of it.
  """
  import Ecto.Query
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Issues.{Epic, Issue, Making, Moves, Notice, Order, Passing, Plan}
  alias Agentboard.Issues.{Question, Result, Words}
  alias Agentboard.Meetings.Meeting
  alias Agentboard.Members.{AgentRole, Crew}
  alias Agentboard.{Meaning, Policy, Repo, Workflow}
  alias Agentboard.Runs.Run
  alias Agentboard.Spaces.{Settings, Space}

  @finished 30
  @problems 50
  @problem_length 1_000
  @message_length 10_000

  @doc "How many days someone has for an issue before it's Ready again, unless they renew it."
  def claim_days, do: Moves.claim_days()

  def title_length, do: Issue.title_length()

  ## Reading

  @doc """
  The issues of a space with who has them, and the workflow. All that are open, and
  the #{@finished} that were finished last. `counts` has how many there are in each stage.

  `sent_back` holds the ids of those that failed their last check and are worked on again,
  and `skipped` those where a check of the newest version was skipped.

  By the id of an issue, `asking` has the questions that its work waits for and a person has to
  answer, `waits` the names of open issues that come before it, `parts` how many of its parts
  are done and how many there are, and `plans` the plan that an agent makes for it, `:asked`,
  or that someone has to look at, `:open`. Questions and plans come with who they are `to`.
  """
  def board(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      {%{workflow: workflow}, _} = Settings.newest(space)
      all = from [issue: i] in Moves.query(), where: i.space_id == ^space.id

      open =
        Repo.all(from i in all, where: is_nil(i.finished_at), order_by: [i.priority, i.number])

      finished =
        Repo.all(
          from i in all,
            where: not is_nil(i.finished_at),
            order_by: [desc: i.finished_at],
            limit: @finished
        )

      {:ok,
       %{
         workflow: workflow,
         issues: Repo.preload(open ++ finished, [:reviewer, :space, :for, claim: :member]),
         counts: Moves.counts(space),
         sent_back: sent_back(open, workflow),
         skipped: skipped(open ++ finished),
         asking: asking(space),
         meeting: meeting(space),
         waits: Order.waits_for(space.id),
         parts: parts(space),
         plans: plans(space)
       }}
    end
  end

  defp sent_back(issues, workflow) do
    work = for %{type: :work, id: id} <- workflow.stages, do: id
    Moves.sent_back(for i <- issues, i.stage in work, do: i.id)
  end

  defp asking(space) do
    Repo.all(
      from q in Question.open(),
        join: m in assoc(q, :to),
        where: q.space_id == ^space.id and not is_nil(q.issue_id) and q.holds,
        where: m.kind == :person,
        order_by: q.inserted_at,
        preload: [to: m]
    )
    |> Enum.group_by(& &1.issue_id)
  end

  defp meeting(space) do
    from(m in Meeting.open(), where: m.space_id == ^space.id, select: m.issue_id)
    |> Repo.all()
    |> MapSet.new()
  end

  # One that nobody will do isn't missing.
  defp parts(space) do
    Repo.all(
      from i in Issue,
        where: i.space_id == ^space.id and not is_nil(i.parent_id) and is_nil(i.dropped),
        group_by: i.parent_id,
        select: {i.parent_id, {count(i.finished_at), count()}}
    )
    |> Map.new()
  end

  defp plans(space) do
    Repo.all(
      from p in Plan.pending(),
        where: p.space_id == ^space.id and not is_nil(p.issue_id),
        preload: :to
    )
    |> Map.new(&{&1.issue_id, &1})
  end

  defp skipped(issues) do
    ids = Enum.map(issues, & &1.id)

    from(r in Result,
      join: i in assoc(r, :issue),
      where: i.id in ^ids and r.skipped and r.version == i.version,
      select: i.id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  One issue by its number, with its claim and results. `stage` is the one it's in, as it
  was when the issue came in. `reviewers` are the people who may check it, and `agents`
  the agents that can. `kinds` is what the workflow takes it for: its kind, and `"touch"`
  if it changes files that have to do with logins. `skipping` says
  whether whoever asks may skip the check it waits for: `:yes`, `:no`, or `:required` if
  that would take a permission from the owner.

  `parent` is the issue that it's a part of, and `parts` are its own. It comes after those in
  `first`, and those in `later` come after it. `waits?` says whether an agent would leave it
  alone for now. `plan` is the newest one, with its agent and who decides.
  """
  def get(scope, space_id, number) do
    with {:ok, actor, space} <- Policy.space(scope, :read, space_id),
         true <- is_integer(number) and number in 1..0x7FFFFFFF,
         %Issue{} = issue <-
           find(from i in Issue, where: i.space_id == ^space.id, where: i.number == ^number) do
      issue =
        Repo.preload(issue, [
          :by,
          :reviewer,
          :space,
          :runs,
          :epic,
          :for,
          :back_to,
          claim: :member,
          changes: :member,
          results: :member,
          questions: [:member, :to, :answered_by, :given_by],
          meetings: [:by, :turn_of, seats: :member]
        ])

      c = Moves.context(space, actor)

      {:ok,
       %{
         issue: issue,
         stage: Moves.stage(issue),
         reviewers: Moves.reviewers(space, issue),
         agents: Moves.agents(c, issue),
         # Whichever agent of this role has time can check it too.
         checker: if(issue.waiting == :review, do: Moves.checking_role(c, issue)),
         kinds: Moves.kinds(c, issue),
         skipping: skipping(c, issue),
         parent: issue.parent_id && find(from i in Issue, where: i.id == ^issue.parent_id),
         parts: parts_of(issue),
         # What a plan made of it, or what it was made of.
         split_into: split_into(issue),
         split_from:
           issue.split_from_id && find(from i in Issue, where: i.id == ^issue.split_from_id),
         # The agent that passed it to another role, and gets it back, if it still can.
         back_to: Passing.back_to(space, issue),
         first: Order.first(issue),
         later: Order.later(issue),
         waits?: Order.waits?(issue),
         plan: newest_plan(issue)
       }}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  defp parts_of(issue) do
    Repo.all(
      from [issue: i] in Moves.query(), where: i.parent_id == ^issue.id, order_by: i.number
    )
    |> Repo.preload([:for, claim: :member])
  end

  defp split_into(issue),
    do:
      Repo.all(
        from [issue: i] in Moves.query(), where: i.split_from_id == ^issue.id, order_by: i.number
      )
      |> Repo.preload([:for, claim: :member])

  @doc """
  The agent that gets an issue back when whoever has it now stops, because it passed the
  issue on. `{:ok, nil}` if there is none.
  """
  def back_to(scope, issue_id) do
    with {:ok, _, space, issue} <- Policy.record(scope, :read, Issue, issue_id),
         do: {:ok, Passing.back_to(space, issue)}
  end

  defp newest_plan(issue) do
    Repo.one(
      from p in Plan,
        where: p.issue_id == ^issue.id,
        order_by: [desc: p.inserted_at],
        limit: 1,
        preload: [:member, :to, :answered_by]
    )
  end

  defp find(query) do
    ids = from i in query, select: i.id
    Repo.one(from [issue: i] in Moves.query(), where: i.id in subquery(ids))
  end

  @doc """
  The issues that wait for this member's decision, oldest first. Also those that nobody
  can check, where their role lets them skip that.
  """
  def waiting(scope) do
    Policy.with_actor(scope, fn actor ->
      Repo.all(
        from [issue: i] in Moves.query(),
          join: s in subquery(Policy.own_spaces(actor)),
          on: s.id == i.space_id,
          where: i.waiting in [:review, :stuck],
          where:
            i.reviewer_id == ^actor.id or
              (is_nil(i.reviewer_id) and
                 i.space_id in subquery(
                   from s in subquery(Policy.spaces_where(actor, :skip_review)), select: s.id
                 )),
          order_by: i.updated_at
      )
      |> Repo.preload([:space, claim: :member])
    end)
  end

  @doc """
  The issues where this member let someone else review or decide, and that still wait for
  them, oldest first.
  """
  def passed_on(scope) do
    Policy.with_actor(scope, fn actor ->
      Repo.all(
        from [issue: i] in Moves.query(),
          join: s in subquery(Policy.own_spaces(actor)),
          on: s.id == i.space_id,
          where: i.waiting in [:review, :stuck] and i.passed_on_by_id == ^actor.id,
          order_by: i.updated_at
      )
      |> Repo.preload([:space, :reviewer])
    end)
  end

  @doc "What this member should know about issues and hasn't closed yet, oldest first."
  def notices(scope) do
    Policy.with_actor(scope, fn actor ->
      notices =
        Repo.all(
          from n in Notice,
            join: i in assoc(n, :issue),
            join: s in subquery(Policy.own_spaces(actor)),
            on: s.id == i.space_id,
            where: n.member_id == ^actor.id and is_nil(n.seen_at),
            order_by: n.inserted_at,
            limit: 50
        )

      issues = Moves.by_id(Enum.map(notices, & &1.issue_id))
      notices = for n <- notices, do: %{n | issue: issues[n.issue_id]}
      Repo.preload(notices, issue: :space)
    end)
  end

  @doc "Closes a notice. Only whoever it's for can."
  def close_notice(scope, notice_id) do
    with {:ok, actor} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(notice_id),
         {1, _} <-
           Repo.update_all(
             from(n in Notice,
               where: n.id == ^id and n.member_id == ^actor.id and is_nil(n.seen_at)
             ),
             set: [seen_at: DateTime.utc_now()]
           ) do
      Log.announce_unread([actor.id])
      :ok
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  ## Making issues

  @doc """
  Adds an issue, with a `title`, a `text` and a `kind`. With a `member`, the id of someone who
  works in the space, they have it at once. Otherwise it's for whoever the workflow says.
  Nobody chooses an agent role for it.

  It can also have a `priority`, an `epic`, a `checklist`, which is a list of texts, and a
  `parent`, the id of an open issue that it's a part of.
  """
  def create(scope, space_id, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    with {:ok, _, space} <- Policy.space(scope, :work, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :work, space.id),
             {:ok, member} <- worker(space, attrs["member"]),
             {:ok, parent} <- parent(space, attrs["parent"]),
             {:ok, epic_id} <- epic(space, attrs["epic"]),
             {:ok, items} <- checklist(%Issue{}, attrs["checklist"] || []) do
          issue = %Issue{
            checklist: items,
            epic_id: epic_id || (parent && parent.epic_id),
            parent_id: parent && parent.id
          }

          attrs = Map.put(attrs, "kind", Order.kind_of_part(parent, "#{attrs["kind"]}"))
          Making.insert(Moves.context(space, actor), issue, attrs, member)
        end
      end)
    end
  end

  defp refuse(field, why) do
    changeset = %Issue{} |> Ecto.Changeset.change() |> Ecto.Changeset.add_error(field, why)
    {:error, %{changeset | action: :insert}}
  end

  defp parent(_space, none) when none in [nil, ""], do: {:ok, nil}

  defp parent(space, id) do
    case Moves.in_space(Issue, space, id) do
      %{finished_at: nil} = parent -> {:ok, parent}
      _ -> refuse(:parent, "isn't open any more")
    end
  end

  defp epic(_space, none) when none in [nil, ""], do: {:ok, nil}

  defp epic(space, id) do
    case Moves.in_space(Epic, space, id) do
      nil -> refuse(:epic, "isn't in this space")
      epic -> {:ok, epic.id}
    end
  end

  # What is done stays done, where the words are the same.
  defp checklist(issue, texts) do
    done = for %{"text" => text, "done" => true} <- issue.checklist, do: text

    case Plan.checklist(texts) do
      {:ok, texts} -> {:ok, for(t <- texts, do: %{"text" => t, "done" => t in done})}
      {:error, why} -> refuse(:checklist, "isn't right: #{why}")
    end
  end

  defp worker(_space, none) when none in [nil, ""], do: {:ok, nil}

  defp worker(space, id) do
    case worker_in(space, id) do
      nil -> refuse(:member, "isn't in this space")
      member -> {:ok, member}
    end
  end

  defp worker_in(space, id) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      Repo.one(from m in Policy.members_who(space, :work), where: m.id == ^id)
    else
      :error -> nil
    end
  end

  @doc """
  Makes an issue from a message in a chat, which then links to it. Doing it twice gives
  the same issue.
  """
  def create_from_message(scope, chat_id, number) do
    with {:ok, _, space, _} <- Policy.record(scope, :work, Chat, chat_id),
         true <- number in 1..0x7FFFFFFFFFFFFFFF || {:error, :not_found} do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :work, space.id) do
          made =
            find(
              from i in Issue, where: i.space_id == ^space.id, where: i.message_number == ^number
            )

          message = message(space, chat_id, number)

          cond do
            made -> {:unchanged, made}
            message == nil -> {:error, :not_found}
            true -> insert_from(space, actor, chat_id, number, message.body["text"])
          end
        end
      end)
    end
  end

  defp message(space, chat_id, number) do
    Repo.one(
      from e in Event,
        where: e.space_id == ^space.id and e.number == ^number and e.kind == "message.posted",
        where: fragment("?->>'chat'", e.body) == ^chat_id
    )
  end

  # The first line names it. All of it is in the text when there is more.
  defp insert_from(space, actor, chat_id, number, text) do
    short = Words.title(text)

    attrs = %{
      "title" => short,
      "text" => if(short == text, do: "", else: text),
      "kind" => "feature"
    }

    issue = %Issue{chat_id: chat_id, message_number: number}
    Making.insert(Moves.context(space, actor), issue, attrs, nil)
  end

  @doc "The issues that were made from messages in a chat, by the message's number."
  def from_messages(scope, chat_id) do
    with {:ok, _, space, _} <- Policy.record(scope, :read, Chat, chat_id) do
      issues =
        Repo.all(
          from [issue: i] in Moves.query(),
            where: i.space_id == ^space.id and i.chat_id == ^chat_id,
            # Those that an agent proposed there have no message of their own.
            where: not is_nil(i.message_number)
        )

      {:ok, Map.new(issues, &{&1.message_number, &1})}
    end
  end

  ## Working on them

  @doc """
  Takes an issue. Only one member gets it: anyone else is told who has it, with
  `{:error, {:taken, name}}`. A person can also take one that waits for another issue,
  and an agent gets `{:error, :waits}`.
  """
  def claim(scope, issue_id) do
    change(scope, :work, issue_id, fn c, issue ->
      case {Moves.stage(issue).type, Moves.holder(issue)} do
        {:done, _} ->
          {:error, :finished}

        {:wait, _} ->
          if c.actor.kind == :agent and Order.waits?(issue),
            do: {:error, :waits},
            else: with_events(Making.give(c, issue, c.actor))

        {_, %{member: %{id: id}}} when id == c.actor.id ->
          {:unchanged, issue}

        {_, %{member: member}} ->
          {:error, {:taken, member.name}}
      end
    end)
  end

  @doc """
  Who can be given an issue in a space, as `{id, person}`: the people, the lead first. The id
  is what `give/3` and `create/3` take. Nobody chooses an agent for an issue.
  """
  def workers(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id),
         do: {:ok, for(w <- Making.workers(space), do: {w.id, w})}
  end

  @doc """
  Gives an issue that is Ready to someone who works in the space, but never to an agent role.
  If it waits for another one, they get it after that.
  """
  def give(scope, issue_id, member_id) do
    change(scope, :work, issue_id, fn c, issue ->
      case {Moves.stage(issue).type, Moves.holder(issue), worker_in(c.space, member_id)} do
        {:done, _, _} ->
          {:error, :finished}

        {:wait, _, nil} ->
          {:error, :not_found}

        {:wait, _, member} ->
          with_events(Making.give(c, issue, member))

        {_, %{member: member}, _} ->
          {:error, {:taken, member.name}}
      end
    end)
  end

  defp with_events({issue, events}), do: {:ok, issue, events}

  @doc """
  Lets agents take an issue that is Ready by themselves again, after a person took it from one
  or too many of them gave it back, see `Agentboard.Members.Crew.off/3`. Agents of the role
  that it's for take it then.
  """
  def let_agents(scope, issue_id) do
    change(scope, :work, issue_id, fn c, issue ->
      case {Moves.stage(issue).type, Crew.wanted(issue, c.flow)} do
        {:wait, name} when name != nil ->
          now = DateTime.utc_now()
          issue = issue |> Ecto.Changeset.change(role_asked_at: now) |> Repo.update!()
          {:ok, issue, Moves.event(c, issue, "issue.for_role", %{"role" => name})}

        {:wait, nil} ->
          {:error, :not_found}

        _ ->
          {:error, :invalid}
      end
    end)
  end

  @doc "Says that someone is still working on what they have, so the time starts again."
  def renew(scope, issue_id) do
    change(scope, :work, issue_id, fn c, issue ->
      with {:ok, claim} <- own_claim(c, issue) do
        if claim.until do
          Moves.renew(claim)
          {:ok, issue, Moves.event(c, issue, "claim.renewed")}
        else
          {:unchanged, issue}
        end
      end
    end)
  end

  @doc """
  Gives an issue back, so that it's Ready again. Whoever has it can, and who may `:take_back`.
  When a person takes it from an agent, no other one takes it by itself.
  """
  def release(scope, issue_id) do
    change(scope, :keep_up, issue_id, fn c, issue ->
      others? = :take_back in Policy.permissions(c.actor, c.space)

      case Moves.holder(issue) do
        %{member: member} when member.id == c.actor.id or others? ->
          if member.id == c.actor.id, do: Run.finish(c.run_id, :finished)
          {moved, entered} = Moves.release(c, issue)
          moved = if member.kind == :agent, do: Moves.stop_role(c, moved), else: moved
          body = if member.id == c.actor.id, do: %{}, else: %{"member" => member.name}
          if body != %{}, do: Moves.notify(member.id, issue, "released", %{"by" => c.actor.name})
          {:ok, moved, [Moves.event(c, issue, "issue.released", body) | entered]}

        _ ->
          {:error, :forbidden}
      end
    end)
  end

  @doc """
  The issues of a space that are Ready for an agent, as a map from the id to `{role, why}`.
  `why` says why none of them starts on it now:

    * `:full` - as many as may work do, so it waits for one of them
    * `:stopped` or `:tried`, see `Agentboard.Members.Crew.off/2`
    * `:no_money_here` - the space has nothing left for today
    * what `Agentboard.Members.Crew.lacks/3` answers
    * `nil` - one starts soon
  """
  def for_agents(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id) do
      waiting = Crew.waiting(from s in Space, where: s.id == ^space.id)
      names = waiting |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
      held_up = Map.new(names, &{&1, Crew.held_up(&1, space)})
      # What a role lacks says more than that it's full.
      full = Map.new(names, &{&1, if(held_up[&1] == nil, do: full(&1, space))})
      tries = Crew.tries(for {_, i} <- waiting, do: i.id)

      {:ok,
       Map.new(waiting, fn {n, i} ->
         {i.id, {n, held_up[n] || Crew.off(i, n, tries) || full[n]}}
       end)}
    end
  end

  defp full(name, space), do: if(Crew.full(AgentRole.get(name), space), do: :full)

  defp own_claim(c, issue) do
    case Moves.holder(issue) do
      %{claim: claim, member: %{id: id}} when id == c.actor.id -> {:ok, claim}
      _ -> {:error, :forbidden}
    end
  end

  @doc """
  Says how an issue did in its stage: `:passed` or `{:passed, summary}`, or
  `{:failed, problems}` with a list of texts. That is the only way forward, and the workflow decides where it leads.

  Where someone works, only whoever has it can say so, and it can't fail. Where someone
  checks, only the person or agent who was asked. `turn` is the one they saw. If the issue moved
  since, the answer is `{:error, :moved}`.

  An agent that hands in files says what `change` it made, see `Agentboard.Issues.Change`.
  """
  def result(scope, issue_id, turn, result, change \\ nil) do
    change(scope, :keep_up, issue_id, fn c, issue ->
      type = Moves.stage(issue).type
      needs = if type == :check, do: :review, else: :work

      cond do
        needs not in Policy.permissions(c.actor, c.space) -> {:error, :forbidden}
        issue.turn != turn -> {:error, :moved}
        type == :work and issue.waiting != nil -> {:error, :forbidden}
        type == :work and result == :passed -> hand_in(c, issue, change)
        type == :work -> {:error, :invalid}
        type == :check and issue.waiting == :review -> check(scope, c, issue, result)
        true -> {:error, :forbidden}
      end
    end)
  end

  defp hand_in(c, issue, change) do
    with {:ok, _} <- own_claim(c, issue) do
      # First, because an issue that is done afterwards stops whoever works on it.
      Run.finish(c.run_id, :finished)
      {issue, events} = Moves.hand_in(c, issue, change)
      {:ok, issue, events}
    end
  end

  defp check(scope, c, issue, result) do
    with :ok <- asked(scope, c, issue),
         {:ok, problems, summary} <- found(result) do
      # First too, because whoever checks is stopped when it moves.
      Run.finish(c.run_id, :finished)
      {issue, events} = Moves.checked(c, issue, problems, summary)
      {:ok, issue, events}
    end
  end

  # The one who was asked, who still has to be someone who may check it.
  defp asked(scope, c, issue) do
    with {:ok, _, _} <- Policy.space(scope, :review, c.space.id) do
      reviewers = Moves.reviewers(c.space, issue) ++ Moves.agents(c, issue)

      cond do
        issue.reviewer_id != c.actor.id -> {:error, :forbidden}
        not Enum.any?(reviewers, &(&1.id == c.actor.id)) -> {:error, :own_work}
        true -> :ok
      end
    end
  end

  defp found(:passed), do: {:ok, [], nil}

  defp found({:passed, summary}),
    do: with({:ok, summary} <- Words.tidy(summary, @message_length), do: {:ok, [], summary})

  defp found({:failed, [_ | _] = problems}) when length(problems) <= @problems do
    tidy = for p <- problems, {:ok, text} <- [Words.tidy(p, @problem_length)], do: text
    if length(tidy) == length(problems), do: {:ok, tidy, nil}, else: {:error, :invalid}
  end

  defp found({:failed, []}), do: {:error, :no_problems}
  defp found(_), do: {:error, :invalid}

  @doc """
  Moves an issue on without the check it waits for. It takes a reason, which its history
  and the board show. Needs `:skip_review`. If the owner requires a person for this kind
  of work and nobody saw it, it also needs `:skip_required_review`, or the answer is
  `{:error, :required}`.

  With a check or a stage for work after this one, it goes there and isn't finished yet.
  There is no way past bringing it into the project.
  """
  def skip_review(scope, issue_id, turn, reason) do
    change(scope, :skip_review, issue_id, fn c, issue ->
      with true <- issue.turn == turn || {:error, :moved},
           :yes <- skipping(c, issue),
           {:ok, reason} <- Words.tidy(reason, @problem_length) do
        {issue, events} = Moves.skip(c, issue, reason)
        {:ok, issue, events}
      else
        :no -> {:error, :forbidden}
        :required -> {:error, :required}
        {:error, :invalid} -> {:error, :no_reason}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  defp skipping(c, issue) do
    may = Policy.permissions(c.actor, c.space)

    cond do
      issue.waiting in [nil, :merge] or :skip_review not in may -> :no
      # It failed to fit into the project, and no check is left to skip.
      Moves.stage(issue).type != :check -> :no
      Moves.last_chance?(c, issue) and :skip_required_review not in may -> :required
      true -> :yes
    end
  end

  @doc """
  Decides about an issue that failed its check too often: `:once_more`, or
  `:someone_else`, which makes it Ready again. Only for the person who was asked.
  """
  def decide(scope, issue_id, turn, answer) when answer in [:once_more, :someone_else] do
    change(scope, :review, issue_id, fn c, issue ->
      cond do
        c.actor.kind != :person ->
          {:error, :forbidden}

        issue.turn != turn ->
          {:error, :moved}

        issue.waiting != :stuck ->
          {:error, :forbidden}

        true ->
          with :ok <- asked(scope, c, issue) do
            {moved, events} =
              if answer == :once_more,
                do: Moves.once_more(c, issue),
                else: Moves.release(c, issue)

            decided = Moves.event(c, issue, "issue.decided", %{"answer" => to_string(answer)})
            {:ok, moved, [decided | events]}
          end
      end
    end)
  end

  @doc """
  Lets someone else decide about an issue that waits, or takes that over. Any person in the
  space whose role allows reviews can do that, but nobody decides who worked on it. Where
  the stage asks for an agent, it can be one of those too, or `"role:Reviewer"` for any agent
  of the role that the stage names.
  """
  def ask_someone(scope, issue_id, member_id) do
    change(scope, :review, issue_id, fn c, issue ->
      able = Moves.reviewers(c.space, issue) ++ Moves.agents(c, issue)

      {member, came} =
        if c.actor.kind == :person and issue.waiting == :review,
          do: Moves.checker(c, issue, member_id),
          else: {nil, []}

      member = member || Enum.find(able, &(&1.id == member_id))

      cond do
        c.actor.kind != :person ->
          {:error, :forbidden}

        issue.waiting not in [:review, :stuck] ->
          {:error, :moved}

        member == nil ->
          {:error, :own_work}

        member.id == issue.reviewer_id ->
          {:unchanged, issue}

        true ->
          body = %{"asked" => member.name}
          {issue, events} = Moves.give_review(c, issue, member, body, issue.waiting)
          {:ok, Moves.follow_review(issue, c.actor), came ++ events}
      end
    end)
  end

  @doc """
  Changes what kind of work it is. An agent can mark work as security or data, but only a
  person can take that away, because such work may need a person's check.
  """
  def change_kind(scope, issue_id, kind) do
    change(scope, :work, issue_id, fn c, issue ->
      old = to_string(issue.kind)

      cond do
        kind not in Workflow.kinds() ->
          {:error, :invalid}

        kind == old ->
          {:unchanged, issue}

        issue.finished_at ->
          {:error, :finished}

        c.actor.kind != :person and old in Workflow.strict_kinds() ->
          {:error, :forbidden}

        true ->
          {:ok, new} = issue |> Issue.changeset(%{kind: kind}) |> Repo.update()
          body = %{"field" => "kind", "old" => old, "new" => kind}
          changed = Moves.event(c, new, "issue.changed", body)
          {new, events} = Moves.hold(c, new)
          {:ok, new, [changed | events]}
      end
    end)
  end

  ## Changing what it says

  @doc """
  Changes an issue: its `title`, `text`, `priority`, `epic`, and `checklist`, a list of
  texts. What isn't in `attrs` stays. `edits` is the version that someone saw. If somebody
  else changed its words since, the answer is `{:error, :changed}`.

  An agent that works on it or checks it starts again with the new words.
  """
  def edit(scope, issue_id, edits, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    change(scope, :work, issue_id, fn c, issue ->
      with :ok <- open(issue),
           true <- issue.edits == edits || {:error, :changed},
           {:ok, epic_id} <-
             if(attrs["epic"], do: epic(c.space, attrs["epic"]), else: {:ok, issue.epic_id}),
           {:ok, items} <-
             if(attrs["checklist"],
               do: checklist(issue, attrs["checklist"]),
               else: {:ok, issue.checklist}
             ) do
        issue
        |> Issue.changeset(Map.take(attrs, ~w(title text priority)))
        |> Ecto.Changeset.change(epic_id: epic_id, checklist: items)
        |> save(c, issue)
      end
    end)
  end

  defp open(%{finished_at: nil}), do: :ok
  defp open(_), do: {:error, :finished}

  defp save(%{valid?: true, changes: none}, _c, issue) when none == %{}, do: {:unchanged, issue}

  defp save(changeset, c, old) do
    fields = Map.keys(changeset.changes)
    # Another priority or epic takes nothing from someone who is changing the words.
    words? = fields -- [:priority, :epic_id] != []
    edits = if words?, do: old.edits + 1, else: old.edits

    with {:ok, new} <- Repo.update(Ecto.Changeset.change(changeset, edits: edits)) do
      if words?, do: Run.restart(new, c.run_id)
      if words?, do: Meaning.forget(new.id)
      if :epic_id in fields, do: parts_follow(new)

      events =
        for field <- [:title, :text, :priority, :checklist, :epic_id], field in fields do
          body = %{"old" => in_words(old, field), "new" => in_words(new, field)}
          name = if field == :epic_id, do: "epic", else: to_string(field)
          Moves.event(c, new, "issue.changed", Map.put(body, "field", name))
        end

      # Without what was left to do, it can be finished by its parts.
      {:ok, new, events ++ Order.go_on(c, new)}
    end
  end

  defp in_words(%{epic_id: nil}, :epic_id), do: nil
  defp in_words(%{epic_id: id}, :epic_id), do: Repo.get!(Epic, id).name
  defp in_words(issue, :checklist), do: Enum.map_join(issue.checklist, "\n", & &1["text"])
  defp in_words(issue, field), do: to_string(Map.fetch!(issue, field))

  # Parts serve the same goal as the whole.
  defp parts_follow(issue) do
    for part <- Repo.all(from i in Issue, where: i.parent_id == ^issue.id) do
      part |> Ecto.Changeset.change(epic_id: issue.epic_id) |> Repo.update!() |> parts_follow()
    end
  end

  @doc "Says whether something on the checklist is done, by its text."
  def tick(scope, issue_id, text, done?) when is_boolean(done?) do
    change(scope, :work, issue_id, fn c, issue ->
      with :ok <- open(issue),
           %{"done" => before} <- Enum.find(issue.checklist, &(&1["text"] == text)) do
        if before == done? do
          {:unchanged, issue}
        else
          items =
            for i <- issue.checklist,
                do: if(i["text"] == text, do: %{i | "done" => done?}, else: i)

          issue = issue |> Ecto.Changeset.change(checklist: items) |> Repo.update!()
          ticked = Moves.event(c, issue, "issue.ticked", %{"item" => text, "done" => done?})
          {:ok, issue, [ticked | Order.go_on(c, issue)]}
        end
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  @doc """
  Says whether an issue comes after another one. Until that is done, agents leave it alone.
  If the other one waits for this one already, the answer is `{:error, :circle}`.
  """
  def wait_for(scope, issue_id, other_id, wait?) when is_boolean(wait?) do
    change(scope, :work, issue_id, fn c, issue ->
      other = Moves.in_space(Issue, c.space, other_id)
      other = other && find(from i in Issue, where: i.id == ^other.id)
      on = other != nil and Enum.any?(Order.first(issue), &(&1.id == other.id))
      body = %{"other" => other && other.ref}

      cond do
        issue.finished_at ->
          {:error, :finished}

        other == nil ->
          {:error, :not_found}

        on == wait? ->
          {:unchanged, issue}

        not wait? ->
          Order.remove(issue, other)
          {:ok, issue, [Moves.event(c, issue, "issue.not_after", body) | Order.go_on(c, issue)]}

        other.finished_at ->
          {:error, :finished}

        not Order.possible?(issue, other) ->
          {:error, :circle}

        true ->
          Order.add(issue, other)
          {:ok, issue, Moves.event(c, issue, "issue.after", body)}
      end
    end)
  end

  @doc """
  Says that nobody will do an issue, and why. Its open parts end with it. It's finished
  then, but never counts as done. Only a person can, and taking it from someone else needs
  `:take_back`.
  """
  def drop(scope, issue_id, reason) do
    change(scope, :work, issue_id, fn c, issue ->
      all = [issue | open_parts(issue)]
      holders = for i <- all, %{member: m} <- [Moves.holder(i)], m.id != c.actor.id, do: m

      with true <- c.actor.kind == :person || {:error, :forbidden},
           :ok <- open(issue),
           true <-
             (holders == [] or :take_back in Policy.permissions(c.actor, c.space)) ||
               {:error, :forbidden},
           {:ok, reason} <- tidy_reason(reason) do
        # The whole first, or it would be done with the last of its parts.
        [{issue, events} | others] = Enum.map(all, &drop_one(c, &1.id, reason))
        {:ok, issue, events ++ Enum.flat_map(others, &elem(&1, 1))}
      end
    end)
  end

  defp tidy_reason(reason),
    do: with({:error, _} <- Words.tidy(reason, @problem_length), do: {:error, :no_reason})

  defp open_parts(issue) do
    for part <- Repo.all(from i in Issue, where: i.parent_id == ^issue.id),
        one <- [part | open_parts(part)],
        one.finished_at == nil,
        do: one
  end

  defp drop_one(c, id, reason) do
    issue = find(from i in Issue, where: i.id == ^id)

    with %{member: %{id: member_id}} when member_id != c.actor.id <- Moves.holder(issue),
         do:
           Moves.notify(member_id, issue, "dropped", %{"by" => c.actor.name, "reason" => reason})

    {issue, events} = Moves.drop(c, issue, reason)
    {issue, [Moves.event(c, issue, "issue.dropped", %{"reason" => reason}) | events]}
  end

  @doc "Writes about an issue. It stays in its history for whoever takes it next."
  def write(scope, issue_id, text) do
    with {:ok, text} <- Words.tidy(text, @message_length) do
      change(scope, :work, issue_id, fn c, issue ->
        {:ok, issue, Moves.event(c, issue, "issue.message", %{"text" => text})}
      end)
    else
      {:error, reason} ->
        # Someone without access hears that, and not what's wrong with the text.
        with {:ok, _, _, _} <- Policy.record(scope, :work, Issue, issue_id), do: {:error, reason}
    end
  end

  # Asks policy twice, as everywhere: to keep others from holding up the space, and then
  # again when nothing can change any more. The issue is read after that, so two members
  # who take it at the same moment can't both find it free.
  defp change(scope, action, issue_id, fun) do
    with {:ok, _, space, _} <- Policy.record(scope, action, Issue, issue_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, action, space.id) do
          issue = Moves.get!(issue_id)
          fun.(Map.put(Moves.context(space, actor), :run_id, scope.run_id), issue)
        end
      end)
    end
  end
end
