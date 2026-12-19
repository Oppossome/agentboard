defmodule Agentboard.Runs.TakeOver do
  @moduledoc """
  Who goes on when the run of an agent ended without a result, because someone stopped it or
  it failed too often. Nobody may wait for something that nobody does, so each kind of run
  needs its answer here. Like `Agentboard.Issues.Moves` it doesn't ask policy, expects to run
  inside `Agentboard.Events.Log`, and returns events.

  Tests and merges aren't here: the program tries those again by itself. Neither are answers
  and what an agent says after listening, because nobody's work waits for those.
  """
  alias Agentboard.Issues.{Asking, Moves, Planning, Question}
  alias Agentboard.Meetings.Flow
  alias Agentboard.Repo

  @doc "Lets someone else go on. `reason` says why in words, or is `nil`."
  def events(c, run, reason)

  # Anyone can take it now.
  def events(c, %{kind: :work} = run, _reason) do
    {issue, events} = Moves.release(c, Moves.get!(run.issue_id))
    [Moves.event(c, issue, "issue.released") | events]
  end

  # A person checks it.
  def events(c, %{kind: :review} = run, reason),
    do: elem(Moves.ask_person(c, Moves.get!(run.issue_id), reason), 1)

  # Nobody waits for the plan any more.
  def events(c, %{kind: :plan} = run, reason) do
    case Planning.pending(%{id: run.issue_id}) do
      nil -> []
      plan -> elem(Planning.failed(c, plan, reason), 1)
    end
  end

  # A person answers.
  def events(c, %{kind: :advise} = run, reason) do
    question = Repo.get!(Question, run.question_id)
    elem(Asking.to_person(c, Asking.issue(question), question, reason), 1)
  end

  # The next one speaks.
  def events(c, %{kind: :turn} = run, _reason),
    do: elem(Flow.skip(c, Flow.read(run.meeting_id)), 1)
end
