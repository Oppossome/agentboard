defmodule Agentboard.Spaces.Space do
  @moduledoc "A team's or a project's own place, with its members and rules."
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "spaces" do
    field :name, :string
    field :purpose, :string, default: ""
    # A copy from the newest settings, so that policy can ask for it in a query.
    field :access, Ecto.Enum, values: [:open, :by_request, :private]
    # What the member who asked has to do with it. Filled by `Agentboard.Spaces`.
    field :mine, :boolean, virtual: true, default: false
    field :asked, :boolean, virtual: true, default: false
    # How many messages are new to them. Filled by whoever shows it.
    field :unread, :integer, virtual: true, default: 0
    belongs_to :lead, Agentboard.Members.Member
    many_to_many :members, Agentboard.Members.Member, join_through: "space_members"
    timestamps()
  end

  def changeset(space, attrs) do
    space
    |> cast(attrs, [:name, :purpose])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name])
    |> validate_length(:name, max: 40)
    |> validate_length(:purpose, max: 120)
  end
end
