defmodule AgentboardWeb.SpaceLive do
  @moduledoc "One space: what happened in it, who is in it, and its rules. Its chat is `ChatLive`."
  use AgentboardWeb, :live_view
  import AgentboardWeb.{Happened, PeopleParts, RoleParts, RunParts, SpaceParts}
  alias Agentboard.Members.AgentRole
  alias Agentboard.{Issues, AgentRoles, Chats, Events, Members, Runs, Spaces}

  @filters %{"people" => :person, "agents" => :agent}
  # The limits that go up and down: the setting, by how much, and the most it can be.
  # Any number is less than `:infinity`.
  @amounts %{
    "money" => {:money, 5, :infinity},
    "hours" => {:answer_hours, 1, 168},
    "speak" => {:speak, 1, 50},
    "deep" => {:deep, 1, 10}
  }

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)

    {:ok,
     socket
     |> assign(id: id, by: nil, last: 0, sure: nil, changing: nil, form: nil)
     |> stream_configure(:events, dom_id: &"event-#{&1.number}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = socket |> assign(by: @filters[params["by"]], sure: nil, form: nil) |> load()
    {:noreply, if(socket.redirected, do: socket, else: load_events(socket))}
  end

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, members} <- Spaces.members(scope, id),
         {:ok, {settings, version}} <- Spaces.settings(scope, id),
         {:ok, roles} <- Spaces.roles(scope, id),
         {:ok, crews} <- Spaces.agent_roles(scope, id),
         {:ok, ready} <- Runs.readiness(scope, id),
         {:ok, chats} <- Chats.list(scope, id) do
      inside = MapSet.new(members, & &1.id)
      manages? = :manage_members in space.may
      let_in = MapSet.new(crews, & &1.role.name)

      assign(socket,
        page_title: space.name,
        space: space,
        chats: chats,
        members: Enum.filter(members, &(&1.kind == :person)),
        crews: crews,
        waiting: waiting(socket),
        settings: settings,
        version: version,
        not_ready: not_ready(ready),
        lead?: space.lead_id == scope.member.id,
        roles: roles,
        reach: reach(roles, members, scope.member),
        outside:
          if(manages?,
            do: for(m <- Members.list(scope), m.kind == :person and m.id not in inside, do: m),
            else: []
          ),
        other_roles:
          if(manages?,
            do: for(r <- AgentRoles.list(scope), r.name not in let_in, do: r),
            else: []
          )
      )
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  # How many issues are Ready for each role. Only the page with the members shows that.
  defp waiting(%{assigns: %{live_action: :members, current_scope: scope, id: id}}) do
    {:ok, issues} = Issues.for_agents(scope, id)
    Enum.frequencies_by(issues, fn {_, {role, _}} -> role end)
  end

  defp waiting(_), do: %{}

  defp load_events(%{assigns: %{live_action: :activity} = assigns} = socket) do
    case Events.recent(assigns.current_scope, assigns.id, by: assigns.by) do
      {:ok, events} ->
        socket
        |> assign(empty?: events == [], first: first(events), last: last(events))
        |> stream(:events, events, reset: true)

      {:error, _} ->
        load(socket)
    end
  end

  defp load_events(socket), do: socket

  defp first(events), do: events |> List.last(%{number: 1}) |> Map.fetch!(:number)
  defp last([]), do: 0
  defp last([event | _]), do: event.number

  @impl true
  def handle_event("earlier", _params, %{assigns: assigns} = socket) do
    case Events.recent(assigns.current_scope, assigns.id, by: assigns.by, before: assigns.first) do
      {:ok, events} ->
        {:noreply, socket |> assign(:first, first(events)) |> stream(:events, events, at: -1)}

      {:error, _} ->
        {:noreply, load(socket)}
    end
  end

  def handle_event("bring-in", %{"member" => ""}, socket), do: {:noreply, socket}

  def handle_event("bring-in", %{"member" => "role:" <> name}, socket) do
    act(
      socket,
      &Spaces.let_in_role(&1, &2, name),
      &gettext("Agents with the role %{role} work here now", role: &1.name)
    )
  end

  def handle_event("bring-in", %{"member" => id}, socket) do
    act(socket, &Spaces.bring_in(&1, &2, id), &gettext("%{name} is in now", name: &1.name))
  end

  def handle_event("remove", %{"member" => id}, socket) do
    act(
      socket,
      &Spaces.remove(&1, &2, id),
      &gettext("%{name} can't see this space any more", name: &1.name)
    )
  end

  def handle_event("limit", %{"limit" => given}, socket) do
    [{slug, most}] = Map.to_list(given)
    crew = Enum.find(socket.assigns.crews, &(&1.role.slug == slug))

    most =
      case Integer.parse(most) do
        {n, ""} -> n
        _ -> nil
      end

    act(
      socket,
      &Spaces.limit_role(&1, &2, crew && crew.role.name, most),
      &gettext("Saved for the role %{role}", role: &1.name)
    )
  end

  def handle_event("remove-role", %{"role" => name}, socket) do
    act(
      socket,
      &Spaces.remove_agent_role(&1, &2, name),
      &gettext("No agent with the role %{role} works here any more", role: &1.name)
    )
  end

  def handle_event("sure", params, socket) do
    member = Enum.find(socket.assigns.members, &(&1.id == params["member"]))
    {:noreply, assign(socket, :sure, member)}
  end

  def handle_event("make-lead", %{"member" => id}, socket) do
    act(
      socket,
      &Spaces.hand_over(&1, &2, id),
      &gettext("%{name} leads this space now", name: &1.name)
    )
  end

  def handle_event("leave", _params, socket) do
    case Spaces.leave(socket.assigns.current_scope, socket.assigns.id) do
      {:ok, space} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("You left %{space}", space: space.name))
         |> push_navigate(to: ~p"/spaces")}

      {:error, _} ->
        {:noreply, socket |> refused() |> load()}
    end
  end

  def handle_event("role", %{"role" => given}, socket) do
    [{id, key}] = Map.to_list(given)

    act(
      socket,
      &Spaces.give_role(&1, &2, id, key),
      &gettext("%{name} has another role now", name: &1.name)
    )
  end

  def handle_event("allow", %{"role" => about, "on" => on}, socket) do
    [{key, permission}] = Map.to_list(about)

    act(
      socket,
      &Spaces.allow_role(&1, &2, key, permission, on == "true"),
      &gettext("Saved for everyone with the role %{role}", role: role(&1.name))
    )
  end

  def handle_event("role-form", params, socket) do
    role = Enum.find(socket.assigns.roles, &(&1.key == params["role"]))
    open? = role != nil or params["new"] == "true"

    form =
      if open?,
        do: to_form(if(role, do: %{"name" => role.name}, else: new_role()), as: :role)

    {:noreply, assign(socket, changing: role, form: form)}
  end

  def handle_event("typing", %{"role" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :role))}

  def handle_event("save-role", %{"role" => params}, %{assigns: assigns} = socket) do
    result =
      if assigns.changing,
        do: Spaces.rename_role(assigns.current_scope, assigns.id, assigns.changing.key, params),
        else: Spaces.add_role(assigns.current_scope, assigns.id, params, params["like"])

    case result do
      {:ok, role} ->
        {:noreply,
         socket
         |> assign(form: nil)
         |> put_flash(:info, gettext("Saved %{role}", role: role(role.name)))
         |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        form = to_form(params, as: :role, errors: changeset.errors, action: :save)
        {:noreply, assign(socket, :form, form)}

      {:error, _} ->
        {:noreply, socket |> refused() |> load()}
    end
  end

  def handle_event("delete-role", %{"role" => key}, socket) do
    act(
      assign(socket, :form, nil),
      &Spaces.delete_role(&1, &2, key),
      &gettext("Deleted %{role}", role: role(&1.name))
    )
  end

  def handle_event("rule", %{"rule" => rule, "on" => on}, socket),
    do: rules(socket, %{rule => on})

  def handle_event(event, %{"by" => by}, socket) when is_map_key(@amounts, event) do
    {key, step, most} = @amounts[event]
    new = Map.fetch!(socket.assigns.settings, key) + if(by == "1", do: step, else: -step)
    rules(socket, %{"#{key}" => new |> max(0) |> min(most)})
  end

  def handle_event("add-word", %{"word" => word}, socket), do: add(socket, :touch, word)
  def handle_event("remove-word", %{"word" => word}, socket), do: remove(socket, :touch, word)

  def handle_event("add-command", %{"command" => command}, socket),
    do: add(socket, :command_list, command)

  def handle_event("remove-command", %{"command" => command}, socket),
    do: remove(socket, :command_list, command)

  def handle_event("settings", %{"settings" => params}, socket) do
    rules(socket, Map.reject(params, fn {key, _} -> String.starts_with?(key, "_unused_") end))
  end

  def handle_event("join", _params, socket) do
    act(socket, &Spaces.join/2, &gettext("You joined %{space}", space: &1.name))
  end

  defp add(socket, key, text) do
    if String.trim(text) == "",
      do: {:noreply, socket},
      else: rules(socket, %{"#{key}" => Map.fetch!(socket.assigns.settings, key) ++ [text]})
  end

  defp remove(socket, key, text),
    do: rules(socket, %{"#{key}" => List.delete(Map.fetch!(socket.assigns.settings, key), text)})

  defp rules(socket, rules),
    do: act(socket, &Spaces.change_settings(&1, &2, rules), fn _ -> gettext("Saved") end)

  defp act(%{assigns: assigns} = socket, change, message) do
    socket = assign(socket, :sure, nil)

    case change.(assigns.current_scope, assigns.id) do
      {:ok, result} ->
        {:noreply, socket |> put_flash(:info, message.(result)) |> load()}

      {:error, _} ->
        {:noreply, socket |> refused() |> load()}
    end
  end

  @impl true
  def handle_info({:agentboard, :organisation_changed}, socket), do: {:noreply, load(socket)}

  # Asks for everything after the last one, also when a message got lost.
  def handle_info(
        {:agentboard, {:event, _, _}},
        %{assigns: %{live_action: :activity} = assigns} = socket
      ) do
    case Events.since(assigns.current_scope, assigns.id, assigns.last) do
      {:ok, []} ->
        {:noreply, socket}

      {:ok, events} ->
        shown = Enum.filter(events, &(assigns.by in [nil, &1.actor && &1.actor.kind]))

        socket =
          assign(socket, last: List.last(events).number, empty?: assigns.empty? and shown == [])

        {:noreply, Enum.reduce(shown, socket, &stream_insert(&2, :events, &1, at: 0))}

      {:error, _} ->
        {:noreply, load(socket)}
    end
  end

  def handle_info({:agentboard, _}, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={tab_name(@live_action)}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={@live_action} /></:menu>

      <:actions :if={!@space.mine}>
        <.button id="join-space" variant="primary" phx-click="join">{gettext("Join")}</.button>
      </:actions>
      <:actions :if={@live_action == :activity}>
        <nav class="seg" aria-label={gettext("Who did it")}>
          <.link patch={~p"/spaces/#{@space.id}/activity"} aria-current={@by == nil && "true"}>{gettext(
            "Everyone"
          )}</.link>
          <.link
            id="only-people"
            patch={~p"/spaces/#{@space.id}/activity?by=people"}
            aria-current={@by == :person && "true"}
          >{gettext("People")}</.link>
          <.link
            id="only-agents"
            patch={~p"/spaces/#{@space.id}/activity?by=agents"}
            aria-current={@by == :agent && "true"}
          >{gettext("Agents")}</.link>
        </nav>
      </:actions>
      <:actions :if={@live_action == :roles && :manage_roles in @reach}>
        <.button id="new-role" variant="primary" phx-click="role-form" phx-value-new="true">
          {gettext("New role")}
        </.button>
      </:actions>
      <:actions :if={@live_action == :members && (@outside != [] || @other_roles != [])}>
        <form id="bring-in" phx-change="bring-in">
          <select name="member" class="sel" aria-label={gettext("Bring someone in")}>
            <option value="">{gettext("Bring someone in…")}</option>
            <option :for={m <- @outside} value={m.id}>
              {Enum.join([m.name | List.wrap((m.job != "" && m.job) || nil)], ", ")}
            </option>
            <option :for={r <- @other_roles} value={AgentRole.key(r)}>
              {gettext("Agents: %{role}", role: r.name)}
            </option>
          </select>
        </form>
      </:actions>

      <div :if={@live_action == :activity}>
        <p :if={@empty?} id="activity-empty" class="empty">{gettext("Nothing yet.")}</p>
        <div id="events" phx-update="stream">
          <.happened :for={{id, event} <- @streams.events} id={id} event={event} />
        </div>
        <div :if={@first > 1 && !@empty?} class="acts">
          <.button id="earlier" class="btn small" phx-click="earlier">{gettext("Show earlier")}</.button>
        </div>
      </div>

      <.confirm
        :if={@live_action == :members && @sure && @sure.id == @current_scope.member.id}
        id="confirm-leave"
        title={gettext("Leave %{space}?", space: @space.name)}
        event="leave"
        member={@sure}
        yes={gettext("Leave")}
      >
        {leaving(@space.access)}
      </.confirm>
      <.confirm
        :if={@live_action == :members && @sure && @sure.id != @current_scope.member.id}
        id="confirm-lead"
        title={gettext("Make %{name} the lead?", name: @sure.name)}
        event="make-lead"
        member={@sure}
        yes={gettext("Make lead")}
      >
        {gettext(
          "You're a member like others then, and only %{name} can give it back to you.",
          name: @sure.name
        )}
      </.confirm>

      <h4 :if={@live_action == :members}>{gettext("People")}</h4>
      <div :if={@live_action == :members} class="scroll">
        <table id="members">
          <thead>
            <tr>
              <th>{gettext("Name")}</th>
              <th>{gettext("Job")}</th>
              <th>{gettext("Role")}</th>
              <th>{gettext("Also works in")}</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={m <- @members} id={"member-#{m.id}"}>
              <td><.who member={m} /></td>
              <td>{m.job}</td>
              <td>
                <% given = given(@reach, @roles, m, @current_scope.member) %>
                <.pick
                  :if={given != []}
                  id={"role-#{m.id}"}
                  event="role"
                  name={"role[#{m.id}]"}
                  saved={m.role}
                  options={for r <- given, do: {role(r.name), r.key}}
                  label={gettext("Role of %{name}", name: m.name)}
                />
                <span
                  :if={given == []}
                  class={["chip", m.role == "lead" && "ok"]}
                >
                  {role(Enum.find(@roles, &(&1.key == m.role)).name)}
                </span>
              </td>
              <td class="m">{works_in(m, gettext("Only here"))}</td>
              <td>
                <div class="acts">
                  <.button
                    :if={@lead? && m.id != @space.lead_id}
                    class="btn small make-lead"
                    phx-click="sure"
                    phx-value-member={m.id}
                  >{gettext("Make lead…")}</.button>
                  <.button
                    :if={removes?(@reach, @roles, m, @current_scope.member)}
                    class="btn small remove"
                    phx-click="remove"
                    phx-value-member={m.id}
                  >{gettext("Remove")}</.button>
                  <.button
                    :if={!@lead? && m.id == @current_scope.member.id}
                    id="leave"
                    class="btn small"
                    phx-click="sure"
                    phx-value-member={m.id}
                  >{gettext("Leave…")}</.button>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <.crews
        :if={@live_action == :members}
        crews={@crews}
        waiting={@waiting}
        stages={@settings.workflow.stages}
        may?={:manage_members in @space.may}
      />

      <div :if={@live_action == :roles}>
        <.role_form :if={@form} form={@form} changing={@changing} roles={@roles} reach={@reach} />
        <.role_table roles={@roles} reach={@reach} />
        <p class="m under">
          {gettext(
            "These roles are for people, and only for this space. The lead may do everything here, so that role never changes. What agents may do is up to their agent role, under People."
          )}
        </p>
        <p :if={!@settings.skip_review} id="no-skipping" class="m">
          {gettext("The rules here say that nobody skips a review, whatever their role allows.")}
        </p>
      </div>

      <div :if={@live_action == :rules}>
        <div :if={:change_settings not in @space.may} id="not-lead" class="box">
          {gettext("Your role here doesn't let you change these.")}
        </div>
        <div class="rules">
          <section>
            <h4>{gettext("Who can join")}</h4>
            <div class="line">
              <div>
                <b>{access(@space.access)}</b>
                <span class="d">{access_meaning(@space.access)}</span>
              </div>
              <.pick
                id="settings"
                event="settings"
                name="settings[access]"
                saved={@space.access}
                options={access_options()}
                label={gettext("Who can join")}
                disabled={:change_settings not in @space.may}
              />
            </div>
          </section>
          <section>
            <h4>{gettext("Reviews")}</h4>
            <div class="line">
              <div>
                <b>{gettext("A review can be skipped")}</b>
                <span class="d">
                  {gettext(
                    "By those whose role allows it, with a reason that everyone here can see. It never counts as an approval."
                  )}
                </span>
              </div>
              <.switch
                id="skip-review"
                event="rule"
                about={{"rule", "skip_review"}}
                on={@settings.skip_review}
                label={gettext("A review can be skipped")}
                disabled={:change_settings not in @space.may}
              />
            </div>
            <div class="line">
              <div>
                <b>{gettext("Touches logins or permissions")}</b>
                <span class="d">
                  {gettext(
                    "An issue does, if it changes a file with one of these in its path. The workflow can send those to a person."
                  )}
                </span>
              </div>
            </div>
            <.entries
              id="touch"
              name="word"
              items={@settings.touch}
              longest="100"
              none={gettext("Nothing counts as that.")}
              add={gettext("Add a part of a path")}
              may?={:change_settings in @space.may}
            />
          </section>
          <section>
            <h4>{gettext("Limits for agents")}</h4>
            <div class="line">
              <div>
                <b>{gettext("Money")}</b>
                <span class="d">
                  {gettext("All agents here together, in a day. A day starts at midnight UTC.")}
                </span>
              </div>
              <.amount id="money" at={@settings.money} may?={:change_settings in @space.may}>
                ${@settings.money}
              </.amount>
            </div>
          </section>
          <section>
            <h4>{gettext("Delegating")}</h4>
            <div class="line">
              <div>
                <b>{gettext("How far work can be handed down")}</b>
                <span class="d">
                  {if @settings.deep == 0,
                    do: gettext("Agents do all of their work themselves"),
                    else:
                      gettext(
                        "An agent can hand parts of its work to others, with some of its own money"
                      )}
                </span>
              </div>
              <.amount
                id="deep"
                at={@settings.deep}
                most={most("deep")}
                may?={:change_settings in @space.may}
              >
                {if @settings.deep == 0,
                  do: gettext("Not at all"),
                  else: ngettext("1 level", "%{count} levels", @settings.deep)}
              </.amount>
            </div>
          </section>
          <section>
            <h4>{gettext("Waiting")}</h4>
            <div class="line">
              <div>
                <b>{gettext("Small questions")}</b>
                <span class="d">
                  {if @settings.answer_hours == 0,
                    do: gettext("Every question of an agent waits for an answer"),
                    else:
                      gettext(
                        "After this time, what the agent recommended counts. Never for security or data work, or to allow something"
                      )}
                </span>
              </div>
              <.amount
                id="hours"
                at={@settings.answer_hours}
                most={most("hours")}
                may?={:change_settings in @space.may}
              >
                {if @settings.answer_hours == 0,
                  do: gettext("Never"),
                  else: ngettext("1 hour", "%{count} hours", @settings.answer_hours)}
              </.amount>
            </div>
          </section>
          <section>
            <h4>{gettext("Speaking up")}</h4>
            <div class="line">
              <div>
                <b>{gettext("How often an agent does")}</b>
                <span class="d">
                  {gettext("In a day, without being mentioned, and only in chats that allow it")}
                </span>
              </div>
              <.amount
                id="speak"
                at={@settings.speak}
                most={most("speak")}
                may?={:change_settings in @space.may}
              >
                {if @settings.speak == 0,
                  do: gettext("Never"),
                  else: ngettext("1 time", "%{count} times", @settings.speak)}
              </.amount>
            </div>
          </section>
          <section>
            <h4>{gettext("Files and commands")}</h4>
            <p :if={@not_ready} id="not-ready" class="m">{@not_ready}</p>
            <div class="line">
              <div>
                <b>{gettext("Scripts in artifacts")}</b>
                <span class="d">
                  {gettext(
                    "Without them, the pages that agents publish still open, but charts and buttons may not work. Good for a space with sensitive data."
                  )}
                </span>
              </div>
              <.switch
                id="scripts"
                event="rule"
                about={{"rule", "scripts"}}
                on={@settings.scripts}
                label={gettext("Scripts in artifacts")}
                disabled={:change_settings not in @space.may}
              />
            </div>
            <div class="line">
              <div>
                <b>{gettext("Agents can change files")}</b>
                <span class="d">
                  {gettext(
                    "In a copy of the project for each issue. What they hand in is a commit, and goes into the project after its checks."
                  )}
                </span>
              </div>
              <.switch
                id="files"
                event="rule"
                about={{"rule", "files"}}
                on={@settings.files}
                label={gettext("Agents can change files")}
                disabled={:change_settings not in @space.may}
              />
            </div>
            <div class="line">
              <div>
                <b>{gettext("Running commands")}</b>
                <span class="d">
                  {if @settings.files,
                    do: gettext("Only inside that copy, without a network, passwords or keys"),
                    else: gettext("Not without files, because commands can change them too")}
                </span>
              </div>
              <.pick
                id="commands"
                event="settings"
                name="settings[commands]"
                saved={@settings.commands}
                options={[
                  {gettext("Any command"), "any"},
                  {gettext("Only from the list"), "list"},
                  {gettext("Not here"), "none"}
                ]}
                label={gettext("Running commands")}
                disabled={:change_settings not in @space.may or not @settings.files}
              />
            </div>
            <.entries
              :if={@settings.commands == :list}
              id="command-list"
              name="command"
              items={@settings.command_list}
              longest="200"
              none={gettext("No commands on the list yet.")}
              add={gettext("Add a command")}
              may?={:change_settings in @space.may}
            >
              <span class="d">
                {gettext(
                  "Agents run them exactly like this, with nothing added. They can ask for others."
                )}
              </span>
            </.entries>

            <div class="line">
              <div>
                <b>{gettext("How the tests run")}</b>
                <span class="d">
                  {gettext(
                    "Before an agent checks work, where the workflow says so, and when two changes come together. In a new copy, without a network. Empty means no tests."
                  )}
                </span>
              </div>
            </div>
            <form id={"tests-#{@version}"} class="cmds" phx-submit="settings">
              <input
                id="tests"
                class="entry"
                name="settings[tests]"
                value={@settings.tests}
                maxlength="500"
                autocomplete="off"
                spellcheck="false"
                placeholder={gettext("Such as %{command}", command: "mix test")}
                aria-label={gettext("How the tests run")}
                disabled={:change_settings not in @space.may}
              />
              <button :if={:change_settings in @space.may} class="btn small">{gettext("Save")}</button>
            </form>
          </section>
        </div>
      </div>

      <:foot :if={@live_action == :activity}>
        {gettext(
          "Everything that happened here, newest first. Messages stay in the chat. Nothing can be removed from it."
        )}
      </:foot>
      <:foot :if={@live_action == :members}>
        {gettext(
          "Led by %{lead}. Someone brought in keeps the spaces they're already in. Which agent of a role comes is up to the role.",
          lead: @space.lead.name
        )}
      </:foot>
      <:foot :if={@live_action == :roles}>
        {gettext("You can only give what you may do yourself")}
      </:foot>
      <:foot :if={@live_action == :rules}>
        {gettext("A space can be stricter than the organisation, never looser")}
      </:foot>
    </Layouts.app>
    """
  end

  attr :crews, :list, required: true, doc: "as `Agentboard.Spaces.agent_roles/2` returns them"
  attr :waiting, :map, required: true, doc: "how many issues are Ready for a role, by its name"
  attr :stages, :list, required: true
  attr :may?, :boolean, required: true

  defp crews(assigns) do
    ~H"""
    <h4>{gettext("Agent roles")}</h4>
    <p :if={@crews == []} id="no-crews" class="m">
      {gettext("No agents work here. Bring in a role, and its agents come when there's work.")}
    </p>
    <div :if={@crews != []} class="scroll">
      <table id="agent-roles">
        <thead>
          <tr>
            <th>{gettext("Role")}</th>
            <th>{gettext("At most here at once")}</th>
            <th>{gettext("At work here")}</th>
            <th>{gettext("Takes work from")}</th>
            <th></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={c <- @crews} id={"crew-#{c.role.slug}"}>
            <td>
              <.link class="link" navigate={~p"/people/roles/#{c.role.slug}"}>{c.role.name}</.link>
              <span class="d">{c.role.about}</span>
              <span :if={c.lacks} class="chip warn">{why_not(c.role.name, c.lacks)}</span>
            </td>
            <td>
              <.pick
                id={"limit-#{c.role.slug}"}
                event="limit"
                name={"limit[#{c.role.slug}]"}
                saved={c.most}
                options={limits(c)}
                label={gettext("At most this many with the role %{role} here", role: c.role.name)}
                disabled={!@may?}
              />
            </td>
            <td>
              {c.working}
              <span :if={n = @waiting[c.role.name]} class="d">
                {ngettext("1 issue waits", "%{count} issues wait", n)}
              </span>
            </td>
            <td class="m">{takes(@stages, c.role.name)}</td>
            <td>
              <.button
                :if={@may?}
                class="btn small remove-role"
                phx-click="remove-role"
                phx-value-role={c.role.name}
              >{gettext("Remove")}</.button>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  # One that is higher than the limit of the role can be saved from before.
  defp limits(%{role: role, most: most}) do
    numbers = Enum.uniq(Enum.to_list(0..role.most//1) ++ List.wrap(most))

    [{gettext("%{n}, as everywhere", n: role.most), ""}] ++
      for n <- numbers, do: {if(n == 0, do: gettext("None for now"), else: n), n}
  end

  defp takes(stages, name) do
    case for(s <- stages, s.who == :agent and s.job == name, do: s.name) do
      [] -> gettext("What it's asked to do")
      names -> Enum.join(names, ", ")
    end
  end

  attr :id, :string, required: true
  attr :name, :string, required: true, doc: "what one is called in `add-…` and `remove-…`"
  attr :items, :list, required: true
  attr :longest, :string, required: true
  attr :none, :string, required: true
  attr :add, :string, required: true
  attr :may?, :boolean, required: true
  slot :inner_block

  # A list of texts in the rules, to add to and remove from.
  defp entries(assigns) do
    ~H"""
    <div id={@id} class="cmds">
      <span :for={item <- @items} class="cmd">
        <code>{item}</code>
        <button
          :if={@may?}
          type="button"
          phx-click={"remove-#{@name}"}
          {%{"phx-value-#{@name}" => item}}
          aria-label={gettext("Remove %{command}", command: item)}
        >×</button>
      </span>
      <span :if={@items == []} class="m">{@none}</span>
      <%!-- Another id after each change, so that the field is empty again. --%>
      <form :if={@may?} id={"add-#{@name}-#{length(@items)}"} phx-submit={"add-#{@name}"}>
        <input
          class="entry"
          name={@name}
          maxlength={@longest}
          autocomplete="off"
          aria-label={@add}
          placeholder={@add}
        />
        <button class="btn small">{gettext("Add")}</button>
      </form>
      {render_slot(@inner_block)}
    </div>
    """
  end

  defp most(amount), do: elem(@amounts[amount], 2)

  defp leaving(:open), do: gettext("You can join again whenever you like.")
  defp leaving(:by_request), do: gettext("To come back, you have to ask again.")

  defp leaving(:private),
    do: gettext("You won't see it any more. To come back, someone in it has to bring you in.")

  defp access_meaning(:open), do: gettext("Anyone in the organisation can read it and join")

  defp access_meaning(:by_request),
    do: gettext("Everyone sees the name, and can ask to be let in")

  defp access_meaning(:private), do: gettext("Only its members know it exists")
end
