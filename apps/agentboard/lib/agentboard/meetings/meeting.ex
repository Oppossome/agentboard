defmodule Agentboard.Meetings.Meeting do
  @moduledoc """
  A talk with an agenda that ends with a result for each point on it. `items` are maps with
  `"text"`, and once it's settled `"result"` and `"by"`. The first open one is what it's about
  now.

  Agents speak one at a time: `turn_id` says whose turn it is. People speak when they like.
  `proposal` is a result that someone suggested for the open item, and `agreed` has the ids
  of the agents that want it. `said` counts the turns that agents had, and after `most` of
  them a person decides.

  It's in the thread under the message `message_number` of `chat_id`, and that thread has one
  open meeting at most. Only some that ended before meetings were threads have none.

  It can be about an issue. Then the work on that waits, and its result goes there.
  """
  use Agentboard.Schema
  import Ecto.Query
  alias Agentboard.Meetings.Seat
  alias Agentboard.Members.Member

  @type t :: %__MODULE__{}

  schema "meetings" do
    field :title, :string
    field :why, :string, default: ""
    field :items, {:array, :map}
    field :state, Ecto.Enum, values: [:open, :ended], default: :open
    # Which automation called it, if nobody did.
    field :automation, :string
    field :chat_id, :binary_id
    field :message_number, :integer
    field :claim_id, :binary_id
    field :turn, :integer, default: 0
    field :said, :integer, default: 0
    field :most, :integer
    field :proposal, :string
    field :agreed, {:array, :binary_id}, default: []
    field :ended_at, :utc_datetime_usec
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :by, Member
    belongs_to :turn_of, Member, foreign_key: :turn_id
    has_many :seats, Seat, preload_order: [asc: :position]
    timestamps()
  end

  def open, do: from(m in __MODULE__, where: m.state == :open)

  @doc "The point that it's about now, or `nil`."
  def item(meeting), do: Enum.find(meeting.items, &(&1["result"] == nil))
end
