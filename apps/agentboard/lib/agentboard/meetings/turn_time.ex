defmodule Agentboard.Meetings.TurnTime do
  @moduledoc """
  An agent didn't say anything when it was its turn, so the next one gets it. That counts
  as a turn, so a meeting also ends when no agent can work.
  """
  use Oban.Worker, queue: :timers, max_attempts: 20
  alias Agentboard.Events.Log
  alias Agentboard.Issues.Moves
  alias Agentboard.Meetings.{Flow, Meeting}
  alias Agentboard.Repo

  @minutes 30

  def plan(meeting) do
    %{meeting: meeting.id, turn: meeting.turn}
    |> new(schedule_in: {@minutes, :minutes})
    |> Oban.insert!()
  end

  @impl true
  def perform(%{args: %{"meeting" => id, "turn" => turn}}) do
    %{space_id: space_id} = Repo.get!(Meeting, id)

    result =
      Log.write(space_id, fn ->
        meeting = Flow.read(id)

        if meeting.state == :open and meeting.turn == turn and meeting.turn_id != nil do
          {meeting, events} = Flow.skip(Moves.context(meeting.space, nil), meeting)
          {:ok, meeting, events}
        else
          {:unchanged, meeting}
        end
      end)

    with {:ok, _} <- result, do: :ok
  end
end
