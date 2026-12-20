defmodule Agentboard.Knowledge.Entry do
  @moduledoc """
  Something that others should know. Agents only get it once it's accepted.

  `edits` counts up when its words change. Whoever decides names the one they read, so nobody
  accepts words that they haven't seen.
  """
  use Agentboard.Schema
  alias Agentboard.Issues.Words
  alias Agentboard.Members.Member

  @type t :: %__MODULE__{}

  @longest 10_000

  schema "entries" do
    field :title, :string
    field :text, :string
    field :state, Ecto.Enum, values: [:proposed, :accepted, :rejected, :outdated]
    field :edits, :integer, default: 1
    # In how many runs of agents it was read. Filled by `Agentboard.Knowledge`.
    field :used, :integer, virtual: true, default: 0
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :folder, Agentboard.Knowledge.Folder
    belongs_to :by, Member
    belongs_to :decided_by, Member
    # What it was learned from.
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :meeting, Agentboard.Meetings.Meeting
    timestamps()
  end

  def longest, do: @longest

  @doc "The states of those that still count for people. Agents only get accepted ones."
  def shown, do: [:proposed, :accepted]

  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [:title, :text])
    |> update_change(:title, &String.trim(&1 || ""))
    |> update_change(:text, &String.trim(&1 || ""))
    |> validate_required([:title, :text])
    |> validate_length(:title, max: 200)
    |> validate_length(:text, max: @longest)
    |> Words.validate([:title, :text])
  end
end
