defmodule Agentboard.Accounts.Session do
  @moduledoc "A browser in which a person is logged in."
  use Agentboard.Schema

  schema "sessions" do
    field :token_hash, :binary, redact: true
    belongs_to :member, Agentboard.Members.Member
    timestamps(updated_at: false)
  end
end
