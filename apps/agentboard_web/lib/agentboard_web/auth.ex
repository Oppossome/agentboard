defmodule AgentboardWeb.Auth do
  @moduledoc """
  Who is logged in, for pages and for LiveViews. What they may do is decided in
  `agentboard`, never here.
  """
  use AgentboardWeb, :verified_routes
  use Gettext, backend: AgentboardWeb.Gettext
  import Phoenix.Controller
  import Plug.Conn
  alias Agentboard.{Accounts, Chats, Events, Inbox, Runs, Spaces}
  alias Phoenix.LiveView

  @doc "Puts the scope of the logged-in member in `current_scope`, or `nil`."
  def fetch_scope(conn, _opts) do
    assign(conn, :current_scope, Accounts.scope_for_session(get_session(conn, :session_token)))
  end

  @doc "Sends someone who isn't logged in to the login page, and back here afterwards."
  def require_member(%{assigns: %{current_scope: nil}} = conn, _opts) do
    conn = if conn.method == "GET", do: put_session(conn, :back, current_path(conn)), else: conn
    conn |> redirect(to: ~p"/login") |> halt()
  end

  def require_member(conn, _opts), do: conn

  @doc "Login pages are of no use to someone who is logged in."
  def require_nobody(%{assigns: %{current_scope: nil}} = conn, _opts), do: conn
  def require_nobody(conn, _opts), do: conn |> redirect(to: ~p"/") |> halt()

  @doc "Keeps a session in this browser, with a new cookie so that an earlier one is worth nothing."
  def log_in(conn, token) do
    back = get_session(conn, :back)

    conn
    |> forget()
    |> put_session(:session_token, token)
    |> put_session(:live_socket_id, socket_id(Accounts.scope_for_session(token).session_id))
    |> redirect(to: back || ~p"/")
  end

  def log_out(conn) do
    if scope = conn.assigns.current_scope do
      Accounts.log_out(scope)
      close_pages([scope.session_id])
    end

    conn |> forget() |> redirect(to: ~p"/login")
  end

  defp forget(conn) do
    delete_csrf_token()
    conn |> configure_session(renew: true) |> clear_session()
  end

  @doc "Closes every page that is open in these sessions, after they ended."
  def close_pages(session_ids) do
    for id <- session_ids, do: AgentboardWeb.Endpoint.broadcast(socket_id(id), "disconnect", %{})
    :ok
  end

  defp socket_id(session_id), do: "session:" <> session_id

  @doc """
  For every LiveView of someone who is logged in. Keeps `rail` up to date:

    * `spaces` - those the member is in, with how much is new in each
    * `unread` - the same for each chat, by its id
    * `inbox` - what needs the member, and `asked`, what waits for others. See
      `Agentboard.Inbox.read/1`
    * `running` - how many agents are running

  Pages get `{:agentboard, message}` as well, to read again what they show, except for
  `:unread_changed` and `:messages_changed`, which change nothing else, `:runs_changed`,
  which only the pages about agents at work need, and `{:message, space_id, number}`, which
  only chats do.
  """
  def on_mount(:member, _params, session, socket) do
    case Accounts.scope_for_session(session["session_token"]) do
      nil ->
        {:halt, LiveView.redirect(socket, to: ~p"/login")}

      scope ->
        if LiveView.connected?(socket) do
          Events.subscribe(scope)
          Runs.subscribe(scope)
        end

        {:cont,
         socket
         |> Phoenix.Component.assign(current_scope: scope, rail: rail(scope))
         |> LiveView.attach_hook(:rail, :handle_info, &refresh_rail/2)}
    end
  end

  defp refresh_rail({:agentboard, message}, socket)
       when message in [:organisation_changed, :unread_changed] do
    rail = rail(socket.assigns.current_scope)
    socket = Phoenix.Component.assign(socket, :rail, rail)
    {if(message == :unread_changed, do: :halt, else: :cont), socket}
  end

  defp refresh_rail({:agentboard, :messages_changed}, socket) do
    %{current_scope: scope, rail: rail} = socket.assigns
    inbox = %{rail.inbox | mentions: Chats.mentions(scope)}
    rail = with_unread(%{rail | inbox: inbox}, scope)
    {:halt, Phoenix.Component.assign(socket, :rail, rail)}
  end

  defp refresh_rail({:agentboard, :runs_changed}, socket) do
    %{current_scope: scope, rail: rail} = socket.assigns
    rail = %{rail | running: Runs.running(scope)}
    here? = socket.view in [AgentboardWeb.RunningLive, AgentboardWeb.HandoversLive]
    {if(here?, do: :cont, else: :halt), Phoenix.Component.assign(socket, :rail, rail)}
  end

  defp refresh_rail({:agentboard, {:message, _, _}}, socket),
    do: {if(socket.view == AgentboardWeb.ChatLive, do: :cont, else: :halt), socket}

  defp refresh_rail(_message, socket), do: {:cont, socket}

  defp rail(scope) do
    {inbox, asked} = Inbox.read(scope)

    with_unread(
      %{spaces: Spaces.mine(scope), running: Runs.running(scope), inbox: inbox, asked: asked},
      scope
    )
  end

  # How many messages are new, in each chat and in each space.
  defp with_unread(rail, scope) do
    unread = Chats.unread(scope)
    in_space = Enum.group_by(unread, & &1.space_id, & &1.count)
    spaces = for s <- rail.spaces, do: %{s | unread: Enum.sum(Map.get(in_space, s.id, []))}
    Map.merge(rail, %{spaces: spaces, unread: Map.new(unread, &{&1.chat_id, &1.count})})
  end

  @doc """
  For a page whose address is a secret until it's used: gives it a title, and keeps it out of
  caches and other sites.
  """
  def secret_page(conn, title) do
    conn
    |> assign(:page_title, title)
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  @doc "The address someone connects from, as text."
  def ip(conn), do: conn.remote_ip |> :inet.ntoa() |> to_string()

  @doc "How long to wait, in words."
  def wait_message(seconds) when seconds < 60,
    do:
      ngettext(
        "Too many tries. Wait a second.",
        "Too many tries. Wait %{count} seconds.",
        seconds
      )

  def wait_message(seconds) do
    ngettext(
      "Too many tries. Wait a minute.",
      "Too many tries. Wait %{count} minutes.",
      ceil(seconds / 60)
    )
  end

  @doc """
  The level to log a request at. The address of an account link is a secret, and so is the one
  of a file of an artifact, so they're never logged.
  """
  def log_level(%{path_info: [first | _]}) when first in ["link", "artifacts"], do: false
  def log_level(_conn), do: :info
end
