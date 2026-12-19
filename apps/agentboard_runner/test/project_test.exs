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
    assert git(c.project, ~w(config --list --local)) =~ "core.bare=true"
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

  test "a project can be brought up to date", c do
    save(c.from, %{"a.txt" => "new\n"})
    assert :ok = Project.add(c.home, "AB", c.from)
    assert git(c.project, ~w(show main:a.txt)) == "new"
    {:ok, copy} = Project.copy(c.home, "AB", Ecto.UUID.generate())
    assert File.read!(Path.join(copy, "a.txt")) == "new\n"
    # Work that began before starts from where it was.
    assert File.read!(Path.join(c.copy, "a.txt")) == "one\ntwo\n"

    assert Project.prefixes(c.home) == ["AB"]
    assert {:error, _} = Project.add(c.home, "../X", c.from)
    assert {:error, _} = Project.add(c.home, "XY", Path.join(c.dir, "nothing"))
    assert {:error, _} = Project.copy(c.home, "XY", Ecto.UUID.generate())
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

  test "work of agents stays when the project is brought up to date", c do
    sh(c, "echo three >> a.txt")
    {:ok, change} = hand_in(c)
    {:ok, merged} = merge(c, change)

    # Nothing new over there.
    assert :ok = Project.add(c.home, "AB", c.from)
    assert git(c.project, ~w(rev-parse main)) == merged

    # Both have something new.
    save(c.from, %{"b.txt" => "mine\n"})
    assert {:error, text} = Project.add(c.home, "AB", c.from)
    assert text =~ "git pull #{c.project} main"
    assert git(c.project, ~w(rev-parse main)) == merged

    # As it says there.
    git(c.from, ["pull", "--quiet", "--no-rebase", "--no-edit", c.project, "main"])
    assert :ok = Project.add(c.home, "AB", c.from)
    assert git(c.project, ~w(show main:b.txt)) == "mine"
    assert git(c.project, ~w(show main:a.txt)) =~ "three"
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
