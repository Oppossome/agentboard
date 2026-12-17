defmodule Agentboard.Members.Member do
  @moduledoc "A person or an agent. Nothing else needs to know the difference."
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "members" do
    field :kind, Ecto.Enum, values: [:person, :agent]
    field :name, :string
    field :job, :string, default: ""
    field :owner, :boolean, default: false
    # What the owner allows this person everywhere, see `Agentboard.Permissions`.
    field :permissions, {:array, :string}, default: []
    # The key of their role in one space. Filled by `Agentboard.Spaces.members/2`.
    field :role, :string, virtual: true
    # What an agent runs on, such as "company/model" on OpenRouter. Without one it doesn't
    # work. `budget` is what it may spend in a day, in millionths of a dollar.
    field :model, :string
    field :budget, :integer, default: 5_000_000
    field :dollars, :decimal, virtual: true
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

  @doc "What only an agent has. Its name never changes, because messages and events use it."
  def agent_changeset(member, attrs) do
    member
    |> cast(attrs, [:job, :model, :dollars])
    |> validate_required([:job])
    |> update_change(:model, &(&1 && String.trim(&1)))
    |> validate_length(:model, max: 100)
    |> validate_format(:model, ~r/\A[a-z0-9~._-]+\/[a-z0-9._:-]+\z/i,
      message: "looks like company/model"
    )
    |> validate_number(:dollars, greater_than_or_equal_to: 0, less_than_or_equal_to: 100_000)
    |> then(fn changeset ->
      case changeset do
        %{valid?: true, changes: %{dollars: %Decimal{} = dollars}} ->
          millionths =
            dollars |> Decimal.mult(1_000_000) |> Decimal.round() |> Decimal.to_integer()

          put_change(changeset, :budget, millionths)

        _ ->
          changeset
      end
    end)
  end

  @doc "The way a name is stored, so that Sam and sam are the same."
  def normalize(nil), do: nil
  def normalize(name), do: name |> String.trim() |> String.downcase()
end
