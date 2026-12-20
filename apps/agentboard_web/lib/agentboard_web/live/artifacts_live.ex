defmodule AgentboardWeb.ArtifactsLive do
  @moduledoc "The pages that agents published in a space, and one of them."
  use AgentboardWeb, :live_view
  import AgentboardWeb.{ArtifactParts, SpaceParts}
  alias Agentboard.{Artifacts, Chats, Events, Spaces}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)
    {:ok, assign(socket, id: id, open: nil, version: nil, sure?: false)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = socket |> assign(:sure?, false) |> load()

    cond do
      socket.redirected ->
        {:noreply, socket}

      socket.assigns.live_action == :list ->
        title = "#{gettext("Artifacts")} · #{socket.assigns.space.name}"
        {:noreply, assign(socket, open: nil, version: nil, page_title: title)}

      true ->
        {:noreply, open(socket, params)}
    end
  end

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, {settings, _}} <- Spaces.settings(scope, id),
         {:ok, artifacts} <- Artifacts.list(scope, id),
         {:ok, removed} <- removed(scope, space) do
      assign(socket,
        space: space,
        chats: chats,
        scripts?: settings.scripts,
        artifacts: artifacts,
        removed: removed
      )
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  defp removed(scope, space) do
    if :manage_artifacts in space.may, do: Artifacts.removed(scope, space.id), else: {:ok, []}
  end

  defp open(%{assigns: assigns} = socket, %{"artifact" => id} = params) do
    case Artifacts.get(assigns.current_scope, id) do
      {:ok, %{space_id: space} = artifact} when space == assigns.id ->
        version = Enum.find(artifact.versions, &("#{&1.number}" == params["version"]))

        socket =
          assign(socket,
            open: artifact,
            version: if(version, do: version.number, else: artifact.version),
            page_title: "#{artifact.title} · #{assigns.space.name}"
          )

        # With the version in the address, the same one is there after a bad connection.
        if connected?(socket) and version == nil,
          do: push_patch(socket, to: artifact_path(artifact, artifact.version), replace: true),
          else: socket

      _ ->
        socket
        |> put_flash(:error, gettext("That artifact doesn't exist."))
        |> push_navigate(to: ~p"/spaces/#{assigns.id}/artifacts")
    end
  end

  @impl true
  def handle_event("version", %{"version" => number}, %{assigns: assigns} = socket),
    do: {:noreply, push_patch(socket, to: artifact_path(assigns.open, number))}

  def handle_event("sure", params, socket),
    do: {:noreply, assign(socket, :sure?, params["on"] == "true")}

  def handle_event("remove", _, socket) do
    act(
      socket,
      &Artifacts.remove(&1, &2),
      gettext("Removed. Nobody can open it now, agents included.")
    )
  end

  def handle_event("bring-back", _, socket),
    do: act(socket, &Artifacts.bring_back(&1, &2), gettext("It's back"))

  # `newest` is the one that was there when they looked.
  def handle_event("go-back", %{"newest" => newest}, %{assigns: %{version: version}} = socket) do
    result =
      Artifacts.go_back(
        socket.assigns.current_scope,
        socket.assigns.open.id,
        version,
        String.to_integer(newest)
      )

    case result do
      {:ok, artifact} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("This is the newest one again"))
         |> push_patch(to: artifact_path(artifact, artifact.version))}

      {:error, reason} ->
        {:noreply, socket |> refused(problem(reason)) |> again()}
    end
  end

  defp act(socket, fun, said) do
    case fun.(socket.assigns.current_scope, socket.assigns.open.id) do
      {:ok, _} ->
        {:noreply, socket |> assign(:sure?, false) |> put_flash(:info, said) |> again()}

      {:error, reason} ->
        {:noreply, socket |> refused(problem(reason)) |> again()}
    end
  end

  defp problem(:changed), do: gettext("There's a newer version since. Look at that one first.")
  defp problem(:full), do: gettext("The space has no room for it. Remove another one first.")
  defp problem(_), do: nil

  @impl true
  def handle_info({:agentboard, {:message, _, _}}, socket), do: {:noreply, socket}
  def handle_info({:agentboard, _}, socket), do: {:noreply, again(socket)}

  # What is new, with the same version open as before.
  defp again(socket) do
    socket = load(socket)
    %{open: open} = assigns = socket.assigns

    if socket.redirected || open == nil do
      socket
    else
      case Artifacts.get(assigns.current_scope, open.id) do
        {:ok, artifact} -> assign(socket, :open, artifact)
        {:error, _} -> push_patch(socket, to: ~p"/spaces/#{assigns.id}/artifacts")
      end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={tab_name(:artifacts)}
      flush
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:artifacts} /></:menu>

      <div class="split">
        <nav id="artifacts" class="list" aria-label={gettext("Artifacts")}>
          <p :if={@artifacts == []} id="no-artifacts" class="empty">{gettext("Nothing here yet.")}</p>
          <.item :for={a <- @artifacts} artifact={a} open={@open} />
          <details :if={@removed != []} id="removed" phx-mounted={JS.ignore_attributes("open")}>
            <summary>{gettext("Removed")}</summary>
            <.item :for={a <- @removed} artifact={a} open={@open} />
          </details>
        </nav>
        <div class="read wide">
          <p :if={!@open} class="m">
            {gettext(
              "Pages that agents made, such as reports, charts or designs to click through. Agents publish them while they work on an issue or answer in a chat."
            )}
          </p>
          <.artifact
            :if={@open}
            artifact={@open}
            version={@version}
            scripts?={@scripts?}
            sure?={@sure?}
            space={@space}
            scope={@current_scope}
          />
        </div>
      </div>

      <:foot>{ngettext("1 artifact", "%{count} artifacts", length(@artifacts))}</:foot>
    </Layouts.app>
    """
  end

  attr :artifact, :map, required: true
  attr :open, :any, required: true

  defp item(assigns) do
    ~H"""
    <.link
      id={"pick-#{@artifact.id}"}
      class="pick"
      patch={artifact_path(@artifact, @artifact.version)}
      aria-current={@open && @open.id == @artifact.id && "true"}
    >
      <.face member={@artifact.member} />
      <span>
        <b>{@artifact.title}</b>
        <span class="d">{@artifact.about}</span>
      </span>
    </.link>
    """
  end

  attr :artifact, :map, required: true
  attr :version, :integer, required: true
  attr :scripts?, :boolean, required: true
  attr :sure?, :boolean, required: true
  attr :space, :map, required: true
  attr :scope, :map, required: true

  defp artifact(%{artifact: %{removed_at: at}} = assigns) when at != nil do
    ~H"""
    <div id="open-artifact">
      <h3>{@artifact.title}</h3>
      <div id="gone" class="box">
        <b>{gettext("%{name} removed this artifact.", name: @artifact.removed_by.name)}</b>
        <p>{gettext("Nobody can open it now, agents included.")}</p>
        <div :if={:manage_artifacts in @space.may} class="acts">
          <.button id="bring-back" class="btn small" phx-click="bring-back">{gettext("Bring it back")}</.button>
        </div>
      </div>
    </div>
    """
  end

  defp artifact(assigns) do
    shown = Enum.find(assigns.artifact.versions, &(&1.number == assigns.version))

    assigns =
      assign(assigns, shown: shown, manage?: :manage_artifacts in assigns.space.may)

    ~H"""
    <div id="open-artifact">
      <%!-- What comes and goes is all in here. A browser loads a frame again when it has to make
      room for something beside it. --%>
      <div>
        <h3>{@artifact.title}</h3>
        <p :if={@artifact.about != ""} class="m">{@artifact.about}</p>
        <div class="arthead">
          <.pick
            id="version"
            event="version"
            name="version"
            saved={@version}
            options={for v <- @artifact.versions, do: {version_name(v, @artifact), v.number}}
            label={gettext("Version")}
          />
          <span id="shown" class="m">{@shown.by.name}</span>
          <.time id={"made-#{@artifact.id}-#{@version}"} at={@shown.inserted_at} />
          <.link
            :if={@artifact.issue}
            id="for-issue"
            class="link"
            navigate={~p"/spaces/#{@space.id}/board/#{@artifact.issue.number}"}
          >{@artifact.issue.ref} {@artifact.issue.title}</.link>
          <.link
            :if={@artifact.chat_id}
            id="for-message"
            class="link"
            navigate={
              ~p"/spaces/#{@space.id}/chats/#{@artifact.chat_id}?at=#{@artifact.message_number}"
            }
          >{gettext("The message it was made for")}</.link>
          <.button
            :if={@manage? && !@sure?}
            id="removing"
            class="btn small"
            phx-click="sure"
            phx-value-on="true"
          >{gettext("Remove…")}</.button>
        </div>
        <.confirm
          :if={@manage? && @sure?}
          id="confirm-remove"
          title={gettext("Remove this artifact?")}
          event="remove"
          yes={gettext("Remove it")}
        >
          {gettext("It stops opening at once, for everyone and for agents. You can bring it back.")}
        </.confirm>
        <div :if={@version < @artifact.version} id="newer" class="artnew">
          <span>{gettext("There's a newer version.")}</span>
          <.button
            id="show-newest"
            class="btn small primary"
            patch={artifact_path(@artifact, @artifact.version)}
          >{gettext("Show it")}</.button>
          <.button
            :if={@manage?}
            id="go-back"
            class="btn small"
            phx-click="go-back"
            phx-value-newest={@artifact.version}
          >{gettext("Go back to this one")}</.button>
        </div>
      </div>
      <.frame artifact={@artifact} version={@version} scripts?={@scripts?} scope={@scope} />
    </div>
    """
  end

  defp version_name(version, artifact) do
    name =
      if version.number == artifact.version,
        do: gettext("Version %{number}, the newest", number: version.number),
        else: gettext("Version %{number}", number: version.number)

    cond do
      version.from -> name <> ": " <> gettext("back to version %{number}", number: version.from)
      version.note != "" -> name <> ": " <> String.slice(version.note, 0, 80)
      true -> name
    end
  end
end
