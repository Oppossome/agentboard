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
    field :workflow, :any, virtual: true
  end

  @rules [:access, :skip_review]

  @doc "Changes rules, or explains what is wrong with the new ones."
  def update(%__MODULE__{} = settings, attrs) when is_map(attrs) do
    known = Enum.map(@rules, &to_string/1)
    unknown = attrs |> Map.keys() |> Enum.map(&to_string/1) |> Enum.reject(&(&1 in known))

    changeset =
      settings
      |> cast(attrs, @rules, empty_values: [])
      |> validate_required(@rules)

    unknown
    |> Enum.reduce(changeset, &add_error(&2, :base, "unknown setting: #{&1}"))
    |> apply_action(:update)
  end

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
    do: Map.new(@rules, &{to_string(&1), to_string(Map.fetch!(settings, &1))})

  @doc "Each rule that differs, with its old and new value, for the event."
  def differences(old, new) do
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

  @doc "Saves settings as a new version, inside `Agentboard.Events.Log`."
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
