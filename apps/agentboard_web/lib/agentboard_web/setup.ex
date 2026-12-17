defmodule AgentboardWeb.Setup do
  @moduledoc """
  While nobody owns agentboard, prints the link to become the owner on the console when
  the server starts. Only who runs the server sees it.
  """
  use AgentboardWeb, :verified_routes
  alias Agentboard.Accounts

  def child_spec(_), do: Task.child_spec(&announce/0)

  @doc "Only where the server listens, so not in tests or in commands."
  def children do
    if Phoenix.Endpoint.server?(:agentboard_web, AgentboardWeb.Endpoint),
      do: [__MODULE__],
      else: []
  end

  def announce do
    if token = Accounts.setup_token() do
      IO.puts("""

      agentboard has no owner yet. Open this link to become the owner:

          #{url(~p"/setup/#{token}")}

      It works until someone has used it. After a restart there is a new one.
      """)
    end
  end
end
