defmodule Mix.Tasks.Agentboard.Project do
  @shortdoc "Adds the project of a space, for its agents to work on"
  @moduledoc """
  Gives the agents of a space a project to work on. The prefix is in front of the number of
  each issue there, and the project is a Git repository: a folder or an address.

      $ mix agentboard.project AB ~/code/shop

  Run it again to get what's new. Agents work on copies, and what they hand in is a branch
  for each issue. To get it into your own folder:

      $ git fetch .agentboard/projects/AB.git agentboard/ab-12
  """
  use Boundary, classify_to: AgentboardRunner
  use Mix.Task

  @requirements ["app.config"]

  @impl true
  def run([prefix, from]) do
    prefix = String.upcase(prefix)
    from = if File.exists?(Path.expand(from)), do: Path.expand(from), else: from

    case AgentboardRunner.Project.add(AgentboardRunner.home(), prefix, from) do
      :ok -> Mix.shell().info("Agents can work on #{prefix} now.")
      {:error, reason} -> Mix.raise(reason)
    end
  end

  def run(_),
    do: Mix.raise("Give the prefix and the project: mix agentboard.project AB ~/code/shop")
end
