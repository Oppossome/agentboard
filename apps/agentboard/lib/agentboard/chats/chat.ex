defmodule Agentboard.Chats.Chat do
  @moduledoc "A place to talk in a space. Every space has one called General, which stays."
  use Agentboard.Schema

  @general "General"

  schema "chats" do
    field :name, :string
    field :purpose, :string, default: ""
    # Whether agents may say something here without being mentioned. That costs money.
    field :speak_up, :boolean, default: false
    field :archived_at, :utc_datetime_usec
    belongs_to :space, Agentboard.Spaces.Space
    timestamps()
  end

  def general(space) do
    %__MODULE__{
      space_id: space.id,
      name: @general,
      purpose: "News and questions for the whole space"
    }
  end

  def general?(chat), do: chat.name == @general

  @doc """
  The body of a message in a chat. `top` is the number of the top message that it answers, or
  `nil` for a top message, which then says nothing about that.
  """
  def message(chat_id, id, text, top, more \\ %{}) do
    body = Map.merge(%{"chat" => chat_id, "id" => id, "text" => text, "mentions" => []}, more)
    if top, do: Map.put(body, "reply_to", top), else: body
  end

  def changeset(chat, attrs) do
    # The name of General stays, so it isn't read from the form.
    fields =
      if chat.id && general?(chat), do: [:purpose, :speak_up], else: [:name, :purpose, :speak_up]

    chat
    |> cast(attrs, fields)
    |> update_change(:name, &(&1 && &1 |> String.split() |> Enum.join(" ")))
    |> validate_required([:name])
    |> validate_length(:name, max: 24)
    |> validate_length(:purpose, max: 120)
    |> unique_constraint(:name,
      name: :chats_name,
      message: "is already used by a chat here, perhaps an archived one"
    )
  end
end
