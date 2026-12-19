defmodule Agentboard.Policy do
  @moduledoc """
  Who may do what. Every read and write asks here, for people and agents alike.

  Nothing is remembered between two questions: the member and the space are read
  from the database each time, so losing access works at once.

  | Access | Who knows it exists | Who can read it | How to get in |
  | --- | --- | --- | --- |
  | Open | every person | every person | join |
  | By request | every person | its members | ask, and wait to be let in |
  | Private | its members | its members | someone in it brings you in |

  Only its members write in a space, people and agents alike.

  What a member may do in a space comes from their role there, see
  `Agentboard.Spaces.Role`. Some things don't depend on a role:

    * Knowing about a private space. Only being in it counts.
    * There are things an agent never does, whatever its role, such as changing access,
      rules, the workflow or members. See `Agentboard.Permissions.agent/0`.
    * What an agent's job allows, see `Agentboard.Members.Job`. It means the same in every
      space, and the stricter of job and role counts.
    * Only the lead hands a space over.
    * A space can stop everyone in it from skipping reviews.

  The owner has no way around this. An agent only knows the spaces it is in.
  """
  import Ecto.Query
  alias Agentboard.{Permissions, Repo, Scope}
  alias Agentboard.Members.{Job, Member}
  alias Agentboard.Runs.Run
  alias Agentboard.Spaces.{Role, Settings, Space}

  @doc """
  The member who asks, as they are now. An agent that asks during a run can do nothing
  more once that run has ended.
  """
  def actor(%Scope{member: %Member{id: id}, run_id: run_id}) do
    with %Member{closed_at: nil} = member <- Repo.get(Member, id),
         true <- run_id == nil or Run.running?(run_id, id) do
      {:ok, member}
    else
      _ -> {:error, :forbidden}
    end
  end

  # The program itself, when it tests or merges something. It only does that.
  def actor(%Scope{}), do: {:error, :forbidden}
  def actor(nil), do: {:error, :forbidden}

  @doc "Asks about something in the whole organisation."
  def organisation(scope, action) do
    with {:ok, actor} <- actor(scope) do
      if may?(actor, action), do: {:ok, actor}, else: {:error, :forbidden}
    end
  end

  defp may?(%Member{kind: :person}, action)
       when action in [:create_space, :change_password, :be_notified],
       do: true

  defp may?(%Member{kind: :person, owner: true}, action)
       when action in [
              :add_member,
              :make_link,
              :close_account,
              :require_person,
              :allow,
              :change_agent,
              :change_jobs
            ],
       do: true

  defp may?(_actor, _action), do: false

  @doc "Asks about a space, and returns it."
  def space(scope, action, space_id) do
    with {:ok, actor} <- actor(scope),
         {:ok, id} <- uuid(space_id),
         %Space{} = space <- Repo.one(from s in known_spaces(actor), where: s.id == ^id) do
      if may?(actor, action, space, role(actor, space)),
        do: {:ok, actor, space},
        else: {:error, :forbidden}
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Asks about something in a space, by its id, and returns it too. One in a space that someone
  can't know about looks the same as none. Whoever changes it reads it again inside
  `Agentboard.Events.Log`.
  """
  def record(scope, action, queryable, id) do
    with {:ok, _} <- actor(scope),
         {:ok, id} <- uuid(id),
         %{space_id: space_id} = record <- Repo.get(queryable, id),
         {:ok, actor, space} <- space(scope, action, space_id) do
      {:ok, actor, space, record}
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "For lists: what `fun` finds for whoever asks, or `nothing` for someone without access."
  def with_actor(scope, nothing \\ [], fun) do
    case actor(scope) do
      {:ok, actor} -> fun.(actor)
      {:error, _} -> nothing
    end
  end

  # Without a role, someone isn't in the space.
  defp may?(%{kind: :person}, :read, space, nil), do: space.access == :open
  defp may?(%{kind: :person}, :join, space, nil), do: space.access == :open
  defp may?(%{kind: :person}, :ask, space, nil), do: space.access == :by_request
  defp may?(_actor, _action, _space, nil), do: false
  defp may?(_actor, action, _space, _role) when action in [:read, :keep_up], do: true

  defp may?(%{kind: :person}, action, _space, _role) when action in [:join, :ask, :leave],
    do: true

  defp may?(%{kind: :person}, :hand_over, _space, role), do: role == "lead"
  defp may?(actor, action, space, role), do: action in allowed(actor, space, role)

  @doc "What a member may do in a space, as permissions. Nothing for someone who isn't in it."
  def permissions(actor, space), do: allowed(actor, space, role(actor, space))

  defp allowed(_actor, _space, nil), do: []

  # The stricter of its role and its job, and what the rules of the space decide.
  defp allowed(%{kind: :agent} = actor, space, role) do
    job = Job.allows(actor.job)
    {settings, _} = Settings.newest(space)

    here = [
      files: settings.files,
      commands: settings.files and settings.commands != :none,
      speak_up: settings.speak > 0,
      delegate: settings.deep > 0
    ]

    for(p <- Role.get(space.id, role).permissions, p in Permissions.agent(), p in job, do: p) ++
      for {p, true} <- here, p in job, do: p
  end

  defp allowed(%{kind: :person} = actor, space, role) do
    allowed = Role.get(space.id, role).permissions

    cond do
      :skip_review not in allowed -> allowed
      not elem(Settings.newest(space), 0).skip_review -> allowed -- [:skip_review]
      true -> allowed ++ Permissions.load(actor.permissions, Permissions.organisation())
    end
  end

  @doc "The key of the role that a member has in a space, or `nil`."
  def role(actor, space) do
    Repo.one(
      from [member: m, role: r] in in_spaces(),
        where: m.id == ^actor.id,
        where: as(:space).id == ^space.id,
        select: r.key
    )
  end

  @doc """
  Whether the role of someone in a space allows all of this, so they can give it to others
  and take it away. A space that forbids skipping reviews changes nothing here.
  """
  def covers?(actor, space, permissions) when is_list(permissions) do
    role = Role.get(space.id, role(actor, space))
    role != nil and permissions -- role.permissions == []
  end

  def covers?(actor, space, %Member{} = member) do
    case Role.get(space.id, role(member, space)) do
      nil -> true
      role -> covers?(actor, space, role.permissions)
    end
  end

  @doc "The people in a space whose role allows this, the lead first."
  def people_who(space, permission),
    do: from([member: m] in members_who(space, permission), where: m.kind == :person)

  @doc "The agents in a space who may do this and can work, because they have a model."
  def agents_who(space, permission) do
    from [member: m] in members_who(space, permission),
      where: m.kind == :agent and not is_nil(m.model)
  end

  @doc "The people and agents in a space who may do this, the lead first. An agent's job counts too."
  def members_who(space, permission) do
    jobs = from j in Job, where: ^to_string(permission) in j.allows, select: j.name

    from [member: m, role: r, space: s, in_space: sm] in in_spaces(),
      where: s.id == ^space.id,
      where: ^to_string(permission) in r.permissions,
      where: m.kind == :person or m.job in subquery(jobs),
      order_by: [desc: m.id == s.lead_id, asc: sm.inserted_at, asc: m.name]
  end

  @doc "The spaces where the role of a person allows this."
  def spaces_where(%Member{kind: :person} = actor, permission) do
    theirs =
      from [member: m, role: r, space: s] in in_spaces(),
        where: m.id == ^actor.id and ^to_string(permission) in r.permissions,
        select: s.id

    from s in Space, where: s.id in subquery(theirs)
  end

  def spaces_where(_actor, _permission), do: from(s in Space, where: false)

  # Everyone in every space, with their role. The lead is whoever the space says it is.
  defp in_spaces do
    from m in Member,
      as: :member,
      join: sm in "space_members",
      as: :in_space,
      on: sm.member_id == m.id,
      join: s in Space,
      as: :space,
      on: s.id == sm.space_id,
      join: r in Role,
      as: :role,
      on:
        r.space_id == s.id and
          r.key == fragment("CASE WHEN ? = ? THEN 'lead' ELSE ? END", m.id, s.lead_id, sm.role)
  end

  @doc "The spaces whose name a member may know."
  def known_spaces(%Member{kind: :person} = actor) do
    from s in Space, where: s.access != :private or s.id in subquery(own_space_ids(actor))
  end

  def known_spaces(%Member{kind: :agent} = actor), do: own_spaces(actor)

  @doc "The spaces that a member can read."
  def readable_spaces(%Member{kind: :person} = actor) do
    from s in Space, where: s.access == :open or s.id in subquery(own_space_ids(actor))
  end

  def readable_spaces(actor), do: own_spaces(actor)

  @doc "The spaces a member is in."
  def own_spaces(actor), do: from(s in Space, where: s.id in subquery(own_space_ids(actor)))

  @doc "The members that someone may know: everyone for a person, those in its spaces for an agent."
  def known_members(%Member{kind: :person}), do: from(m in Member, where: is_nil(m.closed_at))

  def known_members(%Member{kind: :agent} = actor) do
    together =
      from sm in "space_members",
        where: sm.space_id in subquery(own_space_ids(actor)),
        select: sm.member_id

    from m in Member,
      where: is_nil(m.closed_at) and (m.id == ^actor.id or m.id in subquery(together))
  end

  defp own_space_ids(actor) do
    from sm in "space_members",
      where: sm.member_id == type(^actor.id, :binary_id),
      select: sm.space_id
  end

  defp uuid(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :not_found}
    end
  end
end
