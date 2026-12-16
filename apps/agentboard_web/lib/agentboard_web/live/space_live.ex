defmodule AgentboardWeb.SpaceLive do
  @moduledoc "One space: what happened in it, who is in it, and its rules. Its chat is `ChatLive`."
  use AgentboardWeb, :live_view
  import AgentboardWeb.SpaceParts
  alias Agentboard.{Chats, Events, Members, Spaces}

  @filters %{"people" => :person, "agents" => :agent}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)

    {:ok,
     socket
     |> assign(id: id, by: nil, last: 0, sure: nil)
     |> stream_configure(:events, dom_id: &"event-#{&1.number}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = socket |> assign(by: @filters[params["by"]], sure: nil) |> load()
    {:noreply, if(socket.redirected, do: socket, else: load_events(socket))}
  end

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, members} <- Spaces.members(scope, id),
         {:ok, chats} <- Chats.list(scope, id) do
      lead? = space.lead_id == scope.member.id
      inside = MapSet.new(members, & &1.id)

      assign(socket,
        page_title: space.name,
        space: space,
        chats: chats,
        members: members,
        lead?: lead?,
        outside: if(lead?, do: Enum.reject(Members.list(scope), &(&1.id in inside)), else: [])
      )
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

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
        {:noreply, socket |> put_flash(:error, gettext("That didn't work. Try again.")) |> load()}
    end
  end

  def handle_event("settings", %{"settings" => params}, socket) do
    params = Map.reject(params, fn {key, _} -> String.starts_with?(key, "_unused_") end)
    act(socket, &Spaces.change_settings(&1, &2, params), fn _ -> gettext("Saved") end)
  end

  def handle_event("join", _params, socket) do
    act(socket, &Spaces.join/2, &gettext("You joined %{space}", space: &1.name))
  end

  defp act(%{assigns: assigns} = socket, change, message) do
    socket = assign(socket, :sure, nil)

    case change.(assigns.current_scope, assigns.id) do
      {:ok, result} ->
        {:noreply, socket |> put_flash(:info, message.(result)) |> load()}

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, gettext("That didn't work. Try again.")) |> load()}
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
        shown = Enum.filter(events, &(assigns.by in [nil, &1.actor.kind]))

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
      <:actions :if={@live_action == :members && @outside != []}>
        <form id="bring-in" phx-change="bring-in">
          <select name="member" class="sel" aria-label={gettext("Bring someone in")}>
            <option value="">{gettext("Bring someone in…")}</option>
            <option :for={m <- @outside} value={m.id}>
              {Enum.join([m.name | List.wrap((m.job != "" && m.job) || nil)], ", ")}
            </option>
          </select>
        </form>
      </:actions>

      <div :if={@live_action == :activity}>
        <p :if={@empty?} id="activity-empty" class="empty">{gettext("Nothing yet.")}</p>
        <div id="events" phx-update="stream">
          <div :for={{id, event} <- @streams.events} id={id} class="item">
            <.face member={event.actor} />
            <div>
              <div class="by"><b>{event.actor.name}</b> <.time id={"#{id}-at"} at={event.at} /></div>
              <p>{event_text(event)}</p>
            </div>
          </div>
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
          "You stay a member, but only %{name} can change the rules, bring people in, or give it back to you.",
          name: @sure.name
        )}
      </.confirm>

      <div :if={@live_action == :members} class="scroll">
        <table id="members">
          <thead>
            <tr>
              <th>{gettext("Name")}</th>
              <th>{gettext("Job")}</th>
              <th>{gettext("Also works in")}</th>
              <th></th>
            </tr>
          </thead>
          <tbody>
            <tr :for={m <- @members} id={"member-#{m.id}"}>
              <td><.who member={m} /></td>
              <td>
                {m.job}
                <span :if={m.id == @space.lead_id} class="chip ok">{gettext("Lead")}</span>
              </td>
              <td class="m">{works_in(m, gettext("Only here"))}</td>
              <td>
                <div class="acts">
                  <.button
                    :if={@lead? && m.kind == :person && m.id != @space.lead_id}
                    class="btn small make-lead"
                    phx-click="sure"
                    phx-value-member={m.id}
                  >{gettext("Make lead…")}</.button>
                  <.button
                    :if={@lead? && m.id != @space.lead_id}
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

      <div :if={@live_action == :rules}>
        <div :if={!@lead?} id="not-lead" class="box">
          {gettext("Only %{lead}, who leads this space, can change these.", lead: @space.lead.name)}
        </div>
        <div class="rules">
          <section>
            <h4>{gettext("Who can join")}</h4>
            <div class="line">
              <div>
                <b>{access(@space.access)}</b>
                <span class="d">{access_meaning(@space.access)}</span>
              </div>
              <form id="settings" phx-change="settings">
                <select
                  name="settings[access]"
                  class="sel"
                  aria-label={gettext("Who can join")}
                  disabled={!@lead?}
                >
                  {Phoenix.HTML.Form.options_for_select(access_options(), @space.access)}
                </select>
              </form>
            </div>
          </section>
        </div>
      </div>

      <:foot :if={@live_action == :activity}>
        {gettext(
          "Everything that happened here, newest first. Messages stay in the chat. Nothing can be removed from it."
        )}
      </:foot>
      <:foot :if={@live_action == :members}>
        {gettext("Led by %{lead}. Someone brought in keeps the spaces they're already in.",
          lead: @space.lead.name
        )}
      </:foot>
      <:foot :if={@live_action == :rules}>
        {gettext("A space can be stricter than the organisation, never looser")}
      </:foot>
    </Layouts.app>
    """
  end

  defp leaving(:open), do: gettext("You can join again whenever you like.")
  defp leaving(:by_request), do: gettext("To come back, you have to ask the lead.")

  defp leaving(:private),
    do: gettext("You won't see it any more. To come back, the lead has to bring you in.")

  defp access_meaning(:open), do: gettext("Anyone in the organisation can read it and join")

  defp access_meaning(:by_request),
    do: gettext("Everyone sees the name, and the lead lets people in")

  defp access_meaning(:private), do: gettext("Only its members know it exists")

  defp event_text(%{kind: kind, body: body}) do
    case kind do
      "space.created" -> gettext("Started this space")
      "member.joined" -> gettext("Joined")
      "member.asked" -> gettext("Asked to join")
      "member.let_in" -> gettext("Let in %{name}", name: body["member"])
      "member.brought_in" -> gettext("Brought in %{name}", name: body["member"])
      "member.removed" -> gettext("Removed %{name}", name: body["member"])
      "member.left" -> gettext("Left")
      "lead.changed" -> gettext("Made %{name} the lead", name: body["new"])
      "member.account_closed" -> closed_text(body)
      "chat.created" -> gettext("Started the chat %{chat}", chat: body["name"])
      "chat.archived" -> gettext("Archived the chat %{chat}", chat: body["name"])
      "chat.brought_back" -> gettext("Brought back the chat %{chat}", chat: body["name"])
      "chat.changed" -> Enum.map_join(body["changes"], ". ", &chat_text(body["name"], &1))
      "settings.changed" -> Enum.map_join(body["changes"], ". ", &change_text/1)
      _ -> kind
    end
  end

  defp closed_text(%{"new_lead" => nil} = body),
    do: gettext("Closed the account of %{name}", name: body["member"])

  defp closed_text(body) do
    gettext("Closed the account of %{name}. %{lead} leads this space now",
      name: body["member"],
      lead: body["new_lead"]
    )
  end

  defp chat_text(_name, %{"field" => "name", "old" => old, "new" => new}),
    do: gettext("Renamed the chat %{old} to %{new}", old: old, new: new)

  defp chat_text(name, %{"field" => "purpose", "new" => new}),
    do: gettext("Changed what the chat %{chat} is for: %{purpose}", chat: name, purpose: new)

  defp change_text(%{"field" => "access", "old" => old, "new" => new}) do
    gettext("Changed who can join from “%{old}” to “%{new}”", old: access(old), new: access(new))
  end

  defp change_text(%{"field" => field}), do: gettext("Changed %{setting}", setting: field)
end
