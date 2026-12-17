defmodule AgentboardWeb.EpicLive do
  @moduledoc "A new epic in a space, and changing or finishing one."
  use AgentboardWeb, :live_view
  import AgentboardWeb.SpaceParts
  alias Agentboard.{Chats, Epics, Issues, Spaces}

  @impl true
  def mount(params, _session, socket) do
    socket = socket |> assign(id: params["id"], epic_id: params["epic"]) |> load()

    {:ok,
     if(socket.redirected, do: socket, else: assign(socket, :form, first(socket.assigns.epic)))}
  end

  defp first(nil), do: to_form(%{}, as: :epic)

  defp first(epic),
    do: to_form(%{"name" => epic.name, "goal" => epic.goal, "lead" => epic.lead_id}, as: :epic)

  # Only for those whose role allows it. Everyone else goes back to the board.
  defp load(%{assigns: %{current_scope: scope, id: id} = assigns} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, workers} <- Issues.workers(scope, id),
         {:ok, epics} <- Epics.list(scope, id) do
      epic = Enum.find(epics, &(&1.id == assigns.epic_id))

      if :work in space.may and (epic || assigns.live_action == :new) do
        assign(socket,
          page_title:
            if(epic, do: gettext("Change %{epic}", epic: epic.name), else: gettext("New epic")),
          space: space,
          chats: chats,
          epic: epic,
          people: for(%{kind: :person} = w <- workers, do: {w.name, w.id})
        )
      else
        push_navigate(socket, to: ~p"/spaces/#{space.id}/board")
      end
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  # What someone types is kept here, so that news from others doesn't replace it.
  @impl true
  def handle_event("typing", %{"epic" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :epic))}

  def handle_event("save", %{"epic" => params}, %{assigns: assigns} = socket) do
    result =
      if assigns.epic,
        do: Epics.change(assigns.current_scope, assigns.epic.id, params),
        else: Epics.create(assigns.current_scope, assigns.id, params)

    case result do
      {:ok, epic} ->
        message =
          if assigns.epic,
            do: gettext("Saved"),
            else: gettext("Started %{epic}. Add its first issue.", epic: epic.name)

        {:noreply, to_board(socket, message, epic)}

      {:error, %Ecto.Changeset{} = changeset} ->
        form = to_form(changeset, as: :epic, action: :save)
        {:noreply, assign(socket, :form, %{form | params: params})}

      {:error, _} ->
        failed(socket)
    end
  end

  def handle_event("finish", _, socket),
    do: finish(socket, &Epics.finish/2, &gettext("Finished %{epic}", epic: &1.name))

  def handle_event("reopen", _, socket),
    do: finish(socket, &Epics.reopen/2, &gettext("%{epic} goes on", epic: &1.name))

  defp finish(%{assigns: assigns} = socket, change, message) do
    case change.(assigns.current_scope, assigns.epic.id) do
      {:ok, epic} -> {:noreply, to_board(socket, message.(epic), epic)}
      {:error, _} -> failed(socket)
    end
  end

  defp to_board(socket, message, epic) do
    socket
    |> put_flash(:info, message)
    |> push_navigate(to: ~p"/spaces/#{epic.space_id}/board?epic=#{epic.id}")
  end

  defp failed(socket),
    do: {:noreply, socket |> put_flash(:error, gettext("That didn't work. Try again.")) |> load()}

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={@page_title}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:board} /></:menu>

      <.form for={@form} id="epic-form" class="stack" phx-change="typing" phx-submit="save">
        <.input field={@form[:name]} label={gettext("Name")} maxlength="100" required />
        <.input
          field={@form[:goal]}
          type="textarea"
          rows="3"
          maxlength="2000"
          label={gettext("What will be true when it's finished?")}
        />
        <.input
          :if={@epic}
          field={@form[:lead]}
          type="select"
          label={gettext("Who leads it?")}
          options={@people}
        />
        <div class="acts">
          <.button id="save-epic" variant="primary">
            {if @epic, do: gettext("Save"), else: gettext("Create epic")}
          </.button>
          <.button navigate={~p"/spaces/#{@space.id}/board" <> if(@epic, do: "?epic=#{@epic.id}", else: "")}>
            {gettext("Cancel")}
          </.button>
        </div>
      </.form>

      <div :if={@epic}>
        <h4>{if @epic.finished_at, do: gettext("It's finished"), else: gettext("Is it reached?")}</h4>
        <.button :if={!@epic.finished_at} id="finish-epic" phx-click="finish">{gettext("Finish epic")}</.button>
        <.button :if={@epic.finished_at} id="reopen-epic" phx-click="reopen">{gettext("Open it again")}</.button>
        <p :if={!@epic.finished_at && @epic.all > @epic.done} class="m under">
          {ngettext(
            "1 issue isn't done yet. It stays on the board.",
            "%{count} issues aren't done yet. They stay on the board.",
            @epic.all - @epic.done
          )}
        </p>
      </div>

      <:foot>{gettext("An epic is a goal that several issues serve")}</:foot>
    </Layouts.app>
    """
  end
end
