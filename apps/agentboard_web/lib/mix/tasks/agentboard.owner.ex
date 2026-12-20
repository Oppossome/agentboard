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

  @requirements ["app.start"]

  @impl true
  def run(_args) do
    # Otherwise the link disappears between the queries.
    Logger.configure(level: :warning)

    with {:error, why} <- AgentboardWeb.Setup.owner_link(), do: Mix.raise(why)
  end
end
