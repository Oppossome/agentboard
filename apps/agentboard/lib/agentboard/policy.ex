defmodule Agentboard.Policy do
  @moduledoc """
  Who may do what. Every read and write asks here, for people and agents alike.

  Nothing is remembered between two questions: the member and the space are read
  from the database each time, so losing access works at once.

  | Access | Who knows it exists | Who can read it | How to get in |
  | --- | --- | --- | --- |
  | Open | every person | every person | join |
  | By request | every person | its members | ask the lead |
  | Private | its members | its members | the lead brings you in |

  Only its members write in a space, people and agents alike.

  The owner has no way around this. An agent only knows the spaces it is in. It
  never changes access, rules or members, and no setting can allow that.
  """
  import Ecto.Query
  alias Agentboard.{Repo, Scope}
  alias Agentboard.Members.Member
  alias Agentboard.Spaces.Space

  @doc "The member who asks, as they are now."
  def actor(%Scope{member: %Member{id: id}}) do
    case Repo.get(Member, id) do
      %Member{closed_at: nil} = member -> {:ok, member}
      _ -> {:error, :forbidden}
    end
  end

  def actor(nil), do: {:error, :forbidden}

  @doc "Asks about something in the whole organisation."
  def organisation(scope, action) do
    with {:ok, actor} <- actor(scope) do
      if may?(actor, action), do: {:ok, actor}, else: {:error, :forbidden}
    end
  end

  defp may?(%Member{kind: :person}, action) when action in [:create_space, :change_password],
    do: true

  defp may?(%Member{kind: :person, owner: true}, action)
       when action in [:add_member, :make_link, :close_account],
       do: true

  defp may?(_actor, _action), do: false

  @doc "Asks about a space, and returns it."
  def space(scope, action, space_id) do
    with {:ok, actor} <- actor(scope),
         {:ok, id} <- uuid(space_id),
         %Space{} = space <- Repo.one(from s in known_spaces(actor), where: s.id == ^id) do
      if may?(actor, action, space, member?(actor, space)),
        do: {:ok, actor, space},
        else: {:error, :forbidden}
    else
      nil -> {:error, :not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp may?(_actor, :read, _space, true), do: true
  defp may?(_actor, :post, _space, true), do: true
  defp may?(%{kind: :person}, :arrange_chats, _space, true), do: true
  defp may?(%{kind: :person}, :read, space, false), do: space.access == :open
  defp may?(%{kind: :person}, :join, space, in?), do: in? or space.access == :open
  defp may?(%{kind: :person}, :ask, space, in?), do: in? or space.access == :by_request
  defp may?(%{kind: :person}, :leave, _space, true), do: true
  defp may?(%{kind: :person, id: id}, :lead, space, true), do: space.lead_id == id
  defp may?(_actor, _action, _space, _in?), do: false

  @doc "The spaces whose name a member may know."
  def known_spaces(%Member{kind: :person} = actor) do
    from s in Space, where: s.access != :private or s.id in subquery(own_space_ids(actor))
  end

  def known_spaces(%Member{kind: :agent} = actor), do: own_spaces(actor)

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

  defp member?(actor, space),
    do: Repo.exists?(from s in own_spaces(actor), where: s.id == ^space.id)

  defp uuid(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :not_found}
    end
  end
end
