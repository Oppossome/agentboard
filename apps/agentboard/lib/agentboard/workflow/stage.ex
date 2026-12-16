defmodule Agentboard.Workflow.Stage do
  @moduledoc """
  One column on the board.

    * `type` - `:wait` at the start, `:done` at the end, and between them `:work`
      and `:check`
    * `who` - `:anyone`, a `:person`, or an `:agent` with this `job`
    * `pass` and `fail` - where an issue goes next. Only a check can fail
    * `limit` - after how many failures a person decides. Only for an agent's check
    * `tests` - whether the tests run before an agent checks
  """
  defstruct [
    :id,
    :name,
    :type,
    :pass,
    :fail,
    :limit,
    who: :anyone,
    job: "",
    tests: false,
    text: ""
  ]

  @type t :: %__MODULE__{}
end
