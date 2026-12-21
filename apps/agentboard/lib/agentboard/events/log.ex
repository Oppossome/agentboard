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
  alias Agentboard.Notifications.Look
  alias Agentboard.{Relay, Repo}

  @doc """
  Runs `fun` while holding the log of a space, or of the organisation for `nil`.

  `fun` returns `{:ok, result, event}` after a change, `{:unchanged, result}` when
  there was nothing to do, or `{:error, reason}`. An event is `{actor_id, kind, body}`,
  or `{actor_id, kind, body, record_ids}` to show it in the history of those records. `nil` can
  be among them. Several events go in a list, in the order they happened. Lists can be nested.

  An event that `add/2` added already can be among them, as it came from there.

  Open pages hear about it after the transaction is saved.
  """
  def write(space_id, fun) do
    run(fn ->
      # A new space has no log yet, so starting one holds the organisation's.
      hold(log(space_id)) || hold(log(nil))

      case fun.() do
        {:ok, result, events} ->
          {:ok, result, for(e <- List.flatten([events]), do: {space_id, e})}

        {:unchanged, result} ->
          {:ok, result, []}

        {:error, reason} ->
          {:error, reason}
      end
    end)
  end

  @doc """
  Runs `fun` while nobody else can change anything anywhere. For rare changes that
  touch the organisation and its spaces at once. `fun` returns
  `{:ok, result, [{space_id, event}]}` or `{:error, reason}`.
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
          added =
            Enum.sort_by(for({space_id, e} <- events, do: append(space_id, e)), & &1.number)

          added
          |> Enum.map(& &1.space_id)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()
          |> Look.at_spaces()

          {:ok, {result, added}}
        end
      end)

    with {:ok, {result, events}} <- result do
      announce(events)
      {:ok, result}
    end
  end

  @doc """
  Adds one event at once, inside `write/2`, for a change that has to keep its number. Returns
  the event, and that has to be among those that `fun` returns. Otherwise nobody hears of it.
  """
  def add(space_id, event), do: append(space_id, event)

  @doc "Makes the log of a new space, inside `write/2`."
  def create(space_id) do
    Repo.insert_all("event_logs", [
      %{id: Ecto.UUID.bingenerate(), space_id: Ecto.UUID.dump!(space_id)}
    ])
  end

  @doc "The number of the newest event. Inside `write/2` nobody else can add one."
  def last_number(space_id), do: Repo.one!(from l in log(space_id), select: l.last_number)

  @doc "Tells the open pages of these members that something else may need them now."
  def announce_unread(member_ids), do: announce_to(member_ids, :unread_changed)

  @doc "The same, where only messages are new to them, or not any more."
  def announce_messages(member_ids), do: announce_to(member_ids, :messages_changed)

  defp announce_to(member_ids, message),
    do: member_ids |> Enum.map(&member_topic/1) |> Relay.broadcast_all(message)

  def member_topic(member_id), do: "member:" <> member_id

  @doc "Tells everyone that an agent did something, without saying what or where."
  def announce_step(member_id), do: broadcast(steps_topic(), {:step, member_id})

  @doc "Tells everyone that agents have started or stopped working."
  def announce_runs, do: broadcast(runs_topic(), :runs_changed)

  def runs_topic, do: "runs"
  def steps_topic, do: "steps"

  def topic(nil), do: "organisation"
  def topic(space_id), do: "space:" <> space_id

  defp append(_space_id, %Event{} = added), do: added
  defp append(space_id, {actor_id, kind, body}), do: append(space_id, {actor_id, kind, body, []})

  defp append(space_id, {actor_id, kind, body, record_ids}) do
    {1, [{log_id, number}]} =
      Repo.update_all(
        from(l in log(space_id), select: {type(l.id, :binary_id), l.last_number}),
        inc: [last_number: 1]
      )

    event =
      Repo.insert!(%Event{
        log_id: log_id,
        number: number,
        space_id: space_id,
        actor_id: actor_id,
        kind: kind,
        body: body,
        at: DateTime.utc_now()
      })

    Repo.insert_all(
      "event_links",
      for(
        id <- record_ids,
        id != nil,
        do: %{record_id: Ecto.UUID.dump!(id), log_id: Ecto.UUID.dump!(log_id), number: number}
      )
    )

    event
  end

  defp log(nil), do: from(l in "event_logs", where: is_nil(l.space_id))

  defp log(space_id),
    do: from(l in "event_logs", where: l.space_id == type(^space_id, :binary_id))

  # Messages carry no content. Whoever gets one asks for the rest, through policy, and
  # for everything after the last number they saw. So the newest number is enough.
  defp announce(events) do
    # Nothing that others can see changes when someone logs in or out, or wants to be told.
    events = Enum.reject(events, &String.starts_with?(&1.kind, ["session.", "notifications."]))

    for {id, events} <- Enum.group_by(events, & &1.space_id), id != nil do
      number = List.last(events).number

      # Only chats and what is unread show messages, so nothing else has to be read again.
      if Enum.all?(events, &message?/1) do
        broadcast(topic(id), {:message, id, number})
        announce_messages(members(id))
      else
        broadcast(topic(id), {:event, id, number})
        if Enum.any?(events, &inside?(&1.kind)), do: announce_unread(members(id))
      end
    end

    # What happens to work and what someone says changes no member or space, so only
    # that space hears of it.
    {inside, others} = Enum.split_with(events, &inside?(&1.kind))
    if others != [], do: broadcast(topic(nil), :organisation_changed)

    # An issue that moves can start or end the work of an agent.
    if not Enum.all?(inside, &message?/1),
      do: broadcast(runs_topic(), :runs_changed)
  end

  # One that is said in a meeting changes whose turn it is.
  defp message?(event),
    do: String.starts_with?(event.kind, "message.") and event.body["meeting"] == nil

  defp inside?(kind),
    do:
      String.starts_with?(kind, [
        "message.",
        "issue.",
        "stage.",
        "claim.",
        "run.",
        "plan.",
        "epic.",
        "question.",
        "meeting.",
        "knowledge.",
        "folder.",
        "artifact.",
        "note."
      ])

  defp members(space_id) do
    Repo.all(
      from sm in "space_members",
        where: sm.space_id == type(^space_id, :binary_id),
        select: type(sm.member_id, :binary_id)
    )
  end

  defp broadcast(topic, message), do: Relay.broadcast(topic, message)
end
