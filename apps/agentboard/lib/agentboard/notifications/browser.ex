defmodule Agentboard.Notifications.Browser do
  @moduledoc """
  A browser in which someone turned notifications on. Its maker runs a push service, and
  `endpoint` is the address there that reaches this one browser. `public` and `secret` are
  for encrypting, so that the service can't read what is sent.

  It belongs to a session, and is gone when that ends.
  """
  use Agentboard.Schema
  import Ecto.Query
  alias Agentboard.Accounts
  alias Agentboard.Accounts.Session

  @type t :: %__MODULE__{}

  schema "push_browsers" do
    field :endpoint, :string, redact: true
    field :public, :binary
    field :secret, :binary, redact: true
    belongs_to :member, Agentboard.Members.Member
    belongs_to :session, Session
    timestamps(updated_at: false)
  end

  @doc "Reads what a browser said about itself."
  def new(%{"endpoint" => endpoint, "p256dh" => public, "auth" => secret})
      when is_binary(endpoint) and is_binary(public) and is_binary(secret) do
    with true <- address?(endpoint),
         {:ok, public} <- Base.url_decode64(public, padding: false),
         {:ok, <<_::binary-size(16)>> = secret} <- Base.url_decode64(secret, padding: false),
         true <- point?(public) do
      {:ok, %__MODULE__{endpoint: endpoint, public: public, secret: secret}}
    else
      _ -> {:error, :invalid}
    end
  end

  def new(_), do: {:error, :invalid}

  # Whoever is logged in chooses this address, and the server calls it. So it can't be one
  # that only the server reaches, such as another program next to it.
  defp address?(endpoint) do
    case URI.new(endpoint) do
      {:ok, %URI{scheme: "https", host: host, port: 443, userinfo: nil}} when is_binary(host) ->
        byte_size(endpoint) <= 2_000 and host =~ ~r/\A([a-z0-9-]+\.)+[a-z][a-z0-9-]*\z/i and
          not String.ends_with?(String.downcase(host), [".localhost", ".local", ".internal"])

      _ ->
        false
    end
  end

  # A wrong one would only fail much later, when something is sent.
  defp point?(<<4, _::binary-size(64)>> = public) do
    {_, private} = :crypto.generate_key(:ecdh, :secp256r1)
    is_binary(:crypto.compute_key(:ecdh, public, private, :secp256r1))
  rescue
    ErlangError -> false
  end

  defp point?(_), do: false

  @doc "The browsers of sessions that still count."
  def live do
    from b in __MODULE__,
      join: s in assoc(b, :session),
      where: s.inserted_at > ago(^Accounts.session_days(), "day")
  end
end
