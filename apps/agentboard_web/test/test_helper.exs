# The browser tests take a minute, so `mix precommit` runs them and `mix test` doesn't.
ExUnit.start(exclude: [:browser])
Ecto.Adapters.SQL.Sandbox.mode(Agentboard.Repo, :manual)
