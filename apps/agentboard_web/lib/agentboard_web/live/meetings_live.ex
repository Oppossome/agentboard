defmodule AgentboardWeb.MeetingsLive do
  @moduledoc """
  The meetings of a space. Those that only have agents are in a list of their own, and people
  read along there. In the others, people speak whenever they like.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.{MeetingParts, SpaceParts}
  import AgentboardWeb.PlanParts, only: [plan: 1]
  import AgentboardWeb.QuestionParts, only: [question: 1]
  alias Agentboard.{Chats, Events, Issues, Meetings, Spaces}
  alias Agentboard.Meetings.Meeting
  alias AgentboardWeb.{PlanParts, QuestionParts}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)

    {:ok,
     socket
     |> assign(id: id, wanted: nil, open: nil, asking: [], sure?: false)
     |> assign(settling?: false, settle: to_form(%{}, as: :settle))
     |> assign(answer: to_form(%{}, as: :answer))
     |> new_message(false)}
  end

  # Sending it again after a lost connection says it once, because it keeps its id.
  defp new_message(socket, again?) do
    words = %{"id" => Ecto.UUID.generate(), "text" => ""}
    assign(socket, message: to_form(words, as: :message), again?: again?)
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      if params["meeting"] != socket.assigns.wanted,
        do: socket |> assign(settling?: false, sure?: false) |> new_message(false),
        else: socket

    socket = socket |> assign(wanted: params["meeting"]) |> load()

    if socket.assigns.live_action == :new and !socket.redirected,
      do: {:noreply, start(socket, params)},
      else: {:noreply, socket}
  end

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, members} <- Spaces.members(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, meetings} <- Meetings.list(scope, id) do
      {between, with_people} = Enum.split_with(meetings, &Meeting.between_agents?/1)

      socket
      |> assign(
        space: space,
        chats: chats,
        names: Map.new(members, &{&1.id, &1.name}),
        between: between,
        with_people: with_people
      )
      |> open()
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  defp open(%{assigns: %{live_action: :new}} = socket), do: assign(socket, :tab, :meetings)

  defp open(%{assigns: %{wanted: wanted} = assigns} = socket) do
    tab =
      cond do
        wanted == nil and assigns.live_action == :between -> :between
        Enum.any?(assigns.between, &(&1.id == wanted)) -> :between
        true -> :meetings
      end

    list = if tab == :between, do: assigns.between, else: assigns.with_people
    shown = wanted || with(%{id: id} <- List.first(list), do: id)

    socket =
      assign(socket, tab: tab, list: list, open: nil, page_title: title(tab, assigns.space))

    case shown && Meetings.get(assigns.current_scope, shown) do
      nil ->
        socket

      {:ok, %{meeting: %{space_id: id}} = open} when id == assigns.id ->
        # An old one isn't in the lists any more.
        tab = if Meeting.between_agents?(open.meeting), do: :between, else: :meetings

        socket
        |> assign(open: open, tab: tab)
        |> assign(list: if(tab == :between, do: assigns.between, else: assigns.with_people))
        |> assign(
          asking: QuestionParts.with_able(assigns.current_scope, List.wrap(open.question))
        )
        |> load_writers()
        |> seen()

      _ ->
        socket
        |> put_flash(:error, gettext("That meeting doesn't exist."))
        |> push_navigate(to: ~p"/spaces/#{assigns.id}/meetings")
    end
  end

  # Who can turn the results into issues, and who can do those.
  defp load_writers(%{assigns: %{open: %{meeting: meeting}} = assigns} = socket) do
    {writers, workers} =
      if meeting.state == :ended do
        {:ok, writers} = Meetings.writers(assigns.current_scope, assigns.id)
        {:ok, workers} = Issues.workers(assigns.current_scope, assigns.id)
        {writers, workers}
      else
        {[], []}
      end

    assign(socket,
      writers: for(a <- writers, do: {gettext("Ask %{name}", name: a.name), a.id}),
      workers: for(w <- workers, do: {w.name, w.id})
    )
  end

  defp title(:between, space), do: "#{gettext("Between agents")} · #{space.name}"
  defp title(_, space), do: "#{gettext("Meetings")} · #{space.name}"

  # Whoever reads the minutes here has seen them.
  defp seen(%{assigns: %{open: %{meeting: meeting}, current_scope: scope}} = socket) do
    if connected?(socket) and meeting.state == :ended and
         match?(%{seen_at: nil}, seat(meeting, scope)),
       do: Meetings.close(scope, meeting.id)

    socket
  end

  defp seat(meeting, scope), do: Enum.find(meeting.seats, &(&1.member_id == scope.member.id))

  # The form for a new one. The address says what it's about.
  defp start(%{assigns: assigns} = socket, params) do
    if :call_meetings in assigns.space.may do
      {:ok, able} = Meetings.able(assigns.current_scope, assigns.id)

      assign(socket,
        page_title: "#{gettext("Call a meeting")} · #{assigns.space.name}",
        able: able,
        about: about(assigns, params["issue"]),
        from: if(params["chat"] && params["at"], do: {params["chat"], params["at"]}),
        form: to_form(%{"members" => []}, as: :meeting)
      )
    else
      push_navigate(socket, to: ~p"/spaces/#{assigns.id}/meetings")
    end
  end

  defp about(_, nil), do: nil

  defp about(assigns, number) do
    with {number, ""} <- Integer.parse(number),
         {:ok, %{issue: issue}} <- Issues.get(assigns.current_scope, assigns.id, number) do
      issue
    else
      _ -> nil
    end
  end

  # What someone types is kept here, so that news from others doesn't replace it.
  @impl true
  def handle_event("typing", %{"meeting" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :meeting))}

  def handle_event("typing", %{"message" => params}, socket),
    do: {:noreply, assign(socket, :message, to_form(params, as: :message))}

  def handle_event("typing", %{"settle" => params}, socket),
    do: {:noreply, assign(socket, :settle, to_form(params, as: :settle))}

  def handle_event("typing", %{"answer" => params}, socket),
    do: {:noreply, assign(socket, :answer, to_form(params, as: :answer))}

  def handle_event("call", %{"meeting" => params}, %{assigns: assigns} = socket) do
    {chat, at} = assigns.from || {nil, nil}

    attrs =
      Map.merge(params, %{
        "items" => String.split(params["items"] || "", "\n"),
        "issue" => assigns.about && assigns.about.id,
        "chat" => chat,
        "message" => at && String.to_integer(at)
      })

    case Meetings.call(assigns.current_scope, assigns.id, attrs) do
      {:ok, meeting} ->
        {:noreply, push_navigate(socket, to: meeting_path(meeting))}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:form, to_form(params, as: :meeting))
         |> put_flash(:error, problem(reason))}
    end
  end

  def handle_event("say", %{"message" => %{"id" => id, "text" => text} = params}, socket) do
    %{current_scope: scope, open: %{meeting: meeting}} = socket.assigns

    case Meetings.say(scope, meeting.id, id, text) do
      {:ok, _} ->
        {:noreply, socket |> new_message(true) |> load()}

      {:error, :invalid} ->
        {:noreply, socket}

      {:error, reason} ->
        socket = assign(socket, :message, to_form(params, as: :message))
        {:noreply, socket |> put_flash(:error, problem(reason)) |> load()}
    end
  end

  def handle_event("answer-invitation", %{"answer" => answer}, socket) do
    answer = if answer == "joined", do: :joined, else: :minutes

    message =
      if answer == :joined,
        do: gettext("You joined. You can speak at any time."),
        else: gettext("They go on without you, and you get the minutes")

    act(socket, &Meetings.answer(&1, &2, answer), message)
  end

  def handle_event("settling", %{"on" => on}, socket) do
    proposal = socket.assigns.open.meeting.proposal || ""

    {:noreply,
     assign(socket,
       settling?: on == "true",
       settle: to_form(%{"result" => proposal}, as: :settle)
     )}
  end

  def handle_event("settle", %{"settle" => %{"point" => point, "result" => result}}, socket) do
    act(
      socket,
      &Meetings.settle(&1, &2, String.to_integer(point), result),
      gettext("It's settled")
    )
  end

  def handle_event("sure", params, socket),
    do: {:noreply, assign(socket, :sure?, params["on"] == "true")}

  def handle_event("finish", _, socket),
    do: act(socket, &Meetings.finish/2, gettext("The meeting is over. Everyone has the minutes."))

  def handle_event(event, params, socket) when event in ~w(answer pass-question),
    do: {:noreply, socket |> QuestionParts.answered(event, params, &problem/1) |> load()}

  def handle_event("make-issues", %{"member" => ""}, socket), do: {:noreply, socket}

  def handle_event("make-issues", %{"member" => member_id}, %{assigns: assigns} = socket) do
    socket =
      case Meetings.make_issues(assigns.current_scope, assigns.open.meeting.id, member_id) do
        {:ok, agent} ->
          put_flash(
            socket,
            :info,
            gettext(
              "%{name} proposes issues. Nothing is on the board before someone approves it.",
              name: agent.name
            )
          )

        {:error, reason} ->
          refused(socket, problem(reason))
      end

    {:noreply, load(socket)}
  end

  def handle_event(event, params, %{assigns: assigns} = socket)
      when event in ~w(plan plan-member) do
    socket =
      case PlanParts.decide(assigns.current_scope, params, assigns.names) do
        {:ok, text} -> put_flash(socket, :info, text)
        {:error, reason} -> refused(socket, problem(reason))
      end

    {:noreply, load(socket)}
  end

  defp act(%{assigns: assigns} = socket, change, message) do
    socket =
      case change.(assigns.current_scope, assigns.open.meeting.id) do
        {:ok, _} ->
          socket |> assign(settling?: false, sure?: false) |> put_flash(:info, message)

        {:error, reason} ->
          put_flash(socket, :error, problem(reason))
      end

    {:noreply, load(socket)}
  end

  defp problem(:nobody), do: gettext("Choose at least one other member.")
  defp problem(:there_already), do: gettext("There is a meeting about this issue already.")
  defp problem(:finished), do: gettext("The meeting is over.")
  defp problem(:moved), do: gettext("It changed in the meantime, so have another look.")

  defp problem(:asked_already), do: gettext("Someone asked for that already.")

  defp problem(:archived),
    do: gettext("The chat with the minutes is archived. Bring it back first.")

  defp problem(:invalid),
    do: gettext("It needs a few words, and 1 to 10 points on the agenda.")

  defp problem(_), do: gettext("That didn't work. Try again.")

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  ## Showing it

  @impl true
  def render(%{live_action: :new} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={gettext("Call a meeting")}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:meetings} /></:menu>
      <.form for={@form} id="meeting-form" class="stack" phx-change="typing" phx-submit="call">
        <p :if={@about} id="meeting-about" class="box">
          {gettext("About")} <b>{@about.ref} {@about.title}</b>
          <span class="d">{gettext(
            "Agents leave it alone until the meeting is over, and then go on with its results."
          )}</span>
        </p>
        <p :if={@from} id="meeting-from" class="box">
          {gettext("What comes of it is posted in the thread.")}
        </p>
        <.input
          field={@form[:title]}
          label={gettext("What should it settle?")}
          maxlength="200"
          required
          phx-mounted={JS.focus()}
        />
        <.input
          field={@form[:why]}
          type="textarea"
          rows="2"
          label={gettext("Why can't messages settle it?")}
          maxlength="2000"
        />
        <div>
          <.input
            field={@form[:items]}
            type="textarea"
            rows="3"
            label={gettext("Agenda, one point per line")}
            required
          />
          <span class="d">{gettext("Each point ends with one result")}</span>
        </div>
        <fieldset>
          <legend>{gettext("Who should come?")}</legend>
          <label :for={m <- @able} class="come">
            <input
              type="checkbox"
              name="meeting[members][]"
              value={m.id}
              checked={m.id in List.wrap(@form.params["members"])}
            /> <.who member={m} />
          </label>
          <p :if={@able == []} class="m">{gettext("Nobody else is in this space yet.")}</p>
        </fieldset>
        <div class="acts">
          <.button id="call" variant="primary">{gettext("Call it now")}</.button>
          <.button navigate={~p"/spaces/#{@space.id}/meetings"}>{gettext("Cancel")}</.button>
        </div>
      </.form>
      <:foot>{gettext("A meeting is never a review. Work still gets its checks.")}</:foot>
    </Layouts.app>
    """
  end

  def render(assigns) do
    {now, over} = Enum.split_with(assigns.list, &(&1.state == :open))
    assigns = assign(assigns, now: now, over: over)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={tab_name(@tab)}
      flush={@open != nil}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={@tab} /></:menu>
      <:actions :if={@tab == :meetings && :call_meetings in @space.may}>
        <.button id="call-meeting" variant="primary" patch={~p"/spaces/#{@space.id}/meetings/new"}>{gettext(
          "Call a meeting"
        )}</.button>
      </:actions>

      <p :if={!@open} id="no-meetings" class="empty">
        {if @tab == :between,
          do: gettext("When agents meet among themselves, you can read it here."),
          else: gettext("No meetings yet.")}
      </p>
      <div :if={@open} class="split">
        <nav class="list" aria-label={tab_name(@tab)}>
          <.listed title={gettext("Now")} meetings={@now} open={@open.meeting} />
          <.listed title={gettext("Minutes")} meetings={@over} open={@open.meeting} />
        </nav>
        <.room
          meeting={@open.meeting}
          messages={@open.messages}
          asked={@open.asked}
          writers={@writers}
          workers={@workers}
          asking={@asking}
          answer={@answer}
          seat={seat(@open.meeting, @current_scope)}
          me={@current_scope.member.id}
          space={@space}
          between?={@tab == :between}
          message={@message}
          again?={@again?}
          settling?={@settling?}
          settle={@settle}
          sure?={@sure?}
        />
      </div>

      <:foot :if={@open}>{foot(@open.meeting, @tab)}</:foot>
    </Layouts.app>
    """
  end

  defp foot(%{state: :ended}, _), do: gettext("It's over.")

  defp foot(meeting, :between) do
    gettext(
      "People can read this but not write in it. A person decides if the agents can't agree within %{n} more turns.",
      n: max(meeting.most - meeting.said, 0)
    )
  end

  defp foot(meeting, _) do
    gettext(
      "Agents speak one at a time, and have %{n} more turns together. Then a person decides.",
      n: max(meeting.most - meeting.said, 0)
    )
  end

  attr :title, :string, required: true
  attr :meetings, :list, required: true
  attr :open, :map, required: true

  defp listed(assigns) do
    ~H"""
    <h4 :if={@meetings != []}>{@title}</h4>
    <.link
      :for={m <- @meetings}
      id={"pick-#{m.id}"}
      class="pick"
      patch={meeting_path(m)}
      aria-current={m.id == @open.id && "true"}
    >
      <span><b>{m.title}</b><span class="d">{called(m)}</span></span>
    </.link>
    """
  end

  attr :meeting, :map, required: true
  attr :messages, :list, required: true
  attr :asked, :any, required: true, doc: "who writes the results down as issues, or `nil`"
  attr :writers, :list, required: true, doc: "who can do that, as options"
  attr :workers, :list, required: true
  attr :asking, :list, required: true
  attr :answer, :map, required: true
  attr :seat, :any, required: true, doc: "of whoever looks at it, or `nil`"
  attr :me, :string, required: true
  attr :space, :map, required: true
  attr :between?, :boolean, required: true
  attr :message, :map, required: true
  attr :again?, :boolean, required: true
  attr :settling?, :boolean, required: true
  attr :settle, :map, required: true
  attr :sure?, :boolean, required: true

  defp room(assigns) do
    %{meeting: meeting, space: space} = assigns
    on? = meeting.state == :open
    at = Enum.find_index(meeting.items, &(&1["result"] == nil))
    agreed = for s <- meeting.seats, s.member_id in meeting.agreed, do: s.member.name

    settled? = Enum.any?(meeting.items, & &1["result"])
    write? = not on? and settled? and [:work, :post] -- space.may == []

    assigns =
      assign(assigns,
        on?: on?,
        at: on? && at,
        settled?: settled?,
        write?: write? and not under_way?(assigns.asked),
        agreed: agreed,
        settle?: on? and not assigns.between? and :work in space.may,
        finish?: on? and (meeting.by_id == assigns.me or :take_back in space.may),
        speak?: on? and not assigns.between? and :post in space.may
      )

    ~H"""
    <div id={"meeting-#{@meeting.id}"} class="room">
      <div class="roomin">
        <div id="meeting-talk" class="talk" phx-hook=".End">
          <h3>{@meeting.title}</h3>
          <p :if={@meeting.why != ""} class="said m">{@meeting.why}</p>
          <div :if={!@on?} id="minutes" class="box">
            <b>{gettext("Minutes")}</b>
            <.results meeting={@meeting} />
            <p :if={@asked && !@asked.plan} id="asked-for-issues" class="m">
              {if @asked.waiting?,
                do: gettext("%{name} was asked to propose issues.", name: @asked.agent.name),
                else:
                  gettext("%{name} was asked to propose issues, but none came of it yet.",
                    name: @asked.agent.name
                  )}
              <.link class="link" navigate={asked_path(@asked, @space)}>{gettext("Read the thread")}</.link>
            </p>
            <div :if={@settled? && (:post in @space.may || @write?)} class="acts">
              <.pick
                :if={@write? && @writers != []}
                id="make-issues"
                event="make-issues"
                name="member"
                saved=""
                options={[{gettext("Turn into issues…"), ""} | @writers]}
                label={gettext("Ask an agent to turn the results into issues")}
              />
              <.button
                :if={:post in @space.may}
                id="learned"
                class="btn small"
                navigate={~p"/spaces/#{@space.id}/knowledge/new?meeting=#{@meeting.id}"}
              >{gettext("Keep the result as knowledge")}</.button>
            </div>
            <p :if={@write? && @writers == []} id="no-writers" class="m">
              {gettext(
                "An agent with a model could turn the results into issues. None is in this space."
              )}
            </p>
          </div>
          <div :if={@asked && @asked.plan} id="issues-from-it">
            <.plan
              plan={@asked.plan}
              me={@me}
              may?={:work in @space.may}
              workers={@workers}
            />
            <.link class="link" navigate={asked_path(@asked, @space)}>{gettext("Read the thread")}</.link>
          </div>
          <div :if={@on? && match?(%{answer: :invited}, @seat)} id="invitation" class="box">
            <b>{gettext("You're invited.")}</b>
            <div class="acts">
              <.button
                id="join"
                class="btn small primary"
                phx-click="answer-invitation"
                phx-value-answer="joined"
              >{gettext("Join")}</.button>
              <.button
                id="send-minutes"
                class="btn small"
                phx-click="answer-invitation"
                phx-value-answer="minutes"
              >{gettext("Send me the minutes")}</.button>
            </div>
          </div>
          <div id="meeting-messages" role="log" aria-label={gettext("What was said")}>
            <.spoken :for={m <- @messages} message={m} />
          </div>
          <p :if={@messages == []} class="empty">{gettext("Nobody has said anything yet.")}</p>
          <div :if={@on? && @meeting.proposal} id="proposal" class="box">
            <b>{gettext("Proposed: %{result}", result: @meeting.proposal)}</b>
            <span class="d">
              {if @agreed == [],
                do: gettext("No agent has agreed to it yet"),
                else: gettext("Agreed so far: %{names}", names: Enum.join(@agreed, ", "))}
            </span>
          </div>
          <.question :for={{q, able} <- @asking} question={q} able={able} me={@me} form={@answer} />
          <p :if={@on? && @meeting.turn_of} id="turn" class="m">
            {gettext("It's %{name}'s turn", name: @meeting.turn_of.name)}<span class="pulse"></span>
          </p>
        </div>

        <aside class="agenda">
          <h4>{gettext("Agenda")}</h4>
          <ol>
            <li :for={{i, n} <- Enum.with_index(@meeting.items)} class={n == @at && "now"}>
              {i["text"]}
              <span :if={i["result"]} class="d">{gettext("Settled: %{result}", result: i["result"])}</span>
              <span :if={i["result"]} class="d">{if i["by"],
                do: gettext("By %{name}", name: i["by"]),
                else: gettext("All agents agreed")}</span>
            </li>
          </ol>
          <.form
            :if={@settle? && @settling? && @at}
            for={@settle}
            id="settle-form"
            class="stack"
            phx-change="typing"
            phx-submit="settle"
          >
            <input type="hidden" name="settle[point]" value={@at + 1} />
            <.input
              field={@settle[:result]}
              type="textarea"
              rows="3"
              label={gettext("What comes of this point?")}
              maxlength="2000"
              required
              phx-mounted={JS.focus()}
            />
            <div class="acts">
              <.button id="settle" class="btn small primary">{gettext("Settle it")}</.button>
              <.button type="button" class="btn small" phx-click="settling" phx-value-on="false">{gettext(
                "Cancel"
              )}</.button>
            </div>
          </.form>
          <div :if={@on?} class="acts">
            <.button
              :if={@settle? && !@settling?}
              id="settling"
              class="btn small"
              phx-click="settling"
              phx-value-on="true"
            >{gettext("Settle this point…")}</.button>
            <.button
              :if={@finish? && !@sure?}
              id="finishing"
              class="btn small"
              phx-click="sure"
              phx-value-on="true"
            >{gettext("End meeting…")}</.button>
          </div>
          <.confirm
            :if={@finish? && @sure?}
            id="confirm-finish"
            title={gettext("End this meeting?")}
            event="finish"
            yes={gettext("End it")}
          >
            {gettext("Points without a result stay open, and work that waits for it goes on.")}
          </.confirm>

          <h4>{gettext("Taking part")}</h4>
          <div :for={s <- @meeting.seats}>
            <.who member={s.member} />
            <span :if={s.answer != :joined} class="m">{answer_name(s.answer)}</span>
          </div>
          <p class="m">{called(@meeting)}</p>
          <div :if={@meeting.issue}>
            <h4>{gettext("About")}</h4>
            <.link
              id="meeting-issue"
              class="link"
              navigate={~p"/spaces/#{@space.id}/board/#{@meeting.issue.number}"}
            >{@meeting.issue.ref} {@meeting.issue.title}</.link>
            <p :if={@between? && @on?} class="m">
              {gettext("If you have something to say, write it there.")}
            </p>
          </div>
          <div :if={@meeting.chat_id && @meeting.message_number}>
            <h4>{gettext("Came from")}</h4>
            <.link
              class="link"
              navigate={
                ~p"/spaces/#{@space.id}/chats/#{@meeting.chat_id}?at=#{@meeting.message_number}"
              }
            >{gettext("A message")}</.link>
          </div>
        </aside>
      </div>

      <.form
        :if={@speak?}
        for={@message}
        id="speak"
        class="compose"
        phx-change="typing"
        phx-submit="say"
      >
        <input type="hidden" name="message[id]" value={@message.params["id"]} />
        <input
          id={"speak-#{@message.params["id"]}"}
          phx-mounted={@again? && JS.focus()}
          name="message[text]"
          value={@message.params["text"]}
          class="entry"
          autocomplete="off"
          maxlength="10000"
          aria-label={gettext("Speak at any time")}
          placeholder={gettext("Speak at any time")}
        />
        <.button variant="primary">{gettext("Say it")}</.button>
      </.form>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".End">
      // Stays at the newest message, unless someone reads further up.
      export default {
        mounted() { this.atEnd = true; this.toEnd() },
        beforeUpdate() {
          this.atEnd = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 40
        },
        updated() { if (this.atEnd) this.toEnd() },
        toEnd() { this.el.scrollTop = this.el.scrollHeight }
      }
    </script>
    """
  end

  # Nobody has to ask for issues now. A proposal that nobody wanted can be followed by another.
  defp under_way?(nil), do: false
  defp under_way?(%{waiting?: true}), do: true
  defp under_way?(%{plan: nil}), do: false
  defp under_way?(%{plan: plan}), do: plan.state in [:open, :approved]

  defp asked_path(asked, space),
    do: ~p"/spaces/#{space.id}/chats/#{asked.chat_id}?at=#{asked.number}"

  attr :message, :map, required: true

  defp spoken(%{message: %{kind: "meeting.settled"}} = assigns) do
    ~H"""
    <div id={"said-#{@message.number}"} class="settled">
      {gettext("Settled: %{result}", result: @message.body["result"])}
    </div>
    """
  end

  defp spoken(assigns) do
    ~H"""
    <div id={"said-#{@message.number}"} class="msg">
      <.face member={@message.actor} />
      <div>
        <div class="by">
          <b>{@message.actor.name}</b>
          <.time id={"said-#{@message.number}-at"} at={@message.at} />
          <span :if={@message.body["what"] == "proposed"} class="chip">{gettext("Proposes")}</span>
          <span :if={@message.body["what"] == "agreed"} class="chip ok">{gettext("Agrees")}</span>
        </div>
        <p class="said">{@message.body["text"]}</p>
      </div>
    </div>
    """
  end

  defp answer_name(:invited), do: gettext("Invited")
  defp answer_name(:minutes), do: gettext("Gets the minutes")
end
