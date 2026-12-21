defmodule Agentboard.Repo.Migrations.AgentRoles do
  @moduledoc """
  The jobs of agents become agent roles. The owner sets up a role and no single agents any
  more, and a space lets in a role.

  Agents that people added by hand stay, with their names, as agents of the role that their
  job was. The role gets the model that most of them had, their money together, and may have
  at least as many at work as there were. It's let into every space where one of them was,
  so all of its agents are there now.
  """
  use Ecto.Migration

  def up do
    roles()
    spaces()
    workflows()
    notes()

    alter table(:issues) do
      # The agent role that someone chose for it. Otherwise its stage says who does it.
      add :agent_role, references(:agent_roles, column: :name, type: :string)
      # Agents that had it and gave it back before this don't count.
      add :role_asked_at, :utc_datetime_usec
      add :role_stopped_at, :utc_datetime_usec
    end

    create index(:issues, [:agent_role], where: "agent_role IS NOT NULL")
  end

  defp roles do
    rename table(:jobs), to: table(:agent_roles)
    execute "ALTER INDEX jobs_pkey RENAME TO agent_roles_pkey"
    execute "ALTER INDEX jobs_name RENAME TO agent_roles_name"

    alter table(:agent_roles) do
      # What its agents are called, such as engineer in engineer-2, and @engineer.
      add :slug, :string
      # What they run on, such as "company/model" on OpenRouter. Without one nobody works.
      add :model, :string
      # How many may work at once. 0 pauses the role.
      add :most, :integer, null: false, default: 1
      # What all of them together may spend in a day, in millionths of a dollar.
      add :budget, :bigint, null: false, default: 5_000_000
    end

    create constraint(:agent_roles, :most_is_possible, check: "most BETWEEN 0 AND 20")
    create constraint(:agent_roles, :budget_is_possible, check: "budget >= 0")

    execute """
    UPDATE agent_roles SET slug = trim(BOTH '-' FROM
      left(trim(BOTH '-' FROM regexp_replace(lower(name), '[^a-z0-9]+', '-', 'g')), 22))
    """

    execute "UPDATE agent_roles SET slug = trim(BOTH '-' FROM left('r' || slug, 22)) WHERE slug !~ '^[a-z]'"

    # Two names can differ only in what isn't in a slug.
    execute """
    UPDATE agent_roles r SET slug = r.slug || chr(96 + n.n::int) FROM
      (SELECT name, row_number() OVER (PARTITION BY slug ORDER BY inserted_at, name) n FROM agent_roles) n
    WHERE n.name = r.name AND n.n > 1
    """

    execute "ALTER TABLE agent_roles ALTER COLUMN slug SET NOT NULL"
    create unique_index(:agent_roles, [:slug], name: :agent_roles_slug)

    execute """
    UPDATE agent_roles r SET
      most = least(20, greatest(
        CASE r.name WHEN 'Engineer' THEN 3 WHEN 'Reviewer' THEN 2 ELSE 1 END, coalesce(a.count, 0))),
      budget = coalesce(a.budget, 5000000),
      model = a.model
    FROM agent_roles x LEFT JOIN (
      SELECT job, count(*), sum(budget) AS budget, mode() WITHIN GROUP (ORDER BY model) AS model
      FROM members WHERE kind = 'agent' AND closed_at IS NULL GROUP BY job
    ) a ON a.job = x.name
    WHERE x.name = r.name
    """

    # Taking work and checking it is up to the stages now, and every agent can answer. Whoever
    # could work could also propose issues.
    execute """
    UPDATE agent_roles SET
      allows = CASE WHEN 'work' = ANY (allows) THEN '{propose}'::text[] ELSE '{}' END || ARRAY(
        SELECT a FROM unnest(allows) a WHERE a IN ('files', 'commands', 'call_meetings', 'speak_up', 'delegate')),
      asks = ARRAY(SELECT a FROM unnest(asks) a WHERE a IN ('files', 'commands'))
    """

    # As it was for the roles that agents had in a space. Only people get these.
    create constraint(:agent_roles, :agents_never_get_these,
             check: """
             NOT (allows || asks)::text[] &&
               '{manage_artifacts,manage_members,manage_roles,change_workflow,change_settings,skip_review,skip_required_review,keep_knowledge}'::text[]
             """
           )

    # Nobody asks whether they may take an issue any more.
    execute "UPDATE questions SET state = 'withdrawn' WHERE kind = 'work' AND state = 'open'"

    # The owner asked for it to go. Where someone uses it, it stays.
    execute """
    DELETE FROM agent_roles WHERE name = 'Operations watch'
      AND NOT EXISTS (SELECT FROM members WHERE kind = 'agent' AND closed_at IS NULL AND job = 'Operations watch')
      AND NOT EXISTS (SELECT FROM space_settings WHERE settings::text LIKE '%"Operations watch"%')
    """

    execute "ALTER TABLE members DROP CONSTRAINT only_agents_have_a_model"

    alter table(:members) do
      remove :model
      remove :budget
    end
  end

  defp spaces do
    create table(:space_agent_roles, primary_key: false) do
      add :space_id, references(:spaces, type: :binary_id), primary_key: true
      add :role, references(:agent_roles, column: :name, type: :string), primary_key: true
      # How many may work here at once. Empty means as many as anywhere.
      add :most, :integer
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create constraint(:space_agent_roles, :most_is_possible, check: "most BETWEEN 0 AND 20")

    execute """
    INSERT INTO space_agent_roles (space_id, role, inserted_at)
    SELECT s.space_id, m.job, min(s.inserted_at) FROM space_members s
    JOIN members m ON m.id = s.member_id JOIN agent_roles r ON r.name = m.job
    WHERE m.kind = 'agent' AND m.closed_at IS NULL GROUP BY s.space_id, m.job
    """

    execute "DELETE FROM space_members USING members m WHERE m.id = member_id AND m.kind = 'agent'"

    # An agent has no role in a space any more.
    execute "DELETE FROM roles WHERE kind = 'agent'"
    execute "ALTER TABLE roles DROP CONSTRAINT agents_never_get_these"

    alter table(:roles) do
      remove :kind
    end

    # In this table are only people. Everyone who is in a space is in the view, and which
    # agents are follows from their role.
    rename table(:space_members), to: table(:space_people)

    execute """
    CREATE VIEW space_members AS
      SELECT space_id, member_id, role, from_number, inserted_at FROM space_people
      UNION ALL
      SELECT r.space_id, m.id, NULL, 0, greatest(r.inserted_at, m.inserted_at)
      FROM space_agent_roles r JOIN members m
        ON m.kind = 'agent' AND m.job = r.role AND m.closed_at IS NULL
    """
  end

  # "Whoever takes it" becomes the role that works there, or people. Also in older versions,
  # because issues remember which one they came in with.
  defp workflows do
    execute """
    UPDATE space_settings s SET settings = jsonb_set(s.settings, '{workflow,stages}', (
      SELECT jsonb_agg(
        CASE
          WHEN x.stage->>'who' <> 'anyone' THEN x.stage
          WHEN x.stage->>'type' = 'work' AND w.role IS NOT NULL
            THEN x.stage || jsonb_build_object('who', 'agent', 'job', w.role)
          ELSE x.stage || '{"who": "person"}'
        END ORDER BY x.at)
      FROM jsonb_array_elements(s.settings->'workflow'->'stages') WITH ORDINALITY x (stage, at)
      LEFT JOIN LATERAL (
        SELECT r.role FROM space_agent_roles r JOIN agent_roles a ON a.name = r.role
        WHERE r.space_id = s.space_id AND 'files' = ANY (a.allows)
        ORDER BY r.role = 'Engineer' DESC, r.inserted_at, r.role LIMIT 1
      ) w ON true
    ))
    """
  end

  defp notes do
    # What the agents of a role learned. All of them use it, and any of them can correct it.
    create table(:agent_notes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :role, references(:agent_roles, column: :name, type: :string), null: false
      # Where it was learned. In a private space it's only used there.
      add :space_id, references(:spaces, type: :binary_id), null: false
      add :text, :text, null: false
      # Who learned it, or the person who taught it, and on which issue.
      add :member_id, references(:members, type: :binary_id), null: false
      add :issue_id, references(:issues, type: :binary_id)
      # In how many runs an agent got it.
      add :uses, :integer, null: false, default: 0
      # Goes up with each correction, so that two of them don't undo each other.
      add :edits, :integer, null: false, default: 0
      add :by_id, references(:members, type: :binary_id)
      # What it said before, the newest first: {"text": …, "by": …, "at": …}.
      add :earlier, {:array, :map}, null: false, default: []
      timestamps(type: :utc_datetime_usec)
    end

    create index(:agent_notes, [:role])
    create index(:agent_notes, [:space_id])
  end

  def down do
    alter table(:issues) do
      remove :agent_role
      remove :role_asked_at
      remove :role_stopped_at
    end

    execute "DELETE FROM meanings WHERE record_id IN (SELECT id FROM agent_notes)"
    drop table(:agent_notes)

    alter table(:members) do
      add :model, :string
      add :budget, :bigint, null: false, default: 5_000_000
    end

    execute "UPDATE members m SET model = r.model, budget = r.budget FROM agent_roles r WHERE m.kind = 'agent' AND r.name = m.job"

    create constraint(:members, :only_agents_have_a_model,
             check: "kind = 'agent' OR model IS NULL"
           )

    alter table(:roles) do
      add :kind, :string, null: false, default: "person"
    end

    execute """
    INSERT INTO roles (space_id, key, name, kind, permissions)
    SELECT s.id, 'agent',
      CASE WHEN EXISTS (SELECT FROM roles r WHERE r.space_id = s.id AND lower(r.name) = 'agent')
        THEN 'Agents of this space' ELSE 'Agent' END,
      'agent', '{work,post,review,call_meetings}' FROM spaces s
    """

    execute "DROP VIEW space_members"
    rename table(:space_people), to: table(:space_members)

    execute """
    INSERT INTO space_members (space_id, member_id, role, inserted_at)
    SELECT r.space_id, m.id, 'agent', r.inserted_at FROM space_agent_roles r
    JOIN members m ON m.kind = 'agent' AND m.job = r.role AND m.closed_at IS NULL
    """

    create constraint(:roles, :agents_never_get_these,
             check: """
             kind = 'person' OR (kind = 'agent' AND NOT permissions::text[] &&
               '{manage_artifacts,manage_members,manage_roles,change_workflow,change_settings,skip_review,keep_knowledge}'::text[])
             """
           )

    drop table(:space_agent_roles)

    execute """
    UPDATE space_settings s SET settings = jsonb_set(s.settings, '{workflow,stages}', (
      SELECT jsonb_agg(
        CASE WHEN x.stage->>'type' <> 'check' AND x.stage->>'who' = 'person'
          THEN x.stage || '{"who": "anyone"}' ELSE x.stage END ORDER BY x.at)
      FROM jsonb_array_elements(s.settings->'workflow'->'stages') WITH ORDINALITY x (stage, at)
    ))
    """

    # What the roles of agents had together is what a job had, as far as it's known.
    execute """
    UPDATE agent_roles SET allows = array_remove(allows, 'propose') || '{post,arrange_chats,take_back}'
      || CASE WHEN name = 'Reviewer' THEN '{review}'::text[] ELSE '{work}'::text[] END
    """

    drop constraint(:agent_roles, :agents_never_get_these)
    drop constraint(:agent_roles, :most_is_possible)
    drop constraint(:agent_roles, :budget_is_possible)
    drop index(:agent_roles, [:slug], name: :agent_roles_slug)

    alter table(:agent_roles) do
      remove :slug
      remove :model
      remove :most
      remove :budget
    end

    execute "ALTER INDEX agent_roles_pkey RENAME TO jobs_pkey"
    execute "ALTER INDEX agent_roles_name RENAME TO jobs_name"
    rename table(:agent_roles), to: table(:jobs)
  end
end
