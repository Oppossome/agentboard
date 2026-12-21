defmodule Agentboard.Meetings do
  @moduledoc """
  Meetings with an agenda, see `Agentboard.Meetings.Meeting`. How they go is in
  `Agentboard.Meetings.Flow`. Agents take part through `Agentboard.Desk`.

  Each one is in a thread of a chat, also when only agents take part. Everyone who can read the
  space can read it, and people speak in it with `Agentboard.Chats.post/5`, like in any thread.

  A meeting never counts as a check of any work.
  """
  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query
  alias Agentboard.Chats
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Issues.{Moves, Plan, Planning, Question, Words}
  alias Agentboard.Meetings.{Flow, Meeting, Seat}
  alias Agentboard.Members.{AgentRole, Crew, Member}
  alias Agentboard.{Plans, Policy, Repo}
  alias Agentboard.Runs.Run

  @most_waiting 50

  @doc "The meetings in the threads of a chat, the oldest first."
  def in_chat(scope, chat_id) do
    with {:ok, chat} <- Chats.get(scope, chat_id) do
      {:ok,
       with_about(
         Repo.all(from m in Meeting, where: m.chat_id == ^chat.id, order_by: m.inserted_at)
       )}
    end
  end

  @doc """
  The meetings in the thread of a top message, the oldest first, each as in `get/2`. Only the
  last one can be open.
  """
  def in_thread(scope, chat_id, number) do
    with {:ok, chat} <- Chats.get(scope, chat_id) do
      meetings =
        Repo.all(
          from m in Meeting,
            where: m.chat_id == ^chat.id and m.message_number == ^number,
            order_by: m.inserted_at
        )

      {:ok, for(m <- with_about(meetings), do: whole(scope, m))}
    end
  end

  defp with_about(meetings) do
    issues = Moves.by_id(Enum.map(meetings, & &1.issue_id))

    for m <- Repo.preload(meetings, [:space, :by, :turn_of, seats: :member]),
        do: %{m | issue: issues[m.issue_id]}
  end

  @doc """
  One meeting, as a map with:

    * `meeting` - with its seats, issue and who called it
    * `marks` - the events that say where in its thread it was called and what was settled,
      the oldest first. What was said is in `Agentboard.Chats.thread/3`
    * `question` - what a person has to decide before it goes on, or `nil`
    * `minutes` - the number of the message with its minutes, or `nil`
    * `asked` - who writes its results down as issues, see `make_issues/3`, or `nil`
  """
  def get(scope, id) do
    with {:ok, meeting} <- find(scope, id) do
      [meeting] = with_about([meeting])
      {:ok, whole(scope, meeting)}
    end
  end

  defp whole(scope, meeting) do
    %{
      meeting: meeting,
      marks: marks(meeting),
      question: question(meeting),
      minutes: minutes(meeting),
      asked: asked(scope, meeting)
    }
  end

  # Nobody has to decide anything about one that ended.
  defp question(%{state: :ended}), do: nil

  defp question(meeting) do
    Repo.one(
      from q in Question.open(),
        where: q.meeting_id == ^meeting.id,
        preload: [:member, :to, :meeting]
    )
  end

  defp marks(meeting) do
    Repo.all(
      from e in events(meeting),
        where: e.kind in ["meeting.called", "meeting.settled"],
        order_by: e.number
    )
  end

  defp events(meeting) do
    from e in Event,
      join: l in "event_links",
      on: l.log_id == e.log_id and l.number == e.number,
      where: l.record_id == type(^meeting.id, :binary_id) and e.space_id == ^meeting.space_id
  end

  @doc """
  Those that someone can call to a meeting, people first. In the end the agent roles that have
  no agents yet, which are called with `"role:Engineer"`.
  """
  def able(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :call_meetings, space_id),
         do: {:ok, Flow.able(space, actor) ++ Crew.nobody_yet(space)}
  end

  @doc """
  Calls a meeting, and takes part. `attrs` has strings as keys:

    * `title` - what it should settle
    * `why` - why messages can't settle that
    * `items` - the agenda, as a list of texts
    * `members` - the ids of those who should come
    * `issue` - the id of an open issue that it's about
    * `chat` - the chat that it's in. Otherwise that's General
    * `message` - the number of a message there. Then it's in that thread, which can have one
      open meeting: `{:error, :meeting_here}`
  """
  def call(scope, space_id, attrs) do
    with {:ok, _, space} <- Policy.space(scope, :call_meetings, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :call_meetings, space.id),
             # An agent does through the Desk, where its run ends with it.
             true <- actor.kind == :person || {:error, :forbidden},
             {:ok, agenda} <- Flow.agenda(attrs["title"], attrs["why"], attrs["items"]),
             {:ok, members, came} <- members(actor, space, attrs["members"]),
             {:ok, about} <- issue(space, attrs["issue"]),
             {:ok, from} <- thread(scope, space, attrs["chat"], attrs["message"]) do
          attrs = agenda |> Map.merge(about) |> Map.merge(from)
          {meeting, events} = Flow.call(Moves.context(space, actor), [actor | members], attrs)
          {:ok, meeting, [came, events]}
        end
      end)
    end
  end

  defp members(actor, space, ids) do
    able = Flow.able(space, actor) ++ Crew.nobody_yet(space)

    case for(m <- able, AgentRole.key(m) in List.wrap(ids), do: Crew.someone(m)) do
      [] ->
        {:error, :nobody}

      called ->
        {members, events} = Enum.unzip(called)
        {:ok, members, events}
    end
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
         nil <- chat.archived_at,
         {:ok, top} <- top(scope, chat, number) do
      cond do
        top == nil -> {:ok, %{chat_id: chat.id}}
        Flow.in_thread(chat.id, top) -> {:error, :meeting_here}
        true -> {:ok, %{chat_id: chat.id, message_number: top}}
      end
    else
      {:ok, _} -> {:error, :not_found}
      %DateTime{} -> {:error, :archived}
      error -> error
    end
  end

  defp top(_scope, _chat, nil), do: {:ok, nil}

  defp top(scope, chat, number) do
    with {:ok, %{top: top}} <- Chats.thread(scope, chat.id, number), do: {:ok, top.number}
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
          seat |> change(answer: answer) |> Repo.update!()
          body = %{"answer" => "#{answer}"}
          {:ok, Flow.read(meeting.id), Flow.event(c, meeting, "meeting.joined", body)}
      end
    end)
  end

  @doc "Says what came of the open point. `number` is its place on the agenda, from 1."
  def settle(scope, id, number, result) do
    change(scope, :work, id, fn c, meeting ->
      with true <- c.actor.kind == :person || {:error, :forbidden},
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
    Policy.with_actor(scope, fn actor ->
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
          limit: @most_waiting
      )
      |> with_about()
    end)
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

  ## What comes of it

  @doc "The agent roles that can write down the results of a meeting as issues, the Planner first."
  def writers(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id),
         do: {:ok, Planning.roles(space)}
  end

  @doc """
  A person asks an agent with this role to write down the results of a meeting as issues. That's a message
  under its minutes, and the agent answers it with a `Agentboard.Issues.Plan`. So nothing is on
  the board before a person approves it. Someone who asks again before that gets
  `{:error, :asked_already}`.
  """
  def make_issues(scope, id, role) do
    with {:ok, actor, space, meeting} <- Policy.record(scope, :work, Meeting, id),
         true <- actor.kind == :person || {:error, :forbidden},
         {:ok, _, _} <- Policy.space(scope, :post, space.id),
         true <- meeting.state == :ended || {:error, :not_over},
         true <- Enum.any?(meeting.items, & &1["result"]) || {:error, :nothing_settled},
         {:ok, writers} <- writers(scope, space.id),
         %{} = role <- Enum.find(writers, &(&1.name == role)) || {:error, :not_found},
         :ok <- may_ask(asked(scope, meeting)),
         # Only some from before meetings were threads have none.
         true <- minutes(meeting) != nil || {:error, :not_found} do
      [meeting] = with_about([meeting])
      [id, chat, top] = [Ecto.UUID.generate(), meeting.chat_id, meeting.message_number]
      posted = Chats.post_about(scope, chat, id, wish(role, meeting), top, meeting.id)
      with {:ok, _} <- posted, do: {:ok, role}
    end
  end

  defp may_ask(%{under_way?: true}), do: {:error, :asked_already}
  defp may_ask(_), do: :ok

  # Without the title or the results, because a name in those would be told too.
  defp wish(role, meeting) do
    about = if meeting.issue, do: " It was about #{meeting.issue.ref}.", else: ""

    "@#{role.slug} please propose issues for what has to be done after this meeting, each " <>
      "with a checklist, and say which come first. Leave out what wasn't settled and what is " <>
      "on the board already.#{about}"
  end

  # The number of the message with its minutes. Those from before meetings were threads don't
  # say that they are, and are the first message about it.
  defp minutes(%{state: :open}), do: nil

  defp minutes(meeting) do
    Repo.one(
      from e in events(meeting),
        where: e.kind == "message.posted",
        where: fragment("coalesce(?->>'what', 'minutes') = 'minutes'", e.body),
        order_by: [is_nil(fragment("?->>'what'", e.body)), e.number],
        limit: 1,
        select: e.number
    )
  end

  # The newest wish for issues, as a map with the `agent`, whether it's still `waiting?` to
  # answer, and the `plan` that came of it. People can go on talking about that in the thread.
  # While it's `under_way?` nobody has to ask again. After a plan that nobody wanted they can.
  defp asked(_scope, %{state: :open}), do: nil

  defp asked(scope, meeting) do
    found =
      Repo.one(
        from e in events(meeting),
          join: n in "mentions",
          on: n.space_id == type(e.space_id, :binary_id) and n.number == e.number,
          join: m in Member,
          on: m.id == n.member_id and m.kind == :agent,
          where: e.kind == "message.posted" and is_nil(fragment("?->>'meeting'", e.body)),
          order_by: [desc: e.number],
          limit: 1,
          select: {e, m, n.seen_at}
      )

    with {event, agent, seen_at} <- found do
      waiting? = waiting?(event, agent, seen_at)
      plan = plan(scope, event)
      under_way? = waiting? or match?(%{state: state} when state in [:open, :approved], plan)
      %{agent: agent, waiting?: waiting?, plan: plan, under_way?: under_way?}
    end
  end

  # An agent doesn't answer what is older than that, see `Agentboard.Desk`.
  defp waiting?(event, _agent, nil),
    do: DateTime.diff(DateTime.utc_now(), event.at, :minute) < 60

  defp waiting?(event, agent, _seen_at) do
    Repo.exists?(
      from r in Run,
        where: r.member_id == ^agent.id and r.space_id == ^event.space_id,
        where: r.message_number == ^event.number and r.state == :running
    )
  end

  defp plan(scope, event) do
    plans =
      from p in Plan,
        join: r in assoc(p, :run),
        join: e in Event,
        on: e.space_id == p.space_id and e.number == r.message_number,
        as: :asked,
        where:
          p.chat_id == ^event.body["chat"] and p.state != :withdrawn and e.number >= ^event.number,
        order_by: [desc: p.inserted_at],
        limit: 1,
        select: p.id

    with id when id != nil <- Repo.one(Planning.in_thread(plans, event.body["reply_to"])),
         {:ok, plan} <- Plans.get(scope, id),
         do: plan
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

  defp find(scope, id) do
    with {:ok, _, _, meeting} <- Policy.record(scope, :read, Meeting, id), do: {:ok, meeting}
  end
end
