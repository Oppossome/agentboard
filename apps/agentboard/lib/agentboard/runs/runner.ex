defmodule Agentboard.Runs.Runner do
  @moduledoc "A program that makes agents work. It says every few seconds that it's still there."
  use Ecto.Schema
  import Ecto.Query
  alias Agentboard.Repo

  @gone 30

  @primary_key {:name, :string, autogenerate: false}
  schema "runners" do
    # The prefixes of the spaces whose project it has.
    field :projects, {:array, :string}
    field :sandbox, :boolean
    field :seen_at, :utc_datetime_usec
  end

  def alive, do: Repo.all(from r in __MODULE__, where: r.seen_at > ^limit())

  @doc "Says that it's there. Forgets those that have been gone for long."
  def seen(name, projects, sandbox?) do
    runner = %__MODULE__{
      name: name,
      projects: projects,
      sandbox: sandbox?,
      seen_at: DateTime.utc_now()
    }

    Repo.insert!(runner, on_conflict: :replace_all, conflict_target: :name)
    Repo.delete_all(from r in __MODULE__, where: r.seen_at <= ^limit())
  end

  def limit, do: DateTime.add(DateTime.utc_now(), -@gone)
end
