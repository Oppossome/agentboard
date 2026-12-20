defmodule Agentboard.Meetings.Flow do
  @moduledoc """
  How a meeting goes. Like `Agentboard.Issues.Moves` it doesn't ask policy, expects to run
  inside `Agentboard.Events.Log`, and returns events.

  A point is settled when every agent that can speak wants the same result, and there are at
  least two. What a person says takes the agents' yes away, because they may think again.
  A person decides when the agents ask for that, or have talked for too long. Such a
  question never has an end of its own: silence settles nothing.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Chats.Chat
  alias Agentboard.Issues.{Asking, Moves, Order, Question, Words}
  alias Agentboard.Meetings.{Meeting, Seat, TurnTime}
  alias Agentboard.{Policy, Repo}
  alias Agentboard.Runs.Run

  @fewest_turns 12
  @most_turns 60
  @most_items 10

  def read(id) do
    Meeting |> Repo.get!(id) |> Repo.preload([:space, :by, :turn_of, seats: :member], force: true)
  end

  @doc """
  Reads what a meeting is for: a `title`, `why`, and `items`, a list of texts. Empty ones are
  left out.
  """
  def agenda(title, why, items) when is_list(items) do
    why =
      if is_binary(why) and String.trim(why) != "", do: Words.tidy(why, 2_000), else: {:ok, ""}

    items = Enum.reject(items, &(is_binary(&1) and String.trim(&1) == ""))
    tidy = for i <- items, {:ok, text} <- [Words.tidy(i, 500)], do: text

    with {:ok, title} <- Words.tidy(title, 200),
         {:ok, why} <- why,
         true <- tidy != [] and length(tidy) == length(items) and length(tidy) <= @most_items do
      {:ok, %{title: title, why: why, items: tidy}}
    else
      _ -> {:error, :invalid}
    end
  end

  def agenda(_, _, _), do: {:error, :invalid}

  @doc "The open meeting about an issue, or `nil`."
  def about(issue),
    do:
      with(
        %{id: id} <- Repo.one(from m in Meeting.open(), where: m.issue_id == ^issue.id),
        do: read(id)
      )

  @doc """
  Starts one. `attrs` has `title`, `why` and `items`, a list of texts, and what it's about.
  The first of `members` is whoever calls it, if that isn't an automation.
  """
  def call(c, members, attrs) do
    agents = Enum.count(members, &(&1.kind == :agent))
    items = for text <- attrs.items, do: %{"text" => text}
    most = (2 * agents * length(items)) |> max(@fewest_turns) |> min(@most_turns)

    meeting =
      Repo.insert!(
        struct!(
          %Meeting{space_id: c.space.id, by_id: c.actor.id, most: most},
          %{attrs | items: items}
        )
      )

    for {member, n} <- Enum.with_index(members) do
      joined? = member.kind == :agent or member.id == c.actor.id
      answer = if joined?, do: :joined, else: :invited

      Repo.insert!(%Seat{
        meeting_id: meeting.id,
        member_id: member.id,
        position: n,
        answer: answer
      })
    end

    # Whoever works on it or checks it goes on when it's clear what to do.
    if issue = Asking.issue(meeting) do
      Run.restart(issue, nil)
      Moves.stop_time(issue)
    end

    meeting = read(meeting.id)
    names = for s <- meeting.seats, s.member_id != c.actor.id, do: s.member.name
    called = event(c, meeting, "meeting.called", %{"with" => names})
    {meeting, events} = next(c, meeting)
    {meeting, [called | events]}
  end

  def event(c, meeting, kind, body \\ %{}) do
    issue = Asking.issue(meeting)
    body = Map.merge(%{"meeting" => meeting.id, "title" => meeting.title}, body)

    body =
      if issue, do: Map.merge(%{"ref" => issue.ref, "number" => issue.number}, body), else: body

    {c.actor.id, kind, body, [meeting.id | List.wrap(meeting.issue_id)]}
  end

  @doc "Those that a member can call to a meeting in a space, people first."
  def able(space, member) do
    for m <- Repo.all(Policy.members_who(space, :post)),
        m.id != member.id and (m.kind == :person or m.model != nil),
        do: m
  end

  ## Whose turn it is

  @doc "The agents that can speak, in their order."
  def speakers(meeting) do
    able = Repo.all(from m in Policy.agents_who(meeting.space, :post), select: m.id)

    for s <- meeting.seats, s.member_id in able, do: s.member
  end

  # With nobody to talk to, an agent only answers people.
  defp next(c, meeting, last \\ nil) do
    item = Meeting.item(meeting)
    speakers = speakers(meeting)
    people? = Enum.any?(meeting.seats, &(&1.member.kind == :person and &1.answer != :minutes))

    cond do
      item == nil -> finish(c, meeting)
      agreed?(meeting, speakers) -> settle_item(c, meeting, meeting.proposal, nil)
      asking?(meeting) -> turn(meeting, nil)
      meeting.said >= meeting.most -> ask(c, meeting, nil)
      length(speakers) >= 2 -> turn(meeting, after_last(meeting, speakers, last))
      people? and speakers != [] and last == :person -> turn(meeting, hd(speakers))
      people? -> turn(meeting, nil)
      true -> ask(c, meeting, nil)
    end
  end

  defp agreed?(%{proposal: nil}, _), do: false

  defp agreed?(meeting, speakers),
    do: length(speakers) >= 2 and Enum.all?(speakers, &(&1.id in meeting.agreed))

  defp asking?(meeting),
    do: Repo.exists?(from q in Question.open(), where: q.meeting_id == ^meeting.id)

  # In the order of all seats, because the last one may not be able to speak any more.
  defp after_last(meeting, speakers, last) do
    order = Enum.map(meeting.seats, & &1.member_id)
    {before, rest} = Enum.split_while(order, &(not match?(%{id: ^&1}, last)))

    id =
      Enum.find(
        Enum.drop(rest, 1) ++ before ++ order,
        &Enum.any?(speakers, fn s -> s.id == &1 end)
      )

    Enum.find(speakers, &(&1.id == id))
  end

  defp turn(meeting, member) do
    changes = [turn_id: member && member.id, turn: meeting.turn + 1]
    meeting = meeting |> change(changes) |> Repo.update!()
    if member, do: TurnTime.plan(meeting)
    {read(meeting.id), []}
  end

  @doc "Whoever had the turn didn't use it."
  def skip(c, meeting) do
    skipped = meeting.turn_of
    Run.stop_turn(meeting)
    meeting |> change(said: meeting.said + 1) |> Repo.update!()
    next(c, read(meeting.id), skipped)
  end

  ## Speaking

  @doc """
  Someone said something. `what` is `:said`, `:proposed` with a result for the open item, or
  `:agreed` to the proposal there is.
  """
  def say(c, meeting, id, what, text) do
    spoken = event(c, meeting, "meeting.said", %{"id" => id, "what" => "#{what}", "text" => text})

    meeting
    |> change(said(c.actor, meeting, what, text))
    |> Repo.update!()

    {meeting, events} = next_after(c, read(meeting.id))
    {meeting, [spoken | events]}
  end

  defp said(%{kind: :person}, _, _, _), do: [agreed: []]
  defp said(actor, m, :proposed, text), do: [said: m.said + 1, proposal: text, agreed: [actor.id]]

  defp said(actor, m, :agreed, _),
    do: [said: m.said + 1, agreed: Enum.uniq([actor.id | m.agreed])]

  defp said(actor, m, :said, _), do: [said: m.said + 1, agreed: List.delete(m.agreed, actor.id)]

  # An agent that has the turn keeps it when a person says something. It reads that then.
  defp next_after(%{actor: %{kind: :person}} = c, meeting) do
    if meeting.turn_id do
      Run.stop_turn(meeting)
      turn(meeting, meeting.turn_of)
    else
      next(c, meeting, :person)
    end
  end

  defp next_after(c, meeting), do: next(c, meeting, c.actor)

  ## Results

  @doc "Says what came of the open item. With `by: nil` all agents agreed on it."
  def settle_item(c, meeting, result, by) do
    at = Enum.find_index(meeting.items, &(&1["result"] == nil))
    done = Map.merge(Enum.at(meeting.items, at), %{"result" => result, "by" => by && by.name})
    items = List.replace_at(meeting.items, at, done)
    Run.stop_turn(meeting)
    withdraw(meeting)
    meeting |> change(items: items, proposal: nil, agreed: []) |> Repo.update!()
    meeting = read(meeting.id)
    body = %{"item" => done["text"], "result" => result, "by" => done["by"]}
    c = if by, do: c, else: Moves.nobody(c)
    {meeting, events} = next(c, meeting)
    {meeting, [event(c, meeting, "meeting.settled", body) | events]}
  end

  @doc "Lets a person decide about the open item. The meeting waits for that."
  def ask(c, meeting, why) do
    Run.stop_turn(meeting)
    item = Meeting.item(meeting)
    seats = Enum.map(meeting.seats, & &1.member)
    agents = [c.actor | seats] |> Enum.filter(&(&1.kind == :agent))
    asker = List.first(agents ++ seats)

    attrs = [
      kind: :question,
      text: item["text"],
      why: why || "The agents didn't agree. The meeting shows what they said.",
      options: List.wrap(meeting.proposal),
      meeting_id: meeting.id
    ]

    case Asking.ask(%{c | actor: asker}, nil, nil, attrs) do
      {:ok, _, asked} ->
        {meeting, events} = turn(meeting, nil)
        {meeting, [asked | events]}

      {:error, :nobody} ->
        finish(c, meeting)
    end
  end

  defp withdraw(meeting) do
    Repo.update_all(from(q in Question.open(), where: q.meeting_id == ^meeting.id),
      set: [state: :withdrawn]
    )
  end

  @doc "Ends it. What has no result stays open, and the minutes say so."
  def finish(c, meeting) do
    Run.stop_turn(meeting)
    withdraw(meeting)
    changes = [state: :ended, ended_at: DateTime.utc_now(), turn_id: nil, turn: meeting.turn + 1]
    meeting |> change(changes) |> Repo.update!()
    meeting = read(meeting.id)

    # Whoever was there knows it already.
    if c.actor.id do
      Repo.update_all(
        from(s in Seat, where: s.meeting_id == ^meeting.id and s.member_id == ^c.actor.id),
        set: [seen_at: DateTime.utc_now()]
      )
    end

    results = for i <- meeting.items, do: Map.take(i, ["text", "result"])
    ended = event(c, meeting, "meeting.ended", %{"results" => results})
    {meeting, [ended | minutes(meeting)] ++ go_on(c, Asking.issue(meeting))}
  end

  # Work on the issue goes on, or someone can take it now.
  defp go_on(_c, nil), do: []

  defp go_on(c, issue) do
    Moves.go_on(issue)
    Order.go_on(c, issue)
  end

  # People who weren't there can read them where they talk. Whoever called it writes them.
  defp minutes(%{by: nil}), do: []

  defp minutes(meeting) do
    chat = chat(meeting)

    if chat != nil and (meeting.chat_id != nil or not Meeting.between_agents?(meeting)) do
      [posted(meeting, chat, meeting.by_id)]
    else
      []
    end
  end

  @doc "The minutes of a meeting that didn't post any, in General, by whoever needs them there."
  def late_minutes(meeting, actor),
    do: posted(%{meeting | chat_id: nil}, chat(%{meeting | chat_id: nil}), actor.id)

  # Names in it are told nothing. They may come from an agent.
  defp posted(meeting, chat, by_id) do
    results = for i <- meeting.items, do: "- #{i["text"]} **#{i["result"] || "Not settled"}**"

    body = %{
      "chat" => chat.id,
      "id" => Ecto.UUID.generate(),
      "text" => Enum.join(["Minutes of “#{meeting.title}”", "" | results], "\n"),
      "mentions" => []
    }

    body = if meeting.chat_id, do: Map.put(body, "reply_to", meeting.message_number), else: body
    {by_id, "message.posted", body, [meeting.id]}
  end

  defp chat(%{chat_id: nil} = meeting) do
    general = Chat.general(meeting.space).name
    Repo.get_by(Chat, space_id: meeting.space_id, name: general)
  end

  defp chat(%{chat_id: id}),
    do: Repo.one(from c in Chat, where: c.id == ^id and is_nil(c.archived_at))

  ## When others change something

  @doc "Nobody needs it any more, because its issue is finished."
  def over(c, issue) do
    case about(issue) do
      nil ->
        []

      meeting ->
        Run.stop_turn(meeting)
        withdraw(meeting)

        meeting
        |> change(state: :ended, ended_at: DateTime.utc_now(), turn_id: nil)
        |> Repo.update!()

        results = for i <- meeting.items, do: Map.take(i, ["text", "result"])
        [event(Moves.nobody(c), meeting, "meeting.ended", %{"results" => results})]
    end
  end

  @doc "Someone may do more or less than before. If they had the turn, the next one gets it."
  def settle(c) do
    ids =
      Repo.all(
        from m in Meeting.open(),
          where: m.space_id == ^c.space.id,
          order_by: m.inserted_at,
          select: m.id
      )

    Enum.flat_map(ids, fn id ->
      meeting = read(id)
      speaking? = Enum.any?(speakers(meeting), &(&1.id == meeting.turn_id))

      if meeting.turn_id != nil and not speaking? do
        Run.stop_turn(meeting)
        elem(next(Moves.nobody(c), meeting, meeting.turn_of), 1)
      else
        []
      end
    end)
  end
end
