defmodule Agentboard.ConcurrencyTest do
  @moduledoc """
  With real transactions that see each other, so these tests clean up after
  themselves instead of being undone.
  """
  use ExUnit.Case, async: false
  import Agentboard.Fixtures
  import Ecto.Query
  alias Agentboard.{Accounts, Chats, Desk, Events, Issues, Repo, Spaces}
  alias Agentboard.Accounts.Link
  alias Agentboard.Events.{Event, Log}
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    on_exit(fn -> unboxed(&Agentboard.DataCase.clean/0) end)
  end

  defp unboxed(fun), do: Sandbox.unboxed_run(Repo, fun)

  # Runs all at the same moment, each in its own connection.
  defp together(count, fun) do
    1..count
    |> Enum.map(fn n -> Task.async(fn -> unboxed(fn -> fun.(n) end) end) end)
    |> Task.await_many(20_000)
  end

  test "many changes at once get numbers without gaps, in the order they were saved" do
    lead = unboxed(fn -> person() end)
    space = unboxed(fn -> space(lead) end)

    # Reads all the time, like an open page. It must never see a number before a smaller one.
    reader =
      Task.async(fn ->
        unboxed(fn ->
          Stream.repeatedly(fn ->
            {:ok, events} = Events.since(scope(lead), space.id, 0)
            Enum.map(events, & &1.number)
          end)
          |> Enum.reduce_while([], fn numbers, seen ->
            if length(numbers) == 41,
              do: {:halt, [numbers | seen]},
              else: {:cont, [numbers | seen]}
          end)
        end)
      end)

    together(8, fn n ->
      for _ <- 1..5 do
        {:ok, _} = Log.write(space.id, fn -> {:ok, nil, {lead.id, "test", %{n: n}}} end)
        # One that fails must not use up a number.
        {:error, :no} = Log.write(space.id, fn -> {:error, :no} end)
      end
    end)

    for numbers <- Task.await(reader, 20_000),
        do: assert(numbers == Enum.to_list(1..length(numbers)//1))

    times =
      unboxed(fn ->
        Repo.all(
          from e in Event, where: e.space_id == ^space.id, order_by: e.number, select: e.at
        )
      end)

    assert times == Enum.sort(times, DateTime)
  end

  test "a second change waits until the first is saved" do
    lead = unboxed(fn -> person() end)
    space = unboxed(fn -> space(lead) end)
    test = self()

    first =
      Task.async(fn ->
        unboxed(fn ->
          Log.write(space.id, fn ->
            send(test, :holding)
            receive do: (:go -> {:ok, :first, {lead.id, "first", %{}}})
          end)
        end)
      end)

    assert_receive :holding

    second =
      Task.async(fn ->
        unboxed(fn ->
          Log.write(space.id, fn ->
            send(test, :second_in)
            {:ok, :second, {lead.id, "second", %{}}}
          end)
        end)
      end)

    refute_receive :second_in, 200
    send(first.pid, :go)
    assert [{:ok, :first}, {:ok, :second}] = Task.await_many([first, second])

    assert ["space.created", "first", "second"] =
             unboxed(fn ->
               Repo.all(
                 from e in Event,
                   where: e.space_id == ^space.id,
                   order_by: e.number,
                   select: e.kind
               )
             end)
  end

  test "a message that is sent many times at once is there once" do
    lead = unboxed(fn -> person() end)
    space = unboxed(fn -> space(lead) end)
    chat = unboxed(fn -> general(space) end)
    id = Ecto.UUID.generate()
    results = together(6, fn _ -> Chats.post(scope(lead), chat.id, id, "Hello") end)
    assert Enum.all?(results, &match?({:ok, _}, &1))
    assert {:ok, [_], false} = unboxed(fn -> Chats.recent(scope(lead), chat.id) end)
  end

  test "of everyone who takes an issue at once, one gets it and the others are told who" do
    lead = unboxed(fn -> person() end)
    members = unboxed(fn -> for _ <- 1..8, do: person() end)
    space = unboxed(fn -> space(lead, :open, members) end)

    for _ <- 1..5 do
      issue = unboxed(fn -> issue(space) end)
      results = together(8, &Issues.claim(scope(Enum.at(members, &1 - 1)), issue.id))
      assert [{{:ok, _}, won}] = for({{:ok, _}, _} = r <- Enum.zip(results, members), do: r)

      assert List.duplicate({:error, {:taken, won.name}}, 7) ==
               for({:error, _} = e <- results, do: e)

      assert {:ok, %{issue: %{claim: %{member: holder}}}} =
               unboxed(fn -> Issues.get(scope(lead), space.id, issue.number) end)

      assert holder.id == won.id
    end
  end

  test "two spaces that want the same prefix at once don't both get it" do
    people = unboxed(fn -> for _ <- 1..6, do: person() end)

    results =
      together(6, &Spaces.create(scope(Enum.at(people, &1 - 1)), %{name: "X", prefix: "ab"}))

    assert 1 = Enum.count(results, &match?({:ok, %{prefix: "AB"}}, &1))
    assert 5 = Enum.count(results, &match?({:error, %Ecto.Changeset{}}, &1))
  end

  test "a link that is used many times at once works once" do
    sam = unboxed(fn -> person(password_hash: nil) end)
    token = unboxed(fn -> Link.insert!(sam) end)
    results = together(6, fn n -> Accounts.use_link(token, "a long password #{n}") end)
    assert 1 = Enum.count(results, &match?({:ok, _}, &1))
    assert 5 = Enum.count(results, &(&1 == {:error, :not_found}))
  end

  test "many tries at the same moment don't get past the limit" do
    results = together(12, fn _ -> Accounts.log_in("nobody", "wrong", "192.0.2.1") end)
    assert 5 = Enum.count(results, &(&1 == {:error, :wrong}))
    assert 7 = Enum.count(results, &match?({:error, {:wait, _}}, &1))
  end

  test "nobody joins a space at the moment it becomes private" do
    lead = unboxed(fn -> person() end)
    space = unboxed(fn -> space(lead) end)
    members = unboxed(fn -> for _ <- 1..6, do: person() end)

    together(7, fn
      7 -> Spaces.change_settings(scope(lead), space.id, %{access: :private})
      n -> Spaces.join(scope(Enum.at(members, n - 1)), space.id)
    end)

    kinds =
      unboxed(fn ->
        Repo.all(
          from e in Event, where: e.space_id == ^space.id, order_by: e.number, select: e.kind
        )
      end)

    assert List.last(kinds) == "settings.changed"
  end

  test "an account that is closed while its owner does other things is nowhere afterwards" do
    [owner, lead, dana] = unboxed(fn -> [owner(), person(), person()] end)
    spaces = unboxed(fn -> for _ <- 1..4, do: space(lead) end)

    together(13, fn
      13 -> {:ok, _} = Accounts.close(scope(owner), dana.id)
      n when n > 8 -> Spaces.create(scope(dana), %{name: "Mine", access: :private})
      n when n > 4 -> Spaces.bring_in(scope(lead), Enum.at(spaces, n - 5).id, dana.id)
      n -> Spaces.join(scope(dana), Enum.at(spaces, n - 1).id)
    end)

    left =
      unboxed(fn ->
        Repo.all(
          from sm in "space_members", where: sm.member_id == type(^dana.id, :binary_id), select: 1
        )
      end)

    assert left == []
  end

  test "of many requests at once, only as many are paid for as there is money" do
    lead = unboxed(fn -> person() end)
    agent = unboxed(fn -> agent(model: "a/model", budget: 1_000) end)
    space = unboxed(fn -> space(lead, :open, [agent]) end)
    unboxed(fn -> issue(space) end)

    {_, scope} =
      unboxed(fn -> Desk.next(runner: "r", projects: [space.prefix], sandbox: true) end)

    results = together(8, fn _ -> Desk.reserve(scope, 300) end)
    assert Enum.count(results, &match?({:ok, _}, &1)) == 3
    assert Enum.count(results, &(&1 == {:error, {:no_money, :role}})) == 5
  end

  test "of many runners at once, one gets the work" do
    lead = unboxed(fn -> person() end)
    agent = unboxed(fn -> agent(model: "a/model") end)
    space = unboxed(fn -> space(lead, :open, [agent]) end)
    for _ <- 1..3, do: unboxed(fn -> issue(space) end)

    runs =
      together(6, fn n -> Desk.next(runner: "r#{n}", projects: [space.prefix], sandbox: true) end)

    assert [{_, _}] = Enum.reject(runs, &is_nil/1)
  end

  test "of many runners at once, only as many work as the role allows, in all spaces" do
    lead = unboxed(fn -> person() end)
    unboxed(fn -> role("Engineer", model: "a/model", most: 3) end)

    spaces =
      for _ <- 1..2 do
        unboxed(fn ->
          space = space(lead)
          {:ok, _} = Agentboard.Spaces.let_in_role(scope(lead), space.id, "Engineer")
          for _ <- 1..4, do: issue(space)
          space.prefix
        end)
      end

    runs = together(8, fn n -> Desk.next(runner: "r#{n}", projects: spaces, sandbox: true) end)

    runs =
      runs ++
        for n <- 1..4,
            do: unboxed(fn -> Desk.next(runner: "s#{n}", projects: spaces, sandbox: true) end)

    members = for {run, _} <- runs, do: run.member_id
    assert length(members) == 3
    assert Enum.uniq(members) == members
  end
end
