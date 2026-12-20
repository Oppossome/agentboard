defmodule AgentboardRunner.Project do
  @moduledoc """
  The projects that agents work on. In the runner's own folder there are:

    * `projects/AB.git` - the project of the space with the prefix AB. For a folder on this
      computer it's a link to the repository there, so there is only one. For an address
      it's a copy without a worktree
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
  it. The main branch is the one that was checked out when the project was added, and
  `refs/agentboard/main/AB` points to it. `HEAD` doesn't count, because in someone's own
  folder that is whatever they look at now.

  In someone's own folder, a branch that is checked out only moves together with its files,
  and only if Git can do that without losing anything that isn't committed.
  """
  alias AgentboardRunner.Sandbox

  @most_files 100
  @most_patch 20_000
  @most_paths 10_000
  @most_tries 3
  @email "agents@agentboard.invalid"

  # Whatever someone chose for their own repository, this only gets what it asks for.
  @fetch ~w(fetch --quiet --no-tags --no-prune --no-write-fetch-head --no-auto-maintenance) ++
           ~w(--no-recurse-submodules)

  @doc "The prefixes of the spaces whose project is here."
  def prefixes(home) do
    # A folder can be gone, or on a disk that isn't there now.
    for path <- Path.wildcard(Path.join([home, "projects", "*.git"])),
        File.dir?(path),
        do: Path.basename(path, ".git")
  end

  @doc """
  Adds the project of a space. Run by a person, see `mix agentboard.project`.

  If `from` is a folder, agents use the repository there from now on. What they finished in
  the one before comes along. If that has something new on its main branch, someone has to
  bring it over first.

  If it's an address, this makes a copy, or gets what's new into the one that's there. It
  works with whatever Git needs to read it. Nothing that is only here gets lost. If both
  sides have something new on the same branch, someone has to bring it together over there
  first.
  """
  def add(home, prefix, from) do
    to = project(home, prefix)

    with :ok <- valid(prefix),
         :ok <- File.mkdir_p(Path.dirname(to)),
         :ok <- if(File.dir?(from), do: use_folder(to, prefix, from), else: mirror(to, from)),
         {_, 0} <- git(to, ["rev-parse", "--verify", main(prefix) <> "^{commit}"]) do
      :ok
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, reason} -> {:error, "#{:file.format_error(reason)}"}
      {output, _} -> {:error, String.trim(output)}
    end
  end

  @doc "The name of the branch that finished work goes into."
  def main_branch(home, prefix) do
    {branch, 0} = git(project(home, prefix), ["symbolic-ref", "--short", main(prefix)])
    String.trim(branch)
  end

  defp main(prefix), do: "refs/agentboard/main/" <> prefix

  ## A folder on this computer

  defp use_folder(to, prefix, from) do
    with {:ok, repository} <- repository(from),
         {:ok, branch} <- checked_out(from),
         :ok <- usable(repository, branch),
         :ok <- bring_along(to, prefix, repository, branch),
         {_, 0} <- git(repository, ["symbolic-ref", main(prefix), branch]),
         do: link(to, repository)
  end

  # Not a folder inside of one, or a repository further up would be used by accident.
  defp repository(from) do
    args = ~w(rev-parse --path-format=absolute --show-prefix --git-common-dir)

    case git(from, args) do
      {output, 0} ->
        case String.split(output, "\n") do
          ["", repository, ""] -> {:ok, repository}
          _ -> {:error, "#{from} isn't the top folder of a Git repository."}
        end

      {output, _} ->
        {:error, String.trim(output)}
    end
  end

  defp checked_out(from) do
    with {branch, 0} <- git(from, ["symbolic-ref", "--quiet", "HEAD"]),
         branch = String.trim(branch),
         {:ok, _} <- sha(from, branch) do
      {:ok, branch}
    else
      _ ->
        {:error,
         "Check out the branch in #{from} that finished work goes into. It needs a commit."}
    end
  end

  defp usable(repository, branch) do
    folder = folder(repository, branch)

    cond do
      match?({:ok, _}, sha(repository, "refs/heads/agentboard")) ->
        {:error,
         "There's a branch agentboard, so none can be called agentboard/ab-12. Rename it."}

      folder && not match?({"true" <> _, 0}, git(folder, ~w(rev-parse --is-inside-work-tree))) ->
        {:error, "Git keeps the files of that repository in an unusual place. Clone it first."}

      true ->
        :ok
    end
  end

  # Issues that aren't finished need what was handed in for them.
  defp bring_along(to, prefix, repository, branch) do
    arrived = "refs/agentboard/arrived/" <> prefix

    if not File.dir?(to) or File.read_link(to) == {:ok, repository} do
      :ok
    else
      old = if match?({:ok, _}, sha(to, main(prefix))), do: main(prefix), else: "HEAD"

      refs = [
        "+#{old}:#{arrived}",
        "+refs/agentboard/commits/*:refs/agentboard/commits/*",
        "+refs/heads/agentboard/*:refs/heads/agentboard/*"
      ]

      with {_, 0} <- git(repository, @fetch ++ [to | refs]),
           here? = within?(repository, arrived, branch),
           {_, 0} <- git(repository, ["update-ref", "-d", arrived]),
           {name, 0} <- git(to, ["symbolic-ref", "--short", old]) do
        if here?,
          do: :ok,
          else:
            {:error,
             "Agents finished work that isn't in that folder yet. " <>
               "Pull it there first: git pull #{to} #{String.trim(name)}"}
      else
        {output, _} -> {:error, String.trim(output)}
      end
    end
  end

  # A copy that was there before is kept next to it.
  defp link(to, repository) do
    case File.read_link(to) do
      {:ok, ^repository} ->
        :ok

      {:ok, _} ->
        with :ok <- File.rm(to), do: File.ln_s(repository, to)

      {:error, _} ->
        before = "#{to}.before-#{System.system_time(:second)}"

        with :ok <- if(File.dir?(to), do: File.rename(to, before), else: :ok),
             do: File.ln_s(repository, to)
    end
  end

  # Where a branch is checked out, or `nil`.
  defp folder(project, branch) do
    {list, 0} = git(project, ~w(worktree list --porcelain -z))

    list
    |> String.split(<<0, 0>>, trim: true)
    |> Enum.map(&String.split(&1, <<0>>))
    |> Enum.find_value(fn ["worktree " <> path | about] ->
      if ("branch " <> branch) in about, do: path
    end)
  end

  # Moves a branch on to a commit that was kept by its name. Git refuses if the branch has
  # something else by now, or if files would be lost that aren't committed.
  defp forward(project, branch, commit) do
    kept = "refs/agentboard/commits/" <> commit

    case folder(project, branch) do
      nil ->
        git(project, @fetch ++ [".", "#{kept}:#{branch}"])

      folder ->
        # Files are written the way their owner set it up, for example with Git LFS.
        own = [{"GIT_CONFIG_GLOBAL", nil}, {"GIT_CONFIG_NOSYSTEM", nil}]
        args = ~w(merge --quiet --ff-only --no-autostash --no-verify-signatures)
        git(folder, args ++ [kept], own)
    end
  end

  ## An address

  defp mirror(to, from) do
    if match?({:ok, _}, File.read_link(to)) do
      {:error, "Agents use a folder for that now. To use an address instead, remove #{to} first."}
    else
      with :ok <- if(File.dir?(to), do: update(to, from), else: clone(to, from)),
           {branch, 0} <- git(to, ["symbolic-ref", "HEAD"]),
           {_, 0} <-
             git(to, ["symbolic-ref", main(Path.basename(to, ".git")), String.trim(branch)]),
           do: :ok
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

      project = project(home, prefix)

      # Over Git's own protocol, so only what's committed on a branch gets there. A folder
      # can have more in it that nobody meant to share.
      with {:ok, _} <- sha(project, main(prefix)),
           args = ~w(clone --quiet --no-local --template= --branch),
           {_, 0} <- git(project, args ++ [main_branch(home, prefix), ".", new]),
           {_, 0} <- git(new, ["remote", "remove", "origin"]),
           {:ok, start} <- sha(new, "HEAD") do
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
        bring_in(project(home, prefix), main(prefix), file, issue)
      else
        true -> {:ok, nil}
        {:ok, _, output} -> {:error, "Git says: " <> String.trim(output)}
        {:error, :timeout} -> {:error, "Git took too long."}
      end
    after
      File.rm(file)
    end
  end

  defp by(name, committer \\ nil) do
    [
      {"GIT_AUTHOR_NAME", name},
      {"GIT_AUTHOR_EMAIL", @email},
      {"GIT_COMMITTER_NAME", committer || name},
      {"GIT_COMMITTER_EMAIL", @email}
    ]
  end

  # From here on nothing is believed that the sandbox said. What counts is what Git finds
  # in the project itself.
  defp bring_in(project, main, file, issue) do
    branch = "agentboard/" <> String.downcase(issue.ref)
    arrived = "refs/agentboard/arrived/" <> issue.id
    check = ["-c", "transfer.fsckObjects=true", "-c", "fetch.fsckObjects=true"]

    fetch = check ++ @fetch ++ [file, "+HEAD:" <> arrived]

    with {_, 0} <- git(project, fetch),
         {:ok, commit} <- sha(project, arrived),
         # Kept by its own name too, so it stays when the next one replaces the branch.
         {_, 0} <- git(project, ["update-ref", "refs/agentboard/commits/" <> commit, commit]),
         {_, 0} <- show(project, "refs/heads/" <> branch, commit),
         {_, 0} <- git(project, ["update-ref", "-d", arrived]) do
      base = base(project, main, commit)
      changed = changed(project, base, commit)

      {:ok,
       %{
         commit: commit,
         branch: branch,
         files: files(project, base, commit, changed),
         paths: changed |> Enum.take(@most_paths) |> Enum.map(&elem(&1, 2))
       }}
    else
      _ -> {:error, "Git didn't accept the commit."}
    end
  end

  # The branch is there for people to look at. If someone has it checked out and it doesn't
  # fit there, theirs stays as it is. What counts is the commit.
  defp show(project, branch, commit) do
    if folder(project, branch) do
      forward(project, branch, commit)
      {"", 0}
    else
      git(project, ["update-ref", branch, commit])
    end
  end

  # Where it left the main branch, so nothing counts that others finished in the meantime.
  defp base(project, main, commit) do
    {base, 0} = git(project, ["merge-base", main, commit])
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
  defp files(project, from, to, changed) do
    for {added, removed, path} <- Enum.take(changed, @most_files) do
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
      {:ok, to, base(project, main(prefix), commit)}
    else
      _ -> {:error, "The commit that was handed in isn't in the project here."}
    end
  end

  @doc "A new copy of the project as it is now, for whoever plans. `delete/3` removes it too."
  def look(box, home, prefix, run_id) do
    project = project(home, prefix)

    with {:ok, commit} <- sha(project, main(prefix)),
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
           git(project, ~w(clone --quiet --no-checkout --no-local --template= .) ++ [to]),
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
         {_, {:ok, old}} <- {:main, sha(project, main(task.prefix))},
         {:ok, new} <- together(project, old, commit, task),
         :ok <- test_merge(box, home, task, new, [old, commit], run_id),
         true <- go?.() || {:error, "It was stopped."},
         said = if(new == old, do: "", else: move_main(home, task.prefix, new)) do
      case sha(project, main(task.prefix)) do
        {:ok, ^new} ->
          {:ok, new}

        # Git knows why, such as files that aren't committed.
        {:ok, ^old} ->
          {:error, "#{main_branch(home, task.prefix)} couldn't move on: " <> String.trim(said)}

        # Someone brought something new in at this moment.
        _ when try < @most_tries ->
          merge(box, home, task, run_id, go?, try + 1)

        _ ->
          {:error, "The project kept changing."}
      end
    else
      {:main, _} ->
        {:error, "The main branch of #{task.prefix} is gone. Add the project again."}

      {:error, :not_found} ->
        {:error, "The commit that was handed in isn't in the project here."}

      {output, status} when is_integer(status) ->
        {:error, "Git says: " <> String.trim(output)}

      other ->
        other
    end
  end

  defp move_main(home, prefix, commit) do
    branch = "refs/heads/" <> main_branch(home, prefix)
    {said, _} = forward(project(home, prefix), branch, commit)
    said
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

    with {new, 0} <-
           git(project, ["commit-tree", tree, "-p", old | message], by(task.by, "agentboard")),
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
    cat > /tmp/main && git fetch --quiet --no-tags /tmp/main +#{main(prefix)}:refs/agentboard/main &&
      { git merge --quiet --no-edit --no-verify --no-gpg-sign refs/agentboard/main || :; }
    """

    try do
      with {:ok, head} when head != start <- sha(project, main(prefix)),
           {_, 0} <-
             git(project, ["bundle", "create", "--quiet", file, main(prefix), "^" <> start]),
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

  # Without anyone's own settings, and it never asks for a password. Nor does it run what a
  # repository wants to run by itself, because an agent may have changed those programs.
  defp git(dir, args, more \\ []) do
    env = %{
      "GIT_CONFIG_GLOBAL" => "/dev/null",
      "GIT_CONFIG_NOSYSTEM" => "1",
      "GIT_TERMINAL_PROMPT" => "0",
      "GIT_DIR" => nil
    }

    System.cmd("git", ~w(-c core.hooksPath=/dev/null -c core.fsmonitor=false) ++ args,
      cd: dir,
      stderr_to_stdout: true,
      env: Map.merge(env, Map.new(more))
    )
  end
end
