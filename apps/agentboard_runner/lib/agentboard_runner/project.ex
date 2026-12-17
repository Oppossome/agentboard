defmodule AgentboardRunner.Project do
  @moduledoc """
  The projects that agents work on, as Git repositories in the runner's own folder:

    * `projects/AB.git` - the project of the space with the prefix AB, without a worktree
    * `copies/<issue id>` - a copy for each issue, that its agent works in

  Each copy is a whole clone, not a worktree of `git worktree`. A worktree shares its
  settings, hooks and branches with the project, so an agent could change those.

  Whatever is in a copy may be a trap: a link to another file, or a setting that makes Git
  run a program. So after it's made, only the sandbox touches it. What an agent hands in
  comes out as one file, which Git checks before it goes into the project. There it's a
  branch such as `agentboard/ab-12`. Nothing here changes any other branch.
  """
  alias AgentboardRunner.Sandbox

  @most_files 100
  @most_patch 20_000
  @email "agents@agentboard.invalid"

  @doc "The prefixes of the spaces whose project is here."
  def prefixes(home) do
    for path <- Path.wildcard(Path.join([home, "projects", "*.git"])),
        do: Path.basename(path, ".git")
  end

  @doc """
  Adds the project of a space, or gets what's new in it. `from` is a folder or an address,
  and works with whatever Git needs to read it. Run by a person, see `mix agentboard.project`.
  """
  def add(home, prefix, from) do
    to = project(home, prefix)

    args =
      if File.dir?(to),
        # Never forced, so nothing that is only here gets lost.
        do: ["-C", to, "fetch", "--no-auto-maintenance", from, "refs/heads/*:refs/heads/*"],
        else: ["clone", "--quiet", "--bare", "--no-hardlinks", "--template=", from, to]

    with :ok <- valid(prefix),
         :ok <- File.mkdir_p(Path.dirname(to)),
         {_, 0} <- System.cmd("git", args, stderr_to_stdout: true),
         {_, 0} <- git(to, ["rev-parse", "--verify", "HEAD^{commit}"]) do
      :ok
    else
      {:error, reason} -> {:error, reason}
      {output, _} -> {:error, String.trim(output)}
    end
  end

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

    env = [
      {"GIT_AUTHOR_NAME", author},
      {"GIT_AUTHOR_EMAIL", @email},
      {"GIT_COMMITTER_NAME", author},
      {"GIT_COMMITTER_EMAIL", @email}
    ]

    commit = """
    git add -A && { git diff --cached --quiet || git commit --quiet --no-verify --no-gpg-sign -F -; }
    """

    try do
      with {:ok, 0, _} <-
             Sandbox.run(box, copy, ["sh", "-c", commit], input: message, env: env),
           {:ok, 0, head} <-
             Sandbox.run(box, copy, ["git", "rev-parse", "--verify", "HEAD^{commit}"]),
           head = String.trim(head),
           false <- head == start,
           {:ok, 0, _} <-
             Sandbox.run(box, copy, ["git", "bundle", "create", "-", "HEAD", "^" <> start],
               output: file
             ) do
        bring_in(project(home, prefix), file, start, issue)
      else
        true -> {:ok, nil}
        {:ok, _, output} -> {:error, "Git says: " <> String.trim(output)}
        {:error, :timeout} -> {:error, "Git took too long."}
      end
    after
      File.rm(file)
    end
  end

  # From here on nothing is believed that the sandbox said. What counts is what Git finds
  # in the project itself.
  defp bring_in(project, file, start, issue) do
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
      {:ok,
       %{
         commit: commit,
         branch: branch,
         files: files(project, base(project, start, commit), commit)
       }}
    else
      _ -> {:error, "Git didn't accept the commit."}
    end
  end

  defp base(project, start, commit) do
    case git(project, ["merge-base", start, commit]) do
      {base, 0} -> String.trim(base)
      _ -> start
    end
  end

  # How two commits differ, with the first #{@most_files} files.
  defp files(project, from, to) do
    # Nothing in the files themselves decides how they're compared.
    diff = ~w(--literal-pathspecs diff --no-color --no-ext-diff --no-textconv --no-renames)
    {list, 0} = git(project, diff ++ ["--numstat", "-z", from, to])

    for line <- list |> String.split(<<0>>, trim: true) |> Enum.take(@most_files) do
      [added, removed, path] = String.split(line, "\t", parts: 3)
      {patch, 0} = git(project, diff ++ [from, to, "--", path])

      %{
        "path" => path,
        "added" => count(added),
        "removed" => count(removed),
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
  defp git(dir, args) do
    System.cmd("git", args,
      cd: dir,
      stderr_to_stdout: true,
      env: [
        {"GIT_CONFIG_GLOBAL", "/dev/null"},
        {"GIT_CONFIG_NOSYSTEM", "1"},
        {"GIT_TERMINAL_PROMPT", "0"},
        {"GIT_DIR", nil}
      ]
    )
  end
end
