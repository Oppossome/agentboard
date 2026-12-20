defmodule Agentboard.Release do
  @moduledoc "What a release can do without Mix. `bin/start` in it calls this before the server."

  @doc "Brings the database up to date. Others that start at the same time wait for it."
  def migrate do
    Application.load(:agentboard)

    for repo <- Application.fetch_env!(:agentboard, :ecto_repos),
        do: {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))

    :ok
  end
end
