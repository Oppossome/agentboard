defmodule Agentboard.WorkflowTest do
  @moduledoc """
  Tries many made-up workflows. Whether an issue can get stuck is worked out here a
  second time, by following every result from every stage, so that a mistake in
  `Agentboard.Workflow.check/2` shows.
  """
  use ExUnit.Case, async: true
  alias Agentboard.Workflow
  alias Agentboard.Workflow.{Automation, Stage}

  @count 5_000
  @conditions ["", "feature", "chore", "data", "security", "touch"]

  # Mostly sensible, with something wrong now and then. The same ones each time.
  defp made_up(n) do
    :rand.seed(:exsss, {4, 0, n})
    middle = for i <- 1..Enum.random(1..6)//1, do: made_up_stage(i)
    ids = ["ready" | Enum.map(middle, & &1.id)] ++ ["done"]
    last = length(ids) - 1

    middle =
      for {stage, i} <- Enum.with_index(middle, 1) do
        pass = if rarely(40), do: Enum.random(ids), else: Enum.at(ids, Enum.random((i + 1)..last))
        works = for(%{type: :work, id: id} <- Enum.take(middle, i - 1), do: id)
        back = if works == [] or rarely(40), do: Enum.random(ids), else: Enum.random(works)
        %{stage | pass: pass, fail: if(stage.type == :check, do: back)}
      end

    automations =
      for _ <- 1..Enum.random(0..5)//1 do
        at = Enum.random(middle)
        action = Enum.random([:send, :send, :send, :tell, :tests])
        here = Enum.find_index(ids, &(&1 == at.id))
        ahead = Enum.at(ids, Enum.random((here + 1)..last))

        %Automation{
          on: Enum.random(if(rarely(20), do: [:pass, :fail, :enter, :wait], else: [:pass])),
          at: at.id,
          kind: Enum.random(@conditions),
          action: action,
          to: if(action == :send, do: if(rarely(40), do: Enum.random(ids), else: ahead)),
          off: rarely(5)
        }
      end

    ready = %Stage{id: "ready", name: "Ready", type: :wait}
    done = %Stage{id: "done", name: "Done", type: :done}
    %Workflow{stages: [ready | middle] ++ [done], automations: automations}
  end

  defp made_up_stage(i) do
    type = if i == 1 and not rarely(20), do: :work, else: Enum.random([:work, :check, :check])
    stage = %Stage{id: "s#{i}", name: "Stage #{i}", type: type}

    cond do
      type == :work -> stage
      rarely(3) -> %{stage | who: :person}
      true -> %{stage | who: :agent, job: "Reviewer", limit: Enum.random(1..5)}
    end
  end

  defp rarely(n), do: :rand.uniform(n) == 1

  # Every stage that an issue can get to with any result, or :lost when one leads nowhere.
  defp reachable(flow, kind, from), do: spread(flow, kind, [from], MapSet.new())

  defp spread(_flow, _kind, [], seen), do: seen

  defp spread(flow, kind, [id | rest], seen) do
    if id in seen,
      do: spread(flow, kind, rest, seen),
      else: spread(flow, kind, nexts(flow, kind, id) ++ rest, MapSet.put(seen, id))
  end

  defp nexts(flow, kind, id) do
    case Enum.find(flow.stages, &(&1.id == id)) do
      nil -> []
      %{type: :done} -> []
      %{type: :wait} -> [Enum.find(flow.stages, %{id: :lost}, &(&1.type == :work)).id]
      %{type: :work} = s -> [go(flow, kind, s, :pass, s.pass)]
      s -> [go(flow, kind, s, :pass, s.pass), go(flow, kind, s, :fail, s.fail)]
    end
  end

  defp go(flow, kind, stage, on, usual) do
    sends =
      for %{action: :send, off: false, on: ^on} = a <- flow.automations,
          a.at == stage.id and a.kind in ["", kind],
          do: a.to

    List.first(sends) || usual || :lost
  end

  defp stuck?(flow, kind) do
    all = reachable(flow, kind, "ready")

    :lost in all or
      Enum.any?(all, fn id ->
        "done" not in reachable(flow, kind, id) or passes(flow, kind, id) == :never
      end)
  end

  # Someone who passes everything gets to the end.
  defp passes(flow, kind, id, steps \\ 0)
  defp passes(_flow, _kind, "done", _steps), do: :ends
  defp passes(_flow, _kind, _id, 50), do: :never

  defp passes(flow, kind, id, steps) do
    case nexts(flow, kind, id) do
      [next | _] -> passes(flow, kind, next, steps + 1)
      [] -> :never
    end
  end

  # Every way an issue can take. A person has to pass the work that is finished.
  defp unchecked_end?(flow, kind) do
    follow(flow, kind, [{"ready", false}], MapSet.new())
  end

  defp follow(_flow, _kind, [], _seen), do: false
  defp follow(_flow, _kind, [{"done", false} | _], _seen), do: true

  defp follow(flow, kind, [{id, checked?} = here | rest], seen) do
    if here in seen do
      follow(flow, kind, rest, seen)
    else
      stage = Enum.find(flow.stages, &(&1.id == id))

      next =
        case {stage.type, nexts(flow, kind, id)} do
          {:done, _} -> []
          {:check, [pass, fail]} -> [{pass, checked? or stage.who == :person}, {fail, false}]
          {_, [next]} -> [{next, false}]
        end

      follow(flow, kind, next ++ rest, MapSet.put(seen, here))
    end
  end

  test "an issue can't get stuck in any workflow that is allowed" do
    {allowed, refused} = 1..@count |> Enum.map(&made_up/1) |> Enum.split_with(&allowed?/1)

    # Both happen often, so the test says something.
    assert length(allowed) > @count / 10
    assert length(refused) > @count / 10

    for flow <- allowed,
        kind <- Workflow.kinds(),
        do: refute(stuck?(flow, kind), "stuck as #{kind}: #{inspect(flow)}")
  end

  test "what the owner requires has no way around it, and can always be added" do
    strict = Workflow.strict_kinds()
    allowed = 1..@count |> Stream.map(&made_up/1) |> Enum.filter(&allowed?/1)
    {safe, unsafe} = Enum.split_with(allowed, &(Workflow.check(&1, strict) == :ok))
    assert length(safe) > 50
    assert length(unsafe) > 50

    for flow <- safe,
        kind <- strict,
        do: refute(unchecked_end?(flow, kind), "#{kind} without a person: #{inspect(flow)}")

    for flow <- unsafe do
      fixed = Workflow.keep_safe(flow, strict)
      assert Workflow.check(fixed, strict) == :ok, "still unsafe: #{inspect(fixed)}"
      for kind <- strict, do: refute(unchecked_end?(fixed, kind))
      # Other work goes the way it went.
      for s <- flow.stages, s.type in [:work, :check] do
        assert elem(Workflow.onward(fixed, s, "chore", :pass), 0).id ==
                 elem(Workflow.onward(flow, s, "chore", :pass), 0).id
      end
    end
  end

  test "changing an allowed workflow gives one that is allowed, or says what is wrong" do
    for n <- 1..2000, flow = made_up(n), allowed?(flow) do
      stage = Enum.random(flow.stages)

      changed =
        Enum.random([
          fn -> Workflow.remove_stage(flow, stage.id) end,
          fn -> Workflow.move_stage(flow, stage.id, Enum.random([-1, 1])) end,
          fn ->
            what = Enum.random([:work, :person, :agent])

            with {:ok, flow, _} <- Workflow.add_stage(flow, stage.id, what, "New", ""),
                 do: {:ok, flow}
          end
        ]).()

      with {:ok, changed} <- changed, true <- allowed?(changed) do
        for kind <- Workflow.kinds(), do: refute(stuck?(changed, kind))
      end
    end
  end

  test "the ready-made ones are allowed, and survive being stored" do
    for name <- Workflow.ready_made(), flow = Workflow.ready_made(name) do
      assert Workflow.check(flow) == :ok

      assert flow |> Workflow.dump() |> Jason.encode!() |> Jason.decode!() |> Workflow.load!() ==
               flow

      fixed = Workflow.keep_safe(flow, Workflow.strict_kinds())
      assert Workflow.check(fixed, Workflow.strict_kinds()) == :ok
    end

    usual = Workflow.ready_made("Build and review")
    assert Workflow.keep_safe(usual, Workflow.strict_kinds()) == usual
    assert Workflow.ready_made("Something else") == nil
  end

  test "a check before more work isn't enough" do
    flow = Workflow.ready_made("Design first")
    assert Workflow.safe?(flow, "security")
    # Without its automations, a person only looks at the design.
    refute Workflow.safe?(%{flow | automations: []}, "security")
    assert Workflow.needed?(flow, 0, ["security"])
    refute Workflow.needed?(flow, 1, ["security"])
    refute Workflow.needed?(flow, 0, [])
  end

  test "says what is wrong" do
    flow = Workflow.ready_made("Build and review")
    change = &Workflow.check(Workflow.change_stage(flow, &1, &2))

    assert {:error, [{:pass, "Review"}]} = change.("review", %{pass: "build"})
    assert {:error, [{:fail, "Review"}]} = change.("review", %{fail: "final"})
    assert {:error, [{:limit, "Review"}]} = change.("review", %{limit: 9})
    assert {:error, [{:who, "Review"} | _]} = change.("review", %{who: :anyone})
    assert {:error, [{:name, " "}]} = change.("review", %{name: " "})
    assert {:error, [{:name, _}, {:name, _}]} = change.("review", %{name: "building"})
    assert {:error, [:ends | _]} = Workflow.check(%Workflow{})

    # A person takes over the check, and what only an agent needs goes along.
    by_person = Workflow.change_stage(flow, "review", %{who: :person})
    assert Workflow.check(by_person) == :ok
    refute Enum.any?(by_person.automations, &(&1.action == :tests))

    {:ok, without} = Workflow.remove_stage(flow, "final")
    assert Workflow.check(without) == :ok
    assert {:error, [{:needs_person, "data"}]} = Workflow.check(without, ["data"])
    assert {:error, [:nothing_to_check]} = Workflow.add_stage(flow, "ready", :person, "X", "")
  end

  test "something that isn't known is never skipped" do
    stored = Workflow.dump(Workflow.ready_made("No review"))

    assert_raise KeyError, fn ->
      Workflow.load!(put_in(stored, ["stages", Access.at(1), "x"], 1))
    end

    assert_raise KeyError, fn ->
      Workflow.load!(put_in(stored, ["stages", Access.at(1), "type"], "x"))
    end

    assert_raise FunctionClauseError, fn -> Workflow.load!(Map.put(stored, "more", 1)) end
  end

  defp allowed?(flow), do: Workflow.check(flow) == :ok
end
