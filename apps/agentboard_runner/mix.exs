defmodule AgentboardRunner.MixProject do
  use Mix.Project

  def project do
    [
      app: :agentboard_runner,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:boundary] ++ Mix.compilers()
    ]
  end

  # It starts nothing by itself. `mix agentboard.runner` does.
  def application, do: [extra_applications: [:logger]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:agentboard, in_umbrella: true},
      {:jason, "~> 1.2"},
      {:req, "~> 0.7.5"},
      # Plays the part of OpenRouter in tests.
      {:plug, "~> 1.16", only: :test},
      {:boundary, "~> 0.12.1", runtime: false}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"]
    ]
  end
end
