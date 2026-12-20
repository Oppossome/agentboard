defmodule Agentboard.Spaces.Role do
  @moduledoc """
  A name for a set of permissions. Each space has its own roles, and everyone in it has
  one of them, people and agents alike.

  A space starts with four, and can change and add to them. Each role is for people or for
  agents, and one for agents can't have what agents never do. Three are always there,
  with a fixed key:

    * `member` is what every person starts with.
    * `agent` is what every agent starts with.
    * `lead` belongs to the one person who leads the space. It has every permission and
      never changes, so a space can't lock itself out. It can't be given: the space is
      handed over instead.
  """
  use Ecto.Schema
  import Ecto.{Changeset, Query}
  alias Agentboard.{Permissions, Repo}

  @type t :: %__MODULE__{}

  @longest 24
  @member [:work, :post, :review, :call_meetings, :arrange_chats]
  @maintainer @member ++
                [
                  :take_back,
                  :manage_members,
                  :change_workflow,
                  :change_settings,
                  :keep_knowledge,
                  :manage_artifacts,
                  :skip_review
                ]

  @agent [:work, :post, :review, :call_meetings]

  @primary_key false
  schema "roles" do
    field :space_id, :binary_id, primary_key: true
    field :key, :string, primary_key: true
    field :name, :string
    field :kind, Ecto.Enum, values: [:person, :agent], default: :person
    field :permissions, {:array, :string}, default: []
    field :inserted_at, :utc_datetime_usec, autogenerate: {DateTime, :utc_now, []}
    # How many have it. Filled by `Agentboard.Spaces.roles/2`.
    field :held, :integer, virtual: true, default: 0
  end

  def longest, do: @longest

  @doc "What a new space starts with."
  def insert_first(space_id) do
    for {key, name, kind, permissions} <- [
          {"member", "Member", :person, @member},
          {"maintainer", "Maintainer", :person, @maintainer},
          {"lead", "Lead", :person, Permissions.space()},
          {"agent", "Agent", :agent, @agent}
        ],
        do:
          Repo.insert!(%__MODULE__{
            space_id: space_id,
            key: key,
            name: name,
            kind: kind,
            permissions: Enum.map(permissions, &to_string/1)
          })
  end

  @doc "The key of the role that someone starts with."
  def first(%{kind: :person}), do: "member"
  def first(%{kind: :agent}), do: "agent"

  @doc """
  Those of a space, first for people and then for agents. The one they start with comes
  first, then the oldest, and the lead's is the last for people.
  """
  def all(space_id) do
    from(r in __MODULE__, where: r.space_id == ^space_id)
    |> Repo.all()
    |> Enum.map(&load/1)
    |> Enum.sort_by(
      &{&1.kind == :agent, &1.key == "lead", &1.key not in ["member", "agent"],
       DateTime.to_unix(&1.inserted_at, :microsecond)}
    )
  end

  def get(space_id, key) when is_binary(key),
    do: with(%{} = role <- Repo.get_by(__MODULE__, space_id: space_id, key: key), do: load(role))

  def get(_, _), do: nil

  @doc "Whether it's one that every space has."
  def fixed?(role), do: role.key in ["member", "lead", "agent"]

  @doc "A new one. Whom it's for never changes later."
  def new(space_id, attrs) do
    %__MODULE__{space_id: space_id, key: Ecto.UUID.generate()}
    |> cast(attrs, [:kind])
    |> validate_required([:kind])
    |> changeset(attrs)
  end

  def changeset(role, attrs) do
    role
    |> cast(attrs, [:name])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name])
    |> validate_length(:name, max: @longest)
    |> unique_constraint(:name,
      name: :roles_name_index,
      message: "is already the name of a role here"
    )
  end

  @doc "Saves other permissions, in the order of the list."
  def set_permissions(role, permissions) do
    names = for p <- Permissions.for(role.kind), p in permissions, do: to_string(p)

    Repo.update_all(
      from(r in __MODULE__, where: r.space_id == ^role.space_id and r.key == ^role.key),
      set: [permissions: names]
    )

    load(%{role | permissions: names})
  end

  def load(role),
    do: %{role | permissions: Permissions.load(role.permissions, Permissions.for(role.kind))}
end
