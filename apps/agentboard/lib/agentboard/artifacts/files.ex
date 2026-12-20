defmodule Agentboard.Artifacts.Files do
  @moduledoc """
  The files of artifacts. They are in the database, because that's all that the server and the
  runner have in common, and one that didn't change is there only once.

  Other apps can't use this module: it doesn't ask policy. What comes in is checked here: the
  names, the types and how much it is.
  """
  import Ecto.Query
  alias Agentboard.Artifacts.Artifact
  alias Agentboard.Repo
  alias Agentboard.Runs.Secrets

  @text %{
    "html" => "text/html",
    "css" => "text/css",
    "js" => "text/javascript",
    "mjs" => "text/javascript",
    "json" => "application/json",
    "svg" => "image/svg+xml",
    "csv" => "text/csv",
    "txt" => "text/plain",
    "md" => "text/plain"
  }
  @types Map.merge(@text, %{
           "png" => "image/png",
           "jpg" => "image/jpeg",
           "jpeg" => "image/jpeg",
           "gif" => "image/gif",
           "webp" => "image/webp",
           "avif" => "image/avif",
           "ico" => "image/x-icon",
           "woff" => "font/woff",
           "woff2" => "font/woff2",
           "ttf" => "font/ttf"
         })

  @first "index.html"
  @most 100
  @largest 5_000_000
  @space 200_000_000

  def first, do: @first

  @doc "What to call the type of a file, with how its letters are stored."
  def type(path) do
    ending = ending(path)
    if text?(path), do: @text[ending] <> "; charset=utf-8", else: @types[ending]
  end

  def text?(path), do: is_map_key(@text, ending(path))

  defp ending(path), do: path |> Path.extname() |> String.downcase() |> String.trim_leading(".")

  @doc """
  Checks files before they're saved. `files` is a map from paths to what's in them. Returns
  them without keys and other secrets, or what is wrong with them, in words for an agent.
  """
  def read(files) do
    files = Map.new(files, fn {path, content} -> {String.trim_leading(path, "./"), content} end)

    cond do
      not is_map_key(files, @first) ->
        {:error, "There has to be an #{@first}. It's what opens first."}

      map_size(files) > @most ->
        {:error, "Those are more than #{@most} files."}

      size(files) > @largest ->
        {:error, "That is more than #{div(@largest, 1_000_000)} MB."}

      bad = Enum.find(Map.keys(files), &(not path?(&1))) ->
        {:error, "This name doesn't work: #{bad}"}

      bad = Enum.find(Map.keys(files), &(type(&1) == nil)) ->
        {:error, "Files of this type can't be published: #{bad}"}

      bad = Enum.find(files, &unreadable?/1) ->
        {:error, "This isn't text in UTF-8: #{elem(bad, 0)}"}

      true ->
        {:ok, Map.new(files, &clean/1)}
    end
  end

  defp path?(path) do
    String.valid?(path) and String.length(path) <= 200 and
      Enum.all?(String.split(path, "/"), &(&1 =~ ~r/\A[\p{L}\p{N}_][\p{L}\p{N} ._@+-]*\z/u))
  end

  defp unreadable?({path, content}), do: text?(path) and not String.valid?(content)

  defp clean({path, content}),
    do: {path, if(text?(path), do: Secrets.clean(content), else: content)}

  @doc "How much is in these files together."
  def size(files), do: files |> Map.values() |> Enum.map(&byte_size/1) |> Enum.sum()

  @doc """
  Saves the files of a version that was just made, inside `Agentboard.Events.Log`. Says
  `{:error, :full}` if the space has no room for them.
  """
  def save(space_id, artifact_id, number, files) do
    rows =
      for {path, content} <- files,
          do: %{
            path: path,
            hash: :crypto.hash(:sha256, content),
            size: byte_size(content),
            content: content
          }

    if room?(space_id, artifact_id, for(r <- rows, do: {r.hash, r.size})) do
      space = Ecto.UUID.dump!(space_id)
      hashes = Enum.map(rows, & &1.hash)

      # What is there already isn't sent to the database again.
      there =
        Repo.all(
          from b in "blobs", where: b.space_id == ^space and b.hash in ^hashes, select: b.hash
        )

      blobs =
        for r <- Enum.uniq_by(rows, & &1.hash),
            r.hash not in there,
            do: r |> Map.delete(:path) |> Map.put(:space_id, space)

      Repo.insert_all("blobs", blobs)

      files =
        for r <- rows,
            do: %{
              artifact_id: Ecto.UUID.dump!(artifact_id),
              number: number,
              path: r.path,
              space_id: space,
              hash: r.hash,
              size: r.size
            }

      Repo.insert_all("artifact_files", files)
      :ok
    else
      {:error, :full}
    end
  end

  @doc "Gives the version `to` the files that `from` has."
  def copy(artifact_id, from, to) do
    files =
      from f in of(artifact_id, from),
        select: %{
          artifact_id: f.artifact_id,
          number: ^to,
          path: f.path,
          space_id: f.space_id,
          hash: f.hash,
          size: f.size
        }

    Repo.insert_all("artifact_files", files)
  end

  @doc """
  Whether a space has room for an artifact, with these more files as `{hash, size}`. What was
  removed doesn't count, so removing makes room.
  """
  def room?(space_id, artifact_id, more \\ []) do
    there =
      from f in "artifact_files",
        join: a in Artifact,
        on: a.id == type(f.artifact_id, :binary_id),
        where: f.space_id == type(^space_id, :binary_id),
        where: is_nil(a.removed_at) or a.id == ^artifact_id,
        distinct: true,
        select: %{hash: f.hash, size: f.size}

    used = Repo.one(from t in subquery(there), select: type(coalesce(sum(t.size), 0), :integer))
    more = Map.new(more)
    hashes = Map.keys(more)
    known = Repo.all(from t in subquery(there), where: t.hash in ^hashes, select: t.hash)

    used + (more |> Map.drop(known) |> Map.values() |> Enum.sum()) <=
      Application.get_env(:agentboard, :artifact_room, @space)
  end

  @doc "The paths of a version, with how large each is."
  def list(artifact_id, number) do
    Repo.all(
      from f in of(artifact_id, number), order_by: f.path, select: %{path: f.path, size: f.size}
    )
  end

  @doc "What is in one file, or `nil`."
  def content(artifact_id, number, path) do
    Repo.one(
      from f in of(artifact_id, number),
        join: b in "blobs",
        on: b.space_id == f.space_id and b.hash == f.hash,
        where: f.path == ^path,
        select: b.content
    )
  end

  @doc "All files of a version, as `read/1` takes them."
  def all(artifact_id, number) do
    Repo.all(
      from f in of(artifact_id, number),
        join: b in "blobs",
        on: b.space_id == f.space_id and b.hash == f.hash,
        select: {f.path, b.content}
    )
    |> Map.new()
  end

  defp of(artifact_id, number) do
    from f in "artifact_files",
      where: f.artifact_id == type(^artifact_id, :binary_id) and f.number == ^number
  end
end
