defmodule Agentboard.SpacesTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Events, Issues, Spaces}
  alias Agentboard.Spaces.Role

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
      Repo.query!(~s(UPDATE space_settings SET settings = settings || '{"typo": "x"}'))

      assert_raise ArgumentError, ~r/unknown setting: typo/, fn ->
        Spaces.settings(lead, space.id)
      end
    end
  end

  describe "a role" do
    setup do
      [sam, dana, omar, mei] = for name <- ~w(sam dana omar mei), do: person(name: name)
      space = space(sam, :by_request, [dana, omar])
      {:ok, _} = Spaces.give_role(scope(sam), space.id, dana.id, "maintainer")
      %{sam: sam, dana: dana, omar: omar, mei: mei, space: space}
    end

    test "is given by the lead, and counts at once", %{space: space} = c do
      assert {:ok, %{may: may}} = Spaces.get(scope(c.dana), space.id)
      assert :manage_members in may
      {:ok, members} = Spaces.members(scope(c.sam), space.id)
      roles = Map.new(members, &{&1.name, &1.role})
      assert roles == %{"sam" => "lead", "dana" => "maintainer", "omar" => "member"}

      {:ok, _} = Spaces.ask_to_join(scope(c.mei), space.id)
      assert [%{member: %{name: "mei"}}] = Spaces.requests(scope(c.dana))
      assert [] = Spaces.requests(scope(c.omar))
      {:ok, _} = Spaces.let_in(scope(c.dana), space.id, c.mei.id)

      {:ok, _} = Spaces.give_role(scope(c.sam), space.id, c.dana.id, "member")
      assert {:error, :forbidden} = Spaces.remove(scope(c.dana), space.id, c.mei.id)
      assert {:ok, [event | _]} = Events.recent(scope(c.sam), space.id)

      assert %{kind: "role.changed", body: body} = event
      assert body == %{"member" => "dana", "old" => "Maintainer", "new" => "Member"}
    end

    test "isn't the lead's, isn't made up and fits a person or an agent", %{space: space} = c do
      coder = agent()
      {:ok, _} = Spaces.bring_in(scope(c.sam), space.id, coder.id)
      give = &Spaces.give_role(scope(c.sam), space.id, &1.id, &2)
      assert {:error, :forbidden} = give.(c.dana, "lead")
      assert {:error, :forbidden} = give.(c.sam, "member")
      assert {:error, :not_found} = give.(c.dana, "boss")
      assert {:error, :not_found} = give.(c.dana, nil)
      assert {:error, :not_found} = give.(coder, "maintainer")
      assert {:error, :not_found} = give.(c.dana, "agent")
      assert {:error, :not_found} = give.(c.mei, "maintainer")
    end

    test "never reaches further than that of who gives it or removes someone",
         %{space: space} = c do
      member = ~w(work post review call_meetings arrange_chats manage_roles manage_members)

      for {key, permissions} <- [{"helper", member}, {"skipper", ["skip_review" | member]}],
          do:
            Repo.insert!(%Role{
              space_id: space.id,
              key: key,
              name: key,
              permissions: permissions
            })

      {:ok, _} = Spaces.bring_in(scope(c.sam), space.id, c.mei.id)
      {:ok, _} = Spaces.give_role(scope(c.sam), space.id, c.omar.id, "helper")
      {:ok, _} = Spaces.give_role(scope(c.sam), space.id, c.mei.id, "skipper")
      give = &Spaces.give_role(scope(&1), space.id, &2.id, &3)

      # Not to others or to themselves, and not taking it from someone either.
      assert {:error, :forbidden} = give.(c.omar, c.dana, "skipper")
      assert {:error, :forbidden} = give.(c.omar, c.omar, "skipper")
      assert {:error, :forbidden} = give.(c.omar, c.mei, "helper")
      assert {:error, :forbidden} = Spaces.remove(scope(c.omar), space.id, c.mei.id)

      # The same for what a role allows.
      allow = &Spaces.allow_role(scope(c.omar), space.id, &1, &2, &3)
      assert {:error, :forbidden} = allow.("member", "skip_review", true)
      assert {:error, :forbidden} = allow.("skipper", "skip_review", false)
      assert {:error, :forbidden} = allow.("helper", "take_back", true)
      assert {:ok, _} = allow.("member", "manage_members", true)

      add = &Spaces.add_role(scope(c.omar), space.id, %{name: &1}, &2)
      assert {:error, :forbidden} = add.("Other", "skipper")
      assert {:ok, _} = add.("Other", "helper")

      for change <- [
            &Spaces.rename_role(&1, &2, "skipper", %{name: "X"}),
            &Spaces.delete_role(&1, &2, "skipper")
          ],
          do: assert({:error, :forbidden} = change.(scope(c.omar), space.id))

      assert {:ok, _} = give.(c.mei, c.omar, "skipper")
      assert {:ok, _} = give.(c.omar, c.mei, "helper")
      assert {:ok, _} = Spaces.remove(scope(c.omar), space.id, c.mei.id)
    end

    test "belongs to one space, and can be added, changed and deleted", %{space: space} = c do
      sam = scope(c.sam)
      other = space(c.sam, :open, [c.omar])
      {:ok, role} = Spaces.add_role(sam, space.id, %{name: " Tester "}, "member")
      assert %{name: "Tester", permissions: permissions} = role
      assert permissions == [:work, :post, :review, :call_meetings, :arrange_chats]
      assert {:error, %Ecto.Changeset{}} = Spaces.add_role(sam, space.id, %{name: "TESTER"})
      assert {:error, %Ecto.Changeset{}} = Spaces.add_role(sam, space.id, %{name: " "})
      assert {:error, :not_found} = Spaces.add_role(sam, space.id, %{name: "X"}, "boss")
      assert {:ok, %{permissions: []}} = Spaces.add_role(sam, other.id, %{name: "Tester"})
      assert {:error, :not_found} = Spaces.give_role(sam, other.id, c.omar.id, role.key)
      assert {:error, :not_found} = Spaces.rename_role(sam, other.id, role.key, %{name: "X"})

      {:ok, _} = Spaces.give_role(sam, space.id, c.omar.id, role.key)
      {:ok, _} = Spaces.allow_role(sam, space.id, role.key, "skip_review", true)
      assert {:ok, %{may: may}} = Spaces.get(scope(c.omar), space.id)
      assert :skip_review in may
      {:ok, _} = Spaces.allow_role(sam, space.id, role.key, "skip_review", false)
      assert {:ok, %{may: may}} = Spaces.get(scope(c.omar), space.id)
      refute :skip_review in may
      assert {:error, :not_found} = Spaces.allow_role(sam, space.id, role.key, "fly", true)

      {:ok, _} = Spaces.rename_role(sam, space.id, role.key, %{name: "Checker"})
      {:ok, roles} = Spaces.roles(sam, space.id)
      assert %{name: "Checker", held: 1} = Enum.find(roles, &(&1.key == role.key))
      assert {:error, :in_use} = Spaces.delete_role(sam, space.id, role.key)
      {:ok, _} = Spaces.give_role(sam, space.id, c.omar.id, "member")
      {:ok, _} = Spaces.delete_role(sam, space.id, role.key)
      {:ok, roles} = Spaces.roles(sam, space.id)
      refute Enum.any?(roles, &(&1.key == role.key))

      {:ok, events} = Events.recent(sam, space.id)
      kinds = for %{kind: "role." <> kind} <- events, do: kind

      assert Enum.reverse(kinds) ==
               ~w(changed added changed allowed denied renamed changed deleted)
    end

    test "that everyone starts with stays, and the lead's never changes", %{space: space} = c do
      sam = scope(c.sam)
      assert {:error, :forbidden} = Spaces.delete_role(sam, space.id, "member")
      assert {:error, :forbidden} = Spaces.delete_role(sam, space.id, "agent")
      assert {:error, :forbidden} = Spaces.delete_role(sam, space.id, "lead")
      assert {:error, :forbidden} = Spaces.rename_role(sam, space.id, "lead", %{name: "Boss"})
      assert {:error, :forbidden} = Spaces.allow_role(sam, space.id, "lead", "work", false)
      assert {:ok, _} = Spaces.rename_role(sam, space.id, "member", %{name: "Everyone"})
    end

    test "can be given and changed where reviews can't be skipped", %{space: space} = c do
      sam = scope(c.sam)
      {:ok, _} = Spaces.change_settings(sam, space.id, %{"skip_review" => "false"})
      assert {:ok, _} = Spaces.give_role(sam, space.id, c.omar.id, "maintainer")
      assert {:ok, _} = Spaces.allow_role(sam, space.id, "maintainer", "take_back", false)
      assert {:ok, %{may: may}} = Spaces.get(scope(c.omar), space.id)
      refute :skip_review in may
    end

    test "that loses a permission passes its work on", %{space: space} = c do
      [sam, omar] = [scope(c.sam), scope(c.omar)]
      # omar works on one issue and is asked to check another.
      working = taken(space, c.omar)
      checked = taken(space, c.sam)
      {:ok, checked} = Issues.result(sam, checked.id, checked.turn, :passed)
      {:ok, checked} = Issues.ask_someone(omar, checked.id, c.omar.id)
      assert checked.reviewer_id == c.omar.id

      {:ok, _} = Spaces.allow_role(sam, space.id, "member", "review", false)
      assert {:ok, %{issue: issue}} = Issues.get(sam, space.id, checked.number)
      assert issue.reviewer_id == c.dana.id
      assert {:ok, %{stage: %{type: :work}}} = Issues.get(sam, space.id, working.number)

      {:ok, _} = Spaces.allow_role(sam, space.id, "maintainer", "review", false)
      assert {:ok, %{issue: issue}} = Issues.get(sam, space.id, checked.number)
      assert %{reviewer_id: nil, waiting: :review} = issue

      {:ok, _} = Spaces.allow_role(sam, space.id, "member", "work", false)
      assert {:ok, %{stage: %{type: :wait}}} = Issues.get(sam, space.id, working.number)
      assert {:error, :forbidden} = Issues.claim(omar, working.id)

      # Checking doesn't take the permission to work.
      {:ok, _} = Spaces.allow_role(sam, space.id, "member", "review", true)
      assert {:ok, %{issue: issue}} = Issues.get(sam, space.id, checked.number)
      assert issue.reviewer_id == c.omar.id
      assert {:ok, %{finished_at: %{}}} = Issues.result(omar, issue.id, issue.turn, :passed)
    end

    test "of an agent is its own, and never allows what agents don't do", %{space: space} = c do
      sam = scope(c.sam)
      [coder, other] = [agent(), agent()]
      for a <- [coder, other], do: {:ok, _} = Spaces.bring_in(sam, space.id, a.id)
      rules = [:files, :commands, :speak_up, :delegate]
      may = fn agent -> elem(Spaces.get(scope(agent), space.id), 1).may -- rules end

      # What people may do changes nothing for agents.
      {:ok, _} = Spaces.allow_role(sam, space.id, "member", "work", false)
      assert may.(coder) == [:work, :post, :call_meetings]

      attrs = %{"name" => "Talker", "kind" => "agent"}
      {:ok, role} = Spaces.add_role(sam, space.id, attrs, "maintainer")
      assert role.permissions == Agentboard.Permissions.agent()
      {:ok, _} = Spaces.give_role(sam, space.id, coder.id, role.key)

      for p <- ~w(manage_members manage_roles change_workflow change_settings skip_review),
          do: assert({:error, :not_found} = Spaces.allow_role(sam, space.id, role.key, p, true))

      # What it was working on is Ready again when it can't work any more.
      %{id: id} = issue = taken(space, coder)
      {:ok, _} = Spaces.allow_role(sam, space.id, role.key, "work", false)
      assert may.(coder) == [:post, :call_meetings, :arrange_chats, :take_back]
      assert may.(other) == [:work, :post, :call_meetings]
      assert {:ok, %{stage: %{type: :wait}}} = Issues.get(sam, space.id, issue.number)
      assert {:error, :forbidden} = Issues.claim(scope(coder), id)
      assert {:ok, _} = Issues.claim(scope(other), id)

      # The other one keeps its work when something changes for someone else.
      {:ok, _} = Spaces.bring_in(sam, space.id, c.mei.id)
      assert {:ok, %{stage: %{type: :work}}} = Issues.get(sam, space.id, issue.number)

      # Whom it's for never changes.
      {:ok, _} =
        Spaces.rename_role(sam, space.id, role.key, %{"name" => "X", "kind" => "person"})

      {:ok, roles} = Spaces.roles(sam, space.id)
      assert %{kind: :agent, held: 1} = Enum.find(roles, &(&1.name == "X"))
      assert Enum.map(roles, & &1.name) == ~w(Member Maintainer Lead Agent X)
    end

    test "is gone after leading the space or leaving it", %{space: space} = c do
      {:ok, _} = Spaces.hand_over(scope(c.sam), space.id, c.dana.id)
      {:ok, _} = Spaces.hand_over(scope(c.dana), space.id, c.sam.id)
      assert {:error, :forbidden} = Spaces.bring_in(scope(c.dana), space.id, c.mei.id)

      {:ok, _} = Spaces.give_role(scope(c.sam), space.id, c.dana.id, "maintainer")
      {:ok, _} = Spaces.leave(scope(c.dana), space.id)
      {:ok, _} = Spaces.bring_in(scope(c.sam), space.id, c.dana.id)
      assert {:error, :forbidden} = Spaces.bring_in(scope(c.dana), space.id, c.mei.id)
    end
  end
end
