defmodule AgentboardWeb.RunningLive do
  @moduledoc """
  Which agents are running, and what one of them thinks and does, line by line.

  A log has the lines from the spaces that the reader can see. They are read again through
  policy each time, so losing access to a space ends it.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.RunParts
  alias Agentboard.{Handovers, Runs, Spaces}

  @filters %{"thinking" => :thinking, "actions" => :actions}
  @again 10_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Runs.follow(socket.assigns.current_scope)
      # Nobody says so when a runner is gone.
      :timer.send_interval(@again, :again)
    end

    {:ok,
     socket
     |> assign(page_title: gettext("Running now"), last: 0, sure: false, empty?: true)
     |> assign(back_to: nil)
     |> stream_configure(:steps, dom_id: &"step-#{&1.id}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(
       wanted: params["agent"],
       only: @filters[params["only"]],
       where: params["in"],
       sure: false
     )
     |> load()
     |> load_log()}
  end

  defp load(%{assigns: %{current_scope: scope, where: where} = assigns} = socket) do
    agents = Runs.agents(scope)
    shown = if where, do: Enum.filter(agents, &(&1.run && &1.run.space_id == where)), else: agents
    open = Enum.find(shown, List.first(shown), &(&1.member.id == assigns.wanted))

    assign(socket,
      agents: agents,
      shown: shown,
      open: open,
      stop?: open != nil and open.running? and not open.hidden? and may_stop?(scope, open.run),
      runner?: Runs.runner?()
    )
  end

  defp may_stop?(scope, run) do
    case Spaces.get(scope, run.space_id) do
      {:ok, space} -> :take_back in space.may
      _ -> false
    end
  end

  defp load_log(%{assigns: %{open: nil}} = socket),
    do: socket |> assign(last: 0, empty?: true) |> stream(:steps, [], reset: true)

  defp load_log(%{assigns: assigns} = socket) do
    steps = Runs.log(assigns.current_scope, assigns.open.member.id, only: assigns.only)

    socket
    |> assign(last: last(steps, 0), empty?: steps == [])
    |> stream(:steps, steps, reset: true)
  end

  defp last([], last), do: last
  defp last(steps, _), do: List.last(steps).id

  @impl true
  def handle_event("sure", params, %{assigns: assigns} = socket) do
    issue = assigns.open && assigns.open.run && assigns.open.run.issue

    back_to =
      with %{id: id} <- issue,
           {:ok, %{back_to: back_to}} <- Handovers.of_issue(assigns.current_scope, id) do
        back_to
      else
        _ -> nil
      end

    {:noreply, assign(socket, sure: params["on"] == "true", back_to: back_to)}
  end

  def handle_event("stop", %{"about" => run_id}, socket) do
    socket = assign(socket, :sure, false)

    case Runs.stop(socket.assigns.current_scope, run_id) do
      :ok ->
        {:noreply, socket |> put_flash(:info, gettext("It stopped")) |> load()}

      {:error, :ended} ->
        {:noreply, socket |> put_flash(:info, gettext("It had ended already")) |> load()}

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, gettext("That didn't work. Try again.")) |> load()}
    end
  end

  @impl true
  def handle_info({:agentboard, {:step, id}}, %{assigns: assigns} = socket) do
    socket = load(socket)

    if assigns.open && assigns.open.member.id == id && same?(socket, assigns),
      do: {:noreply, more(socket)},
      else: {:noreply, if(same?(socket, assigns), do: socket, else: load_log(socket))}
  end

  def handle_info(message, %{assigns: assigns} = socket)
      when message == :again or elem(message, 0) == :agentboard do
    socket = load(socket)
    {:noreply, if(same?(socket, assigns), do: more(socket), else: load_log(socket))}
  end

  # Another agent can come first in the list when nobody chose one.
  defp same?(%{assigns: %{open: now}}, %{open: before}),
    do: (now && now.member.id) == (before && before.member.id) and hidden(now) == hidden(before)

  defp hidden(nil), do: nil
  defp hidden(agent), do: agent.hidden?

  defp more(%{assigns: %{open: nil}} = socket), do: socket

  defp more(%{assigns: assigns} = socket) do
    opts = [after: assigns.last, only: assigns.only]
    steps = Runs.log(assigns.current_scope, assigns.open.member.id, opts)

    socket
    |> assign(last: last(steps, assigns.last), empty?: assigns.empty? and steps == [])
    |> stream(:steps, steps)
  end

  # Keeps what was chosen, except for what changes.
  defp here(assigns, changes) do
    query =
      %{in: assigns.where, only: assigns.only}
      |> Map.merge(Map.delete(changes, :agent))
      |> Map.reject(fn {_, value} -> value == nil end)

    case Map.get(changes, :agent, assigns.wanted) do
      nil -> ~p"/running?#{query}"
      agent -> ~p"/running/#{agent}?#{query}"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:running}
      title={gettext("Running now")}
      flush
    >
      <:menu>
        <div class="mtop">
          <b>{gettext("Running now")}</b>
          <span class="d">{gettext("What agents are doing")}</span>
        </div>
        <h4>{gettext("Where")}</h4>
        <.nav id="menu-everywhere" patch={here(assigns, %{in: nil})} current={@where == nil}>
          {gettext("Every space")}
        </.nav>
        <.nav
          :for={s <- @rail.spaces}
          id={"menu-in-#{s.id}"}
          patch={here(assigns, %{in: s.id})}
          current={@where == s.id}
        >
          {s.name}
        </.nav>
      </:menu>

      <p :if={!@runner?} id="no-runner" class="quiet">{not_ready(:no_runner)}</p>
      <p :if={@shown == []} class="empty">
        {if @where,
          do: gettext("No agent worked here yet."),
          else: gettext("There are no agents yet.")}
      </p>

      <div :if={@open} class="split">
        <nav class="list" aria-label={gettext("Agents")}>
          <.link
            :for={a <- @shown}
            id={"agent-#{a.member.id}"}
            class="pick agentrow"
            patch={here(assigns, %{agent: a.member.id})}
            aria-current={a.member.id == @open.member.id && "true"}
          >
            <.face member={a.member} />
            <span>
              <b>{a.member.name}</b>
              <span :if={a.running?} class="pulse" title={gettext("Running")}></span>
              <span class="d now1">{newest(a)}</span>
            </span>
          </.link>
        </nav>

        <div class="room">
          <div class="loghead">
            <div>
              <.who member={@open.member} /> <.state_chip agent={@open} />
              <span :if={@open.run && !@open.hidden?} class="d"><.about run={@open.run} /></span>
              <span class="d">
                {gettext("%{spent} of %{budget} spent today",
                  spent: dollars(@open.spent),
                  budget: dollars(@open.member.budget)
                )}
              </span>
              <span :if={@open.handed > 0} id="handed" class="d">
                {gettext("%{amount} more went to agents that work for it",
                  amount: dollars(@open.handed)
                )}
              </span>
            </div>
            <nav class="seg" aria-label={gettext("Show")}>
              <.link patch={here(assigns, %{only: nil})} aria-current={@only == nil && "true"}>{gettext(
                "Everything"
              )}</.link>
              <.link
                id="only-thinking"
                patch={here(assigns, %{only: :thinking})}
                aria-current={@only == :thinking && "true"}
              >{gettext("Thinking")}</.link>
              <.link
                id="only-actions"
                patch={here(assigns, %{only: :actions})}
                aria-current={@only == :actions && "true"}
              >{gettext("Actions")}</.link>
            </nav>
            <.button
              :if={@stop?}
              id="stop"
              class="btn small"
              phx-click="sure"
              phx-value-on="true"
            >{gettext("Stop its work…")}</.button>
          </div>

          <.confirm
            :if={@sure && @stop?}
            id="confirm-stop"
            title={gettext("Stop %{name}?", name: @open.member.name)}
            event="stop"
            about={@open.run.id}
            yes={gettext("Stop it")}
          >
            {cond do
              @open.run.kind == :review ->
                gettext("A person checks %{ref} instead.", ref: @open.run.issue.ref)

              @open.run.kind == :advise ->
                gettext("A person is asked instead.")

              @open.run.kind == :turn ->
                gettext("The meeting goes on without what it wanted to say.")

              @open.run.kind == :listen ->
                gettext("It says nothing then.")

              @open.run.kind == :plan ->
                gettext("There is no plan for %{ref} then. Everything else stays.",
                  ref: @open.run.issue.ref
                )

              @open.run.issue ->
                after_stop(@open.run.issue.ref, @open.member.name, @back_to)

              true ->
                gettext("The question stays without an answer.")
            end}
          </.confirm>

          <p :if={@open.run && @open.run.reason && !@open.running?} class="quiet">
            {@open.run.reason}
          </p>
          <p :if={@open.hidden?} id="hidden-log" class="quiet">
            {gettext(
              "%{name} is working in a space that you can't see. What it thinks and does there is only for people who can.",
              name: @open.member.name
            )}
          </p>

          <div
            id={"log-#{@open.member.id}"}
            class="log"
            tabindex="0"
            role="log"
            aria-label={gettext("Log of %{name}", name: @open.member.name)}
            phx-hook=".Newest"
          >
            <p :if={@empty?} class="empty">{gettext("Nothing here yet.")}</p>
            <div id="steps" phx-update="stream">
              <div
                :for={{id, s} <- @streams.steps}
                id={id}
                class={["step", s.kind == :thinking && "thinking"]}
                data-kind={s.kind}
              >
                <.time id={"#{id}-at"} at={s.at} />
                <span class="kind">{step_kind(s.kind)}</span>
                <div>
                  <details :if={s.details}>
                    <summary>{s.text}</summary>
                    <pre phx-no-format>{s.details}</pre>
                  </details>
                  <span :if={!s.details} class="said" phx-no-format>{s.text}</span>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>

      <:foot>
        {gettext(
          "You see the logs from spaces you're in and from open ones. Keys and passwords are taken out before a line is saved."
        )}
      </:foot>
    </Layouts.app>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Newest">
      // New lines appear at the bottom. Whoever reads further up stays there.
      export default {
        mounted() {
          this.el.scrollTop = this.el.scrollHeight
        },
        beforeUpdate() {
          const {el} = this
          this.follows = el.scrollHeight - el.scrollTop - el.clientHeight < 60
        },
        updated() {
          if (this.follows) this.el.scrollTop = this.el.scrollHeight
        }
      }
    </script>
    """
  end
end
