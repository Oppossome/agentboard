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
  """
  import Ecto.Query
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Issues.{Issue, Moves, Notice, Question, Result, Words}
  alias Agentboard.{Policy, Repo, Workflow}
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
  and `skipped` those where a check of the newest version was skipped. `asking` holds those
  with a question that waits for an answer.
  """
  def board(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      {%{workflow: workflow}, _} = Settings.newest(space)
      all = from [issue: i] in Moves.query(), where: i.space_id == ^space.id
      open = Repo.all(from i in all, where: is_nil(i.finished_at), order_by: i.number)

      finished =
        Repo.all(
          from i in all,
            where: not is_nil(i.finished_at),
            order_by: [desc: i.finished_at],
            limit: @finished
        )

      counts =
        Repo.all(
          from i in Issue,
            where: i.space_id == ^space.id,
            group_by: i.stage,
            select: {i.stage, count()}
        )

      {:ok,
       %{
         workflow: workflow,
         issues: Repo.preload(open ++ finished, [:reviewer, :space, claim: :member]),
         counts: Map.new(counts),
         sent_back: sent_back(open, workflow),
         skipped: skipped(open ++ finished),
         asking: asking(space)
       }}
    end
  end

  defp sent_back(issues, workflow) do
    work = for %{type: :work, id: id} <- workflow.stages, do: id
    ids = for i <- issues, i.stage in work, do: i.id

    from(r in Result,
      where: r.issue_id in ^ids,
      distinct: r.issue_id,
      order_by: [r.issue_id, desc: r.inserted_at],
      select: {r.issue_id, r.passed or r.skipped}
    )
    |> Repo.all()
    |> Enum.reject(&elem(&1, 1))
    |> MapSet.new(&elem(&1, 0))
  end

  defp asking(space) do
    from(q in Question.open(), where: q.space_id == ^space.id, select: q.issue_id)
    |> Repo.all()
    |> MapSet.new()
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
          claim: :member,
          changes: :member,
          results: :member,
          questions: [:member, :to, :answered_by]
        ])

      c = Moves.context(space, actor)

      {:ok,
       %{
         issue: issue,
         stage: Moves.stage(issue),
         reviewers: Moves.reviewers(space, issue),
         agents: Moves.agents(c, issue),
         kinds: Moves.kinds(c, issue),
         skipping: skipping(c, issue)
       }}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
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
    with_actor(scope, fn actor ->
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

  @doc "What this member should know about issues and hasn't closed yet, oldest first."
  def notices(scope) do
    with_actor(scope, fn actor ->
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

      ids = Enum.map(notices, & &1.issue_id)

      issues =
        from([issue: i] in Moves.query(), where: i.id in ^ids)
        |> Repo.all()
        |> Repo.preload(:space)
        |> Map.new(&{&1.id, &1})

      for n <- notices, do: %{n | issue: issues[n.issue_id]}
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

  defp with_actor(scope, fun) do
    case Policy.actor(scope) do
      {:ok, actor} -> fun.(actor)
      {:error, _} -> []
    end
  end

  ## Making issues

  @doc """
  Adds an issue, with a `title`, a `text` and a `kind`. With a `member`, the id of a
  person or agent who works in the space, they have it at once. Otherwise it's Ready for
  anyone.
  """
  def create(scope, space_id, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    with {:ok, _, space} <- Policy.space(scope, :work, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :work, space.id),
             {:ok, member} <- worker(space, attrs["member"]),
             do: insert(space, actor, %Issue{}, attrs, member)
      end)
    end
  end

  defp worker(_space, none) when none in [nil, ""], do: {:ok, nil}

  defp worker(space, id) do
    case worker_in(space, id) do
      nil ->
        changeset = Ecto.Changeset.change(%Issue{})
        error = Ecto.Changeset.add_error(changeset, :member, "isn't in this space")
        {:error, %{error | action: :insert}}

      member ->
        {:ok, member}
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
    with {:ok, space} <- space_of(Chat, scope, :work, chat_id),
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
    line = text |> String.split("\n", parts: 2) |> hd() |> String.trim()
    short = if String.length(line) > 80, do: String.slice(line, 0, 79) <> "…", else: line

    attrs = %{
      "title" => short,
      "text" => if(short == text, do: "", else: text),
      "kind" => "feature"
    }

    insert(space, actor, %Issue{chat_id: chat_id, message_number: number}, attrs, nil)
  end

  defp insert(space, actor, issue, attrs, member) do
    c = Moves.context(space, actor)
    ready = hd(c.flow.stages)
    last = Repo.one(from i in Issue, where: i.space_id == ^space.id, select: max(i.number)) || 0

    issue = %{
      issue
      | space_id: space.id,
        by_id: actor.id,
        number: last + 1,
        stage: ready.id,
        settings_version: c.version
    }

    with {:ok, issue} <- Repo.insert(Issue.changeset(issue, attrs)) do
      issue = %{issue | ref: "#{space.prefix}-#{issue.number}"}
      body = %{"kind" => to_string(issue.kind), "message" => issue.message_number}
      {issue, entered} = Moves.enter(c, issue, ready)
      {issue, taken} = give_to(c, issue, member)
      {:ok, issue, [Moves.event(c, issue, "issue.created", body) | entered ++ taken]}
    end
  end

  defp give_to(_c, issue, nil), do: {issue, []}

  defp give_to(%{actor: actor} = c, issue, member) do
    {issue, entered} = Moves.take(c, issue, member)

    if member.id == actor.id do
      {issue, [Moves.event(c, issue, "issue.claimed") | entered]}
    else
      Moves.notify(member.id, issue, "given", %{"by" => actor.name})
      {issue, [Moves.event(c, issue, "issue.given", %{"member" => member.name}) | entered]}
    end
  end

  @doc "The issues that were made from messages in a chat, by the message's number."
  def from_messages(scope, chat_id) do
    with {:ok, space} <- space_of(Chat, scope, :read, chat_id) do
      issues =
        Repo.all(
          from [issue: i] in Moves.query(),
            where: i.space_id == ^space.id and i.chat_id == ^chat_id
        )

      {:ok, Map.new(issues, &{&1.message_number, &1})}
    end
  end

  ## Working on them

  @doc """
  Takes an issue. Only one member gets it: anyone else is told who has it, with
  `{:error, {:taken, name}}`.
  """
  def claim(scope, issue_id) do
    change(scope, :work, issue_id, fn c, issue ->
      case {Moves.stage(issue).type, Moves.holder(issue)} do
        {:done, _} ->
          {:error, :finished}

        {:wait, _} ->
          {issue, entered} = Moves.take(c, issue, c.actor)
          {:ok, issue, [Moves.event(c, issue, "issue.claimed") | entered]}

        {_, %{member: %{id: id}}} when id == c.actor.id ->
          {:unchanged, issue}

        {_, %{member: member}} ->
          {:error, {:taken, member.name}}
      end
    end)
  end

  @doc "The people and agents who can be given an issue in a space, the lead first."
  def workers(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id),
         do: {:ok, Repo.all(Policy.members_who(space, :work))}
  end

  @doc "Gives an issue that is Ready to a person or agent who works in the space."
  def give(scope, issue_id, member_id) do
    change(scope, :work, issue_id, fn c, issue ->
      case {Moves.stage(issue).type, Moves.holder(issue), worker_in(c.space, member_id)} do
        {:done, _, _} ->
          {:error, :finished}

        {:wait, _, nil} ->
          {:error, :not_found}

        {:wait, _, member} ->
          {issue, events} = give_to(c, issue, member)
          {:ok, issue, events}

        {_, %{member: member}, _} ->
          {:error, {:taken, member.name}}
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

  @doc "Gives an issue back, so that it's Ready again. Whoever has it can, and who may `:take_back`."
  def release(scope, issue_id) do
    change(scope, :keep_up, issue_id, fn c, issue ->
      others? = :take_back in Policy.permissions(c.actor, c.space)

      case Moves.holder(issue) do
        %{member: member} when member.id == c.actor.id or others? ->
          if member.id == c.actor.id, do: Run.finish(c.run_id, :finished)
          {moved, entered} = Moves.release(c, issue)
          body = if member.id == c.actor.id, do: %{}, else: %{"member" => member.name}
          if body != %{}, do: Moves.notify(member.id, issue, "released", %{"by" => c.actor.name})
          {:ok, moved, [Moves.event(c, issue, "issue.released", body) | entered]}

        _ ->
          {:error, :forbidden}
      end
    end)
  end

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
  the stage asks for an agent, it can be one of those too.
  """
  def ask_someone(scope, issue_id, member_id) do
    change(scope, :review, issue_id, fn c, issue ->
      able = Moves.reviewers(c.space, issue) ++ Moves.agents(c, issue)
      member = Enum.find(able, &(&1.id == member_id))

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
          {:ok, issue, events}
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

  @doc "Writes about an issue. It stays in its history for whoever takes it next."
  def write(scope, issue_id, text) do
    with {:ok, text} <- Words.tidy(text, @message_length) do
      change(scope, :work, issue_id, fn c, issue ->
        {:ok, issue, Moves.event(c, issue, "issue.message", %{"text" => text})}
      end)
    else
      {:error, reason} ->
        # Someone without access hears that, and not what's wrong with the text.
        with {:ok, _} <- space_of(Issue, scope, :work, issue_id), do: {:error, reason}
    end
  end

  # Asks policy twice, as everywhere: to keep others from holding up the space, and then
  # again when nothing can change any more. The issue is read after that, so two members
  # who take it at the same moment can't both find it free.
  defp change(scope, action, issue_id, fun) do
    with {:ok, space} <- space_of(Issue, scope, action, issue_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, action, space.id) do
          issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^issue_id)
          fun.(Map.put(Moves.context(space, actor), :run_id, scope.run_id), issue)
        end
      end)
    end
  end

  # The space of an issue or a chat. One that is hidden looks the same as none.
  defp space_of(schema, scope, action, id) do
    with {:ok, _} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(id),
         %{space_id: space_id} <- Repo.get(schema, id),
         {:ok, _, %Space{} = space} <- Policy.space(scope, action, space_id) do
      {:ok, space}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end
end
