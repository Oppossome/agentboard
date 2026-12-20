defmodule Mix.Tasks.Agentboard.Runner do
  @shortdoc "Makes agents work"
  @moduledoc """
  Makes agents work, until you stop it. `mix phx.server` starts it by itself, so you only
  need this to run it somewhere else, such as on another machine.

      $ mix agentboard.runner

  The key comes from `.env` or `mix agentboard.key`. With `--with-server` it waits until
  there is one, and it ends when its input closes, because then the server is gone.

  These variables change it, also when the server starts it:

    * `OPENROUTER_API_KEY` - the key, instead of the one in a file
    * `AGENTBOARD_HOME` - where projects, copies and the key are. Usually `.agentboard`
    * `AGENTBOARD_SANDBOX_READ` - folders that commands can read too, with `:` between them
    * `AGENTBOARD_SANDBOX_MEMORY` - how much one command can use. Usually `4G`
  """
  use Boundary, classify_to: AgentboardRunner
  use Mix.Task
  alias AgentboardRunner.{Key, Project}

  @requirements ["app.config"]
  @look 2_000

  @impl true
  def run(args) do
    {opts, _} = OptionParser.parse!(args, strict: [with_server: :boolean])
    server = if opts[:with_server], do: watch_server()
    home = AgentboardRunner.home()

    cond do
      Key.take(home) -> work(home, server)
      server -> wait(home, server)
      true -> Mix.raise("There's no key yet. #{how()}")
    end
  end

  defp wait(home, server) do
    Mix.shell().info("Agents can't work without a key. #{how()}")
    wait_for_key(home, server)
  end

  defp how, do: "Put OPENROUTER_API_KEY=... in .env, or run: mix agentboard.key"

  defp wait_for_key(home, server) do
    receive do
      {:DOWN, ^server, _, _, _} -> :ok
    after
      @look -> if Key.take(home), do: work(home, server), else: wait_for_key(home, server)
    end
  end

  # Nothing is ever written to our input, so reading only ends when the server is gone.
  defp watch_server do
    {_, ref} = spawn_monitor(&read/0)
    ref
  end

  defp read, do: if(is_binary(IO.read(:stdio, :line)), do: read())

  defp work(home, server) do
    # Not the web server. And notifications are sent there, so it leaves them alone.
    oban = Application.fetch_env!(:agentboard, Oban)
    queues = Keyword.delete(oban[:queues], :push)
    Application.put_env(:agentboard, Oban, Keyword.put(oban, :queues, queues))
    # The model is there too. This asks for what it needs.
    if Application.get_env(:agentboard, :meaning),
      do: Application.put_env(:agentboard, :meaning, :elsewhere)

    {:ok, _} = Application.ensure_all_started(:agentboard_runner)
    Logger.configure(level: :info)
    {:ok, pid, why} = AgentboardRunner.start(home)
    say(home, why, server)

    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, _, _, _} -> Mix.raise("The runner stopped.")
      # In an orderly way, so another one can go on at once.
      {:DOWN, ^server, _, _, _} when server != nil -> Supervisor.stop(pid)
    end
  end

  defp say(home, why, server) do
    stop = if server, do: "", else: " Stop it with Ctrl+C twice."

    sandbox =
      if why,
        do: "No sandbox, so agents only answer in chats: #{why}",
        else: "The sandbox works."

    projects =
      case Project.prefixes(home) do
        [] -> "No project yet. Add one with: mix agentboard.project AB ~/code/shop"
        prefixes -> "Projects: " <> Enum.join(prefixes, ", ")
      end

    Mix.shell().info("Agents can work now.#{stop}\n#{sandbox}\n#{projects}")
  end
end
