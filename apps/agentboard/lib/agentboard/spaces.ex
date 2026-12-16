defmodule Agentboard.Spaces do
  @moduledoc "Spaces, who is in them, and their settings."
  import Ecto.Query
  alias Agentboard.{Policy, Repo}
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.Log
  alias Agentboard.Members.Member
  alias Agentboard.Spaces.{Settings, Space}

  @doc "Every space the member may know about, also those they aren't in."
  def list(scope), do: with_actor(scope, &Repo.all(describe(Policy.known_spaces(&1), &1)))

  @doc "The spaces the member is in."
  def mine(scope), do: with_actor(scope, &Repo.all(describe(Policy.own_spaces(&1), &1)))

  @doc "A space whose content the member can read."
  def get(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :read, space_id) do
      {:ok,
       Repo.one!(from s in describe(Policy.known_spaces(actor), actor), where: s.id == ^space.id)}
    end
  end

  @doc "Who is in a space."
  def members(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :read, space_id) do
      spaces = from s in Policy.known_spaces(actor), where: s.id != ^space.id, order_by: s.name

      {:ok,
       Repo.all(
         from m in Member,
           join: s in assoc(m, :spaces),
           where: s.id == ^space.id,
           order_by: [desc: m.kind, asc: m.name],
           preload: [spaces: ^spaces]
       )}
    end
  end

  @doc "Who asks to join a space that the member leads, oldest first."
  def requests(scope) do
    with_actor(scope, fn actor ->
      Repo.all(
        from r in "join_requests",
          join: s in subquery(Policy.own_spaces(actor)),
          on: s.id == r.space_id,
          join: m in Member,
          on: m.id == r.member_id,
          where: s.lead_id == ^actor.id,
          order_by: r.inserted_at,
          select: %{space_id: s.id, space: s.name, member: m}
      )
    end)
  end

  defp with_actor(scope, fun) do
    case Policy.actor(scope) do
      {:ok, actor} -> fun.(actor)
      {:error, _} -> []
    end
  end

  defp describe(query, actor) do
    from s in query,
      left_join: sm in "space_members",
      on: sm.space_id == s.id and sm.member_id == type(^actor.id, :binary_id),
      left_join: r in "join_requests",
      on: r.space_id == s.id and r.member_id == type(^actor.id, :binary_id),
      join: l in assoc(s, :lead),
      order_by: [s.name, s.id],
      preload: [lead: l],
      select_merge: %{mine: not is_nil(sm.member_id), asked: not is_nil(r.member_id)}
  end

  @doc "Starts a space. Whoever does is its lead and first member."
  def create(scope, attrs) do
    {access, attrs} = attrs |> Map.new(fn {k, v} -> {to_string(k), v} end) |> Map.pop("access")
    id = Ecto.UUID.generate()

    with {:ok, _} <- Policy.organisation(scope, :create_space),
         {:ok, settings} <-
           Settings.update(%Settings{}, if(access, do: %{access: access}, else: %{})) do
      Log.write(id, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :create_space),
             space = %Space{id: id, lead_id: actor.id, access: settings.access},
             {:ok, space} <- Repo.insert(Space.changeset(space, attrs)) do
          Log.create(id)
          insert_member(space, actor)
          insert_settings(space, 1, settings, actor)
          Repo.insert!(Chat.general(space))
          {:ok, space, {actor.id, "space.created", %{"name" => space.name}}}
        end
      end)
    end
  end

  @doc "Joins an open space."
  def join(scope, space_id) do
    change(scope, :join, space_id, fn actor, space ->
      case insert_member(space, actor) do
        1 -> {:ok, space, {actor.id, "member.joined", %{}}}
        0 -> {:unchanged, space}
      end
    end)
  end

  @doc "Asks the lead of a space to be let in."
  def ask_to_join(scope, space_id) do
    change(scope, :ask, space_id, fn actor, space ->
      row = %{
        space_id: Ecto.UUID.dump!(space.id),
        member_id: Ecto.UUID.dump!(actor.id),
        inserted_at: DateTime.utc_now()
      }

      # Someone who is already in has nothing to ask.
      in? = Repo.exists?(from s in Policy.own_spaces(actor), where: s.id == ^space.id)

      if not in? and
           match?({1, _}, Repo.insert_all("join_requests", [row], on_conflict: :nothing)),
         do: {:ok, space, {actor.id, "member.asked", %{}}},
         else: {:unchanged, space}
    end)
  end

  @doc "Lets someone in who asked. Only for the lead."
  def let_in(scope, space_id, member_id) do
    change(scope, :lead, space_id, fn actor, space ->
      with {:ok, member} <- member(member_id),
           {1, _} <- delete_request(space, member) do
        insert_member(space, member)
        {:ok, member, {actor.id, "member.let_in", %{"member" => member.name}}}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc "Brings anyone into a space. Only for the lead."
  def bring_in(scope, space_id, member_id) do
    change(scope, :lead, space_id, fn actor, space ->
      with {:ok, member} <- member(member_id) do
        delete_request(space, member)

        case insert_member(space, member) do
          1 -> {:ok, member, {actor.id, "member.brought_in", %{"member" => member.name}}}
          0 -> {:unchanged, member}
        end
      end
    end)
  end

  @doc "Removes someone from a space. Only for the lead, who can't remove themselves."
  def remove(scope, space_id, member_id) do
    change(scope, :lead, space_id, fn actor, space ->
      with {:ok, member} <- member(member_id),
           false <- member.id == space.lead_id,
           {1, _} <- Repo.delete_all(row("space_members", space, member)) do
        {:ok, member, {actor.id, "member.removed", %{"member" => member.name}}}
      else
        true -> {:error, :forbidden}
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc "Leaves a space. Its lead has to hand it over first."
  def leave(scope, space_id) do
    change(scope, :leave, space_id, fn actor, space ->
      if actor.id == space.lead_id do
        {:error, :forbidden}
      else
        {1, _} = Repo.delete_all(row("space_members", space, actor))
        {:ok, space, {actor.id, "member.left", %{}}}
      end
    end)
  end

  @doc """
  Makes someone else the lead. Only for the lead, who stays a member. The new one
  has to be a person who is in the space already.
  """
  def hand_over(scope, space_id, member_id) do
    change(scope, :lead, space_id, fn actor, space ->
      with {:ok, %{kind: :person} = member} <- member(member_id),
           true <- Repo.exists?(row("space_members", space, member)) do
        if member.id == actor.id do
          {:unchanged, member}
        else
          space |> Ecto.Changeset.change(lead_id: member.id) |> Repo.update!()
          {:ok, member, {actor.id, "lead.changed", %{"old" => actor.name, "new" => member.name}}}
        end
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc "The settings of a space, and their version."
  def settings(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id), do: {:ok, newest(space)}
  end

  @doc "Changes some settings and keeps the others. Only for the lead."
  def change_settings(scope, space_id, attrs) do
    change(scope, :lead, space_id, fn actor, space ->
      {old, version} = newest(space)

      with {:ok, new} <- Settings.update(old, attrs) do
        case Settings.differences(old, new) do
          [] ->
            {:unchanged, space}

          changes ->
            insert_settings(space, version + 1, new, actor)
            space = space |> Ecto.Changeset.change(access: new.access) |> Repo.update!()

            # Nobody waits for an answer to a question that can't be asked any more.
            if new.access != :by_request,
              do:
                Repo.delete_all(
                  from r in "join_requests", where: r.space_id == type(^space.id, :binary_id)
                )

            {:ok, space,
             {actor.id, "settings.changed", %{"version" => version + 1, "changes" => changes}}}
        end
      end
    end)
  end

  defp newest(space) do
    {stored, version} =
      Repo.one!(
        from s in "space_settings",
          where: s.space_id == type(^space.id, :binary_id),
          order_by: [desc: s.version],
          limit: 1,
          select: {type(s.settings, :map), s.version}
      )

    {Settings.load!(stored), version}
  end

  # Asks policy twice. The first time keeps someone without access from holding up
  # the space. The second time counts, because nothing can change any more.
  defp change(scope, action, space_id, fun) do
    with {:ok, _, space} <- Policy.space(scope, action, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, action, space.id), do: fun.(actor, space)
      end)
    end
  end

  defp member(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Member{closed_at: nil} = member <- Repo.get(Member, id) do
      {:ok, member}
    else
      _ -> {:error, :not_found}
    end
  end

  defp insert_member(space, member) do
    row = %{
      space_id: Ecto.UUID.dump!(space.id),
      member_id: Ecto.UUID.dump!(member.id),
      from_number: Log.last_number(space.id),
      inserted_at: DateTime.utc_now()
    }

    {count, _} = Repo.insert_all("space_members", [row], on_conflict: :nothing)
    count
  end

  defp insert_settings(space, version, settings, actor) do
    Repo.insert_all("space_settings", [
      %{
        space_id: Ecto.UUID.dump!(space.id),
        version: version,
        settings: Settings.dump(settings),
        by_id: Ecto.UUID.dump!(actor.id),
        inserted_at: DateTime.utc_now()
      }
    ])
  end

  defp delete_request(space, member), do: Repo.delete_all(row("join_requests", space, member))

  defp row(table, space, member) do
    from r in table,
      where:
        r.space_id == type(^space.id, :binary_id) and
          r.member_id == type(^member.id, :binary_id)
  end
end
