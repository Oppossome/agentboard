defmodule Agentboard.Questions do
  @moduledoc """
  What members ask each other, see `Agentboard.Issues.Question`. Agents ask through
  `Agentboard.Desk`, and so do they answer. Here is what people do.

  One member is asked, and any person who may answer can take that over. Whoever asked or
  passed it on can follow it, see `asked/1`.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Asking, Moves, Question, Words}
  alias Agentboard.Members.{AgentRole, Crew}
  alias Agentboard.{Chats, Policy, Repo}

  @longest 2_000
  @shown 50

  @doc "The questions that wait for this member, the oldest first."
  def waiting(scope) do
    Policy.with_actor(scope, fn actor ->
      questions =
        Repo.all(
          from q in Question.open(),
            join: s in subquery(Policy.own_spaces(actor)),
            on: s.id == q.space_id,
            where: q.to_id == ^actor.id,
            order_by: q.inserted_at,
            preload: [:space, :member, :to]
        )

      with_about(questions)
    end)
  end

  defp with_about(questions) do
    issues = Moves.by_id(Enum.map(questions, & &1.issue_id))

    for q <- Repo.preload(questions, [:meeting, :chat]) do
      issue = issues[q.issue_id]
      %{q | issue: issue && %{issue | space: q.space}}
    end
  end

  @doc """
  What this member asked or passed on and follows, the oldest first. It's there until they
  have seen the answer, see `close/2`. Whoever only passed it on doesn't get the answer if a
  person asked.
  """
  def asked(scope) do
    Policy.with_actor(scope, fn actor ->
      Repo.all(
        from q in Question,
          join: s in subquery(Policy.own_spaces(actor)),
          on: s.id == q.space_id,
          join: m in assoc(q, :member),
          where: q.member_id == ^actor.id or q.given_by_id == ^actor.id,
          where:
            (q.state == :open and q.to_id != ^actor.id) or
              (q.state == :answered and is_nil(q.seen_at) and
                 (is_nil(q.answered_by_id) or q.answered_by_id != ^actor.id) and
                 (q.member_id == ^actor.id or m.kind == :agent)),
          order_by: q.inserted_at,
          limit: 50,
          preload: [:space, :member, :to, :answered_by]
      )
      |> with_about()
    end)
  end

  @doc "Closes an answer that this member has seen."
  def close(scope, id) do
    with {:ok, actor} <- Policy.actor(scope),
         {:ok, question} <- find(scope, id),
         true <- actor.id in [question.member_id, question.given_by_id] || {:error, :forbidden} do
      question |> Ecto.Changeset.change(seen_at: DateTime.utc_now()) |> Repo.update!()
      Log.announce_unread([actor.id])
      :ok
    end
  end

  @doc "The questions that came out of the messages of a chat, the oldest first."
  def in_chat(scope, chat_id) do
    with {:ok, chat} <- Chats.get(scope, chat_id) do
      {:ok,
       Repo.all(
         from q in Question,
           where: q.chat_id == ^chat.id and q.state != :withdrawn,
           order_by: q.inserted_at,
           preload: [:member, :to, :answered_by, :given_by]
       )}
    end
  end

  @doc "What agents asked each other in a space: the open ones, and then the newest."
  def between_agents(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id) do
      questions =
        Repo.all(
          from q in Question,
            join: m in assoc(q, :member),
            join: t in assoc(q, :to),
            where: q.space_id == ^space.id and m.kind == :agent and t.kind == :agent,
            where: q.state != :withdrawn,
            order_by: [desc: q.state == :open, desc: q.inserted_at],
            limit: @shown,
            preload: [:space, :answered_by, member: m, to: t]
        )

      {:ok, with_about(questions)}
    end
  end

  @doc """
  The people and agents that someone can ask in a space, people first. In the end the agent
  roles that have no agents yet, which are asked with `"role:Engineer"`.
  """
  def able(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :work, space_id) do
      asking = %Question{kind: :question, member_id: actor.id}

      {:ok,
       Enum.reject(Asking.people(space, :question), &(&1.id == actor.id)) ++
         Asking.agents(space, asking) ++ Crew.nobody_yet(space)}
    end
  end

  @doc """
  Asks someone, a person or an agent. `about` is `{:issue, id}`, or `{:chat, id, number}` for
  a message. No work waits for the answer. Only people ask here.
  """
  def ask(scope, about, member_id, text) do
    with {:ok, space_id, attrs} <- about(scope, about),
         {:ok, _, _} <- Policy.space(scope, :work, space_id),
         {:ok, text} <- Words.tidy(text, @longest) do
      Log.write(space_id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :work, space_id),
             true <- actor.kind == :person || {:error, :forbidden},
             {:ok, able} <- able(scope, space.id),
             %{} = to <-
               Enum.find(able, &(AgentRole.key(&1) == member_id)) || {:error, :not_found} do
          {to, came} = Crew.someone(to)
          attrs = attrs ++ [kind: :question, text: text, holds: false, to: to]
          {issue, attrs} = Keyword.pop(attrs, :issue)

          with {:ok, question, events} <-
                 Asking.ask(Moves.context(space, actor), issue, nil, attrs),
               do: {:ok, question, [came, events]}
        end
      end)
    end
  end

  defp about(scope, {:chat, id, number}) do
    with {:ok, chat} <- Chats.get(scope, id),
         {:ok, %{top: top}} <- Chats.thread(scope, chat.id, number),
         do: {:ok, chat.space_id, [chat_id: chat.id, message_number: top.number]}
  end

  defp about(scope, {:issue, id}) do
    with {:ok, _, space, issue} <- Policy.record(scope, :read, Moves.query(), id),
         do: {:ok, space.id, [issue: issue]}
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

  defp read(%{kind: :files}, answer) when answer in [:yes, :no],
    do: {:ok, to_string(answer), answer == :yes}

  defp read(_, _), do: {:error, :invalid}

  @doc "The agents that can answer a question. None if only a person can."
  def agents(scope, id) do
    with {:ok, question} <- find(scope, id),
         {:ok, _, space} <- Policy.space(scope, :read, question.space_id),
         do: {:ok, Asking.agents(space, question)}
  end

  @doc """
  Lets another person or an agent answer, or takes that over. They have to be allowed to as
  well.
  """
  def give(scope, id, member_id) do
    change(scope, id, fn c, issue, question ->
      able = Asking.people(c.space, question.kind) ++ Asking.agents(c.space, question)
      member = Enum.find(able, &(&1.id == member_id))

      cond do
        member == nil ->
          {:error, :not_found}

        member.id == question.to_id ->
          {:unchanged, question}

        true ->
          {question, events} = Asking.pass(c, issue, question, member)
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
          fun.(Moves.context(space, actor), Asking.issue(question), question)
        else
          %Question{} -> {:error, :moved}
          {:error, reason} -> {:error, reason}
        end
      end)
    end
  end

  defp find(scope, id) do
    with {:ok, _, _, question} <- Policy.record(scope, :read, Question, id), do: {:ok, question}
  end
end
