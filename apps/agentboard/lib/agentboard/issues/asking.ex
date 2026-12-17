defmodule Agentboard.Issues.Asking do
  @moduledoc """
  What agents ask people, see `Agentboard.Issues.Question`. Like `Agentboard.Issues.Moves`
  it doesn't ask policy, expects to run inside `Agentboard.Events.Log`, and returns events.

  While a question is open, the agent's work on that issue waits and nobody loses it. Once
  the issue moves, nobody needs the answer any more.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Issues.{AnswerTime, Moves, Question}
  alias Agentboard.Members.Member
  alias Agentboard.{Policy, Repo, Workflow}
  alias Agentboard.Spaces.Settings

  @doc "Asks for someone who has the issue, or would like to take it. `attrs` are the rest."
  def ask(c, issue, claim, attrs) do
    question = struct!(Question, attrs)

    case whom(c, issue, claim, question.kind) do
      nil ->
        {:error, :nobody}

      to ->
        question =
          Repo.insert!(%{
            question
            | space_id: c.space.id,
              issue_id: issue.id,
              claim_id: claim && claim.id,
              member_id: c.actor.id,
              to_id: to.id,
              due: due(c, issue, question)
          })

        if question.due, do: AnswerTime.plan(question)
        if claim, do: Moves.stop_time(issue)

        body = %{"kind" => "#{question.kind}", "question" => question.text, "asked" => to.name}
        {:ok, question, Moves.event(c, issue, "issue.asked", body)}
    end
  end

  @doc """
  Who answers: whoever gave the issue knows best what they want, then whoever wrote it, then
  the lead.
  """
  def whom(c, issue, claim, kind) do
    people = people(c.space, kind)

    Enum.find_value([claim && claim.by_id, issue.by_id], List.first(people), fn id ->
      Enum.find(people, &(&1.id == id))
    end)
  end

  @doc "The people who may answer, the lead first. A command takes whoever may change the list."
  def people(space, kind), do: Repo.all(Policy.people_who(space, needs(kind)))

  @doc "The permission that an answer takes."
  def needs(:command), do: :change_settings
  def needs(_), do: :work

  defp due(c, issue, question) do
    if c.settings.answer_hours > 0 and question.options != [] and small?(c, issue, question),
      do: DateTime.add(DateTime.utc_now(), c.settings.answer_hours, :hour)
  end

  @doc """
  Whether an answer can wait for nobody. Never for what an agent may do, and not about
  work that the owner can reserve for a person, or that touches logins.
  """
  def small?(c, issue, question) do
    question.kind == :question and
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

    # Its time starts again, because it can go on now.
    with %{claim: %{id: id} = claim} when id == question.claim_id <- Moves.holder(issue),
         do: Moves.renew(claim)

    body = %{"kind" => "#{question.kind}", "question" => question.text, "answer" => answer}
    body = if by, do: body, else: Map.put(body, "nobody", true)
    {question, [Moves.event(c, issue, "issue.answered", body)]}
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

  @doc "Lets someone else answer."
  def give(c, issue, question, member) do
    question = question |> change(to_id: member.id) |> Repo.update!()
    {question, [Moves.event(c, issue, "issue.question_given", %{"asked" => member.name})]}
  end

  @doc "The issue moved, so its questions are over."
  def withdraw(issue) do
    Repo.update_all(from(q in Question.open(), where: q.issue_id == ^issue.id),
      set: [state: :withdrawn]
    )
  end

  @doc "Someone may do more or less than before. Others answer for who can't any more."
  def settle(c) do
    workers = from m in Policy.members_who(c.space, :work), select: m.id

    Repo.update_all(
      from(q in Question.open(),
        where: q.space_id == ^c.space.id and q.member_id not in subquery(workers)
      ),
      set: [state: :withdrawn]
    )

    open =
      Repo.all(
        from q in Question.open(), where: q.space_id == ^c.space.id, order_by: q.inserted_at
      )

    Enum.flat_map(open, fn question ->
      people = people(c.space, question.kind)

      case Enum.any?(people, &(&1.id == question.to_id)) || List.first(people) do
        %Member{} = other ->
          issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^question.issue_id)
          elem(give(c, issue, question, other), 1)

        _ ->
          []
      end
    end)
  end
end
