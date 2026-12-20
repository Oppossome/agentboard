defmodule Agentboard.Knowledge.Find do
  @moduledoc """
  Finds entries. Other apps can't use this module: it doesn't ask policy, so whoever calls it
  has asked about the space before. `Agentboard.Knowledge` and `Agentboard.Desk` do.
  """
  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query
  alias Agentboard.Knowledge.{Entry, Folder, Gap}
  alias Agentboard.{Meaning, Repo}

  @shown Entry.shown()
  @most_found 20
  @most_fitting 3
  # In characters. More is no question.
  @longest_question 1_000

  @doc """
  Looks for something among the entries in these states, see `Agentboard.Knowledge.search/3`.
  In `ranked` is all that was found, in one list. `vector` is what was looked for.
  """
  def find(space, text, states, vector \\ nil) do
    text = question(text)

    if text == "" do
      %{words: [], meaning: [], ranked: [], vector: nil}
    else
      vector = vector || Meaning.of(text)
      words = same_words(space, text, states, vector == nil)
      meaning = close_to(space, states, vector, Meaning.near(), @most_found)
      known = MapSet.new(words, & &1.id)

      %{
        words: words,
        meaning: Enum.reject(meaning, &(&1.id in known)),
        ranked: ranked(words, meaning),
        vector: vector
      }
    end
  end

  # What means something similar, the closest first.
  defp close_to(space, states, to, least, most) do
    ids = from e in among(space, states), select: e.id
    close = Meaning.closest(ids, to, least, most)

    Repo.all(from e in Entry, where: e.id in ^Map.keys(close), preload: :folder)
    |> Enum.sort_by(&close[&1.id], :desc)
  end

  @doc "A text as something to look for: not too long, and nothing that can't be stored."
  def question(text), do: text |> Meaning.readable() |> String.slice(0, @longest_question)

  # What is far up in both lists comes first. Only the place counts, because how good a match
  # is can't be compared between the two.
  defp ranked(words, meaning) do
    points =
      for list <- [words, meaning], {e, place} <- Enum.with_index(list, 1), reduce: %{} do
        points -> Map.update(points, e.id, 1 / (60 + place), &(&1 + 1 / (60 + place)))
      end

    (words ++ meaning) |> Enum.uniq_by(& &1.id) |> Enum.sort_by(&points[&1.id], :desc)
  end

  @doc "Entries of a space in these states, as a query."
  def among(space, states),
    do: from(e in Entry, where: e.space_id == ^space.id and e.state in ^states)

  # The start of every word has to be in it, in any order. Or the whole text as it is, which
  # finds error codes and paths. Or the title is nearly the same, with a typing mistake. If
  # meanings can't be compared, some of the words are enough.
  defp same_words(space, text, states, some?) do
    words = Regex.scan(~r/[\p{L}\p{M}\p{N}]+/u, text) |> List.flatten() |> Enum.uniq()
    long = if some?, do: Enum.filter(words, &(String.length(&1) > 3)), else: []
    words = if long == [], do: words, else: long
    query = Enum.map_join(words, if(some?, do: " | ", else: " & "), &(&1 <> ":*"))
    piece = "%" <> String.replace(text, ~r/([\\%_])/, "\\\\\\1") <> "%"

    from(e in among(space, states),
      left_join: f in assoc(e, :folder),
      as: :folder,
      preload: [folder: f],
      limit: @most_found
    )
    |> where(
      [e, f],
      fragment(
        "to_tsvector('simple', concat_ws(' ', ?, ?, ?)) @@ to_tsquery('simple', ?)",
        e.title,
        e.text,
        f.path,
        ^query
      ) or ilike(e.title, ^piece) or ilike(e.text, ^piece) or ilike(f.path, ^piece) or
        fragment("word_similarity(?, ?) > 0.6", ^text, e.title)
    )
    |> order_by([e, f],
      desc: fragment("? ILIKE ?", e.title, ^piece),
      desc:
        fragment(
          "ts_rank(setweight(to_tsvector('simple', ?), 'A') || to_tsvector('simple', ?), to_tsquery('simple', ?))",
          e.title,
          e.text,
          ^query
        ),
      desc: fragment("word_similarity(?, ?)", ^text, e.title),
      asc: e.title
    )
    |> Repo.all()
  end

  @doc "The accepted entries that fit an issue best. None is better than a wrong one."
  def fitting(space, issue),
    do: close_to(space, [:accepted], {:record, issue.id}, Meaning.sure(), @most_fitting)

  @doc "An entry that seems to say the same as these words, or `nil`. Only a hint."
  def like(space, title, text, but \\ nil) do
    others = from e in among(space, @shown), where: ^but_not(but)
    ids = from e in others, select: e.id
    close = Meaning.closest(ids, Meaning.of("#{title}\n#{text}"), Meaning.same(), 1)

    same_title =
      from e in others,
        where: fragment("lower(?) = lower(?)", e.title, ^question(title)),
        limit: 1

    case Map.keys(close) do
      [id] -> Repo.get(Entry, id)
      [] -> Repo.one(same_title)
    end
  end

  defp but_not(nil), do: true
  defp but_not(id), do: dynamic([e], e.id != ^id)

  @doc """
  Remembers that a member looked for something in vain, inside `Agentboard.Events.Log`.
  What means the same counts together. Returns the event.
  """
  def missed(space, actor, question, vector) do
    ids = from g in Gap, where: g.space_id == ^space.id, select: g.id

    case Map.keys(Meaning.closest(ids, vector, Meaning.same(), 1)) do
      [id] ->
        gap = Repo.get!(Gap, id)
        gap |> change(times: gap.times + 1, member_id: actor.id) |> Repo.update!()

      [] ->
        Repo.insert!(%Gap{space_id: space.id, member_id: actor.id, question: question})
    end

    {actor.id, "knowledge.missed", %{"question" => question}}
  end

  @doc "Remembers that a run got these entries to read."
  def used(entries, run_id) do
    rows =
      for e <- entries, do: %{entry_id: Ecto.UUID.dump!(e.id), run_id: Ecto.UUID.dump!(run_id)}

    Repo.insert_all("entry_uses", rows, on_conflict: :nothing)
    :ok
  end

  @doc "The paths of all folders in a space."
  def paths(space), do: Enum.map(folders(space), & &1.path)

  @doc "The folders of a space, by path."
  def folders(space) do
    Repo.all(
      from f in Folder, where: f.space_id == ^space.id, order_by: fragment("lower(?)", f.path)
    )
  end

  @doc "The folder with this path, in any spelling of capitals, or `nil`."
  def at(_space, nil), do: nil

  def at(space, path) do
    Repo.one(
      from f in Folder,
        where: f.space_id == ^space.id and fragment("lower(?) = lower(?)", f.path, ^path)
    )
  end
end
