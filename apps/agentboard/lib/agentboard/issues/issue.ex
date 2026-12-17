defmodule Agentboard.Issues.Issue do
  @moduledoc """
  A piece of work on a space's board.

  `turn` goes up with each move. Whoever answers says which turn they saw, so nobody
  approves something that changed in the meantime. `version` counts how many times
  finished work was handed in.

  `waiting` says what has to happen before it can move:

    * `:review` - the `reviewer` checks it, a person or an agent
    * `:stuck` - it failed too often, and the `reviewer` decides what now
    * `:tests` - the runner runs the tests of the space
    * `:merge` - all checks passed, and the runner brings it into the project
  """
  use Agentboard.Schema
  alias Agentboard.Issues.{Claim, Result}
  alias Agentboard.Members.Member

  @type t :: %__MODULE__{}

  @title_length 200
  @text_length 10_000

  schema "issues" do
    field :number, :integer
    field :title, :string
    field :text, :string, default: ""
    field :kind, Ecto.Enum, values: [:feature, :chore, :data, :security]
    field :stage, :string
    field :settings_version, :integer
    field :turn, :integer, default: 1
    field :version, :integer, default: 0
    field :waiting, Ecto.Enum, values: [:tests, :review, :stuck, :merge]
    field :chat_id, :binary_id
    field :message_number, :integer
    field :finished_at, :utc_datetime_usec
    # Such as AB-12, filled by `Agentboard.Issues.Moves.query/0`.
    field :ref, :string, virtual: true
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :by, Member
    belongs_to :reviewer, Member
    has_many :changes, Agentboard.Issues.Change, preload_order: [asc: :inserted_at]
    has_many :runs, Agentboard.Runs.Run, preload_order: [asc: :inserted_at]
    has_one :claim, Claim, where: [ended_at: nil]
    has_many :claims, Claim, preload_order: [asc: :number]
    has_many :questions, Agentboard.Issues.Question, preload_order: [asc: :inserted_at]
    has_many :results, Result, preload_order: [asc: :inserted_at]
    timestamps()
  end

  def title_length, do: @title_length
  def text_length, do: @text_length

  def changeset(issue, attrs) do
    issue
    |> cast(attrs, [:title, :text, :kind])
    |> update_change(:title, &String.trim/1)
    |> update_change(:text, &String.trim(&1 || ""))
    |> validate_required([:title, :kind])
    |> validate_length(:title, max: @title_length)
    |> validate_length(:text, max: @text_length)
    |> Agentboard.Issues.Words.validate([:title, :text])
  end
end
