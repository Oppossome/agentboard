defmodule Agentboard.Events.Event do
  @moduledoc """
  Something that happened. Never changed or removed, which the database enforces.
  An event of the organisation has no space.
  """
  use Ecto.Schema

  @primary_key false
  @foreign_key_type :binary_id

  schema "events" do
    field :log_id, :binary_id, primary_key: true
    field :number, :integer, primary_key: true
    field :kind, :string
    field :body, :map, default: %{}
    field :at, :utc_datetime_usec
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :actor, Agentboard.Members.Member
    # How many replies a message has in its thread, and when the last one came. Only
    # `Chats.recent/3` and `Chats.since/3` fill them in, for the top messages of threads.
    field :replies, :integer, virtual: true
    field :last_reply_at, :utc_datetime_usec, virtual: true
  end
end
