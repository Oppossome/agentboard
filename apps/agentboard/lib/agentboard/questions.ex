defmodule Agentboard.Questions do
  @moduledoc """
  What agents ask people while they work, see `Agentboard.Issues.Question`. Only
  `Agentboard.Desk` asks. Here are the answers.

  One person is asked, and anyone else who may answer can take that over.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Asking, Moves, Question, Words}
  alias Agentboard.{Policy, Repo}

  @longest 2_000

  @doc "The questions that wait for this member, the oldest first."
  def waiting(scope) do
    case Policy.actor(scope) do
      {:ok, actor} ->
        questions =
          Repo.all(
            from q in Question.open(),
              join: s in subquery(Policy.own_spaces(actor)),
              on: s.id == q.space_id,
              where: q.to_id == ^actor.id,
              order_by: q.inserted_at,
              preload: [:space, :member, :to]
          )

        ids = Enum.map(questions, & &1.issue_id)
        issues = Repo.all(from [issue: i] in Moves.query(), where: i.id in ^ids)
        issues = Map.new(issues, &{&1.id, &1})
        for q <- questions, do: %{q | issue: %{issues[q.issue_id] | space: q.space}}

      {:error, _} ->
        []
    end
  end

  @doc "The people who may answer a question, the lead first."
  def people(scope, id) do
    with {:ok, question} <- find(scope, id),
         {:ok, _, space} <- Policy.space(scope, :read, question.space_id),
         do: {:ok, Asking.people(space, question.kind)}
  end

  @doc """
  Answers a question. Only for the person who was asked, see `give/3`.

    * For a question, `{:option, number}` starting with 1, or a text of one's own
    * For a command, `:once`, `:always` to put it on the list of the space, or `:no`
    * For anything else that an agent wants to do, `:yes` or `:no`
  """
  def answer(scope, id, answer) do
    change(scope, id, fn c, issue, question ->
      with true <- question.to_id == c.actor.id || {:error, :forbidden},
           {:ok, text, allowed} <- read(question, answer),
           {:ok, more} <-
             if(answer == :always, do: Asking.always(c, question.words), else: {:ok, []}) do
        {question, events} = Asking.answered(c, issue, question, text, c.actor, allowed)
        {:ok, question, events ++ more}
      end
    end)
  end

  defp read(%{kind: :question} = q, {:option, number}) when number in 1..length(q.options)//1,
    do: {:ok, Enum.at(q.options, number - 1), nil}

  defp read(%{kind: :question}, text) when is_binary(text),
    do: with({:ok, text} <- Words.tidy(text, @longest), do: {:ok, text, nil})

  defp read(%{kind: :command} = question, answer) when answer in [:once, :always, :no] do
    if answer == :always and not Question.listable?(question),
      do: {:error, :invalid},
      else: {:ok, to_string(answer), answer != :no}
  end

  defp read(%{kind: kind}, answer) when kind in [:files, :work] and answer in [:yes, :no],
    do: {:ok, to_string(answer), answer == :yes}

  defp read(_, _), do: {:error, :invalid}

  @doc "Lets another person answer, or takes that over. They have to be allowed to as well."
  def give(scope, id, member_id) do
    change(scope, id, fn c, issue, question ->
      member = Enum.find(Asking.people(c.space, question.kind), &(&1.id == member_id))

      cond do
        member == nil ->
          {:error, :not_found}

        member.id == question.to_id ->
          {:unchanged, question}

        true ->
          {question, events} = Asking.give(c, issue, question, member)
          {:ok, question, events}
      end
    end)
  end

  defp change(scope, id, fun) do
    with {:ok, question} <- find(scope, id),
         needed = Asking.needs(question.kind),
         {:ok, _, space} <- Policy.space(scope, needed, question.space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, needed, space.id),
             # Nobody answers an agent in place of a person.
             true <- actor.kind == :person || {:error, :forbidden},
             %Question{state: :open} = question <- Repo.get!(Question, id) do
          issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^question.issue_id)
          fun.(Moves.context(space, actor), issue, question)
        else
          %Question{} -> {:error, :moved}
          {:error, reason} -> {:error, reason}
        end
      end)
    end
  end

  # One in a space that someone can't read looks the same as none.
  defp find(scope, id) do
    with {:ok, _} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(id),
         %Question{} = question <- Repo.get(Question, id),
         {:ok, _, _} <- Policy.space(scope, :read, question.space_id) do
      {:ok, question}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end
end
