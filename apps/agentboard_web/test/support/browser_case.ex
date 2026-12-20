defmodule AgentboardWeb.BrowserCase do
  @moduledoc """
  For tests in a real browser. Each gets a `browser` and the port of the `server`.

  Each page uses its own connection to the database, and the tests clean up after
  themselves. In the sandbox all share one, which is lost when a page is closed
  while it reads.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  use ExUnit.CaseTemplate
  alias Agentboard.{DataCase, Repo}
  alias AgentboardWeb.Browser
  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      @moduletag :browser
      @moduletag timeout: 120_000
      import Agentboard.Fixtures
      import AgentboardWeb.BrowserCase
    end
  end

  setup_all do
    Browser.find() || raise "The browser tests need Chromium. Set CHROMIUM to its path."
    0 = Esbuild.install_and_run(:agentboard_web, [])
    config = Application.fetch_env!(:agentboard_web, AgentboardWeb.Endpoint)
    Application.put_env(:agentboard_web, AgentboardWeb.Endpoint, [{:server, true} | config])
    stop_server()

    on_exit(fn ->
      Application.put_env(:agentboard_web, AgentboardWeb.Endpoint, config)
      start_server()
    end)

    %{server: config[:http][:port]}
  end

  setup do
    folder = Path.join(System.tmp_dir!(), "agentboard-#{System.unique_integer([:positive])}")
    Sandbox.mode(Repo, :auto)
    start_server()

    on_exit(fn ->
      stop_server()
      DataCase.clean()
      Sandbox.mode(Repo, :manual)
      remove(folder)
    end)

    %{browser: start_supervised!({Browser, folder})}
  end

  def stop_server,
    do: Supervisor.terminate_child(AgentboardWeb.Supervisor, AgentboardWeb.Endpoint)

  def start_server do
    {:ok, _} = Supervisor.restart_child(AgentboardWeb.Supervisor, AgentboardWeb.Endpoint)
  end

  # Chromium may still be writing while it stops.
  defp remove(folder, tries \\ 50) do
    with {:error, _, _} when tries > 0 <- File.rm_rf(folder) do
      Process.sleep(100)
      remove(folder, tries - 1)
    end
  end

  @doc "A page in which this member is logged in, through the login page."
  def logged_in(browser, port, member) do
    page = Browser.page(browser)
    Browser.visit(page, "http://localhost:#{port}/login")
    Browser.wait(page, "document.querySelector('#login-form')")

    Browser.eval(page, """
    document.getElementsByName("login[name]")[0].value = "#{member.name}"
    document.getElementsByName("login[password]")[0].value = "#{Agentboard.Fixtures.password()}"
    document.querySelector("#login-form").requestSubmit()
    """)

    Browser.wait(page, "document.querySelector('#rail-inbox')")
    page
  end

  @doc """
  How many seconds the connection may need to come back. LiveView notices silence after two
  heartbeats, and then tries again after up to 5 seconds.
  """
  def back, do: 45

  @doc "Waits until these are the messages in the open thread."
  def thread_said_is(page, texts, seconds \\ 10) do
    said =
      "[...document.querySelectorAll('#thread-replies .said')].map(p => p.textContent.trim())"

    texts = texts |> Jason.encode!() |> Jason.encode!()
    Browser.wait(page, "JSON.stringify(#{said}) === #{texts}", seconds)
  end

  @doc "Goes somewhere, and waits until the page is connected."
  def go(page, port, path) do
    Browser.visit(page, "http://localhost:#{port}#{path}")

    Browser.wait(
      page,
      "location.pathname + location.search === '#{path}' && document.querySelector('[data-phx-main].phx-connected')"
    )
  end
end
