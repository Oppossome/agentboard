defmodule Agentboard.Relay do
  @moduledoc """
  Tells open pages and running agents that something happened, in every program that uses
  this database. The web server and the runner are two programs, so it goes through Postgres.

  A message holds no content, only what to read again. One can get lost, and whoever waits
  for it reads everything after the last they saw.
  """
  use GenServer
  alias Agentboard.Repo

  @channel "agentboard"

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Sends `{:agentboard, message}` to everyone who listens to a topic, wherever they run."
  def broadcast(topic, message) do
    local(topic, message)

    if on?() do
      payload = {me(), topic, message} |> :erlang.term_to_binary() |> Base.encode64()
      # What happened is saved already, so this must not fail it.
      Repo.query("SELECT pg_notify($1, $2)", [@channel, payload])
    end

    :ok
  end

  defp local(topic, message),
    do: Phoenix.PubSub.local_broadcast(Agentboard.PubSub, topic, {:agentboard, message})

  # Tests run in one program, inside a transaction that is never saved.
  defp on?, do: Application.get_env(:agentboard, :relay, true)

  # Which program this is.
  defp me, do: :persistent_term.get(__MODULE__, nil)

  @impl true
  def init(nil) do
    :persistent_term.put(__MODULE__, Ecto.UUID.generate())

    if on?() do
      {:ok, pid} =
        Repo.config()
        |> Keyword.take(~w(hostname port username password database socket_options ssl)a)
        |> Keyword.merge(auto_reconnect: true, sync_connect: false)
        |> Postgrex.Notifications.start_link()

      Postgrex.Notifications.listen(pid, @channel)
    end

    {:ok, nil}
  end

  @impl true
  def handle_info({:notification, _, _, @channel, payload}, state) do
    # Not with `:safe`. It refuses atoms that this program has not met yet, and in development
    # most modules load late. Only our own programs can send here.
    {from, topic, message} =
      payload
      |> Base.decode64!()
      |> :erlang.binary_to_term()

    if from != me(), do: local(topic, message)
    {:noreply, state}
  end
end
