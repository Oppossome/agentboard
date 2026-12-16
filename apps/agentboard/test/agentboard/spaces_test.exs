defmodule Agentboard.SpacesTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Events, Spaces}

  defp kinds(space) do
    {:ok, events} = Events.since(scope(Repo.preload(space, :lead).lead), space.id, 0)
    Enum.map(events, &{&1.number, &1.kind})
  end

  test "whoever starts a space leads it" do
    lead = person()

    assert {:ok, space} =
             Spaces.create(scope(lead), %{"name" => " Product ", "access" => "private"})

    assert {:ok, %{name: "Product", mine: true, lead: %{id: id}}} =
             Spaces.get(scope(lead), space.id)

    assert id == lead.id
    assert [{1, "space.created"}] = kinds(space)
    assert {:error, _} = Spaces.create(scope(lead), %{"name" => " "})
    assert {:error, _} = Spaces.create(scope(lead), %{"name" => "X", "access" => "secret"})
  end

  test "anyone can join an open space, once" do
    [lead, member] = [person(), person()]
    space = space(lead, :open)
    assert {:ok, _} = Spaces.join(scope(member), space.id)
    assert {:ok, _} = Spaces.join(scope(member), space.id)
    assert [{1, "space.created"}, {2, "member.joined"}] = kinds(space)
  end

  test "someone who asks gets in when the lead lets them" do
    [lead, member] = [person(), person(name: "mei")]
    space = space(lead, :by_request)

    assert {:error, :forbidden} = Spaces.join(scope(member), space.id)
    assert {:error, :not_found} = Spaces.let_in(scope(lead), space.id, member.id)
    assert {:ok, _} = Spaces.ask_to_join(scope(member), space.id)
    assert {:ok, _} = Spaces.ask_to_join(scope(member), space.id)
    assert [%{asked: true, mine: false}] = Spaces.list(scope(member))
    assert {:error, :forbidden} = Spaces.get(scope(member), space.id)

    assert [%{space: "A space", member: %{name: "mei"}}] = Spaces.requests(scope(lead))
    assert {:ok, _} = Spaces.let_in(scope(lead), space.id, member.id)
    assert [] = Spaces.requests(scope(lead))
    assert {:ok, _} = Spaces.get(scope(member), space.id)

    # Someone who is in has nothing to ask.
    assert {:ok, _} = Spaces.ask_to_join(scope(member), space.id)
    assert [] = Spaces.requests(scope(lead))
    assert [_, {2, "member.asked"}, {3, "member.let_in"}] = kinds(space)
  end

  test "a request ends when the space becomes private" do
    [lead, member] = [person(), person()]
    space = space(lead, :by_request)
    {:ok, _} = Spaces.ask_to_join(scope(member), space.id)
    {:ok, _} = Spaces.change_settings(scope(lead), space.id, %{access: :private})
    assert [] = Spaces.requests(scope(lead))
    assert [] = Spaces.list(scope(member))
  end

  test "the lead can't be removed" do
    lead = person()
    space = space(lead)
    assert {:error, :forbidden} = Spaces.remove(scope(lead), space.id, lead.id)
    assert {:error, :not_found} = Spaces.remove(scope(lead), space.id, person().id)
  end

  test "someone leaves, but not the lead" do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    assert {:error, :forbidden} = Spaces.leave(scope(lead), space.id)
    assert {:ok, _} = Spaces.leave(scope(member), space.id)
    assert {:error, :not_found} = Spaces.get(scope(member), space.id)
    assert {3, "member.left"} = List.last(kinds(space))
  end

  test "the lead hands over, and can leave then" do
    [lead, member, agent] = [person(), person(), agent()]
    space = space(lead, :open, [member, agent])

    for wrong <- [agent.id, person().id, "nonsense"],
        do: assert({:error, :not_found} = Spaces.hand_over(scope(lead), space.id, wrong))

    assert {:ok, _} = Spaces.hand_over(scope(lead), space.id, member.id)

    assert {:error, :forbidden} =
             Spaces.change_settings(scope(lead), space.id, %{access: :private})

    assert {:ok, _} = Spaces.change_settings(scope(member), space.id, %{access: :private})
    assert {:ok, _} = Spaces.leave(scope(lead), space.id)
  end

  describe "settings" do
    setup do
      lead = person()
      %{lead: scope(lead), space: space(lead, :open)}
    end

    test "keep every version, and the event says what changed", %{lead: lead, space: space} do
      assert {:ok, {%{access: :open}, 1}} = Spaces.settings(lead, space.id)

      assert {:ok, %{access: :private}} =
               Spaces.change_settings(lead, space.id, %{"access" => "private"})

      assert {:ok, {%{access: :private}, 2}} = Spaces.settings(lead, space.id)

      assert {:ok, [%{kind: "settings.changed", body: body}, _]} = Events.recent(lead, space.id)

      assert %{
               "version" => 2,
               "changes" => [%{"field" => "access", "old" => "open", "new" => "private"}]
             } = body

      assert [1, 2] = Repo.all(from s in "space_settings", order_by: s.version, select: s.version)
    end

    test "don't change when nothing is different", %{lead: lead, space: space} do
      assert {:ok, _} = Spaces.change_settings(lead, space.id, %{access: :open})
      assert {:ok, {_, 1}} = Spaces.settings(lead, space.id)
    end

    test "refuse an unknown key or value", %{lead: lead, space: space} do
      for attrs <- [
            %{"acces" => "private"},
            %{acces: :private},
            %{"access" => "private", "x" => 1},
            %{"access" => "secret"},
            %{"access" => nil},
            %{"access" => ""}
          ] do
        assert {:error, %Ecto.Changeset{valid?: false}} =
                 Spaces.change_settings(lead, space.id, attrs)
      end

      assert {:ok, {%{access: :open}, 1}} = Spaces.settings(lead, space.id)
    end

    test "with an unknown key in the database aren't used", %{lead: lead, space: space} do
      Repo.update_all("space_settings", set: [settings: %{"access" => "open", "typo" => "x"}])

      assert_raise ArgumentError, ~r/unknown setting: typo/, fn ->
        Spaces.settings(lead, space.id)
      end
    end
  end
end
