defmodule Agentboard.Issues.Notice do
  @moduledoc """
  Something about an issue that one member should know. It stays in their inbox until
  they close it. `kind` is:

    * `"given"` - someone gave them the issue
    * `"expired"` - their claim ran out
    * `"released"` - someone took it back
    * `"yours"` - it got to a stage for people, and is with them now
    * `"no_agents"` - the agent role that should take it can't, see `Agentboard.Members.Crew.lacks/3`
    * `"told"` - an automation tells them, because they lead the space
  """
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "notices" do
    field :kind, :string
    field :body, :map, default: %{}
    field :seen_at, :utc_datetime_usec
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :member, Agentboard.Members.Member
    timestamps(updated_at: false)
  end
end
