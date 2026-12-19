defmodule Agentboard.Repo.Migrations.EscalationAndMeetings do
  use Ecto.Migration

  @new "'advise', 'turn', 'listen'"
  @agent_kinds "'work', 'answer', 'review', 'tests', 'merge', 'plan'"

  def up do
    meetings()
    questions()
    runs()

    alter table(:issues) do
      # Who passed the review or the decision on to someone else, and follows it.
      add :passed_on_by_id, references(:members, type: :binary_id)
    end

    create index(:issues, [:passed_on_by_id], where: "passed_on_by_id IS NOT NULL")

    alter table(:chats) do
      # Whether agents may say something without being mentioned.
      add :speak_up, :boolean, null: false, default: false
    end

    # Whoever works can call a meeting.
    execute """
    UPDATE roles SET permissions = array_append(permissions, 'call_meetings')
    WHERE 'work' = ANY(permissions) OR key = 'lead'
    """

    execute """
    UPDATE jobs SET allows = array_append(allows, 'call_meetings') WHERE 'work' = ANY(allows)
    """

    execute """
    UPDATE jobs SET allows = array_append(allows, 'speak_up') WHERE 'post' = ANY(allows)
    """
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

  defp questions do
    alter table(:questions) do
      modify :issue_id, :binary_id, null: true, from: {:binary_id, null: false}
      add :meeting_id, references(:meetings, type: :binary_id)
      add :chat_id, references(:chats, type: :binary_id)
      add :message_number, :bigint
      # Whether the work on the issue waits for the answer.
      add :holds, :boolean, null: false, default: true
      # Which automation asked, in the name of whoever has the issue.
      add :automation, :string
      # The person who passed it on last, and follows it.
      add :given_by_id, references(:members, type: :binary_id)
      # Whoever asked or passed it on has seen the answer.
      add :seen_at, :utc_datetime_usec
    end

    create constraint(:questions, :about_one_thing,
             check: "num_nonnulls(issue_id, meeting_id, chat_id) = 1"
           )

    drop index(:questions, [:issue_id, :member_id], name: :questions_one_open)

    create unique_index(:questions, [:issue_id, :member_id],
             where: "state = 'open' AND holds",
             name: :questions_one_open
           )

    create index(:questions, [:meeting_id])
    create index(:questions, [:chat_id])
  end

  defp runs do
    alter table(:runs) do
      add :question_id, references(:questions, type: :binary_id)
      add :meeting_id, references(:meetings, type: :binary_id)
    end

    drop constraint(:runs, :kind_is_known)
    drop constraint(:runs, :about_one_thing)
    create constraint(:runs, :kind_is_known, check: "kind IN (#{@agent_kinds}, #{@new})")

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

    # Others wait for an answer or a turn, so an agent gives those also while it works.
    drop index(:runs, [:member_id], name: :runs_one_at_a_time)

    create unique_index(:runs, [:member_id],
             where: "state = 'running' AND kind NOT IN ('answer', #{@new})",
             name: :runs_one_at_a_time
           )

    create unique_index(:runs, [:question_id],
             where: "state = 'running'",
             name: :runs_one_advice
           )

    create unique_index(:runs, [:meeting_id], where: "state = 'running'", name: :runs_one_turn)
  end

  def down do
    for table <- ~w(run_steps run_costs),
        do:
          execute(
            "DELETE FROM #{table} WHERE run_id IN (SELECT id FROM runs WHERE kind IN (#{@new}))"
          )

    execute "DELETE FROM runs WHERE kind IN (#{@new})"
    drop constraint(:runs, :kind_is_known)
    drop constraint(:runs, :about_one_thing)
    drop index(:runs, [:member_id], name: :runs_one_at_a_time)

    alter table(:runs) do
      remove :question_id
      remove :meeting_id
    end

    create constraint(:runs, :kind_is_known, check: "kind IN (#{@agent_kinds})")

    create constraint(:runs, :about_one_thing,
             check: """
             CASE WHEN kind = 'plan' THEN claim_id IS NULL AND chat_id IS NULL AND issue_id IS NOT NULL
               ELSE (claim_id IS NULL) <> (chat_id IS NULL) END
             """
           )

    create unique_index(:runs, [:member_id],
             where: "state = 'running' AND kind <> 'answer'",
             name: :runs_one_at_a_time
           )

    execute "DELETE FROM questions WHERE issue_id IS NULL OR NOT holds OR automation IS NOT NULL"
    drop constraint(:questions, :about_one_thing)
    drop index(:questions, [:issue_id, :member_id], name: :questions_one_open)

    alter table(:questions) do
      for column <- ~w(meeting_id chat_id message_number holds automation given_by_id seen_at)a,
          do: remove(column)

      modify :issue_id, :binary_id, null: false, from: {:binary_id, null: true}
    end

    create unique_index(:questions, [:issue_id, :member_id],
             where: "state = 'open'",
             name: :questions_one_open
           )

    drop table(:meeting_seats)
    drop table(:meetings)

    alter table(:issues), do: remove(:passed_on_by_id)
    alter table(:chats), do: remove(:speak_up)

    execute "UPDATE roles SET permissions = array_remove(permissions, 'call_meetings')"

    execute """
    UPDATE jobs SET allows = array_remove(array_remove(allows, 'call_meetings'), 'speak_up')
    """
  end
end
