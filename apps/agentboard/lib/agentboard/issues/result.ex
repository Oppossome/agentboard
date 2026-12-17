defmodule Agentboard.Issues.Result do
  @moduledoc """
  What a check said about one version, and about which commit. It's good for nothing else.

  `how` says what it was:

    * `:review` - someone looked at it. One that passed can have a `summary`, and one that
      was skipped has a `reason` and didn't pass
    * `:tests` - the space's tests ran. Nobody did that, so there is no member
    * `:merge` - it didn't fit the project any more

  A failure has a list of problems.
  """
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "results" do
    field :how, Ecto.Enum, values: [:review, :tests, :merge], default: :review
    field :stage, :string
    field :stage_name, :string
    field :version, :integer
    field :commit, :string
    field :passed, :boolean
    field :problems, {:array, :string}, default: []
    field :summary, :string
    field :skipped, :boolean, default: false
    field :reason, :string
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :claim, Agentboard.Issues.Claim
    belongs_to :member, Agentboard.Members.Member
    timestamps(updated_at: false)
  end
end
