defmodule Mix.Tasks.Agentboard.Project do
  @shortdoc "Adds the project of a space, for its agents to work on"
  @moduledoc """
  Gives the agents of a space a project to work on. The prefix is in front of the number of
  each issue there, and the project is a Git repository: a folder or an address.

      $ mix agentboard.project AB ~/code/shop

  Agents work on copies. With a folder, finished work goes straight into the branch that is
  checked out there when you run this, and the files change with it. You can check out
  something else later, and then only the branch changes. What you commit to that branch is
  there for the agents at once.

  Git never overwrites what you didn't commit. If finished work changes the same files, it
  waits until you commit or stash yours.

  With an address, finished work goes into a copy in `.agentboard/projects/AB.git`. Pull it
  from there, and run the task again to give the agents what's new at the address. If both
  have something new, it says so and changes nothing. A folder works this way too if you
  write it as `file:///home/you/code/shop`.
  """
  use Boundary, classify_to: AgentboardRunner
  use Mix.Task
  alias AgentboardRunner.Project

  @requirements ["app.config"]

  @impl true
  def run([prefix, from]) do
    prefix = String.upcase(prefix)
    from = if File.exists?(Path.expand(from)), do: Path.expand(from), else: from

    home = AgentboardRunner.home()

    case Project.add(home, prefix, from) do
      :ok ->
        branch = Project.main_branch(home, prefix)
        Mix.shell().info("Agents can work on #{prefix} now. Finished work goes into #{branch}.")

      {:error, reason} ->
        Mix.raise(reason)
    end
  end

  def run(_),
    do: Mix.raise("Give the prefix and the project: mix agentboard.project AB ~/code/shop")
end
