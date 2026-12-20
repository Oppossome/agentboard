defmodule Agentboard.Repo.Migrations.AllTables do
  @moduledoc """
  Everything up to the first release, in one migration. It has the number of the newest one
  that it replaced, so a database that had all of those counts it as done.

  Changes from here on are migrations of their own.
  """
  use Ecto.Migration

  def up do
    # Compares meanings, and finds words that are written a little differently.
    execute "CREATE EXTENSION IF NOT EXISTS vector"
    execute "CREATE EXTENSION IF NOT EXISTS pg_trgm"
    Oban.Migrations.up(version: 14)

    members()
    jobs()
    spaces()
    events()
    chats()
    issues()
    meetings()
    questions()
    runs()
    results()
    plans()
    handovers()
    knowledge()
    meanings()
    artifacts()
    notifications()
  end

  # It would delete everything, and `mix ecto.rollback` sounds harmless.
  def down, do: raise("This is the first migration. To start again, use: mix ecto.reset")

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
      # What an agent runs on, and how much it may spend in a day. All money is in
      # millionths of a dollar.
      add :model, :string
      add :budget, :bigint, null: false, default: 5_000_000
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

    create constraint(:members, :only_agents_have_a_model,
             check: "kind = 'agent' OR model IS NULL"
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

  # What each kind of agent may do, in every space.
  defp jobs do
    create table(:jobs, primary_key: false) do
      add :name, :string, primary_key: true
      add :about, :string, null: false, default: ""
      add :allows, {:array, :string}, null: false
      # Those of `allows` where an agent asks a person first.
      add :asks, {:array, :string}, null: false, default: []
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:jobs, ["lower(name)"], name: :jobs_name)
    flush()

    everything =
      ~w(work post arrange_chats take_back files commands call_meetings speak_up delegate)

    checks = ~w(post arrange_chats take_back commands)
    now = DateTime.utc_now()

    jobs =
      for {{name, about, allows}, i} <-
            Enum.with_index([
              {"Engineer", "Builds what's planned", everything},
              {"Planner", "Turns goals into plans", everything -- ~w(files commands)},
              {"Designer", "Keeps things clear and easy to use", everything},
              {"Reviewer", "Checks finished work", checks ++ ~w(review speak_up)},
              {"Operations watch", "Notices when something breaks", checks ++ ~w(speak_up)}
            ]),
          do: %{
            name: name,
            about: about,
            allows: allows,
            # Pages show them in this order.
            inserted_at: DateTime.add(now, i, :microsecond),
            updated_at: now
          }

    repo().insert_all("jobs", jobs)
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

    # Agents never get these, whatever the code says.
    create constraint(:roles, :agents_never_get_these,
             check: """
             kind = 'person' OR (kind = 'agent' AND NOT permissions::text[] &&
               '{manage_artifacts,manage_members,manage_roles,change_workflow,change_settings,skip_review,keep_knowledge}'::text[])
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

    # A reply names the top message it answers in `reply_to`. Threads are read
    # from here: the replies to one top message, and how many each message has.
    create index(:events, ["(body->>'chat')", "(body->>'reply_to')", :number],
             where: "kind = 'message.posted' AND body->>'reply_to' IS NOT NULL",
             name: :events_replies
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
      # Whether agents may say something without being mentioned.
      add :speak_up, :boolean, null: false, default: false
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

    create table(:issues, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :number, :integer, null: false
      add :title, :string, null: false, size: 500
      add :text, :text, null: false, default: ""
      add :kind, :string, null: false
      # 1 is the most urgent, so a list can be sorted by it.
      add :priority, :smallint, null: false, default: 3
      # What has to be true at the end: {"text": …, "done": …}.
      add :checklist, {:array, :map}, null: false, default: []
      # Goes up with each change of the words, so that two people don't undo each other.
      add :edits, :integer, null: false, default: 0
      add :by_id, references(:members, type: :binary_id), null: false
      add :epic_id, references(:epics, type: :binary_id)
      add :parent_id, references(:issues, type: :binary_id)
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
      # Who passed the review or the decision on to someone else, and follows it.
      add :passed_on_by_id, references(:members, type: :binary_id)
      # Who gets it as soon as it doesn't wait for another issue any more.
      add :for_id, references(:members, type: :binary_id)
      add :chat_id, references(:chats, type: :binary_id)
      add :message_number, :bigint
      add :finished_at, :utc_datetime_usec
      # Why nobody will do it. It's finished then, but wasn't done.
      add :dropped, :text
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:issues, [:space_id, :number])

    create unique_index(:issues, [:space_id, :message_number],
             where: "message_number IS NOT NULL"
           )

    create index(:issues, [:epic_id])
    create index(:issues, [:parent_id])
    create index(:issues, [:reviewer_id], where: "waiting IS NOT NULL", name: :issues_waiting)
    create index(:issues, [:passed_on_by_id], where: "passed_on_by_id IS NOT NULL")

    # A merge and a test run are done by the program, and nobody is asked then.
    create constraint(:issues, :waiting_is_known,
             check: "waiting IN ('tests', 'review', 'stuck', 'merge')"
           )

    create constraint(:issues, :kind_is_known,
             check: "kind IN ('feature', 'chore', 'data', 'security')"
           )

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

    # Who has an issue, and everyone who had it.
    create table(:claims, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id), null: false
      # Who gave it. The same as the holder if they took it.
      add :by_id, references(:members, type: :binary_id)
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

    # What an agent handed in: one exact commit, and how it differs from the project.
    create table(:changes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id), null: false
      add :version, :integer, null: false
      add :commit, :string, null: false
      add :branch, :string, null: false
      add :files, {:array, :map}, null: false
      # All that changed. `files` only has the first of them.
      add :paths, {:array, :text}, null: false, default: []
      # The commit on the main branch that has it.
      add :merged, :string
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:changes, [:issue_id])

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

  defp meetings do
    create table(:meetings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      # What it's about, if that is an issue, and who had it then.
      add :issue_id, references(:issues, type: :binary_id)
      add :claim_id, references(:claims, type: :binary_id)
      # The thread that it came from.
      add :chat_id, references(:chats, type: :binary_id)
      add :message_number, :bigint
      # Empty if an automation called it. Then `automation` says which one.
      add :by_id, references(:members, type: :binary_id)
      add :automation, :string
      add :title, :text, null: false
      add :why, :text, null: false, default: ""
      # The agenda: {"text": …, "result": …, "by": …}. One without a result is open.
      add :items, {:array, :map}, null: false
      add :state, :string, null: false, default: "open"
      # Whose turn it is, the number of that turn, and how many there can be.
      add :turn_id, references(:members, type: :binary_id)
      add :turn, :integer, null: false, default: 0
      add :said, :integer, null: false, default: 0
      add :most, :integer, null: false
      # A result for the first open item, and the agents that want it.
      add :proposal, :text
      add :agreed, {:array, :binary_id}, null: false, default: []
      add :ended_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:meetings, :state_is_known, check: "state IN ('open', 'ended')")
    create constraint(:meetings, :ended_or_not, check: "(state = 'open') = (ended_at IS NULL)")

    create constraint(:meetings, :someone_called_it,
             check: "by_id IS NOT NULL OR automation IS NOT NULL"
           )

    create constraint(:meetings, :has_an_agenda, check: "cardinality(items) > 0")

    # While there is one, the work on the issue waits, so a second one has to wait too.
    create unique_index(:meetings, [:issue_id], where: "state = 'open'", name: :meetings_one_open)

    create index(:meetings, [:issue_id])
    create index(:meetings, [:space_id])
    create index(:meetings, [:chat_id])
    create index(:meetings, [:turn_id], where: "state = 'open'", name: :meetings_turns)

    create table(:meeting_seats, primary_key: false) do
      add :meeting_id, references(:meetings, type: :binary_id), primary_key: true
      add :member_id, references(:members, type: :binary_id), primary_key: true
      # The order in which agents speak.
      add :position, :integer, null: false
      # An agent always comes. A person joins, or only wants to read what came of it.
      add :answer, :string, null: false
      add :seen_at, :utc_datetime_usec
    end

    create index(:meeting_seats, [:member_id])

    create constraint(:meeting_seats, :answer_is_known,
             check: "answer IN ('invited', 'joined', 'minutes')"
           )
  end

  # What an agent needs someone for while it works, and what they said.
  defp questions do
    create table(:questions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :issue_id, references(:issues, type: :binary_id)
      add :meeting_id, references(:meetings, type: :binary_id)
      add :chat_id, references(:chats, type: :binary_id)
      add :message_number, :bigint
      # Empty for the question whether to take it at all.
      add :claim_id, references(:claims, type: :binary_id)
      add :member_id, references(:members, type: :binary_id), null: false
      add :to_id, references(:members, type: :binary_id), null: false
      # The person who passed it on last, and follows it.
      add :given_by_id, references(:members, type: :binary_id)
      # Which automation asked, in the name of whoever has the issue.
      add :automation, :string
      add :kind, :string, null: false
      add :text, :text, null: false
      add :why, :text, null: false, default: ""
      # The first is the one that the agent recommends.
      add :options, {:array, :text}, null: false
      add :words, {:array, :text}, null: false, default: []
      # Whether the work on the issue waits for the answer.
      add :holds, :boolean, null: false, default: true
      # When the first option counts without an answer.
      add :due, :utc_datetime_usec
      add :state, :string, null: false, default: "open"
      add :answer, :text
      add :allowed, :boolean
      # Empty if nobody answered in time.
      add :answered_by_id, references(:members, type: :binary_id)
      add :answered_at, :utc_datetime_usec
      # Whoever asked or passed it on has seen the answer.
      add :seen_at, :utc_datetime_usec
      # A command that was allowed once has run.
      add :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create constraint(:questions, :about_one_thing,
             check: "num_nonnulls(issue_id, meeting_id, chat_id) = 1"
           )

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
             where: "state = 'open' AND holds",
             name: :questions_one_open
           )

    create index(:questions, [:issue_id])
    create index(:questions, [:meeting_id])
    create index(:questions, [:chat_id])
    create index(:questions, [:to_id], where: "state = 'open'", name: :questions_waiting)
  end

  defp runs do
    # The programs that let agents work, and when each was last heard of.
    create table(:runners, primary_key: false) do
      add :name, :string, primary_key: true
      add :projects, {:array, :string}, null: false
      add :sandbox, :boolean, null: false
      add :seen_at, :utc_datetime_usec, null: false
    end

    # One stretch of work by an agent: on an issue it has, to answer a message or a question,
    # or for a turn in a meeting. Tests and merges are runs too, without a member.
    create table(:runs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kind, :string, null: false, default: "work"
      add :member_id, references(:members, type: :binary_id)
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :issue_id, references(:issues, type: :binary_id)
      add :claim_id, references(:claims, type: :binary_id)
      # Where the issue was when it started, for a review.
      add :turn, :integer
      add :chat_id, references(:chats, type: :binary_id)
      add :message_number, :bigint
      add :question_id, references(:questions, type: :binary_id)
      add :meeting_id, references(:meetings, type: :binary_id)
      add :model, :string
      add :runner, :string, null: false
      add :state, :string, null: false
      add :reason, :text
      add :ended_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create constraint(:runs, :state_is_known,
             check: "state IN ('running', 'finished', 'stopped', 'paused', 'failed', 'lost')"
           )

    create constraint(:runs, :ended_or_not, check: "(state = 'running') = (ended_at IS NULL)")

    create constraint(:runs, :kind_is_known,
             check: """
             kind IN ('work', 'answer', 'review', 'tests', 'merge', 'plan', 'advise', 'turn', 'listen')
             """
           )

    create constraint(:runs, :only_agents_think,
             check: """
             (kind IN ('tests', 'merge')) = (member_id IS NULL) AND
               (member_id IS NULL) = (model IS NULL)
             """
           )

    # `advise` and `turn` also name the issue, if there is one.
    create constraint(:runs, :about_one_thing,
             check: """
             CASE kind
               WHEN 'plan' THEN num_nonnulls(claim_id, chat_id, question_id, meeting_id) = 0 AND issue_id IS NOT NULL
               WHEN 'advise' THEN num_nonnulls(claim_id, chat_id, meeting_id) = 0 AND question_id IS NOT NULL
               WHEN 'turn' THEN num_nonnulls(claim_id, chat_id, question_id) = 0 AND meeting_id IS NOT NULL
               WHEN 'listen' THEN num_nonnulls(claim_id, issue_id, question_id, meeting_id) = 0 AND chat_id IS NOT NULL
               ELSE num_nonnulls(claim_id, chat_id) = 1 AND num_nonnulls(question_id, meeting_id) = 0
             END
             """
           )

    # However many runners there are, an agent works on one thing at a time, and answers
    # each message once. Others wait for an answer or a turn, so it gives those also while it
    # works.
    create unique_index(:runs, [:member_id],
             where: "state = 'running' AND kind NOT IN ('answer', 'advise', 'turn', 'listen')",
             name: :runs_one_at_a_time
           )

    create unique_index(:runs, [:member_id, :chat_id, :message_number], name: :runs_one_answer)

    create unique_index(:runs, [:question_id],
             where: "state = 'running'",
             name: :runs_one_advice
           )

    create unique_index(:runs, [:meeting_id], where: "state = 'running'", name: :runs_one_turn)

    # An issue is tested or merged by one of them, and a project only gets one merge at a time.
    create unique_index(:runs, [:issue_id],
             where: "state = 'running' AND member_id IS NULL",
             name: :runs_one_task
           )

    create unique_index(:runs, [:space_id],
             where: "state = 'running' AND kind = 'merge'",
             name: :runs_one_merge
           )

    create index(:runs, [:member_id, :inserted_at])
    create index(:runs, [:issue_id])

    create table(:run_steps) do
      add :run_id, references(:runs, type: :binary_id), null: false
      add :kind, :string, null: false
      add :text, :text, null: false
      add :details, :text
      add :at, :utc_datetime_usec, null: false
    end

    create index(:run_steps, [:run_id, :id])

    # Each request to a model. `highest` is what it could cost, and counts until the real
    # cost is known.
    create table(:run_costs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :run_id, references(:runs, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id), null: false
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :highest, :bigint, null: false
      add :cost, :bigint
      add :at, :utc_datetime_usec, null: false
    end

    create index(:run_costs, [:member_id, :at])
    create index(:run_costs, [:space_id, :at])
  end

  # What came of each check of an issue.
  defp results do
    create table(:results, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :claim_id, references(:claims, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id)
      add :how, :string, null: false, default: "review"
      add :stage, :string, null: false
      add :stage_name, :string, null: false
      add :version, :integer, null: false
      # What was checked, if it was files.
      add :commit, :string
      add :passed, :boolean, null: false
      add :problems, {:array, :text}, null: false, default: []
      # What an agent said about work that passed.
      add :summary, :text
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

    create constraint(:results, :how_is_known, check: "how IN ('review', 'tests', 'merge')")

    create constraint(:results, :only_a_review_is_by_someone,
             check: "(how = 'review') = (member_id IS NOT NULL)"
           )
  end

  # Issues that an agent proposes: the parts of one, or what came out of a chat.
  defp plans do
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
  end

  # Parts of its work that an agent gave to others.
  defp handovers do
    create table(:handovers, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :space_id, references(:spaces, type: :binary_id), null: false
      # The part that was handed over, and the issue that it's a part of.
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :parent_id, references(:issues, type: :binary_id), null: false
      add :from_id, references(:members, type: :binary_id), null: false
      add :to_id, references(:members, type: :binary_id), null: false
      # What the work on it may cost, in millionths of a dollar.
      add :budget, :bigint, null: false
      add :ended_at, :utc_datetime_usec
      # How it ended, or empty while it goes on.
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

    create index(:handovers, [:issue_id])
    create index(:handovers, [:parent_id])
    create index(:handovers, [:from_id])
    create index(:handovers, [:to_id])
  end

  defp knowledge do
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
  end

  # Made from the records, so it can always be thrown away and made again. Vectors of
  # different models can't be compared.
  defp meanings do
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
  end

  defp artifacts do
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
  end

  defp notifications do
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
end
