defmodule Agentboard.Jobs do
  @moduledoc "What agents are for, and what each job allows. The owner decides."
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.Moves
  alias Agentboard.Members.Job
  alias Agentboard.{Permissions, Policy, Repo}

  @doc "All jobs, the oldest first. Anyone can see them."
  def list(scope) do
    case Policy.actor(scope) do
      {:ok, _} -> Job |> order_by([:inserted_at, :name]) |> Repo.all() |> Enum.map(&Job.load/1)
      {:error, _} -> []
    end
  end

  def add(scope, attrs) do
    with {:ok, _} <- Policy.organisation(scope, :change_jobs) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :change_jobs),
             {:ok, job} <- Repo.insert(Job.new(attrs)),
             do: {:ok, Job.load(job), {actor.id, "job.added", %{"job" => job.name}}}
      end)
    end
  end

  @doc """
  Allows every agent with a job something, or takes it away. It counts at once: what they
  can't do any more is given back.
  """
  def allow(scope, name, permission, on?) when is_boolean(on?) do
    with {:ok, _} <- Policy.organisation(scope, :change_jobs) do
      Log.write_everywhere(fn ->
        with {:ok, actor} <- Policy.organisation(scope, :change_jobs),
             [permission] <- Permissions.load([permission], Permissions.job()),
             %Job{} = job <- Repo.get(Job, name) do
          others = List.delete(job.allows, to_string(permission))
          allows = if on?, do: others ++ [to_string(permission)], else: others
          changed = job |> Ecto.Changeset.change(allows: allows) |> Repo.update!()
          body = %{"job" => name, "permission" => to_string(permission), "on" => on?}
          events = [{nil, {actor.id, "job.allowed", body}} | Moves.settle_everywhere(actor)]
          {:ok, Job.load(changed), events}
        else
          {:error, reason} -> {:error, reason}
          _ -> {:error, :not_found}
        end
      end)
    end
  end
end
