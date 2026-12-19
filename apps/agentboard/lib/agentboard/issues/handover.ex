defmodule Agentboard.Issues.Handover do
  @moduledoc """
  An agent gave a part of its work to another agent, with some of its own money. `issue` is
  that part, and `parent` is the issue that the agent in `from` has. `outcome` says how it
  ended, or is `nil` while it goes on:

    * `:finished` - the part is done
    * `:dropped` - nobody will do the part
    * `:split` - a person approved a plan for the part, so others do that
    * `:back` - whoever had it couldn't finish it, or someone stopped them

  See `Agentboard.Issues.Handing` for what happens then, and `Agentboard.Runs.Share` for the
  money.
  """
  use Agentboard.Schema
  import Ecto.Query
  alias Agentboard.Issues.Issue
  alias Agentboard.Members.Member

  @type t :: %__MODULE__{}

  schema "handovers" do
    field :budget, :integer
    field :ended_at, :utc_datetime_usec
    field :outcome, Ecto.Enum, values: [:finished, :dropped, :split, :back]
    # What was used of the money, filled by `Agentboard.Handovers`.
    field :used, :integer, virtual: true
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :issue, Issue
    belongs_to :parent, Issue
    belongs_to :from, Member
    belongs_to :to, Member
    timestamps(updated_at: false)
  end

  def open, do: from(h in __MODULE__, where: is_nil(h.ended_at))
end
