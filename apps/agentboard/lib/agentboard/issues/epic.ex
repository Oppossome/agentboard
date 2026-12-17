defmodule Agentboard.Issues.Epic do
  @moduledoc """
  A goal that several issues serve. Its progress is counted from them, and a person says
  when it's finished.
  """
  use Agentboard.Schema
  alias Agentboard.Issues.Words

  @type t :: %__MODULE__{}

  schema "epics" do
    field :name, :string
    field :goal, :string, default: ""
    field :finished_at, :utc_datetime_usec
    # How many of its issues are done, and how many there are. Filled by `Agentboard.Epics`.
    field :done, :integer, virtual: true, default: 0
    field :all, :integer, virtual: true, default: 0
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :lead, Agentboard.Members.Member
    timestamps()
  end

  def changeset(epic, attrs) do
    epic
    |> cast(attrs, [:name, :goal])
    |> update_change(:name, &String.trim(&1 || ""))
    |> update_change(:goal, &String.trim(&1 || ""))
    |> validate_required([:name])
    |> validate_length(:name, max: 100)
    |> validate_length(:goal, max: 2_000)
    |> Words.validate([:name, :goal])
  end
end
