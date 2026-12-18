defmodule AgentboardWeb.Browser do
  @moduledoc """
  Drives Chromium over a pipe, with the DevTools protocol. `find/0` looks for the
  one in `CHROMIUM` first, and then for the usual names.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  use GenServer

  def find do
    case System.get_env("CHROMIUM") do
      path when path in [nil, ""] ->
        Enum.find_value(
          ~w(chromium chromium-browser google-chrome-stable google-chrome),
          fn name ->
            System.find_executable(name)
          end
        )

      path ->
        path
    end
  end

  def start_link(folder), do: GenServer.start_link(__MODULE__, folder)

  @doc "A new page with cookies of its own, as if it were someone else's browser."
  def page(browser) do
    %{"browserContextId" => context} = call(browser, nil, "Target.createBrowserContext", %{})
    target = %{url: "about:blank", browserContextId: context, width: 1000, height: 600}
    %{"targetId" => target} = call(browser, nil, "Target.createTarget", target)
    attach = %{targetId: target, flatten: true}
    %{"sessionId" => session} = call(browser, nil, "Target.attachToTarget", attach)
    {browser, session}
  end

  def visit(page, url), do: command(page, "Page.navigate", %{url: url})

  @doc "Runs a script in the page and returns its value."
  def eval(page, script) do
    params = %{expression: script, returnByValue: true, awaitPromise: true}

    case command(page, "Runtime.evaluate", params) do
      %{"exceptionDetails" => details} -> raise "#{script}\n#{inspect(details)}"
      %{"result" => result} -> result["value"]
    end
  end

  @doc "Waits until a script returns something true."
  def wait(page, script, seconds \\ 10), do: wait_until(page, script, now() + seconds * 1000)

  defp wait_until(page, script, deadline) do
    value =
      try do
        eval(page, "!!(#{script})")
      rescue
        # The page may be loading.
        error in RuntimeError -> if now() > deadline, do: reraise(error, __STACKTRACE__)
      end

    cond do
      value ->
        :ok

      now() > deadline ->
        raise "Waited in vain for: #{script}\nThe page: #{eval(page, "location.href + '\\n' + document.body.innerText")}"

      true ->
        Process.sleep(50)
        wait_until(page, script, deadline)
    end
  end

  @doc "Presses the keys for this text, one by one."
  def type(page, text) do
    for letter <- String.graphemes(text),
        do: command(page, "Input.dispatchKeyEvent", %{type: "char", text: letter})

    :ok
  end

  def enter(page) do
    key = %{key: "Enter", code: "Enter", windowsVirtualKeyCode: 13}
    command(page, "Input.dispatchKeyEvent", Map.merge(key, %{type: "keyDown", text: "\r"}))
    command(page, "Input.dispatchKeyEvent", Map.put(key, :type, "keyUp"))
    :ok
  end

  @doc "Presses a key that isn't text, such as ArrowDown, Tab or Escape."
  def press(page, key) do
    {code, number} =
      case key do
        "ArrowDown" -> {"ArrowDown", 40}
        "ArrowUp" -> {"ArrowUp", 38}
        "Tab" -> {"Tab", 9}
        "Escape" -> {"Escape", 27}
        _ -> raise ArgumentError, "unknown key: #{key}"
      end

    key = %{key: key, code: code, windowsVirtualKeyCode: number}
    command(page, "Input.dispatchKeyEvent", Map.put(key, :type, "rawKeyDown"))
    command(page, "Input.dispatchKeyEvent", Map.put(key, :type, "keyUp"))
    :ok
  end

  defp command({browser, session}, method, params), do: call(browser, session, method, params)

  defp call(browser, session, method, params) do
    case GenServer.call(browser, {:command, session, method, params}, 30_000) do
      %{"result" => result} -> result
      %{"error" => error} -> raise "#{method}: #{inspect(error)}"
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  @impl true
  def init(folder) do
    Process.flag(:trap_exit, true)

    # Chromium listens on 3 and answers on 4. It stops when 3 closes, so also when this does.
    flags =
      ~w(--headless --disable-gpu --no-first-run --remote-debugging-pipe --user-data-dir=#{folder})

    script = ~S(exec "$0" "$@" 3<&0 4>&1 </dev/null >/dev/null 2>&1)

    port =
      Port.open(
        {:spawn_executable, "/bin/sh"},
        [:binary, :exit_status, args: ["-c", script, find() | flags]]
      )

    {:ok, %{port: port, id: 0, waiting: %{}, buffer: ""}}
  end

  @impl true
  def handle_call({:command, session, method, params}, from, state) do
    id = state.id + 1
    message = %{id: id, method: method, params: params}
    message = if session, do: Map.put(message, :sessionId, session), else: message
    Port.command(state.port, [Jason.encode!(message), 0])
    {:noreply, %{state | id: id, waiting: Map.put(state.waiting, id, from)}}
  end

  @impl true
  def handle_info({port, {:data, data}}, %{port: port} = state) do
    {messages, [rest]} = (state.buffer <> data) |> String.split(<<0>>) |> Enum.split(-1)

    waiting =
      Enum.reduce(messages, state.waiting, fn message, waiting ->
        message = Jason.decode!(message)
        {from, waiting} = Map.pop(waiting, message["id"])
        if from, do: GenServer.reply(from, message)
        waiting
      end)

    {:noreply, %{state | buffer: rest, waiting: waiting}}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state),
    do: {:stop, {:chromium_stopped, status}, state}

  # Waits until it has stopped, because until then it writes in its folder.
  @impl true
  def terminate({:chromium_stopped, _}, _state), do: :ok

  def terminate(_reason, %{port: port}) do
    Port.command(port, [Jason.encode!(%{id: 0, method: "Browser.close"}), 0])

    receive do
      {^port, {:exit_status, _}} -> :ok
    after
      4_000 -> :ok
    end
  end
end
