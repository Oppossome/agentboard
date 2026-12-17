defmodule Agentboard.Spaces do
  @moduledoc "Spaces, who is in them, and their settings."
  import Ecto.Query
  alias Agentboard.{Permissions, Policy, Repo, Workflow, Workflows}
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.Log
  alias Agentboard.Issues.Moves
  alias Agentboard.Members.Member
  alias Agentboard.Spaces.{Role, Settings, Space}

  @doc "Every space the member may know about, also those they aren't in."
  def list(scope), do: with_actor(scope, &Repo.all(describe(Policy.known_spaces(&1), &1)))

  @doc "The spaces the member is in."
  def mine(scope), do: with_actor(scope, &Repo.all(describe(Policy.own_spaces(&1), &1)))

  @doc "A space whose content the member can read, with what they may do there."
  def get(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :read, space_id) do
      space =
        Repo.one!(from s in describe(Policy.known_spaces(actor), actor), where: s.id == ^space.id)

      {:ok, %{space | may: Policy.permissions(actor, space)}}
    end
  end

  @doc "Who is in a space, each with their role there."
  def members(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :read, space_id) do
      spaces = from s in Policy.known_spaces(actor), where: s.id != ^space.id, order_by: s.name

      {:ok,
       Repo.all(
         from m in Member,
           join: sm in "space_members",
           on: sm.member_id == m.id,
           where: sm.space_id == type(^space.id, :binary_id),
           select_merge: %{
             role: fragment("CASE WHEN ? THEN 'lead' ELSE ? END", m.id == ^space.lead_id, sm.role)
           },
           order_by: [desc: m.kind, asc: m.name],
           preload: [spaces: ^spaces]
       )}
    end
  end

  @doc "Who asks to join a space where the member may let them in, oldest first."
  def requests(scope) do
    with_actor(scope, fn actor ->
      Repo.all(
        from r in "join_requests",
          join: s in subquery(Policy.spaces_where(actor, :manage_members)),
          on: s.id == r.space_id,
          join: m in Member,
          on: m.id == r.member_id,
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

  @doc """
  Starts a space. Whoever does is its lead and first member.

  `prefix` names its issues, such as AB-12. One that is taken is refused, also when the
  space that has it is hidden: the owner decided that this may show. Without one, it's
  made from the name. `workflow` is the name of a ready-made workflow.
  """
  def create(scope, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    {access, attrs} = Map.pop(attrs, "access")
    {name, attrs} = Map.pop(attrs, "workflow", hd(Workflow.ready_made()))
    id = Ecto.UUID.generate()

    with {:ok, _} <- Policy.organisation(scope, :create_space),
         %Workflow{} = workflow <- Workflow.ready_made(name) || {:error, :not_found},
         {:ok, settings} <-
           Settings.update(%Settings{}, if(access, do: %{access: access}, else: %{})) do
      # A new space holds the organisation's log, so nobody else can take the prefix
      # or change what the owner requires.
      Log.write(id, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :create_space),
             space = %Space{id: id, lead_id: actor.id, access: settings.access},
             {:ok, space} <- Repo.insert(with_prefix(Space.changeset(space, attrs))) do
          workflow = Workflow.keep_safe(workflow, Workflows.required())
          Log.create(id)
          Role.insert_first(id)
          insert_member(space, actor)
          Settings.insert(space, 1, %{settings | workflow: workflow}, actor)
          Repo.insert!(Chat.general(space))
          {:ok, space, {actor.id, "space.created", %{"name" => space.name}}}
        end
      end)
    end
  end

  defp with_prefix(changeset) do
    if Ecto.Changeset.get_field(changeset, :prefix) do
      changeset
    else
      name = Ecto.Changeset.get_field(changeset, :name) || ""
      taken = MapSet.new(Repo.all(from s in Space, select: s.prefix))
      free = Enum.find(Space.prefixes(name), &(&1 not in taken))
      Ecto.Changeset.put_change(changeset, :prefix, free)
    end
  end

  @doc "Joins an open space."
  def join(scope, space_id) do
    change(scope, :join, space_id, fn actor, space ->
      case insert_member(space, actor) do
        1 -> {:ok, space, [{actor.id, "member.joined", %{}} | Moves.settle(space, actor)]}
        0 -> {:unchanged, space}
      end
    end)
  end

  @doc "Asks to be let in to a space."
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

  @doc "Lets someone in who asked. Needs `:manage_members`."
  def let_in(scope, space_id, member_id) do
    change(scope, :manage_members, space_id, fn actor, space ->
      with {:ok, member} <- member(member_id),
           {1, _} <- delete_request(space, member) do
        insert_member(space, member)
        let_in = {actor.id, "member.let_in", %{"member" => member.name}}
        {:ok, member, [let_in | Moves.settle(space, actor)]}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc "Brings anyone into a space. Needs `:manage_members`."
  def bring_in(scope, space_id, member_id) do
    change(scope, :manage_members, space_id, fn actor, space ->
      with {:ok, member} <- member(member_id) do
        delete_request(space, member)

        case insert_member(space, member) do
          1 ->
            brought_in = {actor.id, "member.brought_in", %{"member" => member.name}}
            {:ok, member, [brought_in | Moves.settle(space, actor)]}

          0 ->
            {:unchanged, member}
        end
      end
    end)
  end

  @doc """
  Removes someone from a space. Needs `:manage_members`. Nobody removes themselves, the
  lead, or someone who may do more than they may. What the one who is gone was working on
  is Ready again, and others check what they were asked to.
  """
  def remove(scope, space_id, member_id) do
    change(scope, :manage_members, space_id, fn actor, space ->
      with {:ok, member} <- member(member_id),
           false <- member.id in [actor.id, space.lead_id],
           true <- Policy.covers?(actor, space, member) || :too_much,
           {1, _} <- Repo.delete_all(row("space_members", space, member)) do
        removed = {actor.id, "member.removed", %{"member" => member.name}}
        {:ok, member, [removed | Moves.hand_off(space, member, actor)]}
      else
        no when no in [true, :too_much] -> {:error, :forbidden}
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc "Leaves a space, see `remove/3`. Its lead has to hand it over first."
  def leave(scope, space_id) do
    change(scope, :leave, space_id, fn actor, space ->
      if actor.id == space.lead_id do
        {:error, :forbidden}
      else
        {1, _} = Repo.delete_all(row("space_members", space, actor))
        {:ok, space, [{actor.id, "member.left", %{}} | Moves.hand_off(space, actor, actor)]}
      end
    end)
  end

  @doc """
  The roles of a space, with how many have each. Those for people come first, then those
  for agents.
  """
  def roles(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      held =
        Repo.all(
          from sm in "space_members",
            where: sm.space_id == type(^space.id, :binary_id),
            where: sm.member_id != type(^space.lead_id, :binary_id),
            group_by: sm.role,
            select: {sm.role, count()}
        )

      held = held |> Map.new() |> Map.put("lead", 1)
      {:ok, for(r <- Role.all(space.id), do: %{r | held: Map.get(held, r.key, 0)})}
    end
  end

  @doc """
  Adds a role, for people or with `kind: :agent` for agents. `like` is the key of one whose
  permissions it starts with, as far as agents can have them, or it has none. Needs `:manage_roles`, and whoever adds it may do all that it allows.
  """
  def add_role(scope, space_id, attrs, like \\ nil) do
    change(scope, :manage_roles, space_id, fn actor, space ->
      permissions = if like in [nil, ""], do: %{permissions: []}, else: Role.get(space.id, like)

      with %{permissions: permissions} <- permissions || {:error, :not_found},
           true <- Policy.covers?(actor, space, permissions) || {:error, :forbidden},
           {:ok, role} <- Repo.insert(Role.new(space.id, attrs)) do
        role = Role.set_permissions(role, permissions)
        body = %{"name" => role.name, "kind" => to_string(role.kind)}
        body = Map.put(body, "permissions", Enum.map(role.permissions, &to_string/1))
        {:ok, role, {actor.id, "role.added", body}}
      end
    end)
  end

  @doc "Gives a role another name. Needs `:manage_roles`, as in `allow_role/5`."
  def rename_role(scope, space_id, key, attrs) do
    change_role(scope, space_id, key, fn actor, role ->
      with {:ok, new} <- Repo.update(Role.changeset(role, attrs)) do
        if new.name == role.name,
          do: {:unchanged, new},
          else: {:ok, new, {actor.id, "role.renamed", %{"old" => role.name, "new" => new.name}}}
      end
    end)
  end

  @doc """
  Adds a permission to a role, or takes it away. It counts at once for everyone who has
  the role, and what they can't do any more goes to someone else.

  Needs `:manage_roles`. Nobody gives a permission that they don't have, or changes a role
  that may do more than they may. The lead's role never changes, and one for agents can't
  have what agents never do.
  """
  def allow_role(scope, space_id, key, permission, on?) when is_boolean(on?) do
    change_role(scope, space_id, key, fn actor, role ->
      known = Permissions.for(role.kind)
      permission = Enum.find(known, &(to_string(&1) == to_string(permission)))

      cond do
        permission == nil ->
          {:error, :not_found}

        permission in role.permissions == on? ->
          {:unchanged, role}

        true ->
          space = Repo.get!(Space, role.space_id)

          if Policy.covers?(actor, space, [permission]) do
            permissions =
              if on?, do: [permission | role.permissions], else: role.permissions -- [permission]

            role = Role.set_permissions(role, permissions)
            kind = if on?, do: "role.allowed", else: "role.denied"
            body = %{"name" => role.name, "permission" => to_string(permission)}
            {:ok, role, [{actor.id, kind, body} | Moves.settle(space, actor)]}
          else
            {:error, :forbidden}
          end
      end
    end)
  end

  @doc """
  Deletes a role that nobody has. Otherwise the answer is `{:error, :in_use}`. Those that
  people and agents start with stay. Needs `:manage_roles`, as in `allow_role/5`.
  """
  def delete_role(scope, space_id, key) do
    change_role(scope, space_id, key, fn actor, role ->
      having =
        from sm in "space_members",
          where: sm.space_id == type(^role.space_id, :binary_id) and sm.role == ^role.key

      cond do
        Role.fixed?(role) ->
          {:error, :forbidden}

        Repo.exists?(from sm in having, select: 1) ->
          {:error, :in_use}

        true ->
          Repo.delete_all(
            from r in Role, where: r.space_id == ^role.space_id and r.key == ^role.key
          )

          {:ok, role, {actor.id, "role.deleted", %{"name" => role.name}}}
      end
    end)
  end

  defp change_role(scope, space_id, key, fun) do
    change(scope, :manage_roles, space_id, fn actor, space ->
      case Role.get(space.id, key) do
        nil ->
          {:error, :not_found}

        %{key: "lead"} ->
          {:error, :forbidden}

        role ->
          if Policy.covers?(actor, space, role.permissions),
            do: fun.(actor, role),
            else: {:error, :forbidden}
      end
    end)
  end

  @doc """
  Gives someone in the space another role, by its key. Needs `:manage_roles`. Nobody
  gives a role that may do more than they may, or changes the role of someone who does.
  Nobody changes their own. The lead's role can't be given, see `hand_over/3`.
  """
  def give_role(scope, space_id, member_id, key) do
    change(scope, :manage_roles, space_id, fn actor, space ->
      with {:ok, %{kind: kind} = member} <- member(member_id),
           old when old != nil <- Policy.role(member, space),
           # A role for people isn't there for an agent, and the other way round.
           %Role{kind: ^kind} = role <- Role.get(space.id, key) do
        cond do
          "lead" in [old, role.key] or member.id == actor.id -> {:error, :forbidden}
          not Policy.covers?(actor, space, role.permissions) -> {:error, :forbidden}
          not Policy.covers?(actor, space, member) -> {:error, :forbidden}
          old == role.key -> {:unchanged, member}
          true -> set_role(space, actor, member, Role.get(space.id, old), role)
        end
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp set_role(space, actor, member, old, new) do
    Repo.update_all(row("space_members", space, member), set: [role: new.key])
    body = %{"member" => member.name, "old" => old.name, "new" => new.name}
    {:ok, member, [{actor.id, "role.changed", body} | Moves.settle(space, actor)]}
  end

  @doc """
  Makes someone else the lead. Only for the lead, who stays a member. The new one
  has to be a person who is in the space already.
  """
  def hand_over(scope, space_id, member_id) do
    change(scope, :hand_over, space_id, fn actor, space ->
      with {:ok, %{kind: :person} = member} <- member(member_id),
           true <- Repo.exists?(row("space_members", space, member)) do
        if member.id == actor.id do
          {:unchanged, member}
        else
          space = space |> Ecto.Changeset.change(lead_id: member.id) |> Repo.update!()
          # They don't get an older role back when they hand it over again.
          Repo.update_all(row("space_members", space, member), set: [role: "member"])
          body = %{"old" => actor.name, "new" => member.name}
          {:ok, member, [{actor.id, "lead.changed", body} | Moves.settle(space, actor)]}
        end
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc "The settings of a space, and their version."
  def settings(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id),
         do: {:ok, Settings.newest(space)}
  end

  @doc "Changes some settings and keeps the others. Needs `:change_settings`."
  def change_settings(scope, space_id, attrs) do
    change(scope, :change_settings, space_id, fn actor, space ->
      {old, version} = Settings.newest(space)

      with {:ok, new} <- Settings.update(old, attrs) do
        case Settings.differences(old, new) do
          [] ->
            {:unchanged, space}

          changes ->
            Settings.insert(space, version + 1, new, actor)
            space = space |> Ecto.Changeset.change(access: new.access) |> Repo.update!()

            # Nobody waits for an answer to a question that can't be asked any more.
            if new.access != :by_request,
              do:
                Repo.delete_all(
                  from r in "join_requests", where: r.space_id == type(^space.id, :binary_id)
                )

            body = %{"version" => version + 1, "changes" => changes}
            changed = {actor.id, "settings.changed", body}
            {:ok, space, [changed | Moves.settle(space, actor)]}
        end
      end
    end)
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
      role: Role.first(member),
      from_number: Log.last_number(space.id),
      inserted_at: DateTime.utc_now()
    }

    {count, _} = Repo.insert_all("space_members", [row], on_conflict: :nothing)
    count
  end

  defp delete_request(space, member), do: Repo.delete_all(row("join_requests", space, member))

  defp row(table, space, member) do
    from r in table,
      where:
        r.space_id == type(^space.id, :binary_id) and
          r.member_id == type(^member.id, :binary_id)
  end
end
