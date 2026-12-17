defmodule Agentboard.Repo.Migrations.AgentsThatWork do
  use Ecto.Migration

  @everything ~w(work post arrange_chats take_back files commands)

  def up do
    # What each kind of agent may do, in every space.
    create table(:jobs, primary_key: false) do
      add :name, :string, primary_key: true
      add :about, :string, null: false, default: ""
      add :allows, {:array, :string}, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:jobs, ["lower(name)"], name: :jobs_name)
    flush()

    now = DateTime.utc_now()

    jobs =
      for {{name, about, without}, i} <-
            Enum.with_index([
              {"Engineer", "Builds what's planned", []},
              {"Planner", "Turns goals into plans", ~w(files commands)},
              {"Designer", "Keeps things clear and easy to use", []},
              {"Reviewer", "Checks finished work", ~w(work files)},
              {"Operations watch", "Notices when something breaks", ~w(work files)}
            ]),
          do: %{
            name: name,
            about: about,
            allows: @everything -- without,
            # Pages show them in this order.
            inserted_at: DateTime.add(now, i, :microsecond),
            updated_at: now
          }

    repo().insert_all("jobs", jobs)

    # Until now an agent's job was only a text. Those that aren't known become jobs.
    execute "UPDATE members SET job = 'Engineer' WHERE kind = 'agent' AND job = ''"

    execute """
    INSERT INTO jobs (name, about, allows, inserted_at, updated_at)
    SELECT DISTINCT ON (lower(job)) job, '', '{#{Enum.join(@everything, ",")}}'::varchar[],
      now() AT TIME ZONE 'utc', now() AT TIME ZONE 'utc'
    FROM members WHERE kind = 'agent' AND lower(job) NOT IN (SELECT lower(name) FROM jobs)
    """

    execute """
    UPDATE members m SET job = j.name
    FROM jobs j WHERE m.kind = 'agent' AND lower(j.name) = lower(m.job)
    """

    alter table(:members) do
      # What an agent runs on, and how much it may spend in a day. All money is in
      # millionths of a dollar.
      add :model, :string
      add :budget, :bigint, null: false, default: 5_000_000
    end

    create constraint(:members, :only_agents_have_a_model,
             check: "kind = 'agent' OR model IS NULL"
           )

    # The programs that let agents work, and when each was last heard of.
    create table(:runners, primary_key: false) do
      add :name, :string, primary_key: true
      add :projects, {:array, :string}, null: false
      add :sandbox, :boolean, null: false
      add :seen_at, :utc_datetime_usec, null: false
    end

    # One stretch of work by an agent: on an issue it has, or to answer a message.
    create table(:runs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :member_id, references(:members, type: :binary_id), null: false
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :issue_id, references(:issues, type: :binary_id)
      add :claim_id, references(:claims, type: :binary_id)
      add :chat_id, references(:chats, type: :binary_id)
      add :message_number, :bigint
      add :model, :string, null: false
      add :runner, :string, null: false
      add :state, :string, null: false
      add :reason, :text
      add :ended_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create constraint(:runs, :state_is_known,
             check: "state IN ('running', 'finished', 'stopped', 'paused', 'failed', 'lost')"
           )

    create constraint(:runs, :about_one_thing, check: "(claim_id IS NULL) <> (chat_id IS NULL)")
    create constraint(:runs, :ended_or_not, check: "(state = 'running') = (ended_at IS NULL)")

    # However many runners there are, an agent works on one thing at a time, and answers
    # each message once.
    create unique_index(:runs, [:member_id],
             where: "state = 'running' AND claim_id IS NOT NULL",
             name: :runs_one_at_a_time
           )

    create unique_index(:runs, [:member_id, :chat_id, :message_number], name: :runs_one_answer)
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

    # What an agent handed in: one exact commit, and how it differs from the project.
    create table(:changes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :issue_id, references(:issues, type: :binary_id), null: false
      add :member_id, references(:members, type: :binary_id), null: false
      add :version, :integer, null: false
      add :commit, :string, null: false
      add :branch, :string, null: false
      add :files, {:array, :map}, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:changes, [:issue_id])
  end

  def down do
    for table <- ~w(changes run_costs run_steps runs runners)a, do: drop(table(table))
    drop constraint(:members, :only_agents_have_a_model)

    alter table(:members) do
      remove :model
      remove :budget
    end

    for key <- ~w(files commands command_list money),
        do: execute("UPDATE space_settings SET settings = settings - '#{key}'")

    drop table(:jobs)
  end
end
