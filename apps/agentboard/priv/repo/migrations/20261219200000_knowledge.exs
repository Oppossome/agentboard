defmodule Agentboard.Repo.Migrations.Knowledge do
  use Ecto.Migration

  @never ~w(manage_members manage_roles change_workflow change_settings skip_review)

  def up do
    # Compares meanings, and finds words that are written a little differently.
    execute "CREATE EXTENSION IF NOT EXISTS vector"
    execute "CREATE EXTENSION IF NOT EXISTS pg_trgm"

    # The whole path, such as Engineering/Testing. So renaming one changes those inside too.
    create table(:folders, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :path, :text, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:folders, [:space_id, "lower(path)"], name: :folders_path_index)

    create table(:entries, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :folder_id, references(:folders, type: :binary_id, on_delete: :nilify_all)
      add :title, :text, null: false
      add :text, :text, null: false
      add :state, :string, null: false
      add :edits, :integer, null: false, default: 1
      add :by_id, references(:members, type: :binary_id), null: false
      add :decided_by_id, references(:members, type: :binary_id)
      add :issue_id, references(:issues, type: :binary_id)
      add :meeting_id, references(:meetings, type: :binary_id)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:entries, [:space_id, :state])
    create index(:entries, [:folder_id])
    create index(:entries, [:issue_id])
    create index(:entries, [:meeting_id])

    create constraint(:entries, :known_state,
             check: "state IN ('proposed', 'accepted', 'rejected', 'outdated')"
           )

    create table(:entry_uses, primary_key: false) do
      add :entry_id, references(:entries, type: :binary_id), primary_key: true

      add :run_id, references(:runs, type: :binary_id, on_delete: :delete_all), primary_key: true
    end

    create index(:entry_uses, [:run_id])

    # What agents looked for and didn't find.
    create table(:gaps, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id), null: false
      add :question, :text, null: false
      add :times, :integer, null: false, default: 1
      timestamps(type: :utc_datetime_usec)
    end

    create index(:gaps, [:space_id])

    # Made from the records, so it can always be thrown away and made again. Vectors of
    # different models can't be compared.
    create table(:meanings, primary_key: false) do
      add :record_id, :binary_id, primary_key: true
      add :position, :integer, primary_key: true
      add :model, :text, null: false
      add :vector, :"vector(384)", null: false
    end

    # How another program asks the one that has the model. A row is gone once it's read.
    create table(:meaning_questions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :text, :text, null: false
      add :vector, :text
      add :inserted_at, :utc_datetime_usec, null: false
    end

    execute """
    UPDATE roles SET permissions = permissions || 'keep_knowledge'::varchar
    WHERE key IN ('lead', 'maintainer')
    """

    never(["keep_knowledge" | @never])
  end

  def down do
    never(@never)
    execute "UPDATE roles SET permissions = array_remove(permissions, 'keep_knowledge')"

    for table <- ~w(meaning_questions meanings gaps entry_uses entries folders)a,
        do: drop(table(table))

    execute "DROP EXTENSION pg_trgm"
    execute "DROP EXTENSION vector"
  end

  defp never(permissions) do
    drop constraint(:roles, :agents_never_get_these)

    create constraint(:roles, :agents_never_get_these,
             check: """
             kind = 'person' OR (kind = 'agent' AND NOT permissions::text[] &&
               '{#{Enum.join(permissions, ",")}}'::text[])
             """
           )
  end
end
