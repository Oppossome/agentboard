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
  end
end
