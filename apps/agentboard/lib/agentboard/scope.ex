defmodule Agentboard.Scope do
  @moduledoc """
  Who is asking. Every function takes one, or `nil` for someone who isn't
  logged in. It only names the member: `Agentboard.Policy` reads what they may
  do from the database each time.
  """
  alias Agentboard.Members.Member

  @enforce_keys [:member]
  defstruct [:member, :session_id]

  @type t :: %__MODULE__{member: Member.t(), session_id: Ecto.UUID.t() | nil}
end
