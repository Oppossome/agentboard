defmodule Agentboard.Workflow do
  @moduledoc """
  The stages that an issue goes through, and the automations between them. This
  module only calculates. `Agentboard.Workflows` reads and saves them.

  `check/2` refuses a workflow in which an issue could get stuck. It has one start
  and one end, a pass only leads forward, and a fail only leads back to a stage
  where someone works. So passing always ends at the end.

  The owner can require that a person checks security or data work. `check/2` then
  refuses a workflow that has a way around it, and `keep_safe/2` adds what is missing.
  """
  alias Agentboard.Workflow.{Automation, Stage}

  defstruct stages: [], automations: []

  @type t :: %__MODULE__{stages: [Stage.t()], automations: [Automation.t()]}

  @kinds ~w(feature chore data security)
  @strict ~w(security data)
  @conditions ["" | @kinds] ++ ["touch"]
  @most_stages 20
  @most_automations 50
  @name_length 24
  @text_length 2000
  @most_failures 5
  @most_asked 500

  @doc "The kinds of work."
  def kinds, do: @kinds
  @doc "The kinds that the owner can reserve for a person's check."
  def strict_kinds, do: @strict
  def most_failures, do: @most_failures
  @doc "How long the question of an automation can be."
  def most_asked, do: @most_asked

  ## Ready-made

  @doc "The names of the ready-made workflows. The first is the usual one."
  def ready_made do
    [
      "Build and review",
      "A person approves everything",
      "Design first",
      "One approval",
      "Writing",
      "No review"
    ]
  end

  @doc "A ready-made workflow, or `nil`."
  def ready_made(name) do
    case name do
      "Build and review" ->
        new([build(), review("done"), final()], safe() ++ [only_tests(), tell("review")])

      "A person approves everything" ->
        new([build(), review("final"), final()], [tell("final")])

      "Design first" ->
        new(
          [
            agent(
              work("design", "Design", "agree", "Show the idea before anything is built."),
              "Designer"
            ),
            person(
              "agree",
              "Design approval",
              "build",
              "design",
              "Is this the right thing to build?"
            ),
            agent(
              work("build", "Building", "review", "Build the design that was approved."),
              "Engineer"
            ),
            review("done"),
            final()
          ],
          safe()
        )

      "One approval" ->
        new([
          agent(work("build", "In progress", "final", ""), "Engineer"),
          person("final", "Approval", "done", "build", "Is this finished?")
        ])

      "Writing" ->
        new([
          work("draft", "Draft", "facts", ""),
          %Stage{
            review("edit")
            | id: "facts",
              name: "Fact check",
              fail: "draft",
              tests: false,
              text: "Check every claim, and link to where it comes from."
          },
          work("edit", "Edit", "publish", ""),
          person("publish", "Publish", "done", "edit", "Is this ready for readers?")
        ])

      "No review" ->
        new([agent(work("build", "In progress", "done", ""), "Engineer")])

      _ ->
        nil
    end
  end

  defp new(stages, automations \\ []) do
    ready = %Stage{id: "ready", name: "Ready", type: :wait}
    done = %Stage{id: "done", name: "Done", type: :done}
    %__MODULE__{stages: [ready | stages] ++ [done], automations: automations}
  end

  defp work(id, name, pass, text),
    do: %Stage{id: id, name: name, type: :work, pass: pass, text: text}

  defp agent(stage, job), do: %{stage | who: :agent, job: job}

  defp person(id, name, pass, fail, text) do
    %Stage{id: id, name: name, type: :check, who: :person, pass: pass, fail: fail, text: text}
  end

  defp build do
    text = "Follow the brief. Run the tests before you hand it in."
    "build" |> work("Building", "review", text) |> agent("Engineer")
  end

  defp review(pass) do
    %Stage{
      id: "review",
      name: "Review",
      type: :check,
      who: :agent,
      job: "Reviewer",
      pass: pass,
      fail: "build",
      limit: 3,
      tests: true,
      text:
        "Compare the change with the brief and the checklist. List every problem, not only the first one. Then look past the lines that changed for simplifications across the code: the same thing done in several places, something that exists already, or a different shape that makes several parts shorter. List those too, and say what each one would remove."
    }
  end

  defp final do
    text = "Read the changes and what the earlier review found."
    person("final", "Final review", "done", "build", text)
  end

  defp safe do
    for kind <- ~w(security data touch),
        do: %Automation{on: :pass, at: "review", kind: kind, action: :send, to: "final"}
  end

  defp only_tests, do: %Automation{on: :enter, at: "review", kind: "chore", action: :tests}
  defp tell(at), do: %Automation{on: :wait, at: at, action: :tell}

  @doc "The same workflow, where people do the work of agent roles that aren't among `roles`."
  def with_people(flow, roles) do
    stages =
      for stage <- flow.stages do
        if stage.type == :work and stage.who == :agent and stage.job not in roles,
          do: %{stage | who: :person, job: ""},
          else: stage
      end

    %{flow | stages: stages}
  end

  ## Where an issue goes

  def stage(%__MODULE__{stages: stages}, id), do: Enum.find(stages, &(&1.id == id))

  @doc "Where an issue goes when someone takes it."
  def first_work(flow), do: Enum.find(flow.stages, &(&1.type == :work))

  @doc """
  The automations that fit an issue of this kind, in order. Here and below it can have more
  than one, because one that touches logins is also of the kind that someone chose.
  """
  def automations(flow, on, stage_id, kinds) do
    fit = ["" | List.wrap(kinds)]

    Enum.filter(flow.automations, fn a ->
      a.on == on and a.at == stage_id and not a.off and a.kind in fit
    end)
  end

  @doc "The stage after this one, and the automation that decided it, if any. The first that fits counts."
  def onward(flow, stage, kind, result) when result in [:pass, :fail] do
    case Enum.find(automations(flow, result, stage.id, kind), &(&1.action == :send)) do
      nil -> {stage(flow, Map.fetch!(stage, result)), nil}
      automation -> {stage(flow, automation.to), automation}
    end
  end

  @doc "The stages of an issue that passes everything, starting with `stage`."
  def path(_flow, %Stage{type: :done} = stage, _kind), do: [stage]

  def path(flow, stage, kind) do
    {next, _} = onward(flow, stage, kind, :pass)
    [stage | path(flow, next, kind)]
  end

  @doc """
  The stage where a person checks finished work of this kind, or `nil` if it can
  end without one. A check that more work follows doesn't count, because nobody
  would look at that work.
  """
  def person_check(flow, kind) do
    checks = for %{type: :work} = stage <- flow.stages, do: last_person_check(flow, stage, kind)
    if checks != [] and Enum.all?(checks), do: hd(checks)
  end

  defp last_person_check(flow, stage, kind) do
    flow
    |> path(stage, kind)
    |> Enum.reverse()
    |> Enum.take_while(&(&1.type != :work))
    |> Enum.find(&person_check?/1)
  end

  @doc """
  Whether this kind of work is done from here on without a person or more work. After
  more work there is a new version, which the workflow brings to a person again.
  """
  def unseen_to_end?(flow, stage, kind),
    do: not Enum.any?(path(flow, stage, kind), &(&1.type == :work or person_check?(&1)))

  defp person_check?(stage), do: stage.type == :check and stage.who == :person

  @doc "Whether a person checks every issue of this kind."
  def safe?(flow, kind), do: person_check(flow, kind) != nil

  @doc "Whether an automation can't be turned off, because of what the owner requires."
  def needed?(flow, index, required) do
    without = %{flow | automations: List.delete_at(flow.automations, index)}
    Enum.any?(required, &(safe?(flow, &1) and not safe?(without, &1)))
  end

  @doc "Adds a check by a person wherever one is required and missing."
  def keep_safe(flow, required) do
    Enum.reduce(required, flow, fn kind, flow ->
      unsafe =
        for %{type: :work} = stage <- flow.stages,
            !last_person_check(flow, stage, kind),
            do: stage

      case unsafe do
        [] ->
          flow

        _ ->
          {flow, final} = with_final(flow)

          ends =
            for stage <- unsafe, uniq: true, do: flow |> path(stage, kind) |> Enum.at(-2)

          new =
            for stage <- ends,
                do: %Automation{on: :pass, at: stage.id, kind: kind, action: :send, to: final.id}

          others =
            Enum.reject(flow.automations, fn a ->
              a.on == :pass and a.kind == kind and a.action == :send and
                Enum.any?(ends, &(&1.id == a.at))
            end)

          %{flow | automations: new ++ others}
      end
    end)
  end

  # The last stage before the end, if a person checks there. Otherwise a new one.
  defp with_final(flow) do
    last = Enum.at(flow.stages, -2)

    if person_check?(last) do
      {flow, last}
    else
      final = %{
        final()
        | id: free_id(flow, "final"),
          name: free_name(flow, "Final review"),
          fail: first_work(flow).id
      }

      {%{flow | stages: List.insert_at(flow.stages, -2, final)}, final}
    end
  end

  defp free_id(flow, id), do: free(id, &stage(flow, &1), &"#{id}-#{&1}")

  defp free_name(flow, name),
    do:
      free(
        name,
        fn n -> Enum.any?(flow.stages, &(fold(&1.name) == fold(n))) end,
        &"#{name} #{&1}"
      )

  defp free(wanted, taken?, other) do
    [wanted]
    |> Stream.concat(Stream.map(Stream.iterate(2, &(&1 + 1)), other))
    |> Enum.find(&(!taken?.(&1)))
  end

  ## Checking

  @doc """
  Says `:ok`, or what is wrong, as a list of:

    * `:ends` - it has to start with Ready and end with Done
    * `:no_work` - nobody works anywhere
    * `:too_many`
    * `{:name, name}` - empty, too long, or used twice
    * `{:pass, name}` - it doesn't lead to a later stage
    * `{:fail, name}` - it doesn't lead back to a stage where someone works
    * `{:limit, name}`, `{:who, name}`
    * `{:automation, number}` - it leads the wrong way, or can't happen
    * `{:needs_person, kind}` - the owner requires a person, and there is a way around
  """
  def check(%__MODULE__{} = flow, required \\ []) do
    problems = Enum.concat([ends(flow), names(flow), stages(flow), automation_problems(flow)])

    problems =
      if problems == [],
        do: for(kind <- required, not safe?(flow, kind), do: {:needs_person, kind}),
        else: problems

    if problems == [], do: :ok, else: {:error, problems}
  end

  defp ends(flow) do
    ids = Enum.map(flow.stages, & &1.id)

    middle = flow.stages |> Enum.drop(1) |> Enum.drop(-1)

    ends? =
      match?([%{id: "ready", type: :wait} | _], flow.stages) and
        match?(%{id: "done", type: :done}, List.last(flow.stages)) and
        Enum.all?(middle, &(&1.type in [:work, :check]))

    Enum.concat([
      if(ends? and ids == Enum.uniq(ids), do: [], else: [:ends]),
      if(Enum.any?(middle, &(&1.type == :work)), do: [], else: [:no_work]),
      if(
        length(ids) > @most_stages + 1 or length(flow.automations) > @most_automations,
        do: [:too_many],
        else: []
      )
    ])
  end

  defp names(flow) do
    names = Enum.map(flow.stages, &fold(&1.name))
    twice = names -- Enum.uniq(names)

    for stage <- flow.stages,
        fold(stage.name) == "" or String.length(stage.name) > @name_length or
          fold(stage.name) in twice or String.length(stage.text) > @text_length,
        do: {:name, stage.name}
  end

  defp fold(name), do: name |> String.trim() |> String.downcase()

  defp stages(flow) do
    order = order(flow)

    Enum.flat_map(flow.stages, fn stage ->
      here = order[stage.id]

      Enum.concat([
        if(pass_ok?(stage, here, order), do: [], else: [{:pass, stage.name}]),
        if(fail_ok?(flow, stage, here, order), do: [], else: [{:fail, stage.name}]),
        if(who_ok?(stage), do: [], else: [{:who, stage.name}]),
        if(limit_ok?(stage), do: [], else: [{:limit, stage.name}])
      ])
    end)
  end

  defp order(flow), do: flow.stages |> Enum.with_index() |> Map.new(fn {s, i} -> {s.id, i} end)

  defp pass_ok?(%{type: type, pass: pass}, here, order) when type in [:work, :check],
    do: is_map_key(order, pass) and order[pass] > here

  defp pass_ok?(stage, _here, _order), do: stage.pass == nil

  defp fail_ok?(flow, %{type: :check, fail: fail}, here, order),
    do: is_map_key(order, fail) and order[fail] < here and stage(flow, fail).type == :work

  defp fail_ok?(_flow, stage, _here, _order), do: stage.fail == nil

  defp who_ok?(%{who: :agent, job: job, type: type}) when type in [:work, :check],
    do: String.trim(job) != "" and String.length(job) <= 40

  defp who_ok?(%{who: who}), do: who == :person

  defp limit_ok?(%{type: :check, who: :agent, limit: limit}),
    do: is_integer(limit) and limit in 1..@most_failures

  defp limit_ok?(_), do: true

  defp automation_problems(flow) do
    order = order(flow)

    for {a, i} <- Enum.with_index(flow.automations, 1),
        not automation_ok?(a, flow, stage(flow, a.at), order),
        do: {:automation, i}
  end

  defp automation_ok?(_, _, nil, _), do: false
  defp automation_ok?(%{kind: kind}, _, _, _) when kind not in @conditions, do: false
  defp automation_ok?(_, _, %{type: :done}, _), do: false

  defp automation_ok?(%{action: action} = a, _, at, _) when action in [:ask, :meet],
    do:
      a.to == nil and String.trim(a.text) != "" and String.length(a.text) <= @most_asked and
        String.length(a.job) <= 40 and escalates?(a.on, at)

  defp automation_ok?(%{job: job, text: text}, _, _, _) when job != "" or text != "", do: false
  defp automation_ok?(%{on: :stuck}, _, _, _), do: false

  defp automation_ok?(%{action: :send, on: :pass} = a, _flow, at, order),
    do: at.type in [:work, :check] and is_map_key(order, a.to) and order[a.to] > order[a.at]

  defp automation_ok?(%{action: :send, on: :fail} = a, flow, at, order) do
    at.type == :check and is_map_key(order, a.to) and order[a.to] < order[a.at] and
      stage(flow, a.to).type == :work
  end

  defp automation_ok?(%{action: :send}, _, _, _), do: false
  defp automation_ok?(%{to: to}, _, _, _) when to != nil, do: false

  defp automation_ok?(%{action: :tests, on: on}, _, at, _),
    do: on == :enter and at.type == :check and at.who == :agent

  defp automation_ok?(%{action: :tell, on: :wait}, _, _, _), do: true
  defp automation_ok?(%{action: :tell, on: :fail}, _, at, _), do: at.type == :check
  defp automation_ok?(%{action: :tell}, _, at, _), do: at.type in [:work, :check]
  defp automation_ok?(_, _, _, _), do: false

  @doc """
  Whether an automation can ask someone or call a meeting on this, at this stage. There has
  to be someone whose work waits for what comes of it.
  """
  def escalates?(on, %{type: type}) when on in [:enter, :wait], do: type in [:work, :check]
  def escalates?(:fail, %{type: type}), do: type == :check
  def escalates?(:stuck, %{type: type, who: who}), do: type == :check and who == :agent
  def escalates?(_, _), do: false

  ## Changing. Each gives a workflow that `check/2` still has to look at.

  @doc "Changes the name, the text, who does it, where it leads or the limit of a stage."
  def change_stage(flow, id, changes) do
    changes = Map.take(changes, [:name, :text, :who, :job, :pass, :fail, :limit, :tests])

    stages =
      Enum.map(flow.stages, &if(&1.id == id, do: tidy(Map.merge(&1, changes)), else: &1))

    # Only an agent's check has test runs and can fail too often, so a person ends those.
    agent? = match?(%{who: :agent}, Enum.find(stages, &(&1.id == id)))
    drop? = &((&1.action == :tests or &1.on == :stuck) and &1.at == id and not agent?)

    %{flow | stages: stages, automations: Enum.reject(flow.automations, drop?)}
  end

  # An agent's check needs a limit, and only agents have a role.
  defp tidy(%{type: :check, who: :agent} = stage), do: %{stage | limit: stage.limit || 3}
  defp tidy(%{who: :agent} = stage), do: stage
  defp tidy(stage), do: %{stage | job: "", limit: nil, tests: false}

  @doc """
  Adds a stage after another one, which leads to it from now on. `what` is `:work`,
  or a check by a `:person` or an `:agent`.
  """
  def add_stage(flow, after_id, what, name, text) do
    at = Enum.find_index(flow.stages, &(&1.id == after_id))
    before = if at, do: Enum.at(flow.stages, at)
    earlier = if at, do: flow.stages |> Enum.take(at + 1) |> Enum.filter(&(&1.type == :work))

    cond do
      before == nil or before.type == :done ->
        {:error, [:ends]}

      what != :work and earlier == [] ->
        {:error, [:nothing_to_check]}

      true ->
        id = free_id(flow, "s" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower))
        pass = before.pass || Enum.at(flow.stages, at + 1).id
        stage = %Stage{id: id, name: String.trim(name), text: text, type: :work, pass: pass}

        stage =
          case what do
            :work -> stage
            :person -> %{stage | type: :check, who: :person, fail: List.last(earlier).id}
            :agent -> %{check_by_agent(stage) | fail: List.last(earlier).id}
          end

        stages =
          flow.stages
          |> List.insert_at(at + 1, stage)
          |> List.update_at(at, &if(&1.pass, do: %{&1 | pass: id}, else: &1))

        {:ok, %{flow | stages: stages}, id}
    end
  end

  defp check_by_agent(stage),
    do: %{stage | type: :check, who: :agent, job: "Reviewer", limit: 3, tests: true}

  @doc "Moves a stage one place to the left (-1) or to the right (1)."
  def move_stage(flow, id, by) when by in [-1, 1] do
    from = Enum.find_index(flow.stages, &(&1.id == id))
    to = from && from + by

    if from in [nil, 0, length(flow.stages) - 1] or to in [0, length(flow.stages) - 1] do
      {:error, [:ends]}
    else
      stages = flow.stages |> List.delete_at(from) |> List.insert_at(to, stage(flow, id))
      {:ok, %{flow | stages: stages}}
    end
  end

  @doc """
  Removes a stage. What led to it leads to where it led, and what failed back to it
  goes to the first stage where someone works.
  """
  def remove_stage(flow, id) do
    removed = stage(flow, id)

    if removed == nil or removed.type in [:wait, :done] do
      {:error, [:ends]}
    else
      stages = Enum.reject(flow.stages, &(&1.id == id))
      first = Enum.find(stages, &(&1.type == :work))

      stages =
        for s <- stages do
          s = if s.pass == id, do: %{s | pass: removed.pass}, else: s
          if s.fail == id, do: %{s | fail: first && first.id}, else: s
        end

      automations = Enum.reject(flow.automations, &(id in [&1.at, &1.to]))
      {:ok, %{flow | stages: stages, automations: automations}}
    end
  end

  @doc "Adds an automation before the others."
  def add_automation(flow, %Automation{} = new) do
    if Enum.any?(flow.automations, &(%{&1 | off: false} == new)),
      do: {:error, [:there_already]},
      else: {:ok, %{flow | automations: [new | flow.automations]}}
  end

  def switch_automation(flow, index, on?) do
    %{flow | automations: List.update_at(flow.automations, index, &%{&1 | off: not on?})}
  end

  def remove_automation(flow, index),
    do: %{flow | automations: List.delete_at(flow.automations, index)}

  @doc "What differs, for the event. Each has the stage, the field, and its old and new value."
  def differences(old, new) do
    gone = for s <- old.stages, !stage(new, s.id), do: %{"removed" => s.name}
    added = for s <- new.stages, !stage(old, s.id), do: %{"added" => s.name}

    changed =
      for s <- new.stages,
          before = stage(old, s.id),
          field <- [:name, :text, :who, :job, :pass, :fail, :limit, :tests],
          Map.get(before, field) != Map.get(s, field) do
        %{
          "stage" => s.name,
          "field" => to_string(field),
          "old" => in_words(old, field, Map.get(before, field)),
          "new" => in_words(new, field, Map.get(s, field))
        }
      end

    both = fn flow, other -> for s <- flow.stages, stage(other, s.id), do: s.id end
    moved = if both.(old, new) == both.(new, old), do: [], else: [%{"field" => "order"}]

    automations =
      if old.automations == new.automations,
        do: [],
        else: [
          %{
            "field" => "automations",
            "old" => length(Enum.reject(old.automations, & &1.off)),
            "new" => length(Enum.reject(new.automations, & &1.off))
          }
        ]

    gone ++ added ++ changed ++ moved ++ automations
  end

  defp in_words(flow, field, id) when field in [:pass, :fail] and id != nil,
    do: stage(flow, id).name

  defp in_words(_flow, _field, value) when is_atom(value) and value not in [nil, true, false],
    do: to_string(value)

  defp in_words(_flow, _field, value), do: value

  ## Storing

  def dump(%__MODULE__{} = flow) do
    %{
      "stages" => Enum.map(flow.stages, &dump_struct/1),
      "automations" => Enum.map(flow.automations, &dump_struct/1)
    }
  end

  defp dump_struct(struct) do
    for {key, value} <- Map.from_struct(struct), into: %{} do
      value = if is_atom(value) and value not in [nil, true, false], do: "#{value}", else: value
      {to_string(key), value}
    end
  end

  @words %{
    type: [:wait, :work, :check, :done],
    who: [:person, :agent],
    on: [:pass, :fail, :enter, :wait, :stuck],
    action: [:send, :tell, :tests, :ask, :meet]
  }

  @doc "Reads a stored workflow. Raises if something in it isn't known, as that could hide a rule."
  def load!(%{"stages" => stages, "automations" => automations} = stored)
      when map_size(stored) == 2 do
    %__MODULE__{
      stages: Enum.map(stages, &load_struct!(Stage, &1)),
      automations: Enum.map(automations, &load_struct!(Automation, &1))
    }
  end

  defp load_struct!(module, stored) do
    fields = module.__struct__() |> Map.from_struct() |> Map.keys() |> Map.new(&{"#{&1}", &1})

    values =
      for {key, value} <- stored do
        field = Map.fetch!(fields, key)
        {field, load_value!(@words[field], value)}
      end

    struct!(module, values)
  end

  defp load_value!(nil, value), do: value
  defp load_value!(words, value), do: Enum.find(words, &("#{&1}" == value)) || raise(KeyError)
end
