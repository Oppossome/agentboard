defmodule Agentboard.Chats do
  @moduledoc """
  Talking in a space, which can have several chats.

  A message is a `message.posted` event, so it has a number in the space's log and
  is never changed or removed. Its body holds the chat, the text, an id that the
  sender picked and the names of who is mentioned.

  How far someone has read is their own business. It isn't an event, because the
  log would show everyone who reads what.
  """
  import Ecto.Query
  alias Agentboard.{Policy, Repo}
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.Members.Member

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
          for field <- [:name, :purpose], Map.has_key?(changeset.changes, field) do
            %{"field" => "#{field}", "old" => Map.get(chat, field), "new" => Map.get(new, field)}
          end

        body = %{"chat" => chat.id, "name" => new.name, "changes" => changes}

        if changes == [],
          do: {:unchanged, new},
          else: {:ok, new, {actor.id, "chat.changed", body}}
      end
    end)
  end

  @doc "Puts a chat away. It can still be read, but nobody writes in it. General stays."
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
  The newest messages, oldest first, and whether there are earlier ones.

  ## Options

    * `:before` - only messages with a smaller number
    * `:from` - all messages from this number on, for a page that had them before.
      Beyond #{@most} only the newest.
  """
  def recent(scope, chat_id, opts \\ []) do
    with {:ok, _actor, _space, chat} <- ask(scope, :read, chat_id) do
      messages = from e in messages(chat), order_by: [desc: e.number]

      page =
        case {opts[:before], opts[:from]} do
          {nil, nil} -> limit(messages, @page)
          {nil, from} -> messages |> where([e], e.number >= ^from) |> limit(@most)
          {before, _} -> messages |> where([e], e.number < ^before) |> limit(@page)
        end

      page = page |> Repo.all() |> Enum.reverse()
      {:ok, page, page != [] and Repo.exists?(where(messages, [e], e.number < ^hd(page).number))}
    end
  end

  @doc "The messages after a number, oldest first, and whether there are more after those."
  def since(scope, chat_id, number) do
    with {:ok, _actor, _space, chat} <- ask(scope, :read, chat_id) do
      page =
        Repo.all(
          from e in messages(chat),
            where: e.number > ^number,
            order_by: e.number,
            limit: @most
        )

      {:ok, page, length(page) == @most}
    end
  end

  @doc """
  Says something. Only for members of the space.

  The sender picks `id`, a UUID. Sending the same one again changes nothing, so
  it's safe to try again when no answer came.

  Returns who was told because of an `@name`, and the names of those who weren't,
  because they aren't in the space.
  """
  def post(scope, chat_id, id, text) do
    with {:ok, _, space, _} <- ask(scope, :post, chat_id),
         {:ok, id} <- valid_id(id),
         {:ok, text} <- valid_text(text) do
      Log.write(space.id, fn ->
        with {:ok, actor, space, chat} <- ask(scope, :post, chat_id) do
          cond do
            sent?(space, actor, id) -> {:unchanged, %{told: [], absent: []}}
            chat.archived_at -> {:error, :archived}
            true -> say(space, chat, actor, id, text)
          end
        end
      end)
    end
  end

  defp say(space, chat, actor, id, text) do
    {told, absent} = mentioned(space, actor, text)
    number = Log.last_number(space.id) + 1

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

    body = %{
      "chat" => chat.id,
      "id" => id,
      "text" => text,
      "mentions" => Enum.map(told, & &1.name)
    }

    {:ok, %{told: told, absent: Enum.map(absent, & &1.name)}, {actor.id, "message.posted", body}}
  end

  # Not in the middle of a word, so an email address mentions nobody.
  @mention ~r/(?<![\w@.\/-])@([a-z][a-z0-9]*(?:-[a-z0-9]+)*)(?!\w|-\w)/iu

  defp mentioned(space, actor, text) do
    names = for [_, name] <- Regex.scan(@mention, text), uniq: true, do: Member.normalize(name)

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
      {Enum.map(told, &elem(&1, 0)), Enum.map(absent, &elem(&1, 0))}
    end)
  end

  defp sent?(space, actor, id) do
    Repo.exists?(
      from e in Event,
        where: e.space_id == ^space.id and e.kind == "message.posted" and e.actor_id == ^actor.id,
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

      if moved + saw > 0, do: Log.announce_unread([actor.id])
      :ok
    end
  end

  @doc """
  How many messages are new to a member, for each chat that has any. Their own
  messages, archived chats and what was said before they came in don't count.
  """
  def unread(scope) do
    with_actor(scope, fn actor ->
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
              e.number > fragment("greatest(?, ?)", r.number, sm.from_number),
          where: sm.member_id == type(^actor.id, :binary_id) and e.actor_id != ^actor.id,
          group_by: c.id,
          select: %{space_id: c.space_id, chat_id: c.id, count: count()}
      )
    end)
  end

  @doc "The messages that mention a member and weren't on their screen yet, oldest first."
  def mentions(scope) do
    with_actor(scope, fn actor ->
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

  defp with_actor(scope, fun) do
    case Policy.actor(scope) do
      {:ok, actor} -> fun.(actor)
      {:error, _} -> []
    end
  end

  # Asks policy about the space of a chat. A chat that is hidden looks the same as none.
  defp ask(scope, action, chat_id) do
    with {:ok, _} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(chat_id),
         %Chat{} = chat <- Repo.get(Chat, id),
         {:ok, actor, space} <- Policy.space(scope, action, chat.space_id) do
      {:ok, actor, space, chat}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  defp valid_id(id) do
    with :error <- Ecto.UUID.cast(id), do: {:error, :invalid}
  end

  # The database can't store a zero byte in a text.
  defp valid_text(text) when is_binary(text) do
    text = if String.valid?(text), do: String.trim(text), else: ""

    if text != "" and not String.contains?(text, <<0>>) and
         length(String.codepoints(text)) <= @longest,
       do: {:ok, text},
       else: {:error, :invalid}
  end

  defp valid_text(_), do: {:error, :invalid}

  defp messages(chat) do
    from e in Event,
      join: a in assoc(e, :actor),
      where: e.kind == "message.posted" and fragment("?->>'chat'", e.body) == ^chat.id,
      preload: [actor: a]
  end
end
