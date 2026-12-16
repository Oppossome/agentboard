defmodule AgentboardWeb.BadLine do
  @moduledoc """
  A proxy between the browser and the server that can make the connection bad.

    * `:good` - passes everything on
    * `{:slow, ms}` - passes everything on, later, in each direction
    * `:cut` - closes every connection and takes no new ones
    * `:silent` - keeps connections open, but nothing arrives any more
    * `:no_answers` - the server hears the browser, but not the other way round

  A connection that lost something stays silent for good, as a real one would be
  useless from then on. New ones follow the new mode.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  use GenServer

  def start_link(server_port), do: GenServer.start_link(__MODULE__, server_port)
  def port(line), do: GenServer.call(line, :port)
  def set(line, mode), do: GenServer.call(line, {:set, mode})

  @impl true
  def init(server_port) do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

    line = self()
    spawn_link(fn -> accept(listener, line) end)
    {:ok, %{listener: listener, server: server_port, mode: :good, sockets: []}}
  end

  @impl true
  def handle_call(:port, _from, state) do
    {:ok, port} = :inet.port(state.listener)
    {:reply, port, state}
  end

  def handle_call({:set, mode}, _from, state) do
    if mode == :cut, do: Enum.each(state.sockets, &:gen_tcp.close/1)
    {:reply, :ok, %{state | mode: mode, sockets: if(mode == :cut, do: [], else: state.sockets)}}
  end

  def handle_call(:mode, _from, state), do: {:reply, state.mode, state}

  def handle_call({:connected, browser}, _from, %{mode: :cut} = state) do
    :gen_tcp.close(browser)
    {:reply, :closed, state}
  end

  def handle_call({:connected, browser}, _from, state) do
    case :gen_tcp.connect({127, 0, 0, 1}, state.server, [:binary, active: false]) do
      {:ok, server} ->
        {:reply, {:ok, server}, %{state | sockets: [browser, server | state.sockets]}}

      {:error, _} ->
        :gen_tcp.close(browser)
        {:reply, :closed, state}
    end
  end

  defp accept(listener, line) do
    {:ok, browser} = :gen_tcp.accept(listener)
    :ok = :gen_tcp.controlling_process(browser, line)

    with {:ok, server} <- GenServer.call(line, {:connected, browser}) do
      spawn(fn -> pass(browser, server, :to_server, line) end)
      spawn(fn -> pass(server, browser, :to_browser, line) end)
    end

    accept(listener, line)
  end

  # Reads without waiting for the delay, so that a slow line isn't also a narrow one.
  defp pass(from, to, direction, line) do
    writer = spawn(fn -> write(to) end)
    read(from, writer, direction, line, false)
  end

  defp read(from, writer, direction, line, dead?) do
    case :gen_tcp.recv(from, 0) do
      {:ok, data} ->
        mode = GenServer.call(line, :mode)
        dead? = dead? or mode == :silent or (mode == :no_answers and direction == :to_browser)
        delay = with {:slow, ms} <- mode, do: ms, else: (_ -> 0)
        if not dead?, do: send(writer, {:data, data, now() + delay})
        read(from, writer, direction, line, dead?)

      {:error, _} ->
        # Silence also hides that the other side is gone.
        if not dead? and GenServer.call(line, :mode) != :silent, do: send(writer, :close)
    end
  catch
    :exit, _ -> :ok
  end

  defp write(to) do
    receive do
      {:data, data, at} ->
        Process.sleep(max(at - now(), 0))
        :gen_tcp.send(to, data)
        write(to)

      :close ->
        :gen_tcp.close(to)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
