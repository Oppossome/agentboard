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

    field :priority, Ecto.Enum,
      values: [urgent: 1, high: 2, normal: 3, low: 4],
      default: :normal

    # What has to be true at the end, as maps with "text" and "done".
    field :checklist, {:array, :map}, default: []
    # Goes up with each change of the words. Whoever changes them names the one they saw.
    field :edits, :integer, default: 0
    # Why nobody will do it. Then it's finished, but wasn't done.
    field :dropped, :string
    # The agent role that works on it, instead of the one that its stage names, because an
    # agent passed it on or took it in another stage. And since when: agents who gave it back
    # before that don't count.
    field :agent_role, :string
    field :role_asked_at, :utc_datetime_usec
    # When a person took it from an agent. Then no other one takes it by itself.
    field :role_stopped_at, :utc_datetime_usec
    # Such as AB-12, filled by `Agentboard.Issues.Moves.query/0`.
    field :ref, :string, virtual: true
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :by, Member
    belongs_to :reviewer, Member
    # The person who let the reviewer decide in their place, and follows it.
    belongs_to :passed_on_by, Member
    belongs_to :epic, Agentboard.Issues.Epic
    # The issue that this one is a part of.
    belongs_to :parent, __MODULE__
    # The agent that passed it to another role, and gets it back when that one hands it in.
    belongs_to :back_to, Member
    field :pass_reason, :string
    # The issue whose plan made this one, and that ended then.
    belongs_to :split_from, __MODULE__
    has_many :split_into, __MODULE__, foreign_key: :split_from_id, preload_order: [asc: :number]
    # Who gets it once it doesn't wait for another issue any more.
    belongs_to :for, Member
    has_many :parts, __MODULE__, foreign_key: :parent_id, preload_order: [asc: :number]
    has_many :changes, Agentboard.Issues.Change, preload_order: [asc: :inserted_at]
    has_many :runs, Agentboard.Runs.Run, preload_order: [asc: :inserted_at]
    has_one :claim, Claim, where: [ended_at: nil]
    has_many :claims, Claim, preload_order: [asc: :number]
    has_many :questions, Agentboard.Issues.Question, preload_order: [asc: :inserted_at]
    has_many :meetings, Agentboard.Meetings.Meeting, preload_order: [asc: :inserted_at]
    has_many :results, Result, preload_order: [asc: :inserted_at]
    timestamps()
  end

  @doc "From the most urgent on."
  def priorities, do: Ecto.Enum.values(__MODULE__, :priority)

  def title_length, do: @title_length
  def text_length, do: @text_length

  def changeset(issue, attrs) do
    issue
    |> cast(attrs, [:title, :text, :kind, :priority])
    |> update_change(:title, &String.trim(&1 || ""))
    |> update_change(:text, &String.trim(&1 || ""))
    |> validate_required([:title, :kind])
    |> validate_length(:title, max: @title_length)
    |> validate_length(:text, max: @text_length)
    |> Agentboard.Issues.Words.validate([:title, :text])
  end
end
