defmodule AgentboardWeb.RunnerProgram do
  @moduledoc """
  Starts the program that makes agents work, next to the server, and starts it again when
  it ends. It stays a program of its own, so a crash there never reaches the pages, and the
  key for OpenRouter never gets into the server.

  It waits while another runner is there, such as one on another machine. Without
  `config :agentboard_web, :runner` it does nothing.

  The runner ends by itself when its input closes. So it also ends when the server is killed
  and can't say anything.
  """
  use GenServer
  require Logger
  alias Agentboard.Runs

  @look 2_000
  @soonest 2_000
  @latest 60_000
  # After that long, it's not one that can't start.
  @settled 60_000

  @doc """
  ## Options

    * `:command` - the program and its arguments
    * `:cd` - the folder to start it in
    * `:look`, `:soonest` - how long to wait, in milliseconds, for tests
  """
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name])

  @doc "What to start with the server: this, if it answers requests and a runner is set."
  def children do
    opts = Application.get_env(:agentboard_web, :runner)

    if opts && Phoenix.Endpoint.server?(:agentboard_web, AgentboardWeb.Endpoint),
      do: [{__MODULE__, opts}],
      else: []
  end

  @impl true
  def init(opts) do
    state = %{
      command: Keyword.fetch!(opts, :command),
      cd: Keyword.get(opts, :cd, "."),
      look: Keyword.get(opts, :look, @look),
      soonest: Keyword.get(opts, :soonest, @soonest),
      wait: Keyword.get(opts, :soonest, @soonest),
      port: nil,
      since: nil
    }

    send(self(), :look)
    {:ok, state}
  end

  @impl true
  def handle_info(:look, %{port: nil} = state) do
    if another?() do
      Process.send_after(self(), :look, state.look)
      {:noreply, state}
    else
      {:noreply, start(state)}
    end
  end

  # What it prints belongs in the server's terminal.
  def handle_info({port, {:data, {_, line}}}, %{port: port} = state) do
    IO.puts(["[agents] ", line])
    {:noreply, state}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    wait = if now() - state.since > @settled, do: state.soonest, else: state.wait
    Logger.warning("The program for agents ended (#{status}). It starts again in #{wait} ms.")
    Process.send_after(self(), :start, wait)
    {:noreply, %{state | port: nil, wait: min(2 * wait, @latest)}}
  end

  # It was ours that ended, and the database may still count it as there.
  def handle_info(:start, state), do: {:noreply, start(state)}

  # From a port that is closed.
  def handle_info(_, state), do: {:noreply, state}

  defp start(state) do
    [program | args] = state.command

    case System.find_executable(program) do
      nil ->
        Logger.error("Agents can't work: there is no program called #{program}.")
        state

      path ->
        port =
          Port.open({:spawn_executable, path}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            :hide,
            line: 2_000,
            args: args,
            cd: state.cd
          ])

        %{state | port: port, since: now()}
    end
  end

  # While the database can't be reached, a runner couldn't do anything either.
  defp another? do
    Runs.runner?()
  rescue
    _ -> true
  end

  defp now, do: System.monotonic_time(:millisecond)
end
