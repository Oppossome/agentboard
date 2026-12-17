defmodule AgentboardRunner.Tools do
  @moduledoc """
  What an agent can ask for. `list/1` describes it to the model, and `call/3` does it.

  Before each call `Agentboard.Desk` is asked what is allowed now. Files and commands only
  go through `AgentboardRunner.Sandbox`, also when a file is only read: it can be a link to
  anywhere.
  """
  alias Agentboard.Desk
  alias AgentboardRunner.{Project, Sandbox}

  @most_lines 1_000
  @largest 1_000_000
  @quick 60_000

  @files ~w(list_files read_file search write_file edit_file)

  @doc "What is allowed now. Without a copy of the project there's nothing to change or run."
  def may(c) do
    with {:ok, may} <- Desk.tools(c.scope),
         do: {:ok, if(c.copy, do: may, else: %{files: false, commands: :none})}
  end

  @doc "The tools that are allowed, the way a model wants them."
  def list(may) do
    for {name, about, needed, others} <- all(), allowed?(name, may) do
      properties =
        Map.new(needed ++ others, fn {key, type, text} ->
          {key, %{type: type, description: text}}
        end)

      %{
        type: "function",
        function: %{
          name: name,
          description: about <> commands(name, may),
          parameters: %{
            type: "object",
            properties: properties,
            required: Enum.map(needed, &elem(&1, 0)),
            additionalProperties: false
          }
        }
      }
    end
  end

  defp all do
    path = {"path", "string", "From the top of the project, such as lib/a.ex"}

    [
      {"list_files", "Lists the files of the project.", [],
       [{"path", "string", "Only in this folder"}]},
      {"read_file", "Reads a file, at most #{@most_lines} lines at once.", [path],
       [{"from", "integer", "The first line to read, starting with 1"}]},
      {"search", "Finds lines in all files.",
       [{"pattern", "string", "An extended regular expression"}],
       [{"path", "string", "Only in this file or folder"}]},
      {"write_file", "Writes a whole file. Makes it and its folders if they don't exist.",
       [path, {"text", "string", "All that is in the file afterwards"}], []},
      {"edit_file", "Replaces one piece of a file. It has to be there exactly once.",
       [
         path,
         {"old", "string", "The piece as it is now, with all its spaces"},
         {"new", "string", "What to put there"}
       ], []},
      {"run",
       "Runs a command at the top of the project and returns what it prints. There is no network.",
       [{"command", "string", "Such as: mix test test/a_test.exs"}], []},
      {"write_message", "Writes about the issue, for the people and agents who follow it.",
       [{"text", "string", "Short and plain"}], []},
      {"hand_in",
       "Hands the issue in when it's finished and tested. All changes become one commit. Your work on it ends with this.",
       [{"summary", "string", "What you changed, why, and how you checked it"}], []},
      {"give_back",
       "Gives the issue back if you can't finish it, so someone else can take it. Your work on it ends with this.",
       [{"reason", "string", "What you tried, and what is missing"}], []}
    ]
  end

  defp commands("run", %{commands: list}) when is_list(list),
    do: " Only these are allowed, exactly like this: " <> Enum.join(list, "; ")

  defp commands(_, _), do: ""

  defp allowed?(name, may) when name in @files, do: may.files
  defp allowed?("run", may), do: may.commands not in [:none, []]
  defp allowed?(_, _), do: true

  @doc """
  Does what the model asked for. Returns `{:ok, text}` for it to read, also when something
  went wrong, or `:end` when its run has ended.

  `c` has the `scope` of the run, its `box`, `home` and `copy`, and the `brief`.
  """
  def call(c, name, args) do
    with {:ok, may} <- may(c),
         {_, _, needed, others} <- List.keyfind(all(), name, 0),
         true <- allowed?(name, may) || :not_allowed,
         :ok <- fits(args, needed, others) do
      do_call(name, args, c, may)
    else
      nil -> {:ok, "There is no tool called #{name}."}
      :not_allowed -> {:ok, "You aren't allowed to use #{name} here."}
      {:wrong, text} -> {:ok, text}
      {:error, _} -> :end
    end
  end

  defp fits(args, needed, others) when is_map(args) do
    missing = for {key, _, _} <- needed, args[key] == nil, do: key

    wrong =
      for {key, type, _} <- needed ++ others, value = args[key], not type?(value, type), do: key

    cond do
      missing != [] -> {:wrong, "Missing: " <> Enum.join(missing, ", ")}
      wrong != [] -> {:wrong, "Not the right type: " <> Enum.join(wrong, ", ")}
      true -> :ok
    end
  end

  defp fits(_, _, _), do: {:wrong, "The arguments aren't a JSON object."}

  # No program takes a zero byte in its arguments.
  defp type?(value, "string"), do: is_binary(value) and not String.contains?(value, <<0>>)
  defp type?(value, "integer"), do: is_integer(value) and value in 1..1_000_000_000

  ## Files

  defp do_call("list_files", args, c, _) do
    Desk.step(c.scope, :read, "Listed " <> (args["path"] || "the files"))
    git = ~w(git ls-files --cached --others --exclude-standard --deduplicate --) ++ within(args)
    answer(quick(c, git), "No files.")
  end

  defp do_call("search", %{"pattern" => pattern} = args, c, _) do
    Desk.step(c.scope, :read, "Searched for " <> pattern)
    # The sandbox has no settings of anyone, but the copy can have some.
    git = ~w(git grep --line-number -I --extended-regexp --untracked --no-color -e)

    case quick(c, git ++ [pattern, "--"] ++ within(args)) do
      {:ok, 1, ""} -> {:ok, "Nothing found."}
      found -> answer(found, "Nothing found.")
    end
  end

  defp do_call("read_file", %{"path" => path} = args, c, _) do
    Desk.step(c.scope, :read, path)
    from = args["from"] || 1
    lines = "#{from},#{from + @most_lines - 1}p;#{from + @most_lines}q"

    # The last line says whether there is more.
    script = ~S|sed -n "$1" < "$2" && echo && echo "[$(wc -l < "$2") lines]"|
    answer(quick(c, ["sh", "-c", script, "sh", lines, path]), "")
  end

  defp do_call("write_file", %{"path" => path, "text" => text}, c, _) do
    Desk.step(c.scope, :changed, path, text)
    answer(write(c, path, text), "Written.")
  end

  defp do_call("edit_file", %{"path" => path, "old" => old, "new" => new}, c, _) do
    with {:ok, 0, text} <-
           Sandbox.run(c.box, c.copy, ["sh", "-c", ~S(cat < "$1"), "sh", path],
             timeout: @quick,
             # More than that comes back with a gap, and must never be written again.
             limit: 2 * @largest
           ),
         true <- byte_size(text) <= @largest || :large,
         [before, rest] when old != "" <- String.split(text, old) do
      Desk.step(c.scope, :changed, path, difference(old, new))
      answer(write(c, path, before <> new <> rest), "Changed.")
    else
      :large -> {:ok, "The file is too large for this."}
      [_] -> {:ok, "That piece isn't in #{path}. Read the file again."}
      [_ | _] -> {:ok, "That piece is in #{path} more than once. Take more lines around it."}
      failed -> answer(failed, "")
    end
  end

  defp do_call("run", %{"command" => command}, c, may) do
    case words(command, may.commands) do
      {:ok, words} ->
        result = Sandbox.run(c.box, c.copy, words)
        {:ok, text} = answer(result, "It printed nothing.")
        Desk.step(c.scope, :ran, command, text)
        {:ok, text}

      :error ->
        Desk.step(c.scope, :ran, command, "Not allowed.")
        {:ok, "This command isn't allowed here. Allowed: " <> Enum.join(may.commands, "; ")}
    end
  end

  ## The issue

  defp do_call("write_message", %{"text" => text}, c, _) do
    case Desk.write(c.scope, text) do
      {:ok, _} ->
        Desk.step(c.scope, :said, text)
        {:ok, "Sent."}

      other ->
        refused(c, other)
    end
  end

  defp do_call("hand_in", %{"summary" => summary}, c, may) do
    %{issue: issue, prefix: prefix, agent: agent} = c.brief
    message = "#{issue.title}\n\n#{summary}\n\n#{issue.ref}\n"

    with {:ok, change} <- change(c, may, issue, prefix, agent, message),
         {:ok, _} <-
           if(String.trim(summary) == "", do: {:ok, nil}, else: Desk.write(c.scope, summary)),
         {:ok, _} <- Desk.hand_in(c.scope, change) do
      text =
        if change, do: "Handed in commit #{change.commit}", else: "Handed in, without changes"

      Desk.step(c.scope, :did, text)
      :end
    else
      {:error, text} when is_binary(text) -> {:ok, text}
      other -> refused(c, other)
    end
  end

  defp do_call("give_back", %{"reason" => reason}, c, _) do
    case Desk.give_back(c.scope, reason) do
      {:ok, _} ->
        Desk.step(c.scope, :did, "Gave the issue back")
        :end

      other ->
        refused(c, other)
    end
  end

  # What commands left behind doesn't count for someone who can't change files.
  defp change(_, %{files: false}, _, _, _, _), do: {:ok, nil}

  defp change(c, _, issue, prefix, agent, message),
    do: Project.hand_in(c.box, c.home, issue, prefix, agent, message)

  defp refused(c, {:error, reason}) do
    if Desk.alive?(c.scope), do: {:ok, "That didn't work: #{why(reason)}"}, else: :end
  end

  defp why(:forbidden), do: "you aren't allowed to."

  defp why(%Ecto.Changeset{errors: errors}),
    do: Enum.map_join(errors, ", ", fn {_, {t, _}} -> t end)

  defp why(reason), do: inspect(reason)

  ## Helpers

  # With a list of commands there is no shell, which could run something else as well.
  defp words(command, :any), do: {:ok, ["sh", "-c", command]}

  defp words(command, list) do
    words = OptionParser.split(command)
    if words != [] and Desk.allowed?(list, words), do: {:ok, words}, else: :error
  rescue
    # A quote without its end.
    _ -> :error
  end

  defp within(%{"path" => path}) when path not in ["", "."], do: [path]
  defp within(_), do: []

  defp write(c, path, text) do
    script = ~S|mkdir -p -- "$(dirname -- "$1")" && cat > "$1"|
    quick(c, ["sh", "-c", script, "sh", path], input: text)
  end

  defp quick(c, command, opts \\ []),
    do: Sandbox.run(c.box, c.copy, command, Keyword.put(opts, :timeout, @quick))

  defp answer({:ok, 0, ""}, nothing), do: {:ok, nothing}
  defp answer({:ok, 0, output}, _), do: {:ok, output}
  defp answer({:ok, status, output}, _), do: {:ok, "#{output}\n[It ended with #{status}]"}
  defp answer({:error, :timeout}, _), do: {:ok, "It took too long and was stopped."}

  defp difference(old, new) do
    lines = fn text, sign -> text |> String.split("\n") |> Enum.map_join("\n", &(sign <> &1)) end
    lines.(old, "-") <> "\n" <> lines.(new, "+")
  end
end
