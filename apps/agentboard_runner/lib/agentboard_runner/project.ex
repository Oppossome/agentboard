defmodule AgentboardRunner.Project do
  @moduledoc """
  The projects that agents work on, as Git repositories in the runner's own folder:

    * `projects/AB.git` - the project of the space with the prefix AB, without a worktree
    * `copies/<issue id>` - a copy for each issue, that its agent works in
    * `reviews/<run id>` - a copy of one exact commit, for whoever checks it or for the tests.
      It's gone afterwards

  Each copy is a whole clone, not a worktree of `git worktree`. A worktree shares its
  settings, hooks and branches with the project, so an agent could change those.

  Whatever is in a copy may be a trap: a link to another file, or a setting that makes Git
  run a program. So after it's made, only the sandbox touches it. What an agent hands in
  comes out as one file, which Git checks before it goes into the project. There it's a
  branch such as `agentboard/ab-12`.

  Only `merge/6` changes the main branch, after every check has passed. No agent can call
  it, and the folder that the project came from is never touched.
  """
  alias AgentboardRunner.Sandbox

  @most_files 100
  @most_patch 20_000
  @most_paths 10_000
  @most_tries 3
  @email "agents@agentboard.invalid"

  @doc "The prefixes of the spaces whose project is here."
  def prefixes(home) do
    for path <- Path.wildcard(Path.join([home, "projects", "*.git"])),
        do: Path.basename(path, ".git")
  end

  @doc """
  Adds the project of a space, or gets what's new in it. `from` is a folder or an address,
  and works with whatever Git needs to read it. Run by a person, see `mix agentboard.project`.

  Nothing that is only here gets lost. If both sides have something new on the same branch,
  someone has to bring it together over there first.
  """
  def add(home, prefix, from) do
    to = project(home, prefix)

    with :ok <- valid(prefix),
         :ok <- File.mkdir_p(Path.dirname(to)),
         :ok <- if(File.dir?(to), do: update(to, from), else: clone(to, from)),
         {_, 0} <- git(to, ["rev-parse", "--verify", "HEAD^{commit}"]) do
      :ok
    else
      {:error, reason} -> {:error, reason}
      {output, _} -> {:error, String.trim(output)}
    end
  end

  defp clone(to, from) do
    args = ["clone", "--quiet", "--bare", "--no-hardlinks", "--template=", from, to]
    said(System.cmd("git", args, stderr_to_stdout: true))
  end

  defp said({_, 0}), do: :ok
  defp said({output, _}), do: {:error, String.trim(output)}

  # First next to the branches, because the main one can have work of agents by now.
  defp update(to, from) do
    args = ["-C", to, "fetch", "--no-auto-maintenance", "--prune", "--no-tags", from]
    refs = "+refs/heads/*:refs/agentboard/from/*"

    with :ok <- said(System.cmd("git", args ++ [refs], stderr_to_stdout: true)),
         {list, 0} <-
           git(to, [
             "for-each-ref",
             "--format=%(objectname) %(refname:lstrip=3)",
             "refs/agentboard/from"
           ]) do
      both =
        for line <- String.split(list, "\n", trim: true),
            [commit, branch] = String.split(line, " ", parts: 2),
            # Those are made here.
            not String.starts_with?(branch, "agentboard/"),
            not forward?(to, branch, commit),
            do: branch

      if both == [],
        do: :ok,
        else:
          {:error,
           "Agents finished work here that isn't there yet, on #{Enum.join(both, ", ")}. " <>
             "Pull it there first: git pull #{to} #{hd(both)}"}
    end
  end

  # Whether the branch has this commit now.
  defp forward?(project, branch, commit) do
    case sha(project, "refs/heads/" <> branch) do
      {:ok, old} ->
        within?(project, commit, old) or
          (within?(project, old, commit) and move(project, "refs/heads/" <> branch, commit, old))

      {:error, _} ->
        move(project, "refs/heads/" <> branch, commit, String.duplicate("0", 40))
    end
  end

  defp within?(project, commit, other),
    do: match?({_, 0}, git(project, ["merge-base", "--is-ancestor", commit, other]))

  # Only if nobody moved it in the meantime.
  defp move(project, ref, commit, old),
    do: match?({_, 0}, git(project, ["update-ref", ref, commit, old]))

  defp valid(prefix) do
    if prefix =~ ~r/\A[A-Z][A-Z0-9]*\z/,
      do: :ok,
      else: {:error, "The prefix is in front of each issue's number, such as AB."}
  end

  defp project(home, prefix), do: Path.join([home, "projects", prefix <> ".git"])

  @doc """
  The copy for an issue. The one that's there already, with everything in it, or a new one
  of the project as it is now.
  """
  def copy(home, prefix, issue_id) do
    to = Path.join([home, "copies", issue_id])

    if File.dir?(to) do
      {:ok, to}
    else
      # Made next to it and then renamed, so one that was cut short is never used.
      new = to <> ".new"
      File.rm_rf!(new)
      File.mkdir_p!(Path.dirname(to))

      with {:ok, start} <- sha(project(home, prefix), "HEAD"),
           {_, 0} <-
             git(project(home, prefix), [
               "clone",
               "--quiet",
               "--no-hardlinks",
               "--template=",
               ".",
               new
             ]),
           {_, 0} <- git(new, ["remote", "remove", "origin"]) do
        File.write!(to <> ".start", start)
        File.rename!(new, to)
        {:ok, to}
      else
        _ -> {:error, "There's no working project for #{prefix}."}
      end
    end
  end

  @doc """
  Makes a commit of everything in a copy and brings it into the project. Returns
  `{:ok, change}` for `Agentboard.Desk.hand_in/2`, or `{:ok, nil}` if nothing changed.
  """
  def hand_in(box, home, issue, prefix, author, message) do
    copy = Path.join([home, "copies", issue.id])
    start = File.read!(copy <> ".start")
    file = Path.join([home, "tmp", "bundle-" <> Ecto.UUID.generate()])

    # A merge that isn't finished is something to commit too, whatever came of it.
    commit = """
    left=$(git diff --name-only --diff-filter=U -z | xargs -0 -r grep -l "^<<<<<<< " -- 2>/dev/null)
    [ -z "$left" ] || { echo "these files still have conflicts: $left"; exit 1; }
    git add -A || exit 1
    git diff --cached --quiet && [ ! -e .git/MERGE_HEAD ] && exit 0
    git commit --quiet --no-verify --no-gpg-sign -F -
    """

    try do
      with {:ok, 0, _} <-
             Sandbox.run(box, copy, ["sh", "-c", commit], input: message, env: by(author)),
           {:ok, 0, head} <-
             Sandbox.run(box, copy, ["git", "rev-parse", "--verify", "HEAD^{commit}"]),
           head = String.trim(head),
           false <- head == start,
           {:ok, 0, _} <-
             Sandbox.run(box, copy, ["git", "bundle", "create", "-", "HEAD", "^" <> start],
               output: file
             ) do
        bring_in(project(home, prefix), file, issue)
      else
        true -> {:ok, nil}
        {:ok, _, output} -> {:error, "Git says: " <> String.trim(output)}
        {:error, :timeout} -> {:error, "Git took too long."}
      end
    after
      File.rm(file)
    end
  end

  defp by(name) do
    [
      {"GIT_AUTHOR_NAME", name},
      {"GIT_AUTHOR_EMAIL", @email},
      {"GIT_COMMITTER_NAME", name},
      {"GIT_COMMITTER_EMAIL", @email}
    ]
  end

  # From here on nothing is believed that the sandbox said. What counts is what Git finds
  # in the project itself.
  defp bring_in(project, file, issue) do
    branch = "agentboard/" <> String.downcase(issue.ref)
    arrived = "refs/agentboard/arrived/" <> issue.id
    check = ["-c", "transfer.fsckObjects=true", "-c", "fetch.fsckObjects=true"]

    fetch =
      check ++
        ["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-auto-maintenance"] ++
        [file, "+HEAD:" <> arrived]

    with {_, 0} <- git(project, fetch),
         {:ok, commit} <- sha(project, arrived),
         # Kept by its own name too, so it stays when the next one replaces the branch.
         {_, 0} <- git(project, ["update-ref", "refs/agentboard/commits/" <> commit, commit]),
         {_, 0} <- git(project, ["update-ref", "refs/heads/" <> branch, commit]),
         {_, 0} <- git(project, ["update-ref", "-d", arrived]) do
      base = base(project, commit)

      {:ok,
       %{
         commit: commit,
         branch: branch,
         files: files(project, base, commit),
         paths:
           project |> changed(base, commit) |> Enum.map(&elem(&1, 2)) |> Enum.take(@most_paths)
       }}
    else
      _ -> {:error, "Git didn't accept the commit."}
    end
  end

  # Where it left the main branch, so nothing counts that others finished in the meantime.
  defp base(project, commit) do
    {base, 0} = git(project, ["merge-base", "HEAD", commit])
    String.trim(base)
  end

  # Nothing in the files themselves decides how they're compared.
  @diff ~w(--literal-pathspecs diff --no-color --no-ext-diff --no-textconv --no-renames)

  defp changed(project, from, to) do
    {list, 0} = git(project, @diff ++ ["--numstat", "-z", from, to])

    for line <- String.split(list, <<0>>, trim: true) do
      [added, removed, path] = String.split(line, "\t", parts: 3)
      {count(added), count(removed), String.replace_invalid(path)}
    end
  end

  # How two commits differ, with the first #{@most_files} files.
  defp files(project, from, to) do
    for {added, removed, path} <- project |> changed(from, to) |> Enum.take(@most_files) do
      {patch, 0} = git(project, @diff ++ [from, to, "--", path])

      %{
        "path" => path,
        "added" => added,
        "removed" => removed,
        "patch" => patch |> lines() |> cut()
      }
    end
  end

  # A file that isn't text has no lines to count.
  defp count("-"), do: nil
  defp count(number), do: String.to_integer(number)

  # Without the names and numbers that Git puts in front.
  defp lines(patch) do
    case String.split(patch, "\n@@", parts: 2) do
      [_, rest] -> "@@" <> rest
      _ -> ""
    end
  end

  defp cut(patch) when byte_size(patch) > @most_patch,
    do: (patch |> binary_part(0, @most_patch) |> String.replace_invalid("")) <> "\n…"

  defp cut(patch), do: patch

  ## Checking one exact commit

  @doc """
  A new copy of a commit that was handed in, with nothing else in it. Returns
  `{:ok, folder, base}`, where `base` is the commit it's compared with. `delete/3` removes it.
  """
  def review(box, home, prefix, commit, run_id) do
    project = project(home, prefix)

    with {:ok, commit} <- sha(project, "refs/agentboard/commits/" <> commit),
         {:ok, to} <- copy_of(box, home, project, commit, run_id) do
      {:ok, to, base(project, commit)}
    else
      _ -> {:error, "The commit that was handed in isn't in the project here."}
    end
  end

  @doc "A new copy of the project as it is now, for whoever plans. `delete/3` removes it too."
  def look(box, home, prefix, run_id) do
    project = project(home, prefix)

    with {:ok, commit} <- sha(project, "HEAD"),
         {:ok, to} <- copy_of(box, home, project, commit, run_id) do
      {:ok, to}
    else
      _ -> {:error, "There's no working project for #{prefix}."}
    end
  end

  defp copy_of(box, home, project, commit, run_id) do
    to = Path.join([home, "reviews", run_id])
    File.mkdir_p!(Path.dirname(to))

    # Without its files. Those are only written in the sandbox.
    with {_, 0} <-
           git(project, ~w(clone --quiet --no-checkout --no-hardlinks --template= .) ++ [to]),
         {_, 0} <- git(to, ~w(fetch --quiet --no-tags origin) ++ [commit]),
         {_, 0} <- git(to, ["remote", "remove", "origin"]),
         {:ok, 0, _} <- Sandbox.run(box, to, ["git", "checkout", "--quiet", "--detach", commit]),
         do: {:ok, to}
  end

  @doc "The runs that still have a copy for a review."
  def reviews(home) do
    case File.ls(Path.join(home, "reviews")) do
      {:ok, ids} -> ids
      _ -> []
    end
  end

  @doc "Removes the copy of a review. What's in it is deleted from inside the sandbox."
  def delete(box, home, run_id) do
    dir = Path.join([home, "reviews", run_id])

    if File.dir?(dir) do
      Sandbox.run(box, dir, ["sh", "-c", "chmod -R u+rwX . ; find . -mindepth 1 -delete"])
      File.rmdir(dir)
    end

    :ok
  end

  @doc """
  Runs a command on a commit that was handed in, in a copy of its own. Returns `{:ok, output}`
  if it worked, `{:failed, output}`, or `{:error, text}` if it couldn't even start.
  """
  def test(box, home, prefix, commit, command, run_id) do
    with {:ok, dir, _} <- review(box, home, prefix, commit, run_id) do
      case Sandbox.run(box, dir, ["sh", "-c", command], limit: 8_000) do
        {:ok, 0, output} -> {:ok, output}
        {:ok, status, output} -> {:failed, "#{output}\n[It ended with #{status}]"}
        {:error, :timeout} -> {:failed, "It took too long and was stopped."}
      end
    end
  after
    delete(box, home, run_id)
  end

  ## The main branch

  @doc """
  Brings what was handed in into the main branch, as one commit on top of it, by the agent
  who handed it in. If others finished something in the meantime, both are merged and the
  tests run on what comes out. Returns:

    * `{:ok, commit}` - the main branch is there now
    * `{:conflict, files}` - both changed the same lines there
    * `{:failed, output}` - together, the tests fail
    * `{:error, text}`

  `task` is from `Agentboard.Desk.brief_task/1`, and `go?` is asked right before anything
  changes.
  """
  def merge(box, home, task, run_id, go?, try \\ 1) do
    project = project(home, task.prefix)

    with {:ok, commit} <- sha(project, "refs/agentboard/commits/" <> task.commit),
         {:ok, old} <- sha(project, "HEAD"),
         {:ok, new} <- together(project, old, commit, task),
         :ok <- test_merge(box, home, task, new, [old, commit], run_id),
         true <- go?.() || {:error, "It was stopped."},
         {main, 0} <- git(project, ["symbolic-ref", "HEAD"]) do
      cond do
        move(project, String.trim(main), new, old) -> {:ok, new}
        # Someone brought something new in at this moment.
        try < @most_tries -> merge(box, home, task, run_id, go?, try + 1)
        true -> {:error, "The project kept changing."}
      end
    else
      {:error, :not_found} -> {:error, "The commit that was handed in isn't in the project here."}
      {output, status} when is_integer(status) -> {:error, "Git says: " <> String.trim(output)}
      other -> other
    end
  end

  # Everything the issue changed as one commit on top of the main branch, however many it
  # handed in, without touching any files. Those stay in the project, by their own name.
  defp together(project, old, commit, task) do
    args = ~w(merge-tree --write-tree --name-only --no-messages -z) ++ [old, commit]

    case git(project, args) do
      {tree, 0} ->
        tree = String.trim_trailing(tree, <<0>>)
        # The main branch has it all already, also when an earlier merge wasn't reported.
        if tree == tree(project, old), do: {:ok, old}, else: one_commit(project, old, tree, task)

      {found, 1} ->
        [_tree | files] = String.split(found, <<0>>, trim: true)
        {:conflict, Enum.map(files, &String.replace_invalid/1)}

      failed ->
        failed
    end
  end

  defp one_commit(project, old, tree, task) do
    title = String.replace(task.issue.title, ~r/\s+/, " ")
    helped = for name <- task.helped, do: "Co-authored-by: #{name} <#{@email}>\n"
    # Each -m is a paragraph.
    message = [
      "-m",
      "#{task.issue.ref}: #{title}" | if(helped == [], do: [], else: ["-m", Enum.join(helped)])
    ]

    who = [
      {"GIT_AUTHOR_NAME", task.by},
      {"GIT_AUTHOR_EMAIL", @email},
      {"GIT_COMMITTER_NAME", "agentboard"},
      {"GIT_COMMITTER_EMAIL", @email}
    ]

    with {new, 0} <- git(project, ["commit-tree", tree, "-p", old | message], who),
         new = String.trim(new),
         {_, 0} <- git(project, ["update-ref", "refs/agentboard/commits/" <> new, new]),
         do: {:ok, new}
  end

  defp tree(project, commit) do
    {tree, 0} = git(project, ["rev-parse", "--verify", commit <> "^{tree}"])
    String.trim(tree)
  end

  # What was handed in was tested already, if the workflow says so, and it's the same files
  # when nobody finished anything in the meantime.
  defp test_merge(_box, _home, %{tests: nil}, _new, _old, _run_id), do: :ok

  defp test_merge(box, home, task, new, [old, commit], run_id) do
    project = project(home, task.prefix)

    if new == old or tree(project, new) == tree(project, commit) do
      :ok
    else
      with {:ok, _} <- test(box, home, task.prefix, new, task.tests, run_id), do: :ok
    end
  end

  @doc """
  Merges what's new in the main branch into the copy of an issue, after its work didn't
  fit any more or others did a part of it. Where both changed the same lines, Git leaves
  its marks for the agent. What wasn't committed yet is first, or Git could refuse.
  """
  def catch_up(box, home, prefix, issue_id, author) do
    project = project(home, prefix)
    copy = Path.join([home, "copies", issue_id])
    start = File.read!(copy <> ".start")
    file = Path.join([home, "tmp", "bundle-" <> Ecto.UUID.generate()])

    script = """
    if [ ! -e .git/MERGE_HEAD ]; then
      git add -A || exit 1
      git diff --cached --quiet ||
        git commit --quiet --no-verify --no-gpg-sign -m "Not finished" || exit 1
    fi
    cat > /tmp/main && git fetch --quiet --no-tags /tmp/main +HEAD:refs/agentboard/main &&
      { git merge --quiet --no-edit --no-verify --no-gpg-sign refs/agentboard/main || :; }
    """

    try do
      with {:ok, head} when head != start <- sha(project, "HEAD"),
           {_, 0} <- git(project, ["bundle", "create", "--quiet", file, "HEAD", "^" <> start]),
           {:ok, 0, _} <-
             Sandbox.run(box, copy, ["sh", "-c", script], input_file: file, env: by(author)) do
        :ok
      else
        # Nothing is new there.
        {:ok, ^start} -> :ok
        _ -> {:error, "What's new in the project didn't get into the copy."}
      end
    after
      File.rm(file)
    end
  end

  defp sha(repository, name) do
    with true <- File.dir?(repository),
         {sha, 0} <-
           git(repository, ["rev-parse", "--verify", "--end-of-options", name <> "^{commit}"]) do
      {:ok, String.trim(sha)}
    else
      _ -> {:error, :not_found}
    end
  end

  # Without anyone's own settings, and it never asks for a password.
  defp git(dir, args, more \\ []) do
    System.cmd("git", args,
      cd: dir,
      stderr_to_stdout: true,
      env: [
        {"GIT_CONFIG_GLOBAL", "/dev/null"},
        {"GIT_CONFIG_NOSYSTEM", "1"},
        {"GIT_TERMINAL_PROMPT", "0"},
        {"GIT_DIR", nil}
        | more
      ]
    )
  end
end
