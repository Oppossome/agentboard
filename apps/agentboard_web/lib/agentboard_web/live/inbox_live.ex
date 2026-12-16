defmodule AgentboardWeb.InboxLive do
  @moduledoc """
  The first page. It is empty until there are members and work.
  """
  use AgentboardWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, gettext("Inbox"))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} title={@page_title}>
      <:menu>
        <div class="mtop">
          <b>{gettext("Inbox")}</b>
          <span class="d">{gettext("From all your spaces")}</span>
        </div>
        <h4>{gettext("Needs you")}</h4>
        <.link id="menu-inbox-all" class="nav" patch={~p"/"} aria-current="page">
          <span>{gettext("All")}</span>
        </.link>
      </:menu>

      <p id="inbox-empty" class="empty">{gettext("Nothing needs you here.")}</p>

      <:foot>{gettext("You're up to date")}</:foot>
    </Layouts.app>
    """
  end

  # The menu links to this page, so the address can change without a new page.
  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}
end
