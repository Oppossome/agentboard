defmodule Agentboard.Issues.Claim do
  @moduledoc """
  Who has an issue. It runs out at `until`, unless someone else is checking the work
  then, or has to answer a question. A claim that ended stays, because whoever had an issue never reviews it.
  """
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "claims" do
    field :number, :integer
    field :until, :utc_datetime_usec
    # How many failures a person allowed on top of a stage's limit, by the stage's id.
    field :more_tries, :map, default: %{}
    field :ended_at, :utc_datetime_usec
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :member, Agentboard.Members.Member
    # Who gave it to them, or they themselves.
    belongs_to :by, Agentboard.Members.Member
    timestamps(updated_at: false)
  end
end
