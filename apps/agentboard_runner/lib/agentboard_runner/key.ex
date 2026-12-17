defmodule AgentboardRunner.Key do
  @moduledoc """
  The key for OpenRouter. The first of these that has one counts:

    1. `OPENROUTER_API_KEY` in the environment
    2. `OPENROUTER_API_KEY` in the file `.env`, at the top of this project
    3. the file that `save/2` writes in the runner's own folder

  No sandbox can see these files. Only the runner reads them, never the server.
  """
  alias Agentboard.Runs.Secrets

  @variable "OPENROUTER_API_KEY"

  @doc "Saves a key, instead of the one before."
  def save(home, key) do
    key = String.trim(key)

    if key =~ ~r/\A[[:graph:]]+\z/ do
      File.mkdir_p!(home)
      File.chmod!(home, 0o700)
      # Closed to others before anything is in it, and never half written.
      new = file(home) <> ".new"
      File.rm(new)
      File.write!(new, "")
      File.chmod!(new, 0o600)
      File.write!(new, key)
      File.rename!(new, file(home))
    else
      {:error, "That isn't a key."}
    end
  end

  @doc """
  Gets the key ready for `AgentboardRunner.OpenRouter`, and says whether there is one. It's
  taken out of the environment, which every program that we start could read.
  """
  def take(home) do
    from_environment = System.get_env(@variable)
    System.delete_env(@variable)

    case Enum.find([from_environment, from_env_file(), read(home)], &(&1 not in [nil, ""])) do
      nil ->
        false

      key ->
        Application.put_env(:agentboard_runner, :key, key)
        Secrets.know([key])
        true
    end
  end

  # Only this one line of it. The last one counts, as in a shell.
  defp from_env_file do
    with path when path != nil <- Application.get_env(:agentboard_runner, :env_file),
         {:ok, text} <- File.read(path) do
      text
      |> String.split(["\r\n", "\n"])
      |> Enum.reduce(nil, fn line, found -> value(line) || found end)
    else
      _ -> nil
    end
  end

  # With or without `export`, quotes, and a comment after it.
  defp value(line) do
    case Regex.run(
           ~r/\A\s*(?:export\s+)?#{@variable}\s*=\s*(?|"([^"]*)"|'([^']*)'|([^\s#"']*))/,
           line
         ) do
      [_, key] -> String.trim(key)
      nil -> nil
    end
  end

  defp read(home) do
    case File.read(file(home)) do
      {:ok, key} -> String.trim(key)
      {:error, _} -> nil
    end
  end

  defp file(home), do: Path.join(home, "openrouter-key")
end
