defmodule AgentboardWeb.RunnerProgramTest do
  use AgentboardWeb.ConnCase
  import ExUnit.CaptureIO
  alias Agentboard.{Repo, Runs.Runner}
  alias AgentboardWeb.RunnerProgram

  @moduletag :capture_log
  @moduletag :tmp_dir

  # Writes its number in a file each time it starts, and ends like the real one.
  defp program(dir, then \\ "cat") do
    file = Path.join(dir, "started")
    File.write!(file, "")
    [command: ["sh", "-c", "echo $$ >> '#{file}'; #{then}"], look: 10, soonest: 10]
  end

  defp started(dir), do: dir |> Path.join("started") |> File.read!() |> String.split()

  defp wait_until(fun, tries \\ 500) do
    cond do
      fun.() ->
        :ok

      tries == 0 ->
        flunk("It never happened")

      true ->
        receive do
        after
          10 -> wait_until(fun, tries - 1)
        end
    end
  end

  defp running?(pid), do: match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))

  test "it starts again when it ends", %{tmp_dir: dir} do
    start_supervised!({RunnerProgram, program(dir)})
    wait_until(fn -> length(started(dir)) == 1 end)
    [first] = started(dir)
    System.cmd("kill", ["-9", first])
    wait_until(fn -> length(started(dir)) == 2 end)
  end

  test "it ends with the server, also when that is killed", %{tmp_dir: dir} do
    pid = start_supervised!({RunnerProgram, program(dir)}, restart: :temporary)
    wait_until(fn -> started(dir) != [] end)
    [first] = started(dir)
    assert running?(first)
    Process.exit(pid, :kill)
    wait_until(fn -> not running?(first) end)
  end

  test "it waits while another runner is there", %{tmp_dir: dir} do
    Runner.seen("another", [], true)
    pid = start_supervised!({RunnerProgram, program(dir)})
    for _ <- 1..5, do: :sys.get_state(pid)
    refute_receive :never, 60
    assert started(dir) == []
    Repo.delete_all(Runner)
    wait_until(fn -> length(started(dir)) == 1 end)
  end

  test "what it says can be seen in the terminal", %{tmp_dir: dir} do
    said =
      capture_io(fn ->
        {:ok, pid} = RunnerProgram.start_link(program(dir, "echo hello; cat"))
        wait_until(fn -> started(dir) != [] end)
        refute_receive :never, 100
        GenServer.stop(pid)
      end)

    assert said =~ "[agents] hello"
  end

  test "a missing program doesn't take the server along", %{tmp_dir: dir} do
    pid = start_supervised!({RunnerProgram, command: ["no-such-program"], cd: dir})
    assert %{port: nil} = :sys.get_state(pid)
  end

  test "without a server nothing is started" do
    assert RunnerProgram.children() == []
  end
end
