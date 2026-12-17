defmodule AgentboardRunner.FakeModel do
  @moduledoc "A model that follows a script: one function for each request, or an answer."
  use Boundary, top_level?: true, check: [in: false, out: false]
  use Agent
  @behaviour AgentboardRunner.Model

  def start_link(script) when is_list(script) do
    about = %{prompt: 0.0, completion: 0.0, request: 0.0, context: 100_000, longest: 1_000}
    Agent.start_link(fn -> %{script: script, asked: [], about: about} end, name: __MODULE__)
  end

  @doc "Gives it more to say."
  def more(script), do: Agent.update(__MODULE__, &%{&1 | script: &1.script ++ script})

  def cost(prices), do: Agent.update(__MODULE__, &%{&1 | about: Map.merge(&1.about, prices)})

  @doc "All requests so far, the first one first."
  def asked, do: Agent.get(__MODULE__, &Enum.reverse(&1.asked))

  @impl true
  def about(_), do: {:ok, Agent.get(__MODULE__, & &1.about)}

  @impl true
  def ask(request) do
    # As it arrives on the other side.
    request = request |> Jason.encode!() |> Jason.decode!()

    next =
      Agent.get_and_update(__MODULE__, fn state ->
        {next, rest} = List.pop_at(state.script, 0)
        {next, %{state | script: rest, asked: [request | state.asked]}}
      end)

    case next do
      nil -> says("")
      fun when is_function(fun) -> fun.(request)
      answer -> answer
    end
  end

  def says(text, more \\ %{}) do
    message = Map.merge(%{"role" => "assistant", "content" => text}, more)
    {:ok, %{message: message, finish: "stop", cost: 10}}
  end

  @doc "An answer that uses tools, as `{name, arguments}`."
  def uses(calls, more \\ %{}) do
    calls =
      for {name, args} <- List.wrap(calls) do
        args = if is_binary(args), do: args, else: Jason.encode!(args)

        %{
          "id" => "call-#{System.unique_integer([:positive])}",
          "type" => "function",
          "function" => %{"name" => name, "arguments" => args}
        }
      end

    says(nil, Map.put(more, "tool_calls", calls))
  end

  @doc "What the tools returned to the last answer."
  def results(request) do
    request["messages"]
    |> Enum.reverse()
    |> Enum.take_while(&(&1["role"] == "tool"))
    |> Enum.reverse()
    |> Enum.map(& &1["content"])
  end
end
