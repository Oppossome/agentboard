defmodule Agentboard.Repo.Migrations.MembersSpacesAndEvents do
  use Ecto.Migration

  def change do
    create table(:members, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kind, :string, null: false
      add :name, :string, null: false
      add :job, :string, null: false, default: ""
      add :owner, :boolean, null: false, default: false
      add :password_hash, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:members, [:name])
    create unique_index(:members, [:owner], where: "owner", name: :members_one_owner)
    create constraint(:members, :kind_is_known, check: "kind IN ('person', 'agent')")

    create constraint(:members, :agents_have_no_password,
             check: "kind = 'person' OR (password_hash IS NULL AND NOT owner)"
           )

    create table(:sessions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :member_id, references(:members, type: :binary_id), null: false
      add :token_hash, :binary, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:sessions, [:token_hash])
    create index(:sessions, [:member_id])

    create table(:account_links, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :member_id, references(:members, type: :binary_id), null: false
      add :token_hash, :binary, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:account_links, [:token_hash])
    create index(:account_links, [:member_id])

    create table(:throttles, primary_key: false) do
      add :key, :binary, primary_key: true
      add :tries, :integer, null: false
      add :tried_at, :utc_datetime_usec, null: false
      add :blocked_until, :utc_datetime_usec
    end

    create table(:spaces, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :string, null: false
      add :purpose, :string, null: false, default: ""
      add :access, :string, null: false
      add :lead_id, references(:members, type: :binary_id), null: false
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:spaces, :access_is_known,
             check: "access IN ('open', 'by_request', 'private')"
           )

    create table(:space_members, primary_key: false) do
      add :space_id, references(:spaces, type: :binary_id), primary_key: true
      add :member_id, references(:members, type: :binary_id), primary_key: true
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:space_members, [:member_id])

    create table(:join_requests, primary_key: false) do
      add :space_id, references(:spaces, type: :binary_id), primary_key: true
      add :member_id, references(:members, type: :binary_id), primary_key: true
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create table(:space_settings, primary_key: false) do
      add :space_id, references(:spaces, type: :binary_id), primary_key: true
      add :version, :integer, primary_key: true
      add :settings, :map, null: false
      add :by_id, references(:members, type: :binary_id), null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    # One log for each space, and one without a space for the organisation. The row
    # holds the last number and stays locked until the transaction that uses it ends.
    create table(:event_logs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id)
      add :last_number, :bigint, null: false, default: 0
    end

    create unique_index(:event_logs, [:space_id], nulls_distinct: false)
    execute "INSERT INTO event_logs (id) VALUES (gen_random_uuid())", "SELECT 1"

    create table(:events, primary_key: false) do
      add :log_id, references(:event_logs, type: :binary_id), primary_key: true
      add :number, :bigint, primary_key: true
      add :space_id, references(:spaces, type: :binary_id)
      add :actor_id, references(:members, type: :binary_id)
      add :kind, :string, null: false
      add :body, :map, null: false, default: %{}
      add :at, :utc_datetime_usec, null: false
    end

    create index(:events, [:space_id, :number])

    execute """
            CREATE FUNCTION events_stay() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              RAISE EXCEPTION 'events are never changed or removed';
            END $$
            """,
            "DROP FUNCTION events_stay()"

    execute """
            CREATE TRIGGER events_stay BEFORE UPDATE OR DELETE OR TRUNCATE ON events
            FOR EACH STATEMENT EXECUTE FUNCTION events_stay()
            """,
            "DROP TRIGGER events_stay ON events"
  end
end
