defmodule Agentboard.Meetings.Seat do
  @moduledoc """
  Someone who comes to a meeting. `answer` is what a person said to the invitation:
  `:joined`, or `:minutes` to only read what came of it. An agent has always `:joined`.
  """
  use Ecto.Schema

  @primary_key false
  @foreign_key_type :binary_id
  schema "meeting_seats" do
    belongs_to :meeting, Agentboard.Meetings.Meeting, primary_key: true
    belongs_to :member, Agentboard.Members.Member, primary_key: true
    field :position, :integer
    field :answer, Ecto.Enum, values: [:invited, :joined, :minutes]
    # When they saw how it ended.
    field :seen_at, :utc_datetime_usec
  end
end
