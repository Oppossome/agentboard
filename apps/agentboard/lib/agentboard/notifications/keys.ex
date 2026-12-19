defmodule Agentboard.Notifications.Keys do
  @moduledoc """
  With these the push services know that it's this server that sends. A browser remembers the
  public one, so they're made once and kept in the database: with others, everyone would have
  to turn notifications on again.
  """
  import Ecto.Query
  alias Agentboard.Repo

  @doc "The pair, as `{public, private}`. Makes it the first time."
  def get do
    case read() do
      nil ->
        {public, private} = :crypto.generate_key(:ecdh, :secp256r1)
        row = %{id: 1, public: public, private: private}
        # Someone else may have been quicker, and then theirs count.
        Repo.insert_all("push_keys", [row], on_conflict: :nothing)
        read()

      keys ->
        keys
    end
  end

  defp read, do: Repo.one(from k in "push_keys", select: {k.public, k.private})
end
