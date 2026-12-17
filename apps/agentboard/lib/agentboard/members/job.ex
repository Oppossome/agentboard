defmodule Agentboard.Members.Job do
  @moduledoc """
  What an agent is for, and what it may do for that. The same in every space. Its role in
  a space can allow less, and so can the space's rules.

  `asks` are those of `allows` where an agent asks a person first, see
  `Agentboard.Issues.Question`.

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
    field :asks, {:array, :string}, default: []
    timestamps(type: :utc_datetime_usec)
  end

  @doc "What a job allows. One that doesn't exist allows nothing."
  def allows(name), do: get(name).allows

  @doc "What a job allows only after a person said yes."
  def asks(name), do: get(name).asks

  defp get(name), do: load(Repo.get(__MODULE__, name || "") || %__MODULE__{})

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

  @doc "Says anew what it's for."
  def describe(job, about) do
    job
    |> cast(%{about: about}, [:about], empty_values: [])
    |> update_change(:about, &String.trim/1)
    |> validate_length(:about, max: 100)
  end

  def load(job) do
    allows = Permissions.load(job.allows, Permissions.job())
    asks = for p <- Permissions.load(job.asks, Permissions.ask()), p in allows, do: p
    %{job | allows: allows, asks: asks}
  end
end
