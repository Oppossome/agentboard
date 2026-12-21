defmodule Agentboard.Spaces.Departure do
  @moduledoc """
  What happens in the spaces of someone whose account is closed. Other apps can't
  use this: it doesn't ask policy, and `Agentboard.Accounts.close/2` does.
  """
  import Ecto.Query
  alias Agentboard.Issues.Moves
  alias Agentboard.Members.{Crew, Member}
  alias Agentboard.Repo
  alias Agentboard.Spaces.{Membership, Space}

  @doc """
  Takes a member out of every space, inside `Agentboard.Events.Log.write_everywhere/1`.
  What they were working on is Ready again. Returns the events of each space.
  """
  def from_everywhere(member, owner) do
    # An agent isn't in `space_members` any more, once its account is closed.
    ids =
      if member.kind == :agent,
        do: Crew.space_ids(member.job),
        else: select(of_member("space_people", member), [sm], sm.space_id)

    spaces = Repo.all(from s in Space, where: s.id in subquery(ids))

    Repo.delete_all(of_member("join_requests", member))
    Repo.delete_all(of_member("space_people", member))

    Enum.flat_map(spaces, fn space ->
      new_lead = if space.lead_id == member.id, do: replace_lead(space, owner)
      body = %{"member" => member.name, "new_lead" => new_lead}
      # With the lead as they are now, who gets the reviews.
      now = Repo.get!(Space, space.id)
      handed_off = Moves.hand_off(now, member, owner) ++ Moves.settle(now, owner)
      for event <- [{owner.id, "member.account_closed", body} | handed_off], do: {space.id, event}
    end)
  end

  defp replace_lead(space, owner) do
    case longest_in(space) || (space.access != :private && owner) do
      # Nobody can open it any more, so no agent may go on in it unseen.
      false ->
        Repo.delete_all(of_space("space_people", space))
        Repo.delete_all(of_space("space_agent_roles", space))
        nil

      lead ->
        Membership.add(space, lead)
        Repo.delete_all(Membership.row("join_requests", space, lead))
        Membership.make_lead(space, lead)
        lead.name
    end
  end

  defp longest_in(space) do
    Repo.one(
      from m in Member,
        join: sm in "space_members",
        on: sm.member_id == m.id,
        where: sm.space_id == type(^space.id, :binary_id) and m.kind == :person,
        order_by: [sm.inserted_at, m.name],
        limit: 1
    )
  end

  defp of_member(table, member),
    do: from(r in table, where: r.member_id == type(^member.id, :binary_id))

  defp of_space(table, space),
    do: from(r in table, where: r.space_id == type(^space.id, :binary_id))
end
