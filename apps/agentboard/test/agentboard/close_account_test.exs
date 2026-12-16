defmodule Agentboard.CloseAccountTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Accounts, Events, Members, Spaces}

  setup do
    %{owner: owner(), dana: person(name: "dana")}
  end

  defp close!(owner, member) do
    {:ok, {_, ended}} = Accounts.close(scope(owner), member.id)
    ended
  end

  test "ends everything that lets someone in", %{owner: owner, dana: dana} do
    {:ok, token} = Accounts.log_in("dana", password(), "192.0.2.1")
    old_scope = Accounts.scope_for_session(token)
    {:ok, link} = Accounts.make_link(scope(owner), dana.id)

    assert [old_scope.session_id] == close!(owner, dana)
    refute Accounts.scope_for_session(token)
    assert {:error, :wrong} = Accounts.log_in("dana", password(), "192.0.2.1")
    assert {:error, :not_found} = Accounts.use_link(link, "a brand new password")
    assert {:error, :not_found} = Accounts.make_link(scope(owner), dana.id)

    # A page that is still open gets nothing either.
    assert [] = Spaces.list(old_scope)
    assert {:error, :forbidden} = Spaces.create(old_scope, %{name: "X"})
  end

  test "can't be done to the owner, an agent or twice", %{owner: owner, dana: dana} do
    assert {:error, :forbidden} = Accounts.close(scope(owner), owner.id)
    assert {:error, :not_found} = Accounts.close(scope(owner), agent().id)
    close!(owner, dana)
    assert {:error, :not_found} = Accounts.close(scope(owner), dana.id)
  end

  test "hides the member, but keeps the name and what they did", %{owner: owner, dana: dana} do
    lead = person()
    space = space(lead, :open)
    {:ok, _} = Spaces.join(scope(dana), space.id)
    close!(owner, dana)

    refute Enum.any?(Members.list(scope(owner)), &(&1.id == dana.id))
    assert {:ok, [_]} = Spaces.members(scope(lead), space.id)
    assert {:error, :not_found} = Spaces.bring_in(scope(lead), space.id, dana.id)
    assert {:error, _} = Members.add_person(scope(owner), %{name: "dana"})

    assert {:ok,
            [
              %{kind: "member.account_closed"},
              %{kind: "member.joined", actor: %{name: "dana"}},
              _
            ]} =
             Events.recent(scope(lead), space.id)
  end

  test "ends a request to join", %{owner: owner, dana: dana} do
    lead = person()
    {:ok, _} = Spaces.ask_to_join(scope(dana), space(lead, :by_request).id)
    close!(owner, dana)
    assert [] = Spaces.requests(scope(lead))
  end

  test "gives a space to the person who was there longest", %{owner: owner, dana: dana} do
    [agent, first, second] = [agent(), person(name: "zoe"), person(name: "amy")]
    space = space(dana, :private, [agent, first, second])
    close!(owner, dana)
    assert {:ok, %{lead: %{name: "zoe"}}} = Spaces.get(scope(second), space.id)
    assert {:ok, [%{body: %{"new_lead" => "zoe"}} | _]} = Events.recent(scope(first), space.id)
  end

  test "gives the owner a space that nobody is left in, if it isn't private", context do
    %{owner: owner, dana: dana} = context
    agent = agent()
    open = space(dana, :open)
    closed = space(dana, :by_request)
    {:ok, _} = Spaces.ask_to_join(scope(owner), closed.id)
    private = space(dana, :private, [agent])
    close!(owner, dana)

    assert Enum.sort([open.id, closed.id]) ==
             Enum.sort(Enum.map(Spaces.mine(scope(owner)), & &1.id))

    assert [] = Spaces.requests(scope(owner))

    # The owner can't notice the private one, and no agent goes on in it unseen.
    assert {:error, :not_found} = Spaces.get(scope(owner), private.id)
    assert [] = Spaces.list(scope(agent))
  end
end
