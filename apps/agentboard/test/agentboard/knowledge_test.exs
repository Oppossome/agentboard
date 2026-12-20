defmodule Agentboard.KnowledgeTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.Knowledge.{Entry, Gap}
  alias Agentboard.{Events, Inbox, Issues, Knowledge, Meaning}
  alias Agentboard.Meaning.Keeper

  setup do
    [lead, member, agent] = [person(), person(), agent()]
    %{lead: lead, member: member, agent: agent, space: space(lead, :open, [member, agent])}
  end

  defp write(space, member, title, text, more \\ %{}) do
    attrs = Map.merge(%{title: title, text: text}, more)
    {:ok, entry} = Knowledge.create(scope(member), space.id, attrs)
    entry
  end

  defp titles(entries), do: Enum.map(entries, & &1.title)

  defp off do
    Application.put_env(:agentboard, :fake_meaning_off, true)
    on_exit(fn -> Application.delete_env(:agentboard, :fake_meaning_off) end)
  end

  test "what a member writes waits for the lead, and the lead's own counts at once", c do
    entry = write(c.space, c.member, "Use ports above 5000", "Others are taken.")
    assert %{state: :proposed, decided_by_id: nil} = entry
    assert %{state: :accepted} = write(c.space, c.lead, "Deploy before noon", "Someone is there.")

    assert [%{id: id, space: %{}, by: %{}}] = Knowledge.waiting(scope(c.lead))
    assert id == entry.id
    assert [] = Knowledge.waiting(scope(c.member))

    {inbox, _} = Inbox.read(scope(c.lead))
    assert [%{kind: :entry, why: :rest}] = Inbox.items(inbox)

    assert {:error, :forbidden} = Knowledge.decide(scope(c.member), entry.id, 1, :accepted)
    assert {:ok, %{state: :accepted}} = Knowledge.decide(scope(c.lead), entry.id, 1, :accepted)
    assert [] = Knowledge.waiting(scope(c.lead))
  end

  test "nobody accepts words that they haven't seen", c do
    entry = write(c.space, c.member, "One", "Right")
    {:ok, entry} = Knowledge.edit(scope(c.member), entry.id, 1, %{text: "Wrong"})
    assert entry.edits == 2
    assert {:error, :changed} = Knowledge.decide(scope(c.lead), entry.id, 1, :accepted)
    {:ok, _} = Knowledge.decide(scope(c.lead), entry.id, 2, :accepted)

    # From now on the one who wrote it can't change it any more.
    assert {:error, :forbidden} = Knowledge.edit(scope(c.member), entry.id, 2, %{text: "Other"})
    assert {:ok, _} = Knowledge.edit(scope(c.lead), entry.id, 2, %{text: "Better"})
  end

  test "an entry can become outdated and count again, and a wrong step is refused", c do
    entry = write(c.space, c.member, "One", "Two")
    lead = scope(c.lead)
    assert {:error, :moved} = Knowledge.decide(lead, entry.id, 1, :outdated)
    {:ok, _} = Knowledge.decide(lead, entry.id, 1, :accepted)
    assert {:error, :moved} = Knowledge.decide(lead, entry.id, 1, :rejected)
    {:ok, _} = Knowledge.decide(lead, entry.id, 1, :outdated)
    assert {:ok, %{entries: [], old: [_]}} = Knowledge.list(lead, c.space.id)
    assert {:ok, %{words: []}} = Knowledge.search(lead, c.space.id, "one")
    assert {:ok, %{state: :accepted}} = Knowledge.decide(lead, entry.id, 1, :accepted)
  end

  test "agents only see what was accepted", c do
    entry = write(c.space, c.member, "Secret plans", "Nobody checked this")
    agent = scope(c.agent)
    assert {:ok, %{entries: [], old: []}} = Knowledge.list(agent, c.space.id)
    assert {:error, :not_found} = Knowledge.get(agent, entry.id)
    assert {:error, :not_found} = Knowledge.move(agent, entry.id, nil)
    assert {:ok, %{words: [], meaning: []}} = Knowledge.search(agent, c.space.id, "plans")
    {:ok, _} = Knowledge.decide(scope(c.lead), entry.id, 1, :accepted)
    assert {:ok, %{words: [_]}} = Knowledge.search(agent, c.space.id, "plans")
  end

  test "a search finds words, pieces, typing mistakes and what means the same", c do
    write(c.space, c.lead, "The suite breaks in parallel", "Give each run a database.")
    write(c.space, c.lead, "Wait after ERR_429_X", "GitHub is throttled.")
    learn()
    find = fn text -> elem(Knowledge.search(scope(c.member), c.space.id, text), 1) end

    assert %{words: ["The suite breaks in parallel"]} =
             find.("data suite") |> Map.update!(:words, &titles/1)

    assert ["Wait after ERR_429_X"] = titles(find.("rr_429").words)
    assert ["The suite breaks in parallel"] = titles(find.("paralel").words)

    # Not one of these words is in it.
    found = find.("failed simultaneously")
    assert {[], ["The suite breaks in parallel"]} = {titles(found.words), titles(found.meaning)}
    assert %{words: [], meaning: [], vector: vector} = find.("holiday calendar")
    assert vector
    assert %{words: [], meaning: []} = find.("  ")
    assert %{words: [], meaning: []} = find.("% _ ' & | :* \\ <0>")
  end

  test "without the model, a search still finds some of the words", c do
    write(c.space, c.lead, "The suite breaks in parallel", "Give each run a database.")
    off()
    assert {:done, []} = Keeper.work()

    assert {:ok, %{words: [_], meaning: [], vector: nil}} =
             Knowledge.search(scope(c.lead), c.space.id, "why does the suite stop working")
  end

  test "nothing is found in a space by someone who can't read it", c do
    private = space(c.lead, :private)
    write(private, c.lead, "Hidden words", "Here")
    learn()

    assert {:ok, %{words: [], meaning: []}} =
             Knowledge.search(scope(c.lead), c.space.id, "hidden")

    assert {:error, :not_found} = Knowledge.search(scope(c.member), private.id, "hidden")
  end

  test "a change is found by its new words, and not by the old ones", c do
    entry = write(c.space, c.lead, "Broken builds", "Nothing")
    learn()
    assert {:ok, %{meaning: [_]}} = Knowledge.search(scope(c.lead), c.space.id, "failed")
    {:ok, _} = Knowledge.edit(scope(c.lead), entry.id, 1, %{title: "Holiday calendar"})
    learn()
    assert {:ok, %{meaning: []}} = Knowledge.search(scope(c.lead), c.space.id, "failed")
  end

  test "vectors of another model are thrown away and made again", c do
    entry = write(c.space, c.lead, "Broken builds", "Nothing")
    learn()
    Repo.update_all("meanings", set: [model: "older"])
    assert {:more, [_]} = Keeper.work()
    assert ["fake"] = Repo.all(from m in "meanings", select: m.model)
    assert entry.id in Repo.all(Meaning.known())
  end

  test "a long text becomes several sections, each with its title" do
    text = Enum.map_join(1..5, "\n\n", fn n -> String.duplicate("word#{n} ", 100) end)
    sections = Meaning.sections("Title", text <> "\n\n" <> String.duplicate("x", 3_000))
    assert length(sections) > 3
    assert Enum.all?(sections, &(String.starts_with?(&1, "Title\n") and byte_size(&1) < 1_300))
    assert ["Title"] = Meaning.sections("Title", "  ")
  end

  test "an issue gets the few entries that fit, and those learned from it", c do
    write(c.space, c.lead, "Broken builds", "Failed builds need a clean folder")
    write(c.space, c.member, "Builds failed", "Not accepted yet")
    write(c.space, c.lead, "Holiday calendar", "On the wall")

    {:ok, issue} =
      Issues.create(scope(c.lead), c.space.id, %{title: "Builds crash", kind: "chore"})

    write(c.space, c.lead, "Learned", "From it", %{issue: issue.id})
    learn()

    assert {:ok, %{fits: fits, learned: [%{title: "Learned"}]}} =
             Knowledge.about_issue(scope(c.member), issue.id)

    assert titles(fits) == ["Broken builds"]

    # After the issue says something else, other entries fit.
    {:ok, _} = Issues.edit(scope(c.lead), issue.id, 0, %{title: "Holiday calendar"})
    learn()
    assert {:ok, %{fits: fits}} = Knowledge.about_issue(scope(c.member), issue.id)
    assert titles(fits) == ["Holiday calendar"]
  end

  test "an entry that says the same is pointed out", c do
    entry = write(c.space, c.lead, "Broken builds", "Clean the folder")
    learn()
    similar = fn title, text -> Knowledge.similar(scope(c.member), c.space.id, title, text) end
    assert {:ok, %{id: id}} = similar.("Failed builds", "Clean that folder")
    assert id == entry.id
    assert {:ok, nil} = similar.("Holiday", "Calendar")
    assert {:ok, nil} = Knowledge.similar(scope(c.lead), c.space.id, "Broken builds", "", id)
    off()
    assert {:ok, %{id: ^id}} = similar.("broken BUILDS", "Something")
  end

  test "folders are inside folders, and nothing is lost when one goes", c do
    s = scope(c.member)
    {:ok, top} = Knowledge.add_folder(s, c.space.id, " Engineering ")
    {:ok, inner} = Knowledge.add_folder(s, c.space.id, "Testing", top.id)
    {:ok, deep} = Knowledge.add_folder(s, c.space.id, "Browser", inner.id)
    assert deep.path == "Engineering/Testing/Browser"
    assert {:error, changeset} = Knowledge.add_folder(s, c.space.id, "testing", top.id)
    assert %{path: ["is already the name of a folder there"]} = errors_on(changeset)
    assert {:error, _} = Knowledge.add_folder(s, c.space.id, "a/b")
    assert {:error, _} = Knowledge.add_folder(s, c.space.id, " ")

    entry = write(c.space, c.lead, "One", "Two", %{folder: deep.id})
    {:ok, _} = Knowledge.rename_folder(s, top.id, "Code")
    assert {:ok, %{folder: %{path: "Code/Testing/Browser"}}} = Knowledge.get(s, entry.id)

    # There is a Browser at that place already, so both become one.
    {:ok, other} = Knowledge.add_folder(s, c.space.id, "browser", top.id)
    {:ok, _} = Knowledge.delete_folder(s, inner.id)
    assert {:ok, %{folder: %{id: id, path: "Code/browser"}}} = Knowledge.get(s, entry.id)
    assert id == other.id

    {:ok, _} = Knowledge.delete_folder(s, other.id)
    {:ok, _} = Knowledge.delete_folder(s, top.id)
    assert {:ok, %{folder: nil}} = Knowledge.get(s, entry.id)
    assert {:ok, %{folders: []}} = Knowledge.list(s, c.space.id)
  end

  test "nothing from another space can be put on an entry", c do
    other = space(c.lead, :private)
    {:ok, folder} = Knowledge.add_folder(scope(c.lead), other.id, "Theirs")
    issue = issue(other)
    attrs = %{title: "One", text: "Two"}

    for more <- [%{folder: folder.id}, %{issue: issue.id}, %{meeting: issue.id}, %{issue: "x"}] do
      assert {:error, %Ecto.Changeset{}} =
               Knowledge.create(scope(c.lead), c.space.id, Map.merge(attrs, more))
    end

    assert 0 = Repo.aggregate(Entry, :count)
  end

  test "writing the entry closes the gap, and someone can say it isn't needed", c do
    [one, two] =
      for q <- ["How?", "Why?"],
          do: Repo.insert!(%Gap{space_id: c.space.id, member_id: c.agent.id, question: q})

    write(c.space, c.member, "Like this", "So", %{gap: one.id})
    assert {:ok, %{gaps: [%{id: id}]}} = Knowledge.list(scope(c.lead), c.space.id)
    assert id == two.id
    assert {:ok, _} = Knowledge.close_gap(scope(c.member), two.id)
    assert {:ok, %{gaps: []}} = Knowledge.list(scope(c.lead), c.space.id)
  end

  test "each step is in the history of the space and of the issue", c do
    issue = issue(c.space)
    entry = write(c.space, c.member, "One", "Two", %{issue: issue.id})
    {:ok, _} = Knowledge.decide(scope(c.lead), entry.id, 1, :accepted)
    {:ok, events} = Events.about(scope(c.lead), c.space.id, issue.id)
    kinds = Enum.map(events, & &1.kind)
    assert "knowledge.proposed" in kinds and "knowledge.accepted" in kinds
  end

  test "another program gets a vector through the database" do
    id = Ecto.UUID.generate()
    row = %{id: Ecto.UUID.dump!(id), text: "broken", inserted_at: DateTime.utc_now()}
    Repo.insert_all("meaning_questions", [row])
    Meaning.answer(id)
    assert [vector] = Repo.all(from q in "meaning_questions", select: q.vector)
    assert vector == Meaning.of("broken")
  end

  test "another program goes on with words if nobody answers with a vector" do
    test = self()

    # Plays the server, whose model isn't ready.
    start_supervised!(
      {Task,
       fn ->
         Phoenix.PubSub.subscribe(Agentboard.PubSub, Meaning.topic())
         send(test, :there)

         receive do
           {:agentboard, {:question, id}} ->
             Phoenix.PubSub.broadcast(
               Agentboard.PubSub,
               "meaning:#{id}",
               {:agentboard, {:answered, id}}
             )
         end
       end}
    )

    assert_receive :there
    Application.put_env(:agentboard, :meaning, :elsewhere)
    on_exit(fn -> Application.put_env(:agentboard, :meaning, Agentboard.FakeMeaning) end)
    assert nil == Meaning.of("broken")
    assert [] = Repo.all(from q in "meaning_questions", select: q.text)
  end
end
