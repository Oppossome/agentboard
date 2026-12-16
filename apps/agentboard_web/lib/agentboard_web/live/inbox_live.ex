defmodule AgentboardWeb.InboxLive do
  @moduledoc """
  What needs you, from all your spaces. For now that is who mentions you, and who asks to
  join them. What is here comes with the rail, see `AgentboardWeb.Auth`.
  """
  use AgentboardWeb, :live_view
  alias Agentboard.Spaces

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, gettext("Inbox"))}
  end

  # The menu links to this page, so the address can change without a new page.
  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("let-in", %{"space" => space_id, "member" => member_id}, socket) do
    socket =
      case Spaces.let_in(socket.assigns.current_scope, space_id, member_id) do
        {:ok, member} -> put_flash(socket, :info, gettext("%{name} is in now", name: member.name))
        {:error, _} -> put_flash(socket, :error, gettext("That isn't waiting any more."))
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    %{requests: requests, mentions: mentions} = assigns.rail.inbox
    count = length(requests) + length(mentions)
    assigns = assign(assigns, requests: requests, mentions: mentions, count: count)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:inbox}
      title={@page_title}
    >
      <:menu>
        <div class="mtop">
          <b>{gettext("Inbox")}</b>
          <span class="d">{gettext("From all your spaces")}</span>
        </div>
        <h4>{gettext("Needs you")}</h4>
        <.nav id="menu-inbox-all" patch={~p"/"} current num={@count}>
          {gettext("All")}
        </.nav>
      </:menu>

      <p :if={@count == 0} id="inbox-empty" class="empty">{gettext("Nothing needs you here.")}</p>
      <h4 :if={@requests != []}>{gettext("Someone is waiting")}</h4>
      <button
        :for={r <- @requests}
        id={"request-#{r.space_id}-#{r.member.id}"}
        type="button"
        class="row"
        phx-click="let-in"
        phx-value-space={r.space_id}
        phx-value-member={r.member.id}
      >
        <.face member={r.member} />
        <span>
          <b>{gettext("%{name} asks to join %{space}", name: r.member.name, space: r.space)}</b>
          <span class="d">{r.member.job}</span>
        </span>
        <span class="m">{gettext("Let in")}</span>
      </button>

      <h4 :if={@mentions != []}>{gettext("When you have time")}</h4>
      <.link
        :for={m <- @mentions}
        id={"mention-#{m.chat.space_id}-#{m.message.number}"}
        class="row"
        navigate={~p"/spaces/#{m.chat.space_id}/chats/#{m.chat.id}?at=#{m.message.number}"}
      >
        <.face member={m.member} />
        <span>
          <b class="one">{m.message.body["text"]}</b>
          <span class="d">
            {gettext("Mention from %{name} in %{space}, %{chat}",
              name: m.member.name,
              space: m.space,
              chat: m.chat.name
            )}
          </span>
        </span>
        <.time id={"mention-#{m.chat.space_id}-#{m.message.number}-at"} at={m.message.at} />
      </.link>

      <:foot :if={@count == 0}>{gettext("You're up to date")}</:foot>
      <:foot :if={@count > 0}>
        {ngettext("1 thing needs you", "%{count} things need you", @count)}
      </:foot>
    </Layouts.app>
    """
  end
end
