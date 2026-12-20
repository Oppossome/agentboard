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
    doc:
      "`:board`, `:knowledge`, `:artifacts`, `:between`, `:activity`, `:members`, `:roles`, `:workflow`, `:rules` or the id of a chat"

  def space_menu(assigns) do
    %{rail: %{inbox: inbox}, space: %{id: id}} = assigns
    waiting = Enum.count(inbox.reviews, &(&1.space_id == id))
    # The meetings that this member is invited to, by their chat.
    invited = for %{state: :open} = m <- inbox.meetings, do: m.chat_id
    proposed = Enum.count(inbox.knowledge, &(&1.space_id == id))

    assigns =
      assign(assigns, waiting: waiting, invited: Enum.frequencies(invited), proposed: proposed)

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
        :if={:arrange_chats in @space.may}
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
      num={max(Map.get(@rail.unread, chat.id, 0), Map.get(@invited, chat.id, 0))}
    >
      <span class="m" aria-hidden="true">#</span> {chat.name}
    </.nav>
    <.tab space={@space} tab={:between} current={@current} />
    <h4>{gettext("Work")}</h4>
    <.tab space={@space} tab={:board} current={@current} num={@waiting} />
    <.tab space={@space} tab={:knowledge} current={@current} num={@proposed} />
    <.tab space={@space} tab={:artifacts} current={@current} />
    <.tab space={@space} tab={:activity} current={@current} />
    <h4>{gettext("Team")}</h4>
    <.tab space={@space} tab={:members} current={@current} />
    <.tab space={@space} tab={:roles} current={@current} />
    <.tab space={@space} tab={:workflow} current={@current} />
    <.tab space={@space} tab={:rules} current={@current} />
    """
  end

  attr :space, :map, required: true
  attr :tab, :atom, required: true
  attr :current, :any, required: true
  attr :num, :integer, default: 0

  # These are one page. Between them only the content changes.
  @same_page [:activity, :members, :roles, :rules]

  defp tab(assigns) do
    to = tab_path(assigns.space, assigns.tab)
    same? = assigns.tab in @same_page and assigns.current in @same_page
    assigns = assign(assigns, :link, if(same?, do: [patch: to], else: [navigate: to]))

    ~H"""
    <.nav id={"menu-#{@tab}"} current={@current == @tab} num={@num} {@link}>{tab_name(@tab)}</.nav>
    """
  end

  defp tab_path(space, :board), do: ~p"/spaces/#{space.id}/board"
  defp tab_path(space, :knowledge), do: ~p"/spaces/#{space.id}/knowledge"
  defp tab_path(space, :artifacts), do: ~p"/spaces/#{space.id}/artifacts"
  defp tab_path(space, :between), do: ~p"/spaces/#{space.id}/between"
  defp tab_path(space, :workflow), do: ~p"/spaces/#{space.id}/workflow"
  defp tab_path(space, :activity), do: ~p"/spaces/#{space.id}/activity"
  defp tab_path(space, :members), do: ~p"/spaces/#{space.id}/members"
  defp tab_path(space, :roles), do: ~p"/spaces/#{space.id}/roles"
  defp tab_path(space, :rules), do: ~p"/spaces/#{space.id}/rules"

  @doc "Where a chat is. The address of the space itself opens General."
  def chat_path(space, chat) do
    if Chat.general?(chat),
      do: ~p"/spaces/#{space.id}",
      else: ~p"/spaces/#{space.id}/chats/#{chat.id}"
  end

  @doc "The chat, or the thread of a message beside it."
  def thread_path(space, chat, nil), do: ~p"/spaces/#{space.id}/chats/#{chat.id}"
  def thread_path(space, chat, number), do: ~p"/spaces/#{space.id}/chats/#{chat.id}?at=#{number}"

  @numbers 1..0x7FFFFFFFFFFFFFFF

  @doc "The numbers that an event or an issue can have."
  def numbers, do: @numbers

  @doc "Such a number in what a browser sent, or `nil`."
  def number_in(text) do
    case text && Integer.parse(text) do
      {n, ""} when n in @numbers -> n
      _ -> nil
    end
  end

  def tab_name(:board), do: gettext("Board")
  def tab_name(:knowledge), do: gettext("Knowledge")
  def tab_name(:artifacts), do: gettext("Artifacts")
  def tab_name(:between), do: gettext("Between agents")
  def tab_name(:workflow), do: gettext("Workflow")
  def tab_name(:activity), do: gettext("Activity")
  def tab_name(:members), do: gettext("Members")
  def tab_name(:roles), do: gettext("Roles")
  def tab_name(:rules), do: gettext("Rules")

  @doc "The same words for a space that is hidden, closed or never existed."
  def leave_hidden(%{redirected: to} = socket) when to != nil, do: socket

  def leave_hidden(socket) do
    socket
    |> LiveView.put_flash(:error, gettext("That space doesn't exist, or you can't see it."))
    |> LiveView.push_navigate(to: ~p"/spaces")
  end
end
