defmodule Agentboard.Repo.Migrations.RepliesInThreads do
  use Ecto.Migration

  def up do
    # A reply names the top message it answers in `reply_to`. Threads are read
    # from here: the replies to one top message, and how many each message has.
    create index(:events, ["(body->>'chat')", "(body->>'reply_to')", :number],
             where: "kind = 'message.posted' AND body->>'reply_to' IS NOT NULL",
             name: :events_replies
           )
  end

  def down do
    drop index(:events, ["(body->>'chat')", "(body->>'reply_to')", :number],
           name: :events_replies
         )
  end
end
