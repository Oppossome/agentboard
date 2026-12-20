defmodule Agentboard.Issues.Words do
  @moduledoc "Checks of what someone wrote, before it's stored."
  import Ecto.Changeset

  @doc "The database can't store a zero byte, or bytes that aren't text."
  def validate(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, changeset ->
      validate_change(changeset, field, fn _, text ->
        if storable?(text), do: [], else: [{field, "has characters that can't be saved"}]
      end)
    end)
  end

  @doc "Whether the database can store the text: valid UTF-8, without a zero byte."
  def storable?(text), do: String.valid?(text) and not String.contains?(text, <<0>>)

  @doc "A text with something in it, without the spaces around it."
  def tidy(text, longest) when is_binary(text) do
    text = if String.valid?(text), do: String.trim(text), else: ""

    if text != "" and storable?(text) and String.length(text) <= longest,
      do: {:ok, text},
      else: {:error, :invalid}
  end

  def tidy(_, _), do: {:error, :invalid}
end
