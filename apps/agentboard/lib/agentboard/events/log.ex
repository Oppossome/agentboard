defmodule Agentboard.Events.Log do
  @moduledoc """
  The only way to change anything. Other apps can't use this module, so they
  can't get around `Agentboard.Policy`.

  `write/2` runs a change and appends its event in one transaction. It locks the
  log's row first. Until the transaction ends nobody else can change that space,
  so what policy answers inside it stays true, and the event numbers appear in
  order and without gaps.
  """
  import Ecto.Query
  alias Agentboard.Events.Event
  alias Agentboard.Repo

  @doc """
  Runs `fun` while holding the log of a space, or of the organisation for `nil`.

  `fun` returns `{:ok, result, {actor_id, kind, body}}` after a change,
  `{:unchanged, result}` when there was nothing to do, or `{:error, reason}`.
  Open pages hear about it after the transaction is saved.
  """
  def write(space_id, fun) do
    run(fn ->
      # A new space has no log yet, so starting one holds the organisation's.
      hold(log(space_id)) || hold(log(nil))

      case fun.() do
        {:ok, result, event} -> {:ok, result, [{space_id, event}]}
        {:unchanged, result} -> {:ok, result, []}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  @doc """
  Runs `fun` while nobody else can change anything anywhere. For rare changes that
  touch the organisation and its spaces at once. `fun` returns
  `{:ok, result, [{space_id, {actor_id, kind, body}}]}` or `{:error, reason}`.
  """
  def write_everywhere(fun) do
    run(fn ->
      # The organisation first, and then no space can be started any more. Other
      # changes hold one log each, so they never wait for this one in a circle.
      hold(log(nil))
      hold(from l in "event_logs", where: not is_nil(l.space_id), order_by: l.id)
      fun.()
    end)
  end

  defp hold(query),
    do: query |> select([l], l.last_number) |> lock("FOR UPDATE") |> Repo.all() |> List.first()

  defp run(fun) do
    result =
      Repo.transact(fn ->
        with {:ok, result, events} <- fun.() do
          {:ok, {result, for({space_id, event} <- events, do: append(space_id, event))}}
        end
      end)

    with {:ok, {result, events}} <- result do
      Enum.each(events, &announce/1)
      {:ok, result}
    end
  end

  @doc "Makes the log of a new space, inside `write/2`."
  def create(space_id) do
    Repo.insert_all("event_logs", [
      %{id: Ecto.UUID.bingenerate(), space_id: Ecto.UUID.dump!(space_id)}
    ])
  end

  @doc "The number of the newest event. Inside `write/2` nobody else can add one."
  def last_number(space_id), do: Repo.one!(from l in log(space_id), select: l.last_number)

  @doc "Tells the open pages of these members that they have more or less to read."
  def announce_unread(member_ids),
    do: Enum.each(member_ids, &broadcast(member_topic(&1), :unread_changed))

  def member_topic(member_id), do: "member:" <> member_id

  def topic(nil), do: "organisation"
  def topic(space_id), do: "space:" <> space_id

  defp append(space_id, {actor_id, kind, body}) do
    {1, [{log_id, number}]} =
      Repo.update_all(
        from(l in log(space_id), select: {type(l.id, :binary_id), l.last_number}),
        inc: [last_number: 1]
      )

    Repo.insert!(%Event{
      log_id: log_id,
      number: number,
      space_id: space_id,
      actor_id: actor_id,
      kind: kind,
      body: body,
      at: DateTime.utc_now()
    })
  end

  defp log(nil), do: from(l in "event_logs", where: is_nil(l.space_id))

  defp log(space_id),
    do: from(l in "event_logs", where: l.space_id == type(^space_id, :binary_id))

  # Nothing that others can see changes when someone logs in or out.
  defp announce(%{kind: "session." <> _}), do: :ok

  # Messages carry no content. Whoever gets one asks for the rest, through policy.
  defp announce(event) do
    if event.space_id,
      do: broadcast(topic(event.space_id), {:event, event.space_id, event.number})

    # What someone says changes no member or space, so only that space hears of it.
    if event.kind == "message.posted",
      do: announce_unread(members(event.space_id)),
      else: broadcast(topic(nil), :organisation_changed)
  end

  defp members(space_id) do
    Repo.all(
      from sm in "space_members",
        where: sm.space_id == type(^space_id, :binary_id),
        select: type(sm.member_id, :binary_id)
    )
  end

  defp broadcast(topic, message),
    do: Phoenix.PubSub.broadcast(Agentboard.PubSub, topic, {:agentboard, message})
end
