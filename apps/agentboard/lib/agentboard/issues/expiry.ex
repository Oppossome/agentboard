defmodule Agentboard.Issues.Expiry do
  @moduledoc "Ends a claim that ran out. A job waits for that moment, also when the server restarts."
  use Oban.Worker, queue: :timers, max_attempts: 20
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Claim, Moves}
  alias Agentboard.Repo

  def plan(%Claim{until: until} = claim) do
    %{claim: claim.id} |> new(scheduled_at: until) |> Oban.insert!()
  end

  @impl true
  def perform(%{args: %{"claim" => id}}) do
    %{issue: %{space_id: space_id}} = Claim |> Repo.get!(id) |> Repo.preload(:issue)

    with {:ok, _} <- Log.write(space_id, fn -> expire(id) end), do: :ok
  end

  defp expire(id) do
    claim = Claim |> Repo.get!(id) |> Repo.preload([:member, issue: :space])

    # It may have ended or been renewed. Then there is another job for the new moment.
    if claim.ended_at == nil and claim.until != nil and
         DateTime.compare(claim.until, DateTime.utc_now()) != :gt do
      issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^claim.issue_id)
      c = Moves.context(claim.issue.space, claim.member)
      {_, events} = Moves.release(c, issue)
      Moves.notify(claim.member_id, issue, "expired")
      {:ok, :expired, [Moves.event(c, issue, "claim.expired") | events]}
    else
      {:unchanged, :kept}
    end
  end
end
