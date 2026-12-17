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

  @doc "Changes what a job is for. The same in every space."
  def describe(scope, name, about) when is_binary(about) do
    with {:ok, _} <- Policy.organisation(scope, :change_jobs) do
      Log.write(nil, fn ->
        with {:ok, actor} <- Policy.organisation(scope, :change_jobs),
             %Job{} = job <- Repo.get(Job, name) || {:error, :not_found},
             {:ok, job} <- Repo.update(Job.describe(job, about)) do
          body = %{"job" => job.name, "about" => job.about}
          {:ok, Job.load(job), {actor.id, "job.described", body}}
        end
      end)
    end
  end

  @doc """
  Says whether every agent with a job may do something: `true`, `false`, or `:ask` if it has
  to ask a person first. It counts at once: what they can't do any more is given back.
  """
  def allow(scope, name, permission, how) when how in [true, false, :ask] do
    with {:ok, _} <- Policy.organisation(scope, :change_jobs) do
      Log.write_everywhere(fn ->
        with {:ok, actor} <- Policy.organisation(scope, :change_jobs),
             [permission] <- Permissions.load([permission], known(how)),
             %Job{} = job <- Repo.get(Job, name) do
          name_of = to_string(permission)
          allows = List.delete(job.allows, name_of) ++ if(how, do: [name_of], else: [])
          asks = List.delete(job.asks, name_of) ++ if(how == :ask, do: [name_of], else: [])
          changed = job |> Ecto.Changeset.change(allows: allows, asks: asks) |> Repo.update!()
          body = %{"job" => name, "permission" => name_of, "on" => how != false}
          body = if how == :ask, do: Map.put(body, "ask", true), else: body
          events = [{nil, {actor.id, "job.allowed", body}} | Moves.settle_everywhere(actor)]
          {:ok, Job.load(changed), events}
        else
          {:error, reason} -> {:error, reason}
          _ -> {:error, :not_found}
        end
      end)
    end
  end

  # Some things aren't worth a question.
  defp known(:ask), do: Permissions.ask()
  defp known(_), do: Permissions.job()
end
