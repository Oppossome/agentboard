defmodule Mix.Tasks.Agentboard.Project do
  @shortdoc "Adds the project of a space, for its agents to work on"
  @moduledoc """
  Gives the agents of a space a project to work on. The prefix is in front of the number of
  each issue there, and the project is a Git repository: a folder or an address.

      $ mix agentboard.project AB ~/code/shop

  Agents work on copies of it. Finished work goes into the main branch here, and your own
  folder stays as it is. To get it there, run this in your folder:

      $ git pull path/to/.agentboard/projects/AB.git main

  Run the task again to give the agents what's new in your folder. If both have something
  new, it says so and changes nothing. Pull first then.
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
