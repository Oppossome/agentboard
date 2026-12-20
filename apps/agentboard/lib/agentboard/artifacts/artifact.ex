defmodule Agentboard.Artifacts.Artifact do
  @moduledoc """
  A small web page that an agent made, such as a report, a chart or a design to click through.
  It belongs to that agent. `version` is the newest one, and older ones stay.
  """
  use Agentboard.Schema
  alias Agentboard.Artifacts.Version
  alias Agentboard.Issues.Words
  alias Agentboard.Members.Member

  @type t :: %__MODULE__{}

  schema "artifacts" do
    field :title, :string
    field :about, :string, default: ""
    field :version, :integer
    # The message of an agent's answer that it was made for.
    field :chat_id, :binary_id
    field :message_number, :integer
    field :removed_at, :utc_datetime_usec
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :member, Member
    belongs_to :removed_by, Member
    belongs_to :issue, Agentboard.Issues.Issue
    has_many :versions, Version, preload_order: [desc: :number]
    timestamps()
  end

  def changeset(artifact, attrs) do
    artifact
    |> cast(attrs, [:title, :about])
    |> update_change(:title, &String.trim(&1 || ""))
    |> update_change(:about, &String.trim(&1 || ""))
    |> validate_required([:title])
    |> validate_length(:title, max: 200)
    |> validate_length(:about, max: 2_000)
    |> Words.validate([:title, :about])
  end
end
