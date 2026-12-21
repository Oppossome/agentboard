defmodule Agentboard.Notes.Note do
  @moduledoc """
  Something that the agents of a role remember. All of them get it before work that it fits,
  and any of them can correct it. Nobody has to accept it, so it's never more than a hint.

  `edits` counts its corrections. Whoever corrects it names the one they read, so two of them
  don't undo each other. `earlier` holds what it said before, the newest first.
  """
  use Agentboard.Schema
  alias Agentboard.Members.Member

  @type t :: %__MODULE__{}

  @longest 1_000

  schema "agent_notes" do
    field :role, :string
    field :text, :string
    field :uses, :integer, default: 0
    field :edits, :integer, default: 0
    field :earlier, {:array, :map}, default: []
    # Where it was learned.
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :issue, Agentboard.Issues.Issue
    # Who learned it, or the person who taught it, and who corrected it last.
    belongs_to :member, Member
    belongs_to :by, Member
    timestamps()
  end

  def longest, do: @longest
end
