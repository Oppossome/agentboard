defmodule Agentboard.Knowledge do
  @moduledoc """
  What the team has learned: short entries in folders, see `Agentboard.Knowledge.Entry`.

  Anyone who can write in a space proposes one. Whoever keeps its knowledge accepts it, and
  what they write themselves is accepted at once. Agents only propose, through
  `Agentboard.Desk`, and only find what was accepted.

  A search finds entries with the same words, and those that mean the same in other words, see
  `Agentboard.Meaning`.
  """
  import Ecto.Changeset, only: [change: 2, add_error: 3]
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Issue, Moves}
  alias Agentboard.Knowledge.{Entry, Find, Folder, Gap}
  alias Agentboard.{Meaning, Meetings, Policy, Repo}

  @shown Entry.shown()
  @most_gaps 20

  ## Reading

  @doc """
  The knowledge of a space, as a map with:

    * `entries` - those that are proposed or accepted, by title, without their text
    * `old` - those that were rejected or don't count any more
    * `folders` - by path
    * `gaps` - what agents looked for and didn't find, the most wanted first
  """
  def list(scope, space_id) do
    with {:ok, actor, space} <- Policy.space(scope, :read, space_id) do
      entries =
        Repo.all(
          from e in Entry,
            where: e.space_id == ^space.id,
            order_by: [asc: fragment("lower(?)", e.title), asc: e.inserted_at],
            select: struct(e, [:id, :space_id, :folder_id, :title, :state]),
            preload: :folder
        )
        |> visible(actor)
        |> with_used()

      {now, old} = Enum.split_with(entries, &(&1.state in @shown))

      gaps =
        Repo.all(
          from g in Gap,
            where: g.space_id == ^space.id,
            order_by: [desc: g.times, desc: g.updated_at],
            limit: @most_gaps,
            preload: :member
        )

      {:ok, %{entries: now, old: old, folders: Find.folders(space), gaps: gaps}}
    end
  end

  # An agent can't rely on what nobody has accepted.
  defp states(%{kind: :agent}), do: [:accepted]
  defp states(_), do: Ecto.Enum.values(Entry, :state)

  defp visible(entries, actor), do: Enum.filter(entries, &(&1.state in states(actor)))

  defp with_used(entries) do
    ids = Enum.map(entries, & &1.id)

    used =
      Repo.all(
        from u in "entry_uses",
          where: u.entry_id in type(^ids, {:array, :binary_id}),
          group_by: u.entry_id,
          select: {type(u.entry_id, :binary_id), count()}
      )
      |> Map.new()

    for e <- entries, do: %{e | used: Map.get(used, e.id, 0)}
  end

  @doc "One entry, with who wrote it, who decided about it, and what it was learned from."
  def get(scope, id) do
    with {:ok, actor, _, entry} <- Policy.record(scope, :read, Entry, id),
         [entry] <- visible([entry], actor) do
      {:ok, full(entry)}
    else
      [] -> {:error, :not_found}
      error -> error
    end
  end

  defp full(entry) do
    entry = Repo.preload(entry, [:folder, :by, :decided_by, :meeting], force: true)
    [entry] = with_used([%{entry | issue: Moves.by_id([entry.issue_id])[entry.issue_id]}])
    entry
  end

  @doc """
  What someone should decide about: the proposed entries where they keep the knowledge,
  without their text. It's read again after almost everything that happens.
  """
  def waiting(scope) do
    Policy.with_actor(scope, fn actor ->
      Repo.all(
        from e in Entry,
          where: e.state == :proposed,
          where:
            e.space_id in subquery(
              from s in Policy.spaces_where(actor, :keep_knowledge), select: s.id
            ),
          order_by: e.updated_at,
          select:
            struct(e, [:id, :space_id, :issue_id, :by_id, :title, :state, :edits, :updated_at]),
          preload: [:space, :by]
      )
    end)
  end

  ## Finding

  @doc """
  Looks for something in a space, in any words. The answer has lists of entries:

    * `words` - with these words in them
    * `meaning` - the others, that mean something similar
    * `vector` - what the text means, or `nil` if meanings couldn't be compared

  Whoever looks for the same text again can give that `vector`, so the model isn't asked twice.
  """
  def search(scope, space_id, text, vector \\ nil) do
    with {:ok, actor, space} <- Policy.space(scope, :read, space_id) do
      states = for s <- @shown, s in states(actor), do: s
      {:ok, Map.take(Find.find(space, text, states, vector), [:words, :meaning, :vector])}
    end
  end

  @doc """
  About an issue: `fits`, the few accepted entries that are about the same, and `learned`,
  those that were written from it.
  """
  def about_issue(scope, issue_id) do
    with {:ok, actor, space, issue} <- Policy.record(scope, :read, Issue, issue_id) do
      learned =
        Repo.all(
          from e in Find.among(space, @shown),
            where: e.issue_id == ^issue.id,
            order_by: e.inserted_at,
            preload: :folder
        )

      {:ok, %{fits: Find.fitting(space, issue), learned: visible(learned, actor)}}
    end
  end

  @doc "An entry that seems to say the same as these words, or `nil`. Only a hint."
  def similar(scope, space_id, title, text, but \\ nil) do
    with {:ok, _, space} <- Policy.space(scope, :post, space_id),
         do: {:ok, Find.like(space, title, text, but)}
  end

  ## Writing

  @doc """
  Writes an entry, with a `title` and a `text`. It can also have a `folder`, the `issue` or
  `meeting` that it was learned from, and the `gap` that it closes, all as ids.

  It's only proposed, unless whoever writes it keeps the knowledge here.
  """
  def create(scope, space_id, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    write(scope, :post, space_id, fn actor, space ->
      with {:ok, folder} <- folder(space, attrs["folder"]),
           {:ok, issue} <- issue(space, attrs["issue"]),
           {:ok, meeting} <- meeting(space, attrs["meeting"]) do
        keeps? = keeps?(actor, space)

        entry = %Entry{
          space_id: space.id,
          by_id: actor.id,
          folder_id: folder && folder.id,
          issue_id: issue && issue.id,
          meeting_id: meeting && meeting.id,
          state: if(keeps?, do: :accepted, else: :proposed),
          decided_by_id: if(keeps?, do: actor.id)
        }

        with {:ok, entry} <- Repo.insert(Entry.changeset(entry, attrs)) do
          close(space, attrs["gap"])
          kind = if keeps?, do: "knowledge.written", else: "knowledge.proposed"
          {:ok, full(entry), event(actor, entry, kind)}
        end
      end
    end)
  end

  # Asks policy again once the log is held, because it can have changed until then.
  defp write(scope, permission, space_id, fun) do
    with {:ok, _, space} <- Policy.space(scope, permission, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, permission, space.id),
             do: fun.(actor, space)
      end)
    end
  end

  # The same for something in a space.
  defp write_about(scope, permission, schema, id, fun) do
    with {:ok, _, space, _} <- Policy.record(scope, permission, schema, id),
         do: write(scope, permission, space.id, fun)
  end

  defp keeps?(actor, space), do: :keep_knowledge in Policy.permissions(actor, space)

  @doc """
  Changes the `title` and `text`. `edits` is the version that someone saw. Whoever wrote it
  can do this until it's accepted, and after that only those who keep the knowledge.
  """
  def edit(scope, id, edits, attrs) do
    change_entry(scope, :post, id, edits, fn actor, space, entry ->
      changeset = Entry.changeset(entry, attrs)

      cond do
        not (keeps?(actor, space) or (entry.by_id == actor.id and entry.state == :proposed)) ->
          {:error, :forbidden}

        changeset.valid? and changeset.changes == %{} ->
          {:unchanged, full(entry)}

        true ->
          with {:ok, entry} <- Repo.update(change(changeset, edits: entry.edits + 1)) do
            Meaning.forget(entry.id)
            {:ok, full(entry), event(actor, entry, "knowledge.changed")}
          end
      end
    end)
  end

  @doc """
  Decides about an entry, as it was with these `edits`: `:accepted`, `:rejected`, or
  `:outdated` for one that was true once.
  """
  def decide(scope, id, edits, state) when state in [:accepted, :rejected, :outdated] do
    change_entry(scope, :keep_knowledge, id, edits, fn actor, _space, entry ->
      cond do
        entry.state == state ->
          {:unchanged, full(entry)}

        # Something has to have been right before it's outdated, and nobody rejects it then.
        {entry.state, state} in [
          {:proposed, :outdated},
          {:accepted, :rejected},
          {:outdated, :rejected}
        ] ->
          {:error, :moved}

        true ->
          entry = entry |> change(state: state, decided_by_id: actor.id) |> Repo.update!()
          {:ok, full(entry), event(actor, entry, "knowledge.#{state}")}
      end
    end)
  end

  @doc "Puts an entry into a folder, or in none for `nil`."
  def move(scope, id, folder_id) do
    change_entry(scope, :post, id, nil, fn actor, space, entry ->
      with {:ok, folder} <- folder(space, folder_id) do
        if entry.folder_id == (folder && folder.id) do
          {:unchanged, full(entry)}
        else
          entry = entry |> change(folder_id: folder && folder.id) |> Repo.update!()
          Meaning.forget(entry.id)
          body = %{"folder" => folder && folder.path}
          {:ok, full(entry), event(actor, entry, "knowledge.moved", body)}
        end
      end
    end)
  end

  defp change_entry(scope, permission, id, edits, fun) do
    write_about(scope, permission, Entry, id, fn actor, space ->
      entry = Repo.get!(Entry, id)

      cond do
        # It looks the same to an agent as one that doesn't exist.
        visible([entry], actor) == [] -> {:error, :not_found}
        edits not in [nil, entry.edits] -> {:error, :changed}
        true -> fun.(actor, space, entry)
      end
    end)
  end

  # It's in the history of the issue too.
  defp event(actor, entry, kind, body \\ %{}) do
    body = Map.merge(%{"title" => entry.title, "entry" => entry.id}, body)
    {actor.id, kind, body, [entry.id, entry.issue_id]}
  end

  ## Folders

  @doc "Makes a folder with this name, inside another one or at the top for `nil`."
  def add_folder(scope, space_id, name, inside \\ nil) do
    write(scope, :post, space_id, fn actor, space ->
      with {:ok, above} <- folder(space, inside),
           folder = Folder.changeset(%Folder{space_id: space.id}, above && above.path, name),
           {:ok, folder} <- Repo.insert(folder),
           do: {:ok, folder, folder_event(actor, folder, "folder.created")}
    end)
  end

  @doc "Gives a folder another name. Everything in it stays there."
  def rename_folder(scope, id, name) do
    change_folder(scope, id, fn actor, space, folder ->
      changeset = Folder.changeset(folder, Folder.above(folder.path), name)

      if changeset.valid? and changeset.changes == %{} do
        {:unchanged, folder}
      else
        with {:ok, new} <- Repo.update(changeset) do
          inside = inside(space, folder.path)

          for f <- inside do
            path = new.path <> String.replace_prefix(f.path, folder.path, "")
            f |> change(path: path) |> Repo.update!()
          end

          forget_in([new | inside])
          body = %{"old" => folder.path}
          {:ok, new, folder_event(actor, new, "folder.renamed", body)}
        end
      end
    end)
  end

  @doc "Removes a folder. What is in it goes into the one around it, and nothing is lost."
  def delete_folder(scope, id) do
    change_folder(scope, id, fn actor, space, folder ->
      above = Folder.above(folder.path)
      inside = inside(space, folder.path)
      forget_in([folder | inside])
      into(folder, Find.at(space, above))

      # The ones closer to the top first, so that the others find them.
      for f <- inside do
        path =
          String.replace_prefix(f.path, folder.path <> "/", if(above, do: above <> "/", else: ""))

        case Find.at(space, path) do
          nil -> f |> change(path: path) |> Repo.update!()
          there -> into(f, there)
        end
      end

      {:ok, folder, folder_event(actor, folder, "folder.deleted")}
    end)
  end

  defp into(folder, other) do
    from(e in Entry, where: e.folder_id == ^folder.id)
    |> Repo.update_all(set: [folder_id: other && other.id])

    Repo.delete!(folder)
  end

  defp inside(space, path),
    do: for(f <- Find.folders(space), f.path != path, Folder.within?(f.path, path), do: f)

  # The path belongs to what an entry means.
  defp forget_in(folders) do
    ids = Enum.map(folders, & &1.id)
    Meaning.forget_all(from e in Entry, where: e.folder_id in ^ids, select: e.id)
  end

  defp folder_event(actor, folder, kind, body \\ %{}),
    do: {actor.id, kind, Map.put(body, "path", folder.path)}

  defp change_folder(scope, id, fun) do
    write_about(scope, :post, Folder, id, fn actor, space ->
      case Repo.get(Folder, id) do
        nil -> {:error, :not_found}
        folder -> fun.(actor, space, folder)
      end
    end)
  end

  ## What nobody found

  @doc "Says that nobody has to write down what agents looked for."
  def close_gap(scope, id) do
    write_about(scope, :post, Gap, id, fn actor, space ->
      case close(space, id) do
        nil -> {:unchanged, nil}
        gap -> {:ok, gap, {actor.id, "knowledge.not_needed", %{"question" => gap.question}}}
      end
    end)
  end

  defp close(space, id) do
    if gap = Moves.in_space(Gap, space, id) do
      Meaning.forget(gap.id)
      Repo.delete!(gap)
    end
  end

  ## What an entry points to, all in the same space

  defp folder(space, id), do: here(Folder, space, id, :folder)
  defp issue(space, id), do: here(Issue, space, id, :issue)
  defp meeting(space, id), do: here(Meetings.Meeting, space, id, :meeting)

  defp here(_schema, _space, none, _field) when none in [nil, ""], do: {:ok, nil}

  defp here(schema, space, id, field) do
    case Moves.in_space(schema, space, id) do
      nil ->
        changeset = %Entry{} |> change(%{}) |> add_error(field, "isn't there any more")
        {:error, %{changeset | action: :insert}}

      found ->
        {:ok, found}
    end
  end
end
