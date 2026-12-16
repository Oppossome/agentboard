defmodule Agentboard.Spaces.Space do
  @moduledoc "A team's or a project's own place, with its members and rules."
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "spaces" do
    field :name, :string
    field :purpose, :string, default: ""
    # What its issues are called, such as AB-12. It never changes.
    field :prefix, :string
    # A copy from the newest settings, so that policy can ask for it in a query.
    field :access, Ecto.Enum, values: [:open, :by_request, :private]
    # What the member who asked has to do with it. Filled by `Agentboard.Spaces`.
    field :mine, :boolean, virtual: true, default: false
    field :asked, :boolean, virtual: true, default: false
    # What they may do there, see `Agentboard.Permissions`. Only when asked for one space.
    field :may, {:array, :any}, virtual: true, default: []
    # How many messages are new to them. Filled by whoever shows it.
    field :unread, :integer, virtual: true, default: 0
    belongs_to :lead, Agentboard.Members.Member
    many_to_many :members, Agentboard.Members.Member, join_through: "space_members"
    timestamps()
  end

  def changeset(space, attrs) do
    space
    |> cast(attrs, [:name, :purpose, :prefix])
    |> update_change(:prefix, &(&1 && &1 |> String.trim() |> String.upcase()))
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name])
    |> validate_length(:name, max: 40)
    |> validate_length(:purpose, max: 120)
    |> validate_format(:prefix, ~r/\A[A-Z]{2,5}\z/, message: "needs 2 to 5 letters")
    |> unique_constraint(:prefix, message: "is already used. Choose another prefix.")
  end

  @doc "Prefixes that fit a name, the best first. There is always one that is free."
  def prefixes(name) do
    letters = name |> String.upcase() |> String.replace(~r/[^A-Z]/, "") |> String.slice(0, 3)
    base = if String.length(letters) < 2, do: "NEW", else: letters
    more = for a <- ["" | Enum.to_list(?A..?Z)], b <- ?A..?Z, do: base <> to_string([a, b])
    any = for a <- ?A..?Z, b <- ?A..?Z, c <- ?A..?Z, d <- ?A..?Z, do: to_string([a, b, c, d])
    Stream.concat([[base], more, any])
  end
end
