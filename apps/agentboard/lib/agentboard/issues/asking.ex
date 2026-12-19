defmodule Agentboard.Issues.Asking do
  @moduledoc """
  What members ask each other, see `Agentboard.Issues.Question`. Like
  `Agentboard.Issues.Moves` it doesn't ask policy, expects to run inside
  `Agentboard.Events.Log`, and returns events.

  While a question that `holds` is open, the work on its issue waits and nobody loses it.
  Once the issue moves, nobody needs that answer any more.

  `issue` is `nil` for a question about something else.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Issues.{AnswerTime, Handing, Issue, Moves, Question}
  alias Agentboard.Meetings.{Flow, Meeting}
  alias Agentboard.Members.Member
  alias Agentboard.{Policy, Repo, Workflow}
  alias Agentboard.Runs.Run
  alias Agentboard.Spaces.Settings

  # How long an agent has, before a person is asked.
  @agent_minutes 60

  @doc """
  Asks in the name of the actor. `attrs` are the rest. With `to: member` it's for them, and
  otherwise for the person who knows best.

  `asked_by: nil` says in the history that nobody in particular asked, for an automation.
  """
  def ask(c, issue, claim, attrs) do
    {asked_by, attrs} = Keyword.pop(attrs, :asked_by, c.actor)
    {to, attrs} = Keyword.pop(attrs, :to)
    question = struct!(Question, attrs)
    question = %{question | space_id: c.space.id, member_id: c.actor.id}
    question = %{question | issue_id: issue && issue.id, claim_id: claim && claim.id}

    case to || whom(c, issue, claim, question.kind, question) do
      nil ->
        {:error, :nobody}

      to ->
        question =
          Repo.insert!(%{question | to_id: to.id, due: due(c, issue, question, to)})

        if question.due, do: AnswerTime.plan(question)
        if claim && question.holds, do: Moves.stop_time(issue)

        body = %{"kind" => "#{question.kind}", "question" => question.text, "asked" => to.name}
        c = if asked_by, do: c, else: %{c | actor: %{id: nil}}
        {:ok, question, event(c, issue, question, "asked", body)}
    end
  end

  @doc "The issue that a question is about, or `nil`."
  def issue(%{issue_id: nil}), do: nil

  def issue(%{issue_id: id}),
    do: Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^id)

  # What happens to a question about an issue is in the history of that.
  defp event(c, nil, question, what, body) do
    about =
      if question.meeting_id do
        %{"meeting" => question.meeting_id, "title" => title(question)}
      else
        question = Repo.preload(question, :chat)

        %{
          "chat" => question.chat_id,
          "name" => question.chat.name,
          "message" => question.message_number
        }
      end

    {c.actor.id, "question.#{what}", Map.merge(about, body), List.wrap(question.meeting_id)}
  end

  defp event(c, issue, _question, "given", body),
    do: Moves.event(c, issue, "issue.question_given", body)

  defp event(c, issue, _question, what, body), do: Moves.event(c, issue, "issue.#{what}", body)

  defp title(question), do: Repo.get!(Meeting, question.meeting_id).title

  @doc """
  Who answers: whoever called the meeting or gave the issue knows best what they want, then
  whoever wrote it, then the same for what it's a part of, then the lead. Never who asks.
  """
  def whom(c, issue, claim, kind, question \\ %Question{}) do
    people = Enum.reject(people(c.space, kind), &(&1.id == (question.member_id || c.actor.id)))
    called = question.meeting_id && Repo.get!(Meeting, question.meeting_id)
    meant = called && called.issue_id && issue(called)
    claim = claim || holding(issue || meant)

    Enum.find_value(
      [called && called.by_id, claim && claim.by_id, issue && issue.by_id, meant && meant.by_id] ++
        wholes(issue || meant),
      List.first(people),
      fn id -> Enum.find(people, &(&1.id == id)) end
    )
  end

  # An agent that handed a part over may have the whole from a person.
  defp wholes(%{parent_id: id}) when id != nil do
    whole = Repo.get!(Issue, id)
    claim = holding(whole)
    [claim && claim.by_id, whole.by_id | wholes(whole)]
  end

  defp wholes(_), do: []

  defp holding(nil), do: nil
  defp holding(issue), do: with(%{claim: claim} <- Moves.holder(issue), do: claim)

  @doc "The people who may answer, the lead first. A command takes whoever may change the list."
  def people(space, kind), do: Repo.all(Policy.people_who(space, needs(kind)))

  @doc """
  The agents that can answer, those with a `job` if there is one. Only a question: an agent
  never allows anything, and never decides for others that couldn't agree. It doesn't have
  to do work itself, so one that only reviews can be asked too.
  """
  def agents(space, question, job \\ nil)
  def agents(_, %{kind: kind}, _) when kind != :question, do: []
  def agents(_, %{meeting_id: id}, _) when id != nil, do: []

  def agents(space, question, job) do
    able =
      from m in Policy.members_who(space, :post),
        where: m.kind == :agent and not is_nil(m.model)

    able = if question.member_id, do: where(able, [m], m.id != ^question.member_id), else: able
    Repo.all(if job, do: where(able, [m], m.job == ^job), else: able)
  end

  @doc "The permission that an answer takes."
  def needs(:command), do: :change_settings
  def needs(_), do: :work

  # An agent has its own time. Then a person is asked, so a job is planned in any case.
  defp due(_c, _issue, _question, %{kind: :agent}),
    do: DateTime.add(DateTime.utc_now(), @agent_minutes, :minute)

  defp due(c, issue, question, _to) do
    if c.settings.answer_hours > 0 and question.options != [] and small?(c, issue, question),
      do: DateTime.add(DateTime.utc_now(), c.settings.answer_hours, :hour)
  end

  @doc """
  Whether an answer can wait for nobody. Never for what an agent may do, and not about
  work that the owner can reserve for a person, or that touches logins. And only if someone's
  work waits for it.
  """
  def small?(_c, nil, _question), do: false

  def small?(c, issue, question) do
    question.kind == :question and question.holds and
      not Enum.any?(Moves.kinds(c, issue), &(&1 in ["touch" | Workflow.strict_kinds()]))
  end

  @doc "Saves an answer. With `by: nil` nobody gave one in time."
  def answered(c, issue, question, answer, by, allowed \\ nil) do
    question =
      question
      |> change(
        state: :answered,
        answer: answer,
        allowed: allowed,
        answered_by_id: by && by.id,
        answered_at: DateTime.utc_now()
      )
      |> Repo.update!()

    if issue && question.holds, do: Moves.go_on(issue)

    body = %{"kind" => "#{question.kind}", "question" => question.text, "answer" => answer}
    body = if by, do: body, else: Map.put(body, "nobody", true)
    {question, [event(c, issue, question, "answered", body) | settle_point(c, question, by)]}
  end

  # What a person decides about a meeting is the result of what it was about.
  defp settle_point(_c, %{meeting_id: nil}, _by), do: []

  defp settle_point(c, question, by) do
    meeting = Flow.read(question.meeting_id)

    if meeting.state == :open,
      do: elem(Flow.settle_item(c, meeting, question.answer, by), 1),
      else: []
  end

  @doc "Adds a command to the list of the space, so nobody is asked about it again."
  def always(c, words) do
    command = Settings.command(words)
    {old, version} = Settings.newest(c.space)

    with {:ok, new} <- Settings.update(old, %{command_list: old.command_list ++ [command]}) do
      case Settings.differences(old, new) do
        [] ->
          {:ok, []}

        changes ->
          Settings.insert(c.space, version + 1, new, c.actor)
          body = %{"version" => version + 1, "changes" => changes}
          {:ok, [{c.actor.id, "settings.changed", body}]}
      end
    end
  end

  @doc "A person lets someone else answer, and can follow it. Or they take it over."
  def pass(c, issue, question, member) do
    changes = [given_by_id: follower(c, question, member), seen_at: nil]
    give(c, issue, question |> change(changes) |> Repo.update!(), member)
  end

  @doc "Someone else answers from now on."
  def give(c, issue, question, member, reason \\ nil) do
    due = due(c, issue, question, member)
    Run.stop_advice(question)
    question = question |> change(to_id: member.id, due: due) |> Repo.update!()
    if due, do: AnswerTime.plan(question)
    body = %{"asked" => member.name}
    body = if reason, do: Map.put(body, "reason", reason), else: body
    {question, [event(c, issue, question, "given", body)]}
  end

  defp follower(c, question, member) do
    cond do
      member.id != c.actor.id -> c.actor.id
      question.given_by_id == c.actor.id -> nil
      true -> question.given_by_id
    end
  end

  @doc """
  The agent that was asked can't answer, and says why. A person gets the question. If there
  is nobody but whoever asked, the reason is all they get.
  """
  def to_person(c, issue, question, reason) do
    claim = question.claim_id && Repo.get!(Agentboard.Issues.Claim, question.claim_id)

    case whom(c, issue, claim, question.kind, question) do
      nil ->
        Run.stop_advice(question)
        answered(c, issue, question, reason, Repo.get!(Member, question.to_id))

      person ->
        give(c, issue, question, person, reason)
    end
  end

  @doc """
  The agent that was asked can't answer, and says why. If it handed over what this is about,
  and got its own work from another agent, that one is asked. Otherwise a person is.
  """
  def to_above(c, issue, question, agent, reason) do
    case issue && question.kind == :question && Handing.above(c.space, issue, agent) do
      %{id: id} = member when id != question.member_id -> give(c, issue, question, member, reason)
      _ -> to_person(c, issue, question, reason)
    end
  end

  @doc "The issue moved, so what its holder asked is over. Others still want to know."
  def withdraw(issue) do
    over = from q in Question.open(), where: q.issue_id == ^issue.id and q.holds
    for q <- Repo.all(over), do: Run.stop_advice(q)
    Repo.update_all(over, set: [state: :withdrawn])
  end

  @doc "Someone may do more or less than before. Others answer for who can't any more."
  def settle(c) do
    # A question about a meeting is the meeting's, whoever asked.
    workers = from m in Policy.members_who(c.space, :work), select: m.id

    Repo.update_all(
      from(q in Question.open(),
        where: q.space_id == ^c.space.id and is_nil(q.meeting_id),
        where: q.member_id not in subquery(workers)
      ),
      set: [state: :withdrawn]
    )

    open =
      Repo.all(
        from q in Question.open(), where: q.space_id == ^c.space.id, order_by: q.inserted_at
      )

    Enum.flat_map(open, fn question ->
      able = people(c.space, question.kind) ++ agents(c.space, question)

      if Enum.any?(able, &(&1.id == question.to_id)),
        do: [],
        else: elem(to_other(c, issue(question), question), 1)
    end)
  end

  defp to_other(c, issue, question) do
    case whom(c, issue, nil, question.kind, question) do
      nil -> {question |> change(state: :withdrawn) |> Repo.update!(), []}
      person -> give(c, issue, question, person)
    end
  end
end
