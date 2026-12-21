defmodule AgentboardWeb.SpacesLive do
  @moduledoc "Every space you may know about, and the form for a new one."
  use AgentboardWeb, :live_view
  alias Agentboard.{AgentRoles, Spaces, Workflow}

  @impl true
  def mount(_params, _session, socket), do: {:ok, load(socket)}

  defp load(socket), do: assign(socket, :spaces, Spaces.list(socket.assigns.current_scope))

  @impl true
  def handle_params(_params, _uri, %{assigns: %{live_action: :new}} = socket) do
    roles = AgentRoles.list(socket.assigns.current_scope)
    form = to_form(%{"agent_roles" => Enum.map(roles, & &1.name)}, as: :space)
    {:noreply, assign(socket, page_title: gettext("New space"), form: form, roles: roles)}
  end

  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, :page_title, gettext("All spaces"))}

  @impl true
  def handle_event("create", %{"space" => params}, socket) do
    case Spaces.create(socket.assigns.current_scope, params) do
      {:ok, space} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("%{space} is ready. Bring people in here.", space: space.name)
         )
         |> push_navigate(to: ~p"/spaces/#{space.id}/members")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         assign(socket, :form, %{to_form(changeset, as: :space, action: :insert) | params: params})}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("You can't start a space."))}
    end
  end

  def handle_event("join", %{"id" => id}, socket) do
    case Spaces.join(socket.assigns.current_scope, id) do
      {:ok, space} -> {:noreply, push_navigate(socket, to: ~p"/spaces/#{space.id}")}
      {:error, _} -> {:noreply, changed(socket)}
    end
  end

  def handle_event("ask", %{"id" => id}, socket) do
    case Spaces.ask_to_join(socket.assigns.current_scope, id) do
      {:ok, space} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           gettext("Asked %{space} to let you in", space: space.name)
         )
         |> load()}

      {:error, _} ->
        {:noreply, changed(socket)}
    end
  end

  defp changed(socket),
    do: socket |> put_flash(:error, gettext("That changed in the meantime.")) |> load()

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:spaces}
      title={@page_title}
    >
      <:menu>
        <div class="mtop">
          <b>{gettext("Spaces")}</b>
          <span class="d">{gettext("One for each team or project")}</span>
        </div>
        <h4>{gettext("Your spaces")}</h4>
        <.nav :for={s <- @rail.spaces} id={"menu-space-#{s.id}"} navigate={~p"/spaces/#{s.id}"}>
          {s.name}
        </.nav>
      </:menu>
      <:actions :if={@live_action == :list}>
        <.button id="new-space" patch={~p"/spaces/new"} variant="primary">{gettext("New space")}</.button>
      </:actions>

      <div :if={@live_action == :list} class="scroll">
        <p :if={@spaces == []} id="spaces-empty" class="empty">
          {gettext("No spaces yet. Start the first one.")}
        </p>
        <table :if={@spaces != []} id="spaces">
          <thead>
            <tr>
              <th>{gettext("Space")}</th>
              <th>{gettext("Lead")}</th>
              <th>{gettext("Who can join")}</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={s <- @spaces} id={"space-#{s.id}"}>
              <td><b>{s.name}</b><span class="d">{s.purpose}</span></td>
              <td><.who member={s.lead} /></td>
              <td>{access(s.access)}</td>
              <td>
                <%= cond do %>
                  <% s.mine -> %>
                    <.button class="btn small" navigate={~p"/spaces/#{s.id}"}>{gettext("Open")}</.button>
                  <% s.asked -> %>
                    <span class="m">{gettext("Asked")}</span>
                  <% s.access == :open -> %>
                    <div class="acts">
                      <.button class="btn small" phx-click="join" phx-value-id={s.id}>{gettext("Join")}</.button>
                      <.button class="btn small" navigate={~p"/spaces/#{s.id}"}>{gettext(
                        "Look inside"
                      )}</.button>
                    </div>
                  <% true -> %>
                    <.button class="btn small" phx-click="ask" phx-value-id={s.id}>{gettext(
                      "Ask to join"
                    )}</.button>
                <% end %>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <.form :if={@live_action == :new} for={@form} id="space-form" class="stack" phx-submit="create">
        <.input field={@form[:name]} label={gettext("Name")} maxlength="40" required />
        <div>
          <.input
            field={@form[:prefix]}
            label={gettext("Prefix for issues")}
            maxlength="5"
            pattern="[A-Za-z]{2,5}"
            placeholder={gettext("Such as AB, for AB-12")}
          />
          <span class="d">{gettext("2 to 5 letters. Leave it empty to make one from the name.")}</span>
        </div>
        <.input field={@form[:purpose]} label={gettext("What is it for?")} maxlength="120" />
        <.input
          field={@form[:access]}
          type="select"
          label={gettext("Who can join?")}
          options={access_options()}
        />
        <div>
          <.input
            field={@form[:workflow]}
            type="select"
            label={gettext("How does work get finished?")}
            options={Workflow.ready_made()}
          />
          <span class="d">{gettext("You can change every stage later")}</span>
        </div>
        <fieldset>
          <legend><b>{gettext("Which agent roles may work here?")}</b></legend>
          <%!-- So that nothing chosen is known as nothing. --%>
          <input type="hidden" name="space[agent_roles][]" value="" />
          <label :for={r <- @roles}>
            <input
              id={"let-in-#{r.slug}"}
              type="checkbox"
              name="space[agent_roles][]"
              value={r.name}
              checked={r.name in List.wrap(@form.params["agent_roles"])}
            />{r.name}<span class="d">{r.about}</span>
          </label>
          <span class="d">
            {gettext(
              "Its agents can read everything in this space. People do the work of a role that you leave out."
            )}
          </span>
        </fieldset>
        <div class="acts">
          <.button id="create-space" variant="primary">{gettext("Create space")}</.button>
          <.button patch={~p"/spaces"}>{gettext("Cancel")}</.button>
        </div>
      </.form>

      <:foot :if={@live_action == :list}>
        {gettext("Private spaces are listed only for their members")}
      </:foot>
      <:foot :if={@live_action == :new}>{gettext("You'll be its lead")}</:foot>
    </Layouts.app>
    """
  end
end
