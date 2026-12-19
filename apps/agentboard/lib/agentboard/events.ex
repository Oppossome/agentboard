defmodule Agentboard.Events do
  @moduledoc """
  Reading the event log, and hearing about new events. Everything that changes
  appends one, through `Agentboard.Events.Log`.

  What someone says in a chat or a meeting is an event too, but this module leaves that
  out. `Agentboard.Chats` and `Agentboard.Meetings` read it.
  """
  import Ecto.Query
  alias Agentboard.Events.{Event, Log}
  alias Agentboard.{Policy, Repo, Scope}

  @page 50

  @doc """
  Sends `{:agentboard, :organisation_changed}` when members or spaces may have
  changed. Read again what you show.

  Also sends `{:agentboard, :unread_changed}` when something else may need the member, see
  `Agentboard.Inbox`, and `{:agentboard, :messages_changed}` when only messages are new to
  them, or not any more. Then only `Agentboard.Chats` has something else to say.
  """
  def subscribe(%Scope{member: member}) do
    :ok = Phoenix.PubSub.subscribe(Agentboard.PubSub, Log.member_topic(member.id))
    Phoenix.PubSub.subscribe(Agentboard.PubSub, Log.topic(nil))
  end

  def subscribe(nil), do: {:error, :forbidden}

  @doc """
  Sends `{:agentboard, {:event, space_id, number}}` for what happens in a space, or with
  `:message` in place of `:event` when someone only said something in a chat.
  Subscribe first and read after, then nothing falls between.
  """
  def subscribe(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      Phoenix.PubSub.subscribe(Agentboard.PubSub, Log.topic(space.id))
    end
  end

  @doc "What happened in a space after a number, oldest first."
  def since(scope, space_id, number) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      {:ok,
       Repo.all(
         from e in in_space(space), where: e.number > ^number, order_by: e.number, limit: 500
       )}
    end
  end

  @doc "How many events a page of history has, if there are more."
  def page, do: @page

  @doc """
  What happened in a space, newest first, #{@page} at a time.

  ## Options

    * `:by` - only what a `:person` or an `:agent` did
    * `:before` - only events with a smaller number
  """
  def recent(scope, space_id, opts \\ []) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      query = from e in in_space(space), order_by: [desc: e.number], limit: @page

      query =
        case opts[:by] do
          nil -> query
          kind -> from [e, actor: a] in query, where: a.kind == ^kind
        end

      query =
        case opts[:before] do
          nil -> query
          number -> from e in query, where: e.number < ^number
        end

      {:ok, Repo.all(query)}
    end
  end

  @doc """
  What happened to one record in a space, such as an issue, newest first, #{@page} at a time.

  ## Options

    * `:before` - only events with a smaller number
    * `:after` - only events with a larger number, and then all of them
  """
  def about(scope, space_id, record_id, opts \\ []) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id),
         {:ok, record_id} <- Ecto.UUID.cast(record_id) do
      query =
        from e in in_space(space),
          join: l in "event_links",
          on: l.log_id == e.log_id and l.number == e.number,
          where: l.record_id == type(^record_id, :binary_id),
          order_by: [desc: l.number]

      query =
        case {opts[:after], opts[:before]} do
          {nil, nil} -> limit(query, @page)
          {nil, number} -> query |> where([e], e.number < ^number) |> limit(@page)
          {number, _} -> where(query, [e], e.number > ^number)
        end

      {:ok, Repo.all(query)}
    else
      :error -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp in_space(space) do
    from e in Event,
      left_join: a in assoc(e, :actor),
      as: :actor,
      where: e.space_id == ^space.id and e.kind not in ["message.posted", "meeting.said"],
      preload: [actor: a]
  end
end
