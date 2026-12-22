defmodule Agentboard.Repo.Migrations.SimplerHandingOn do
  @moduledoc """
  Agents hand work on in simpler ways. Sub-issues go to whoever the workflow says, and their
  role pays for them, so no money is set aside in `handovers` any more. An agent can pass its
  issue to another role and get it back. An approved plan makes plain issues, which say what
  they came from.

  Going back makes an empty `handovers` again, and forgets who passed an issue on.
  """
  use Ecto.Migration

  def up do
    drop table(:handovers)

    alter table(:issues) do
      # The agent that passed it to another role, and gets it back. And why.
      add :back_to_id, references(:members, type: :binary_id)
      add :pass_reason, :text
      # The issue whose plan made this one. That one ended when the plan was approved.
      add :split_from_id, references(:issues, type: :binary_id)
    end

    create index(:issues, [:split_from_id], where: "split_from_id IS NOT NULL")
  end

  def down do
    drop index(:issues, [:split_from_id])

    alter table(:issues) do
      remove :back_to_id
      remove :pass_reason
      remove :split_from_id
    end

    create table(:handovers, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :parent_id, references(:issues, type: :binary_id), null: false
      add :from_id, references(:members, type: :binary_id), null: false
      add :to_id, references(:members, type: :binary_id), null: false
      add :budget, :bigint, null: false
      add :ended_at, :utc_datetime_usec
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

    for column <- [:issue_id, :parent_id, :from_id, :to_id],
        do: create(index(:handovers, [column]))
  end
end
