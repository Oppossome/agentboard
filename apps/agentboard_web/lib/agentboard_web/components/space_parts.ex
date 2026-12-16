defmodule AgentboardWeb.SpaceParts do
  @moduledoc "What every page of a space has in common."
  use AgentboardWeb, :html
  alias Agentboard.Chats.Chat
  alias Phoenix.LiveView

  attr :space, :map, required: true
  attr :chats, :list, required: true
  attr :rail, :map, required: true

  attr :current, :any,
    required: true,
    doc: "`:activity`, `:members`, `:rules` or the id of a chat"

  def space_menu(assigns) do
    ~H"""
    <div class="mtop">
      <b>{@space.name}</b>
      <span class="d">
        {gettext("%{access}, led by %{lead}", access: access(@space.access), lead: @space.lead.name)}
      </span>
    </div>
    <h4>
      {gettext("Chats")}
      <.link
        :if={@space.mine}
        id="new-chat"
        class="plus"
        navigate={~p"/spaces/#{@space.id}/chats/new"}
        aria-label={gettext("New chat")}
      >+</.link>
    </h4>
    <.nav
      :for={chat <- @chats}
      :if={!chat.archived_at}
      id={"menu-chat-#{chat.id}"}
      navigate={chat_path(@space, chat)}
      current={@current == chat.id}
      num={Map.get(@rail.unread, chat.id, 0)}
    >
      <span class="m" aria-hidden="true">#</span> {chat.name}
    </.nav>
    <h4>{gettext("Work")}</h4>
    <.tab space={@space} tab={:activity} current={@current} />
    <h4>{gettext("Team")}</h4>
    <.tab space={@space} tab={:members} current={@current} />
    <.tab space={@space} tab={:rules} current={@current} />
    """
  end

  attr :space, :map, required: true
  attr :tab, :atom, required: true
  attr :current, :any, required: true

  # Chats are pages of their own. Between these only the content changes.
  defp tab(assigns) do
    to = tab_path(assigns.space, assigns.tab)
    link = if is_atom(assigns.current) and assigns.current, do: [patch: to], else: [navigate: to]
    assigns = assign(assigns, :link, link)

    ~H"""
    <.nav id={"menu-#{@tab}"} current={@current == @tab} {@link}>{tab_name(@tab)}</.nav>
    """
  end

  defp tab_path(space, :activity), do: ~p"/spaces/#{space.id}/activity"
  defp tab_path(space, :members), do: ~p"/spaces/#{space.id}/members"
  defp tab_path(space, :rules), do: ~p"/spaces/#{space.id}/rules"

  @doc "Where a chat is. The address of the space itself opens General."
  def chat_path(space, chat) do
    if Chat.general?(chat),
      do: ~p"/spaces/#{space.id}",
      else: ~p"/spaces/#{space.id}/chats/#{chat.id}"
  end

  def tab_name(:activity), do: gettext("Activity")
  def tab_name(:members), do: gettext("Members")
  def tab_name(:rules), do: gettext("Rules")

  @doc "The same words for a space that is hidden, closed or never existed."
  def leave_hidden(socket) do
    socket
    |> LiveView.put_flash(:error, gettext("That space doesn't exist, or you can't see it."))
    |> LiveView.push_navigate(to: ~p"/spaces")
  end
end
