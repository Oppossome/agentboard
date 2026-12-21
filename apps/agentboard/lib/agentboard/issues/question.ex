defmodule Agentboard.Issues.Question do
  @moduledoc """
  Something that one member asks another. It's about an issue, a meeting or a message in a
  chat. `holds` says whether the work on the issue waits until there is an answer. That's
  so when the holder asks, or when an automation does it for them. `kind` is:

    * `:question` - anything. An agent can be asked too. After a while the first option can
      count, or a person is asked in place of the agent, see `due`
    * `:command` - whether it may run `words`, which aren't on the space's list
    * `:files` - whether it may change files for this issue, where its agent role says to ask
    * `:work` - whether it may take the issue at all. Only old ones ask that

  For all but the first, `allowed` says what came of it, and only a person can allow it.
  """
  use Agentboard.Schema
  import Ecto.Query
  alias Agentboard.Members.Member

  @type t :: %__MODULE__{}

  schema "questions" do
    field :kind, Ecto.Enum, values: [:question, :command, :files, :work]
    field :text, :string
    field :why, :string, default: ""
    field :options, {:array, :string}, default: []
    field :words, {:array, :string}, default: []
    field :due, :utc_datetime_usec
    field :state, Ecto.Enum, values: [:open, :answered, :withdrawn], default: :open
    field :answer, :string
    field :allowed, :boolean
    field :answered_at, :utc_datetime_usec
    field :used_at, :utc_datetime_usec
    field :holds, :boolean, default: true
    # Such as "fail:review:2", if an automation asked.
    field :automation, :string
    field :message_number, :integer
    # When whoever asked or passed it on saw the answer.
    field :seen_at, :utc_datetime_usec
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :claim, Agentboard.Issues.Claim
    belongs_to :meeting, Agentboard.Meetings.Meeting
    belongs_to :chat, Agentboard.Chats.Chat
    belongs_to :member, Member
    belongs_to :to, Member
    belongs_to :answered_by, Member
    # The person who passed it on last.
    belongs_to :given_by, Member
    timestamps(updated_at: false)
  end

  @doc "Whether a command can be on a space's list. A word with a space in it would look like two."
  def listable?(%{words: words}), do: words != [] and not Enum.any?(words, &(&1 =~ ~r/\s/))

  def open, do: from(q in __MODULE__, where: q.state == :open)
end
