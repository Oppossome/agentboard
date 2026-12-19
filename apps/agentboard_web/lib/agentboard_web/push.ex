defmodule AgentboardWeb.Push do
  @moduledoc """
  Sends a notification to a browser, through the push service of whoever made it. See
  `Agentboard.Notifications` for what is sent, and `priv/static/sw.js` for what the browser does
  with it.

  The standards are RFC 8030 for sending, RFC 8291 for encrypting and RFC 8292 for showing who
  sends. The service sees which browser gets something and when, but not what.
  """
  @behaviour Agentboard.Notifications.Sender
  use AgentboardWeb, :verified_routes
  use Gettext, backend: AgentboardWeb.Gettext
  import AgentboardWeb.InboxParts, only: [item_path: 1, in_words: 1]

  # A browser that stays closed for longer doesn't get it any more.
  @day 24 * 60 * 60
  # The service refuses more than 4096 bytes. Two lists with this many tags still fit.
  @most_tags 50

  @impl true
  def deliver(%{browser: browser} = push) do
    message = push |> message() |> Jason.encode!()
    # Something new about the same thing replaces what hasn't arrived yet.
    [%{tag: tag, why: why} | _] = push.items

    headers = [
      {"authorization", authorization(browser.endpoint, push.keys)},
      {"content-encoding", "aes128gcm"},
      {"content-type", "application/octet-stream"},
      {"ttl", to_string(@day)},
      {"topic", tag},
      # Only what is urgent wakes a phone that saves its battery.
      {"urgency", if(why in [:hold, :meet], do: "high", else: "normal")}
    ]

    [
      url: browser.endpoint,
      headers: headers,
      body: encrypt(message, browser.public, browser.secret),
      # The service is whatever address the browser gave, so it can't lead us elsewhere.
      redirect: false,
      retry: false,
      receive_timeout: 15_000,
      # Nobody reads what it says, only whether it worked.
      into: fn {:data, _}, answer -> {:halt, answer} end
    ]
    |> Keyword.merge(Application.get_env(:agentboard_web, :push_request, []))
    |> Req.post()
    |> result()
  end

  defp result({:ok, %{status: status}}) when status in 200..299, do: :ok
  defp result({:ok, %{status: status}}) when status in [404, 410], do: :gone

  defp result({:ok, %{status: status} = response}) when status == 429 or status >= 500 do
    with [value | _] <- Req.Response.get_header(response, "retry-after"),
         {seconds, ""} when seconds > 0 <- Integer.parse(value) do
      {:later, min(seconds, 60 * 60)}
    else
      _ -> {:error, "The push service answered #{status}."}
    end
  end

  defp result({:ok, %{status: status}}), do: {:refused, "The push service answered #{status}."}
  defp result({:error, _}), do: {:error, "The push service can't be reached."}

  ## What it says

  @doc "What the browser gets, as a map."
  def message(%{items: items, choices: choices, still: still}) do
    {title, body} = words(items, choices.show)

    message = %{
      title: clip(title, 120),
      body: clip(body, 200),
      path: path(items),
      tags: items |> Enum.map(& &1.tag) |> Enum.take(@most_tags),
      at: System.os_time(:millisecond)
    }

    # Without the list, the browser takes nothing away.
    if length(still) <= @most_tags, do: Map.put(message, :still, still), else: message
  end

  defp path([item]), do: item_path(item)
  defp path(_), do: ~p"/"

  # Someone else may look at the screen.
  defp words(items, false),
    do: {things(length(items)), gettext("Open agentboard to see what it is")}

  defp words([item], true), do: in_words(item)

  defp words(items, true),
    do: {things(length(items)), Enum.map_join(items, " · ", &clip(elem(in_words(&1), 0), 40))}

  defp things(count), do: ngettext("Something needs you", "%{count} things need you", count)

  defp clip(text, most) do
    text = text |> String.split() |> Enum.join(" ")

    cond do
      String.length(text) > most -> clip(String.slice(text, 0, most - 1), most) <> "…"
      # One letter can be made of many parts.
      byte_size(text) > most * 4 -> "…"
      true -> text
    end
  end

  ## Who sends it

  defp authorization(endpoint, {public, private}) do
    %URI{scheme: scheme, host: host} = URI.parse(endpoint)

    claims = %{
      aud: "#{scheme}://#{host}",
      exp: System.os_time(:second) + 12 * 60 * 60,
      sub: contact()
    }

    signed =
      code(Jason.encode!(%{typ: "JWT", alg: "ES256"})) <> "." <> code(Jason.encode!(claims))

    "vapid t=#{signed}.#{code(sign(signed, private))}, k=#{code(public)}"
  end

  # The services want an address to ask about trouble, and it has to be HTTPS.
  defp contact,
    do:
      AgentboardWeb.Endpoint.url()
      |> URI.parse()
      |> Map.put(:scheme, "https")
      |> Map.put(:port, nil)
      |> URI.to_string()

  # Erlang writes the two numbers of a signature its own way. Here each has 32 bytes.
  defp sign(text, private) do
    signature = :crypto.sign(:ecdsa, :sha256, text, [private, :secp256r1])
    {_, r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", signature)
    <<r::256, s::256>>
  end

  ## Encrypting

  @doc """
  Encrypts a message so that only one browser can read it. The last two arguments are for
  comparing with the example in the standard.
  """
  def encrypt(
        message,
        public,
        secret,
        {mine, private} \\ :crypto.generate_key(:ecdh, :secp256r1),
        salt \\ :crypto.strong_rand_bytes(16)
      ) do
    shared = :crypto.compute_key(:ecdh, public, private, :secp256r1)
    start = secret |> hmac(shared) |> hmac(["WebPush: info", 0, public, mine, 1])
    key = salt |> hmac(start) |> hmac(["Content-Encoding: aes128gcm", 0, 1]) |> binary_part(0, 16)
    nonce = salt |> hmac(start) |> hmac(["Content-Encoding: nonce", 0, 1]) |> binary_part(0, 12)

    # 2 says that this is the last part, and there is only one.
    {text, check} =
      :crypto.crypto_one_time_aead(:aes_128_gcm, key, nonce, [message, 2], "", true)

    <<salt::binary, 4096::32, byte_size(mine)>> <> mine <> text <> check
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
  defp code(data), do: Base.url_encode64(data, padding: false)
end
