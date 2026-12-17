defmodule Agentboard.Runs.Step do
  @moduledoc """
  One line in the log of a run. There are many, so they aren't events. `kind` is
  `:thinking`, `:read`, `:changed`, `:ran`, `:said` or `:did`.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}
  @foreign_key_type :binary_id

  schema "run_steps" do
    field :kind, Ecto.Enum, values: [:thinking, :read, :changed, :ran, :said, :did]
    field :text, :string
    field :details, :string
    field :at, :utc_datetime_usec
    belongs_to :run, Agentboard.Runs.Run
  end
end
