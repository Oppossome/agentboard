defmodule AgentboardWeb.PeopleLive do
  @moduledoc "Everyone in the organisation. The owner adds people and agents here."
  use AgentboardWeb, :live_view
  import AgentboardWeb.PeopleParts
  import AgentboardWeb.RunParts, only: [dollars: 1]
  alias Agentboard.{Accounts, Jobs, Members}
  alias AgentboardWeb.Auth

  @filters %{"people" => :person, "agents" => :agent}

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, socket |> assign(link: nil, sure: nil) |> load()}

  defp load(%{assigns: %{current_scope: scope}} = socket),
    do: assign(socket, members: Members.list(scope), jobs: Jobs.list(scope))

  # 5 and 0.25, not 5.0.
  defp plain(millionths),
    do:
      millionths
      |> Decimal.new()
      |> Decimal.div(1_000_000)
      |> Decimal.normalize()
      |> Decimal.to_string(:normal)

  @impl true
  def handle_params(%{"member" => id}, _uri, socket) do
    agent = Enum.find(socket.assigns.members, &(&1.id == id and &1.kind == :agent))

    if agent && socket.assigns.current_scope.member.owner do
      form =
        to_form(
          %{
            "job" => agent.job,
            "model" => agent.model,
            "dollars" => plain(agent.budget)
          },
          as: :member
        )

      {:noreply,
       assign(socket,
         show: nil,
         sure: nil,
         changing: agent,
         page_title: gettext("Change %{name}", name: agent.name),
         form: form
       )}
    else
      {:noreply, push_patch(socket, to: ~p"/people")}
    end
  end

  def handle_params(params, _uri, socket) do
    show = @filters[params["show"]]

    {:noreply,
     assign(socket,
       show: show,
       sure: nil,
       page_title:
         if(socket.assigns.live_action == :new, do: gettext("Add someone"), else: title(show)),
       form: to_form(%{"kind" => "person"}, as: :member)
     )}
  end

  @impl true
  def handle_event("typing", %{"member" => params}, socket) do
    # An agent starts with a job that there is, and some money.
    params =
      if params["kind"] == "agent" and socket.assigns.form.params["kind"] != "agent",
        do: Map.merge(params, %{"job" => "Engineer", "dollars" => "5"}),
        else: params

    {:noreply, assign(socket, :form, to_form(params, as: :member))}
  end

  def handle_event("change", %{"member" => params}, %{assigns: assigns} = socket) do
    case Members.change_agent(assigns.current_scope, assigns.changing.id, params) do
      {:ok, agent} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Saved %{name}", name: agent.name))
         |> load()
         |> push_patch(to: ~p"/people")}

      error ->
        {:noreply, problem(socket, error)}
    end
  end

  def handle_event("add", %{"member" => %{"kind" => "agent"} = params}, socket) do
    case Members.add_agent(socket.assigns.current_scope, params) do
      {:ok, agent} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} is here now", name: agent.name))
         |> load()
         |> push_patch(to: ~p"/people")}

      error ->
        {:noreply, problem(socket, error)}
    end
  end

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
        {:noreply,
         socket
         |> put_back()
         |> put_flash(:error, gettext("That didn't work. Try again."))
         |> load()}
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
        {:noreply, socket |> put_flash(:error, gettext("That didn't work. Try again.")) |> load()}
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
  defp here(_, :change), do: nil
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
        <.button id="add-someone" patch={~p"/people/new"} variant="primary">{gettext("Add someone")}</.button>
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
              "%{name} stops at once, gives back what it has and leaves every space. Nobody else can use the name. What %{name} did stays.",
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
              <th>{gettext("Job")}</th>
              <th>{gettext("Works in")}</th>
              <th :if={@current_scope.member.owner}>{gettext("Skips required reviews")}</th>
              <th :if={@current_scope.member.owner}></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={m <- shown(@members, @show)} id={"member-#{m.id}"}>
              <td><.who member={m} /></td>
              <td>
                {m.job} <span :if={m.owner} class="chip ok">{gettext("Owner")}</span>
                <span :if={m.kind == :agent} class="d">
                  {if m.model,
                    do:
                      gettext("%{model}, up to %{budget} a day",
                        model: m.model,
                        budget: dollars(m.budget)
                      ),
                    else: gettext("No model yet, so it doesn't work")}
                </span>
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
                    :if={m.kind == :agent}
                    class="btn small change-agent"
                    patch={~p"/people/#{m.id}/change"}
                  >{gettext("Change")}</.button>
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
        :if={@live_action == :change}
        for={@form}
        id="agent-form"
        class="stack"
        phx-change="typing"
        phx-submit="change"
      >
        <.agent_fields form={@form} jobs={@jobs} />
        <div class="acts">
          <.button id="save-agent" variant="primary">{gettext("Save")}</.button>
          <.button patch={~p"/people"}>{gettext("Cancel")}</.button>
        </div>
      </.form>

      <.form
        :if={@live_action == :new}
        for={@form}
        id="member-form"
        class="stack"
        phx-change="typing"
        phx-submit="add"
      >
        <.input
          name="member[kind]"
          id="member_kind"
          value={@form.params["kind"]}
          type="select"
          label={gettext("Person or agent?")}
          options={[{gettext("Person"), "person"}, {gettext("Agent"), "agent"}]}
        />
        <.input
          field={@form[:name]}
          label={gettext("Name, such as dana or coder-1")}
          autocapitalize="none"
          maxlength="30"
          required
        />
        <.agent_fields :if={@form.params["kind"] == "agent"} form={@form} jobs={@jobs} />
        <.input
          :if={@form.params["kind"] != "agent"}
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
        {gettext("A person gets a link to choose a password. An agent never has one.")}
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
