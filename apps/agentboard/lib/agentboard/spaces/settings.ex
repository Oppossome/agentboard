defmodule Agentboard.Spaces.Settings do
  @moduledoc """
  The rules of a space, stored as one versioned row. A key that isn't known here
  is refused, when saving and when loading: otherwise a typo could quietly turn
  off a rule. Each milestone adds the settings it uses.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :access, Ecto.Enum, values: [:open, :by_request, :private], default: :open
  end

  @doc "Changes settings, or explains what is wrong with the new ones."
  def update(%__MODULE__{} = settings, attrs) when is_map(attrs) do
    fields = __schema__(:fields)
    known = Enum.map(fields, &to_string/1)
    unknown = attrs |> Map.keys() |> Enum.map(&to_string/1) |> Enum.reject(&(&1 in known))

    changeset =
      settings
      |> cast(attrs, fields, empty_values: [])
      |> validate_required(fields)

    unknown
    |> Enum.reduce(changeset, &add_error(&2, :base, "unknown setting: #{&1}"))
    |> apply_action(:update)
  end

  @doc "Reads stored settings. Raises if they aren't valid."
  def load!(stored) do
    case update(%__MODULE__{}, stored) do
      {:ok, settings} -> settings
      {:error, changeset} -> raise ArgumentError, "invalid settings: #{inspect(changeset.errors)}"
    end
  end

  def dump(%__MODULE__{} = settings) do
    Map.new(__schema__(:fields), &{to_string(&1), to_string(Map.fetch!(settings, &1))})
  end

  @doc "Each setting that differs, with its old and new value, for the event."
  def differences(old, new) do
    {old, new} = {dump(old), dump(new)}
    for {key, value} <- new, old[key] != value, do: %{field: key, old: old[key], new: value}
  end
end
