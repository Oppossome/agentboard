defmodule AgentboardRunner do
  @moduledoc """
  Makes agents work. It's a second program next to the web server, and both only talk to
  the database. The server starts it, with `mix agentboard.runner --with-server`.

    * `Keeper` looks for work and starts a `Worker` for each run
    * `Worker` talks to the model and does what it asks for
    * `Tools` are the things it can ask for
    * `Sandbox` is the only place where files of a project are touched and commands run
    * `Project` has the projects, and a copy of one for each issue
    * `OpenRouter` talks to the model provider, and commands in the sandbox can use the network

  What an agent may do is never decided here. `Agentboard.Desk` is asked each time.
  """
  use Boundary,
    deps: [Agentboard, Agentboard.Desk],
    exports: [],
    check: [aliases: true]

  alias AgentboardRunner.{Keeper, Sandbox}

  @doc "The folder with the copies, and with the projects or links to them."
  def home,
    do:
      Path.expand(
        System.get_env("AGENTBOARD_HOME") || Application.fetch_env!(:agentboard_runner, :home)
      )

  @doc """
  Starts looking for work, after `Key.take/1` has found a key. Returns the supervisor
  and why there is no sandbox, or `nil`. Without one, agents only answer in chats.
  """
  def start(home) do
    {box, why} =
      case Sandbox.new(
             home: home,
             read: folders(),
             memory: System.get_env("AGENTBOARD_SANDBOX_MEMORY")
           ) do
        {:ok, box} -> {box, nil}
        {:error, why} -> {nil, why}
      end

    children = [
      {Task.Supervisor, name: AgentboardRunner.Workers},
      {Keeper, name: name(), home: home, box: box}
    ]

    # Without the keeper nobody stops the workers, so they end with it.
    with {:ok, pid} <- Supervisor.start_link(children, strategy: :one_for_all, name: __MODULE__),
         do: {:ok, pid, why}
  end

  defp folders, do: String.split(System.get_env("AGENTBOARD_SANDBOX_READ") || "", ":", trim: true)

  # Another one each time, because several can run.
  defp name, do: "runner-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
end
