defmodule Agentboard.Spaces.Departure do
  @moduledoc """
  What happens in the spaces of someone whose account is closed. Other apps can't
  use this: it doesn't ask policy, and `Agentboard.Accounts.close/2` does.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.Moves
  alias Agentboard.Members.Member
  alias Agentboard.Repo
  alias Agentboard.Spaces.{Role, Space}

  @doc """
  Takes a member out of every space, inside `Agentboard.Events.Log.write_everywhere/1`.
  What they were working on is Ready again. Returns the events of each space.
  """
  def from_everywhere(member, owner) do
    spaces =
      Repo.all(
        from s in Space,
          join: sm in "space_members",
          on: sm.space_id == s.id,
          where: sm.member_id == type(^member.id, :binary_id)
      )

    Repo.delete_all(of_member("join_requests", member))
    Repo.delete_all(of_member("space_members", member))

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
        Repo.delete_all(of_space("space_members", space))
        nil

      lead ->
        space |> Ecto.Changeset.change(lead_id: lead.id) |> Repo.update!()
        add(space, lead)
        # They don't get an older role back when they hand it over again.
        theirs = where(of_space("space_members", space), member_id: type(^lead.id, :binary_id))
        Repo.update_all(theirs, set: [role: "member"])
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

  defp add(space, member) do
    row = %{
      space_id: Ecto.UUID.dump!(space.id),
      member_id: Ecto.UUID.dump!(member.id),
      role: Role.first(member),
      from_number: Log.last_number(space.id),
      inserted_at: DateTime.utc_now()
    }

    Repo.insert_all("space_members", [row], on_conflict: :nothing)

    Repo.delete_all(
      where(of_space("join_requests", space), member_id: type(^member.id, :binary_id))
    )
  end

  defp of_member(table, member),
    do: from(r in table, where: r.member_id == type(^member.id, :binary_id))

  defp of_space(table, space),
    do: from(r in table, where: r.space_id == type(^space.id, :binary_id))
end
