defmodule Agentboard.AccessTest do
  @moduledoc """
  Tries every function that takes a scope as someone without access. A new
  function has to be added here, or the first test fails.
  """
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Accounts, Chats, Events, Members, Spaces}

  # These are for someone who isn't logged in yet, or hold no data.
  @without_scope [
    {Accounts, :log_in, 3},
    {Accounts, :scope_for_session, 1},
    {Accounts, :name_for_link, 1},
    {Accounts, :use_link, 2},
    {Accounts, :session_days, 0},
    {Accounts, :link_days, 0},
    {Chats, :longest, 0}
  ]

  # The id of the space's own chat, or the same wrong id when there is no such space.
  defp chat(space) do
    with {:ok, id} <- Ecto.UUID.cast(space.id),
         %{id: chat} <- Repo.get_by(Chats.Chat, space_id: id, name: "General") do
      chat
    else
      _ -> space.id
    end
  end

  # How to call each function that is about one space.
  defp in_space do
    %{
      {Chats, :list, 2} => &Chats.list(&1, &2.id),
      {Chats, :create, 3} => &Chats.create(&1, &2.id, %{name: "New"}),
      {Chats, :get, 2} => &Chats.get(&1, chat(&2)),
      {Chats, :change, 3} => &Chats.change(&1, chat(&2), %{purpose: "New"}),
      {Chats, :archive, 2} => &Chats.archive(&1, chat(&2)),
      {Chats, :bring_back, 2} => &Chats.bring_back(&1, chat(&2)),
      {Chats, :recent, 2} => &Chats.recent(&1, chat(&2)),
      {Chats, :recent, 3} => &Chats.recent(&1, chat(&2), before: 9),
      {Chats, :since, 3} => &Chats.since(&1, chat(&2), 0),
      {Chats, :post, 4} => &Chats.post(&1, chat(&2), Ecto.UUID.generate(), "Hello"),
      {Chats, :seen, 3} => &Chats.seen(&1, chat(&2), 1),
      {Chats, :seen, 4} => &Chats.seen(&1, chat(&2), 1, [1]),
      {Events, :subscribe, 2} => &Events.subscribe(&1, &2.id),
      {Events, :since, 3} => &Events.since(&1, &2.id, 0),
      {Events, :recent, 2} => &Events.recent(&1, &2.id),
      {Events, :recent, 3} => &Events.recent(&1, &2.id, by: :person),
      {Spaces, :get, 2} => &Spaces.get(&1, &2.id),
      {Spaces, :members, 2} => &Spaces.members(&1, &2.id),
      {Spaces, :settings, 2} => &Spaces.settings(&1, &2.id),
      {Spaces, :join, 2} => &Spaces.join(&1, &2.id),
      {Spaces, :ask_to_join, 2} => &Spaces.ask_to_join(&1, &2.id),
      {Spaces, :let_in, 3} => &Spaces.let_in(&1, &2.id, &2.lead_id),
      {Spaces, :bring_in, 3} => &Spaces.bring_in(&1, &2.id, &2.lead_id),
      {Spaces, :remove, 3} => &Spaces.remove(&1, &2.id, &2.lead_id),
      {Spaces, :leave, 2} => &Spaces.leave(&1, &2.id),
      {Spaces, :hand_over, 3} => &Spaces.hand_over(&1, &2.id, &2.lead_id),
      {Spaces, :change_settings, 3} => &Spaces.change_settings(&1, &2.id, %{access: :open})
    }
  end

  # And those about the organisation, with who has no access and what they get.
  defp in_organisation(member) do
    %{
      {Members, :add_person, 2} => &Members.add_person(&1, %{name: "new"}),
      {Members, :add_agent, 2} => &Members.add_agent(&1, %{name: "new"}),
      {Accounts, :make_link, 2} => &Accounts.make_link(&1, member.id),
      {Accounts, :close, 2} => &Accounts.close(&1, member.id),
      {Accounts, :change_password, 3} =>
        &Accounts.change_password(&1, password(), "another long password"),
      {Accounts, :log_out, 1} => &Accounts.log_out/1,
      {Spaces, :create, 2} => &Spaces.create(&1, %{name: "New"}),
      {Events, :subscribe, 1} => &Events.subscribe/1
    }
  end

  defp lists do
    %{
      {Chats, :unread, 1} => &Chats.unread/1,
      {Chats, :mentions, 1} => &Chats.mentions/1,
      {Members, :list, 1} => &Members.list/1,
      {Spaces, :list, 1} => &Spaces.list/1,
      {Spaces, :mine, 1} => &Spaces.mine/1,
      {Spaces, :requests, 1} => &Spaces.requests/1
    }
  end

  test "every public function is tried here" do
    public =
      for module <- [Accounts, Chats, Events, Members, Spaces],
          {name, arity} <- module.__info__(:functions),
          do: {module, name, arity}

    tried =
      Enum.concat([
        @without_scope,
        Map.keys(in_space()),
        Map.keys(in_organisation(%{id: nil})),
        Map.keys(lists())
      ])

    assert Enum.sort(public) == Enum.sort(tried)
  end

  test "without logging in there is nothing" do
    owner = owner()
    space = space(owner, :open)

    for {_, call} <- in_organisation(owner), do: assert({:error, :forbidden} = call.(nil))
    for {_, call} <- lists(), do: assert([] = call.(nil))

    for {_, call} <- in_space(), do: assert({:error, :forbidden} = call.(nil, space))
  end

  test "a private space looks the same as one that doesn't exist, also for the owner" do
    space = space(person(), :private)
    missing = %{space | id: Ecto.UUID.generate()}
    nonsense = %{space | id: "nonsense"}

    for outsider <- [person(), owner(), agent()], {_, call} <- in_space() do
      assert {:error, :not_found} = call.(scope(outsider), space)
      assert {:error, :not_found} = call.(scope(outsider), missing)
      assert {:error, :not_found} = call.(scope(outsider), nonsense)
    end

    assert [] =
             Repo.all(
               from sm in "space_members", where: sm.member_id != ^dump(space.lead_id), select: 1
             )
  end

  test "a space by request shows its name, and nothing else" do
    space = space(person(), :by_request)
    outsider = scope(person())

    assert [%{name: "A space", mine: false}] = Spaces.list(outsider)

    for {{_, name, _}, call} <- in_space(),
        name != :ask_to_join,
        do: assert({:error, :forbidden} = call.(outsider, space))
  end

  test "an open space can be read, but only its lead changes it" do
    space = space(person(), :open)
    outsider = scope(person())

    for {{_, name, _}, call} <- in_space(),
        name in [
          :let_in,
          :bring_in,
          :remove,
          :change_settings,
          :leave,
          :hand_over,
          :post,
          :seen,
          :create,
          :change,
          :archive,
          :bring_back
        ],
        do: assert({:error, :forbidden} = call.(outsider, space))

    assert {:ok, _} = Spaces.get(outsider, space.id)
    assert {:ok, [_]} = Events.recent(outsider, space.id)
    assert {:ok, [], false} = Chats.recent(outsider, chat(space))
  end

  test "an agent only knows its own spaces, and never changes who is in them" do
    agent = agent()
    space(person(), :open)
    space(person(), :by_request)
    space = space(person(), :open, [agent])

    assert [%{id: id}] = Spaces.list(scope(agent))
    assert id == space.id

    assert Enum.sort(Enum.map(Members.list(scope(agent)), & &1.id)) ==
             Enum.sort([agent.id, space.lead_id])

    assert {:ok, _} = Events.recent(scope(agent), space.id)

    for {{_, name, _}, call} <- in_space(),
        name in [
          :join,
          :ask_to_join,
          :let_in,
          :bring_in,
          :remove,
          :change_settings,
          :leave,
          :hand_over,
          :create,
          :change,
          :archive,
          :bring_back
        ],
        do: assert({:error, :forbidden} = call.(scope(agent), space))

    for {{_, name, _}, call} <- in_organisation(agent),
        name != :subscribe,
        do: assert({:error, :forbidden} = call.(scope(agent)))
  end

  test "only the owner adds members and makes links" do
    member = person()
    calls = in_organisation(member)

    for key <- [
          {Members, :add_person, 2},
          {Members, :add_agent, 2},
          {Accounts, :make_link, 2},
          {Accounts, :close, 2}
        ],
        do: assert({:error, :forbidden} = calls[key].(scope(member)))
  end

  test "lists don't give away a private space" do
    insider = person(name: "insider")
    space(insider, :private)
    outsider = scope(person())

    assert [] = Spaces.list(outsider)
    assert [] = Spaces.mine(outsider)
    assert [] = Spaces.requests(outsider)
    assert %{spaces: []} = Enum.find(Members.list(outsider), &(&1.name == "insider"))

    # Nor does another space that the insider is in.
    open = space(insider, :open)
    assert {:ok, [%{spaces: []}]} = Spaces.members(outsider, open.id)
    assert {:ok, [%{spaces: [_]}]} = Spaces.members(scope(insider), open.id)
  end

  test "access ends at once when someone is removed" do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    assert {:ok, _} = Spaces.get(scope(member), space.id)

    {:ok, _} = Spaces.remove(scope(lead), space.id, member.id)
    for {_, call} <- in_space(), do: assert({:error, :not_found} = call.(scope(member), space))
  end

  defp dump(id), do: Ecto.UUID.dump!(id)
end
