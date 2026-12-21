defmodule Agentboard.Chats do
  @moduledoc """
  Talking in a space, which can have several chats.

  A message is a `message.posted` event, so it has a number in the space's log and
  is never changed or removed. Its body holds the chat, the text, an id that the
  sender picked and the names of who is mentioned.

  A reply is a message whose body also holds `reply_to`, the number of the message
  it answers. Replies to a reply go to the same top message, so a thread is one
  level deep. A thread with an open meeting under its top message is that meeting, see
  `Agentboard.Meetings`. What people say there is said in the meeting. A message has no actor
  if an automation called the meeting that it opens or ends.

  `recent/3` and `since/3` give the top messages, each with its count of replies,
  `thread/3` gives the replies of one thread, and `threads/3` those of several.

  How far someone has read is their own business. It isn't an event, because the
  log would show everyone who reads what.
  """
  import Ecto.Query
  alias Agentboard.{Policy, Repo}
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Issues.Words
  alias Agentboard.Meetings.{Flow, Meeting}
  alias Agentboard.Members.{Crew, Member}

  @page 50
  @most 500
  @longest 10_000

  @doc "How many characters a message can have."
  def longest, do: @longest

  @doc "The chats of a space, General first, and the archived ones too."
  def list(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      {general, others} =
        from(c in Chat, where: c.space_id == ^space.id, order_by: [c.inserted_at, c.id])
        |> Repo.all()
        |> Enum.split_with(&Chat.general?/1)

      {:ok, general ++ others}
    end
  end

  def get(scope, chat_id) do
    with {:ok, _actor, _space, chat} <- ask(scope, :read, chat_id), do: {:ok, chat}
  end

  @doc "Starts a chat. Any person in the space can."
  def create(scope, space_id, attrs) do
    with {:ok, _, space} <- Policy.space(scope, :arrange_chats, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :arrange_chats, space.id),
             {:ok, chat} <- Repo.insert(Chat.changeset(%Chat{space_id: space.id}, attrs)) do
          {:ok, chat, {actor.id, "chat.created", %{"chat" => chat.id, "name" => chat.name}}}
        end
      end)
    end
  end

  @doc "Changes the name or the purpose. General keeps its name."
  def change(scope, chat_id, attrs) do
    arrange(scope, chat_id, fn actor, chat ->
      changeset = Chat.changeset(chat, attrs)

      with {:ok, new} <- Repo.update(changeset) do
        changes =
          for field <- [:name, :purpose, :speak_up], Map.has_key?(changeset.changes, field) do
            %{"field" => "#{field}", "old" => Map.get(chat, field), "new" => Map.get(new, field)}
          end

        body = %{"chat" => chat.id, "name" => new.name, "changes" => changes}

        if changes == [],
          do: {:unchanged, new},
          else: {:ok, new, {actor.id, "chat.changed", body}}
      end
    end)
  end

  @doc """
  Puts a chat away. It can still be read, but nobody writes in it. General stays, and one with
  an open meeting gives `{:error, :meeting_open}`, because nobody could go on with that.
  """
  def archive(scope, chat_id), do: put_away(scope, chat_id, DateTime.utc_now(), "chat.archived")

  @doc "Brings an archived chat back."
  def bring_back(scope, chat_id), do: put_away(scope, chat_id, nil, "chat.brought_back")

  defp put_away(scope, chat_id, archived_at, kind) do
    arrange(scope, chat_id, fn actor, chat ->
      cond do
        Chat.general?(chat) ->
          {:error, :forbidden}

        is_nil(chat.archived_at) == is_nil(archived_at) ->
          {:unchanged, chat}

        archived_at && Repo.exists?(from m in Meeting.open(), where: m.chat_id == ^chat.id) ->
          {:error, :meeting_open}

        true ->
          chat = chat |> Ecto.Changeset.change(archived_at: archived_at) |> Repo.update!()
          {:ok, chat, {actor.id, kind, %{"chat" => chat.id, "name" => chat.name}}}
      end
    end)
  end

  defp arrange(scope, chat_id, fun) do
    with {:ok, _, space, _} <- ask(scope, :arrange_chats, chat_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, _, chat} <- ask(scope, :arrange_chats, chat_id), do: fun.(actor, chat)
      end)
    end
  end

  @doc """
  The newest top messages, oldest first, and whether there are earlier ones.

  Replies stay out; each message says how many it has in `replies`, and when the
  last one came, in `last_reply_at`. `thread/3` gives the replies themselves.

  ## Options

    * `:before` - only messages with a smaller number
    * `:from` - all messages from this number on, for a page that had them before.
      Beyond #{@most} only the newest.
    * `:limit` - at most so many, if not all from a number on. Otherwise #{@page}
  """
  def recent(scope, chat_id, opts \\ []) do
    with {:ok, _actor, _space, chat} <- ask(scope, :read, chat_id) do
      messages = from e in messages(chat), order_by: [desc: e.number]

      most = opts[:limit] || @page

      page =
        case {opts[:before], opts[:from]} do
          {nil, nil} -> limit(messages, ^most)
          {nil, from} -> messages |> where([e], e.number >= ^from) |> limit(@most)
          {before, _} -> messages |> where([e], e.number < ^before) |> limit(^most)
        end

      page = page |> Repo.all() |> Enum.reverse() |> with_replies(chat)

      {:ok, page, page != [] and Repo.exists?(where(messages, [e], e.number < ^hd(page).number))}
    end
  end

  @doc """
  The top messages after a number, oldest first, and whether there are more after
  those. Replies stay out; each message says how many it has, as in `recent/3`.
  """
  def since(scope, chat_id, number) do
    with {:ok, _actor, _space, chat} <- ask(scope, :read, chat_id) do
      page =
        Repo.all(
          from e in messages(chat),
            where: e.number > ^number,
            order_by: e.number,
            limit: @most
        )
        |> with_replies(chat)

      {:ok, page, length(page) == @most}
    end
  end

  @doc """
  The replies in a chat after a number, oldest first, and whether there are more
  after those. Each says in `reply_to` which top message it answers. For a page
  that keeps the threads beside it, and the counts under their messages, up to date.
  """
  def replies_since(scope, chat_id, number) do
    with {:ok, _actor, _space, chat} <- ask(scope, :read, chat_id) do
      page =
        Repo.all(
          from e in replies(chat),
            where: e.number > ^number,
            order_by: e.number,
            limit: @most
        )

      {:ok, page, length(page) == @most}
    end
  end

  @doc """
  A thread: `{:ok, %{top: top, replies: replies}}`, with the top message and its
  replies, oldest first. The number may be that of a reply, and gives its thread.
  The top message says how many replies it has, as in `recent/3`. A message that
  isn't in this chat looks the same as none, `{:error, :not_found}`. Only for
  someone who can read the chat.
  """
  def thread(scope, chat_id, number) do
    with {:ok, _actor, _space, chat} <- ask(scope, :read, chat_id) do
      case chat |> build_threads([number]) |> Map.values() do
        [thread] -> {:ok, thread}
        [] -> {:error, :not_found}
      end
    end
  end

  @doc """
  The threads that these messages are in: `{:ok, map}`, where each thread is under
  the number of its top message, as `%{top: top, replies: replies}`. Each number
  may be that of a top message or of a reply, and gives its thread, as in
  `thread/3`. Numbers that aren't messages of this chat are left out. Only for
  someone who can read the chat.
  """
  def threads(scope, chat_id, numbers) when is_list(numbers) do
    with {:ok, _actor, _space, chat} <- ask(scope, :read, chat_id) do
      {:ok, build_threads(chat, numbers)}
    end
  end

  # The threads that any of these numbers are in, by the number of their top message.
  defp build_threads(chat, numbers) do
    numbers = for number <- numbers, is_integer(number), uniq: true, do: number

    found = messages_at(chat, numbers)

    top_numbers =
      found |> Map.values() |> Enum.map(&top_of/1) |> Enum.uniq()

    missing = Enum.reject(top_numbers, &Map.has_key?(found, &1))
    messages = Map.merge(found, messages_at(chat, missing))

    top_numbers = Enum.filter(top_numbers, &Map.has_key?(messages, &1))
    replies = replies_to(chat, top_numbers) |> Enum.group_by(&top_of/1)

    for number <- top_numbers, into: %{} do
      replies = Map.get(replies, number, [])
      last = if(replies == [], do: nil, else: Enum.max_by(replies, & &1.at, DateTime).at)
      top = %{Map.fetch!(messages, number) | replies: length(replies), last_reply_at: last}
      {number, %{top: top, replies: replies}}
    end
  end

  # These messages of the chat, by number.
  defp messages_at(_chat, []), do: %{}

  defp messages_at(chat, numbers) do
    posted(chat) |> where([e], e.number in ^numbers) |> Repo.all() |> Map.new(&{&1.number, &1})
  end

  # The top message of the thread that a reply is in, or the message itself.
  defp top_of(message) do
    case message.body do
      %{"reply_to" => top} -> top
      _ -> message.number
    end
  end

  # The replies to any of these top messages, oldest first.
  defp replies_to(_chat, []), do: []

  defp replies_to(chat, numbers) do
    numbers = Enum.map(numbers, &Integer.to_string/1)

    posted(chat)
    |> where([e], fragment("?->>'reply_to'", e.body) in ^numbers)
    |> order_by([e], e.number)
    |> Repo.all()
  end

  # How many replies each of these top messages has, and when the last one came.
  defp with_replies([], _chat), do: []

  defp with_replies(messages, chat) do
    numbers = Enum.map(messages, &Integer.to_string(&1.number))

    counts =
      Repo.all(
        # Only counts, no messages: Ecto won't preload an association for a select
        # that isn't a struct, so `posted/1`'s preload has to go.
        from e in exclude(posted(chat), :preload),
          where: fragment("?->>'reply_to'", e.body) in ^numbers,
          group_by: fragment("?->>'reply_to'", e.body),
          select: {fragment("?->>'reply_to'", e.body), count(e.number), max(e.at)}
      )
      |> Map.new(fn {top, replies, last} -> {String.to_integer(top), {replies, last}} end)

    for message <- messages do
      {replies, last} = Map.get(counts, message.number, {0, nil})
      %{message | replies: replies, last_reply_at: last}
    end
  end

  # The top message of the thread that a number is in, whether it is that of a top
  # message or of a reply. Old messages have no `reply_to`, and are top messages.
  defp top_message(chat, number) do
    case message_at(chat, number) do
      nil ->
        {:error, :not_found}

      %{body: %{"reply_to" => top}} ->
        case message_at(chat, top) do
          nil -> {:error, :not_found}
          top -> {:ok, top}
        end

      top ->
        {:ok, top}
    end
  end

  defp message_at(chat, number) when is_integer(number),
    do: Repo.one(posted(chat) |> where([e], e.number == ^number))

  defp message_at(_chat, _number), do: nil

  @doc """
  Says something. Only for members of the space.

  The sender picks `id`, a UUID. Sending the same one again changes nothing, so
  it's safe to try again when no answer came.

  With `reply_to`, the number of a message in this chat, it's a reply in that
  message's thread. A reply to a reply goes to the same top message, so threads
  are one level deep. A number that isn't a message of this chat is refused.

  In the thread of an open meeting a person speaks in that meeting, and the agents in it read
  that on their turn. So a name tells them nothing there.

  Returns who was told because of an `@name`, and the names of those who weren't,
  because they aren't in the space.
  """
  def post(scope, chat_id, id, text, reply_to \\ nil),
    do: post(scope, chat_id, id, text, reply_to, %{})

  @doc """
  Says something the same way, that is also found from a record of the space, such as the
  meeting it's about.
  """
  def post_about(scope, chat_id, id, text, reply_to, record_id),
    do: post(scope, chat_id, id, text, reply_to, %{}, [record_id])

  @doc """
  Says something that nobody asked for, the same way. Only for an agent, in a chat that
  allows it. `Agentboard.Desk` decides whether it's time for that.
  """
  def speak_up(scope, chat_id, id, text, reply_to) do
    with {:ok, _, _, chat} <- ask(scope, :speak_up, chat_id) do
      if chat.speak_up,
        do: post(scope, chat.id, id, text, reply_to, %{"spoke_up" => true}),
        else: {:error, :forbidden}
    end
  end

  # A message that isn't said in a meeting.
  @unheard %{body: %{}, about: [], readers: [], events: []}

  defp post(scope, chat_id, id, text, reply_to, more, about \\ []) do
    with {:ok, _, space, _} <- ask(scope, :post, chat_id),
         {:ok, id} <- valid_id(id),
         {:ok, text} <- valid_text(text) do
      Log.write(space.id, fn ->
        with {:ok, actor, space, chat} <- ask(scope, :post, chat_id) do
          cond do
            sent?(space, actor, id) ->
              {:unchanged, %{told: [], absent: []}}

            chat.archived_at ->
              {:error, :archived}

            true ->
              with {:ok, top} <- replied_to(chat, reply_to) do
                heard = if about == [], do: heard(space, chat, actor, top), else: @unheard
                names = names_in(text)
                roles = named_roles(space, names)
                {found, absent, came} = mentioned(space, chat, actor, names, roles, top)
                told = Enum.reject(found, &(&1.id in heard.readers))
                tell(space, chat, told, length(came))

                more =
                  %{"mentions" => Enum.map(found, & &1.name) ++ Enum.map(roles, & &1.slug)}
                  |> Map.merge(heard.body)
                  |> Map.merge(more)

                body = Chat.message(chat.id, id, text, top && top.number, more)
                event = {actor.id, "message.posted", body, about ++ heard.about}
                absent = Enum.map(absent, & &1.name)
                {:ok, %{told: told, absent: absent}, came ++ [event | heard.events]}
              end
          end
        end
      end)
    end
  end

  # A person speaks in an open meeting with a reply. An agent only does on its turn.
  defp heard(space, chat, %{kind: :person} = actor, %{number: number}),
    do: Flow.heard(space, actor, chat.id, number) || @unheard

  defp heard(_space, _chat, _actor, _top), do: @unheard

  # Nothing to answer is a top message.
  defp replied_to(_chat, nil), do: {:ok, nil}

  defp replied_to(chat, number), do: top_message(chat, number)

  # The message comes next in the log of the space, after the agents that came for it.
  defp tell(space, chat, told, before) do
    number = Log.last_number(space.id) + before + 1

    rows =
      for member <- told do
        %{
          member_id: Ecto.UUID.dump!(member.id),
          space_id: Ecto.UUID.dump!(space.id),
          number: number,
          chat_id: Ecto.UUID.dump!(chat.id)
        }
      end

    Repo.insert_all("mentions", rows)
  end

  # Not in the middle of a word, so an email address mentions nobody.
  @mention ~r/(?<![\w@.\/-])@([a-z][a-z0-9]*(?:-[a-z0-9]+)*)(?!\w|-\w)/iu

  defp mentioned(space, chat, actor, names, roles, top) do
    {called, came} = called(chat, roles, top)

    # Only those the sender may know. Otherwise an agent could find out who exists.
    Policy.known_members(actor)
    |> where([m], m.name in ^names and m.id != ^actor.id)
    |> join(:left, [m], sm in "space_members",
      on: sm.member_id == m.id and sm.space_id == type(^space.id, :binary_id)
    )
    |> order_by([m], m.name)
    |> select([m, sm], {m, not is_nil(sm.member_id)})
    |> Repo.all()
    |> Enum.split_with(&elem(&1, 1))
    |> then(fn {told, absent} ->
      told = Enum.uniq_by(Enum.map(told, &elem(&1, 0)) ++ called, & &1.id)
      {Enum.reject(told, &(&1.id == actor.id)), Enum.map(absent, &elem(&1, 0)), came}
    end)
  end

  defp names_in(text),
    do: for([_, name] <- Regex.scan(@mention, text), uniq: true, do: Member.normalize(name))

  # The roles that are named. A page shows those names as a mention too.
  defp named_roles(_space, []), do: []

  defp named_roles(space, names),
    do: for({role, _} <- Crew.let_in(space), role.slug in names, do: role)

  # With the name of an agent role, one of its agents answers: the one that already speaks in
  # the thread, or whoever has the least to do.
  defp called(chat, roles, top) do
    roles = Enum.filter(roles, & &1.model)
    speak = if roles != [] and top, do: speakers(chat, top.number), else: []

    Enum.reduce(roles, {[], []}, fn role, {members, events} ->
      {member, came} = Crew.anyone(role, first: speak)
      {members ++ [member], events ++ came}
    end)
  end

  # Whoever spoke last, first.
  defp speakers(chat, top) do
    Repo.all(
      from e in exclude(posted(chat), :preload),
        where: e.space_id == ^chat.space_id,
        where: e.number == ^top or fragment("?->>'reply_to'", e.body) == ^to_string(top),
        where: not is_nil(e.actor_id),
        order_by: [desc: e.number],
        select: e.actor_id
    )
    |> Enum.uniq()
  end

  defp sent?(space, actor, id) do
    Repo.exists?(
      from e in Event,
        # The index on the ids of messages starts with the log.
        join: l in "event_logs",
        on: l.id == e.log_id and l.space_id == type(^space.id, :binary_id),
        where: e.kind == "message.posted" and e.actor_id == ^actor.id,
        where: fragment("?->>'id'", e.body) == ^id
    )
  end

  @doc """
  Remembers that a member has read a chat up to a number, and saw these mentions.
  It never goes back.
  """
  def seen(scope, chat_id, number, mentions \\ []) do
    with {:ok, actor, space, chat} <- ask(scope, :keep_up, chat_id) do
      number = min(number, Log.last_number(space.id))

      read = %{
        chat_id: Ecto.UUID.dump!(chat.id),
        member_id: Ecto.UUID.dump!(actor.id),
        number: number
      }

      {moved, _} =
        Repo.insert_all("chat_reads", [read],
          conflict_target: [:chat_id, :member_id],
          on_conflict:
            from(r in "chat_reads", update: [set: [number: ^number]], where: r.number < ^number)
        )

      {saw, _} =
        Repo.update_all(
          from(n in "mentions",
            where: n.member_id == type(^actor.id, :binary_id),
            where: n.space_id == type(^space.id, :binary_id),
            where: n.chat_id == type(^chat.id, :binary_id),
            where: n.number in ^mentions and is_nil(n.seen_at)
          ),
          set: [seen_at: DateTime.utc_now()]
        )

      if moved + saw > 0, do: Log.announce_messages([actor.id])
      :ok
    end
  end

  @doc """
  How many messages are new to a member, for each chat that has any. Their own
  messages, archived chats and what was said before they came in don't count.

  Replies don't count either. What someone has read is the newest message they saw
  in the chat, and the chat shows its top messages; a reply is seen in its thread.
  A reply that counted here would stay unread, with nothing new to see, until a
  top message came after it. Someone named in a reply finds it in their inbox.
  """
  def unread(scope) do
    Policy.with_actor(scope, fn actor ->
      Repo.all(
        from sm in "space_members",
          join: c in Chat,
          on: c.space_id == sm.space_id and is_nil(c.archived_at),
          left_join: r in "chat_reads",
          on: r.chat_id == c.id and r.member_id == sm.member_id,
          join: e in Event,
          on:
            e.kind == "message.posted" and
              fragment("?->>'chat' = ?::text", e.body, c.id) and
              is_nil(fragment("?->>'reply_to'", e.body)) and
              e.number > fragment("greatest(?, ?)", r.number, sm.from_number),
          where: sm.member_id == type(^actor.id, :binary_id),
          where: is_nil(e.actor_id) or e.actor_id != ^actor.id,
          group_by: c.id,
          select: %{space_id: c.space_id, chat_id: c.id, count: count()}
      )
    end)
  end

  @doc "The messages that mention a member and weren't on their screen yet, oldest first."
  def mentions(scope) do
    Policy.with_actor(scope, fn actor ->
      Repo.all(
        from n in "mentions",
          join: s in subquery(Policy.own_spaces(actor)),
          on: s.id == n.space_id,
          join: c in Chat,
          on: c.id == n.chat_id,
          join: e in Event,
          on: e.space_id == s.id and e.number == n.number,
          join: a in assoc(e, :actor),
          where: n.member_id == type(^actor.id, :binary_id) and is_nil(n.seen_at),
          order_by: e.at,
          limit: @page,
          select: %{space: s.name, chat: c, message: e, member: a}
      )
    end)
  end

  defp ask(scope, action, chat_id), do: Policy.record(scope, action, Chat, chat_id)

  defp valid_id(id) do
    with :error <- Ecto.UUID.cast(id), do: {:error, :invalid}
  end

  # Counted in codepoints, which can be more than the characters that `tidy` counts.
  defp valid_text(text) do
    with {:ok, text} <- Words.tidy(text, @longest) do
      if length(String.codepoints(text)) <= @longest, do: {:ok, text}, else: {:error, :invalid}
    end
  end

  # The messages of a chat, with who wrote them, if that wasn't an automation.
  defp posted(chat) do
    from e in Event,
      left_join: a in assoc(e, :actor),
      where: e.kind == "message.posted" and fragment("?->>'chat'", e.body) == ^chat.id,
      preload: [actor: a]
  end

  # The top messages of a chat: those that answer nothing. Messages from before
  # threads have no `reply_to`, and are top messages too.
  defp messages(chat),
    do: posted(chat) |> where([e], is_nil(fragment("?->>'reply_to'", e.body)))

  # The replies in a chat: the messages that answer another. Messages from before
  # threads have no `reply_to`, and are top messages.
  defp replies(chat),
    do: posted(chat) |> where([e], not is_nil(fragment("?->>'reply_to'", e.body)))
end
