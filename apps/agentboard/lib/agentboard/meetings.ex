defmodule Agentboard.Meetings do
  @moduledoc """
  Meetings with an agenda, see `Agentboard.Meetings.Meeting`. How they go is in
  `Agentboard.Meetings.Flow`. Agents take part through `Agentboard.Desk`.

  One that only has agents is between them. People can read it, and write about it on its
  issue. Everyone who can read the space can read its meetings.

  A meeting never counts as a check of any work.
  """
  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query
  alias Agentboard.Chats
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Issues.{Moves, Question, Words}
  alias Agentboard.Meetings.{Flow, Meeting, Seat}
  alias Agentboard.{Policy, Repo}

  @ended 50
  @longest 10_000

  @doc "The meetings of a space: the open ones, and then the newest that ended."
  def list(scope, space_id) do
    with {:ok, open} <- now(scope, space_id) do
      ended =
        Repo.all(
          from m in Meeting,
            where: m.space_id == ^space_id and m.state == :ended,
            order_by: [desc: m.ended_at],
            limit: @ended
        )

      {:ok, open ++ with_about(ended)}
    end
  end

  @doc "The open meetings of a space, the oldest first."
  def now(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id) do
      {:ok,
       with_about(
         Repo.all(
           from m in Meeting.open(), where: m.space_id == ^space.id, order_by: m.inserted_at
         )
       )}
    end
  end

  @doc "The meetings that came out of the messages of a chat, the oldest first."
  def in_chat(scope, chat_id) do
    with {:ok, chat} <- Chats.get(scope, chat_id) do
      {:ok,
       with_about(
         Repo.all(from m in Meeting, where: m.chat_id == ^chat.id, order_by: m.inserted_at)
       )}
    end
  end

  defp with_about(meetings) do
    ids = for %{issue_id: id} when id != nil <- meetings, do: id
    issues = Repo.all(from [issue: i] in Moves.query(), where: i.id in ^ids)
    issues = Map.new(issues, &{&1.id, &1})

    for m <- Repo.preload(meetings, [:space, :by, :turn_of, seats: :member]),
        do: %{m | issue: issues[m.issue_id]}
  end

  @doc """
  One meeting, as a map with:

    * `meeting` - with its seats, issue and who called it
    * `messages` - what was said and what was settled, as events, the oldest first
    * `question` - what a person has to decide before it goes on, or `nil`
  """
  def get(scope, id) do
    with {:ok, meeting} <- find(scope, id) do
      question =
        Repo.one(
          from q in Question.open(),
            where: q.meeting_id == ^meeting.id,
            preload: [:member, :to, :meeting]
        )

      [meeting] = with_about([meeting])
      {:ok, %{meeting: meeting, messages: messages(meeting), question: question}}
    end
  end

  defp messages(meeting) do
    Repo.all(
      from e in Event,
        join: l in "event_links",
        on: l.log_id == e.log_id and l.number == e.number,
        where:
          l.record_id == type(^meeting.id, :binary_id) and
            e.kind in ["meeting.said", "meeting.settled"],
        order_by: e.number,
        preload: :actor
    )
  end

  @doc "Those that someone can call to a meeting, people first."
  def able(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :call_meetings, space_id),
         do: {:ok, able_for(actor, space)}
  end

  defp able_for(actor, space) do
    for m <- Repo.all(Policy.members_who(space, :post)),
        m.id != actor.id and (m.kind == :person or m.model != nil),
        do: m
  end

  @doc """
  Calls a meeting, and takes part. `attrs` has strings as keys:

    * `title` - what it should settle
    * `why` - why messages can't settle that
    * `items` - the agenda, as a list of texts
    * `members` - the ids of those who should come
    * `issue` - the id of an open issue that it's about
    * `chat` and `message` - the thread it comes from. Its result goes there
  """
  def call(scope, space_id, attrs) do
    with {:ok, _, space} <- Policy.space(scope, :call_meetings, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :call_meetings, space.id),
             # An agent does through the Desk, where its run ends with it.
             true <- actor.kind == :person || {:error, :forbidden},
             {:ok, agenda} <- Flow.agenda(attrs["title"], attrs["why"], attrs["items"]),
             {:ok, members} <- members(actor, space, attrs["members"]),
             {:ok, about} <- issue(space, attrs["issue"]),
             {:ok, from} <- thread(scope, space, attrs["chat"], attrs["message"]) do
          attrs = agenda |> Map.merge(about) |> Map.merge(from)
          {meeting, events} = Flow.call(Moves.context(space, actor), [actor | members], attrs)
          {:ok, meeting, events}
        end
      end)
    end
  end

  defp members(actor, space, ids) do
    members = for m <- able_for(actor, space), m.id in List.wrap(ids), do: m
    if members == [], do: {:error, :nobody}, else: {:ok, members}
  end

  defp issue(_space, none) when none in [nil, ""], do: {:ok, %{}}

  defp issue(space, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %{finished_at: nil} = issue <-
           Repo.one(
             from [issue: i] in Moves.query(), where: i.id == ^id and i.space_id == ^space.id
           ),
         nil <- Flow.about(issue) do
      holder = Moves.holder(issue)
      {:ok, %{issue_id: issue.id, claim_id: holder && holder.claim.id}}
    else
      %Meeting{} -> {:error, :there_already}
      _ -> {:error, :not_found}
    end
  end

  defp thread(_scope, _space, none, _) when none in [nil, ""], do: {:ok, %{}}

  defp thread(scope, space, chat_id, number) do
    with {:ok, %{space_id: id} = chat} when id == space.id <- Chats.get(scope, chat_id),
         {:ok, %{top: top}} <- Chats.thread(scope, chat.id, number) do
      {:ok, %{chat_id: chat.id, message_number: top.number}}
    else
      {:ok, _} -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Answers an invitation: `:joined`, or `:minutes` to only read what came of it."
  def answer(scope, id, answer) when answer in [:joined, :minutes] do
    change(scope, :read, id, fn c, meeting ->
      case Enum.find(meeting.seats, &(&1.member_id == c.actor.id)) do
        nil ->
          {:error, :forbidden}

        %{answer: ^answer} ->
          {:unchanged, meeting}

        seat ->
          seat(seat, answer)
          body = %{"answer" => "#{answer}"}
          {:ok, Flow.read(meeting.id), Flow.event(c, meeting, "meeting.joined", body)}
      end
    end)
  end

  defp seat(seat, answer), do: seat |> change(answer: answer) |> Repo.update!()

  @doc """
  Says something, at any time. Sending the same `message_id` again changes nothing. Nobody
  speaks between agents.
  """
  def say(scope, id, message_id, text) do
    change(scope, :post, id, fn c, meeting ->
      seat = Enum.find(meeting.seats, &(&1.member_id == c.actor.id))

      with :ok <- for_people(c, meeting),
           {:ok, message_id} <- Ecto.UUID.cast(message_id),
           {:ok, text} <- Words.tidy(text, @longest) do
        cond do
          Enum.any?(messages(meeting), &(&1.body["id"] == message_id)) ->
            {:unchanged, meeting}

          true ->
            if seat, do: seat(seat, :joined), else: take_seat(c, meeting)
            {meeting, events} = Flow.say(c, Flow.read(meeting.id), message_id, :said, text)
            {:ok, meeting, events}
        end
      else
        :error -> {:error, :invalid}
        error -> error
      end
    end)
  end

  defp take_seat(c, meeting) do
    Repo.insert!(%Seat{
      meeting_id: meeting.id,
      member_id: c.actor.id,
      position: length(meeting.seats),
      answer: :joined
    })
  end

  defp for_people(c, meeting) do
    if c.actor.kind == :person and not Meeting.between_agents?(meeting),
      do: :ok,
      else: {:error, :forbidden}
  end

  @doc "Says what came of the open point. `number` is its place on the agenda, from 1."
  def settle(scope, id, number, result) do
    change(scope, :work, id, fn c, meeting ->
      with :ok <- for_people(c, meeting),
           true <-
             Enum.at(meeting.items, number - 1) == Meeting.item(meeting) || {:error, :moved},
           {:ok, result} <- Words.tidy(result, 2_000) do
        {meeting, events} = Flow.settle_item(c, meeting, result, c.actor)
        {:ok, meeting, events}
      end
    end)
  end

  @doc """
  Ends a meeting. Points without a result stay open. Whoever called it can, and anyone with
  `:take_back`.
  """
  def finish(scope, id) do
    change(scope, :read, id, fn c, meeting ->
      may? =
        c.actor.kind == :person and
          (meeting.by_id == c.actor.id or :take_back in Policy.permissions(c.actor, c.space))

      if may? do
        {meeting, events} = Flow.finish(c, meeting)
        {:ok, meeting, events}
      else
        {:error, :forbidden}
      end
    end)
  end

  @doc """
  The meetings that this person is invited to and hasn't answered, and those that ended and
  whose minutes they haven't seen. The oldest first.
  """
  def waiting(scope) do
    case Policy.actor(scope) do
      {:ok, actor} ->
        Repo.all(
          from m in Meeting,
            join: s in Seat,
            on: s.meeting_id == m.id and s.member_id == ^actor.id,
            join: x in subquery(Policy.own_spaces(actor)),
            on: x.id == m.space_id,
            where:
              (m.state == :open and s.answer == :invited) or
                (m.state == :ended and is_nil(s.seen_at)),
            order_by: m.inserted_at,
            limit: @ended
        )
        |> with_about()

      {:error, _} ->
        []
    end
  end

  @doc "Closes the minutes of a meeting that this member has seen."
  def close(scope, id) do
    with {:ok, actor} <- Policy.actor(scope),
         {:ok, meeting} <- find(scope, id) do
      seats = from s in Seat, where: s.meeting_id == ^meeting.id and s.member_id == ^actor.id
      {count, _} = Repo.update_all(seats, set: [seen_at: DateTime.utc_now()])
      Log.announce_unread([actor.id])
      if count == 1, do: :ok, else: {:error, :forbidden}
    end
  end

  defp change(scope, action, id, fun) do
    with {:ok, meeting} <- find(scope, id),
         {:ok, _, space} <- Policy.space(scope, action, meeting.space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, action, space.id) do
          case Flow.read(meeting.id) do
            %{state: :open} = meeting -> fun.(Moves.context(space, actor), meeting)
            _ -> {:error, :finished}
          end
        end
      end)
    end
  end

  # One in a space that someone can't read looks the same as none.
  defp find(scope, id) do
    with {:ok, _} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(id),
         %Meeting{} = meeting <- Repo.get(Meeting, id),
         {:ok, _, _} <- Policy.space(scope, :read, meeting.space_id) do
      {:ok, meeting}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end
end
