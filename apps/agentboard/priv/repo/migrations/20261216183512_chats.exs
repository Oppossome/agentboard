defmodule Agentboard.Repo.Migrations.Chats do
  use Ecto.Migration

  def change do
    create table(:chats, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :name, :string, null: false
      add :purpose, :string, null: false, default: ""
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:chats, [:space_id, :name])

    # Spaces that were started before there were chats.
    execute """
            INSERT INTO chats (id, space_id, name, purpose, inserted_at, updated_at)
            SELECT gen_random_uuid(), id, 'General', 'News and questions for the whole space',
                   now() AT TIME ZONE 'utc', now() AT TIME ZONE 'utc'
            FROM spaces
            """,
            "SELECT 1"

    # A message is an event. The browser picks its id, so one that is sent twice is there once.
    create unique_index(:events, [:log_id, :actor_id, "(body->>'id')"],
             where: "kind = 'message.posted'",
             name: :events_message_once
           )

    create index(:events, ["(body->>'chat')", :number],
             where: "kind = 'message.posted'",
             name: :events_messages_of_chat
           )
  end
end
