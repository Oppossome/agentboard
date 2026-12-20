defmodule Agentboard.Knowledge.Gap do
  @moduledoc "Something that agents looked for and that nobody has written down yet."
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "gaps" do
    field :question, :string
    field :times, :integer, default: 1
    belongs_to :space, Agentboard.Spaces.Space
    # Who asked last.
    belongs_to :member, Agentboard.Members.Member
    timestamps()
  end
end
