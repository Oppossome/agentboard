defmodule Mix.Tasks.Agentboard.Owner do
  @shortdoc "A new link for the owner, who forgot their password"
  @moduledoc """
  Prints a link with which the owner chooses a new password.

      $ mix agentboard.owner

  The owner's account isn't made here. While there is none, the server prints a link to
  become the owner when it starts.
  """
  use Boundary, classify_to: AgentboardWeb
  use Mix.Task
  use AgentboardWeb, :verified_routes

  @requirements ["app.start"]

  @impl true
  def run(_args) do
    # Otherwise the link disappears between the queries.
    Logger.configure(level: :warning)

    case Agentboard.Install.owner_link() do
      {:ok, token} ->
        Mix.shell().info("""

        Open this link to choose a password. It works once, within #{Agentboard.Accounts.link_days()} days:

            #{url(~p"/link/#{token}")}
        """)

      {:error, :no_owner} ->
        Mix.raise(
          "There is no owner yet. Start the server: it prints a link to become the owner."
        )
    end
  end
end
