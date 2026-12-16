defmodule Agentboard.Repo.Migrations.ChatsUnreadAndMentions do
  use Ecto.Migration

  def change do
    alter table(:chats) do
      add :archived_at, :utc_datetime_usec
    end

    drop unique_index(:chats, [:space_id, :name])
    create unique_index(:chats, [:space_id, "lower(name)"], name: :chats_name)

    # The last number in the log when someone came in. What was said before isn't new to them.
    alter table(:space_members) do
      add :from_number, :bigint, null: false, default: 0
    end

    execute """
            UPDATE space_members SET from_number = l.last_number
            FROM event_logs l WHERE l.space_id = space_members.space_id
            """,
            "SELECT 1"

    # How far someone has read.
    create table(:chat_reads, primary_key: false) do
      add :chat_id, references(:chats, type: :binary_id), primary_key: true
      add :member_id, references(:members, type: :binary_id), primary_key: true
      add :number, :bigint, null: false
    end

    create table(:mentions, primary_key: false) do
      add :member_id, references(:members, type: :binary_id), primary_key: true
      add :space_id, references(:spaces, type: :binary_id), primary_key: true
      add :number, :bigint, primary_key: true
      add :chat_id, references(:chats, type: :binary_id), null: false
      add :seen_at, :utc_datetime_usec
    end

    create index(:mentions, [:member_id], where: "seen_at IS NULL", name: :mentions_unseen)
  end
end
