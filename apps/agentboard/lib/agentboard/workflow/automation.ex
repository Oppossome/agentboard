defmodule Agentboard.Workflow.Automation do
  @moduledoc """
  An exception to where the stages lead. When an issue of this `kind` does `on` at
  the stage `at`, then `action`.

    * `on` - `:pass`, `:fail`, `:enter`, or `:wait` after 4 hours
    * `kind` - the kind of issue, `"touch"` for one whose files touch logins or permissions, or `""` for any
    * `action` - `:send` it to the stage `to`, `:tell` the lead, or only run the `:tests`, without a reviewer
  """
  defstruct [:on, :at, :action, :to, kind: "", off: false]

  @type t :: %__MODULE__{}
end
