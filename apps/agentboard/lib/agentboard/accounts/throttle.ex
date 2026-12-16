defmodule Agentboard.Accounts.Throttle do
  @moduledoc """
  Slows down repeated tries. A try is counted before the password is checked, so
  many at the same moment don't get past it. The waiting time doubles each time,
  up to 15 minutes, and everything is forgotten after an hour without tries.
  """
  import Ecto.Query
  alias Agentboard.Repo

  @forget 3600
  @longest 900

  @doc """
  Counts one try for each `{key, free}`, where `free` is how many are allowed
  before there is a wait. Counts nothing if one of them has to wait.
  """
  def try_all(keys) do
    now = DateTime.utc_now()

    # Sorted, so that two tries never wait for each other's rows.
    rows = keys |> Enum.map(fn {key, free} -> {hash(key), free} end) |> Enum.sort()

    Repo.transact(fn ->
      Repo.delete_all(
        from t in "throttles", where: t.tried_at < ^DateTime.add(now, -@forget, :second)
      )

      states = Enum.map(rows, fn {key, free} -> {key, free, hold(key, now)} end)

      case states |> Enum.map(fn {_, _, {_, until}} -> wait(until, now) end) |> Enum.max() do
        0 ->
          for {key, free, {tries, _}} <- states, do: count(key, tries + 1, free, now)
          {:ok, :counted}

        seconds ->
          {:error, {:wait, seconds}}
      end
    end)
  end

  @doc "Takes back a try that turned out to be right."
  def undo(key) do
    Repo.update_all(from(t in "throttles", where: t.key == ^hash(key)),
      inc: [tries: -1],
      set: [blocked_until: nil]
    )

    :ok
  end

  @doc "Forgets all tries for this key."
  def clear(key) do
    Repo.delete_all(from t in "throttles", where: t.key == ^hash(key))
    :ok
  end

  defp hold(key, now) do
    Repo.insert_all("throttles", [%{key: key, tries: 0, tried_at: now}], on_conflict: :nothing)

    Repo.one!(
      from t in "throttles",
        where: t.key == ^key,
        lock: "FOR UPDATE",
        select: {t.tries, type(t.blocked_until, :utc_datetime_usec)}
    )
  end

  defp count(key, tries, free, now) do
    until =
      if tries >= free do
        seconds = min(@longest, 5 * Integer.pow(2, min(tries - free, 10)))
        DateTime.add(now, seconds, :second)
      end

    Repo.update_all(from(t in "throttles", where: t.key == ^key),
      set: [tries: tries, tried_at: now, blocked_until: until]
    )
  end

  defp wait(nil, _now), do: 0
  defp wait(until, now), do: max(0, ceil(DateTime.diff(until, now, :millisecond) / 1000))

  defp hash(key), do: :crypto.hash(:sha256, :erlang.term_to_binary(key))
end
