defmodule Agentboard.Notes.Memory do
  @moduledoc """
  What the agents of a role remember, for `Agentboard.Notes` and `Agentboard.Desk`. It doesn't
  ask policy. What changes something expects to run inside `Agentboard.Events.Log`, in the log
  of the space where the note was learned, and returns events.

  A note is used where it was learned, and one from an open space everywhere. What others
  can't read stays in its space, or an agent could carry it out of there.
  """
  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query
  alias Agentboard.Notes.Note
  alias Agentboard.Spaces.Space
  alias Agentboard.{Meaning, Repo}

  @most_fitting 8
  @most_earlier 20

  @doc "The notes of a role that its agents can use in a space, as a query."
  def usable(role, space) do
    open = from s in Space, where: s.access == :open, select: s.id

    from n in Note,
      where: n.role == ^role,
      where: n.space_id == ^space.id or n.space_id in subquery(open)
  end

  @doc """
  Those that fit something best: `{:record, id}` of an issue, or a text. Where meanings can't
  be compared, the ones that were used or changed last.
  """
  def fitting(role, space, about) do
    usable = usable(role, space)

    case meaning(about) do
      nil ->
        Repo.all(from n in usable, order_by: [desc: n.updated_at], limit: @most_fitting)

      to ->
        ids = from n in usable, select: n.id
        close = Meaning.closest(ids, to, Meaning.near(), @most_fitting)

        # One that nobody has compared yet can be the one that matters.
        new =
          from n in usable,
            where: n.id not in subquery(Meaning.known()),
            order_by: [desc: n.inserted_at],
            limit: 2

        found = Repo.all(from n in Note, where: n.id in ^Map.keys(close))
        Enum.sort_by(found, &close[&1.id], :desc) ++ Repo.all(new)
    end
  end

  defp meaning({:record, id}) do
    known = from m in Meaning.known(), where: m.record_id == type(^id, :binary_id)
    if Repo.exists?(known), do: {:record, id}
  end

  defp meaning(text), do: Meaning.of(text)

  @doc "Counts that a run got these to read."
  def used(notes) do
    ids = Enum.map(notes, & &1.id)
    Repo.update_all(from(n in Note, where: n.id in ^ids), inc: [uses: 1])
    :ok
  end

  @doc "One that says the same, or `nil`."
  def like(role, space, text) do
    ids = from n in usable(role, space), select: n.id

    case Map.keys(Meaning.closest(ids, Meaning.of(text), Meaning.same(), 1)) do
      [id] -> Repo.get(Note, id)
      [] -> Repo.one(from n in usable(role, space), where: n.text == ^text, limit: 1)
    end
  end

  @doc "Adds one that `member` learned on an issue, or that a person teaches."
  def add(space, member, role, text, issue \\ nil) do
    note =
      Repo.insert!(%Note{
        role: role,
        space_id: space.id,
        text: text,
        member_id: member.id,
        issue_id: issue && issue.id
      })

    {:ok, note,
     event(member, note, if(member.kind == :agent, do: "note.learned", else: "note.taught"))}
  end

  @doc "Changes what a note says, if it's still what `edits` says. The earlier words stay."
  def correct(note, member, text, edits) do
    case Repo.get(Note, note.id) do
      nil -> {:error, :not_found}
      %{edits: now} when now != edits -> {:error, :changed}
      %{text: ^text} = note -> {:unchanged, note}
      note -> {:ok, reword(note, member, text), event(member, note, "note.corrected")}
    end
  end

  @doc "Goes back to what a note said before its last correction. That is a correction too."
  def restore(note, member, edits) do
    case Repo.get(Note, note.id) do
      nil ->
        {:error, :not_found}

      %{edits: now} when now != edits ->
        {:error, :changed}

      %{earlier: []} ->
        {:error, :not_found}

      %{earlier: [%{"text" => text} | _]} = note ->
        {:ok, reword(note, member, text), event(member, note, "note.restored")}
    end
  end

  defp reword(note, member, text) do
    before = %{
      "text" => note.text,
      # Who changed it, and when.
      "by" => member.name,
      "at" => DateTime.to_iso8601(DateTime.utc_now())
    }

    Meaning.forget(note.id)

    note
    |> change(
      text: text,
      edits: note.edits + 1,
      by_id: member.id,
      earlier: Enum.take([before | note.earlier], @most_earlier)
    )
    |> Repo.update!()
  end

  @doc "Forgets one, for all agents of the role. Its words are gone."
  def forget(note, member) do
    Meaning.forget(note.id)
    Repo.delete!(note)
    {:ok, note, event(member, note, "note.forgotten")}
  end

  # Without its words, so one that is forgotten isn't in the history.
  defp event(member, note, kind),
    do: {member.id, kind, %{"role" => note.role}, [note.id, note.issue_id]}
end
