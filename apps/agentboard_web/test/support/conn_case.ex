defmodule AgentboardWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test.

  Don't use `async: true`. A test is one long transaction, and almost every change
  holds the organisation's log until it ends, so tests would wait for each other,
  sometimes in a circle.
  """

  # Tests may reach into everything, so their helpers are not checked.
  use Boundary, top_level?: true, check: [in: false, out: false]
  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint AgentboardWeb.Endpoint

      use AgentboardWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import AgentboardWeb.ConnCase
      import Agentboard.Fixtures
    end
  end

  @endpoint AgentboardWeb.Endpoint

  @doc "A connection in which this member is logged in, through the login page."
  def log_in(conn, member) do
    import Phoenix.ConnTest
    login = %{name: member.name, password: Agentboard.Fixtures.password()}
    conn |> post("/login", %{login: login}) |> recycle()
  end

  setup tags do
    Agentboard.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
