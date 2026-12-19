defmodule AgentboardWeb.Layouts do
  @moduledoc """
  The frame around every page: the rail on the left, the menu beside it, and
  the page with its header and footer. The names of the classes are the ones in
  `docs/mockup/app.css`.
  """
  use AgentboardWeb, :html
  alias Agentboard.Inbox
  alias AgentboardWeb.InboxParts

  embed_templates "layouts/*"

  @doc """
  Renders a page inside the app's frame.

  ## Examples

      <Layouts.app flash={@flash} current_scope={@current_scope} rail={@rail} here={:inbox} title="Inbox">
        <:menu>...</:menu>
        <p>Content</p>
        <:foot>You're up to date</:foot>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map, required: true, doc: "who is logged in"
  attr :rail, :map, required: true, doc: "see `AgentboardWeb.Auth.on_mount/4`"

  attr :here, :any,
    required: true,
    doc: "what is open: `:inbox`, `:people`, `:spaces`, `:running`, `:account` or a space's id"

  attr :title, :string, required: true, doc: "the heading of the page"
  attr :crumb, :string, default: nil, doc: "what comes before the heading"
  attr :sub, :string, default: nil, doc: "a few words after the heading"

  attr :flush, :boolean,
    default: false,
    doc: "whether the page fills everything and scrolls by itself"

  slot :menu, required: true, doc: "what is in the menu beside the rail"
  slot :actions, doc: "buttons beside the heading"
  slot :inner_block, required: true
  slot :foot, doc: "one line below the page"
  slot :panel, doc: "details beside the page. On a small screen they cover it"

  def app(assigns) do
    ~H"""
    <div id="app" class={["ab", @panel != [] && "haspanel"]}>
      <nav class="rail" aria-label={gettext("Main")}>
        <.rail_link
          id="rail-inbox"
          to={~p"/"}
          label={gettext("Inbox")}
          num={InboxParts.size(@rail.inbox)}
          current={@here == :inbox}
        >
          <.icon name="inbox" />
        </.rail_link>
        <.rail_link
          id="rail-people"
          to={~p"/people"}
          label={gettext("People")}
          current={@here == :people}
        >
          <.icon name="people" />
        </.rail_link>
        <hr />
        <.rail_link
          :for={space <- @rail.spaces}
          id={"rail-space-#{space.id}"}
          to={~p"/spaces/#{space.id}"}
          label={space.name}
          num={space.unread}
          current={@here == space.id}
        >
          {String.slice(space.name, 0, 2)}
        </.rail_link>
        <.rail_link
          id="rail-spaces"
          to={~p"/spaces"}
          label={gettext("All spaces")}
          current={@here == :spaces}
        >
          <.icon name="plus" />
        </.rail_link>
        <span class="self">
          <.link
            id="rail-running"
            class="r runbtn"
            navigate={~p"/running"}
            title={gettext("Running now")}
            aria-label={
              ngettext("Running now, 1 agent", "Running now, %{count} agents", @rail.running)
            }
            aria-current={@here == :running && "true"}
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path opacity=".4" d="M2 12h4l3-7 5 14 3-7h5" />
              <path :if={@rail.running > 0} class="beat" d="M2 12h4l3-7 5 14 3-7h5" />
            </svg>
            <span class="runs">{@rail.running}</span>
          </.link>
          <.rail_link
            id="rail-you"
            to={~p"/account"}
            label={gettext("You, %{name}", name: @current_scope.member.name)}
            current={@here == :account}
          >
            <.face member={@current_scope.member} />
          </.rail_link>
        </span>
      </nav>

      <span
        id="still"
        hidden
        phx-hook=".Still"
        data-still={@rail.inbox |> Inbox.items() |> Enum.map_join(" ", & &1.tag)}
      ></span>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".Still">
        // Takes notifications away about what doesn't wait any more.
        export default {
          mounted() {
            this.takeAway()
          },
          updated() {
            this.takeAway()
          },
          async takeAway() {
            const registration = await navigator.serviceWorker?.getRegistration()
            const shown = (await registration?.getNotifications()) || []
            const still = new Set(this.el.dataset.still.split(" "))
            for (const one of shown) if (!one.data?.tags?.some(tag => still.has(tag))) one.close()
          }
        }
      </script>

      <div id="menu" class="menu">{render_slot(@menu)}</div>

      <main class="view">
        <header class="head">
          <.button
            id="menu-button"
            class="btn small menubtn"
            aria-controls="menu"
            aria-expanded="false"
            phx-click={
              JS.toggle_class("menuon", to: "#app")
              |> JS.toggle_attribute({"aria-expanded", "true", "false"})
            }
          >
            {gettext("Menu")}
          </.button>
          <h2><span :if={@crumb} class="crumb">{@crumb} / </span>{@title}</h2>
          <span :if={@sub} class="sub">{@sub}</span>
          <div class="hacts">{render_slot(@actions)}</div>
        </header>
        <div class={["body", @flush && "flush"]}>{render_slot(@inner_block)}</div>
        <footer :if={@foot != []} class="foot">{render_slot(@foot)}</footer>
      </main>
      <aside :if={@panel != []} id="panel" class="panel" aria-label={gettext("Details")}>
        {render_slot(@panel)}
      </aside>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :label, :string, required: true
  attr :current, :boolean, required: true
  attr :num, :integer, default: 0
  slot :inner_block, required: true

  defp rail_link(assigns) do
    ~H"""
    <.link
      id={@id}
      class="r"
      navigate={@to}
      title={@label}
      aria-label={
        if @num > 0, do: gettext("%{label}, %{count} new", label: @label, count: @num), else: @label
      }
      aria-current={@current && "true"}
    >
      {render_slot(@inner_block)}
      <span :if={@num > 0} class="num">{count(@num)}</span>
    </.link>
    """
  end

  @doc """
  Renders a page for someone who isn't logged in.
  """
  attr :flash, :map, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  def door(assigns) do
    ~H"""
    <main class="door">
      <div>
        <span class="brand">agentboard</span>
        <h1>{@title}</h1>
        {render_slot(@inner_block)}
      </div>
    </main>
    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows messages about what just happened, and whether the connection is lost.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} class="flashes" aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("No connection")}
        phx-disconnected={JS.remove_attribute("hidden", to: ".phx-client-error #client-error")}
        phx-connected={JS.set_attribute({"hidden", ""}, to: "#client-error")}
        hidden
      >
        {gettext("Trying again…")}
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong")}
        phx-disconnected={JS.remove_attribute("hidden", to: ".phx-server-error #server-error")}
        phx-connected={JS.set_attribute({"hidden", ""}, to: "#server-error")}
        hidden
      >
        {gettext("Trying again…")}
      </.flash>
    </div>
    """
  end
end
