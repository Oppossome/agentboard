defmodule Agentboard.Spaces.Settings do
  @moduledoc """
  The rules of a space and its workflow, stored as one versioned row. A key that
  isn't known here is refused, when saving and when loading: otherwise a typo could
  quietly turn off a rule. Each milestone adds the settings it uses.

  `update/2` changes the rules. The workflow has checks of its own, so only
  `Agentboard.Workflows` changes that.
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, except: [update: 2, update: 3]
  alias Agentboard.{Repo, Workflow}

  @primary_key false
  embedded_schema do
    field :access, Ecto.Enum, values: [:open, :by_request, :private], default: :open
    # Whether the ones whose role allows it can skip a review here.
    field :skip_review, :boolean, default: true
    # What agents may do in their copy of the project, if their job allows it.
    field :files, :boolean, default: true
    field :commands, Ecto.Enum, values: [:any, :list, :none], default: :any
    # Each is a program and its arguments, with one space between them.
    field :command_list, {:array, :string}, default: []
    # How many dollars all agents here can spend together in a day.
    field :money, :integer, default: 20
    # Runs the tests of the project. Nothing is tested without one.
    field :tests, :string, default: ""
    # An issue touches logins or permissions if a path it changes has one of these in it.
    field :touch, {:array, :string},
      default: ~w(login logout password passwd permission session secret oauth auth/ auth.)

    # After so many hours without an answer, what an agent recommends counts. Never with 0.
    field :answer_hours, :integer, default: 4
    # How often an agent speaks up in a day, in the chats that allow it. Never with 0.
    field :speak, :integer, default: 3
    # How many times work can be handed on from agent to agent. Not at all with 0.
    field :deep, :integer, default: 2
    # Whether the pages that agents publish can run scripts here.
    field :scripts, :boolean, default: true
    field :workflow, :any, virtual: true
  end

  @rules [
    :access,
    :skip_review,
    :files,
    :commands,
    :command_list,
    :money,
    :tests,
    :touch,
    :answer_hours,
    :speak,
    :deep,
    :scripts
  ]
  @most_commands 100

  @doc "Changes rules, or explains what is wrong with the new ones."
  def update(%__MODULE__{} = settings, attrs) when is_map(attrs) do
    known = Enum.map(@rules, &to_string/1)
    unknown = attrs |> Map.keys() |> Enum.map(&to_string/1) |> Enum.reject(&(&1 in known))

    changeset =
      settings
      |> cast(attrs, @rules, empty_values: [])
      |> validate_required(@rules -- [:command_list, :tests, :touch])
      |> validate_number(:money, greater_than_or_equal_to: 0, less_than_or_equal_to: 100_000)
      |> update_change(:command_list, &tidy/1)
      |> validate_length(:command_list, max: @most_commands)
      |> update_change(:tests, &line/1)
      |> validate_length(:tests, max: 500)
      |> update_change(:touch, &words/1)
      |> validate_length(:touch, max: @most_commands)
      |> validate_number(:answer_hours, greater_than_or_equal_to: 0, less_than_or_equal_to: 168)
      |> validate_number(:speak, greater_than_or_equal_to: 0, less_than_or_equal_to: 50)
      |> validate_number(:deep, greater_than_or_equal_to: 0, less_than_or_equal_to: 10)

    unknown
    |> Enum.reduce(changeset, &add_error(&2, :base, "unknown setting: #{&1}"))
    |> apply_action(:update)
  end

  # So that a command is found however many spaces someone typed.
  defp tidy(commands) do
    for(c <- commands || [], c = String.slice(command(String.split(c)), 0, 200), c != "", do: c)
    |> Enum.uniq()
  end

  defp line(text), do: (text || "") |> String.replace(~r|\s*\n\s*|, " ") |> String.trim()

  defp words(words) do
    for(w <- words || [], w = w |> String.trim() |> String.downcase(), w != "", do: w)
    |> Enum.map(&String.slice(&1, 0, 100))
    |> Enum.uniq()
  end

  @doc "A program and its arguments, the way the list has them."
  def command(words), do: Enum.join(words, " ")

  @doc "Reads stored settings. Raises if they aren't valid."
  def load!(stored) do
    {workflow, rules} = Map.pop!(stored, "workflow")

    case update(%__MODULE__{workflow: Workflow.load!(workflow)}, rules) do
      {:ok, settings} -> settings
      {:error, changeset} -> raise ArgumentError, "invalid settings: #{inspect(changeset.errors)}"
    end
  end

  def dump(%__MODULE__{} = settings),
    do: Map.put(rules(settings), "workflow", Workflow.dump(settings.workflow))

  defp rules(settings),
    do: Map.new(@rules, &{to_string(&1), stored(Map.fetch!(settings, &1))})

  defp stored(list) when is_list(list), do: list
  defp stored(value), do: to_string(value)

  # Each rule that differs, with its old and new value, for the event.
  defp differences(old, new) do
    {old, new} = {rules(old), rules(new)}
    for {key, value} <- new, old[key] != value, do: %{field: key, old: old[key], new: value}
  end

  @doc "The settings of a space that count now, and their version."
  def newest(space) do
    row =
      Repo.one!(from s in of_space(space.id), order_by: [desc: s.version], limit: 1)

    {load!(row.settings), row.version}
  end

  @doc "The settings of a space as they were in this version."
  def at_version(space_id, version) do
    load!(Repo.one!(from s in of_space(space_id), where: s.version == ^version).settings)
  end

  defp of_space(space_id) do
    from s in "space_settings",
      where: s.space_id == type(^space_id, :binary_id),
      select: %{settings: type(s.settings, :map), version: s.version}
  end

  @doc """
  Saves changed rules as the version after the one that `newest/1` returned, inside
  `Agentboard.Events.Log`. Returns `{:ok, event}`, or `:unchanged` if nothing differs.
  """
  def save_rules(space, {old, version}, new, by),
    do: save(space, version, new, by, "settings.changed", differences(old, new), %{})

  @doc "The same for a changed workflow. `more` goes into the event too."
  def save_workflow(space, {old, version}, workflow, by, more \\ %{}) do
    changes = Workflow.differences(old.workflow, workflow)
    save(space, version, %{old | workflow: workflow}, by, "workflow.changed", changes, more)
  end

  defp save(_space, _version, _new, _by, _kind, [], _more), do: :unchanged

  defp save(space, version, new, by, kind, changes, more) do
    insert(space, version + 1, new, by)
    {:ok, {by.id, kind, Map.merge(more, %{"version" => version + 1, "changes" => changes})}}
  end

  @doc "Saves settings as this version, for a new space."
  def insert(space, version, %__MODULE__{} = settings, by) do
    Repo.insert_all("space_settings", [
      %{
        space_id: Ecto.UUID.dump!(space.id),
        version: version,
        settings: dump(settings),
        by_id: Ecto.UUID.dump!(by.id),
        inserted_at: DateTime.utc_now()
      }
    ])
  end
end
