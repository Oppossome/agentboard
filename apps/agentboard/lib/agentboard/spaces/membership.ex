defmodule Agentboard.Spaces.Membership do
  @moduledoc """
  How someone gets into a space and becomes its lead. Other apps can't use this: it doesn't
  ask policy, and expects to run inside `Agentboard.Events.Log`.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Repo
  alias Agentboard.Spaces.Role

  @doc "Puts a person in a space, in their first role. Returns 0 if they were in it, or 1."
  def add(space, member) do
    row = %{
      space_id: Ecto.UUID.dump!(space.id),
      member_id: Ecto.UUID.dump!(member.id),
      role: Role.first(),
      from_number: Log.last_number(space.id),
      inserted_at: DateTime.utc_now()
    }

    {count, _} = Repo.insert_all("space_people", [row], on_conflict: :nothing)
    count
  end

  @doc "Makes someone in the space its lead."
  def make_lead(space, member) do
    space = space |> Ecto.Changeset.change(lead_id: member.id) |> Repo.update!()
    # They don't get an older role back when they hand it over again.
    Repo.update_all(row("space_people", space, member), set: [role: "member"])
    space
  end

  @doc """
  The row of a person in a table about a space, as a query. To change who is in it, use
  `space_people`. In `space_members` are the agents too, and it can only be read.
  """
  def row(table, space, member) do
    from r in table,
      where:
        r.space_id == type(^space.id, :binary_id) and
          r.member_id == type(^member.id, :binary_id)
  end
end
