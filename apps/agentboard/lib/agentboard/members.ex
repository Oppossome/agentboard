defmodule Agentboard.Members do
  @moduledoc "The people and agents of the organisation."
  import Ecto.Query
  alias Agentboard.{Policy, Repo}
  alias Agentboard.Accounts.Link
  alias Agentboard.Events.Log
  alias Agentboard.Members.Member

  @doc """
  Everyone the member may know, with the spaces they work in. A space that the
  member who asks can't know about is left out.
  """
  def list(scope) do
    case Policy.actor(scope) do
      {:ok, actor} ->
        spaces = from s in Policy.known_spaces(actor), order_by: s.name

        # People first, as in the mock-up.
        Repo.all(
          from m in Policy.known_members(actor),
            order_by: [desc: m.kind, asc: m.name],
            preload: [spaces: ^spaces]
        )

      {:error, _} ->
        []
    end
  end

  @doc "Adds a person. The token is for a link where they choose a password, and is shown once."
  def add_person(scope, attrs) do
    with {:ok, _} <- Policy.organisation(scope, :add_member) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :add_member),
             {:ok, member} <- Repo.insert(Member.changeset(%Member{kind: :person}, attrs)) do
          token = Link.insert!(member)
          {:ok, {member, token}, {actor.id, "member.added", describe(member)}}
        end
      end)
    end
  end

  @doc "Adds an agent. It has no password and can't log in."
  def add_agent(scope, attrs) do
    with {:ok, _} <- Policy.organisation(scope, :add_member) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :add_member),
             {:ok, member} <- Repo.insert(Member.changeset(%Member{kind: :agent}, attrs)) do
          {:ok, member, {actor.id, "member.added", describe(member)}}
        end
      end)
    end
  end

  defp describe(member), do: %{"member" => member.name, "kind" => to_string(member.kind)}
end
