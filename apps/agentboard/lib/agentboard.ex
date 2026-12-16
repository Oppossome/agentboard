defmodule Agentboard do
  @moduledoc """
  The rules and the database. It knows nothing about the web.

  Other apps may only use this module and the ones listed in `exports`. The
  `boundary` compiler checks that. `Agentboard.Repo` stays out of the list, so
  nothing can read or write without going through a function in this app.
  """
  use Boundary, deps: [], exports: [], check: [aliases: true]
end
