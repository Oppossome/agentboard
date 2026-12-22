defmodule AgentboardRunner.RoundTest do
  @moduledoc """
  Work that goes from one agent to another and into the project. The models follow a
  script, and everything else is real.
  """
  use Agentboard.DataCase
  import Agentboard.Fixtures
  import AgentboardRunner.FakeModel, only: [uses: 1, results: 1]
  alias Agentboard.{AgentRoles, Desk, Issues, Questions, Runs, Spaces, Workflows}
  alias AgentboardRunner.{FakeModel, Project, Sandbox, Worker}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    owner = owner(name: "sam")
    ada = agent(name: "ada", model: "a/model")
    rex = agent(name: "rex", model: "a/model", job: "Reviewer")
    space = space(owner, :open, [ada, rex])
    home = Path.join(dir, "home")
    {:ok, box} = Sandbox.new(home: home)

    from = Path.join(dir, "shop")
    File.mkdir_p!(from)
    File.write!(Path.join(from, "add.sh"), "echo $(($1 - $2))\n")
    File.write!(Path.join(from, "test.sh"), ~S{[ "$(sh add.sh 2 3)" = 5 ] && echo passed} <> "\n")
    own(from, ~w(init -q -b main))
    save(from, "Start")
    :ok = Project.add(home, space.prefix, from)

    %{sam: scope(owner), ada: ada, rex: rex, space: space, home: home, box: box, from: from}
  end

  defp own(dir, args) do
    who = ~w(-c user.name=Sam -c user.email=sam@example.invalid)
    {_, 0} = System.cmd("git", who ++ args, cd: dir, stderr_to_stdout: true)
  end

  defp save(dir, message), do: own(dir, ~w(add -A)) && own(dir, ["commit", "-q", "-m", message])

  defp script(answers) do
    if Process.whereis(FakeModel),
      do: FakeModel.more(answers),
      else: start_supervised!({FakeModel, answers})
  end

  # Does the next thing that there is to do, and says what it was.
  defp step(c) do
    :ok = Desk.seen("r", [c.space.prefix], true)
    {run, scope} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    Worker.run(run, scope, c.home, c.box)
    run = Repo.reload!(run)
    assert run.state == :finished
    # Nothing of a review stays.
    assert Project.reviews(c.home) == []
    {run.kind, run.member_id}
  end

  defp git(c, args) do
    dir = Path.join([c.home, "projects", c.space.prefix <> ".git"])
    {output, 0} = System.cmd("git", args, cd: dir)
    String.trim(output)
  end

  defp now(c, number \\ 1) do
    {:ok, %{issue: issue}} = Issues.get(c.sam, c.space.id, number)
    issue
  end

  defp use_workflow(c, name) do
    {:ok, %{version: version}} = Workflows.get(c.sam, c.space.id)
    {:ok, _} = Workflows.use_ready_made(c.sam, c.space.id, version, name)
  end

  defp write(path, text), do: {"write_file", %{path: path, text: text}}
  defp hand_in, do: {"hand_in", %{summary: "Done"}}

  test "a whole round works without help", c do
    %{ada: %{id: ada}, rex: %{id: rex}} = c
    {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{tests: "sh test.sh"})
    {:ok, _} = Issues.create(c.sam, c.space.id, %{title: "Add right", kind: "feature"})
    start = git(c, ~w(rev-parse main))

    script([
      # The first try doesn't pass the tests, so nobody has to look at it.
      uses([write("add.sh", "echo $(($1 * $2))\n"), hand_in()]),
      fn request ->
        assert List.last(request["messages"])["content"] =~ "The tests failed"
        uses([write("add.sh", "echo $(($1 + $2)) # x\n"), write("notes", "x"), hand_in()])
      end,
      fn request ->
        [system, user] = request["messages"]
        assert system["content"] =~ "You are rex"
        assert user["content"] =~ "Add right"
        names = Enum.map(request["tools"], & &1["function"]["name"])

        assert ~w(list_files read_file search run search_knowledge propose_knowledge remember
                 correct_note list_artifacts read_artifact show_changes approve send_back pass_on) ==
                 names

        uses([
          {"show_changes", %{}},
          {"write_file", %{path: "add.sh", text: "x"}},
          {"run", %{command: "sh test.sh; echo x > mine"}},
          {"send_back", %{problems: []}}
        ])
      end,
      fn request ->
        assert [changes, "You aren't allowed" <> _, "passed\n", refused] = results(request)
        assert changes =~ "2 files changed"
        assert changes =~ "+echo $(($1 + $2)) # x"
        assert refused =~ "list what is wrong"
        uses({"send_back", %{problems: ["Remove notes", "Remove the comment"]}})
      end,
      fn request ->
        content = List.last(request["messages"])["content"]
        assert content =~ "Remove the comment"
        # What the reviewer did to its copy isn't here.
        uses([
          {"run", %{command: "rm notes; ls"}},
          write("add.sh", "echo $(($1 + $2))\n"),
          hand_in()
        ])
      end,
      fn request ->
        assert List.last(request["messages"])["content"] =~ "Remove notes"
        uses({"approve", %{summary: "Both are fixed, and the tests pass"}})
      end
    ])

    assert step(c) == {:work, ada}
    assert step(c) == {:tests, nil}
    assert step(c) == {:work, ada}
    assert step(c) == {:tests, nil}
    assert step(c) == {:review, rex}
    assert step(c) == {:work, ada}
    assert step(c) == {:tests, nil}
    assert step(c) == {:review, rex}
    # Nobody but agentboard itself has changed the main branch, and only now.
    assert git(c, ~w(rev-parse main)) == start
    assert step(c) == {:merge, nil}

    assert %{stage: "done", changes: changes, results: results} = now(c)
    assert List.last(changes).merged == git(c, ~w(rev-parse main))
    # Handed in three times, and one commit on the main branch.
    assert git(c, ["rev-list", "--count", start <> "..main"]) == "1"
    assert git(c, ~w(show main:add.sh)) == "echo $(($1 + $2))"
    assert git(c, ~w(ls-tree --name-only main)) == "add.sh\ntest.sh"

    assert Enum.map(results, &{&1.version, &1.how, &1.passed}) ==
             [
               {1, :tests, false},
               {2, :tests, true},
               {2, :review, false},
               {3, :tests, true},
               {3, :review, true}
             ]

    assert Enum.map(results, & &1.commit) |> List.last() == List.last(changes).commit
    refute File.exists?(Path.join(c.from, "notes"))
    # It's in someone's own folder at once.
    assert File.read!(Path.join(c.from, "add.sh")) == "echo $(($1 + $2))\n"
  end

  describe "two at the same time" do
    setup c do
      use_workflow(c, "No review")
      bob = agent(name: "bob", model: "a/model")
      {:ok, _} = bring_in(c.space, bob)
      for _ <- 1..2, do: issue(c.space)
      :ok
    end

    # Both start from the same project, and the first one is finished before the second.
    defp both(c, first, second) do
      opts = [runner: "r", projects: [c.space.prefix], sandbox: true]
      :ok = Desk.seen("r", [c.space.prefix], true)
      [{one, one_scope}, {two, two_scope}] = [Desk.next(opts), Desk.next(opts)]
      {:ok, _} = Project.copy(c.home, c.space.prefix, two.issue_id)
      script([uses([first, hand_in()])])
      Worker.run(one, one_scope, c.home, c.box)
      assert {:merge, nil} = step(c)
      script([uses([second, hand_in()])])
      Worker.run(two, two_scope, c.home, c.box)
    end

    test "are merged into one if they fit", c do
      both(c, write("one", "1\n"), write("two", "2\n"))
      assert [%{"path" => "two"}] = hd(now(c, 2).changes).files
      assert {:merge, nil} = step(c)
      assert %{stage: "done", changes: [change]} = now(c, 2)
      assert change.merged == git(c, ~w(rev-parse main))
      assert change.merged != change.commit
      assert git(c, ~w(ls-tree --name-only main)) == "add.sh\none\ntest.sh\ntwo"
      assert git(c, ~w(log -1 --format=%cn:%s main)) == "agentboard:ASP-2: Work"
      # One commit on top of the first one, without a merge.
      assert git(c, ~w(rev-list --count --merges main)) == "0"
    end

    test "come back with both, if they changed the same lines", c do
      both(c, write("add.sh", "echo one\n"), write("add.sh", "echo two\n"))
      before = git(c, ~w(rev-parse main))
      assert {:merge, nil} = step(c)
      assert git(c, ~w(rev-parse main)) == before
      assert %{stage: "build", waiting: nil, results: [%{how: :merge} = result]} = now(c, 2)
      assert hd(result.problems) =~ "add.sh"

      script([
        fn request ->
          assert List.last(request["messages"])["content"] =~ "Git left its marks"
          uses([{"read_file", %{path: "add.sh"}}, hand_in()])
        end,
        fn request ->
          assert ["<<<<<<< HEAD\necho two\n" <> _, refused] = results(request)
          assert refused =~ "still have conflicts: add.sh"
          uses([write("add.sh", "echo one and two\n"), hand_in()])
        end
      ])

      assert {:work, _} = step(c)
      assert {:merge, nil} = step(c)
      assert %{stage: "done", changes: [_, change]} = now(c, 2)
      # Only what this issue changed, and not what came in.
      assert [%{"path" => "add.sh", "added" => 1, "removed" => 1}] = change.files
      assert git(c, ~w(show main:add.sh)) == "echo one and two"
    end

    test "are checked by someone who knows that they had to be brought together", c do
      both(c, write("add.sh", "echo one\n"), write("add.sh", "echo two\n"))
      assert {:merge, nil} = step(c)
      use_workflow(c, "Build and review")

      script([
        uses([write("add.sh", "echo two\n"), hand_in()]),
        fn request ->
          content = List.last(request["messages"])["content"]
          assert content =~ "nothing of either side got lost"
          assert content =~ ~s("by": "the merge")
          assert content =~ "changed the same lines in the meantime, in add.sh"
          uses({"show_changes", %{}})
        end,
        fn request ->
          # What the first one wrote is gone, and that can be seen.
          assert [changes] = results(request)
          assert changes =~ "-echo one\n+echo two"
          uses({"send_back", %{problems: ["echo one is gone"]}})
        end
      ])

      assert {:work, _} = step(c)
      assert {:review, _} = step(c)
      assert %{stage: "build"} = now(c, 2)
    end

    test "come back if the tests only fail together", c do
      tests = "[ ! -e one ] || [ ! -e two ] || { echo not both; exit 1; }"
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{tests: tests})
      both(c, write("one", "1\n"), write("two", "2\n"))
      before = git(c, ~w(rev-parse main))
      assert {:merge, nil} = step(c)
      assert git(c, ~w(rev-parse main)) == before
      assert %{stage: "build", results: [%{how: :merge, problems: [problem]}]} = now(c, 2)
      assert problem =~ "The tests fail together"
      assert problem =~ "not both"

      script([
        fn _ -> uses([{"run", %{command: "git rm -q one; ls"}}, hand_in()]) end
      ])

      assert {:work, _} = step(c)
      assert {:merge, nil} = step(c)
      assert git(c, ~w(ls-tree --name-only main)) == "add.sh\ntest.sh\ntwo"
    end
  end

  describe "an agent that splits off sub-issues" do
    setup c do
      use_workflow(c, "No review")
      [bob, cyd] = for n <- ~w(bob cyd), do: agent(name: n, model: "a/model")
      for m <- [bob, cyd], do: {:ok, _} = bring_in(c.space, m)
      whole = %{title: "Shop", kind: "feature", member: c.ada.id}
      {:ok, _} = Issues.create(c.sam, c.space.id, whole)
      %{bob: bob, cyd: cyd}
    end

    defp sub(title), do: %{title: title, text: "All about it"}
    defp split_off(parts), do: {"split_off", %{why: "Two at a time", issues: parts}}
    defp content(request), do: List.last(request["messages"])["content"]

    # The order of the two that work at the same time doesn't matter.
    defp steps(c, count), do: 1..count |> Enum.map(fn _ -> step(c) end) |> Enum.frequencies()

    test "goes on with what they made, also next to its own changes", c do
      script([
        fn request ->
          assert "split_off" in Enum.map(request["tools"], & &1["function"]["name"])

          uses([
            write("own", "mine\n"),
            write("cart", "a guess\n"),
            split_off([sub("Cart"), sub("Pay")])
          ])
        end
      ])

      assert step(c) == {:work, c.ada.id}
      assert %{claim: %{member: %{name: "ada"}}} = now(c, 1)

      # Neither of them sees what ada has, only what it's a sub-issue of.
      does = fn request ->
        assert content(request) =~ ~s("title": "Shop")
        name = if content(request) =~ ~s("title": "Cart"), do: "cart", else: "pay"
        uses([{"list_files", %{}}, write(name, name <> "\n"), hand_in()])
      end

      script([does, does])
      assert %{{:merge, nil} => 2} = steps(c, 4)
      assert git(c, ~w(ls-tree --name-only main)) == "add.sh\ncart\npay\ntest.sh"

      script([
        fn request ->
          assert content(request) =~ "Others did sub-issues of it for you"
          assert content(request) =~ ~s("sub_issues")
          uses([{"run", %{command: "cat own pay; git status --short"}}, hand_in()])
        end,
        fn request ->
          assert ["mine\npay\nAA cart\n" <> _, refused] = results(request)
          assert refused =~ "still have conflicts: cart"
          uses([write("cart", "cart\n"), hand_in()])
        end
      ])

      assert step(c) == {:work, c.ada.id}
      # Only its own is on top of theirs.
      assert [%{files: [%{"path" => "own"}]}] = now(c, 1).changes
      assert step(c) == {:merge, nil}
      assert %{stage: "done"} = now(c, 1)
      assert git(c, ~w(show main:cart)) == "cart"
      assert git(c, ~w(show main:own)) == "mine"
    end

    test "can be finished without a change of its own, and that is checked", c do
      use_workflow(c, "Build and review")
      script([uses(split_off([sub("Cart")]))])
      assert step(c) == {:work, c.ada.id}

      script([
        uses([write("cart", "cart\n"), hand_in()]),
        uses({"approve", %{summary: "Good"}}),
        uses([{"run", %{command: "cat cart"}}, hand_in()]),
        fn request ->
          assert content(request) =~ "Others did sub-issues of it"
          assert content(request) =~ "Shop"
          uses([{"show_changes", %{}}, {"read_file", %{path: "cart"}}])
        end,
        fn request ->
          assert ["Nothing changed there.", "cart\n" <> _] = results(request)
          uses({"approve", %{summary: "All is there"}})
        end
      ])

      assert [:work, :review, :merge, :work, :review, :merge] =
               for(_ <- 1..6, do: elem(step(c), 0))

      assert %{stage: "done", results: [%{how: :review, passed: true}]} = now(c, 1)
      assert git(c, ~w(rev-list --count main)) == "2"
    end

    test "gets nothing new into its copy if nothing is new", c do
      script([uses(split_off([sub("Look")])), uses(hand_in())])
      assert step(c) == {:work, c.ada.id}
      assert {:work, _} = step(c)
      # Without a commit a person checks it, and here nobody has to.
      script([uses([write("own", "x"), hand_in()])])
      assert step(c) == {:work, c.ada.id}
      assert [%{files: [%{"path" => "own"}]}] = now(c, 1).changes
    end
  end

  describe "an agent that passes its issue on" do
    test "gets it back with what the other one did in the same copy", c do
      use_workflow(c, "No review")
      dee = agent(name: "dee", model: "a/model", job: "Designer")
      {:ok, _} = bring_in(c.space, dee)

      {:ok, _} =
        Issues.create(c.sam, c.space.id, %{title: "Shop", kind: "feature", member: c.ada.id})

      script([
        fn request ->
          assert content(request) =~ ~s("name": "Designer")
          uses([write("own", "mine\n"), {"pass_to", %{role: "Designer", why: "Draw a logo"}}])
        end,
        fn request ->
          assert content(request) =~ "ada passed this to you"
          assert content(request) =~ "Draw a logo"
          uses([{"run", %{command: "cat own"}}, write("logo", "logo\n"), hand_in()])
        end,
        fn request ->
          assert content(request) =~ "This is your issue"
          uses({"run", %{command: "cat logo own"}})
        end,
        fn request ->
          # The same copy, with what both did.
          assert ["logo\nmine\n" <> _] = results(request)
          uses(hand_in())
        end
      ])

      assert step(c) == {:work, c.ada.id}
      assert %{claim: %{member: %{name: "dee"}}} = now(c, 1)
      assert step(c) == {:work, dee.id}
      assert %{claim: %{member: %{name: "ada"}}, changes: []} = now(c, 1)
      assert step(c) == {:work, c.ada.id}
      assert step(c) == {:merge, nil}
      assert git(c, ~w(show main:logo)) == "logo"
      assert git(c, ~w(show main:own)) == "mine"
    end
  end

  describe "an agent that asks" do
    test "goes on with the answer, and can run a command once", c do
      rules = %{commands: :list, command_list: ["sh test.sh"]}
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, rules)
      issue(c.space)

      script([
        uses([
          {"run", %{command: "touch made"}},
          {"ask_for_command", %{command: "sh test.sh", why: "x"}},
          {"ask_for_command", %{command: "touch made", why: "To have it"}}
        ]),
        fn request ->
          assert List.last(request["messages"])["content"] =~ "touch made"
          run = {"run", %{command: "touch made"}}
          uses([run, run, {"ask", %{question: "Enough?", why: "x", options: ["Yes", "No"]}}])
        end,
        fn request ->
          assert List.last(request["messages"])["content"] =~ ~s("answer": "Yes")
          uses(hand_in())
        end
      ])

      assert {:work, _} = step(c)
      refute Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
      assert [%{kind: :command, words: ["touch", "made"]} = question] = Questions.waiting(c.sam)
      {:ok, _} = Questions.answer(c.sam, question.id, :once)

      assert {:work, _} = step(c)
      lines = for %{kind: :ran} = s <- Runs.log(c.sam, c.ada.id), do: s.details
      assert ["Not allowed.", "It printed nothing.", "Not allowed."] = lines

      assert [%{text: "Enough?"} = question] = Questions.waiting(c.sam)
      {:ok, _} = Questions.answer(c.sam, question.id, {:option, 1})
      assert {:work, _} = step(c)
      assert [%{files: [%{"path" => "made"}]}] = now(c).changes
    end

    test "only reads before a person said that it may change files", c do
      {:ok, _} = AgentRoles.allow(c.sam, "Engineer", "files", :ask)
      issue(c.space)

      script([
        fn request ->
          names = Enum.map(request["tools"], & &1["function"]["name"])
          assert "ask_to_change_files" in names
          assert "read_file" in names
          refute "write_file" in names
          uses([write("x", "x"), {"ask_to_change_files", %{plan: "I'd add x"}}])
        end,
        uses([write("x", "x"), hand_in()])
      ])

      assert {:work, _} = step(c)
      assert [%{kind: :files, why: "I'd add x"} = question] = Questions.waiting(c.sam)
      {:ok, _} = Questions.answer(c.sam, question.id, :yes)
      assert {:work, _} = step(c)
      assert [%{files: [%{"path" => "x"}]}] = now(c).changes
    end
  end
end
