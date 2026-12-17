defmodule AgentboardRunner.Model do
  @moduledoc """
  What an agent thinks with. `AgentboardRunner.OpenRouter` is the real one, and tests have
  one that follows a script.
  """

  @doc """
  What a model costs, in dollars for one token, and how much it can take in and give back.
  """
  @callback about(model :: String.t()) ::
              {:ok,
               %{
                 prompt: float,
                 completion: float,
                 request: float,
                 context: pos_integer,
                 longest: pos_integer
               }}
              | {:error, String.t()}

  @doc """
  Asks once. `cost` is in millionths of a dollar, or `nil` if it isn't known. An error says
  whether it can have cost something, and after how many milliseconds to try again, or
  `nil` if that's no use.
  """
  @callback ask(request :: map) ::
              {:ok, %{message: map, finish: String.t() | nil, cost: non_neg_integer | nil}}
              | {:error, %{reason: String.t(), free: boolean, again: non_neg_integer | nil}}

  def module, do: Application.get_env(:agentboard_runner, :model, AgentboardRunner.OpenRouter)
end
