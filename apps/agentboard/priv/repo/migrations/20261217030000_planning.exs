defmodule Agentboard.Repo.Migrations.Planning do
  use Ecto.Migration

  def up do
    create table(:epics, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :name, :string, null: false, size: 500
      # What will be true when it's finished.
      add :goal, :text, null: false, default: ""
      add :lead_id, references(:members, type: :binary_id), null: false
      add :finished_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:epics, [:space_id])

    alter table(:issues) do
      # 1 is the most urgent, so a list can be sorted by it.
      add :priority, :smallint, null: false, default: 3
      # What has to be true at the end: {"text": …, "done": …}.
      add :checklist, {:array, :map}, null: false, default: []
      # Goes up with each change of the words, so that two people don't undo each other.
      add :edits, :integer, null: false, default: 0
      add :epic_id, references(:epics, type: :binary_id)
      add :parent_id, references(:issues, type: :binary_id)
      # Who gets it as soon as it doesn't wait for another issue any more.
      add :for_id, references(:members, type: :binary_id)
      # Why nobody will do it. It's finished then, but wasn't done.
      add :dropped, :text
    end

    create index(:issues, [:epic_id])
    create index(:issues, [:parent_id])
    create constraint(:issues, :priority_is_known, check: "priority BETWEEN 1 AND 4")
    create constraint(:issues, :not_its_own_part, check: "parent_id <> id")

    create constraint(:issues, :dropped_is_finished,
             check: "dropped IS NULL OR finished_at IS NOT NULL"
           )

    create table(:issue_after, primary_key: false) do
      add :issue_id, references(:issues, type: :binary_id), primary_key: true
      add :after_id, references(:issues, type: :binary_id), primary_key: true
    end

    create index(:issue_after, [:after_id])
    create constraint(:issue_after, :not_after_itself, check: "issue_id <> after_id")

    # Issues that an agent proposes: the parts of one, or what came out of a chat.
    create table(:plans, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :issue_id, references(:issues, type: :binary_id)
      add :chat_id, references(:chats, type: :binary_id)
      # The answer in the chat that it belongs to. A message has the id of its run.
      add :run_id, references(:runs, type: :binary_id)
      # If the agent has the issue itself. Empty if someone asked it for a plan.
      add :claim_id, references(:claims, type: :binary_id)
      add :member_id, references(:members, type: :binary_id), null: false
      add :to_id, references(:members, type: :binary_id), null: false
      add :state, :string, null: false
      add :version, :integer, null: false, default: 1
      add :why, :text, null: false, default: ""
      add :parts, {:array, :map}, null: false, default: []
      # What has to change in it, or why not.
      add :reason, :text
      add :answered_by_id, references(:members, type: :binary_id)
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:plans, :state_is_known,
             check: "state IN ('asked', 'open', 'approved', 'declined', 'withdrawn')"
           )

    create constraint(:plans, :about_one_thing, check: "(issue_id IS NULL) <> (chat_id IS NULL)")

    # Time never turns a plan into issues, and neither does an agent.
    create constraint(:plans, :someone_approved_it,
             check: "state <> 'approved' OR answered_by_id IS NOT NULL"
           )

    create unique_index(:plans, [:issue_id],
             where: "state IN ('asked', 'open')",
             name: :plans_one_at_a_time
           )

    create index(:plans, [:chat_id])
    create index(:plans, [:to_id], where: "state = 'open'", name: :plans_waiting)

    drop constraint(:runs, :kind_is_known)
    drop constraint(:runs, :about_one_thing)

    create constraint(:runs, :kind_is_known,
             check: "kind IN ('work', 'answer', 'review', 'tests', 'merge', 'plan')"
           )

    create constraint(:runs, :about_one_thing,
             check: """
             CASE WHEN kind = 'plan' THEN claim_id IS NULL AND chat_id IS NULL AND issue_id IS NOT NULL
               ELSE (claim_id IS NULL) <> (chat_id IS NULL) END
             """
           )

    # A plan is work too, so it counts as the one thing an agent does.
    drop index(:runs, [:member_id], name: :runs_one_at_a_time)

    create unique_index(:runs, [:member_id],
             where: "state = 'running' AND kind <> 'answer'",
             name: :runs_one_at_a_time
           )
  end

  def down do
    drop table(:plans)
    drop table(:issue_after)

    for table <- ~w(run_steps run_costs),
        do:
          execute(
            "DELETE FROM #{table} WHERE run_id IN (SELECT id FROM runs WHERE kind = 'plan')"
          )

    execute "DELETE FROM runs WHERE kind = 'plan'"
    drop constraint(:runs, :kind_is_known)
    drop constraint(:runs, :about_one_thing)

    create constraint(:runs, :kind_is_known,
             check: "kind IN ('work', 'answer', 'review', 'tests', 'merge')"
           )

    create constraint(:runs, :about_one_thing, check: "(claim_id IS NULL) <> (chat_id IS NULL)")
    drop index(:runs, [:member_id], name: :runs_one_at_a_time)

    create unique_index(:runs, [:member_id],
             where: "state = 'running' AND claim_id IS NOT NULL",
             name: :runs_one_at_a_time
           )

    alter table(:issues) do
      for column <- ~w(priority checklist edits epic_id parent_id for_id dropped)a,
          do: remove(column)
    end

    drop table(:epics)
  end
end
