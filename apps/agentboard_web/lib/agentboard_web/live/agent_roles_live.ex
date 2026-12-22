defmodule AgentboardWeb.AgentRolesLive do
  @moduledoc """
  The roles that bring in agents. The owner sets them up here, and never a single agent. On the
  page of a role is who works, what waits, what its agents remember, and what they may do.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.{PeopleParts, RunParts}
  alias Agentboard.{AgentRoles, Notes, Runs}
  alias Agentboard.Members.AgentRole
  alias AgentboardWeb.NoteParts

  @tabs ~w(memory may)

  @impl true
  def mount(_params, _session, %{assigns: %{current_scope: scope}} = socket) do
    socket = assign(socket, form: nil, notes: nil, now: %{}, agents: [], places: [])
    {:ok, socket |> close_notes() |> assign(:roles, AgentRoles.list(scope))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = assign(socket, slug: params["role"], tab: nil, form: nil)
    tab = Enum.find(@tabs, &(&1 == params["show"]))

    cond do
      socket.assigns.live_action == :list ->
        {:noreply, socket |> assign(page_title: gettext("Agent roles"), role: nil) |> load()}

      role = find(socket, params["role"]) ->
        socket = assign(socket, page_title: role.name, role: role, tab: tab)
        {:noreply, socket |> close_notes() |> load()}

      true ->
        {:noreply, push_navigate(socket, to: ~p"/people/roles")}
    end
  end

  defp find(socket, slug), do: Enum.find(socket.assigns.roles, &(&1.slug == slug))

  defp close_notes(socket), do: assign(socket, fix: nil, teach: nil, sure: nil)

  # Only what is shown, because it's read again after each change anywhere.
  defp load(%{assigns: %{current_scope: scope, role: role, tab: tab}} = socket) do
    socket = assign(socket, :roles, AgentRoles.list(scope))
    socket = if role, do: assign(socket, :role, find(socket, role.slug)), else: socket

    case tab do
      nil ->
        socket = assign(socket, :now, AgentRoles.now(scope))
        if role, do: load_places(socket, role.name), else: socket

      "memory" ->
        {:ok, notes} = Notes.list(scope, role.name)
        assign(socket, notes: notes, teach_in: Notes.spaces(scope, role.name))

      "may" ->
        socket
    end
  end

  defp load_places(%{assigns: %{current_scope: scope}} = socket, name) do
    agents = Enum.filter(Runs.agents(scope), &(&1.member.job == name))
    assign(socket, agents: agents, places: AgentRoles.places(scope, name))
  end

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  ## Setting it up

  @impl true
  def handle_event("allow", %{"role" => about, "on" => on}, socket) do
    [{slug, permission}] = Map.to_list(about)
    allow(socket, slug, permission, on == "true")
  end

  def handle_event("allow", %{"may" => may}, socket) do
    [{slug, about}] = Map.to_list(may)
    [{permission, how}] = Map.to_list(about)
    allow(socket, slug, permission, Enum.find([true, :ask], false, &("#{&1}" == how)))
  end

  def handle_event("most-" <> slug, %{"by" => by}, socket),
    do: step(socket, slug, &%{most: &1.most + String.to_integer(by)})

  def handle_event("budget-" <> slug, %{"by" => by}, socket),
    do: step(socket, slug, &%{dollars: next_dollars(&1.budget, by)})

  def handle_event("form", %{"on" => "true"}, socket) do
    fields =
      if role = socket.assigns.role, do: saved(role), else: %{"most" => 1, "dollars" => "5"}

    {:noreply, assign(socket, :form, to_form(fields, as: :role))}
  end

  def handle_event("form", _, socket), do: {:noreply, assign(socket, :form, nil)}

  def handle_event("typing", %{"role" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :role))}

  def handle_event("save", %{"role" => params}, %{assigns: assigns} = socket) do
    result =
      if assigns.role,
        do: AgentRoles.change(assigns.current_scope, assigns.role.name, params),
        else: AgentRoles.add(assigns.current_scope, params)

    case result do
      {:ok, role} ->
        message = gettext("Saved the role %{role}", role: role.name)
        socket = socket |> assign(:form, nil) |> put_flash(:info, message)

        # A new one opens, to let it into a space and see what it may do.
        if assigns.role,
          do: {:noreply, load(socket)},
          else:
            {:noreply,
             socket
             |> assign(:roles, AgentRoles.list(assigns.current_scope))
             |> push_patch(to: ~p"/people/roles/#{role.slug}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        form = to_form(params, as: :role, errors: changeset.errors, action: :insert)
        {:noreply, assign(socket, :form, form)}

      {:error, _} ->
        {:noreply, only_owner(socket)}
    end
  end

  ## What its agents remember

  def handle_event("teach", %{"on" => "true"}, socket),
    do: {:noreply, socket |> close_notes() |> assign(:teach, to_form(%{}, as: :note))}

  def handle_event("fix", %{"note" => id}, socket) do
    note = Enum.find(socket.assigns.notes.notes, &(&1.id == id))
    form = note && to_form(%{"text" => note.text}, as: :note)
    {:noreply, socket |> close_notes() |> assign(:fix, note && %{note: note, form: form})}
  end

  def handle_event(event, _, socket) when event in ["teach", "fix"],
    do: {:noreply, close_notes(socket)}

  def handle_event("writing", %{"note" => params}, %{assigns: assigns} = socket) do
    form = to_form(params, as: :note)

    if assigns.fix,
      do: {:noreply, assign(socket, :fix, %{assigns.fix | form: form})},
      else: {:noreply, assign(socket, :teach, form)}
  end

  def handle_event("save-note", %{"note" => %{"text" => text} = params}, socket) do
    %{current_scope: scope, role: role, fix: fix} = socket.assigns

    result =
      if fix,
        do: Notes.correct(scope, fix.note.id, text, fix.note.edits),
        else: Notes.teach(scope, params["space"], role.name, text)

    noted(socket, result, gettext("Every agent of this role reads it from now on"))
  end

  def handle_event("restore", %{"note" => id, "edits" => edits}, socket) do
    result = Notes.restore(socket.assigns.current_scope, id, String.to_integer(edits))
    noted(socket, result, gettext("The earlier words are back"))
  end

  def handle_event("sure", params, socket) do
    note = Enum.find(socket.assigns.notes.notes, &(&1.id == params["note"]))
    {:noreply, socket |> close_notes() |> assign(:sure, note)}
  end

  def handle_event("forget", %{"about" => id}, socket),
    do: noted(socket, Notes.forget(socket.assigns.current_scope, id), gettext("Forgotten"))

  def handle_event("share", %{"note" => id}, socket) do
    result = Notes.share(socket.assigns.current_scope, id)
    noted(socket, result, gettext("It's in the knowledge of the space now"))
  end

  defp noted(socket, {:ok, _}, message),
    do: {:noreply, socket |> close_notes() |> put_flash(:info, message) |> load()}

  # What was written stays, so it can be saved over the newer words.
  defp noted(socket, {:error, :changed}, _) do
    message = gettext("Someone changed this note in the meantime. Look at it again first.")
    socket = socket |> put_flash(:error, message) |> load()
    fix = socket.assigns.fix
    note = fix && Enum.find(socket.assigns.notes.notes, &(&1.id == fix.note.id))
    {:noreply, assign(socket, :fix, note && %{fix | note: note})}
  end

  defp noted(socket, {:error, :invalid}, _),
    do: {:noreply, put_flash(socket, :error, gettext("Write a sentence or two, not more."))}

  defp noted(socket, _, _), do: {:noreply, socket |> close_notes() |> refused() |> load()}

  defp allow(%{assigns: assigns} = socket, slug, permission, how) do
    role = find(socket, slug)

    case role && AgentRoles.allow(assigns.current_scope, role.name, permission, how) do
      {:ok, role} ->
        message = gettext("Saved for every agent with the role %{role}", role: role.name)
        {:noreply, socket |> put_flash(:info, message) |> load()}

      _ ->
        {:noreply, only_owner(socket)}
    end
  end

  # From 0.25 to 1 and to 2, and from 1.5 to 1.
  defp next_dollars(budget, "-1"), do: max(ceil(budget / 1_000_000) - 1, 0)
  defp next_dollars(budget, by), do: div(budget, 1_000_000) + String.to_integer(by)

  defp step(%{assigns: assigns} = socket, slug, change) do
    role = find(socket, slug)

    case role && AgentRoles.change(assigns.current_scope, role.name, change.(role)) do
      {:ok, _} -> {:noreply, load(socket)}
      _ -> {:noreply, only_owner(socket)}
    end
  end

  defp only_owner(socket),
    do: socket |> refused(gettext("Only the owner can do that.")) |> load()

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:people}
      title={@page_title}
    >
      <:menu><.people_menu current={:roles} /></:menu>
      <:actions :if={@current_scope.member.owner && !@form}>
        <.button
          :if={!@role}
          id="new-role"
          variant="primary"
          phx-click="form"
          phx-value-on="true"
        >{gettext("Add a role")}</.button>
        <.button :if={@role} id="change-role" phx-click="form" phx-value-on="true">
          {gettext("Change")}
        </.button>
      </:actions>

      <.form
        :if={@form}
        for={@form}
        id="role-form"
        class="stack box"
        phx-change="typing"
        phx-submit="save"
      >
        <b>{if @role, do: @role.name, else: gettext("New agent role")}</b>
        <div :if={!@role}>
          <.input
            field={@form[:name]}
            label={gettext("Name")}
            maxlength={AgentRole.longest()}
            placeholder={gettext("Such as Tester")}
            required
          />
          <span class="d">{gettext("Its agents are named after it, such as tester-1.")}</span>
        </div>
        <.role_fields form={@form} />
        <div class="acts">
          <.button id="save-role" class="btn small primary">
            {if @role, do: gettext("Save"), else: gettext("Add role")}
          </.button>
          <.button type="button" class="btn small" phx-click="form">{gettext("Cancel")}</.button>
        </div>
      </.form>

      <.all :if={!@role} roles={@roles} now={@now} />
      <div :if={@role} id="role">
        <p>
          <%= if @role.about == "" do %>
            <span class="m">{gettext("Nobody said yet what it's for.")}</span>
          <% else %>
            {@role.about}
          <% end %>
        </p>
        <nav class="seg" aria-label={gettext("Show")}>
          <.link patch={~p"/people/roles/#{@role.slug}"} aria-current={!@tab && "true"}>{gettext(
            "Now"
          )}</.link>
          <.link
            id="show-memory"
            patch={~p"/people/roles/#{@role.slug}?show=memory"}
            aria-current={@tab == "memory" && "true"}
          >{gettext("Memory")}</.link>
          <.link
            id="show-may"
            patch={~p"/people/roles/#{@role.slug}?show=may"}
            aria-current={@tab == "may" && "true"}
          >{gettext("What it may do")}</.link>
        </nav>
        <.right_now
          :if={!@tab}
          role={@role}
          now={@now[@role.name]}
          agents={@agents}
          places={@places}
          change?={@current_scope.member.owner}
        />
        <NoteParts.memory
          :if={@tab == "memory" && @notes}
          notes={@notes.notes}
          hidden={@notes.hidden}
          mine={@notes.mine}
          spaces={@teach_in}
          teach={@teach}
          fix={@fix}
          sure={@sure}
        />
        <div :if={@tab == "may"}>
          <p class="m">
            {gettext(
              "It's the same in every space, and a space can also rule out files and commands. “Ask first” means a person says yes before an agent changes files, or runs a command that isn't on the space's list. Which issues it takes is up to the workflow."
            )}
          </p>
          <.may_list role={@role} change?={@current_scope.member.owner} />
          <div class="box">
            <b>{gettext("No role allows these")}</b>
            <p>
              {gettext(
                "An agent can't review its own work, let anyone into a space, skip a review, or change a role, a rule, a workflow or a budget."
              )}
            </p>
          </div>
        </div>
      </div>

      <:foot>
        {gettext(
          "Only agents that are working count towards a limit, not those that wait for an answer or for others."
        )}
      </:foot>
    </Layouts.app>
    """
  end

  attr :roles, :list, required: true
  attr :now, :map, required: true

  # A row for each role, to see how it does. Its limits and what it may do are on its own page.
  defp all(assigns) do
    ~H"""
    <p class="intro">
      {gettext(
        "Agents come by themselves when there's work for their role. Open a role to change its limits and what it may do."
      )}
    </p>
    <div id="crews" class="crews">
      <section :for={r <- @roles} id={"role-#{r.slug}"} class="crew">
        <div class="cwho">
          <.link class="link" patch={~p"/people/roles/#{r.slug}"}>{r.name}</.link>
          <span class="d">{r.about}</span>
        </div>
        <div class="cpart">
          <div class="chead">
            <%= if r.most > 0 and r.model != nil do %>
              <.pips most={r.most} working={@now[r.name].working} />
              <span class="at-work">
                {gettext("%{n} of %{most} at work", n: @now[r.name].working, most: r.most)}
              </span>
            <% else %>
              <.places role={r} working={@now[r.name].working} />
            <% end %>
            <span :if={@now[r.name].waiting != []} class="chip warn waits">
              {ngettext("1 issue waits", "%{count} issues wait", length(@now[r.name].waiting))}
            </span>
          </div>
          <div class="ags">
            <span
              :for={m <- @now[r.name].agents}
              id={"crew-agent-#{m.id}"}
              class={["ag", "is-#{@now[r.name].states[m.id]}"]}
              title={state_name(@now[r.name].states[m.id])}
            >
              <.who member={m} />
            </span>
            <span :if={@now[r.name].agents == []} class="m">{gettext("No agents yet")}</span>
          </div>
        </div>
        <div class="cpart">
          <span class={if @now[r.name].spent >= r.budget, do: "warn1", else: "m"}>
            {gettext("%{used} today", used: used(@now[r.name].spent, r.budget))}
          </span>
          <span class="bar">
            <i style={"width:#{min(100, div(@now[r.name].spent * 100, max(r.budget, 1)))}%"}></i>
          </span>
        </div>
      </section>
    </div>
    <p class="key">
      <span class="ag is-running">{gettext("Working")}</span>
      <span class="ag is-waiting">{gettext("Waiting, takes no place")}</span>
      <span class="ag is-free">{gettext("Free")}</span>
    </p>
    """
  end

  defp state_name(:running), do: gettext("Working")
  defp state_name(:waiting), do: gettext("Waiting, takes no place")
  defp state_name(_), do: gettext("Free")

  attr :most, :integer, required: true
  attr :working, :integer, required: true

  # A box for each place, filled for each agent at work.
  defp pips(assigns) do
    ~H"""
    <span class="pips" aria-hidden="true">
      <i :for={n <- 1..max(@most, @working)} class={n <= @working && "on"}></i>
    </span>
    """
  end

  attr :role, :map, required: true
  attr :now, :map, required: true
  attr :change?, :boolean, required: true

  # How many at once and the money, to change in one step.
  defp limit(assigns) do
    ~H"""
    <div class="line">
      <span>{gettext("At most at once")}</span>
      <.amount id={"most-#{@role.slug}"} at={@role.most} most={AgentRole.most()} may?={@change?}>
        {if @role.most == 0, do: gettext("Paused"), else: @role.most}
      </.amount>
    </div>
    <div class="line">
      <span>{gettext("A day, together")}</span>
      <.amount id={"budget-#{@role.slug}"} at={@role.budget} may?={@change?}>
        {dollars(@role.budget)}
      </.amount>
    </div>
    <.money_bar used={@now.spent} budget={@role.budget} />
    """
  end

  attr :role, :map, required: true
  attr :now, :map, required: true
  attr :agents, :list, required: true, doc: "as `Agentboard.Runs.agents/1` returns them"
  attr :places, :list, required: true
  attr :change?, :boolean, required: true

  defp right_now(assigns) do
    ~H"""
    <.limit role={@role} now={@now} change?={@change?} />
    <p class="m">
      {if @role.model,
        do: gettext("Runs on %{model}", model: @role.model),
        else: gettext("No model yet, so its agents don't work or answer")}
    </p>
    <h4>{gettext("Agents")} <.places role={@role} working={@now.working} /></h4>
    <div :for={a <- @agents} id={"agent-#{a.member.id}"} class="line">
      <span>
        <.link navigate={~p"/running/#{a.member.id}"}><.who member={a.member} /></.link>
        <span class="d">{newest(a)}</span>
      </span>
      <.state_chip agent={a} />
    </div>
    <p :if={@agents == []} class="m">
      {gettext("No agents yet. The first comes with the first work.")}
    </p>
    <section :if={@now.waiting != []} id="waiting-issues">
      <h4>{gettext("Ready for one of them")}</h4>
      <div :for={i <- @now.waiting} class="line">
        <.link navigate={~p"/spaces/#{i.space_id}/board/#{i.number}"}>{i.ref} {i.title}</.link>
      </div>
    </section>
    <h4>{gettext("Works in")}</h4>
    <div :for={p <- @places} id={"place-#{p.space.id}"} class="line">
      <span>
        <.link navigate={~p"/spaces/#{p.space.id}/workflow"}>{p.space.name}</.link>
        <span class="d">
          {if p.stages == [],
            do: gettext("No stage has it. It works when someone asks it to."),
            else: gettext("Takes work from %{stages}", stages: Enum.join(p.stages, ", "))}
        </span>
      </span>
      <span :if={p.lacks} class="chip warn">{why_not(@role.name, p.lacks)}</span>
    </div>
    <p :if={@places == []} class="m">
      {gettext("No space lets it in yet. Whoever brings people into a space can do that.")}
    </p>
    """
  end
end
