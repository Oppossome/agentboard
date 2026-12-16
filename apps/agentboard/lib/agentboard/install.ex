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
  Makes the owner's account, or a new link if the owner forgot their password.
  Returns the token for the link.
  """
  def owner(name) do
    Log.write(nil, fn ->
      case Repo.get_by(Member, owner: true) do
        nil ->
          new = Member.changeset(%Member{kind: :person, owner: true}, %{name: name})

          with {:ok, owner} <- Repo.insert(new),
               do: {:ok, Link.insert!(owner), {nil, "owner.added", %{"member" => owner.name}}}

        owner ->
          if owner.name == Member.normalize(name),
            do: {:ok, Link.insert!(owner), {nil, "link.made", %{"member" => owner.name}}},
            else: {:error, {:owner_is, owner.name}}
      end
    end)
  end
end
