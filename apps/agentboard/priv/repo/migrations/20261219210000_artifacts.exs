defmodule Agentboard.Repo.Migrations.Artifacts do
  use Ecto.Migration

  @never ~w(manage_members manage_roles change_workflow change_settings skip_review keep_knowledge)

  def up do
    create table(:artifacts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id), null: false
      add :title, :text, null: false
      add :about, :text, null: false, default: ""
      # The newest version.
      add :version, :integer, null: false
      add :issue_id, references(:issues, type: :binary_id)
      add :chat_id, references(:chats, type: :binary_id)
      add :message_number, :bigint
      add :removed_at, :utc_datetime_usec
      add :removed_by_id, references(:members, type: :binary_id)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:artifacts, [:space_id])
    create index(:artifacts, [:issue_id])
    create index(:artifacts, [:chat_id])

    # Files by what is in them, so one that didn't change isn't stored again. They are per
    # space: otherwise, whoever guesses a file could learn that another space has it.
    create table(:blobs, primary_key: false) do
      add :space_id, references(:spaces, type: :binary_id), primary_key: true
      add :hash, :binary, primary_key: true
      add :content, :binary, null: false
      add :size, :integer, null: false
    end

    create table(:artifact_versions, primary_key: false) do
      add :artifact_id, references(:artifacts, type: :binary_id), primary_key: true
      add :number, :integer, primary_key: true
      add :note, :text, null: false, default: ""
      add :size, :integer, null: false
      add :by_id, references(:members, type: :binary_id), null: false
      add :run_id, references(:runs, type: :binary_id, on_delete: :nilify_all)
      # The older version that it brought back.
      add :from, :integer
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create index(:artifact_versions, [:run_id])

    create table(:artifact_files, primary_key: false) do
      add :artifact_id,
          references(:artifact_versions,
            column: :artifact_id,
            type: :binary_id,
            with: [number: :number]
          ),
          primary_key: true

      add :number, :integer, primary_key: true
      add :path, :text, primary_key: true
      add :space_id, :binary_id, null: false
      add :hash, :binary, null: false
      add :size, :integer, null: false
    end

    execute """
    ALTER TABLE artifact_files ADD CONSTRAINT artifact_files_blob
    FOREIGN KEY (space_id, hash) REFERENCES blobs (space_id, hash)
    """

    create index(:artifact_files, [:space_id, :hash])

    execute """
    UPDATE roles SET permissions = permissions || 'manage_artifacts'::varchar
    WHERE key IN ('lead', 'maintainer')
    """

    never(["manage_artifacts" | @never])
  end

  def down do
    never(@never)
    execute "UPDATE roles SET permissions = array_remove(permissions, 'manage_artifacts')"

    for table <- ~w(artifact_files artifact_versions blobs artifacts)a,
        do: drop(table(table))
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
