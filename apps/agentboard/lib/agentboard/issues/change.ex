defmodule Agentboard.Issues.Change do
  @moduledoc """
  What an agent handed in: one exact commit on a branch of the project. `files` is how it
  differs, as a list of maps with `path`, `added`, `removed` and `patch`.
  """
  use Agentboard.Schema

  @type t :: %__MODULE__{}

  schema "changes" do
    field :version, :integer
    field :commit, :string
    field :branch, :string
    field :files, {:array, :map}
    belongs_to :issue, Agentboard.Issues.Issue
    belongs_to :member, Agentboard.Members.Member
    timestamps(updated_at: false)
  end
end
