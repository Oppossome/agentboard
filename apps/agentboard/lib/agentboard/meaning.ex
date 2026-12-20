defmodule Agentboard.Meaning do
  @moduledoc """
  Finds what means the same in other words. A model turns each text into a vector, and those
  with a similar meaning are close to each other.

  The model is in the web server, behind `Agentboard.Meaning.Model`, and nothing is sent to anyone else.
  `config :agentboard, :meaning` says where it is:

    * a module - here, in this program
    * `:elsewhere` - in the server, while this is another program that uses the same database
    * `nil` - nowhere

  Without a model, or before it's ready, only words are compared. So whoever asks here has to
  expect `nil`.

  The vectors are made from the records and can always be made again. A change deletes them
  with `forget/1`, and `Agentboard.Meaning.Keeper` makes those that are missing.
  """
  import Ecto.Query
  alias Agentboard.{Relay, Repo}

  # From about 50 questions with a known answer, see docs/mockup/milestones.html. With less,
  # most of what is found is wrong.
  @near 0.3
  # For what someone gets without asking. There, a wrong one is worse than none.
  @sure 0.4
  # Two texts that say the same.
  @same 0.65

  @topic "meaning"
  @wait 5_000
  # In characters. The model reads about 500 tokens at once.
  @section 1_200
  @most_sections 20

  def near, do: @near
  def sure, do: @sure
  def same, do: @same
  def topic, do: @topic

  def module, do: Application.get_env(:agentboard, :meaning)

  @doc """
  The vector of a text, to look for others that are close to it, or `nil`. Only the first part
  of a long text counts.
  """
  def of(text) do
    text = text |> readable() |> String.slice(0, @section)

    case text != "" && module() do
      none when none in [nil, false] -> nil
      :elsewhere -> ask_server(text)
      module -> here(module, text)
    end
  end

  @doc "A text that someone looks for, without what can't be stored. Anything else is empty."
  def readable(text) when is_binary(text) do
    if String.valid?(text), do: text |> String.replace(<<0>>, "") |> String.trim(), else: ""
  end

  def readable(_), do: ""

  defp here(module, text) do
    with true <- module.ready?(),
         {:ok, [vector]} <- module.vectors([text]) do
      dump(vector)
    else
      _ -> nil
    end
  end

  # The text is in the database, because messages between programs hold no content.
  defp ask_server(text) do
    id = Ecto.UUID.generate()
    row = %{id: Ecto.UUID.dump!(id), text: text, inserted_at: DateTime.utc_now()}
    Phoenix.PubSub.subscribe(Agentboard.PubSub, topic(id))
    Repo.insert_all("meaning_questions", [row])
    Relay.broadcast(@topic, {:question, id})

    receive do
      {:agentboard, {:answered, ^id}} -> :ok
    after
      @wait -> :ok
    end

    Phoenix.PubSub.unsubscribe(Agentboard.PubSub, topic(id))
    {_, rows} = Repo.delete_all(from q in question(id), select: q.vector)
    List.first(rows)
  end

  @doc "Answers another program, also when there is nothing to say."
  def answer(id) do
    text = Repo.one(from q in question(id), select: q.text)
    if vector = text && of(text), do: Repo.update_all(question(id), set: [vector: vector])
    Relay.broadcast(topic(id), {:answered, id})
  end

  defp question(id), do: from(q in "meaning_questions", where: q.id == type(^id, :binary_id))
  defp topic(id), do: "#{@topic}:#{id}"

  @doc "Removes questions that nobody waits for any more."
  def tidy do
    old = DateTime.add(DateTime.utc_now(), -1, :hour)
    Repo.delete_all(from q in "meaning_questions", where: q.inserted_at < ^old)
  end

  ## The vectors of records

  @doc "Forgets what a record meant, because its words changed. Inside the same transaction."
  def forget(id),
    do: Repo.delete_all(from m in "meanings", where: m.record_id == type(^id, :binary_id))

  @doc "The same for all records with these ids, a query."
  def forget_all(ids),
    do: Repo.delete_all(from m in "meanings", where: m.record_id in subquery(ids))

  @doc "Saves what a record means, one vector for each section, from `sections/2`."
  def save(id, model, vectors) do
    forget(id)

    # Without a type for vectors in the library, they go there as text.
    for {vector, n} <- Enum.with_index(vectors) do
      Repo.query!(
        "INSERT INTO meanings (record_id, position, model, vector) VALUES ($1, $2, $3, $4::text::vector) ON CONFLICT DO NOTHING",
        [Ecto.UUID.dump!(id), n, model, dump(vector)]
      )
    end

    :ok
  end

  defp dump(vector), do: "[" <> Enum.map_join(vector, ",", &to_string/1) <> "]"

  @doc "The ids of records with a meaning."
  def known, do: from(m in "meanings", select: type(m.record_id, :binary_id))

  @doc "Throws away what another model made, because the two can't be compared."
  def only(model), do: Repo.delete_all(from m in "meanings", where: m.model != ^model)

  @doc """
  Those of `ids`, a query for ids, that are close to something, as a map from their id to how
  close they are, from 0 to 1. `to` is a vector from `of/1`, or `{:record, id}`. At least
  `least`, and only the closest `most`.
  """
  def closest(_ids, nil, _least, _most), do: %{}

  # Each section is compared, and the closest one counts.
  def closest(ids, to, least, most) do
    from(m in "meanings",
      join: o in subquery(other(to)),
      on: true,
      where: m.record_id in subquery(ids),
      where: fragment("1 - (? <=> ?)", m.vector, o.vector) >= ^least,
      group_by: m.record_id,
      order_by: [desc: selected_as(:close)],
      limit: ^most,
      select:
        {type(m.record_id, :binary_id),
         selected_as(max(fragment("1 - (? <=> ?)", m.vector, o.vector)), :close)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp other({:record, id}),
    do:
      from(m in "meanings",
        where: m.record_id == type(^id, :binary_id),
        select: %{vector: m.vector}
      )

  defp other(vector),
    do:
      from(v in fragment("SELECT (?::text)::vector AS vector", ^vector),
        select: %{vector: v.vector}
      )

  @doc """
  What the model reads of a record: pieces of its text that aren't too long for it, each with
  the `head`, such as the title, because a piece alone can be about anything.
  """
  def sections(head, text) do
    text
    |> String.trim()
    |> String.split(~r/\n\s*\n/, trim: true)
    |> Enum.flat_map(&pieces/1)
    |> Enum.reduce([], fn
      piece, [last | rest] when byte_size(last) + byte_size(piece) < @section ->
        [last <> "\n" <> piece | rest]

      piece, all ->
        [piece | all]
    end)
    |> Enum.reverse()
    |> case do
      [] -> [head]
      sections -> for s <- Enum.take(sections, @most_sections), do: head <> "\n" <> s
    end
  end

  defp pieces(text) do
    if String.length(text) <= @section do
      [text]
    else
      {now, later} = String.split_at(text, @section)
      [now | pieces(later)]
    end
  end
end
