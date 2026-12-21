defmodule Agentboard.Members.Member do
  @moduledoc "A person or an agent. Nothing else needs to know the difference."
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "members" do
    field :kind, Ecto.Enum, values: [:person, :agent]
    field :name, :string
    # For an agent this is its role, see `Agentboard.Members.AgentRole`, with all that it may
    # do. For a person it's only a text.
    field :job, :string, default: ""
    field :owner, :boolean, default: false
    # What the owner allows this person everywhere, see `Agentboard.Permissions`.
    field :permissions, {:array, :string}, default: []
    # The key of their role in one space. Filled by `Agentboard.Spaces.members/2`.
    field :role, :string, virtual: true
    field :password_hash, :string, redact: true
    field :closed_at, :utc_datetime_usec
    many_to_many :spaces, Agentboard.Spaces.Space, join_through: "space_members"
    timestamps()
  end

  @doc "For a new member. The kind and the owner are set by the caller, never from a form."
  def changeset(member, attrs) do
    member
    |> cast(attrs, [:name, :job])
    |> update_change(:name, &normalize/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 30)
    |> validate_format(:name, ~r/\A[a-z][a-z0-9]*(-[a-z0-9]+)*\z/,
      message: "can only have letters, digits and single dashes, and starts with a letter"
    )
    |> validate_length(:job, max: 60)
    |> unique_constraint(:name, message: "is already taken")
  end

  @doc "The way a name is stored, so that Sam and sam are the same."
  def normalize(nil), do: nil
  def normalize(name), do: name |> String.trim() |> String.downcase()
end
