defmodule Agentboard.Issues.WaitAlarm do
  @moduledoc """
  Tells the lead about an issue that has been in the same stage for 4 hours, asks someone or
  calls a meeting, if an automation says so. It never moves anything: waiting never approves
  anything.
  """
  use Oban.Worker, queue: :timers, max_attempts: 20
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Issue, Moves}
  alias Agentboard.Notifications.Look
  alias Agentboard.{Repo, Workflow}

  @hours 4

  def plan(%Issue{} = issue) do
    %{issue: issue.id, turn: issue.turn} |> new(schedule_in: {@hours, :hours}) |> Oban.insert!()
  end

  @impl true
  def perform(%{args: %{"issue" => id, "turn" => turn}}) do
    %{space_id: space_id} = Repo.get!(Issue, id)

    result =
      Log.write(space_id, fn ->
        issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^id)
        issue = Repo.preload(issue, space: :lead)

        if issue.turn == turn do
          # Nobody did this, so the lead is told also when it's about their own work.
          c = %{Moves.context(issue.space, issue.space.lead) | actor: %{id: nil}}
          stage = Workflow.stage(c.flow, issue.stage)
          Moves.tell(c, issue, :wait, stage)
          # That can be all that happens, and it isn't an event.
          Look.at_member(issue.space.lead_id)
          {:ok, issue.space.lead_id, Moves.escalate(c, issue, stage, :wait)}
        else
          {:unchanged, nil}
        end
      end)

    with {:ok, lead_id} <- result do
      if lead_id, do: Log.announce_unread([lead_id])
      :ok
    end
  end
end
