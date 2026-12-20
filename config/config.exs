# This file is responsible for configuring your umbrella
# and **all applications** and their dependencies with the
# help of the Config module.
#
# Note that all applications in your umbrella share the
# same configuration and dependencies, which is why they
# all use the same configuration file. If you want different
# configurations or dependencies per app, it is best to
# move said applications out of the umbrella.
import Config

# Configure Mix tasks and generators
config :agentboard,
  ecto_repos: [Agentboard.Repo]

# Jobs that wait for a moment, such as a claim that runs out. They are in the database, so
# they survive a restart.
config :agentboard, Oban,
  repo: Agentboard.Repo,
  # Only the server sends notifications, see `mix agentboard.runner`.
  queues: [timers: 5, push: 5],
  plugins: [{Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60}, Oban.Plugins.Lifeline]

# Puts notifications into words and sends them.
config :agentboard, notifier: AgentboardWeb.Push

# The model for searching by meaning. Only the server has it, see `mix agentboard.runner`.
config :agentboard, meaning: AgentboardWeb.Meaning
# It would fill the log while it downloads.
config :bumblebee, progress_bar_enabled: false

config :agentboard_runner,
  ecto_repos: [Agentboard.Repo],
  # The projects that agents work on, and a copy for each issue. AGENTBOARD_HOME changes it.
  home: Path.expand("../.agentboard", __DIR__),
  # Can have the key for OpenRouter.
  env_file: Path.expand("../.env", __DIR__)

config :agentboard_web,
  ecto_repos: [Agentboard.Repo],
  generators: [context_app: :agentboard],
  # Where that model is, after it was downloaded once. AGENTBOARD_HOME changes it.
  model_folder: Path.expand("../.agentboard/model", __DIR__),
  # The server starts this program, so agents can work. AGENTBOARD_RUNNER=off turns it off.
  runner: [
    command: ~w(mix agentboard.runner --with-server),
    cd: Path.expand("..", __DIR__)
  ]

# Configures the endpoint
config :agentboard_web, AgentboardWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  # Says "restarting" to open pages when the server stops, so they connect again. Bandit's
  # usual code means "go away", and then LiveView loads the page again.
  http: [websocket_options: [shutdown_close: 1012]],
  render_errors: [
    formats: [html: AgentboardWeb.ErrorHTML, json: AgentboardWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Agentboard.PubSub,
  live_view: [signing_salt: "nqyJcFkE"]

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  agentboard_web: [
    args:
      ~w(js/app.js css/app.css --bundle --target=es2022 --outdir=../priv/static/assets --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../apps/agentboard_web/assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Never write these to the log
config :phoenix, :filter_parameters, ["password", "token", "text"]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"
