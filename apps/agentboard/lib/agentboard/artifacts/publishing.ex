defmodule Agentboard.Artifacts.Publishing do
  @moduledoc """
  How versions of artifacts get made. Other apps can't use this module. It expects to run
  inside `Agentboard.Events.Log`, after someone asked `Agentboard.Policy`, and returns what
  `Log.write/2` wants.
  """
  import Ecto.Changeset, only: [change: 2]
  alias Agentboard.Artifacts.{Artifact, Files, Version}
  alias Agentboard.Repo

  @most_versions 100

  @doc "A new artifact of an agent, for the issue or the chat that its run is about."
  def publish(space, agent, run, attrs, files) do
    about =
      if run.issue_id,
        do: %{issue_id: run.issue_id},
        else: %{chat_id: run.chat_id, message_number: run.message_number}

    artifact = struct!(%Artifact{space_id: space.id, member_id: agent.id, version: 1}, about)

    with {:ok, artifact} <- Repo.insert(Artifact.changeset(artifact, attrs)),
         :ok <- version(artifact, agent, files, %{run_id: run.id}),
         do: {:ok, artifact, event(agent, artifact, "artifact.published")}
  end

  @doc "The next version, with these files in place of all others."
  def change(artifact, agent, run, attrs, files, note) do
    with :ok <- if(artifact.version < @most_versions, do: :ok, else: {:error, :too_many}),
         changeset = Artifact.changeset(artifact, attrs),
         {:ok, artifact} <- Repo.update(change(changeset, version: artifact.version + 1)),
         :ok <- version(artifact, agent, files, %{run_id: run.id, note: note}),
         do: {:ok, artifact, event(agent, artifact, "artifact.edited", %{"note" => note})}
  end

  @doc "An older version as the next one, so nothing that happened gets lost."
  def go_back(artifact, actor, number) do
    old = Repo.get_by!(Version, artifact_id: artifact.id, number: number)
    artifact = artifact |> change(version: artifact.version + 1) |> Repo.update!()
    add_version(artifact, actor, old.size, %{from: number})
    # They are all there, so this needs no room.
    Files.copy(artifact.id, number, artifact.version)
    {:ok, artifact, event(actor, artifact, "artifact.went_back", %{"to" => number})}
  end

  defp version(artifact, by, files, more) do
    add_version(artifact, by, Files.size(files), more)
    Files.save(artifact.space_id, artifact.id, artifact.version, files)
  end

  defp add_version(artifact, by, size, more) do
    %Version{artifact_id: artifact.id, number: artifact.version, by_id: by.id, size: size}
    |> struct!(more)
    |> Repo.insert!()
  end

  @doc "It's in the history of the issue too."
  def event(actor, artifact, kind, body \\ %{}) do
    body =
      Map.merge(
        %{"title" => artifact.title, "artifact" => artifact.id, "version" => artifact.version},
        body
      )

    {actor.id, kind, body, [artifact.id, artifact.issue_id]}
  end
end
