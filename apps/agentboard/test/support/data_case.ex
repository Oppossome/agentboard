defmodule Agentboard.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test.

  Don't use `async: true`. A test is one long transaction, and almost every change
  holds the organisation's log until it ends, so tests would wait for each other,
  sometimes in a circle.
  """

  # Tests may reach into everything, so their helpers are not checked.
  use Boundary, top_level?: true, check: [in: false, out: false]
  use ExUnit.CaseTemplate

  import ExUnit.Assertions

  alias Agentboard.Chats

  using do
    quote do
      alias Agentboard.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Agentboard.DataCase
    end
  end

  setup tags do
    Agentboard.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Agentboard.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  @doc "The top message and the replies of a thread, for tests."
  def thread(scope, chat_id, number) do
    assert {:ok, %{top: top, replies: replies}} = Chats.thread(scope, chat_id, number)
    {top, replies}
  end

  @doc """
  Removes everything, after a test with real transactions instead of the sandbox.
  """
  def clean do
    alias Agentboard.Repo

    Repo.transact(fn ->
      # Switches off the trigger that protects events, for this transaction.
      Repo.query!("SET LOCAL session_replication_role = replica")

      for table <-
            ~w(artifact_files artifact_versions blobs artifacts meaning_questions meanings gaps entry_uses entries folders notified push_browsers notification_choices push_keys handovers plans issue_after changes run_costs run_steps runs questions meeting_seats meetings runners notices results claims issues epics event_links mentions chat_reads events event_logs chats agent_notes space_settings join_requests
                      space_people space_agent_roles spaces sessions account_links throttles organisation_settings oban_jobs members),
          do: Repo.query!("DELETE FROM #{table}")

      Repo.query!("INSERT INTO event_logs (id) VALUES (gen_random_uuid())")

      Repo.query!("""
      UPDATE agent_roles SET model = NULL, budget = 5000000,
        most = CASE name WHEN 'Engineer' THEN 3 WHEN 'Reviewer' THEN 2 ELSE 1 END,
        asks = '{}',
        allows = CASE name
          WHEN 'Planner' THEN '{propose,call_meetings,speak_up,delegate}'
          WHEN 'Reviewer' THEN '{commands,speak_up}'
          ELSE '{propose,files,commands,call_meetings,speak_up,delegate}' END::text[]
      """)

      {:ok, nil}
    end)
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
