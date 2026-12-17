defmodule Agentboard.Issues.AnswerTime do
  @moduledoc """
  Nobody answered a small question in time, so what the agent recommended counts. Only for
  those that are small then too, see `Agentboard.Issues.Asking.small?/3`.
  """
  use Oban.Worker, queue: :timers, max_attempts: 20
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Asking, Moves, Question}
  alias Agentboard.Repo

  def plan(question),
    do: %{question: question.id} |> new(scheduled_at: question.due) |> Oban.insert!()

  @impl true
  def perform(%{args: %{"question" => id}}) do
    with {:ok, _} <- Log.write(Repo.get!(Question, id).space_id, fn -> answer(id) end), do: :ok
  end

  defp answer(id) do
    question = Question |> Repo.get!(id) |> Repo.preload(:space)
    issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^question.issue_id)
    c = Moves.context(question.space, nil)

    cond do
      question.state != :open ->
        {:unchanged, question}

      Asking.small?(c, issue, question) ->
        {question, events} = Asking.answered(c, issue, question, hd(question.options), nil)
        {:ok, question, events}

      true ->
        # Someone has to answer after all, so nobody is told otherwise.
        {:unchanged, question |> Ecto.Changeset.change(due: nil) |> Repo.update!()}
    end
  end
end
