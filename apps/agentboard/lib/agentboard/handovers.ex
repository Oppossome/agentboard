defmodule Agentboard.Handovers do
  @moduledoc """
  Who works for whom: what agents handed to each other, and what a person gave them. Agents
  hand over with `Agentboard.Desk`, and people can see it and stop it here.

  Each read asks `Agentboard.Policy`, so nobody sees work in a space that they can't read.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Claim, Handing, Handover, Moves}
  alias Agentboard.{Policy, Repo}
  alias Agentboard.Runs.{Run, Share}

  @doc """
  The work of agents as trees, one for each person who gave them something, and one for each
  agent that took something by itself and handed parts of it over. A part that goes on
  after the whole was stopped is a tree of its own. A branch is a map with:

    * `member` - who has it, or gets it once it's free
    * `issue` - what they have, with its space, or `nil` for a person
    * `handover` - how it was handed over, with what was `used` of the money, or `nil`
    * `state` - `:running`, `:waiting` for parts of it, or `:idle`
    * `below` - what they handed over, as more of these. Also what came back to them, without
      a handover
  """
  def tree(scope) do
    case Policy.actor(scope) do
      {:ok, actor} -> trees(actor)
      {:error, _} -> []
    end
  end

  defp trees(actor) do
    handed =
      for {query, whose} <- [{Handover.open(), :to}, {subquery(Handing.returned()), :from}],
          h <- readable(query, actor, whose),
          do: %{
            issue_id: h.issue_id,
            parent_id: h.parent_id,
            member: Map.fetch!(h, whose),
            handover: if(whose == :to, do: %{h | used: Share.used(h)})
          }

    held =
      Repo.all(
        from c in Claim,
          join: i in assoc(c, :issue),
          join: s in subquery(Policy.readable_spaces(actor)),
          on: s.id == i.space_id,
          join: m in assoc(c, :member),
          where: is_nil(c.ended_at) and m.kind == :agent,
          order_by: c.inserted_at,
          preload: [:by, :member]
      )

    ids = Enum.map(handed, & &1.issue_id) ++ Enum.map(held, & &1.issue_id)

    running =
      from r in Run.going_on(), where: r.kind == :work, select: {r.issue_id, r.member_id}

    found = %{
      issues:
        from([issue: i] in Moves.query(), where: i.id in ^ids, preload: :space)
        |> Repo.all()
        |> Map.new(&{&1.id, &1}),
      running: MapSet.new(Repo.all(running)),
      handed: Enum.group_by(handed, & &1.parent_id)
    }

    below = MapSet.new(handed, & &1.issue_id)
    alone = Enum.reject(handed, &(&1.parent_id in ids))

    {given, taken} =
      held
      |> Enum.reject(&(&1.issue_id in below))
      |> Enum.split_with(&match?(%{by: %{kind: :person}}, &1))

    people =
      for {_, [%{by: person} | _] = claims} <- Enum.group_by(given, & &1.by_id) do
        branches = for c <- claims, do: branch(found, c.member, c.issue_id, nil)
        %{member: person, issue: nil, handover: nil, state: nil, below: branches}
      end

    agents =
      for c <- taken,
          is_map_key(found.handed, c.issue_id),
          do: branch(found, c.member, c.issue_id, nil)

    parts = for h <- alone, do: branch(found, h.member, h.issue_id, h.handover)
    Enum.sort_by(people, & &1.member.name) ++ agents ++ parts
  end

  defp readable(query, actor, whose) do
    Repo.all(
      from h in query,
        join: s in subquery(Policy.readable_spaces(actor)),
        on: s.id == h.space_id,
        order_by: h.inserted_at
    )
    |> Repo.preload(whose)
  end

  defp branch(found, member, issue_id, handover) do
    below =
      for h <- Map.get(found.handed, issue_id, []),
          do: branch(found, h.member, h.issue_id, h.handover)

    state =
      cond do
        {issue_id, member.id} in found.running -> :running
        below != [] -> :waiting
        true -> :idle
      end

    %{
      member: member,
      issue: found.issues[issue_id],
      handover: handover,
      state: state,
      below: below
    }
  end

  @doc """
  What was handed over about an issue, as `{:ok, map}` with:

    * `handover` - how this one was, with who did and what was `used` of the money, or `nil`
    * `back_to` - the agent that gets it back if it's stopped, or `nil`
    * `parts?` - whether parts of it were ever handed over
    * `waits?` - whether others still do some of them
  """
  def of_issue(scope, issue_id) do
    with {:ok, issue, space} <- find(scope, :read, issue_id) do
      handover =
        with %Handover{} = h <- Handing.open(issue),
             do: %{Repo.preload(h, [:from, :to]) | used: Share.used(h)}

      unfinished = from i in subquery(Handing.unfinished()), select: i.parent_id
      waits? = issue.id in Repo.all(unfinished)

      {:ok,
       %{
         handover: handover,
         back_to: handover && Handing.back_to(space, handover),
         parts?: Handing.parts?(issue),
         waits?: waits?
       }}
    end
  end

  @doc """
  Stops the work on an issue, and on everything that was handed over from it. All of it is
  Ready again, with its notes and changes. What is finished stays. Needs `:take_back`.

  To stop only one of them see `Agentboard.Issues.release/2`. Then that part goes back to the
  agent that handed it over.
  """
  def stop(scope, issue_id) do
    with {:ok, _, space} <- find(scope, :take_back, issue_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :take_back, space.id) do
          issue = Repo.one!(from [issue: i] in Moves.query(), where: i.id == ^issue_id)

          if issue.finished_at do
            {:error, :finished}
          else
            {issues, events} = Handing.stop(Moves.context(space, actor), issue)
            {:ok, issues, events}
          end
        end
      end)
    end
  end

  # An issue that someone can't see looks the same as none.
  defp find(scope, action, id) do
    with {:ok, _} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(id),
         %{} = issue <- Repo.one(from [issue: i] in Moves.query(), where: i.id == ^id),
         {:ok, _, space} <- Policy.space(scope, action, issue.space_id) do
      {:ok, issue, space}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  @doc "The agents that have nothing to do, by name."
  def free(scope) do
    case Policy.actor(scope) do
      {:ok, actor} ->
        busy = from c in Claim, where: is_nil(c.ended_at), select: c.member_id

        Repo.all(
          from m in Policy.known_members(actor),
            where: m.kind == :agent and m.id not in subquery(busy),
            order_by: m.name
        )

      {:error, _} ->
        []
    end
  end
end
