defmodule Agentboard.Repo.Migrations.AgentsThatReview do
  use Ecto.Migration

  def up do
    # Agents check the work of others from now on. Each space can take that away again.
    execute """
    UPDATE roles SET permissions = permissions || '{review}'
    WHERE key = 'agent' AND NOT permissions::text[] @> '{review}'
    """

    execute """
    UPDATE jobs SET allows = allows || '{review}'
    WHERE name = 'Reviewer' AND NOT allows::text[] @> '{review}'
    """

    alter table(:jobs) do
      # Those of `allows` where an agent asks a person first.
      add :asks, {:array, :string}, null: false, default: []
    end

    # A merge and a test run are done by the program, and nobody is asked then.
    drop constraint(:issues, :waiting_is_known)

    create constraint(:issues, :waiting_is_known,
             check: "waiting IN ('tests', 'review', 'stuck', 'merge')"
           )

    alter table(:claims) do
      # Who gave it. The same as the holder if they took it.
      add :by_id, references(:members, type: :binary_id)
    end

    alter table(:results) do
      modify :member_id, :binary_id, null: true, from: {:binary_id, null: false}
      add :how, :string, null: false, default: "review"
      # What was checked, if it was files.
      add :commit, :string
      # What an agent said about work that passed.
      add :summary, :text
    end

    create constraint(:results, :how_is_known, check: "how IN ('review', 'tests', 'merge')")

    create constraint(:results, :only_a_review_is_by_someone,
             check: "(how = 'review') = (member_id IS NOT NULL)"
           )

    alter table(:changes) do
      # All that changed. `files` only has the first of them.
      add :paths, {:array, :text}, null: false, default: []
      # The commit on the main branch that has it.
      add :merged, :string
    end

    execute """
    UPDATE changes SET paths = ARRAY(SELECT f->>'path' FROM unnest(files) f)
    """

    alter table(:runs) do
      add :kind, :string, null: false, default: "work"
      # Where the issue was when it started, for a review.
      add :turn, :integer
      modify :member_id, :binary_id, null: true, from: {:binary_id, null: false}
      modify :model, :string, null: true, from: {:string, null: false}
    end

    execute "UPDATE runs SET kind = 'answer' WHERE chat_id IS NOT NULL"

    create constraint(:runs, :kind_is_known,
             check: "kind IN ('work', 'answer', 'review', 'tests', 'merge')"
           )

    create constraint(:runs, :only_agents_think,
             check: """
             (kind IN ('tests', 'merge')) = (member_id IS NULL) AND
               (member_id IS NULL) = (model IS NULL)
             """
           )

    # However many runners there are, an issue is tested or merged by one of them, and a
    # project only gets one merge at a time.
    create unique_index(:runs, [:issue_id],
             where: "state = 'running' AND member_id IS NULL",
             name: :runs_one_task
           )

    create unique_index(:runs, [:space_id],
             where: "state = 'running' AND kind = 'merge'",
             name: :runs_one_merge
           )

    # What an agent needs a person for while it works, and what they said.
    create table(:questions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :issue_id, references(:issues, type: :binary_id), null: false
      # Empty for the question whether to take it at all.
      add :claim_id, references(:claims, type: :binary_id)
      add :member_id, references(:members, type: :binary_id), null: false
      add :to_id, references(:members, type: :binary_id), null: false
      add :kind, :string, null: false
      add :text, :text, null: false
      add :why, :text, null: false, default: ""
      # The first is the one that the agent recommends.
      add :options, {:array, :text}, null: false
      add :words, {:array, :text}, null: false, default: []
      # When the first option counts without an answer.
      add :due, :utc_datetime_usec
      add :state, :string, null: false, default: "open"
      add :answer, :text
      add :allowed, :boolean
      # Empty if nobody answered in time.
      add :answered_by_id, references(:members, type: :binary_id)
      add :answered_at, :utc_datetime_usec
      # A command that was allowed once has run.
      add :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create constraint(:questions, :kind_is_known,
             check: "kind IN ('question', 'command', 'files', 'work')"
           )

    create constraint(:questions, :state_is_known,
             check: "state IN ('open', 'answered', 'withdrawn')"
           )

    create constraint(:questions, :answered_or_not,
             check: "(state = 'answered') = (answer IS NOT NULL AND answered_at IS NOT NULL)"
           )

    # Time alone never allows an agent anything.
    create constraint(:questions, :only_a_person_allows,
             check: """
             (kind = 'question' OR due IS NULL) AND
               (allowed IS NULL OR (kind <> 'question' AND answered_by_id IS NOT NULL))
             """
           )

    create unique_index(:questions, [:issue_id, :member_id],
             where: "state = 'open'",
             name: :questions_one_open
           )

    create index(:questions, [:issue_id])
    create index(:questions, [:to_id], where: "state = 'open'", name: :questions_waiting)
  end

  def down do
    drop table(:questions)

    execute "DELETE FROM run_steps WHERE run_id IN (SELECT id FROM runs WHERE member_id IS NULL)"
    execute "DELETE FROM runs WHERE member_id IS NULL"
    drop constraint(:runs, :only_agents_think)
    drop constraint(:runs, :kind_is_known)
    drop index(:runs, [:issue_id], name: :runs_one_task)
    drop index(:runs, [:space_id], name: :runs_one_merge)

    alter table(:runs) do
      remove :kind
      remove :turn
      modify :member_id, :binary_id, null: false
      modify :model, :string, null: false
    end

    alter table(:changes) do
      remove :paths
      remove :merged
    end

    execute "DELETE FROM results WHERE member_id IS NULL"
    drop constraint(:results, :only_a_review_is_by_someone)

    alter table(:results) do
      modify :member_id, :binary_id, null: false
      remove :how
      remove :commit
      remove :summary
    end

    alter table(:claims), do: remove(:by_id)
    execute "UPDATE issues SET waiting = 'review' WHERE waiting IN ('tests', 'merge')"
    drop constraint(:issues, :waiting_is_known)
    create constraint(:issues, :waiting_is_known, check: "waiting IN ('review', 'stuck')")
    alter table(:jobs), do: remove(:asks)
    execute "UPDATE jobs SET allows = array_remove(allows, 'review')"

    execute """
    UPDATE roles SET permissions = array_remove(permissions, 'review') WHERE kind = 'agent'
    """

    for key <- ~w(tests touch answer_hours),
        do: execute("UPDATE space_settings SET settings = settings - '#{key}'")
  end
end
