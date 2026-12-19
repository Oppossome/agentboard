defmodule Agentboard.Repo.Migrations.HandingOver do
  use Ecto.Migration

  def up do
    create table(:handovers, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      # The part that was handed over, and the issue that it's a part of.
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :parent_id, references(:issues, type: :binary_id), null: false
      add :from_id, references(:members, type: :binary_id), null: false
      add :to_id, references(:members, type: :binary_id), null: false
      # What the work on it may cost, in millionths of a dollar.
      add :budget, :bigint, null: false
      add :ended_at, :utc_datetime_usec
      # How it ended, or empty while it goes on.
      add :outcome, :string
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create constraint(:handovers, :some_money, check: "budget > 0")
    create constraint(:handovers, :to_someone_else, check: "from_id <> to_id")

    create constraint(:handovers, :outcome_is_known,
             check: "outcome IN ('finished', 'dropped', 'split', 'back')"
           )

    create constraint(:handovers, :ended_with_an_outcome,
             check: "(ended_at IS NULL) = (outcome IS NULL)"
           )

    create unique_index(:handovers, [:issue_id],
             where: "ended_at IS NULL",
             name: :handovers_one_open
           )

    create index(:handovers, [:issue_id])
    create index(:handovers, [:parent_id])
    create index(:handovers, [:from_id])
    create index(:handovers, [:to_id])

    execute "UPDATE jobs SET allows = array_append(allows, 'delegate') WHERE 'work' = ANY(allows)"
  end

  def down do
    execute "UPDATE jobs SET allows = array_remove(allows, 'delegate')"
    execute "UPDATE space_settings SET settings = settings - 'deep'"
    drop table(:handovers)
  end
end
