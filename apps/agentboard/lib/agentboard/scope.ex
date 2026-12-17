defmodule Agentboard.Scope do
  @moduledoc """
  Who is asking. Every function takes one, or `nil` for someone who isn't
  logged in. It only names the member: `Agentboard.Policy` reads what they may
  do from the database each time. The scope of an agent that works names its run as well, and is
  worth nothing when that ends.
  """
  alias Agentboard.Members.Member

  @enforce_keys [:member]
  defstruct [:member, :session_id, :run_id]

  @type t :: %__MODULE__{
          member: Member.t(),
          session_id: Ecto.UUID.t() | nil,
          run_id: Ecto.UUID.t() | nil
        }
end
