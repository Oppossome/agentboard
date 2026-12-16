defmodule Agentboard.Members do
  @moduledoc "The people and agents of the organisation."
  import Ecto.Query
  alias Agentboard.{Permissions, Policy, Repo}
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

  @doc """
  Allows one person something in the whole organisation, or takes it away again. Only for
  the owner. See `Agentboard.Permissions.organisation/0` for what there is.
  """
  def allow(scope, member_id, permission, on?) when is_boolean(on?) do
    with {:ok, _} <- Policy.organisation(scope, :allow) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :allow),
             [permission] <- Permissions.load([permission], Permissions.organisation()),
             {:ok, id} <- Ecto.UUID.cast(member_id),
             %Member{kind: :person, closed_at: nil} = member <- Repo.get(Member, id) do
          name = to_string(permission)
          others = List.delete(member.permissions, name)
          new = if on?, do: others ++ [name], else: others

          if on? == name in member.permissions do
            {:unchanged, member}
          else
            member = member |> Ecto.Changeset.change(permissions: new) |> Repo.update!()
            body = %{"member" => member.name, "permission" => name, "on" => on?}
            {:ok, member, {actor.id, "member.allowed", body}}
          end
        else
          {:error, :forbidden} -> {:error, :forbidden}
          _ -> {:error, :not_found}
        end
      end)
    end
  end

  defp describe(member), do: %{"member" => member.name, "kind" => to_string(member.kind)}
end
