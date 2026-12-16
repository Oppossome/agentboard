defmodule Agentboard.Repo.Migrations.FirstTables do
  use Ecto.Migration

  def up do
    Oban.Migrations.up(version: 14)

    members()
    spaces()
    events()
    chats()
    issues()
  end

  def down do
    for table <- ~w(event_links notices results claims issues organisation_settings
                    mentions chat_reads chats events event_logs space_settings join_requests
                    space_members roles spaces throttles account_links sessions members)a,
        do: drop(table(table))

    execute "DROP FUNCTION events_stay()"
    Oban.Migrations.down(version: 1)
  end

  defp members do
    create table(:members, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kind, :string, null: false
      add :name, :string, null: false
      add :job, :string, null: false, default: ""
      add :owner, :boolean, null: false, default: false
      add :password_hash, :string
      # What the owner allows one person in the whole organisation.
      add :permissions, {:array, :string}, null: false, default: []
      # The member stays, because events and messages name them.
      add :closed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:members, [:name])
    create unique_index(:members, [:owner], where: "owner", name: :members_one_owner)
    create constraint(:members, :kind_is_known, check: "kind IN ('person', 'agent')")

    create constraint(:members, :agents_have_no_password,
             check: "kind = 'person' OR (password_hash IS NULL AND NOT owner)"
           )

    create constraint(:members, :agents_have_no_permissions,
             check: "kind = 'person' OR permissions = '{}'"
           )

    create constraint(:members, :closed_means_locked,
             check: "closed_at IS NULL OR (password_hash IS NULL AND NOT owner)"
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

    # What the owner requires in every space, as versions.
    create table(:organisation_settings, primary_key: false) do
      add :version, :integer, primary_key: true
      add :needs_person, {:array, :string}, null: false
      add :by_id, references(:members, type: :binary_id), null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  defp spaces do
    create table(:spaces, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :string, null: false
      add :purpose, :string, null: false, default: ""
      # What its issues are called, such as AB-12.
      add :prefix, :string, null: false
      add :access, :string, null: false
      add :lead_id, references(:members, type: :binary_id), null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:spaces, [:prefix])
    create constraint(:spaces, :prefix_is_short, check: "prefix ~ '^[A-Z]{2,5}$'")

    create constraint(:spaces, :access_is_known,
             check: "access IN ('open', 'by_request', 'private')"
           )

    create table(:roles, primary_key: false) do
      add :space_id, references(:spaces, type: :binary_id), primary_key: true
      add :key, :string, primary_key: true
      add :name, :string, null: false
      add :kind, :string, null: false, default: "person"
      add :permissions, {:array, :string}, null: false
      add :inserted_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create unique_index(:roles, [:space_id, "lower(name)"], name: :roles_name_index)

    # Agents never change access, the workflow or the rules, whatever the code says.
    create constraint(:roles, :agents_never_get_these,
             check: """
             kind = 'person' OR (kind = 'agent' AND NOT permissions::text[] &&
               '{manage_members,manage_roles,change_workflow,change_settings,skip_review}'::text[])
             """
           )

    create table(:space_members, primary_key: false) do
      add :space_id, references(:spaces, type: :binary_id), primary_key: true
      add :member_id, references(:members, type: :binary_id), primary_key: true
      add :role, :string, null: false
      # The last number in the log when someone came in. What was said before isn't new to them.
      add :from_number, :bigint, null: false, default: 0
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:space_members, [:member_id])

    # Who leads a space is in `spaces.lead_id` and nowhere else, so they never disagree.
    create constraint(:space_members, :lead_is_in_the_space, check: "role <> 'lead'")

    # So nobody has a role of another space, or one that was deleted.
    execute """
    ALTER TABLE space_members ADD CONSTRAINT space_members_role_fkey
    FOREIGN KEY (space_id, role) REFERENCES roles (space_id, key)
    """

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
  end

  defp events do
    # One log for each space, and one without a space for the organisation. The row
    # holds the last number and stays locked until the transaction that uses it ends.
    create table(:event_logs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id)
      add :last_number, :bigint, null: false, default: 0
    end

    create unique_index(:event_logs, [:space_id], nulls_distinct: false)
    execute "INSERT INTO event_logs (id) VALUES (gen_random_uuid())"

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

    # A message is an event. The browser picks its id, so one that is sent twice is there once.
    create unique_index(:events, [:log_id, :actor_id, "(body->>'id')"],
             where: "kind = 'message.posted'",
             name: :events_message_once
           )

    create index(:events, ["(body->>'chat')", :number],
             where: "kind = 'message.posted'",
             name: :events_messages_of_chat
           )

    # Which events are about a record. Its history is read from here.
    create table(:event_links, primary_key: false) do
      add :record_id, :binary_id, primary_key: true
      add :log_id, :binary_id, primary_key: true
      add :number, :bigint, primary_key: true
    end

    execute """
    ALTER TABLE event_links ADD FOREIGN KEY (log_id, number) REFERENCES events (log_id, number)
    """

    execute """
    CREATE FUNCTION events_stay() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      RAISE EXCEPTION 'events are never changed or removed';
    END $$
    """

    for table <- ~w(events event_links) do
      execute """
      CREATE TRIGGER events_stay BEFORE UPDATE OR DELETE OR TRUNCATE ON #{table}
      FOR EACH STATEMENT EXECUTE FUNCTION events_stay()
      """
    end
  end

  defp chats do
    create table(:chats, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :name, :string, null: false
      add :purpose, :string, null: false, default: ""
      add :archived_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:chats, [:space_id, "lower(name)"], name: :chats_name)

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

  defp issues do
    create table(:issues, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :number, :integer, null: false
      add :title, :string, null: false, size: 500
      add :text, :text, null: false, default: ""
      add :kind, :string, null: false
      add :by_id, references(:members, type: :binary_id), null: false
      # Where it is, and the version of the space's settings it came in with.
      add :stage, :string, null: false
      add :settings_version, :integer, null: false
      # Goes up with each move, so that an answer about an earlier one is refused.
      add :turn, :integer, null: false, default: 1
      # How many times finished work was handed in.
      add :version, :integer, null: false, default: 0
      # What it waits for, and the person who was asked.
      add :waiting, :string
      add :reviewer_id, references(:members, type: :binary_id)
      add :chat_id, references(:chats, type: :binary_id)
      add :message_number, :bigint
      add :finished_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:issues, [:space_id, :number])

    create unique_index(:issues, [:space_id, :message_number],
             where: "message_number IS NOT NULL"
           )

    create index(:issues, [:reviewer_id], where: "waiting IS NOT NULL", name: :issues_waiting)

    create constraint(:issues, :waiting_is_known, check: "waiting IN ('review', 'stuck')")

    create constraint(:issues, :kind_is_known,
             check: "kind IN ('feature', 'chore', 'data', 'security')"
           )

    # Who has an issue, and everyone who had it.
    create table(:claims, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id), null: false
      add :number, :integer, null: false
      # Empty while someone else checks the work.
      add :until, :utc_datetime_usec
      add :more_tries, :map, null: false, default: %{}
      add :ended_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:claims, [:issue_id, :number])
    # However it's asked, an issue has one holder.
    create unique_index(:claims, [:issue_id], where: "ended_at IS NULL", name: :claims_one_holder)
    create index(:claims, [:member_id])

    create table(:results, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :claim_id, references(:claims, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id), null: false
      add :stage, :string, null: false
      add :stage_name, :string, null: false
      add :version, :integer, null: false
      add :passed, :boolean, null: false
      add :problems, {:array, :text}, null: false, default: []
      # A review that someone skipped. It isn't a pass, so nothing counts it as one.
      add :skipped, :boolean, null: false, default: false
      add :reason, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:results, [:issue_id])

    create constraint(:results, :a_failure_says_why,
             check: "passed OR skipped OR cardinality(problems) > 0"
           )

    create constraint(:results, :a_skip_says_why,
             check: "skipped = (reason IS NOT NULL) AND NOT (passed AND skipped)"
           )

    # Something to tell one member.
    create table(:notices, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :member_id, references(:members, type: :binary_id), null: false
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :kind, :string, null: false
      add :body, :map, null: false, default: %{}
      add :seen_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:notices, [:member_id], where: "seen_at IS NULL", name: :notices_unseen)
  end
end
