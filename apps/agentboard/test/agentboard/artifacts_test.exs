defmodule Agentboard.ArtifactsTest do
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.Artifacts.Files
  alias Agentboard.{Artifacts, Chats, Desk, Events, Knowledge, Spaces}

  setup do
    owner = owner(name: "sam")
    agent = agent(name: "ada", model: "a/model")
    space = space(owner, :open, [agent])
    issue = issue(space)
    {_, run} = Desk.next(runner: "r", projects: [space.prefix], sandbox: true)
    %{owner: owner, sam: scope(owner), agent: agent, space: space, issue: issue, run: run}
  end

  @page %{"index.html" => "<h1>One</h1>", "app.js" => "1"}

  defp publish(c, files \\ @page),
    do: Desk.publish(c.run, %{title: "Report", about: "Numbers"}, files)

  # Not with `Issues.edit/4`, because the agent would start again.
  defp call(issue, title) do
    issue |> Ecto.Changeset.change(title: title) |> Repo.update!()
    Agentboard.Meaning.forget(issue.id)
  end

  test "an agent publishes a page for its issue, and everyone in the space can open it", c do
    assert {:ok, %{version: 1, id: id}} = publish(c)
    assert {:ok, [%{id: ^id, member: %{name: "ada"}}]} = Artifacts.of_issue(c.sam, c.issue.id)
    assert {:ok, [%{id: ^id}]} = Artifacts.list(scope(person()), c.space.id)
    assert {:ok, file} = Artifacts.file(c.sam, id, 1, "index.html")
    assert %{content: "<h1>One</h1>", type: "text/html; charset=utf-8", scripts: true} = file
    assert {:error, :not_found} = Artifacts.file(c.sam, id, 1, "other.html")
    assert {:error, :not_found} = Artifacts.file(c.sam, id, 2, "index.html")

    {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{"scripts" => "false"})
    assert {:ok, %{scripts: false}} = Artifacts.file(c.sam, id, 1, "index.html")
    {:ok, events} = Events.about(c.sam, c.space.id, c.issue.id)
    assert "artifact.published" in Enum.map(events, & &1.kind)
  end

  test "a change keeps the other files, and the older version stays", c do
    {:ok, %{id: id}} = publish(c)
    change = &Desk.change_artifact(c.run, id, &1, %{}, &2, &3, "Larger")
    assert {:ok, %{version: 2}} = change.(1, %{"index.html" => "<h1>Two</h1>"}, [])
    assert {:ok, %{content: "1"}} = Artifacts.file(c.sam, id, 2, "app.js")
    assert {:ok, %{content: "<h1>One</h1>"}} = Artifacts.file(c.sam, id, 1, "index.html")
    # What didn't change is there once.
    assert 3 = Repo.one(from b in "blobs", select: count())

    assert {:error, {:newer, 2}} = change.(1, %{}, [])
    assert {:ok, %{version: 3}} = change.(2, %{}, ["app.js"])
    assert {:error, :not_found} = Artifacts.file(c.sam, id, 3, "app.js")
    assert {:error, "There has to be" <> _} = change.(3, %{}, ["index.html"])
    assert {:ok, %{versions: [%{note: "Larger"}, _, %{note: ""}]}} = Artifacts.get(c.sam, id)
  end

  test "only its own agent changes it, and others can read it", c do
    {:ok, %{id: id}} = publish(c)
    other = agent(name: "bob", model: "a/model")
    {:ok, _} = Spaces.bring_in(c.sam, c.space.id, other.id)
    issue(c.space)
    {_, bob} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    assert bob.member.id == other.id
    assert {:error, :not_yours} = Desk.change_artifact(bob, id, 1, %{}, %{}, [], "")
    assert {:ok, [%{yours: false, by: "ada"}]} = Desk.artifacts(bob)
    assert {:ok, %{content: "<h1>One</h1>", files: [_, _]}} = Desk.read_artifact(bob, id, nil)

    {:ok, _} = Artifacts.remove(c.sam, id)
    assert {:ok, []} = Desk.artifacts(bob)
    assert {:error, :not_found} = Desk.read_artifact(bob, id, nil)
    assert {:error, :not_found} = Desk.change_artifact(c.run, id, 1, %{}, %{}, [], "")
  end

  test "an agent can't reach an artifact of another of its spaces", c do
    {:ok, %{id: id}} = publish(c)
    other = space(c.owner, :open, [c.agent])
    Repo.update_all(Agentboard.Artifacts.Artifact, set: [space_id: other.id])
    assert {:error, :not_found} = Desk.read_artifact(c.run, id, nil)
    assert {:error, :not_found} = Desk.change_artifact(c.run, id, 1, %{}, %{}, [], "")
  end

  test "someone who keeps order removes it, brings it back and goes back", c do
    {:ok, %{id: id}} = publish(c)
    {:ok, _} = Desk.change_artifact(c.run, id, 1, %{}, %{"index.html" => "Two"}, [], "")
    member = person()
    {:ok, _} = Spaces.bring_in(c.sam, c.space.id, member.id)

    for fun <- [&Artifacts.remove/2, &Artifacts.bring_back/2],
        do: assert({:error, :forbidden} = fun.(scope(member), id))

    assert {:error, :changed} = Artifacts.go_back(c.sam, id, 1, 1)
    assert {:error, :not_found} = Artifacts.go_back(c.sam, id, 9, 2)
    assert {:ok, %{version: 3}} = Artifacts.go_back(c.sam, id, 1, 2)
    assert {:ok, %{content: "<h1>One</h1>"}} = Artifacts.file(c.sam, id, 3, "index.html")

    assert {:ok, _} = Artifacts.remove(c.sam, id)
    assert {:error, :not_found} = Artifacts.file(c.sam, id, 1, "index.html")
    assert {:ok, []} = Artifacts.list(c.sam, c.space.id)
    assert {:ok, [%{id: ^id}]} = Artifacts.removed(c.sam, c.space.id)
    assert {:ok, _} = Artifacts.bring_back(c.sam, id)
    assert {:ok, _} = Artifacts.file(c.sam, id, 1, "index.html")
  end

  test "files that can't be right are refused, with words that say why", c do
    for {files, why} <- [
          {%{"a.html" => ""}, "There has to be"},
          {Map.put(@page, "../x.js", ""), "This name doesn't work"},
          {Map.put(@page, "/etc/x.js", ""), "This name doesn't work"},
          {Map.put(@page, ".hidden.js", ""), "This name doesn't work"},
          {Map.put(@page, "a\nb.js", ""), "This name doesn't work"},
          {Map.put(@page, "run.exe", ""), "Files of this type"},
          {Map.put(@page, "page.js", <<255>>), "This isn't text"},
          {Map.put(@page, "a.png", :binary.copy("x", 5_000_001)), "That is more than 5 MB"},
          {Map.merge(@page, Map.new(1..100, &{"#{&1}.js", ""})), "Those are more than 100"}
        ] do
      assert {:error, text} = publish(c, files)
      assert text =~ why
    end

    assert {:ok, _} = publish(c, Map.put(@page, "img/größe 1.png", <<255, 0>>))
  end

  test "a space has room for so much, and removing makes room", c do
    Application.put_env(:agentboard, :artifact_room, 30)
    on_exit(fn -> Application.delete_env(:agentboard, :artifact_room) end)
    {:ok, %{id: id}} = publish(c)
    # The same files need no more room.
    assert {:ok, %{id: second}} = publish(c)
    more = %{"index.html" => "A page that is too much"}
    assert {:error, :full} = publish(c, more)
    for id <- [id, second], do: {:ok, _} = Artifacts.remove(c.sam, id)
    assert {:ok, _} = publish(c, more)
    assert {:error, :full} = Artifacts.bring_back(c.sam, id)
  end

  test "keys don't get into an artifact", c do
    key = "sk-or-v1-" <> String.duplicate("a1", 32)
    {:ok, %{id: id}} = publish(c, %{"index.html" => "It's #{key}"})
    refute Files.content(id, 1, "index.html") =~ key
  end

  test "what an agent makes in a chat is found in that chat", c do
    {:ok, _} =
      Chats.post(c.sam, general(c.space).id, Ecto.UUID.generate(), "@ada show me")

    {_, answer} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    assert {:ok, %{issue_id: nil}} = Desk.publish(answer, %{title: "Chart", about: ""}, @page)
    assert {:ok, [made]} = Artifacts.in_chat(c.sam, general(c.space).id)
    {:ok, [message], _} = Chats.recent(c.sam, general(c.space).id)
    assert made.message_number == message.number
  end

  describe "knowledge for agents" do
    test "a run gets what fits, and people see that it was used", c do
      {:ok, entry} =
        Knowledge.create(c.sam, c.space.id, %{title: "Work", text: "Work needs a break"})

      call(c.issue, "Work without break")
      learn()
      assert {:ok, brief} = Desk.brief(c.run)
      assert [%{title: "Work", text: "Work needs a break", folder: nil}] = brief.knowledge
      assert {:ok, [_]} = Desk.look_up(c.run, "break")
      assert {:ok, %{used: 1}} = Knowledge.get(c.sam, entry.id)
    end

    test "what nobody wrote down is counted once for all that mean the same", c do
      for q <- ["why builds fail", "builds crash", "holiday calendar"] do
        assert {:ok, []} = Desk.look_up(c.run, q)
        learn()
      end

      assert {:ok, %{gaps: [%{times: 2, member: %{name: "ada"}}, %{times: 1}]}} =
               Knowledge.list(c.sam, c.space.id)
    end

    test "what an agent writes is only proposed, and it hears of one like it", c do
      propose = &Desk.propose_entry(c.run, %{title: &1, text: "Clean it", folder: "tests"}, &2)
      {:ok, _} = Knowledge.add_folder(c.sam, c.space.id, "Tests")
      assert {:ok, entry} = propose.("Broken builds", false)
      assert %{state: :proposed, folder: %{path: "Tests"}, issue: %{id: id}} = entry
      assert id == c.issue.id
      assert {:error, {:alike, "Broken builds"}} = propose.("broken builds", false)
      assert {:ok, _} = propose.("broken builds", true)
      # It can't rely on its own words either.
      assert {:ok, []} = Desk.look_up(c.run, "builds")
    end

    test "an issue that is open already is pointed out", c do
      call(c.issue, "Broken login button")
      learn()

      parts = [
        %{"title" => "Failed login button", "text" => ""},
        %{"title" => "Other", "text" => "Thing"}
      ]

      assert [{"Failed login button", %{title: "Broken login button"}}] =
               Desk.like_open(c.run, parts)
    end
  end
end
