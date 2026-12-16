defmodule AgentboardWeb.Layouts do
  @moduledoc """
  The frame around every page: the rail on the left, the menu beside it, and
  the page with its header and footer. The names of the classes are the ones in
  `docs/mockup/app.css`.
  """
  use AgentboardWeb, :html

  embed_templates "layouts/*"

  @doc """
  Renders a page inside the app's frame.

  ## Examples

      <Layouts.app flash={@flash} title="Inbox">
        <:menu>...</:menu>
        <p>Content</p>
        <:foot>You're up to date</:foot>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :title, :string, required: true, doc: "the heading of the page"

  slot :menu, required: true, doc: "what is in the menu beside the rail"
  slot :inner_block, required: true
  slot :foot, doc: "one line below the page"

  def app(assigns) do
    ~H"""
    <div id="app" class="ab">
      <nav class="rail" aria-label={gettext("Main")}>
        <.link
          id="rail-inbox"
          class="r"
          navigate={~p"/"}
          title={gettext("Inbox")}
          aria-label={gettext("Inbox")}
          aria-current="true"
        >
          <.icon name="inbox" />
        </.link>
      </nav>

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
          <h2>{@title}</h2>
        </header>
        <div class="body">{render_slot(@inner_block)}</div>
        <footer class="foot">{render_slot(@foot)}</footer>
      </main>
    </div>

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
