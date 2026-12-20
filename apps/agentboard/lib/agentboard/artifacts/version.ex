defmodule Agentboard.Artifacts.Version do
  @moduledoc "How an artifact was at some time. It never changes, so people can talk about it."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  @foreign_key_type :binary_id
  schema "artifact_versions" do
    belongs_to :artifact, Agentboard.Artifacts.Artifact, primary_key: true
    field :number, :integer, primary_key: true
    # What is different, in the words of whoever made it.
    field :note, :string, default: ""
    field :size, :integer
    # The older version that it brought back.
    field :from, :integer
    field :run_id, :binary_id
    belongs_to :by, Agentboard.Members.Member
    field :inserted_at, :utc_datetime_usec, autogenerate: {DateTime, :utc_now, []}
  end
end
