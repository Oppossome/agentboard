defmodule Agentboard.Repo.Migrations.MeetingsInThreads do
  @moduledoc """
  A meeting is a thread in a chat, and a thread has one open meeting at most.

  Events are never changed, so what was said in the meetings from before stays where it was
  and nobody sees it any more. Their results are in the meetings, and in their minutes.
  """
  use Ecto.Migration

  def up do
    # An open one without a thread starts one in General, like a new one does.
    execute """
    DO $$
    DECLARE
      m record;
      general uuid;
      log uuid;
      next bigint;
    BEGIN
      FOR m IN
        SELECT x.* FROM meetings x LEFT JOIN chats c ON c.id = x.chat_id
        WHERE x.state = 'open' AND (
          x.message_number IS NULL OR c.id IS NULL OR c.archived_at IS NOT NULL OR EXISTS (
            SELECT FROM meetings o
            WHERE o.state = 'open' AND o.chat_id = x.chat_id
              AND o.message_number = x.message_number
              AND (o.inserted_at, o.id) < (x.inserted_at, x.id)
          )
        )
        ORDER BY x.inserted_at, x.id
      LOOP
        SELECT id INTO STRICT general FROM chats WHERE space_id = m.space_id AND name = 'General';

        UPDATE event_logs SET last_number = last_number + 1 WHERE space_id = m.space_id
        RETURNING id, last_number INTO STRICT log, next;

        INSERT INTO events (log_id, number, space_id, actor_id, kind, body, at)
        VALUES (
          log, next, m.space_id, m.by_id, 'message.posted',
          jsonb_build_object(
            'chat', general, 'id', gen_random_uuid(), 'mentions', '[]'::jsonb,
            'text', coalesce(nullif(m.why, ''), m.title), 'meeting', m.id, 'what', 'opened'
          ),
          now() AT TIME ZONE 'utc'
        );

        INSERT INTO event_links (record_id, log_id, number) VALUES (m.id, log, next);
        UPDATE meetings SET chat_id = general, message_number = next WHERE id = m.id;
      END LOOP;
    END $$
    """

    # One that ended is where its minutes are. Without minutes it stays without a thread.
    execute """
    UPDATE meetings m
    SET chat_id = minutes.chat, message_number = minutes.number
    FROM (
      SELECT DISTINCT ON (l.record_id) l.record_id AS id, (e.body->>'chat')::uuid AS chat,
        coalesce((e.body->>'reply_to')::bigint, e.number) AS number
      FROM event_links l JOIN events e ON e.log_id = l.log_id AND e.number = l.number
      WHERE e.kind = 'message.posted'
      ORDER BY l.record_id, e.number
    ) minutes
    WHERE minutes.id = m.id AND m.state = 'ended' AND m.message_number IS NULL
    """

    create constraint(:meetings, :open_in_a_thread,
             check: "state = 'ended' OR (chat_id IS NOT NULL AND message_number IS NOT NULL)"
           )

    create unique_index(:meetings, [:chat_id, :message_number],
             where: "state = 'open'",
             name: :meetings_one_in_thread
           )
  end

  def down do
    drop index(:meetings, [:chat_id, :message_number], name: :meetings_one_in_thread)
    drop constraint(:meetings, :open_in_a_thread)
  end
end
