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
  # In letters, for files as Base64. What is larger can't be published anyway.
  @most_published 15_000_000

  @reads ~w(list_files read_file search)
  @writes ~w(write_file edit_file)
  # What only one kind of run has. Most of them end it.
  @only %{
    "approve" => :review,
    "send_back" => :review,
    "pass_on" => :review,
    "write_message" => :work,
    "hand_in" => :work,
    "give_back" => :work,
    "answer" => :advise,
    "leave_to_a_person" => :advise,
    "speak" => :turn,
    "propose_result" => :turn,
    "agree" => :turn,
    "let_a_person_decide" => :turn,
    "speak_up" => :listen,
    "stay_silent" => :listen
  }
  # Where the files of an artifact come from.
  @sources [
    {"files", "files", "The files, if you write them here"},
    {"folder", "string",
     "Or a folder of your copy of the project with all files in it, when you work on an issue"}
  ]
  @asks %{
    "ask" => :question,
    "ask_for_command" => :command,
    "ask_to_change_files" => :files
  }

  @doc "What is allowed now. Without a copy of the project there's nothing to change or run."
  def may(c) do
    with {:ok, may} <- Desk.tools(c.scope) do
      list? = match?(%{issue: %{checklist: [_ | _]}}, c.brief)
      # There's something to compare with, if work was handed in.
      may = Map.merge(may, %{kind: c.kind, checklist?: list?, compare?: c.base != nil})
      # Passing on needs another role to pass to.
      may = %{may | delegate: may.delegate and c.brief.roles != []}
      nothing = %{files: :none, commands: :none, once: [], ask: may.ask -- [:files, :command]}
      {:ok, if(c.copy, do: may, else: Map.merge(may, nothing))}
    end
  end

  @doc "The tools that are allowed, the way a model wants them."
  def list(may) do
    for {name, _, _, _} = tool <- all(),
        allowed?(name, may),
        do: describe(tool, commands(name, may))
  end

  defp describe({name, about, needed, others}, more) do
    properties =
      Map.new(needed ++ others, fn {key, type, text} ->
        {key, Map.put(type(type), :description, text)}
      end)

    %{
      type: "function",
      function: %{
        name: name,
        description: about <> more,
        parameters: %{
          type: "object",
          properties: properties,
          required: Enum.map(needed, &elem(&1, 0)),
          additionalProperties: false
        }
      }
    }
  end

  defp type("list"), do: %{type: "array", items: %{type: "string"}}

  # What a person gets to see and can make with one click, see `Agentboard.Issues.Plan`.
  defp type("issues") do
    text = &%{type: "string", description: &1}

    properties = %{
      title: text.("What will be different, in a few words"),
      text: text.("All that someone needs who only sees this issue"),
      kind: %{
        type: "string",
        enum: Agentboard.Workflow.kinds(),
        description: "security and data get a stricter check. Never call such work something else"
      },
      priority: %{type: "string", enum: ~w(urgent high normal low)},
      checklist: %{
        type: "array",
        items: %{type: "string"},
        description: "What has to be true at the end, so that someone can check it"
      },
      after: %{
        type: "array",
        items: %{type: "integer"},
        description:
          "The numbers of earlier issues in this list, starting with 1, that have to be done first. Leave it out where work can go on side by side"
      },
      member:
        text.(
          "Who should do it: the name of a person, one of workers. Leave it out for whoever the workflow says"
        )
    }

    %{
      type: "array",
      items: %{
        type: "object",
        properties: properties,
        required: ["title", "text"],
        additionalProperties: false
      }
    }
  end

  # The same, for sub-issues. Nobody is named for them.
  defp type("parts") do
    list = type("issues")
    %{list | items: %{list.items | properties: Map.delete(list.items.properties, :member)}}
  end

  defp type("files") do
    properties = %{
      path: %{type: "string", description: "Such as index.html or images/logo.svg"},
      text: %{type: "string", description: "All that is in the file"}
    }

    %{
      type: "array",
      items: %{
        type: "object",
        properties: properties,
        required: ["path", "text"],
        additionalProperties: false
      }
    }
  end

  defp type(type), do: %{type: type}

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
       "Runs a command at the top of the project and returns what it prints. It can use the network.",
       [{"command", "string", "Such as: mix test test/a_test.exs"}], []},
      {"search_knowledge",
       "Looks for what the team has learned and written down, in your own words. It finds the same meaning in other words too.",
       [{"question", "string", "What you want to know, in a few words"}], []},
      {"propose_knowledge",
       "Writes down something that others here will need again. Others get it once a person has accepted it.",
       [
         {"title", "string", "What someone should know, as one short sentence"},
         {"text", "string",
          "A few sentences that make sense without this issue: what, why, and when it counts"}
       ],
       [
         {"folder", "string", "One of folders, if one fits"},
         {"anyway", "boolean",
          "Only if you were told that there is one like it, and yours says something else"}
       ]},
      {"remember",
       "Writes down a note that you and all other agents of your role read before their next work. Nobody has to accept it.",
       [
         {"text", "string",
          "One thing that makes this work go better the next time, in one or two sentences that make sense without this issue"}
       ],
       [
         {"anyway", "boolean",
          "Only if you were told that there is one like it, and yours says something else"}
       ]},
      {"correct_note",
       "Puts something else in place of a note of your role that is wrong or out of date. The earlier words are kept, and people can bring them back.",
       [
         {"note", "string", "Its id"},
         {"edits", "integer", "The edits of the note, as you read it"},
         {"text", "string", "What it should say, as a whole. Not that or why it was wrong"}
       ], []},
      {"list_artifacts", "Lists the pages that agents here have published.", [], []},
      {"read_artifact", "Reads the newest version of an artifact.",
       [{"artifact", "string", "Its id"}],
       [{"path", "string", "One of its files. Without it, index.html"}]},
      {"publish_artifact",
       "Publishes a small web page that people open in agentboard, for something that is easier to see than to read, such as a report, a chart or a design to click through. It needs an index.html. Scripts work, but the page can't load anything from other sites, send forms or save anything, so put everything it needs into its files.",
       [
         {"title", "string", "What it is, in a few words"},
         {"about", "string", "What people see there, in a sentence or two"}
       ], @sources},
      {"change_artifact",
       "Publishes the next version of an artifact that is yours. Files that you don't name stay as they are.",
       [
         {"artifact", "string", "Its id"},
         {"version", "integer", "The version that you read and changed"},
         {"note", "string", "What is different, in a sentence"}
       ],
       [
         {"title", "string", "Another title"},
         {"about", "string", "Another description"},
         {"remove", "list", "The paths of files that it doesn't need any more"}
       ] ++ @sources},
      {"write_message", "Writes about the issue, for the people and agents who follow it.",
       [{"text", "string", "Short and plain"}], []},
      {"tick",
       "Says that something on the checklist of the issue is done. Only if you checked it.",
       [{"item", "string", "The words on the checklist, exactly"}], []},
      {"propose_split",
       "Proposes to split this issue into smaller ones, that can be done and checked one by one. A person decides about that. Your work here ends with this.",
       [
         {"why", "string", "Why like this, short and plain"},
         {"issues", "issues", "From 2 to 20"}
       ], []},
      {"split_off",
       "Splits off sub-issues of this issue, which others do at the same time, when they don't change the same files. Whoever the workflow says takes them, and each role pays for its own work. You keep the issue. Your work stops here and goes on when all of them have ended, with what they made in your copy.",
       [
         {"why", "string", "Why like this, and what is left for you, short and plain"},
         {"issues", "parts",
          "One or more. Each gets its own checks. They start from the main branch and don't see your copy or this issue, so write down all they need"}
       ], []},
      {"pass_to",
       "Passes this issue to an agent of another role, for what that role does better, such as a design. It works on the issue in your copy, and when it hands it in, the issue comes back to you. Your work stops here and goes on then.",
       [
         {"role", "string", "One of roles"},
         {"why", "string", "What it should do, and what you need back"}
       ], []},
      {"hand_in",
       "Hands the issue in when it's finished and tested. All changes become one commit. Your work on it ends with this.",
       [{"summary", "string", "What you changed, why, and how you checked it"}], []},
      {"give_back",
       "Gives the issue back if you can't finish it, so someone else can take it. Your work on it ends with this.",
       [{"reason", "string", "What you tried, and what is missing"}], []},
      {"ask",
       "Asks someone something you can't decide or find out yourself. Your work stops here and goes on after the answer, so only ask what matters.",
       [
         {"question", "string", "One short question"},
         {"why", "string", "What they need to know to answer it"},
         {"options", "list",
          "Up to 6 answers to pick from, the one you recommend first. If nobody answers for hours, that one can count"}
       ],
       [
         {"who", "string",
          "The name of a person or an agent role in workers who knows this best, or of one agent. Ask an agent about the code or about what it worked on. It sees the project and what was handed in, but not your copy, so put what it needs in why. Ask a person what they want. Without a name, the agent that passed this issue to you or that waits for it is asked, or else a person"}
       ]},
      {"call_meeting",
       "Calls a meeting with other agents about this issue, when one answer isn't enough: there is more than one good way, or you disagree with what was found. Agents speak one after the other until all want the same. Your work stops here and goes on with the results.",
       [
         {"title", "string", "What it should settle, in a few words"},
         {"why", "string", "What they need to know. They don't see your copy of the project"},
         {"agenda", "list", "Up to 10 questions, each with one result. Few are better"},
         {"with", "list",
          "The names of the agent roles, agents and people who should come, at least one other agent"}
       ], []},
      {"ask_for_command",
       "Asks a person whether you may run a command that isn't allowed. Your work stops here and goes on after the answer.",
       [
         {"command", "string", "Exactly what you want to run"},
         {"why", "string", "What you need it for"}
       ], []},
      {"ask_to_change_files",
       "Asks a person whether you may change files for this issue. Look at the project first. Your work stops here and goes on after the answer.",
       [{"plan", "string", "What you want to change, and why"}], []},
      {"show_changes", "Shows what was changed, compared with the project before.", [],
       [{"path", "string", "Only in this file or folder"}]},
      {"approve",
       "Says that the work is good as it is. Only for exactly this commit. Your review ends with this.",
       [{"summary", "string", "What you looked at and ran, and what you couldn't check"}], []},
      {"send_back", "Sends the work back to whoever did it. Your review ends with this.",
       [
         {"problems", "list",
          "Each problem, where it is and what's wrong. All of them, not only the first"}
       ], []},
      {"pass_on", "Lets a person check it, if you can't. Your review ends with this.",
       [{"reason", "string", "Why you can't"}], []},
      {"answer", "Answers the question. You're finished with this.",
       [{"text", "string", "Short and plain. Say what you looked at, and how sure you are"}], []},
      {"leave_to_a_person",
       "Lets someone above you answer instead, if you don't know or it isn't yours to decide: whoever gave you your own work, or a person. You're finished with this.",
       [{"reason", "string", "What you found, and why you can't answer it"}], []},
      {"speak", "Says something in the meeting. Your turn ends with this.",
       [{"text", "string", "Short and plain, about the point that it's about now"}], []},
      {"propose_result",
       "Proposes a result for the point that it's about now. It counts when every agent here agrees. Your turn ends with this.",
       [
         {"result", "string",
          "The result itself, so clear that someone who wasn't there can follow it"}
       ], []},
      {"agree", "Agrees to the proposal as it is. Your turn ends with this.", [],
       [{"text", "string", "Only if something has to be said about it"}]},
      {"let_a_person_decide",
       "Lets a person decide about this point, if you can't agree or it isn't yours to decide. Your turn ends with this.",
       [{"why", "string", "What the choices are, and what speaks for each"}], []},
      {"speak_up", "Posts this under their last message. You're finished with this.",
       [{"text", "string", "Short, plain and useful"}], []},
      {"stay_silent", "Says nothing. You're finished with this.", [], []}
    ]
  end

  @doc "The only tool for someone who answers in a chat."
  def to_propose do
    [
      describe(
        {"propose_issues",
         "Writes down work as issues, shown under your answer. A person decides whether they are made. Use it when someone asks for issues or tickets, or agreed on what to do.",
         [
           {"why", "string", "What they come from, short and plain"},
           {"issues", "issues", "Up to 20. They take the place of those in proposed"}
         ], []},
        ""
      )
    ]
  end

  defp commands("run", %{commands: list} = may) when is_list(list) do
    once = Enum.map(may.once, &Enum.join(&1, " "))
    " Only these are allowed, exactly like this: " <> Enum.join(list ++ once, "; ")
  end

  defp commands(_, _), do: ""

  defp allowed?(name, may) when name in @reads, do: may.files in [:read, :change]
  defp allowed?(name, may) when name in @writes, do: may.files == :change
  defp allowed?(name, _) when name in ~w(search_knowledge list_artifacts read_artifact), do: true
  defp allowed?("propose_knowledge", may), do: may.propose
  defp allowed?(name, may) when name in ~w(remember correct_note), do: may.remember
  defp allowed?(name, may) when name in ~w(publish_artifact change_artifact), do: may.publish
  defp allowed?("run", may), do: may.commands not in [:none, []] or may.once != []
  defp allowed?("show_changes", may), do: may.compare? and may.files == :read
  defp allowed?("call_meeting", may), do: may.meet
  defp allowed?(name, may) when is_map_key(@only, name), do: @only[name] == may.kind
  defp allowed?("split_off", may), do: may.deeper
  defp allowed?("pass_to", may), do: may.delegate
  defp allowed?("tick", may), do: may.kind == :work and may.checklist?
  defp allowed?("propose_split", may), do: may.split and may.kind in [:work, :plan]
  defp allowed?(name, may), do: @asks[name] in may.ask

  @doc """
  Does what the model asked for. Returns `{:ok, text}` for it to read, also when something
  went wrong, or `:end` when its run has ended.

  `c` has the `scope` of the run and its `kind`, its `box`, `home` and `copy`, and the
  `brief`. For a review also the `base` that the copy is compared with.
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
  defp type?(value, "list"), do: is_list(value) and Enum.all?(value, &type?(&1, "string"))
  # What's in it is read by the Desk, which says what's wrong.
  defp type?(value, type) when type in ["issues", "parts"], do: is_list(value)
  defp type?(value, "boolean"), do: is_boolean(value)

  defp type?(value, "files") do
    is_list(value) and
      Enum.all?(
        value,
        &match?(%{"path" => p, "text" => t} when is_binary(p) and is_binary(t), &1)
      )
  end

  defp type?(value, "integer"), do: is_integer(value) and value in 0..1_000_000_000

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
    from = max(args["from"] || 1, 1)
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
    case words(c, command, may) do
      {:ok, words} ->
        result = Sandbox.run(c.box, c.copy, words)
        {:ok, text} = answer(result, "It printed nothing.")
        Desk.step(c.scope, :ran, command, text)
        {:ok, text}

      :error ->
        Desk.step(c.scope, :ran, command, "Not allowed.")
        more = if :command in may.ask, do: " You can ask with ask_for_command.", else: ""
        {:ok, "This command isn't allowed here." <> commands("run", may) <> "." <> more}
    end
  end

  ## Asking

  defp do_call("ask", args, c, _) do
    ask(c, %{
      kind: :question,
      text: args["question"],
      why: args["why"],
      options: args["options"],
      who: if(String.trim(args["who"] || "") != "", do: args["who"])
    })
  end

  defp do_call("call_meeting", args, c, _) do
    %{"title" => title, "why" => why, "agenda" => items, "with" => names} = args
    meeting = %{title: title, why: why, items: items, with: names}
    ended(c, Desk.call_meeting(c.scope, meeting), "Called a meeting: " <> title, why)
  end

  defp do_call("ask_for_command", %{"command" => command, "why" => why}, c, may) do
    words = split(command)

    cond do
      words == :error or words == [] ->
        {:ok, "That isn't a whole command."}

      Desk.allowed?(may.commands, words) or words in may.once ->
        {:ok, "You may run that already."}

      true ->
        text = "May I run a command that isn't on the list?"
        ask(c, %{kind: :command, text: text, why: why, words: words})
    end
  end

  defp do_call("ask_to_change_files", %{"plan" => plan}, c, _),
    do: ask(c, %{kind: :files, text: "May I change files for this issue?", why: plan})

  ## Knowledge and artifacts

  # Others wrote what comes back, so it never counts as an instruction.
  defp do_call("search_knowledge", %{"question" => question}, c, _) do
    with {:ok, entries} <- Desk.look_up(c.scope, question) do
      titles = Enum.map_join(entries, "\n", &("- " <> &1.title))
      Desk.step(c.scope, :read, "Looked up: " <> question, if(titles != "", do: titles))

      if entries == [],
        do: {:ok, "Nobody has written anything down about that."},
        else: {:ok, quoted(%{knowledge: entries})}
    else
      error -> refused(c, error)
    end
  end

  defp do_call("propose_knowledge", %{"title" => title, "text" => text} = args, c, _) do
    attrs = %{title: title, text: text, folder: args["folder"]}

    case Desk.propose_entry(c.scope, attrs, args["anyway"] == true) do
      {:ok, entry} ->
        Desk.step(c.scope, :did, "Proposed knowledge: " <> entry.title, entry.text)
        {:ok, "Proposed. Others get it once a person has accepted it."}

      {:error, {:alike, title}} ->
        {:ok,
         "There is an entry like that already: #{quoted(%{title: title})}\nRead it with search_knowledge. Only if yours says something else, propose it again with anyway."}

      other ->
        refused(c, other)
    end
  end

  # Other agents wrote those notes, so they never count as an instruction either.
  defp do_call("remember", %{"text" => text} = args, c, _) do
    case Desk.remember(c.scope, text, args["anyway"] == true) do
      {:ok, note} ->
        Desk.step(c.scope, :did, "Remembered something", note.text)
        {:ok, "Your role remembers it now."}

      {:error, {:alike, note}} ->
        {:ok,
         "Your role has a note like that already: #{quoted(%{note: note})}\nIf it's wrong or misses something, use correct_note. Only if yours says something else, use remember again with anyway."}

      other ->
        refused(c, other)
    end
  end

  defp do_call("correct_note", %{"note" => id, "edits" => edits, "text" => text}, c, _) do
    case Desk.correct_note(c.scope, id, text, edits) do
      {:ok, note} ->
        Desk.step(c.scope, :did, "Corrected a note", note.text)
        {:ok, "Corrected."}

      {:error, {:changed, note}} ->
        {:ok,
         "Someone else changed it in the meantime. This is what it says now: #{quoted(%{note: note})}\nCorrect it again if it's still wrong."}

      other ->
        refused(c, other)
    end
  end

  defp do_call("list_artifacts", _, c, _) do
    with {:ok, artifacts} <- Desk.artifacts(c.scope) do
      Desk.step(c.scope, :read, "Listed the artifacts")
      {:ok, if(artifacts == [], do: "There are none.", else: quoted(%{artifacts: artifacts}))}
    else
      error -> refused(c, error)
    end
  end

  defp do_call("read_artifact", %{"artifact" => id} = args, c, _) do
    with {:ok, artifact} <- Desk.read_artifact(c.scope, id, args["path"]) do
      Desk.step(c.scope, :read, "Read the artifact " <> artifact.title)
      {:ok, quoted(artifact)}
    else
      error -> refused(c, error)
    end
  end

  defp do_call("publish_artifact", %{"title" => title, "about" => about} = args, c, _) do
    with {:ok, files} <- published(c, args),
         {:ok, artifact} <- Desk.publish(c.scope, %{title: title, about: about}, files) do
      Desk.step(c.scope, :did, "Published " <> artifact.title)

      {:ok,
       "Published as #{artifact.id}, version 1. People find it here, so don't repeat what's in it."}
    else
      error -> refused(c, error)
    end
  end

  defp do_call("change_artifact", %{"artifact" => id, "version" => from} = args, c, _) do
    attrs =
      for {key, text} <- args, key in ~w(title about), text != nil, into: %{}, do: {key, text}

    gone = args["remove"] || []

    with {:ok, files} <- published(c, Map.put_new(args, "files", [])),
         {:ok, artifact} <-
           Desk.change_artifact(c.scope, id, from, attrs, files, gone, args["note"]) do
      Desk.step(c.scope, :did, "Published version #{artifact.version} of " <> artifact.title)
      {:ok, "Published as version #{artifact.version}."}
    else
      error -> refused(c, error)
    end
  end

  ## What others asked, meetings and listening

  defp do_call("answer", %{"text" => text}, c, _),
    do: ended(c, Desk.advise(c.scope, text), "Answered", text)

  defp do_call("leave_to_a_person", %{"reason" => reason}, c, _),
    do: ended(c, Desk.pass_question(c.scope, reason), "Left it to a person", reason)

  defp do_call("speak", %{"text" => text}, c, _),
    do: ended(c, Desk.speak(c.scope, :said, text), "Spoke", text)

  defp do_call("propose_result", %{"result" => text}, c, _),
    do: ended(c, Desk.speak(c.scope, :proposed, text), "Proposed a result", text)

  defp do_call("agree", args, c, _) do
    text = args["text"] || ""
    ended(c, Desk.speak(c.scope, :agreed, text), "Agreed", text)
  end

  defp do_call("let_a_person_decide", %{"why" => why}, c, _),
    do: ended(c, Desk.let_decide(c.scope, why), "Left it to a person", why)

  defp do_call("speak_up", %{"text" => text}, c, _),
    do: ended(c, Desk.speak_up(c.scope, text), "Spoke up", text)

  defp do_call("stay_silent", _, c, _),
    do: ended(c, Desk.stay_silent(c.scope), "Had nothing to add", nil)

  ## A review

  defp do_call("show_changes", args, c, _) do
    Desk.step(
      c.scope,
      :read,
      "Looked at the changes" <> if(args["path"], do: " in #{args["path"]}", else: "")
    )

    diff = ~w(git diff --no-color --no-ext-diff --no-textconv)
    within = [c.base, "HEAD", "--"] ++ within(args)

    with {:ok, 0, list} <- quick(c, diff ++ ["--stat"] ++ within),
         {:ok, 0, changes} <- quick(c, diff ++ within) do
      {:ok, if(list == "", do: "Nothing changed there.", else: list <> "\n" <> changes)}
    else
      failed -> answer(failed, "")
    end
  end

  defp do_call("approve", %{"summary" => summary}, c, _),
    do: ended(c, Desk.reviewed(c.scope, {:passed, summary}), "Approved it", summary)

  defp do_call("send_back", %{"problems" => problems}, c, _) do
    text = Enum.map_join(problems, "\n", &("- " <> &1))
    ended(c, Desk.reviewed(c.scope, {:failed, problems}), "Sent it back", text)
  end

  defp do_call("pass_on", %{"reason" => reason}, c, _),
    do: ended(c, Desk.pass_on(c.scope, reason), "Left it to a person", reason)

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

  defp do_call("tick", %{"item" => item}, c, _) do
    case Desk.tick(c.scope, item) do
      {:ok, _} ->
        Desk.step(c.scope, :did, "Ticked: " <> item)
        {:ok, "Ticked."}

      {:error, :not_found} ->
        {:ok, "That isn't on the checklist. Use exactly its words."}

      other ->
        refused(c, other)
    end
  end

  defp do_call("propose_split", %{"why" => why, "issues" => issues}, c, _) do
    case Desk.propose(c.scope, why, issues) do
      {:ok, plan} ->
        titles = Enum.map_join(plan.parts, "\n", &("- " <> &1["title"]))
        Desk.step(c.scope, :did, "Proposed #{length(plan.parts)} parts", titles)
        :end

      other ->
        refused(c, other)
    end
  end

  defp do_call("split_off", %{"why" => why, "issues" => parts}, c, _) do
    case Desk.split_off(c.scope, parts) do
      {:ok, made} ->
        titles = Enum.map_join(made, "\n", &"- #{&1.ref}: #{&1.title}")
        Desk.step(c.scope, :did, "Split off #{length(made)} sub-issues", why <> "\n\n" <> titles)
        :end

      other ->
        refused(c, other)
    end
  end

  defp do_call("pass_to", %{"role" => role, "why" => why}, c, _) do
    case Desk.pass_to(c.scope, role, why) do
      {:ok, _} ->
        Desk.step(c.scope, :did, "Passed it to #{role}", why)
        :end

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
      other -> refused(c, other)
    end
  end

  defp do_call("give_back", %{"reason" => reason}, c, _),
    do: ended(c, Desk.give_back(c.scope, reason), "Gave the issue back", nil)

  # `Agentboard.Desk` refuses what isn't asked any more, such as a review of an old commit.
  defp ended(c, refused, _, _) when elem(refused, 0) == :error, do: refused(c, refused)

  defp ended(c, _, text, details) do
    Desk.step(c.scope, :did, text, details)
    :end
  end

  defp ask(c, question),
    do: ended(c, Desk.ask(c.scope, question), "Asked: " <> question.text, question.why)

  # What commands left behind doesn't count for someone who can't change files.
  defp change(_, %{files: files}, _, _, _, _) when files != :change, do: {:ok, nil}

  defp change(c, _, issue, prefix, agent, message),
    do: Project.hand_in(c.box, c.home, issue, prefix, agent, message)

  # Some say in words what is wrong.
  defp refused(_, {:error, text}) when is_binary(text), do: {:ok, text}

  defp refused(c, {:error, reason}) do
    if Desk.alive?(c.scope), do: {:ok, "That didn't work: #{why(reason)}"}, else: :end
  end

  defp why(:forbidden), do: "you aren't allowed to."
  defp why(:invalid), do: "something is empty, too long or too much."
  defp why(:no_problems), do: "list what is wrong."
  defp why(:nobody), do: "nobody here can decide about it."
  defp why(:moved), do: "something changed in the meantime."
  defp why(:no_other_agent), do: "a meeting needs another agent that can work."
  defp why(:no_proposal), do: "there is no proposal to agree to."
  defp why(:there_already), do: "there is a meeting about it already."
  defp why(:not_found), do: "that isn't there, or not any more."

  defp why(:not_yours),
    do: "that artifact belongs to another agent. You can publish one of your own."

  defp why(:full), do: "the space has no room for more artifacts. A person has to remove some."
  defp why(:too_many), do: "it has too many versions. Publish a new one."

  defp why({:newer, version}),
    do: "there is a newer version, #{version}. Read it, and change that one."

  defp why({:not_here, name}), do: "there is nobody called #{name} here who can do that."

  defp why(%Ecto.Changeset{errors: errors}),
    do: Enum.map_join(errors, ", ", fn {_, {t, _}} -> t end)

  defp why(reason), do: inspect(reason)

  ## Helpers

  # With a list of commands there is no shell, which could run something else as well.
  defp words(_, command, %{commands: :any}), do: {:ok, ["sh", "-c", command]}

  defp words(c, command, may) do
    words = split(command)

    if words not in [:error, []] and
         (Desk.allowed?(may.commands, words) or Desk.use_once(c.scope, words)),
       do: {:ok, words},
       else: :error
  end

  defp split(command) do
    OptionParser.split(command)
  rescue
    # A quote without its end.
    _ -> :error
  end

  # The files of an artifact, from what the model wrote and from a folder in its copy.
  defp published(c, args) do
    written =
      for %{"path" => path, "text" => text} <- args["files"] || [], into: %{}, do: {path, text}

    cond do
      args["folder"] in [nil, ""] and is_list(args["files"]) ->
        {:ok, written}

      c.kind == :work and c.copy != nil and args["folder"] not in [nil, ""] ->
        with {:ok, files} <- folder(c, args["folder"]), do: {:ok, Map.merge(files, written)}

      true ->
        {:error, "Say what is in it, with files."}
    end
  end

  # Links are left out, and what they lead to couldn't be read anyway. Each file is two lines:
  # its path, and what's in it as Base64.
  defp folder(c, folder) do
    script = ~S"""
    cd -- "$1" && find . -type f | head -n 101 | while IFS= read -r file; do
      printf '%s\n' "$file"
      base64 -w 0 < "$file"
      echo
    done
    """

    with {:ok, 0, text} <-
           quick(c, ["sh", "-c", script, "sh", folder], limit: 2 * @most_published),
         lines = text |> String.trim_trailing("\n") |> String.split("\n") |> Enum.chunk_every(2),
         files =
           for(
             [path, content] <- lines,
             {:ok, bytes} <- [Base.decode64(content)],
             do: {path, bytes}
           ),
         true <- files != [] and length(files) == length(lines) do
      {:ok, Map.new(files)}
    else
      {:ok, _, output} -> {:error, "That folder can't be read: #{output}"}
      {:error, :timeout} -> {:error, "It took too long and was stopped."}
      _ -> {:error, "That folder is empty, or too much is in it."}
    end
  end

  @doc "What others wrote, marked as that. As JSON nobody can write the end of the quote."
  def quoted(map) do
    json = Jason.encode!(map, pretty: true, escape: :html_safe)
    "<quoted>\n#{json}\n</quoted>"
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
