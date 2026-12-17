defmodule Agentboard.Workflows do
  @moduledoc """
  The workflow of each space, and what the owner requires in all of them.

  `Agentboard.Workflow` has the rules and the changes themselves. Make one there, and
  save it here.
  """
  import Ecto.Query
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Issue, Moves}
  alias Agentboard.{Policy, Repo, Workflow}
  alias Agentboard.Spaces.{Settings, Space}

  @doc "The workflow of a space, the version of its settings, and how many issues are in each stage."
  def get(scope, space_id) do
    with {:ok, _actor, space} <- Policy.space(scope, :read, space_id) do
      {settings, version} = Settings.newest(space)

      counts =
        Repo.all(
          from i in Issue,
            where: i.space_id == ^space.id,
            group_by: i.stage,
            select: {i.stage, count()}
        )

      {:ok,
       %{
         workflow: settings.workflow,
         version: version,
         counts: Map.new(counts),
         required: required()
       }}
    end
  end

  @doc """
  Saves a workflow. Only for who may change it, and only if nobody changed the settings since
  `version`. Says `{:error, {:problems, problems}}` when an issue could get stuck, or
  could get around what the owner requires, see `Agentboard.Workflow.check/2`.

  Issues in a stage that is gone go to the stage `move_to`. Without that the answer is
  `{:error, {:has_issues, count}}`.
  """
  def save(scope, space_id, version, %Workflow{} = workflow, move_to \\ nil) do
    change(scope, space_id, version, fn actor, space, old, required ->
      with :ok <- check(workflow, required),
           {:ok, stage, issues} <- homeless(space, workflow, move_to) do
        store(space, actor, old, version, workflow, stage, issues)
      end
    end)
  end

  @doc """
  Starts again from a ready-made workflow. What the owner requires is added to it.
  Issues that someone works on or checks start again at its first stage for work.
  """
  def use_ready_made(scope, space_id, version, name) do
    case Workflow.ready_made(name) do
      nil ->
        {:error, :not_found}

      workflow ->
        change(scope, space_id, version, fn actor, space, old, required ->
          workflow = Workflow.keep_safe(workflow, required)

          issues =
            Repo.all(
              from [issue: i] in Moves.query(),
                where: i.space_id == ^space.id and i.stage not in ["ready", "done"],
                order_by: i.number
            )

          store(space, actor, old, version, workflow, Workflow.first_work(workflow), issues)
        end)
    end
  end

  defp change(scope, space_id, version, fun) do
    with {:ok, _, space} <- Policy.space(scope, :change_workflow, space_id) do
      Log.write(space.id, fn ->
        with {:ok, actor, space} <- Policy.space(scope, :change_workflow, space.id) do
          case Settings.newest(space) do
            {old, ^version} -> fun.(actor, space, old, required())
            _ -> {:error, :changed}
          end
        end
      end)
    end
  end

  defp check(workflow, required) do
    with {:error, problems} <- Workflow.check(workflow, required),
         do: {:error, {:problems, problems}}
  end

  # The issues whose stage isn't there any more, and where they go.
  defp homeless(space, workflow, move_to) do
    ids = Enum.map(workflow.stages, & &1.id)
    stage = move_to && Workflow.stage(workflow, move_to)

    issues =
      Repo.all(
        from [issue: i] in Moves.query(),
          where: i.space_id == ^space.id and i.stage not in ^ids,
          order_by: i.number
      )

    cond do
      issues == [] -> {:ok, nil, []}
      stage == nil or stage.type == :done -> {:error, {:has_issues, length(issues)}}
      true -> {:ok, stage, issues}
    end
  end

  defp store(space, actor, old, version, workflow, stage, issues) do
    case Workflow.differences(old.workflow, workflow) do
      [] ->
        {:unchanged, workflow}

      changes ->
        Settings.insert(space, version + 1, %{old | workflow: workflow}, actor)
        c = Moves.context(space, actor, %{old | workflow: workflow}, version + 1)
        moved = for issue <- issues, do: elem(Moves.enter(c, issue, stage), 1)
        body = %{"version" => version + 1, "changes" => changes}
        {:ok, workflow, Enum.concat([[{actor.id, "workflow.changed", body}] | moved])}
    end
  end

  @doc "The kinds of work that a person has to check in every space."
  def required do
    Repo.one(
      from s in "organisation_settings",
        order_by: [desc: s.version],
        limit: 1,
        select: s.needs_person
    ) || []
  end

  @doc """
  Decides whether a person has to check this kind of work in every space. Only for the
  owner. Spaces where one could finish without a person get a final review, also those
  that the owner can't see. The owner isn't told which.
  """
  def require_person(scope, kind, on?) when is_boolean(on?) do
    with {:ok, _} <- Policy.organisation(scope, :require_person),
         true <- kind in Workflow.strict_kinds() || {:error, :not_found} do
      Log.write_everywhere(fn ->
        with {:ok, owner} <- Policy.organisation(scope, :require_person) do
          old = required()
          new = for k <- Workflow.strict_kinds(), if(k == kind, do: on?, else: k in old), do: k
          if new == old, do: {:ok, new, []}, else: require_now(owner, old, new)
        end
      end)
    end
  end

  defp require_now(owner, old, new) do
    version = Repo.one(from s in "organisation_settings", select: max(s.version)) || 0

    Repo.insert_all("organisation_settings", [
      %{
        version: version + 1,
        needs_person: new,
        by_id: Ecto.UUID.dump!(owner.id),
        inserted_at: DateTime.utc_now()
      }
    ])

    body = %{"field" => "needs_person", "old" => old, "new" => new}

    changed =
      Enum.flat_map(Repo.all(from s in Space, order_by: s.id), fn space ->
        keep_safe(space, owner, new) ++ hold(space, owner)
      end)

    {:ok, new, [{nil, {owner.id, "organisation.changed", body}} | changed]}
  end

  defp keep_safe(space, owner, required) do
    {settings, version} = Settings.newest(space)
    workflow = Workflow.keep_safe(settings.workflow, required)

    case Workflow.differences(settings.workflow, workflow) do
      [] ->
        []

      changes ->
        Settings.insert(space, version + 1, %{settings | workflow: workflow}, owner)
        body = %{"version" => version + 1, "changes" => changes, "required" => required}
        [{space.id, {owner.id, "workflow.changed", body}}]
    end
  end

  # Work that only waits to be merged has passed its last check already.
  defp hold(space, owner) do
    c = Moves.context(space, owner)

    for issue <-
          Repo.all(
            from [issue: i] in Moves.query(),
              where: i.space_id == ^space.id and i.waiting == :merge,
              order_by: i.number
          ),
        event <- elem(Moves.hold(c, issue), 1),
        do: {space.id, event}
  end
end
