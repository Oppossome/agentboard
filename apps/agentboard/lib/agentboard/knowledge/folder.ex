defmodule Agentboard.Knowledge.Folder do
  @moduledoc """
  A place for entries. It only has a path, such as `Engineering/Testing`, and is inside the
  folder with the path before the last `/`.
  """
  use Agentboard.Schema
  alias Agentboard.Issues.Words

  @type t :: %__MODULE__{}

  @longest 60
  @deepest 5

  schema "folders" do
    field :path, :string
    belongs_to :space, Agentboard.Spaces.Space
    timestamps()
  end

  def longest, do: @longest

  @doc "One with this name, inside the one with the path `above`, or at the top for `nil`."
  def changeset(folder, above, name) do
    name = if is_binary(name) and String.valid?(name), do: String.trim(name), else: ""

    change(folder, path: if(above, do: "#{above}/#{name}", else: name))
    |> validate_change(:path, fn _, path ->
      cond do
        name == "" ->
          [path: "can't be blank"]

        String.contains?(name, "/") ->
          [path: "can't have a / in it"]

        String.length(name) > @longest ->
          [path: {"should be at most %{count} character(s)", count: @longest}]

        length(String.split(path, "/")) > @deepest ->
          [path: "is too deep"]

        true ->
          []
      end
    end)
    |> Words.validate([:path])
    |> unique_constraint(:path,
      name: :folders_path_index,
      message: "is already the name of a folder there"
    )
  end

  def name(path), do: path |> String.split("/") |> List.last()

  @doc "The path of the folder around it, or `nil` at the top."
  def above(path) do
    case path |> String.split("/") |> Enum.drop(-1) do
      [] -> nil
      parts -> Enum.join(parts, "/")
    end
  end

  @doc "Whether a path is that of this folder or of one inside it."
  def within?(path, folder), do: path == folder or String.starts_with?(path, folder <> "/")
end
