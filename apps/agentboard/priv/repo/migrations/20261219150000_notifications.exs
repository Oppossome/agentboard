defmodule Agentboard.Repo.Migrations.Notifications do
  use Ecto.Migration

  def up do
    # One pair of keys for the whole installation. Push services know the server by it.
    create table(:push_keys, primary_key: false) do
      add :id, :integer, primary_key: true, default: 1
      add :public, :binary, null: false
      add :private, :binary, null: false
    end

    create constraint(:push_keys, :only_one, check: "id = 1")

    # It ends with the session, so a browser in which someone logs out stays quiet.
    create table(:push_browsers, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :member_id, references(:members, type: :binary_id), null: false

      add :session_id, references(:sessions, type: :binary_id, on_delete: :delete_all),
        null: false

      add :endpoint, :text, null: false
      add :public, :binary, null: false
      add :secret, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:push_browsers, [:endpoint])
    create index(:push_browsers, [:member_id])
    create index(:push_browsers, [:session_id])

    create table(:notification_choices, primary_key: false) do
      add :member_id, references(:members, type: :binary_id), primary_key: true
      add :hold, :boolean, null: false
      add :meet, :boolean, null: false
      add :mention, :boolean, null: false
      add :rest, :boolean, null: false
      add :through, :boolean, null: false
      add :show, :boolean, null: false
      add :quiet_from, :time
      add :quiet_to, :time
      add :zone, :string, null: false
    end

    create constraint(:notification_choices, :quiet_has_two_ends,
             check: "(quiet_from IS NULL) = (quiet_to IS NULL) AND quiet_from <> quiet_to"
           )

    # What is in someone's inbox and was looked at already, so nothing is sent twice.
    create table(:notified, primary_key: false) do
      add :member_id, references(:members, type: :binary_id), primary_key: true
      add :key, :string, primary_key: true
    end
  end

  def down do
    for table <- ~w(notified notification_choices push_browsers push_keys)a,
        do: drop(table(table))

    execute "DELETE FROM oban_jobs WHERE queue = 'push'"
  end
end
