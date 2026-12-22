import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :agentboard, Agentboard.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "127.0.0.1",
  database: "agentboard_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  # In browser tests each connection of the browser keeps one of its own, see BrowserCase.
  pool_size: max(System.schedulers_online() * 2, 32)

# Tests run the jobs themselves.
config :agentboard, Oban, testing: :manual

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :agentboard_web, AgentboardWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "NrRQ7BlOtA2dfRDDKGLcYdv/ZVTLyNAoB7v3WZXk1dw0UBtwCcaSrkB9TnAQs9wH",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Fast hashes, only for tests. Everywhere else the library's own, slower settings count.
config :argon2_elixir, t_cost: 1, m_cost: 8

# Tests run in one program, in transactions that are never saved.
config :agentboard, relay: false

# Also when a test starts the server.
config :agentboard_web, runner: nil

# No test asks a real model.
config :agentboard_runner, model: AgentboardRunner.FakeModel, env_file: nil

# No test reaches a push service.
config :agentboard_web, push_request: [plug: {Req.Test, AgentboardWeb.Push}]

# No test loads the real model. Tests make the vectors themselves.
config :agentboard, meaning: Agentboard.FakeMeaning
