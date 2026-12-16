defmodule Agentboard.ChatsTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Chats, Events, Spaces}
  alias Agentboard.Chats.Chat

  setup do
    [lead, member] = [person(), person()]
    %{lead: lead, member: member, space: space(lead, :open, [member])}
  end

  defp say(member, space, text),
    do: Chats.post(scope(member), chat(space).id, Ecto.UUID.generate(), text)

  defp chat(%Chat{} = chat), do: chat
  defp chat(space), do: general(space)
  defp texts(messages), do: Enum.map(messages, & &1.body["text"])

  test "people and agents talk in the same chat", %{lead: lead, member: member} do
    agent = agent()
    space = space(lead, :private, [member, agent])
    {:ok, _} = say(member, space, "  Hello\nthere ")
    {:ok, _} = say(agent, space, "Hi")

    assert {:ok, [one, two], false} = Chats.recent(scope(lead), general(space).id)
    assert {one.actor.id, one.body["text"]} == {member.id, "Hello\nthere"}
    assert {two.actor.id, two.body["text"]} == {agent.id, "Hi"}
  end

  test "the same id is there once, for each sender", %{lead: lead, member: member, space: space} do
    id = Ecto.UUID.generate()
    assert {:ok, _} = Chats.post(scope(lead), general(space).id, id, "Once")
    assert {:ok, _} = Chats.post(scope(lead), general(space).id, String.upcase(id), "Twice")
    # Nobody can stop someone else's message by using its id.
    assert {:ok, _} = Chats.post(scope(member), general(space).id, id, "Mine")

    assert {:ok, messages, false} = Chats.recent(scope(lead), general(space).id)
    assert texts(messages) == ["Once", "Mine"]
  end

  test "what can't be a message is refused", %{lead: lead, space: space} do
    long = String.duplicate("é", Chats.longest())
    assert {:ok, _} = say(lead, space, long)

    for text <- ["", " \n ", long <> "é", "a" <> <<0>>, <<255>>, nil, %{}],
        do: assert({:error, :invalid} = say(lead, space, text))

    for id <- ["1", nil, %{}],
        do: assert({:error, :invalid} = Chats.post(scope(lead), general(space).id, id, "Hello"))

    assert {:ok, [_], false} = Chats.recent(scope(lead), general(space).id)
  end

  test "reading in parts, by number", %{lead: lead, member: member, space: space} do
    for n <- 1..60, do: {:ok, _} = say(lead, space, "#{n}")
    reader = scope(member)

    assert {:ok, newest, true} = Chats.recent(reader, general(space).id)
    assert texts(newest) == Enum.map(11..60, &"#{&1}")

    first = hd(newest).number
    assert {:ok, earlier, false} = Chats.recent(reader, general(space).id, before: first)
    assert texts(earlier) == Enum.map(1..10, &"#{&1}")

    from = Enum.at(earlier, 4).number
    assert {:ok, again, true} = Chats.recent(reader, general(space).id, from: from)
    assert texts(again) == Enum.map(5..60, &"#{&1}")

    assert {:ok, missed, false} =
             Chats.since(reader, general(space).id, Enum.at(newest, -3).number)

    assert texts(missed) == ["59", "60"]
  end

  test "a message stays in its space, and out of the activity", %{lead: lead, space: space} do
    other = space(lead)
    :ok = Events.subscribe(scope(lead))
    :ok = Events.subscribe(scope(lead), space.id)
    {:ok, _} = say(lead, space, "Hello")

    assert_receive {:agentboard, {:event, _, number}}
    refute_received {:agentboard, :organisation_changed}
    assert {:ok, [], false} = Chats.recent(scope(lead), general(other).id)
    assert {:ok, events} = Events.recent(scope(lead), space.id)
    refute number in Enum.map(events, & &1.number)
  end

  describe "several chats" do
    test "a message stays in its chat", %{lead: lead, member: member, space: space} do
      assert {:ok, chat} =
               Chats.create(scope(member), space.id, %{name: " The   beta ", purpose: "x"})

      assert chat.name == "The beta"
      {:ok, _} = say(lead, chat, "Here")
      assert {:ok, [_], false} = Chats.recent(scope(lead), chat.id)
      assert {:ok, [], false} = Chats.recent(scope(lead), general(space).id)
      assert {:ok, [%{name: "General"}, %{name: "The beta"}]} = Chats.list(scope(lead), space.id)
    end

    test "names are used once in a space", %{lead: lead, space: space} do
      other = space(lead)
      assert {:ok, beta} = Chats.create(scope(lead), space.id, %{name: "Beta"})
      assert {:ok, _} = Chats.create(scope(lead), other.id, %{name: "Beta"})
      {:ok, _} = Chats.archive(scope(lead), beta.id)

      for name <- ["beta", "GENERAL", "", nil],
          do:
            assert(
              {:error, %Ecto.Changeset{}} = Chats.create(scope(lead), space.id, %{name: name})
            )

      assert {:error, %Ecto.Changeset{}} = Chats.change(scope(lead), beta.id, %{name: "general"})
    end

    test "General keeps its name and stays", %{lead: lead, space: space} do
      general = general(space)

      assert {:ok, chat} =
               Chats.change(scope(lead), general.id, %{name: "Other", purpose: "News"})

      assert {chat.name, chat.purpose} == {"General", "News"}
      assert {:error, :forbidden} = Chats.archive(scope(lead), general.id)
    end

    test "an archived chat can be read, and written in again later", %{lead: lead, space: space} do
      {:ok, chat} = Chats.create(scope(lead), space.id, %{name: "Beta"})
      {:ok, _} = say(lead, chat, "Before")
      {:ok, _} = Chats.archive(scope(lead), chat.id)
      assert {:error, :archived} = say(lead, chat, "During")
      assert {:ok, [_], false} = Chats.recent(scope(lead), chat.id)

      {:ok, _} = Chats.bring_back(scope(lead), chat.id)
      {:ok, _} = Chats.bring_back(scope(lead), chat.id)
      assert {:ok, _} = say(lead, chat, "After")

      {:ok, events} = Events.recent(scope(lead), space.id)

      assert ["chat.brought_back", "chat.archived", "chat.created" | _] =
               Enum.map(events, & &1.kind)
    end
  end

  describe "unread messages" do
    defp unread(member), do: Map.new(Chats.unread(scope(member)), &{&1.chat_id, &1.count})

    test "are counted for each chat, until they were read", %{
      lead: lead,
      member: member,
      space: space
    } do
      general = general(space)
      {:ok, beta} = Chats.create(scope(lead), space.id, %{name: "Beta"})
      for _ <- 1..3, do: say(lead, space, "Hello")
      {:ok, _} = say(lead, beta, "Hello")
      assert unread(member) == %{general.id => 3, beta.id => 1}
      assert unread(lead) == %{}

      {:ok, [first | _] = messages, _} = Chats.recent(scope(member), general.id)
      :ok = Events.subscribe(scope(member))
      :ok = Chats.seen(scope(member), general.id, first.number)
      assert_receive {:agentboard, :unread_changed}
      assert unread(member) == %{general.id => 2, beta.id => 1}

      :ok = Chats.seen(scope(member), general.id, List.last(messages).number)
      # It never goes back, and a number from the future is worth nothing.
      :ok = Chats.seen(scope(member), general.id, first.number)
      assert unread(member) == %{beta.id => 1}
      :ok = Chats.seen(scope(member), beta.id, 1_000_000)
      {:ok, _} = say(lead, beta, "More")
      assert unread(member) == %{beta.id => 1}

      {:ok, _} = Chats.archive(scope(lead), beta.id)
      assert unread(member) == %{}
    end

    test "don't include what was said before someone came in", %{lead: lead, space: space} do
      late = person()
      {:ok, _} = say(lead, space, "Before")
      {:ok, _} = Spaces.join(scope(late), space.id)
      assert unread(late) == %{}
      {:ok, _} = say(lead, space, "After")
      assert unread(late) == %{general(space).id => 1}

      {:ok, _} = Spaces.leave(scope(late), space.id)
      assert unread(late) == %{}
    end
  end

  describe "mentions" do
    defp mentions(member), do: Enum.map(Chats.mentions(scope(member)), & &1.message.body["text"])

    test "tell those who are in the space", %{lead: lead, space: space} do
      [dana, coder] = [person(name: "dana"), agent(name: "coder-1")]
      person(name: "mei")
      for m <- [dana, coder], do: {:ok, _} = Spaces.bring_in(scope(lead), space.id, m.id)

      text =
        "@Dana, ask @coder-1 or @mei. Not x@dana, @coder, @dana-x, @danas, @nobody, @#{lead.name}"

      assert {:ok, %{told: told, absent: ["mei"]}} = say(lead, space, text)
      assert Enum.map(told, & &1.name) == ["coder-1", "dana"]
      assert mentions(dana) == [text]
      assert mentions(lead) == []
      # An agent doesn't find out that someone exists.
      assert {:ok, %{told: [], absent: []}} = say(coder, space, "@mei?")
    end

    test "stay until that message was seen", %{lead: lead, space: space} do
      dana = person(name: "dana")
      {:ok, _} = Spaces.bring_in(scope(lead), space.id, dana.id)
      id = Ecto.UUID.generate()
      chat = general(space)
      for _ <- 1..2, do: {:ok, _} = Chats.post(scope(lead), chat.id, id, "One @dana")
      {:ok, _} = say(lead, space, "Two @dana")
      assert ["One @dana", "Two @dana"] = mentions(dana)

      [one, two] = Chats.mentions(scope(dana))
      :ok = Chats.seen(scope(dana), chat.id, two.message.number, [two.message.number])
      assert mentions(dana) == ["One @dana"]
      # Nobody else can do that for dana.
      :ok = Chats.seen(scope(lead), chat.id, 0, [one.message.number])
      assert mentions(dana) == ["One @dana"]

      {:ok, _} = Spaces.remove(scope(lead), space.id, dana.id)
      assert mentions(dana) == []
    end
  end
end
