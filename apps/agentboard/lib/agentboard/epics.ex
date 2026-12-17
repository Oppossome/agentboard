defmodule Agentboard.Epics do
  @moduledoc """
  The goals of a space, see `Agentboard.Issues.Epic`. Anyone who works there can add one and
  change it. An issue is put in one with `Agentboard.Issues.edit/4`.
  """
  import Ecto.Changeset
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Epic, Issue}
  alias Agentboard.{Policy, Repo}

  @doc """
  The epics of a space with their lead and how far they are, those that go on first. An
  issue that was split counts as its parts, and one that nobody will do doesn't count.
  """
  def list(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id) do
      split = from i in Issue, where: not is_nil(i.parent_id), select: i.parent_id

      counts =
        from i in Issue,
          where: i.space_id == ^space.id and is_nil(i.dropped) and i.id not in subquery(split),
          where: not is_nil(i.epic_id),
          group_by: i.epic_id,
          select: {i.epic_id, {count(i.finished_at), count()}}

      counts = Map.new(Repo.all(counts))

      epics =
        Repo.all(
          from e in Epic,
            where: e.space_id == ^space.id,
            order_by: [desc_nulls_first: e.finished_at, asc: e.inserted_at],
            preload: :lead
        )

      {:ok,
       for e <- epics do
         {done, all} = Map.get(counts, e.id, {0, 0})
         %{e | done: done, all: all}
       end}
    end
  end

  @doc "Adds an epic with a `name` and a `goal`. Whoever adds it leads it."
  def create(scope, space_id, attrs) do
    with {:ok, _, space} <- Policy.space(scope, :work, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :work, space.id),
             epic = %Epic{space_id: space.id, lead_id: actor.id},
             {:ok, epic} <- Repo.insert(Epic.changeset(epic, attrs)),
             do: {:ok, epic, event(actor, epic, "epic.created")}
      end)
    end
  end

  @doc "Changes the `name`, the `goal`, or with `lead`, the id of a person, who leads it."
  def change(scope, id, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    write(scope, id, fn actor, space, epic ->
      people = Repo.all(Policy.people_who(space, :work))
      lead = attrs["lead"] || epic.lead_id

      if lead != epic.lead_id and not Enum.any?(people, &(&1.id == lead)) do
        {:error, :not_found}
      else
        changeset = epic |> Epic.changeset(attrs) |> put_change(:lead_id, lead)

        with {:ok, new} <- Repo.update(changeset) do
          fields = Enum.map(Map.keys(changeset.changes), &to_string/1)

          if fields == [],
            do: {:unchanged, new},
            else: {:ok, new, event(actor, new, "epic.changed", %{"fields" => fields})}
        end
      end
    end)
  end

  @doc "Says that the goal is reached, also when issues are still open."
  def finish(scope, id), do: finished(scope, id, DateTime.utc_now(), "epic.finished")

  @doc "Says that there is more to do."
  def reopen(scope, id), do: finished(scope, id, nil, "epic.reopened")

  defp finished(scope, id, at, kind) do
    write(scope, id, fn actor, _space, epic ->
      if is_nil(epic.finished_at) == is_nil(at) do
        {:unchanged, epic}
      else
        epic = epic |> Ecto.Changeset.change(finished_at: at) |> Repo.update!()
        {:ok, epic, event(actor, epic, kind)}
      end
    end)
  end

  defp event(actor, epic, kind, body \\ %{}),
    do: {actor.id, kind, Map.put(body, "epic", epic.name), [epic.id]}

  defp write(scope, id, fun) do
    with {:ok, _} <- Policy.actor(scope),
         {:ok, id} <- Ecto.UUID.cast(id),
         %Epic{space_id: space_id} <- Repo.get(Epic, id),
         {:ok, _, _} <- Policy.space(scope, :work, space_id) do
      Log.write(space_id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :work, space_id),
             do: fun.(actor, space, Repo.get!(Epic, id))
      end)
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end
end
