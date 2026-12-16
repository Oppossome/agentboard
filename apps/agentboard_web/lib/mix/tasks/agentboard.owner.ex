defmodule Mix.Tasks.Agentboard.Owner do
  @shortdoc "Makes the owner's account, or a new link for it"
  @moduledoc """
  Makes the account of the organisation's owner and prints a link to choose a
  password. Run it again with the same name if the owner forgets it.

      $ mix agentboard.owner sam
  """
  use Boundary, classify_to: AgentboardWeb
  use Mix.Task
  use AgentboardWeb, :verified_routes

  @requirements ["app.start"]

  @impl true
  def run([name]) do
    # Otherwise the link disappears between the queries.
    Logger.configure(level: :warning)

    case Agentboard.Install.owner(name) do
      {:ok, token} ->
        Mix.shell().info("""

        Open this link to choose a password. It works once, within #{Agentboard.Accounts.link_days()} days:

            #{url(~p"/link/#{token}")}
        """)

      {:error, {:owner_is, owner}} ->
        Mix.raise("The owner is #{owner}. Use that name to get a new link.")

      {:error, %Ecto.Changeset{errors: errors}} ->
        Mix.raise("The name " <> Enum.map_join(errors, ", ", fn {_, {text, _}} -> text end))
    end
  end

  def run(_), do: Mix.raise("Give the owner's name: mix agentboard.owner sam")
end
