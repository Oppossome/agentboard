defmodule AgentboardWeb.PeopleLive do
  @moduledoc "Everyone in the organisation. The owner adds people here. Agents come from their role."
  use AgentboardWeb, :live_view
  import AgentboardWeb.PeopleParts
  alias Agentboard.{Accounts, AgentRoles, Members}
  alias AgentboardWeb.Auth

  @filters %{"people" => :person, "agents" => :agent}

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, socket |> assign(link: nil, sure: nil) |> load()}

  defp load(%{assigns: %{current_scope: scope}} = socket),
    do:
      assign(socket,
        members: Members.list(scope),
        roles: Map.new(AgentRoles.list(scope), &{&1.name, &1.slug})
      )

  @impl true
  def handle_params(params, _uri, socket) do
    show = @filters[params["show"]]

    {:noreply,
     assign(socket,
       show: show,
       sure: nil,
       page_title:
         if(socket.assigns.live_action == :new, do: gettext("Add a person"), else: title(show)),
       form: to_form(%{}, as: :member)
     )}
  end

  @impl true
  def handle_event("typing", %{"member" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :member))}

  def handle_event("add", %{"member" => params}, socket) do
    case Members.add_person(socket.assigns.current_scope, params) do
      {:ok, {person, token}} ->
        {:noreply,
         socket |> show_link(person.name, token) |> load() |> push_patch(to: ~p"/people")}

      error ->
        {:noreply, problem(socket, error)}
    end
  end

  def handle_event("link", %{"member" => id}, socket) do
    member = Enum.find(socket.assigns.members, &(&1.id == id))

    case member && Accounts.make_link(socket.assigns.current_scope, id) do
      {:ok, token} -> {:noreply, show_link(socket, member.name, token)}
      _ -> {:noreply, put_flash(socket, :error, gettext("Only the owner can do that."))}
    end
  end

  def handle_event("allow", %{"member" => id, "on" => on}, socket) do
    case Members.allow(socket.assigns.current_scope, id, "skip_required_review", on == "true") do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved")) |> load()}

      {:error, _} ->
        {:noreply, socket |> refused() |> load()}
    end
  end

  def handle_event("sure", params, socket) do
    member = Enum.find(socket.assigns.members, &(&1.id == params["member"]))
    {:noreply, assign(socket, :sure, member)}
  end

  def handle_event("close", %{"member" => id}, socket) do
    socket = assign(socket, sure: nil, link: nil)

    case Accounts.close(socket.assigns.current_scope, id) do
      {:ok, {member, ended}} ->
        Auth.close_pages(ended)
        message = gettext("The account of %{name} is closed", name: member.name)
        {:noreply, socket |> put_flash(:info, message) |> load()}

      {:error, _} ->
        {:noreply, socket |> refused() |> load()}
    end
  end

  def handle_event("hide-link", _params, socket), do: {:noreply, assign(socket, :link, nil)}

  defp show_link(socket, name, token),
    do: assign(socket, :link, %{name: name, url: url(~p"/link/#{token}")})

  defp problem(socket, {:error, %Ecto.Changeset{} = changeset}),
    do:
      assign(
        socket,
        :form,
        to_form(changeset.params, as: :member, errors: changeset.errors, action: :insert)
      )

  defp problem(socket, {:error, _}),
    do: put_flash(socket, :error, gettext("Only the owner can do that."))

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  defp shown(members, nil), do: members
  defp shown(members, kind), do: Enum.filter(members, &(&1.kind == kind))

  defp title(nil), do: gettext("Everyone")
  defp title(:person), do: gettext("People")
  defp title(:agent), do: gettext("Agents")

  defp here(_, :new), do: nil
  defp here(nil, _), do: :everyone
  defp here(:person, _), do: :people
  defp here(:agent, _), do: :agents

  defp count(members, kind), do: Enum.count(members, &(&1.kind == kind))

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
      <:menu><.people_menu current={here(@show, @live_action)} /></:menu>
      <:actions :if={@live_action == :list && @current_scope.member.owner}>
        <.button id="add-someone" patch={~p"/people/new"} variant="primary">{gettext("Add a person")}</.button>
      </:actions>

      <div :if={@link} id="account-link" class="box">
        <b>{gettext("Send this link to %{name}", name: @link.name)}</b>
        <p>
          {gettext(
            "It works once, within %{days} days, to choose a password. Whoever has it can log in as %{name}, so send it to nobody else. You won't see it again.",
            days: Accounts.link_days(),
            name: @link.name
          )}
        </p>
        <code id="account-link-url" class="cmdbox">{@link.url}</code>
        <.button class="btn small" phx-click="hide-link">{gettext("Done")}</.button>
      </div>

      <.confirm
        :if={@sure}
        id="confirm-close"
        title={gettext("Close the account of %{name} for good?", name: @sure.name)}
        event="close"
        member={@sure}
        yes={gettext("Close account")}
      >
        {if @sure.kind == :agent,
          do:
            gettext(
              "%{name} stops at once and gives back what it has. Nobody else can use the name. What %{name} did stays, and so does what its role remembers. Its role brings another one if there's work for it.",
              name: @sure.name
            )}
        {if @sure.kind == :person,
          do:
            gettext(
              "%{name} is logged out at once, leaves every space and can't come back. Nobody else can use the name. What %{name} did stays. A space that %{name} leads goes to the person who has been in it longest, or to you. A private space that nobody else is in can't be opened by anyone any more.",
              name: @sure.name
            )}
      </.confirm>

      <div :if={@live_action == :list} class="scroll">
        <table id="people">
          <thead>
            <tr>
              <th>{gettext("Name")}</th>
              <th>{gettext("Job or role")}</th>
              <th>{gettext("Works in")}</th>
              <th :if={@current_scope.member.owner}>{gettext("Skips required reviews")}</th>
              <th :if={@current_scope.member.owner}></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={m <- shown(@members, @show)} id={"member-#{m.id}"}>
              <td><.who member={m} /></td>
              <td>
                <.link
                  :if={m.kind == :agent && @roles[m.job]}
                  class="link"
                  navigate={~p"/people/roles/#{@roles[m.job]}"}
                >{m.job}</.link>
                {if m.kind == :person, do: m.job}
                <span :if={m.owner} class="chip ok">{gettext("Owner")}</span>
              </td>
              <td class="m">{works_in(m, "")}</td>
              <td :if={@current_scope.member.owner}>
                <.switch
                  :if={m.kind == :person}
                  id={"allow-#{m.id}"}
                  event="allow"
                  about={{"member", m.id}}
                  on={"skip_required_review" in m.permissions}
                  label={gettext("%{name} can skip a review that you require", name: m.name)}
                />
              </td>
              <td :if={@current_scope.member.owner}>
                <div class="acts">
                  <.button
                    :if={m.kind == :person}
                    class="btn small new-link"
                    phx-click="link"
                    phx-value-member={m.id}
                  >{gettext("New password link")}</.button>
                  <.button
                    :if={!m.owner}
                    class="btn small close-account"
                    phx-click="sure"
                    phx-value-member={m.id}
                  >{gettext("Close account…")}</.button>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <p :if={@live_action == :list && @current_scope.member.owner} class="m under">
        {gettext(
          "Where you require a person for security or data work, nobody can skip that review unless you allow it here. They also need a role in the space that lets them skip reviews, such as its lead."
        )}
      </p>

      <.form
        :if={@live_action == :new}
        for={@form}
        id="member-form"
        class="stack"
        phx-change="typing"
        phx-submit="add"
      >
        <.input
          field={@form[:name]}
          label={gettext("Name, such as dana")}
          autocapitalize="none"
          maxlength="30"
          required
        />
        <.input
          field={@form[:job]}
          label={gettext("Job")}
          maxlength="60"
        />
        <div class="acts">
          <.button id="add-member" variant="primary">{gettext("Add")}</.button>
          <.button patch={~p"/people"}>{gettext("Cancel")}</.button>
        </div>
      </.form>

      <:foot :if={@live_action == :new}>
        {gettext("They get a link to choose a password. Agents come by themselves, from their role.")}
      </:foot>
      <:foot :if={@live_action == :list}>
        {ngettext("1 person", "%{count} people", count(@members, :person))} {gettext("and")} {ngettext(
          "1 agent",
          "%{count} agents",
          count(@members, :agent)
        )}
      </:foot>
    </Layouts.app>
    """
  end
end
