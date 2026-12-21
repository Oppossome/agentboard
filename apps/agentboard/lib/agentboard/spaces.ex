defmodule Agentboard.Spaces do
  @moduledoc "Spaces, who is in them, and their settings."
  import Ecto.Query
  alias Agentboard.{Permissions, Policy, Repo, Workflow, Workflows}
  alias Agentboard.Chats.Chat
  alias Agentboard.Events.Log
  alias Agentboard.Issues.Moves
  alias Agentboard.Members.{AgentRole, Crew, Member}
  alias Agentboard.Spaces.{Membership, Role, Settings, Space}

  @doc "Every space the member may know about, also those they aren't in."
  def list(scope), do: Policy.with_actor(scope, &Repo.all(describe(Policy.known_spaces(&1), &1)))

  @doc "The spaces the member is in."
  def mine(scope), do: Policy.with_actor(scope, &Repo.all(describe(Policy.own_spaces(&1), &1)))

  @doc "A space whose content the member can read, with what they may do there."
  def get(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :read, space_id) do
      space =
        Repo.one!(from s in describe(Policy.known_spaces(actor), actor), where: s.id == ^space.id)

      {:ok, %{space | may: Policy.permissions(actor, space)}}
    end
  end

  @doc "Who is in a space, people with their role there. Agents are those of the roles it lets in."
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
    Policy.with_actor(scope, fn actor ->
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
  made from the name. `workflow` is the name of a ready-made workflow, and `agent_roles` the
  names of those to let in. Where a stage for work names another one, people do that work.
  """
  def create(scope, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    {access, attrs} = Map.pop(attrs, "access")
    {name, attrs} = Map.pop(attrs, "workflow", hd(Workflow.ready_made()))
    {roles, attrs} = Map.pop(attrs, "agent_roles", [])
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
          roles = Repo.all(from r in AgentRole, where: r.name in ^roles, order_by: r.inserted_at)
          for role <- roles, do: insert_agent_role(space, role)

          workflow =
            workflow
            |> Workflow.with_people(Enum.map(roles, & &1.name))
            |> Workflow.keep_safe(Workflows.required())

          Log.create(id)
          Role.insert_first(id)
          Membership.add(space, actor)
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
      case Membership.add(space, actor) do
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
      with {:ok, member} <- person(member_id),
           {1, _} <- delete_request(space, member) do
        Membership.add(space, member)
        let_in = {actor.id, "member.let_in", %{"member" => member.name}}
        {:ok, member, [let_in | Moves.settle(space, actor)]}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc "Brings a person into a space. Needs `:manage_members`. For agents see `let_in_role/3`."
  def bring_in(scope, space_id, member_id) do
    change(scope, :manage_members, space_id, fn actor, space ->
      with {:ok, member} <- person(member_id) do
        delete_request(space, member)

        case Membership.add(space, member) do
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
      with {:ok, member} <- person(member_id),
           false <- member.id in [actor.id, space.lead_id],
           true <- Policy.covers?(actor, space, member) || :too_much,
           {1, _} <- Repo.delete_all(Membership.row("space_people", space, member)) do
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
        {1, _} = Repo.delete_all(Membership.row("space_people", space, actor))
        {:ok, space, [{actor.id, "member.left", %{}} | Moves.hand_off(space, actor, actor)]}
      end
    end)
  end

  ## Agents

  @doc """
  The agent roles that a space lets in, the first one first. Each is a map with:

    * `role`
    * `most` - how many may work here at once, or `nil` for as many as anywhere
    * `working` - how many do right now, in this space
    * `full?` - whether no other one can start here right now
    * `lacks` - why none of them can start on work here, see `Agentboard.Members.Crew.lacks/3`
  """
  def agent_roles(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      {:ok,
       for {role, most} <- Crew.let_in(space) do
         %{
           role: role,
           most: most,
           working: Crew.working(role, space),
           full?: Crew.full(role, space) != nil,
           lacks: Crew.lacks(role, space, nil)
         }
       end}
    end
  end

  @doc """
  Lets an agent role into a space, so its agents work here, those there are and those to come.
  Needs `:manage_members`, because they can read everything here then.
  """
  def let_in_role(scope, space_id, name) do
    change(scope, :manage_members, space_id, fn actor, space ->
      with {:ok, role} <- agent_role(name) do
        case insert_agent_role(space, role) do
          0 ->
            {:unchanged, role}

          1 ->
            {:ok, role,
             [{actor.id, "agents.let_in", %{"role" => role.name}} | Moves.settle(space, actor)]}
        end
      end
    end)
  end

  defp insert_agent_role(space, role) do
    row = %{space_id: Ecto.UUID.dump!(space.id), role: role.name, inserted_at: DateTime.utc_now()}
    {count, _} = Repo.insert_all("space_agent_roles", [row], on_conflict: :nothing)
    count
  end

  @doc """
  Says how many agents of a role may work here at once, or `nil` for as many as anywhere. Needs
  `:manage_members`. What they work on goes on. Checks go to others if it's 0.
  """
  def limit_role(scope, space_id, name, most)
      when most == nil or (is_integer(most) and most >= 0) do
    change(scope, :manage_members, space_id, fn actor, space ->
      most = most && min(most, AgentRole.most())

      with {:ok, role} <- agent_role(name),
           %{most: old} <- let_in_as(space, role) do
        if old == most do
          {:unchanged, role}
        else
          Repo.update_all(of_role(space, role), set: [most: most])
          body = %{"role" => role.name, "old" => old, "new" => most}
          {:ok, role, [{actor.id, "agents.limited", body} | Moves.settle(space, actor)]}
        end
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc """
  Lets no agents of a role work here any more. Needs `:manage_members`. What they had is Ready
  again, and others check what they were asked to.
  """
  def remove_agent_role(scope, space_id, name) do
    change(scope, :manage_members, space_id, fn actor, space ->
      with {:ok, role} <- agent_role(name),
           %{} <- let_in_as(space, role) do
        agents = Crew.agents(role)
        Repo.delete_all(of_role(space, role))
        # Issues that someone wanted it for are for whoever the workflow says.
        Moves.not_for(space, role)
        removed = {actor.id, "agents.removed", %{"role" => role.name}}
        {:ok, role, [removed | Enum.flat_map(agents, &Moves.hand_off(space, &1, actor))]}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp let_in_as(space, role),
    do: Repo.one(from l in of_role(space, role), select: %{most: l.most})

  defp of_role(space, role) do
    from l in "space_agent_roles",
      where: l.space_id == type(^space.id, :binary_id) and l.role == ^role.name
  end

  defp agent_role(name) do
    case is_binary(name) && Repo.get(AgentRole, name) do
      %AgentRole{} = role -> {:ok, role}
      _ -> {:error, :not_found}
    end
  end

  ## Roles

  @doc "The roles that people have in a space, with how many have each."
  def roles(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      held =
        Repo.all(
          from sm in "space_people",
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
  Adds a role. `like` is the key of one whose permissions it starts with, or it has none.
  Needs `:manage_roles`, and whoever adds it may do all that it allows.
  """
  def add_role(scope, space_id, attrs, like \\ nil) do
    change(scope, :manage_roles, space_id, fn actor, space ->
      permissions = if like in [nil, ""], do: %{permissions: []}, else: Role.get(space.id, like)

      with %{permissions: permissions} <- permissions || {:error, :not_found},
           true <- Policy.covers?(actor, space, permissions) || {:error, :forbidden},
           {:ok, role} <- Repo.insert(Role.new(space.id, attrs)) do
        role = Role.set_permissions(role, permissions)
        permissions = Enum.map(role.permissions, &to_string/1)
        body = %{"name" => role.name, "permissions" => permissions}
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
  that may do more than they may. The lead's role never changes.
  """
  def allow_role(scope, space_id, key, permission, on?) when is_boolean(on?) do
    change_role(scope, space_id, key, fn actor, role ->
      permission = Enum.find(Permissions.space(), &(to_string(&1) == to_string(permission)))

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
  Deletes a role that nobody has. Otherwise the answer is `{:error, :in_use}`. The one that
  people start with stays. Needs `:manage_roles`, as in `allow_role/5`.
  """
  def delete_role(scope, space_id, key) do
    change_role(scope, space_id, key, fn actor, role ->
      having =
        from sm in "space_people",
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
      with {:ok, member} <- person(member_id),
           old when old != nil <- Policy.role(member, space),
           %Role{} = role <- Role.get(space.id, key) do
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
    Repo.update_all(Membership.row("space_people", space, member), set: [role: new.key])
    body = %{"member" => member.name, "old" => old.name, "new" => new.name}
    {:ok, member, [{actor.id, "role.changed", body} | Moves.settle(space, actor)]}
  end

  @doc """
  Makes someone else the lead. Only for the lead, who stays a member. The new one
  has to be a person who is in the space already.
  """
  def hand_over(scope, space_id, member_id) do
    change(scope, :hand_over, space_id, fn actor, space ->
      with {:ok, member} <- person(member_id),
           true <- Repo.exists?(Membership.row("space_people", space, member)) do
        if member.id == actor.id do
          {:unchanged, member}
        else
          space = Membership.make_lead(space, member)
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
      {old, _} = newest = Settings.newest(space)

      with {:ok, new} <- Settings.update(old, attrs) do
        case Settings.save_rules(space, newest, new, actor) do
          :unchanged ->
            {:unchanged, space}

          {:ok, changed} ->
            space = space |> Ecto.Changeset.change(access: new.access) |> Repo.update!()

            # Nobody waits for an answer to a question that can't be asked any more.
            if new.access != :by_request,
              do:
                Repo.delete_all(
                  from r in "join_requests", where: r.space_id == type(^space.id, :binary_id)
                )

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

  defp person(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Member{kind: :person, closed_at: nil} = member <- Repo.get(Member, id) do
      {:ok, member}
    else
      _ -> {:error, :not_found}
    end
  end

  defp delete_request(space, member),
    do: Repo.delete_all(Membership.row("join_requests", space, member))
end
