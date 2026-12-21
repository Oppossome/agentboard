defmodule Agentboard.Notes do
  @moduledoc """
  What the agents of a role remember, see `Agentboard.Notes.Note`. The agents themselves learn
  and correct through `Agentboard.Desk`, without approval. People can look at all of it where
  they can read the space it's from, and change it where they can write.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Moves, Words}
  alias Agentboard.{Knowledge, Policy, Repo}
  alias Agentboard.Members.Crew
  alias Agentboard.Notes.{Memory, Note}

  @doc """
  The notes of a role that someone can read, the newest first, and how many are `hidden`,
  because they're from a space that this person can't read. `mine` are the ids of the spaces
  whose notes they can change.
  """
  def list(scope, role) do
    with {:ok, actor} <- Policy.actor(scope) do
      all = from n in Note, where: n.role == ^role
      readable = from s in Policy.readable_spaces(actor), select: s.id

      notes =
        Repo.all(
          from n in all,
            where: n.space_id in subquery(readable),
            order_by: [desc: n.inserted_at, desc: n.id],
            preload: [:space, :member, :by]
        )

      issues = Moves.by_id(for %{issue_id: id} when id != nil <- notes, do: id)
      hidden = Repo.aggregate(all, :count) - length(notes)
      spaces = notes |> Enum.map(& &1.space) |> Enum.uniq_by(& &1.id)
      mine = for s <- spaces, :post in Policy.permissions(actor, s), do: s.id
      notes = for n <- notes, do: %{n | issue: issues[n.issue_id]}
      {:ok, %{notes: notes, hidden: hidden, mine: mine}}
    end
  end

  @doc "The spaces that let a role in and where someone may teach its agents something."
  def spaces(scope, role) do
    Policy.with_actor(scope, fn actor ->
      spaces =
        from s in Policy.own_spaces(actor),
          where: s.id in subquery(Crew.space_ids(role)),
          order_by: s.name

      for space <- Repo.all(spaces), :post in Policy.permissions(actor, space), do: space
    end)
  end

  @doc "A person teaches all agents of a role something, for a space that lets it in."
  def teach(scope, space_id, role, text) do
    with {:ok, %{kind: :person}, space} <- Policy.space(scope, :post, space_id),
         true <- Enum.any?(spaces(scope, role), &(&1.id == space.id)) || {:error, :not_found},
         {:ok, text} <- Words.tidy(text, Note.longest()) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :post, space.id),
             do: Memory.add(space, actor, role, text)
      end)
    else
      {:ok, _, _} -> {:error, :forbidden}
      error -> error
    end
  end

  @doc "Changes what a note says. `edits` is the one of the note that this person read."
  def correct(scope, id, text, edits) do
    with {:ok, text} <- Words.tidy(text, Note.longest()),
         do: change(scope, id, &Memory.correct(&1, &2, text, edits))
  end

  @doc "Goes back to the earlier words."
  def restore(scope, id, edits), do: change(scope, id, &Memory.restore(&1, &2, edits))

  @doc "Lets all agents of the role forget it."
  def forget(scope, id), do: change(scope, id, &Memory.forget/2)

  @doc "Puts a note into the knowledge of its space, for people and every agent there."
  def share(scope, id) do
    with {:ok, %{kind: :person}, space, note} <- Policy.record(scope, :post, Note, id) do
      Knowledge.create(scope, space.id, %{
        title: Words.title(note.text),
        text: note.text,
        issue: note.issue_id
      })
    else
      {:ok, _, _, _} -> {:error, :forbidden}
      error -> error
    end
  end

  # Agents have the Desk for this.
  defp change(scope, id, fun) do
    with {:ok, %{kind: :person}, space, _} <- Policy.record(scope, :post, Note, id) do
      Log.write(space.id, fn ->
        with {:ok, actor, _, note} <- Policy.record(scope, :post, Note, id), do: fun.(note, actor)
      end)
    else
      {:ok, _, _, _} -> {:error, :forbidden}
      error -> error
    end
  end
end
