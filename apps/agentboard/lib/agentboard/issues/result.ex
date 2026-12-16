defmodule Agentboard.Issues.Result do
  @moduledoc "What a check said about one version. A failure has a list of problems. One that was
  skipped has a reason, and didn't pass."
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "results" do
    field :stage, :string
    field :stage_name, :string
    field :version, :integer
    field :passed, :boolean
    field :problems, {:array, :string}, default: []
    field :skipped, :boolean, default: false
    field :reason, :string
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :claim, Agentboard.Issues.Claim
    belongs_to :member, Agentboard.Members.Member
    timestamps(updated_at: false)
  end
end
