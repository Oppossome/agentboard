defmodule AgentboardRunner.Keeper do
  @moduledoc """
  Looks for work and starts a worker for each run. It asks `Agentboard.Desk` all the time
  whether each run still goes on, and kills the worker of one that doesn't.

  If it crashes, all workers end with it, see `AgentboardRunner.start/1`.
  """
  use GenServer
  require Logger
  alias Agentboard.Desk
  alias AgentboardRunner.{Project, Worker}

  @look 2_000
  @say 10_000
  @most 4

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    # So that `terminate/2` is called.
    Process.flag(:trap_exit, true)
    Desk.listen()
    # One that crashed before in this program left its runs open.
    Desk.gone(opts[:name])
    state = %{name: opts[:name], home: opts[:home], box: opts[:box], runs: %{}}
    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, state) do
    say(state)
    Process.send_after(self(), :say, @say)
    send(self(), :look)
    {:noreply, state}
  end

  @impl true
  def handle_info(:look, state) do
    Process.send_after(self(), :look, @look)
    {:noreply, look(state)}
  end

  def handle_info(:say, state) do
    Process.send_after(self(), :say, @say)
    say(state)
    tidy(state)
    {:noreply, state}
  end

  # Right away, so stopping an agent doesn't take until the next look.
  def handle_info({:agentboard, :runs_changed}, state) do
    skip()
    {:noreply, look(state)}
  end

  def handle_info({:agentboard, _}, state), do: {:noreply, state}

  # A worker that is finished.
  def handle_info({ref, _}, state) when is_reference(ref), do: {:noreply, state}

  def handle_info({:DOWN, ref, :process, _, reason}, state) do
    case Map.pop(state.runs, ref) do
      {nil, _} ->
        {:noreply, state}

      {%{scope: scope}, runs} ->
        # It can't have been one that was killed here: those aren't in the list any more.
        careful(fn ->
          if Desk.alive?(scope) do
            Logger.error("A run failed: #{kind(reason)}")
            Desk.give_up(scope, :failed, "Something went wrong in the runner.")
          end
        end)

        {:noreply, look(%{state | runs: runs})}
    end
  end

  def handle_info({:EXIT, _, _}, state), do: {:noreply, state}

  # Many changes at once need only one look.
  defp skip do
    receive do
      {:agentboard, _} -> skip()
    after
      0 -> :ok
    end
  end

  defp say(state),
    do: careful(fn -> Desk.seen(state.name, Project.prefixes(state.home), state.box != nil) end)

  # A worker that was killed left its copy for a review behind.
  defp tidy(%{box: nil}), do: :ok

  defp tidy(state) do
    careful(fn ->
      for id <- Project.reviews(state.home), not Desk.running?(id) do
        Task.Supervisor.start_child(AgentboardRunner.Workers, fn ->
          Project.delete(state.box, state.home, id)
        end)
      end
    end)
  end

  defp look(state), do: state |> stop_ended() |> start_next()

  defp stop_ended(state) do
    ended =
      for {ref, run} <- state.runs, careful(fn -> Desk.stopped?(run.scope) end), do: {ref, run}

    for {ref, run} <- ended, do: stop(ref, run)
    %{state | runs: Map.drop(state.runs, Enum.map(ended, &elem(&1, 0)))}
  end

  defp stop(ref, run) do
    Process.demonitor(ref, [:flush])
    Process.exit(run.pid, :kill)
  end

  defp start_next(state) when map_size(state.runs) >= @most, do: state

  defp start_next(state) do
    opts = [
      runner: state.name,
      projects: Project.prefixes(state.home),
      sandbox: state.box != nil
    ]

    case careful(fn -> Desk.next(opts) end) do
      nil ->
        state

      {run, scope} ->
        task =
          Task.Supervisor.async_nolink(AgentboardRunner.Workers, fn ->
            Worker.run(run, scope, state.home, state.box)
          end)

        runs = Map.put(state.runs, task.ref, %{pid: task.pid, scope: scope})
        start_next(%{state | runs: runs})
    end
  end

  # While the database can't be reached, nobody can be asked. The workers can't go on
  # without it either. `nil` after an error.
  defp careful(fun) do
    fun.()
  rescue
    error ->
      Logger.error("The runner has to try again: #{kind(error)}")
      nil
  end

  # Without the values, because those can be from a project.
  defp kind({%kind{}, _}), do: inspect(kind)
  defp kind(%kind{}), do: inspect(kind)
  defp kind({reason, _}) when is_atom(reason), do: inspect(reason)
  defp kind(reason) when is_atom(reason), do: inspect(reason)
  defp kind(_), do: "unknown"

  @impl true
  def terminate(_reason, state) do
    for {ref, run} <- state.runs, do: stop(ref, run)
    careful(fn -> Desk.gone(state.name) end)
  end
end
