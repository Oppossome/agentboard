defmodule Agentboard.Workflow.Automation do
  @moduledoc """
  An exception to where the stages lead. When an issue of this `kind` does `on` at
  the stage `at`, then `action`.

    * `on` - `:pass`, `:fail`, `:enter`, or `:wait` after 4 hours
    * `kind` - the kind of issue, `"touch"` for one that touches logins, or `""` for any
    * `action` - `:send` it to the stage `to`, `:tell` the lead, or only run the `:tests`
  """
  defstruct [:on, :at, :action, :to, kind: "", off: false]

  @type t :: %__MODULE__{}

  @doc "Whether it can do something already. There are no tests to run and no changed files yet."
  def works?(%__MODULE__{action: action, kind: kind}), do: action != :tests and kind != "touch"
end
