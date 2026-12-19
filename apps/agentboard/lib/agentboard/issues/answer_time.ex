defmodule Agentboard.Issues.AnswerTime do
  @moduledoc """
  Nobody answered in time. If an agent was asked, a person gets the question. Otherwise what
  the agent recommended counts, but only for a question that is small then too, see
  `Agentboard.Issues.Asking.small?/3`.
  """
  use Oban.Worker, queue: :timers, max_attempts: 20
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Asking, Moves, Question}
  alias Agentboard.Repo

  def plan(question),
    do:
      %{question: question.id, due: question.due}
      |> new(scheduled_at: question.due)
      |> Oban.insert!()

  @impl true
  def perform(%{args: %{"question" => id} = args}) do
    with {:ok, _} <-
           Log.write(Repo.get!(Question, id).space_id, fn -> answer(id, args["due"]) end),
         do: :ok
  end

  defp answer(id, due) do
    question = Question |> Repo.get!(id) |> Repo.preload([:space, :to])
    issue = Asking.issue(question)
    c = Moves.context(question.space, nil)

    cond do
      question.state != :open ->
        {:unchanged, question}

      # Someone else was asked since, and has a time of their own.
      due != nil and (question.due == nil or DateTime.to_iso8601(question.due) != due) ->
        {:unchanged, question}

      question.to.kind == :agent ->
        reason = "#{question.to.name} didn't answer in time."
        {question, events} = Asking.to_person(c, issue, question, reason)
        {:ok, question, events}

      Asking.small?(c, issue, question) ->
        {question, events} = Asking.answered(c, issue, question, hd(question.options), nil)
        {:ok, question, events}

      true ->
        # Someone has to answer after all, so nobody is told otherwise.
        {:unchanged, question |> Ecto.Changeset.change(due: nil) |> Repo.update!()}
    end
  end
end
