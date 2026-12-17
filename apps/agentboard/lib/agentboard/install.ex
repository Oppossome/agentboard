defmodule Agentboard.Install do
  @moduledoc """
  For the server's command line only. These functions ask nobody, because whoever
  can run commands on the server can already change the database.
  """
  alias Agentboard.Accounts.Link
  alias Agentboard.Events.Log
  alias Agentboard.Members.Member
  alias Agentboard.Repo

  @doc """
  A new link for the owner, who forgot their password. Returns its token, or
  `{:error, :no_owner}`: then the server prints a link to become the owner when it starts.
  """
  def owner_link do
    Log.write(nil, fn ->
      case Repo.get_by(Member, owner: true) do
        nil -> {:error, :no_owner}
        owner -> {:ok, Link.insert!(owner), {nil, "link.made", %{"member" => owner.name}}}
      end
    end)
  end
end
