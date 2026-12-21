defmodule AgentboardWeb.MeetingLive do
  @moduledoc """
  The form that calls a meeting. The meeting itself is a thread in a chat, so its own address
  leads there, see `AgentboardWeb.ChatLive`.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.MeetingParts, only: [meeting_path: 1, problem: 1]
  import AgentboardWeb.SpaceParts
  alias Agentboard.{Chats, Events, Issues, Meetings, Spaces}
  alias Agentboard.Members.{AgentRole, Member}
  alias AgentboardWeb.QuestionParts

  @impl true
  def mount(%{"id" => id} = params, _session, %{assigns: %{live_action: :new}} = socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)
    form = to_form(%{"members" => []}, as: :meeting)
    socket = socket |> assign(id: id, form: form) |> load()
    {:ok, if(socket.redirected, do: socket, else: start(socket, params))}
  end

  # The addresses that meetings had before they were threads, and those in old notifications.
  def mount(%{"id" => id} = params, _session, %{assigns: %{current_scope: scope}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, to} <- forward(scope, space, params["meeting"]) do
      {:ok, push_navigate(socket, to: to)}
    else
      {:error, :no_meeting} ->
        {:ok,
         socket
         |> put_flash(:error, gettext("That meeting doesn't exist."))
         |> push_navigate(to: ~p"/spaces/#{id}")}

      {:error, _} ->
        {:ok, leave_hidden(socket)}
    end
  end

  defp forward(_scope, space, nil), do: {:ok, ~p"/spaces/#{space.id}"}

  defp forward(scope, %{id: space_id}, id) do
    case Meetings.get(scope, id) do
      {:ok, %{meeting: %{space_id: ^space_id, message_number: nil, issue: %{number: number}}}} ->
        {:ok, ~p"/spaces/#{space_id}/board/#{number}"}

      {:ok, %{meeting: %{space_id: ^space_id, message_number: n} = meeting}} when n != nil ->
        {:ok, meeting_path(meeting)}

      _ ->
        {:error, :no_meeting}
    end
  end

  # Reads the space again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, able} <- Meetings.able(scope, id) do
      assign(socket, space: space, chats: chats, able: able)
    else
      {:error, :forbidden} -> push_navigate(socket, to: ~p"/spaces/#{id}")
      {:error, _} -> leave_hidden(socket)
    end
  end

  # The address says what it's about and where it will be.
  defp start(%{assigns: assigns} = socket, params) do
    chat = Enum.find(assigns.chats, hd(assigns.chats), &(&1.id == params["chat"]))

    assign(socket,
      page_title: "#{gettext("Call a meeting")} · #{assigns.space.name}",
      about: about(assigns, params["issue"]),
      chat: chat,
      at: if(chat.id == params["chat"], do: number_in(params["at"]))
    )
  end

  defp about(assigns, text) do
    with number when number != nil <- number_in(text),
         {:ok, %{issue: issue}} <- Issues.get(assigns.current_scope, assigns.id, number) do
      issue
    else
      _ -> nil
    end
  end

  # What someone types is kept here, so that news from others doesn't replace it.
  @impl true
  def handle_event("typing", %{"meeting" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :meeting))}

  def handle_event("call", %{"meeting" => params}, %{assigns: assigns} = socket) do
    attrs =
      Map.merge(params, %{
        "items" => String.split(params["items"] || "", "\n"),
        "issue" => assigns.about && assigns.about.id,
        "chat" => assigns.chat.id,
        "message" => assigns.at
      })

    case Meetings.call(assigns.current_scope, assigns.id, attrs) do
      {:ok, meeting} ->
        {:noreply, push_navigate(socket, to: meeting_path(meeting))}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:form, to_form(params, as: :meeting))
         |> put_flash(:error, problem(reason))}
    end
  end

  @impl true
  def handle_info({:agentboard, {:message, _, _}}, socket), do: {:noreply, socket}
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
      title={gettext("Call a meeting")}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={@chat.id} /></:menu>
      <.form for={@form} id="meeting-form" class="stack" phx-change="typing" phx-submit="call">
        <p :if={@about} id="meeting-about" class="box">
          {gettext("About")} <b>{@about.ref} {@about.title}</b>
          <span class="d">{gettext(
            "Agents leave it alone until the meeting is over, and then go on with its results."
          )}</span>
        </p>
        <p id="meeting-place" class="box">
          {if @at,
            do: gettext("It's in the thread that you came from, in %{chat}.", chat: @chat.name),
            else: gettext("It starts a thread in %{chat}.", chat: @chat.name)}
          <span class="d">{gettext("Everyone who can read the chat can read it and take part.")}</span>
        </p>
        <.input
          field={@form[:title]}
          label={gettext("What should it settle?")}
          maxlength="200"
          required
          phx-mounted={JS.focus()}
        />
        <.input
          field={@form[:why]}
          type="textarea"
          rows="2"
          label={gettext("Why can't messages settle it?")}
          maxlength="2000"
        />
        <div>
          <.input
            field={@form[:items]}
            type="textarea"
            rows="3"
            label={gettext("Agenda, one point per line")}
            required
          />
          <span class="d">{gettext("Each point ends with one result")}</span>
        </div>
        <fieldset>
          <legend>{gettext("Who should come?")}</legend>
          <label :for={m <- @able} class="come">
            <input
              type="checkbox"
              name="meeting[members][]"
              value={AgentRole.key(m)}
              checked={AgentRole.key(m) in List.wrap(@form.params["members"])}
            />
            <.who :if={is_struct(m, Member)} member={m} />{if is_struct(m, AgentRole),
              do: QuestionParts.name(m)}
          </label>
          <p :if={@able == []} class="m">{gettext("Nobody else is in this space yet.")}</p>
        </fieldset>
        <div class="acts">
          <.button id="call" variant="primary">{gettext("Call it now")}</.button>
          <.button navigate={back(assigns)}>{gettext("Cancel")}</.button>
        </div>
      </.form>
      <:foot>{gettext("A meeting is never a review. Work still gets its checks.")}</:foot>
    </Layouts.app>
    """
  end

  defp back(%{about: %{number: number}, space: space}),
    do: ~p"/spaces/#{space.id}/board/#{number}"

  defp back(%{at: nil, space: space, chat: chat}), do: chat_path(space, chat)
  defp back(%{at: at, space: space, chat: chat}), do: thread_path(space, chat, at)
end
