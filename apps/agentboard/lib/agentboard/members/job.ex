defmodule Agentboard.Members.Job do
  @moduledoc """
  What an agent is for, and what it may do for that. The same in every space. Its role in
  a space can allow less, and so can the space's rules.

  A person's job is only a text and allows nothing by itself.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias Agentboard.{Permissions, Repo}

  @type t :: %__MODULE__{}

  @primary_key {:name, :string, autogenerate: false}
  schema "jobs" do
    field :about, :string, default: ""
    field :allows, {:array, :string}, default: []
    timestamps(type: :utc_datetime_usec)
  end

  @doc "What a job allows. One that doesn't exist allows nothing."
  def allows(name) do
    case Repo.get(__MODULE__, name || "") do
      nil -> []
      job -> load(job).allows
    end
  end

  @doc "A new one starts with everything. The spaces still decide."
  def new(attrs) do
    %__MODULE__{allows: Enum.map(Permissions.job(), &to_string/1)}
    |> cast(attrs, [:name, :about])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name])
    |> validate_length(:name, max: 40)
    |> validate_length(:about, max: 100)
    |> unique_constraint(:name, name: :jobs_name, message: "is already the name of a job")
    |> unique_constraint(:name, name: :jobs_pkey, message: "is already the name of a job")
  end

  def load(job), do: %{job | allows: Permissions.load(job.allows, Permissions.job())}
end
