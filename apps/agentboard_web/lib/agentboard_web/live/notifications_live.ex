defmodule AgentboardWeb.NotificationsLive do
  @moduledoc """
  What someone wants to hear about when agentboard is closed, and whether this browser tells
  them. Only the browser knows its own address, so the page asks it, and until it answers the
  page doesn't say anything about it.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.InboxParts, only: [inbox_menu: 1]
  alias Agentboard.Notifications

  @hours ["18:00-08:00", "22:00-07:00"]

  @impl true
  def mount(_params, _session, socket) do
    {:ok, saved} = Notifications.get(socket.assigns.current_scope)

    {:ok,
     assign(socket,
       page_title: gettext("Notifications"),
       saved: saved,
       # What the browser said: how it is, its address and its time zone.
       browser: nil,
       endpoint: nil,
       zone: nil
     )}
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("browser", %{"state" => state} = said, socket)
      when state in ~w(ready denied insecure unable) do
    {:noreply,
     assign(socket,
       browser: String.to_existing_atom(state),
       endpoint: said["endpoint"],
       zone: said["zone"]
     )}
  end

  def handle_event("turn-on", %{"endpoint" => endpoint} = said, socket) do
    case Notifications.turn_on(socket.assigns.current_scope, said) do
      {:ok, _} ->
        socket = socket |> assign(browser: :ready, endpoint: endpoint) |> read()
        {:noreply, put_flash(socket, :info, gettext("Turned on in this browser"))}

      {:error, _} ->
        {:noreply, failed(socket)}
    end
  end

  # The browser couldn't do it.
  def handle_event("turn-on", _, socket) do
    {:noreply,
     put_flash(
       socket,
       :error,
       gettext("This browser can't reach its push service, so it stays off. Try again later.")
     )}
  end

  def handle_event("turn-off", _, %{assigns: %{endpoint: endpoint}} = socket)
      when is_binary(endpoint) do
    case Notifications.turn_off(socket.assigns.current_scope, endpoint) do
      {:ok, _} ->
        socket = socket |> read() |> push_event("turned-off", %{})
        {:noreply, put_flash(socket, :info, gettext("Turned off in this browser"))}

      {:error, _} ->
        {:noreply, failed(socket)}
    end
  end

  def handle_event("choose", %{"what" => what, "on" => on}, socket)
      when what in ~w(hold meet mention rest through show),
      do: change(socket, %{what => on})

  def handle_event("quiet", %{"hours" => "none"}, socket),
    do: change(socket, %{"quiet_from" => nil, "quiet_to" => nil})

  def handle_event("quiet", %{"hours" => hours}, socket) when hours in @hours do
    [from, to] = String.split(hours, "-")
    change(socket, %{"quiet_from" => from, "quiet_to" => to})
  end

  def handle_event("use-zone", _, %{assigns: %{zone: zone}} = socket),
    do: change(socket, %{"zone" => zone})

  defp change(socket, attrs) do
    case Notifications.change(socket.assigns.current_scope, attrs) do
      {:ok, choices} ->
        saved = %{socket.assigns.saved | choices: choices}
        {:noreply, socket |> assign(:saved, saved) |> put_flash(:info, gettext("Saved"))}

      {:error, _} ->
        {:noreply, socket |> failed() |> put_back()}
    end
  end

  defp failed(socket),
    do: put_flash(socket, :error, gettext("That didn't work. Try again."))

  defp read(socket) do
    {:ok, saved} = Notifications.get(socket.assigns.current_scope)
    assign(socket, :saved, saved)
  end

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    %{saved: %{browsers: browsers, choices: choices}, endpoint: endpoint} = assigns

    assigns =
      assign(assigns,
        choices: choices,
        here?: endpoint in browsers,
        others: length(List.delete(browsers, endpoint)),
        # Nothing to choose while nobody gets anything.
        off?: browsers == [],
        hours: hours(choices)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:inbox}
      title={@page_title}
    >
      <:menu>
        <.inbox_menu inbox={@rail.inbox} asked={@rail.asked} part="notifications" />
      </:menu>
      <:actions>
        <button
          id="this-browser"
          type="button"
          class={["btn", !@here? && "primary"]}
          disabled={@browser != :ready}
          phx-hook=".ThisBrowser"
          data-key={@saved.key}
          data-on={to_string(@here?)}
        >
          {if @here?,
            do: gettext("Turn off in this browser"),
            else: gettext("Turn on in this browser")}
        </button>
        <script :type={Phoenix.LiveView.ColocatedHook} name=".ThisBrowser">
          const zone = () => Intl.DateTimeFormat().resolvedOptions().timeZone
          const bytes = text =>
            Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), c => c.charCodeAt(0))

          export default {
            mounted() {
              this.el.addEventListener("click", () => {
                if (this.el.dataset.on === "true") this.pushEvent("turn-off", {})
                else this.turnOn()
              })
              // Only after the server knows that it's off. Otherwise it would go on sending.
              this.handleEvent("turned-off", async () => (await this.subscription())?.unsubscribe())
              this.tell()
            },
            reconnected() {
              this.tell()
            },
            async subscription() {
              const registration = await navigator.serviceWorker.getRegistration()
              return registration?.pushManager.getSubscription()
            },
            async tell() {
              if (!window.isSecureContext) return this.pushEvent("browser", {state: "insecure"})
              if (!("serviceWorker" in navigator && "PushManager" in window && "Notification" in window))
                return this.pushEvent("browser", {state: "unable"})
              if (Notification.permission === "denied") return this.pushEvent("browser", {state: "denied"})
              const endpoint = (await this.subscription())?.endpoint
              this.pushEvent("browser", {state: "ready", endpoint, zone: zone()})
            },
            async turnOn() {
              this.el.disabled = true
              try {
                // It has to be asked while the click still counts, so before anything else.
                if (await Notification.requestPermission() !== "granted") return await this.tell()
                await navigator.serviceWorker.register("/sw.js")
                const registration = await navigator.serviceWorker.ready
                // One from before may be for other keys.
                await (await registration.pushManager.getSubscription())?.unsubscribe()
                const subscription = await registration.pushManager.subscribe({
                  userVisibleOnly: true,
                  applicationServerKey: bytes(this.el.dataset.key)
                })
                const {endpoint, keys} = subscription.toJSON()
                this.pushEvent("turn-on", {endpoint, ...keys, zone: zone()})
              } catch (error) {
                console.error(error)
                this.pushEvent("turn-on", {})
              } finally {
                this.el.disabled = false
              }
            }
          }
        </script>
      </:actions>

      <p id="browser-state" class="intro">{about_browser(@browser, @here?)}</p>
      <p :if={@others > 0} id="other-browsers" class="intro">
        {ngettext(
          "They're on in 1 other browser.",
          "They're on in %{count} other browsers.",
          @others
        )}
      </p>
      <div class="rules">
        <section>
          <h4>{gettext("Tell me when")}</h4>
          <.tick :for={t <- whats()} tick={t} choices={@choices} off?={@off?} />
        </section>
        <section>
          <h4>{gettext("When and how")}</h4>
          <div class="line">
            <div>
              <b>{gettext("Quiet hours")}</b>
              <span class="d">{gettext("What arrives then waits until they end")}</span>
              <span :if={@hours != "none"} id="zone" class="d">
                {gettext("In the time of %{zone}", zone: @choices.zone)}
              </span>
              <.button
                :if={@hours != "none" && @zone && @zone != @choices.zone}
                id="use-zone"
                class="btn small"
                phx-click="use-zone"
              >
                {gettext("Use %{zone}", zone: @zone)}
              </.button>
            </div>
            <.pick
              id="quiet"
              event="quiet"
              name="hours"
              saved={@hours}
              options={hour_options()}
              label={gettext("Quiet hours")}
              disabled={@off?}
            />
          </div>
          <.tick :for={t <- hows()} tick={t} choices={@choices} off?={@off?} />
        </section>
      </div>

      <:foot>
        {gettext("These are your own choices. Each browser or phone is turned on separately.")}
      </:foot>
    </Layouts.app>
    """
  end

  attr :tick, :any, required: true
  attr :choices, :map, required: true
  attr :off?, :boolean, required: true

  defp tick(assigns) do
    {what, title, about} = assigns.tick
    on = Map.fetch!(assigns.choices, what)
    assigns = assign(assigns, what: what, title: title, about: about, on: on)

    ~H"""
    <div class="line">
      <div>
        <b>{@title}</b>
        <span class="d">{@about}</span>
      </div>
      <.switch
        id={"tell-#{@what}"}
        event="choose"
        about={{"what", @what}}
        on={@on}
        label={@title}
        disabled={@off?}
      />
    </div>
    """
  end

  defp whats do
    [
      {:hold, gettext("Someone can't go on without me"),
       gettext("Their questions, and work that needs my check")},
      {:meet, gettext("A meeting I'm invited to starts"),
       gettext("So you can join, or get the minutes")},
      {:mention, gettext("Someone mentions me"), gettext("In any chat")},
      {:rest, gettext("Anything else reaches my inbox"),
       gettext("Plans, answers, requests to join and news about your issues")}
    ]
  end

  defp hows do
    [
      {:through, gettext("Let blocked work through"),
       gettext("Even in quiet hours, if someone can't go on")},
      {:show, gettext("Show what it's about"),
       gettext(
         "Off means it only says that something needs you, so nobody can read it over your shoulder"
       )}
    ]
  end

  defp hours(%{quiet_from: nil}), do: "none"

  defp hours(%{quiet_from: from, quiet_to: to}),
    do: Calendar.strftime(from, "%H:%M") <> "-" <> Calendar.strftime(to, "%H:%M")

  defp hour_options do
    [{gettext("None"), "none"}] ++
      for hours <- @hours do
        [from, to] = String.split(hours, "-")
        {gettext("%{from} to %{to}", from: from, to: to), hours}
      end
  end

  defp about_browser(nil, _), do: gettext("Asking your browser…")

  defp about_browser(:ready, true),
    do: gettext("Your browser tells you about these, even when agentboard is closed.")

  defp about_browser(:ready, false),
    do:
      gettext(
        "Notifications are off in this browser. You only see what needs you when you open agentboard."
      )

  defp about_browser(:denied, _),
    do:
      gettext(
        "This browser doesn't allow notifications from agentboard. Allow them in its settings for this page, and load it again."
      )

  defp about_browser(:insecure, _),
    do: gettext("Notifications only work when agentboard is opened with HTTPS.")

  defp about_browser(:unable, _),
    do:
      gettext(
        "This browser can't show notifications. On an iPhone or iPad, add agentboard to the Home Screen first and open it from there."
      )
end
