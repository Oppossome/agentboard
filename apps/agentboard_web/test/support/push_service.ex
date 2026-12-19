defmodule AgentboardWeb.PushService do
  @moduledoc """
  Plays the push service and the browser behind it: keeps what the server sends, and reads it
  with the browser's own key.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]

  @doc "A browser that can be reached, as what it says about itself and what only it knows."
  def browser(name \\ "one") do
    {public, private} = :crypto.generate_key(:ecdh, :secp256r1)
    secret = :crypto.strong_rand_bytes(16)

    said = %{
      "endpoint" => "https://push.example.com/#{name}",
      "p256dh" => Base.url_encode64(public, padding: false),
      "auth" => Base.url_encode64(secret, padding: false),
      "zone" => "Europe/Berlin"
    }

    {said, {public, private, secret}}
  end

  @doc "From now on it answers with this status, and the test gets `{:sent, conn, body}`."
  def answer(status, headers \\ []) do
    test = self()

    Req.Test.stub(AgentboardWeb.Push, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:sent, conn, body})
      conn = Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_resp_header(c, k, v) end)
      Plug.Conn.send_resp(conn, status, "thanks")
    end)
  end

  @doc "Reads a message the way a browser does."
  def decrypt(body, {public, private, secret}) do
    <<salt::binary-size(16), _size::32, 65, theirs::binary-size(65), text::binary>> = body
    hmac = &:crypto.mac(:hmac, :sha256, &1, &2)
    shared = :crypto.compute_key(:ecdh, theirs, private, :secp256r1)
    input = hmac.(hmac.(secret, shared), "WebPush: info\0" <> public <> theirs <> <<1>>)
    start = hmac.(salt, input)
    key = binary_part(hmac.(start, "Content-Encoding: aes128gcm\0" <> <<1>>), 0, 16)
    nonce = binary_part(hmac.(start, "Content-Encoding: nonce\0" <> <<1>>), 0, 12)
    length = byte_size(text) - 16
    <<text::binary-size(length), check::binary>> = text
    plain = :crypto.crypto_one_time_aead(:aes_128_gcm, key, nonce, text, "", check, false)
    # It ends with a 2.
    binary_part(plain, 0, byte_size(plain) - 1)
  end
end
