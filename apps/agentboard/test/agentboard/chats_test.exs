defmodule Agentboard.ChatsTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Chats, Events, Issues, Spaces}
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

    assert_receive {:agentboard, {:message, _, number}}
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

    test "are all that is read again after a message", %{lead: lead, member: member, space: space} do
      :ok = Events.subscribe(scope(member))
      {:ok, _} = say(lead, space, "Hello")
      assert_receive {:agentboard, :messages_changed}
      refute_received {:agentboard, :unread_changed}

      # An issue can put something else in the inbox.
      {:ok, _} = Issues.create(scope(lead), space.id, %{title: "Shop", kind: "chore"})
      assert_receive {:agentboard, :unread_changed}
      refute_received {:agentboard, :messages_changed}
    end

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
      assert_receive {:agentboard, :messages_changed}
      refute_received {:agentboard, :unread_changed}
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

  describe "replies in threads" do
    defp reply(member, chat, text, reply_to),
      do: Chats.post(scope(member), chat.id, Ecto.UUID.generate(), text, reply_to)

    test "a reply names the top message, and a reply to a reply the same one", %{
      lead: lead,
      member: member,
      space: space
    } do
      chat = general(space)
      {:ok, _} = say(lead, space, "One")
      {:ok, [one], false} = Chats.recent(scope(lead), chat.id)
      refute Map.has_key?(one.body, "reply_to")

      assert {:ok, _} = reply(member, chat, "Two", one.number)
      assert {:ok, %{top: top, replies: [two]}} = Chats.thread(scope(member), chat.id, one.number)
      assert top.number == one.number
      assert two.body["reply_to"] == one.number

      assert {:ok, _} = reply(lead, chat, "Three", two.number)

      assert {:ok, %{top: top, replies: replies}} =
               Chats.thread(scope(member), chat.id, one.number)

      assert {top.number, top.replies, top.last_reply_at} ==
               {one.number, 2, List.last(replies).at}

      assert texts(replies) == ["Two", "Three"]
      assert Enum.map(replies, & &1.body["reply_to"]) == [one.number, one.number]
      assert Enum.map(replies, & &1.actor.id) == [member.id, lead.id]
    end

    test "a number that isn't a message of this chat is refused", %{lead: lead, space: space} do
      chat = general(space)
      {:ok, _} = say(lead, space, "One")
      {:ok, [one], false} = Chats.recent(scope(lead), chat.id)

      {:ok, beta} = Chats.create(scope(lead), space.id, %{name: "Beta"})
      {:ok, _} = say(lead, beta, "Elsewhere")
      {:ok, [elsewhere], false} = Chats.recent(scope(lead), beta.id)

      other = space(lead)
      for text <- ["Other space", "Another", "A third"], do: {:ok, _} = say(lead, other, text)
      {:ok, [_, _, other_space], false} = Chats.recent(scope(lead), general(other).id)

      for number <- [elsewhere.number, other_space.number, 1_000_000, 0, "1", %{}],
          do: assert({:error, :not_found} = reply(lead, chat, "No", number))

      assert {:ok, [one], false} = Chats.recent(scope(lead), chat.id)
    end

    test "recent and since leave replies out, and say how many there are", %{
      lead: lead,
      member: member,
      space: space
    } do
      chat = general(space)
      {:ok, _} = say(lead, space, "One")
      {:ok, [one], false} = Chats.recent(scope(lead), chat.id)
      {:ok, _} = reply(member, chat, "Two", one.number)
      {:ok, _} = reply(lead, chat, "Three", one.number)
      {:ok, _} = say(member, space, "Four")

      {:ok, newest, false} = Chats.recent(scope(member), chat.id)
      {:ok, missed, false} = Chats.since(scope(member), chat.id, 0)
      assert {:ok, %{replies: [_, three]}} = Chats.thread(scope(member), chat.id, one.number)

      for [first, last] <- [newest, missed] do
        assert texts([first, last]) == ["One", "Four"]
        assert first.number == one.number
        assert {first.replies, last.replies} == {2, 0}
        assert {first.last_reply_at, last.last_reply_at} == {three.at, nil}
      end
    end

    test "several threads are found by their top message or by a reply in them", %{
      lead: lead,
      member: member,
      space: space
    } do
      chat = general(space)
      {:ok, _} = say(lead, space, "One")
      {:ok, _} = say(lead, space, "Two")
      {:ok, [one, two], false} = Chats.recent(scope(lead), chat.id)
      {:ok, _} = reply(member, chat, "One, a", one.number)
      {:ok, _} = reply(lead, chat, "One, b", one.number)
      {:ok, _} = reply(member, chat, "Two, a", two.number)
      {:ok, %{replies: [two_reply]}} = Chats.thread(scope(lead), chat.id, two.number)

      assert {:ok, threads} =
               Chats.threads(scope(lead), chat.id, [
                 one.number,
                 one.number,
                 two_reply.number,
                 1_000_000,
                 nil
               ])

      assert Enum.sort(Map.keys(threads)) == [one.number, two.number]
      assert texts(threads[one.number].replies) == ["One, a", "One, b"]
      assert threads[one.number].top.number == one.number
      assert threads[one.number].top.replies == 2

      assert threads[one.number].top.last_reply_at ==
               List.last(threads[one.number].replies).at

      assert threads[two.number].top.number == two.number
      assert threads[two.number].top.replies == 1
      assert texts(threads[two.number].replies) == ["Two, a"]
      assert hd(threads[two.number].replies).number == two_reply.number
    end

    test "a thread is found by its top message or by a reply in it, and nothing else", %{
      lead: lead,
      space: space
    } do
      chat = general(space)
      {:ok, _} = say(lead, space, "One")
      {:ok, [one], false} = Chats.recent(scope(lead), chat.id)
      {:ok, _} = reply(lead, chat, "Two", one.number)
      {:ok, %{replies: [two]}} = Chats.thread(scope(lead), chat.id, one.number)

      assert {:ok, %{top: top}} = Chats.thread(scope(lead), chat.id, two.number)
      assert top.number == one.number

      for number <- [0, 1_000_000, "1", nil],
          do: assert({:error, :not_found} = Chats.thread(scope(lead), chat.id, number))

      {:ok, beta} = Chats.create(scope(lead), space.id, %{name: "Beta"})
      assert {:error, :not_found} = Chats.thread(scope(lead), beta.id, one.number)
    end

    test "a thread is for those who can read the chat", %{lead: lead} do
      closed = space(lead, :private)
      chat = general(closed)
      {:ok, _} = say(lead, closed, "One")
      {:ok, [one], false} = Chats.recent(scope(lead), chat.id)
      {:ok, _} = reply(lead, chat, "Two", one.number)

      stranger = person()
      assert {:error, :not_found} = Chats.thread(scope(stranger), chat.id, one.number)
      assert {:error, :forbidden} = Chats.thread(nil, chat.id, one.number)
      assert {:ok, %{replies: [_]}} = Chats.thread(scope(lead), chat.id, one.number)
    end

    test "replies don't count as unread in the chat", %{
      lead: lead,
      member: member,
      space: space
    } do
      chat = general(space)
      {:ok, _} = say(lead, space, "One")
      {:ok, [one], false} = Chats.recent(scope(member), chat.id)
      :ok = Chats.seen(scope(member), chat.id, one.number)

      {:ok, _} = reply(lead, chat, "Two", one.number)
      assert Chats.unread(scope(member)) == []

      # A top message after that is one new message, not two.
      {:ok, _} = say(lead, space, "Three")
      assert [%{chat_id: id, count: 1}] = Chats.unread(scope(member))
      assert id == chat.id
    end

    test "the replies after a number, oldest first, for a page that follows them", %{
      lead: lead,
      member: member,
      space: space
    } do
      chat = general(space)
      {:ok, _} = say(lead, space, "One")
      {:ok, [one], false} = Chats.recent(scope(lead), chat.id)
      {:ok, _} = reply(member, chat, "Two", one.number)
      {:ok, _} = reply(lead, chat, "Three", one.number)
      {:ok, _} = say(member, space, "Four")
      {:ok, _} = reply(member, chat, "Five", one.number)

      assert {:ok, [two, three, five], false} =
               Chats.replies_since(scope(lead), chat.id, one.number)

      assert texts([two, three, five]) == ["Two", "Three", "Five"]

      assert Enum.map([two, three, five], & &1.body["reply_to"]) ==
               [one.number, one.number, one.number]

      # "Four" is a top message, and is no reply.
      assert {:ok, [five], false} = Chats.replies_since(scope(lead), chat.id, three.number)
      assert texts([five]) == ["Five"]
      assert {:ok, [], false} = Chats.replies_since(scope(lead), chat.id, five.number)

      # Only in the chat asked about, and only for those who can read it.
      {:ok, beta} = Chats.create(scope(lead), space.id, %{name: "Beta"})
      assert {:ok, [], false} = Chats.replies_since(scope(lead), beta.id, 0)

      closed = space(lead, :private)
      assert {:ok, [], false} = Chats.replies_since(scope(lead), general(closed).id, 0)
      assert {:error, :not_found} = Chats.replies_since(scope(person()), general(closed).id, 0)
      assert {:error, :forbidden} = Chats.replies_since(nil, chat.id, 0)
    end

    test "a mention in a reply reaches the inbox with its thread", %{
      lead: lead,
      space: space
    } do
      dana = person(name: "dana")
      {:ok, _} = Spaces.bring_in(scope(lead), space.id, dana.id)
      chat = general(space)

      {:ok, _} = say(lead, space, "One")
      {:ok, [one], false} = Chats.recent(scope(lead), chat.id)
      assert {:ok, %{told: [told]}} = reply(lead, chat, "@dana, what?", one.number)
      assert told.id == dana.id

      assert [%{message: message, chat: %{id: id}}] = Chats.mentions(scope(dana))

      assert {id, message.body["text"], message.body["reply_to"]} ==
               {chat.id, "@dana, what?", one.number}

      assert {:ok, %{replies: [reply]}} = Chats.thread(scope(dana), chat.id, one.number)
      assert reply.number == message.number
      :ok = Chats.seen(scope(dana), chat.id, reply.number, [reply.number])
      assert [] = Chats.mentions(scope(dana))
    end
  end
end
