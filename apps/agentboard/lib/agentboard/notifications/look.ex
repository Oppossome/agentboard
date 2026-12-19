defmodule Agentboard.Notifications.Look do
  @moduledoc """
  Looks at someone's inbox after something happened, and sends what is new there. Nothing else
  has to know what is worth a notification: whatever gets into the inbox is seen here.

  It waits a few seconds first. What someone reads or does at once isn't worth one, and
  neither is what is gone again.

  In quiet hours it leaves things alone and looks again when they end. Only what still waits
  then is sent.
  """
  use Oban.Worker, queue: :push, max_attempts: 10
  import Ecto.Query
  alias Agentboard.{Inbox, Repo, Scope}
  alias Agentboard.Members.Member
  alias Agentboard.Notifications.{Browser, Choices, Send}

  @seconds 5
  # More than so many at once become one.
  @single 3

  @doc """
  Looks soon at the inbox of everyone in these spaces. Inside the transaction of a change, so
  it can't get lost. Costs nothing more than a question while nobody uses notifications.
  """
  def at_spaces([]), do: :ok

  def at_spaces(space_ids) do
    at(
      from sm in "space_members",
        where: sm.space_id in type(^space_ids, {:array, :binary_id}),
        select: sm.member_id
    )
  end

  @doc "The same for one member."
  def at_member(id),
    do: at(from m in "members", where: m.id == type(^id, :binary_id), select: m.id)

  defp at(members) do
    Repo.all(
      from b in Browser.live(),
        where: b.member_id in subquery(members),
        distinct: true,
        select: b.member_id
    )
    |> Enum.map(&new(%{member: &1}, schedule_in: @seconds))
    |> Oban.insert_all()

    :ok
  end

  @impl true
  def perform(%{args: %{"member" => id}}) do
    {:ok, _} =
      Repo.transact(fn ->
        browsers = Repo.all(from b in Browser.live(), where: b.member_id == ^id, select: b.id)
        if browsers != [], do: look(id, browsers)
        {:ok, nil}
      end)

    :ok
  end

  defp look(id, browsers) do
    choices = hold(id)
    items = items(id)
    known = known(id)
    forget(id, known -- Enum.map(items, & &1.key))

    until = Choices.quiet_until(choices)

    {wanted, others} =
      items |> Enum.reject(&(&1.key in known)) |> Enum.split_with(&want?(&1, choices))

    {now, later} =
      Enum.split_with(wanted, &(until == nil or (&1.why == :hold and choices.through)))

    # What nobody wants to hear about counts as seen. Otherwise all of it would come at once
    # after they change their mind.
    remember(id, now ++ others)

    for browser <- browsers,
        keys <- together(Enum.map(now, & &1.key)),
        do: Oban.insert!(Send.new(%{browser: browser, keys: keys}))

    if later != [],
      do:
        %{member: id, quiet: until}
        |> new(
          scheduled_at: until,
          unique: [period: :infinity, states: [:scheduled], keys: [:member, :quiet]]
        )
        |> Oban.insert!()
  end

  defp want?(%{why: why}, choices), do: Map.fetch!(choices, why)

  defp together([]), do: []
  defp together(keys) when length(keys) > @single, do: [keys]
  defp together(keys), do: Enum.map(keys, &[&1])

  @doc "Everything in the inbox of a member, see `Agentboard.Inbox.items/1`."
  def items(member_id) do
    {inbox, _} = Inbox.read(%Scope{member: %Member{id: member_id}})
    Inbox.items(inbox)
  end

  @doc """
  Counts everything that waits for a member now as seen, inside a transaction. Someone who turns
  notifications on has it in front of them.
  """
  def catch_up(id) do
    hold(id)
    forget(id, known(id))
    remember(id, items(id))
  end

  # Two at once would both send the same thing.
  defp hold(id), do: Repo.one!(from c in Choices, where: c.member_id == ^id, lock: "FOR UPDATE")

  defp known(id),
    do: Repo.all(from n in "notified", where: n.member_id == type(^id, :binary_id), select: n.key)

  defp forget(_id, []), do: :ok

  defp forget(id, keys) do
    Repo.delete_all(
      from n in "notified", where: n.member_id == type(^id, :binary_id) and n.key in ^keys
    )
  end

  defp remember(id, items) do
    rows = for item <- items, do: %{member_id: Ecto.UUID.dump!(id), key: item.key}
    Repo.insert_all("notified", rows, on_conflict: :nothing)
  end
end
