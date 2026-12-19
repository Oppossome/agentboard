defmodule Agentboard.Workflow.Automation do
  @moduledoc """
  An exception to where the stages lead. When an issue of this `kind` does `on` at
  the stage `at`, then `action`.

    * `on` - `:pass`, `:fail`, `:enter`, `:wait` after 4 hours, or `:stuck` when it failed as
      often as it can
    * `kind` - the kind of issue, `"touch"` for one whose files touch logins or permissions, or `""` for any
    * `action` - `:send` it to the stage `to`, `:tell` the lead, only run the `:tests`, without
      a reviewer, `:ask` an agent with this `job`, or a person without one, or `:meet`, which
      calls a meeting of whoever works on it, the agents with that job and the last reviewer
    * `text` - what is asked, or what the meeting should settle
  """
  defstruct [:on, :at, :action, :to, kind: "", job: "", text: "", off: false]

  @type t :: %__MODULE__{}
end
