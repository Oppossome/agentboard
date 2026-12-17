defmodule AgentboardRunner.OpenRouterTest do
  @moduledoc "With made-up answers, that follow what OpenRouter's documentation says."
  use ExUnit.Case
  alias AgentboardRunner.OpenRouter

  @url "https://openrouter.ai/api/v1"

  setup do
    Application.put_env(:agentboard_runner, :key, "test-key")
    Application.put_env(:agentboard_runner, :request, plug: {Req.Test, __MODULE__})
    :persistent_term.erase(OpenRouter)

    on_exit(fn ->
      Application.delete_env(:agentboard_runner, :key)
      Application.delete_env(:agentboard_runner, :request)
      :persistent_term.erase(OpenRouter)
    end)
  end

  defp models(models) do
    Req.Test.stub(__MODULE__, fn conn ->
      assert Plug.Conn.request_url(conn) == @url <> "/models"
      Req.Test.json(conn, %{data: models})
    end)
  end

  defp answer(status, body, headers \\ []) do
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      assert Plug.Conn.request_url(conn) == @url <> "/chat/completions"
      {:ok, sent, conn} = Plug.Conn.read_body(conn)
      send(test, {:sent, conn.req_headers, Jason.decode!(sent)})

      headers
      |> Enum.reduce(conn, fn {k, v}, conn -> Plug.Conn.put_resp_header(conn, k, v) end)
      |> Plug.Conn.put_status(status)
      |> Req.Test.json(body)
    end)

    OpenRouter.ask(%{model: "a/model", messages: []})
  end

  test "the highest price of a model counts" do
    models([
      %{
        id: "a/model",
        context_length: 200_000,
        top_provider: %{context_length: 100_000, max_completion_tokens: 8_000},
        pricing: %{
          prompt: "0.000003",
          completion: "0.000015",
          request: "0",
          image: "5",
          input_cache_write: "0.00000375",
          overrides: [%{min_prompt_tokens: 200_000, prompt: "0.000006", completion: "0.00003"}]
        }
      },
      %{id: "a/free", context_length: 1000, pricing: %{prompt: "0", completion: "0"}},
      %{id: "a/router", context_length: 1000, pricing: %{prompt: "-1", completion: "-1"}},
      %{id: "a/odd", context_length: 1000}
    ])

    assert {:ok, about} = OpenRouter.about("a/model")

    assert about == %{
             prompt: 0.000006,
             completion: 0.00003,
             request: 0.0,
             context: 100_000,
             longest: 8_000
           }

    assert {:ok, %{prompt: +0.0, longest: 1000}} = OpenRouter.about("a/free")
    assert {:error, "a/router has no fixed price."} = OpenRouter.about("a/router")
    assert {:error, _} = OpenRouter.about("a/odd")
    assert {:error, "OpenRouter has no model" <> _} = OpenRouter.about("a/other")
  end

  test "an answer has a cost, rounded up" do
    body = %{
      choices: [
        %{message: %{role: "assistant", content: "Hi", reasoning: "Hm"}, finish_reason: "stop"}
      ],
      usage: %{cost: 0.0000123}
    }

    assert {:ok, %{message: %{"content" => "Hi", "reasoning" => "Hm"}, finish: "stop", cost: 13}} =
             answer(200, body)

    assert_received {:sent, headers, %{"model" => "a/model"}}
    assert {"authorization", "Bearer test-key"} in headers
    # Nothing says who we are.
    for {name, _} <- headers, do: refute(name in ~w(http-referer x-title from))

    assert {:ok, %{cost: nil}} = answer(200, Map.delete(body, :usage))
    assert {:ok, %{cost: 0}} = answer(200, %{body | usage: %{cost: 0}})
  end

  test "errors say whether to try again, and whether they can have cost something" do
    error = %{error: %{code: 1, message: "No"}}

    assert {:error, %{free: true, again: 2_000, reason: "OpenRouter says: No"}} =
             answer(429, error)

    assert {:error, %{free: true, again: 7_000}} = answer(429, error, [{"retry-after", "7"}])
    assert {:error, %{free: true, again: 120_000}} = answer(503, error, [{"retry-after", "9999"}])
    assert {:error, %{free: false, again: 2_000}} = answer(502, error)

    for status <- [400, 401, 402, 404],
        do: assert({:error, %{free: true, again: nil}} = answer(status, error))

    # Those that come with the status for success.
    assert {:error, %{free: false, again: 2_000}} =
             answer(200, %{error: %{code: 502, message: "No"}})

    choice = %{error: %{code: 400, message: "No"}, message: %{content: ""}}
    assert {:error, %{again: nil}} = answer(200, %{choices: [choice]})
    assert {:error, %{free: false}} = answer(200, %{choices: []})
  end

  test "without a connection it tries again, and it may have cost something" do
    Req.Test.stub(__MODULE__, &Req.Test.transport_error(&1, :timeout))
    assert {:error, %{free: false, again: 2_000} = error} = OpenRouter.ask(%{})
    refute inspect(error) =~ "test-key"
  end
end
