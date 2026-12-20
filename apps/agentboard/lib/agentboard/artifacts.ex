defmodule Agentboard.Artifacts do
  @moduledoc """
  Small web pages that agents publish, see `Agentboard.Artifacts.Artifact`. Everyone who can
  read the space can open them. Agents make and change them through `Agentboard.Desk`.

  A page comes from an agent, which may have been misled by something it read. So nobody
  trusts it: `AgentboardWeb.ArtifactController` sends it in a way that keeps it apart.
  """
  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query
  alias Agentboard.Artifacts.{Artifact, Files, Publishing, Version}
  alias Agentboard.{Chats, Policy, Repo}
  alias Agentboard.Events.Log
  alias Agentboard.Issues.{Issue, Moves}
  alias Agentboard.Spaces.Settings

  @doc "The artifacts of a space, the ones that changed last first."
  def list(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :read, space_id) do
      {:ok,
       read(from a in there(), where: a.space_id == ^space.id, order_by: [desc: a.updated_at])}
    end
  end

  @doc "Those that were removed, for whoever can bring them back."
  def removed(scope, space_id) do
    with {:ok, _, space} <- Policy.space(scope, :manage_artifacts, space_id) do
      {:ok,
       read(
         from a in Artifact,
           where: a.space_id == ^space.id and not is_nil(a.removed_at),
           order_by: [desc: a.removed_at]
       )}
    end
  end

  @doc "The artifacts that were made for an issue, the oldest first."
  def of_issue(scope, issue_id) do
    with {:ok, _, _, issue} <- Policy.record(scope, :read, Issue, issue_id),
         do:
           {:ok, read(from a in there(), where: a.issue_id == ^issue.id, order_by: a.inserted_at)}
  end

  @doc "The artifacts that agents made when they answered in a chat, the oldest first."
  def in_chat(scope, chat_id) do
    with {:ok, chat} <- Chats.get(scope, chat_id),
         do: {:ok, read(from a in there(), where: a.chat_id == ^chat.id, order_by: a.inserted_at)}
  end

  defp there, do: from(a in Artifact, where: is_nil(a.removed_at))

  defp read(query) do
    artifacts = Repo.all(from a in query, preload: :member)
    issues = Moves.by_id(Enum.map(artifacts, & &1.issue_id))
    for a <- artifacts, do: %{a | issue: issues[a.issue_id]}
  end

  @doc "One artifact with its versions, the newest first. Also one that was removed."
  def get(scope, id) do
    with {:ok, _, _, artifact} <- Policy.record(scope, :read, Artifact, id),
         [artifact] = read(from a in Artifact, where: a.id == ^artifact.id),
         do: {:ok, Repo.preload(artifact, [:removed_by, versions: :by])}
  end

  @doc """
  One file of a version, for someone who can read the space now: what's in it, its type, and
  whether pages can run scripts in that space. Nothing of one that was removed.
  """
  def file(scope, id, version, path) when is_integer(version) do
    with {:ok, _, space, %{removed_at: nil}} <- Policy.record(scope, :read, Artifact, id),
         content when content != nil <- Files.content(id, version, path) do
      {settings, _} = Settings.newest(space)
      {:ok, %{content: content, type: Files.type(path), scripts: settings.scripts}}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
    end
  end

  @doc "Takes an artifact away from everyone. It stops opening at once."
  def remove(scope, id) do
    write(scope, id, fn actor, artifact ->
      if artifact.removed_at do
        {:unchanged, artifact}
      else
        removed = [removed_at: DateTime.utc_now(), removed_by_id: actor.id]
        artifact = artifact |> change(removed) |> Repo.update!()
        {:ok, artifact, Publishing.event(actor, artifact, "artifact.removed")}
      end
    end)
  end

  @doc "Puts one that was removed back, unless there's no room for it any more."
  def bring_back(scope, id) do
    write(scope, id, fn actor, artifact ->
      cond do
        artifact.removed_at == nil ->
          {:unchanged, artifact}

        not Files.room?(artifact.space_id, artifact.id) ->
          {:error, :full}

        true ->
          artifact = artifact |> change(removed_at: nil, removed_by_id: nil) |> Repo.update!()
          {:ok, artifact, Publishing.event(actor, artifact, "artifact.brought_back")}
      end
    end)
  end

  @doc """
  Makes an older version the newest again. `newest` is the one that someone saw as that. If
  there's another one since, the answer is `{:error, :changed}`.
  """
  def go_back(scope, id, number, newest) do
    write(scope, id, fn actor, artifact ->
      cond do
        artifact.removed_at != nil ->
          {:error, :not_found}

        artifact.version != newest ->
          {:error, :changed}

        number == newest ->
          {:unchanged, artifact}

        not Repo.exists?(
          from v in Version, where: v.artifact_id == ^artifact.id and v.number == ^number
        ) ->
          {:error, :not_found}

        true ->
          Publishing.go_back(artifact, actor, number)
      end
    end)
  end

  defp write(scope, id, fun) do
    with {:ok, _, space, _} <- Policy.record(scope, :manage_artifacts, Artifact, id) do
      Log.write(space.id, fn ->
        with {:ok, actor, _} <- Policy.space(scope, :manage_artifacts, space.id),
             do: fun.(actor, Repo.get!(Artifact, id))
      end)
    end
  end
end
