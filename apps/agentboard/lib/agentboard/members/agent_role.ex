defmodule Agentboard.Members.AgentRole do
  @moduledoc """
  What some agents are for, and all that is theirs: the model they run on, how many of them
  may work at once, their money for a day, and what they may do. It's the same in every space
  that lets the role in, and the rules of a space can allow less. An agent is a member with
  one of these, whose name is in its `job`, and nothing else of its own.

  Not to be confused with `Agentboard.Spaces.Role`, which says what a person may do in a space.

  `asks` are those of `allows` where an agent asks a person first, see
  `Agentboard.Issues.Question`.
  """
  use Ecto.Schema
  import Ecto.Changeset
  require Ecto.Query
  alias Agentboard.Members.Member
  alias Agentboard.{Permissions, Repo}

  @type t :: %__MODULE__{}

  @longest 22
  @most 20

  @primary_key {:name, :string, autogenerate: false}
  schema "agent_roles" do
    # What its agents are called, before the number.
    field :slug, :string
    field :about, :string, default: ""
    # Such as "company/model" on OpenRouter. Without one its agents don't work or answer.
    field :model, :string
    # How many may work at once. 0 pauses it.
    field :most, :integer, default: 1
    # In millionths of a dollar, for all of its agents together.
    field :budget, :integer, default: 5_000_000
    field :dollars, :decimal, virtual: true
    field :allows, {:array, :string}, default: []
    field :asks, {:array, :string}, default: []
    timestamps(type: :utc_datetime_usec)
  end

  def longest, do: @longest
  @doc "The most that can work at once, whatever the owner wants."
  def most, do: @most

  @doc "All of them, the oldest first."
  def all,
    do:
      __MODULE__ |> Ecto.Query.order_by([:inserted_at, :name]) |> Repo.all() |> Enum.map(&load/1)

  def get(name), do: with(%{} = role <- Repo.get(__MODULE__, name || ""), do: load(role))

  @doc "What a page or an agent sends for a role or for a member, as text."
  def key(%__MODULE__{name: name}), do: "role:" <> name
  def key(%Member{id: id}), do: id

  @doc "Whether an agent means this role with a name, such as `Engineer` or `@engineer`."
  def called?(role, name) do
    name = name |> String.trim_leading("@") |> Member.normalize()
    name in [role.slug, String.downcase(role.name)]
  end

  @doc "What a role allows. One that doesn't exist allows nothing."
  def allows(name), do: (get(name) || %__MODULE__{}).allows

  @doc "What a role allows only after a person said yes."
  def asks(name), do: (get(name) || %__MODULE__{}).asks

  @doc "A new one may do everything that agents can. The spaces still decide."
  def new(attrs) do
    %__MODULE__{allows: Enum.map(Permissions.agent_role(), &to_string/1)}
    |> cast(attrs, [:name])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name])
    |> validate_length(:name, max: @longest)
    |> with_slug()
    |> changeset(attrs)
    |> unique_constraint(:name, name: :agent_roles_name, message: "is already an agent role")
    |> unique_constraint(:name, name: :agent_roles_pkey, message: "is already an agent role")
    |> unique_constraint(:name,
      name: :agent_roles_slug,
      message: "is nearly the same as another one"
    )
  end

  @doc "Changes all but its name, which its agents and the history have."
  def changeset(role, attrs) do
    role
    |> cast(attrs, [:about, :model, :most, :dollars], empty_values: [""])
    |> update_change(:about, &String.trim(&1 || ""))
    |> validate_length(:about, max: 100)
    |> update_change(:model, &(&1 && String.trim(&1)))
    |> validate_length(:model, max: 100)
    |> validate_format(:model, ~r/\A[a-z0-9~._-]+\/[a-z0-9._:-]+\z/i,
      message: "looks like company/model"
    )
    |> validate_required([:most])
    |> validate_number(:most, greater_than_or_equal_to: 0, less_than_or_equal_to: @most)
    |> validate_number(:dollars, greater_than_or_equal_to: 0, less_than_or_equal_to: 100_000)
    |> in_millionths()
  end

  defp in_millionths(%{valid?: true, changes: %{dollars: %Decimal{} = dollars}} = changeset) do
    millionths = dollars |> Decimal.mult(1_000_000) |> Decimal.round() |> Decimal.to_integer()
    put_change(changeset, :budget, millionths)
  end

  defp in_millionths(changeset), do: changeset

  defp with_slug(changeset) do
    slug = slug(get_field(changeset, :name))

    cond do
      not changeset.valid? ->
        changeset

      not (slug =~ ~r/\A[a-z]/) ->
        add_error(changeset, :name, "has to start with a letter")

      # “@tester” would mean both of them.
      Repo.get_by(Member, name: slug) ->
        add_error(changeset, :name, "is the name of a member")

      true ->
        put_change(changeset, :slug, slug)
    end
  end

  defp slug(name) do
    (name || "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
  end

  def load(role) do
    allows = Permissions.load(role.allows, Permissions.agent_role())
    asks = for p <- Permissions.load(role.asks, Permissions.ask()), p in allows, do: p
    %{role | allows: allows, asks: asks}
  end
end
