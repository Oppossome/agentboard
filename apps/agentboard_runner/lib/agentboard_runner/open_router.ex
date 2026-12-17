defmodule AgentboardRunner.OpenRouter do
  @moduledoc """
  Asks models on OpenRouter. The only part of the runner that uses the network, and the
  only one that reads the key.

  It sends nothing that says who we are.
  """
  @behaviour AgentboardRunner.Model

  @url "https://openrouter.ai/api/v1"
  @minutes 5
  @prices_for :timer.hours(1)
  # Those that say: not now.
  @busy [408, 409, 425, 429, 500, 502, 503, 504, 520, 522, 524, 529]

  @impl true
  def about(model) do
    with {:ok, models} <- models() do
      case models[model] do
        nil -> {:error, "OpenRouter has no model called #{model}."}
        %{} = found -> describe(model, found)
      end
    end
  end

  # All of them at once, and again after an hour.
  defp models do
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get(__MODULE__, nil) do
      {at, models} when now - at < @prices_for ->
        {:ok, models}

      _ ->
        case Req.get(client(), url: "/models", receive_timeout: 30_000) do
          {:ok, %{status: 200, body: %{"data" => list}}} when is_list(list) ->
            models =
              Map.new(list, &{&1["id"], Map.take(&1, ~w(pricing context_length top_provider))})

            :persistent_term.put(__MODULE__, {now, models})
            {:ok, models}

          _ ->
            {:error, "OpenRouter doesn't say what its models cost."}
        end
    end
  end

  defp describe(model, found) do
    top = found["top_provider"] || %{}
    prices = all_prices(found["pricing"])
    context = top["context_length"] || found["context_length"] || 32_000

    # Some cost more for long requests, for thinking, or for remembering a request. The
    # highest counts.
    about = %{
      prompt: highest(prices, ~w(prompt input_cache_write input_cache_write_1h)),
      completion: highest(prices, ~w(completion internal_reasoning)),
      request: highest(prices, ~w(request)),
      context: context,
      longest: top["max_completion_tokens"] || context
    }

    if Enum.any?([about.prompt, about.completion, about.request], &(&1 < 0)) or prices == [],
      do: {:error, "#{model} has no fixed price."},
      else: {:ok, about}
  end

  # Prices are in a map, and so are those that only count sometimes, at any depth.
  defp all_prices(%{} = map), do: Enum.flat_map(map, fn {key, value} -> price(key, value) end)
  defp all_prices(list) when is_list(list), do: Enum.flat_map(list, &all_prices/1)
  defp all_prices(_), do: []

  defp price(key, value) when is_binary(value) do
    case Float.parse(value) do
      {number, ""} -> [{key, number}]
      _ -> []
    end
  end

  defp price(key, value) when is_number(value), do: [{key, value / 1}]
  defp price(_key, value), do: all_prices(value)

  # One without a fixed price says -1.
  defp highest(prices, keys) do
    found = for {key, price} <- prices, key in keys, do: price
    if Enum.any?(found, &(&1 < 0)), do: -1.0, else: Enum.max(found, fn -> 0.0 end)
  end

  @impl true
  def ask(request) do
    case Req.post(client(), url: "/chat/completions", json: request) do
      {:ok, %{status: 200, body: %{"error" => %{} = error}}} ->
        refused(error["code"], error["message"], false, nil)

      {:ok, %{status: 200, body: %{"choices" => [%{"error" => %{} = error} | _]} = body}} ->
        refused(error["code"], error["message"], body["usage"] == nil, nil)

      {:ok,
       %{status: 200, body: %{"choices" => [%{"message" => %{} = message} = choice | _]} = body}} ->
        {:ok, %{message: message, finish: choice["finish_reason"], cost: cost(body["usage"])}}

      {:ok, %{status: 200}} ->
        refused(502, "An answer that can't be read.", false, nil)

      {:ok, %{status: status, body: body} = response} ->
        text = if is_map(body), do: get_in(body, ["error", "message"])
        refused(status, text, status in 400..499 or status == 503, wait(response))

      {:error, error} ->
        # It may have arrived, and then it costs something.
        refused(504, Exception.message(error), false, nil)
    end
  end

  defp refused(code, text, free, wait) do
    reason = "OpenRouter says: #{if is_binary(text), do: text, else: code}"
    again = if code in @busy or wait != nil, do: wait || 2_000
    {:error, %{reason: reason, free: free, again: again}}
  end

  defp wait(response) do
    with [value | _] <- Req.Response.get_header(response, "retry-after"),
         {seconds, ""} when seconds >= 0 <- Integer.parse(value) do
      min(seconds, 120) * 1_000
    else
      _ -> nil
    end
  end

  defp cost(%{"cost" => cost}) when is_number(cost) and cost >= 0,
    do: ceil(Float.round(cost * 1_000_000 / 1, 3))

  defp cost(_), do: nil

  defp client do
    [
      base_url: @url,
      # Each try is paid for, so the worker decides about the next one.
      retry: false,
      redirect: false,
      receive_timeout: @minutes * 60_000
    ]
    |> Keyword.merge(Application.get_env(:agentboard_runner, :request, []))
    |> Req.new()
    |> Req.merge(auth: {:bearer, Application.fetch_env!(:agentboard_runner, :key)})
  end
end
