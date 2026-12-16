defmodule Agentboard.Schema do
  @moduledoc """
  What every table has in common. Ids are random, because counting ids would
  show that there are spaces you can't see.
  """
  defmacro __using__(_) do
    quote do
      use Ecto.Schema
      import Ecto.Changeset

      @primary_key {:id, :binary_id, autogenerate: true}
      @foreign_key_type :binary_id
      @timestamps_opts [type: :utc_datetime_usec]
    end
  end
end
