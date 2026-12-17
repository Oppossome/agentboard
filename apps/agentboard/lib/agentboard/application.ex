defmodule Agentboard.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Agentboard.Repo,
      {DNSCluster, query: Application.get_env(:agentboard, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Agentboard.PubSub},
      Agentboard.Relay,
      {Oban, Application.fetch_env!(:agentboard, Oban)}
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Agentboard.Supervisor)
  end
end
