defmodule Mix.Tasks.Agentboard.Key do
  @shortdoc "Saves the OpenRouter key, which agents need"
  @moduledoc """
  Asks for the key from OpenRouter and saves it in a file that only you can read. You get
  one at https://openrouter.ai/keys.

      $ mix agentboard.key

  Agents can work a few seconds later. If you change the key, restart the server.
  """
  use Boundary, classify_to: AgentboardRunner
  use Mix.Task
  alias AgentboardRunner.Key

  @requirements ["app.config"]

  @impl true
  def run(_) do
    hidden = if terminal("-echo"), do: " It isn't shown", else: ""

    key =
      try do
        IO.gets("Paste the key.#{hidden}: ")
      after
        terminal("echo")
      end

    Mix.shell().info("")

    case is_binary(key) && Key.save(AgentboardRunner.home(), key) do
      :ok -> Mix.shell().info("Saved.")
      {:error, reason} -> Mix.raise(reason)
      false -> Mix.raise("There was no key.")
    end
  end

  # What we start has no terminal of its own, so it has to find ours. There may be none, such
  # as when the key comes from another program.
  defp terminal(echo) do
    script = ~S{stty "$1" <"/dev/$(ps -o tty= -p "$2" | tr -d ' ')"}
    args = ["-c", script, "sh", echo, System.pid()]
    match?({_, 0}, System.cmd("sh", args, stderr_to_stdout: true))
  end
end
