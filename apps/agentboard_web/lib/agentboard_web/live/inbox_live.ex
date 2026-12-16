defmodule AgentboardWeb.InboxLive do
  @moduledoc "What needs you, from all your spaces. For now that is who asks to join them."
  use AgentboardWeb, :live_view
  alias Agentboard.Spaces

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, gettext("Inbox")) |> load()}
  end

  defp load(socket), do: assign(socket, :requests, Spaces.requests(socket.assigns.current_scope))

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

    {:noreply, load(socket)}
  end

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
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
        <.nav id="menu-inbox-all" patch={~p"/"} current num={length(@requests)}>
          {gettext("All")}
        </.nav>
      </:menu>

      <p :if={@requests == []} id="inbox-empty" class="empty">{gettext("Nothing needs you here.")}</p>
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

      <:foot :if={@requests == []}>{gettext("You're up to date")}</:foot>
      <:foot :if={@requests != []}>
        {ngettext("1 thing needs you", "%{count} things need you", length(@requests))}
      </:foot>
    </Layouts.app>
    """
  end
end
