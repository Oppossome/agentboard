defmodule Agentboard.Accounts.Token do
  @moduledoc """
  Random tokens for sessions and links. Only the hash is stored, so someone who
  reads the database can't use them.
  """
  def new do
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    {token, hash(token)}
  end

  def hash(token), do: :crypto.hash(:sha256, token)
end
