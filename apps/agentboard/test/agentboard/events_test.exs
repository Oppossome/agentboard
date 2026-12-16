defmodule Agentboard.EventsTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Events, Spaces}
  alias Agentboard.Events.Log

  test "are read by number, by who did it and in parts" do
    [lead, agent] = [person(), agent()]
    space = space(lead, :open, [agent])
    {:ok, _} = Log.write(space.id, fn -> {:ok, nil, {agent.id, "test", %{}}} end)

    assert {:ok, [%{number: 2}, %{number: 3}]} = Events.since(scope(lead), space.id, 1)

    assert {:ok, [%{number: 3, actor: %{kind: :agent}}]} =
             Events.recent(scope(lead), space.id, by: :agent)

    assert {:ok, [%{number: 1}]} = Events.recent(scope(lead), space.id, before: 2)
  end

  test "open pages hear about them, without the content" do
    lead = person()
    space = space(lead, :open)
    Events.subscribe(scope(lead), space.id)
    {:ok, _} = Spaces.join(scope(person()), space.id)
    id = space.id
    assert_receive {:agentboard, {:event, ^id, 2}}
  end

  test "a change that fails leaves no event" do
    lead = person()
    space = space(lead)
    assert {:error, :no} = Log.write(space.id, fn -> {:error, :no} end)
    assert {:ok, [%{number: 1}]} = Events.since(scope(lead), space.id, 0)
  end

  for statement <- [
        "UPDATE events SET kind = 'x'",
        "DELETE FROM events",
        "TRUNCATE events CASCADE"
      ] do
    test "the database refuses: #{statement}" do
      space(person())

      assert_raise Postgrex.Error, ~r/never changed or removed/, fn ->
        Repo.query!(unquote(statement))
      end
    end
  end
end
