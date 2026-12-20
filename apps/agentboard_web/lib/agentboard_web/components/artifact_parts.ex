defmodule AgentboardWeb.ArtifactParts do
  @moduledoc "How the pages that agents publish look: a card that leads to one, and its frame."
  use AgentboardWeb, :html
  alias AgentboardWeb.ArtifactController

  def artifact_path(artifact, version),
    do: ~p"/spaces/#{artifact.space_id}/artifacts/#{artifact.id}?version=#{version}"

  attr :artifact, :map, required: true

  @doc "A card in a chat or an issue."
  def card(assigns) do
    ~H"""
    <.link
      id={"artifact-#{@artifact.id}"}
      class="ref"
      navigate={artifact_path(@artifact, @artifact.version)}
    >
      <span>
        <b>{@artifact.title}</b>
        <span class="d">
          {gettext("Artifact by %{name}, version %{version}",
            name: @artifact.member.name,
            version: @artifact.version
          )}
        </span>
      </span>
      <span class="m">{gettext("Open")}</span>
    </.link>
    """
  end

  attr :artifact, :map, required: true
  attr :version, :integer, required: true
  attr :scripts?, :boolean, required: true
  attr :scope, :map, required: true

  @doc """
  The page itself, under a bar that says whose it is. It's apart from agentboard, see
  `AgentboardWeb.ArtifactController`. It isn't loaded again before another version is asked
  for, because someone may be reading it or have sorted something in it.
  """
  def frame(assigns) do
    ~H"""
    <div class="art">
      <div class="artbar">
        <.face member={@artifact.member} />
        <span id="whose">
          <b>{gettext("Made by %{name}", name: @artifact.member.name)}</b>
          <span class="d">
            {if @scripts?,
              do: gettext("A page of its own, not part of agentboard"),
              else: gettext("Scripts are off in this space, so not everything may work")}
          </span>
        </span>
      </div>
      <div
        id={"frame-#{@artifact.id}-#{@version}-#{if @scripts?, do: "scripts", else: "plain"}"}
        class="artin"
        phx-update="ignore"
      >
        <iframe
          title={@artifact.title}
          src={ArtifactController.address(@scope, @artifact.id, @version)}
          sandbox={if @scripts?, do: "allow-scripts", else: ""}
          referrerpolicy="no-referrer"
        ></iframe>
      </div>
    </div>
    """
  end
end
