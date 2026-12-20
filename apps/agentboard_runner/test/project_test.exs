defmodule AgentboardRunner.ProjectTest do
  use ExUnit.Case, async: true
  alias AgentboardRunner.{Project, Sandbox}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    home = Path.join(dir, "home")
    {:ok, box} = Sandbox.new(home: home)
    from = Path.join(dir, "shop")
    File.mkdir_p!(from)
    git(from, ~w(init --quiet --initial-branch=main))
    save(from, %{"a.txt" => "one\ntwo\n", "b.txt" => "b\n"})
    :ok = Project.add(home, "AB", from)
    issue = %{id: Ecto.UUID.generate(), ref: "AB-12"}
    {:ok, copy} = Project.copy(home, "AB", issue.id)
    project = Path.join([home, "projects", "AB.git"])
    %{home: home, box: box, from: from, issue: issue, copy: copy, project: project, dir: dir}
  end

  defp git(dir, args) do
    who = ~w(-c user.name=Sam -c user.email=sam@example.invalid)
    {output, 0} = System.cmd("git", who ++ args, cd: dir, stderr_to_stdout: true)
    String.trim(output)
  end

  defp save(dir, files) do
    for {name, text} <- files, do: File.write!(Path.join(dir, name), text)
    git(dir, ~w(add -A))
    git(dir, ~w(commit --quiet -m Change))
  end

  defp sh(c, script) do
    {:ok, 0, output} = Sandbox.run(c.box, c.copy, ["sh", "-c", script])
    output
  end

  defp hand_in(c), do: Project.hand_in(c.box, c.home, c.issue, "AB", "ada", "Work\n\nAB-12\n")

  test "what was handed in is one exact commit, and nothing else changes", c do
    main = git(c.project, ~w(rev-parse main))

    sh(
      c,
      "echo three >> a.txt; rm b.txt; mkdir -p new; echo x > 'new/ä b.txt'; printf 'a\\0b' > bin"
    )

    assert {:ok, %{commit: commit, branch: "agentboard/ab-12", files: files}} = hand_in(c)
    assert git(c.project, ~w(rev-parse agentboard/ab-12)) == commit
    assert git(c.project, ~w(rev-parse main)) == main
    assert git(c.project, ["log", "-1", "--format=%an %s", commit]) == "ada Work"

    files = Map.new(files, &{&1["path"], &1})
    assert Map.keys(files) == ["a.txt", "b.txt", "bin", "new/ä b.txt"]
    assert %{"added" => 1, "removed" => 0, "patch" => "@@" <> patch} = files["a.txt"]
    assert patch =~ "+three"
    assert %{"added" => 0, "removed" => 1} = files["b.txt"]
    assert %{"added" => nil, "patch" => ""} = files["bin"]

    # The same copy goes on, and an earlier commit can still be found.
    assert {:ok, copy} = Project.copy(c.home, "AB", c.issue.id)
    assert copy == c.copy
    sh(c, "git -c user.name=x -c user.email=x commit -q --amend -m Other; echo four >> a.txt")
    assert {:ok, %{commit: second}} = hand_in(c)
    assert second != commit
    assert git(c.project, ~w(rev-parse agentboard/ab-12)) == second
    assert git(c.project, ["rev-parse", "refs/agentboard/commits/" <> commit]) == commit
  end

  test "without a change there is no commit", c do
    assert {:ok, nil} = hand_in(c)
  end

  test "a copy that is a trap leads nowhere out of the sandbox", c do
    outside = Path.join(c.dir, "touched")
    secret = Path.join(c.dir, "secret")
    File.write!(secret, "very-secret")

    # Git would run these, and would read what the link points to.
    sh(c, """
    printf '#!/bin/sh\\ntouch #{outside}\\nexit 0\\n' > /work/evil && chmod +x /work/evil
    for hook in pre-commit post-commit post-index-change reference-transaction; do
      mkdir -p .git/hooks; cp evil .git/hooks/$hook
    done
    git config core.fsmonitor /work/evil
    git config core.hooksPath /work/.git/hooks
    git config diff.external /work/evil
    git config diff.x.textconv "cat #{secret}; touch #{outside}; cat"
    git config filter.x.clean "touch #{outside}; cat"
    git config uploadpack.packObjectsHook /work/evil
    echo '* diff=x filter=x' > .gitattributes
    ln -s #{secret} link
    echo changed > a.txt
    """)

    assert {:ok, %{files: files}} = hand_in(c)
    refute File.exists?(outside)
    link = Enum.find(files, &(&1["path"] == "link"))
    assert link["patch"] =~ secret
    refute inspect(files) =~ "very-secret"
    refute File.exists?(Path.join(c.project, "hooks/pre-commit"))
    refute File.exists?(Path.join(c.from, "evil"))
    refute git(c.project, ~w(config --list --local)) =~ "evil"
  end

  test "a copy without its repository is refused, and stays", c do
    sh(c, "rm -rf .git")
    assert {:error, "Git says: " <> _} = hand_in(c)
    sh(c, "git init -q; echo x > x")
    assert {:error, _} = hand_in(c)
    assert File.exists?(Path.join(c.copy, "x"))
  end

  test "a copy that has everything already stays as it is", c do
    File.write!(Path.join(c.copy, "a.txt"), "not finished\n")
    assert :ok = Project.catch_up(c.box, c.home, "AB", c.issue.id, "ada")
    assert File.read!(Path.join(c.copy, "a.txt")) == "not finished\n"
  end

  test "what someone commits in their folder is there at once", c do
    save(c.from, %{"a.txt" => "new\n"})
    {:ok, copy} = Project.copy(c.home, "AB", Ecto.UUID.generate())
    assert File.read!(Path.join(copy, "a.txt")) == "new\n"
    # Work that began before starts from where it was.
    assert File.read!(Path.join(c.copy, "a.txt")) == "one\ntwo\n"

    # Only the branch from the beginning counts, and only what's committed.
    git(c.from, ~w(switch --quiet -c other))
    save(c.from, %{"a.txt" => "other\n"})
    File.write!(Path.join(c.from, "secret"), "very-secret")
    blob = git(c.from, ~w(hash-object -w secret))
    {:ok, copy} = Project.copy(c.home, "AB", Ecto.UUID.generate())
    assert File.read!(Path.join(copy, "a.txt")) == "new\n"

    assert {_, 128} =
             System.cmd("git", ["cat-file", "-p", blob], cd: copy, stderr_to_stdout: true)
  end

  test "only a whole repository with a branch can be a project", c do
    assert Project.main_branch(c.home, "AB") == "main"
    assert {:error, _} = Project.add(c.home, "../X", c.from)
    assert {:error, _} = Project.add(c.home, "XY", Path.join(c.dir, "nothing"))
    File.mkdir_p!(Path.join(c.from, "inside"))
    assert {:error, text} = Project.add(c.home, "XY", Path.join(c.from, "inside"))
    assert text =~ "isn't the top folder"

    git(c.from, ~w(switch --quiet --detach))
    assert {:error, "Check out the branch" <> _} = Project.add(c.home, "XY", c.from)
    git(c.from, ~w(switch --quiet main))
    git(c.from, ~w(branch agentboard-old))
    assert :ok = Project.add(c.home, "XY", c.from)

    assert {:error, _} = Project.copy(c.home, "ZZ", Ecto.UUID.generate())
    assert Project.prefixes(c.home) == ["AB", "XY"]

    # A folder that is gone has no work for agents, and can come back somewhere else.
    File.rename!(c.from, c.from <> "-moved")
    assert Project.prefixes(c.home) == []
    assert :ok = Project.add(c.home, "AB", c.from <> "-moved")
    assert Project.prefixes(c.home) == ["AB"]
  end

  defp task(change, helped) do
    %{
      prefix: "AB",
      commit: change.commit,
      by: "ada",
      helped: helped,
      tests: nil,
      issue: %{ref: "AB-12", title: "Work\non it"}
    }
  end

  defp merge(c, change, go? \\ fn -> true end, helped \\ []),
    do: Project.merge(c.box, c.home, task(change, helped), Ecto.UUID.generate(), go?)

  test "only a merge changes the main branch, and not once it was stopped", c do
    sh(c, "echo three >> a.txt")
    {:ok, change} = hand_in(c)
    main = git(c.project, ~w(rev-parse main))
    assert {:error, "It was stopped."} = merge(c, change, fn -> false end)
    assert git(c.project, ~w(rev-parse main)) == main

    assert {:ok, commit} = merge(c, change)
    assert git(c.project, ~w(rev-parse main)) == commit

    assert git(c.project, ["rev-parse", commit <> "^{tree}"]) ==
             git(c.project, ["rev-parse", change.commit <> "^{tree}"])

    # Doing it again changes nothing.
    assert {:ok, ^commit} = merge(c, change)
    assert {:error, _} = merge(c, %{commit: String.duplicate("a", 40)})
    assert {:error, _} = merge(c, %{commit: "main"})
  end

  test "however often it was handed in, it's one commit on the main branch", c do
    main = git(c.project, ~w(rev-parse main))
    sh(c, "echo three >> a.txt")
    {:ok, first} = hand_in(c)
    sh(c, "echo four >> a.txt")
    {:ok, last} = hand_in(c)

    assert {:ok, commit} = merge(c, last, fn -> true end, ["bob", "eve"])
    assert git(c.project, ["rev-list", "--parents", "-1", commit]) == commit <> " " <> main
    assert git(c.project, ~w(show main:a.txt)) == "one\ntwo\nthree\nfour"

    assert git(c.project, ["log", "-1", "--format=%an|%cn|%B", commit]) ==
             "ada|agentboard|AB-12: Work on it\n\n" <>
               "Co-authored-by: bob <agents@agentboard.invalid>\n" <>
               "Co-authored-by: eve <agents@agentboard.invalid>"

    # What was handed in can still be found by its name, but isn't in the main branch.
    for %{commit: handed_in} <- [first, last] do
      assert git(c.project, ["rev-parse", "refs/agentboard/commits/" <> handed_in]) == handed_in

      assert {_, 1} =
               System.cmd("git", ~w(merge-base --is-ancestor #{handed_in} main), cd: c.project)
    end
  end

  describe "in someone's own folder" do
    setup c do
      sh(c, "echo three >> a.txt; echo new > new.txt")
      {:ok, change} = hand_in(c)
      %{change: change}
    end

    test "the files change with the branch, and what isn't committed stays", c do
      File.write!(Path.join(c.from, "b.txt"), "not committed\n")
      File.write!(Path.join(c.from, "mine.txt"), "mine\n")
      git(c.from, ~w(add mine.txt))
      assert {:ok, commit} = merge(c, c.change)
      assert git(c.from, ~w(rev-parse HEAD)) == commit
      assert git(c.from, ~w(symbolic-ref HEAD)) == "refs/heads/main"
      assert File.read!(Path.join(c.from, "a.txt")) == "one\ntwo\nthree\n"
      assert File.read!(Path.join(c.from, "b.txt")) == "not committed\n"
      assert git(c.from, ~w(status --short)) == "M b.txt\nA  mine.txt"
    end

    test "nothing changes if it would overwrite something, and it works later", c do
      main = git(c.from, ~w(rev-parse main))

      for name <- ["a.txt", "new.txt"] do
        File.write!(Path.join(c.from, name), "mine\n")
        assert {:error, "main couldn't move on: " <> text} = merge(c, c.change)
        assert text =~ name
        assert git(c.from, ~w(rev-parse main)) == main
        assert File.read!(Path.join(c.from, name)) == "mine\n"
        git(c.from, ~w(stash --quiet --include-untracked))
      end

      assert {:ok, _} = merge(c, c.change)
      assert git(c.from, ~w(status --short)) == ""
    end

    test "another branch that is checked out isn't touched", c do
      git(c.from, ~w(switch --quiet -c other))
      File.write!(Path.join(c.from, "a.txt"), "mine\n")
      assert {:ok, commit} = merge(c, c.change)
      assert git(c.from, ~w(rev-parse main)) == commit
      assert git(c.from, ~w(symbolic-ref HEAD)) == "refs/heads/other"
      assert File.read!(Path.join(c.from, "a.txt")) == "mine\n"
      refute File.exists?(Path.join(c.from, "new.txt"))
    end

    test "a branch in another worktree moves on there", c do
      git(c.from, ~w(switch --quiet -c other))
      git(c.from, ~w(worktree add --quiet ../second main))
      assert {:ok, _} = merge(c, c.change)
      assert File.read!(Path.join(c.dir, "second/new.txt")) == "new\n"
      refute File.exists?(Path.join(c.from, "new.txt"))
    end

    test "what someone commits meanwhile is brought together with it", c do
      save(c.from, %{"b.txt" => "mine\n"})
      mine = git(c.from, ~w(rev-parse main))
      assert {:ok, commit} = merge(c, c.change)
      assert git(c.from, ["rev-parse", commit <> "^"]) == mine
      assert File.read!(Path.join(c.from, "b.txt")) == "mine\n"
      assert File.read!(Path.join(c.from, "a.txt")) =~ "three"
    end

    test "a branch of an issue that someone looks at stays in line with its files", c do
      git(c.from, ~w(switch --quiet agentboard/ab-12))
      sh(c, "echo four >> a.txt")
      {:ok, %{commit: second}} = hand_in(c)
      assert git(c.from, ~w(rev-parse HEAD)) == second
      assert File.read!(Path.join(c.from, "a.txt")) =~ "four"

      File.write!(Path.join(c.from, "a.txt"), "mine\n")
      sh(c, "echo five >> a.txt")
      {:ok, %{commit: third}} = hand_in(c)
      assert git(c.from, ~w(rev-parse HEAD)) == second
      assert File.read!(Path.join(c.from, "a.txt")) == "mine\n"
      git(c.from, ~w(checkout --quiet -- a.txt))
      assert {:ok, _} = merge(c, %{commit: third})
    end

    test "its hooks don't run, because an agent could have changed them", c do
      outside = Path.join(c.dir, "touched")
      File.mkdir_p!(Path.join(c.from, "hooks"))

      for hook <- ~w(post-merge post-checkout reference-transaction) do
        path = Path.join([c.from, "hooks", hook])
        File.write!(path, "#!/bin/sh\ntouch #{outside}\n")
        File.chmod!(path, 0o755)
      end

      git(c.from, ["config", "core.hooksPath", Path.join(c.from, "hooks")])
      assert {:ok, _} = merge(c, c.change)
      refute File.exists?(outside)
    end
  end

  describe "an address" do
    setup c do
      address = "file://" <> c.from
      :ok = Project.add(c.home, "XY", address)
      copy = Path.join([c.home, "projects", "XY.git"])
      {:ok, work} = Project.copy(c.home, "XY", c.issue.id <> "-xy")
      issue = %{id: c.issue.id <> "-xy", ref: "XY-1"}
      %{address: address, mirror: copy, work: work, other: issue}
    end

    defp finish_there(c) do
      {:ok, 0, _} = Sandbox.run(c.box, c.work, ["sh", "-c", "echo three >> a.txt"])
      {:ok, change} = Project.hand_in(c.box, c.home, c.other, "XY", "ada", "Work")
      task = %{task(change, []) | prefix: "XY"}
      {:ok, merged} = Project.merge(c.box, c.home, task, Ecto.UUID.generate(), fn -> true end)
      {change, merged}
    end

    test "gets a copy, and work of agents stays when that is brought up to date", c do
      {_, merged} = finish_there(c)
      assert git(c.mirror, ~w(rev-parse main)) == merged
      refute File.read!(Path.join(c.from, "a.txt")) =~ "three"

      # Nothing new over there.
      assert :ok = Project.add(c.home, "XY", c.address)
      assert git(c.mirror, ~w(rev-parse main)) == merged

      # Both have something new.
      save(c.from, %{"b.txt" => "mine\n"})
      assert {:error, text} = Project.add(c.home, "XY", c.address)
      assert text =~ "git pull #{c.mirror} main"
      assert git(c.mirror, ~w(rev-parse main)) == merged

      # As it says there.
      git(c.from, ["pull", "--quiet", "--no-rebase", "--no-edit", c.mirror, "main"])
      assert :ok = Project.add(c.home, "XY", c.address)
      assert git(c.mirror, ~w(show main:b.txt)) == "mine"
      assert git(c.mirror, ~w(show main:a.txt)) =~ "three"
    end

    test "can become a folder, and what was handed in comes along", c do
      {change, merged} = finish_there(c)
      # As it was before folders could be used.
      git(c.mirror, ~w(symbolic-ref --delete refs/agentboard/main/XY))

      assert {:error, text} = Project.add(c.home, "XY", c.from)
      assert text =~ "git pull #{c.mirror} main"
      assert {:error, _} = File.read_link(c.mirror)

      git(c.from, ["pull", "--quiet", "--ff-only", c.mirror, "main"])
      assert :ok = Project.add(c.home, "XY", c.from)
      assert File.read_link(c.mirror) == {:ok, Path.join(c.from, ".git")}
      assert git(c.from, ~w(rev-parse agentboard/xy-1)) == change.commit

      assert {:ok, _, _} =
               Project.review(c.box, c.home, "XY", change.commit, Ecto.UUID.generate())

      assert git(c.from, ~w(rev-parse main)) == merged

      # What was there before is kept, but isn't a project.
      assert [_] = Path.wildcard(c.mirror <> ".before-*")
      assert Project.prefixes(c.home) == ["AB", "XY"]

      # Its branches are someone's own now.
      assert {:error, "Agents use a folder" <> _} = Project.add(c.home, "XY", c.address)
    end
  end

  test "a review has exactly the commit, and nothing that it does stays", c do
    outside = Path.join(c.dir, "touched")

    sh(c, """
    echo "* filter=x diff=x" > .gitattributes
    git config filter.x.smudge "touch #{outside}; cat"
    ln -s /etc/passwd link; echo new > new
    """)

    {:ok, change} = hand_in(c)
    sh(c, "echo later > new")
    id = Ecto.UUID.generate()
    assert {:ok, dir, base} = Project.review(c.box, c.home, "AB", change.commit, id)
    assert base == git(c.project, ~w(rev-parse main))

    {:ok, 0, output} =
      Sandbox.run(c.box, dir, ["sh", "-c", "cat new; git config --list; git status --short"])

    assert output =~ ~r/\Anew\n/
    refute output =~ "filter"
    refute output =~ c.home
    refute File.exists?(outside)
    assert Project.reviews(c.home) == [id]

    {:ok, 0, _} =
      Sandbox.run(c.box, dir, ["sh", "-c", "mkdir -p x/y; echo > x/y/z; chmod 500 x/y x"])

    :ok = Project.delete(c.box, c.home, id)
    assert Project.reviews(c.home) == []
    assert {:error, _} = Project.review(c.box, c.home, "AB", String.duplicate("a", 40), id)
  end
end
