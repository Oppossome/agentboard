defmodule AgentboardWeb.ChatFormLive do
  @moduledoc "A new chat in a space, and changing one or putting it away."
  use AgentboardWeb, :live_view
  import AgentboardWeb.SpaceParts
  alias Agentboard.{Chats, Spaces}
  alias Agentboard.Chats.Chat

  @impl true
  def mount(params, _session, socket) do
    socket = socket |> assign(id: params["id"], chat_id: params["chat"]) |> load()

    {:ok,
     if(socket.redirected,
       do: socket,
       else: assign(socket, :form, first_form(socket.assigns.chat || %Chat{}))
     )}
  end

  defp first_form(chat) do
    to_form(
      %{"name" => chat.name, "purpose" => chat.purpose, "speak_up" => chat.speak_up},
      as: :chat
    )
  end

  # Only for those whose role allows it. Everyone else goes back to where they can be.
  defp load(%{assigns: %{current_scope: scope, id: id, chat_id: chat_id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, chats} <- Chats.list(scope, id) do
      chat = Enum.find(chats, &(&1.id == chat_id))

      if :arrange_chats in space.may and (chat || socket.assigns.live_action == :new) do
        title =
          if chat, do: gettext("Change %{chat}", chat: chat.name), else: gettext("New chat")

        assign(socket, page_title: title, space: space, chats: chats, chat: chat)
      else
        push_navigate(socket, to: ~p"/spaces/#{space.id}")
      end
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  @impl true
  def handle_event("save", %{"chat" => params}, %{assigns: assigns} = socket) do
    result =
      if assigns.chat,
        do: Chats.change(assigns.current_scope, assigns.chat.id, params),
        else: Chats.create(assigns.current_scope, assigns.id, params)

    case result do
      {:ok, chat} ->
        done(socket, chat, gettext("Saved. Everyone in the space can see it."))

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :chat, action: :save))}

      {:error, _} ->
        failed(socket)
    end
  end

  def handle_event("archive", _params, %{assigns: %{chat: %Chat{} = chat} = assigns} = socket) do
    case Chats.archive(assigns.current_scope, chat.id) do
      {:ok, chat} ->
        message =
          gettext("Archived %{chat}. Nothing is lost, and you can bring it back from New chat.",
            chat: chat.name
          )

        {:noreply,
         socket |> put_flash(:info, message) |> push_navigate(to: ~p"/spaces/#{assigns.id}")}

      {:error, :meeting_open} ->
        message = gettext("A meeting is open here. End it first, and then archive the chat.")
        {:noreply, put_flash(socket, :error, message)}

      {:error, _} ->
        failed(socket)
    end
  end

  def handle_event("bring-back", %{"chat" => id}, socket) do
    case Chats.bring_back(socket.assigns.current_scope, id) do
      {:ok, chat} -> done(socket, chat, gettext("%{chat} is back", chat: chat.name))
      {:error, _} -> failed(socket)
    end
  end

  defp done(socket, chat, message) do
    {:noreply,
     socket
     |> put_flash(:info, message)
     |> push_navigate(to: chat_path(socket.assigns.space, chat))}
  end

  defp failed(socket), do: {:noreply, socket |> refused() |> load()}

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
      <:menu>
        <.space_menu space={@space} chats={@chats} rail={@rail} current={@chat && @chat.id} />
      </:menu>

      <.form for={@form} id="chat-form" class="stack" phx-submit="save">
        <div>
          <.input
            field={@form[:name]}
            label={gettext("Name")}
            maxlength="24"
            required
            readonly={general?(@chat)}
          />
          <span :if={general?(@chat)} class="d">
            {gettext("Every space has a General chat, so its name stays")}
          </span>
        </div>
        <.input field={@form[:purpose]} label={gettext("What is it for?")} maxlength="120" />
        <div>
          <.input
            field={@form[:speak_up]}
            type="checkbox"
            label={gettext("Agents may speak up here")}
          />
          <span class="d">
            {gettext("If not, they only answer when mentioned. Reading along costs money.")}
          </span>
        </div>
        <div class="acts">
          <.button id="save-chat" variant="primary">
            {if @chat, do: gettext("Save"), else: gettext("Create chat")}
          </.button>
          <.button navigate={if @chat, do: chat_path(@space, @chat), else: ~p"/spaces/#{@space.id}"}>
            {gettext("Cancel")}
          </.button>
        </div>
      </.form>

      <div :if={@chat && !general?(@chat) && !@chat.archived_at}>
        <h4>{gettext("No longer needed?")}</h4>
        <.button id="archive-chat" phx-click="archive">{gettext("Archive this chat")}</.button>
      </div>

      <div :if={!@chat && Enum.any?(@chats, & &1.archived_at)} id="archived">
        <h4>{gettext("Archived")}</h4>
        <div :for={c <- @chats} :if={c.archived_at} class="line">
          <.link navigate={chat_path(@space, c)}>{c.name}</.link>
          <.button
            id={"bring-back-#{c.id}"}
            class="btn small"
            phx-click="bring-back"
            phx-value-chat={c.id}
          >
            {gettext("Bring back")}
          </.button>
        </div>
      </div>

      <:foot>{gettext("Everyone in the space can read every chat")}</:foot>
    </Layouts.app>
    """
  end

  defp general?(nil), do: false
  defp general?(chat), do: Chat.general?(chat)
end
