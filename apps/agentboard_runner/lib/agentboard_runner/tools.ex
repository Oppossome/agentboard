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

  @reads ~w(list_files read_file search)
  @writes ~w(write_file edit_file)
  # Whoever checks work ends with one of these, and whoever does it with one of those.
  @checks ~w(show_changes approve send_back pass_on)
  @works ~w(write_message tick hand_in give_back)
  # And these end the others.
  @ends %{
    "answer" => :advise,
    "leave_to_a_person" => :advise,
    "speak" => :turn,
    "propose_result" => :turn,
    "agree" => :turn,
    "let_a_person_decide" => :turn,
    "speak_up" => :listen,
    "stay_silent" => :listen
  }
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
      may = %{may | delegate: may.delegate and c.brief.helpers != []}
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
      member: text.("Who should do it, if it has to be someone in particular. One of workers")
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

  # The same, for other agents.
  defp type("parts") do
    list = type("issues")

    more = %{
      member: %{type: "string", description: "The name of the agent that does it. One of helpers"},
      dollars: %{
        type: "number",
        description: "What it can spend on this, from your own money. What's left comes back"
      }
    }

    items = %{
      list.items
      | properties: Map.merge(list.items.properties, more),
        required: ["title", "text", "member", "dollars"]
    }

    %{list | items: items}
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
      {"hand_over",
       "Hands parts of this issue to other agents, which start at once. You keep the issue. Your work stops here and goes on when all parts are finished, with what they made in your copy.",
       [
         {"why", "string", "Why like this, and what is left for you, short and plain"},
         {"issues", "parts",
          "One or more. Each gets its own checks. They start from the main branch and don't see your copy or this issue, so write down all they need"}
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
          "The name of a person or an agent in workers who knows this best. Ask an agent about the code or about what it worked on. It sees the project and what was handed in, but not your copy, so put what it needs in why. Ask a person what they want. Without a name, whoever gave you this work is asked"}
       ]},
      {"call_meeting",
       "Calls a meeting with other agents about this issue, when one answer isn't enough: there is more than one good way, or you disagree with what was found. Agents speak one after the other until all want the same. Your work stops here and goes on with the results.",
       [
         {"title", "string", "What it should settle, in a few words"},
         {"why", "string", "What they need to know. They don't see your copy of the project"},
         {"agenda", "list", "Up to 10 questions, each with one result. Few are better"},
         {"with", "list", "The names of those who should come, at least one other agent"}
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
  defp allowed?("run", may), do: may.commands not in [:none, []] or may.once != []
  defp allowed?("show_changes", may), do: may.compare? and may.files == :read
  defp allowed?("call_meeting", may), do: may.meet
  defp allowed?(name, may) when is_map_key(@ends, name), do: @ends[name] == may.kind
  defp allowed?("hand_over", may), do: may.delegate
  defp allowed?("tick", may), do: may.kind == :work and may.checklist?
  defp allowed?("propose_split", may), do: may.kind in [:work, :plan]
  defp allowed?(name, may) when name in @checks, do: may.kind == :review
  defp allowed?(name, may) when name in @works, do: may.kind == :work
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

      {:error, text} when is_binary(text) ->
        {:ok, text}

      other ->
        refused(c, other)
    end
  end

  defp do_call("hand_over", %{"why" => why, "issues" => parts}, c, _) do
    case Desk.hand_over(c.scope, parts) do
      {:ok, made} ->
        titles = Enum.map_join(made, "\n", &"- #{&1.ref}: #{&1.title}")
        Desk.step(c.scope, :did, "Handed over #{length(made)} parts", why <> "\n\n" <> titles)
        :end

      {:error, text} when is_binary(text) ->
        {:ok, text}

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

  # `Agentboard.Desk` refuses what isn't asked any more, such as a review of an old commit.
  defp ended(c, refused, _, _) when elem(refused, 0) == :error, do: refused(c, refused)

  defp ended(c, _, text, details) do
    Desk.step(c.scope, :did, text, details)
    :end
  end

  defp ask(c, question) do
    case Desk.ask(c.scope, question) do
      {:ok, _} ->
        Desk.step(c.scope, :did, "Asked: " <> question.text, question.why)
        :end

      other ->
        refused(c, other)
    end
  end

  # What commands left behind doesn't count for someone who can't change files.
  defp change(_, %{files: files}, _, _, _, _) when files != :change, do: {:ok, nil}

  defp change(c, _, issue, prefix, agent, message),
    do: Project.hand_in(c.box, c.home, issue, prefix, agent, message)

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
