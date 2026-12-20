defmodule Agentboard.Meaning.Model do
  @moduledoc "What turns texts into vectors, for `Agentboard.Meaning`."

  @doc "Whether it can be asked now. It takes a while to load."
  @callback ready?() :: boolean()

  @doc "Its name and version. Vectors of another one can't be compared with its own."
  @callback name() :: String.t()

  @doc "A list of 384 numbers for each text."
  @callback vectors([String.t()]) :: {:ok, [[float()]]} | :error
end
