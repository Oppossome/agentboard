defmodule AgentboardWeb.ChatLive do
  @moduledoc """
  A chat in a space, live for everyone who can read it.

  The message box belongs to the browser. Its hook shows a message at once, keeps
  it until the server has answered and sends it again after a lost connection. The
  browser picks the id of a message, so it's never there twice.

  A page that comes back says which messages it had, and gets everything from there on.

  Messages count as read when the newest one is on the screen, and a mention when it
  was on the screen itself. Until then they stay in the rail and in the inbox.

  A meeting is a thread. What it adds to one is in `AgentboardWeb.MeetingParts`.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.SpaceParts
  import AgentboardWeb.PlanParts, only: [plan: 1]

  import AgentboardWeb.QuestionParts,
    only: [answered_questions: 1, ask_form: 1, asks: 1, question: 1]

  alias Agentboard.{Artifacts, Chats, Events, Issues, Meetings, Plans, Questions, Runs, Spaces}
  alias Agentboard.Meetings.Meeting
  alias AgentboardWeb.Markdown
  alias AgentboardWeb.{ArtifactParts, MeetingParts, PlanParts, QuestionParts}

  @about_meetings MeetingParts.events()

  @numbers numbers()

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)

    socket =
      socket
      |> assign(
        id: id,
        chat_id: params["chat"],
        at: at(params),
        thread: nil,
        first: nil,
        last: 0,
        earlier?: false,
        empty?: true,
        made: %{},
        plans: %{},
        questions: %{},
        meetings: %{},
        artifacts: %{},
        asking: [],
        askable: nil,
        ask: to_form(%{}, as: :ask),
        answer: to_form(%{}, as: :answer)
      )
      |> MeetingParts.start()
      |> stream_configure(:messages, dom_id: &"message-#{&1.number}")
      |> load()
      |> open()

    {:ok, if(socket.redirected, do: socket, else: load_messages(socket))}
  end

  @impl true
  def handle_params(params, _uri, %{assigns: %{thread: before}} = socket) do
    socket = socket |> assign(at: at(params)) |> open()
    {:noreply, if(socket.assigns.thread == before, do: socket, else: load_asking(socket))}
  end

  # The address names a message, or nothing. A message comes with its thread, which
  # opens beside the chat or on a page of its own; a message that is a reply shows in
  # the thread of it. What has to be answered there is read after this, see `load_asking/1`.
  defp open(%{assigns: %{chat: %{}, at: nil}} = socket), do: no_thread(socket)

  defp open(
         %{assigns: %{at: at, chat: %{} = chat, current_scope: scope, thread: thread}} = socket
       ) do
    if beside?(thread, at) do
      socket
    else
      case Chats.thread(scope, chat.id, at) do
        {:ok, thread} ->
          socket |> assign(thread: thread, askable: nil) |> MeetingParts.reset()

        {:error, _} ->
          no_thread(socket)
      end
    end
  end

  defp open(socket), do: socket

  # A page of its own is nothing without its thread, so it goes to the chat.
  defp no_thread(%{assigns: %{live_action: :thread, id: id, chat: chat}} = socket) do
    socket
    |> put_flash(:error, gettext("That thread doesn't exist."))
    |> push_navigate(to: ~p"/spaces/#{id}/chats/#{chat.id}")
  end

  defp no_thread(socket),
    do: socket |> assign(thread: nil, askable: nil) |> MeetingParts.start()

  # The top message of the thread beside the chat, which stands out in the chat too.
  defp here(thread), do: thread && thread.top.number

  # The meetings in the thread beside the chat, and what someone has to answer there.
  defp load_asking(%{assigns: %{thread: nil}} = socket), do: assign(socket, :asking, [])

  defp load_asking(%{assigns: %{thread: thread, questions: questions} = assigns} = socket) do
    socket = MeetingParts.load(socket)
    undecided = for %{question: %{} = question} <- socket.assigns.in_thread.talks, do: question
    here = undecided ++ Map.get(questions, thread.top.number, [])
    assign(socket, :asking, QuestionParts.with_able(assigns.current_scope, here))
  end

  # Is it the thread that already is beside the chat?
  defp beside?(%{top: %{number: top}, replies: replies}, at),
    do: top == at or Enum.any?(replies, &(&1.number == at))

  defp beside?(_thread, _at), do: false

  # The message to open at: the thread whose own page this is, or the one the address names.
  defp at(%{"number" => number}) when is_binary(number), do: number_in(number)
  defp at(%{"at" => at}) when is_binary(at), do: number_in(at)
  defp at(_), do: nil

  # Reads the space again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, members} <- Spaces.members(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, workers} <- Issues.workers(scope, id),
         {:ok, crews} <- Spaces.agent_roles(scope, id),
         {:ok, {settings, _}} <- Spaces.settings(scope, id),
         %{} = chat <- chat(chats, socket.assigns.chat_id) do
      # Anyone who can read the space may know everyone in it, so the members are
      # just those there, without the writer.
      {people, agents} =
        members
        |> Enum.reject(&(&1.id == scope.member.id))
        |> Enum.split_with(&(&1.kind == :person))

      known = &%{name: &1.name, kind: &1.kind, initials: initials(&1.name)}

      # With the name of a role, whichever of its agents has time answers.
      roles =
        for %{role: r} <- crews,
            do: %{name: r.slug, kind: :agent, initials: initials(r.slug), any: true}

      mentionable = Enum.map(people, known) ++ roles ++ Enum.map(agents, known)
      workers = for {key, w} <- workers, do: {QuestionParts.name(w), key}

      assign(socket,
        page_title: page_title(socket.assigns, chat, space),
        space: space,
        chats: chats,
        chat: chat,
        count: length(members),
        speak: settings.speak,
        names:
          Map.new(
            for({name, key} <- workers, do: {key, name}) ++ for(m <- members, do: {m.id, m.name})
          ),
        workers: workers,
        asleep: for(%{role: %{model: nil} = r} <- crews, do: r),
        mentionable: mentionable
      )
    else
      _ -> leave_hidden(socket)
    end
  end

  defp chat([general | _], nil), do: general
  defp chat(chats, id), do: Enum.find(chats, &(&1.id == id))

  # What the tab says: the chat, or the thread that has a page of its own.
  defp page_title(%{live_action: :thread}, chat, space),
    do: "#{gettext("Thread")} · #{chat.name} · #{space.name}"

  defp page_title(_assigns, chat, space), do: "#{chat.name} · #{space.name}"

  # A thread's own page shows nothing of the chat, so it has no list to fill. News of the
  # chat starts from the newest message in the thread.
  defp load_messages(%{assigns: %{live_action: :thread, thread: thread}} = socket),
    do: socket |> load_made() |> assign(last: number(List.last([thread.top | thread.replies])))

  defp load_messages(%{assigns: %{current_scope: scope, chat: chat, thread: thread}} = socket) do
    here = here(thread)

    # A message in the address is where the chat opens; in a thread, its top message is.
    {opts, last} =
      case had(socket) do
        nil when here != nil -> {[before: here], here - 1}
        nil -> {[], 0}
        from -> {[from: from], from - 1}
      end

    socket = load_made(socket)

    case Chats.recent(scope, chat.id, opts) do
      {:ok, messages, earlier?} ->
        socket =
          socket
          |> assign(
            earlier?: earlier?,
            empty?: messages == [],
            first: number(List.first(messages))
          )
          |> assign(last: number(List.last(messages)) || last)
          |> stream(:messages, messages, reset: true)

        # What came before the one to open at is here. Now that one and everything after it,
        # or, for a page that came back, what came after the page it already had. From the
        # page's own end: asking from the number would stream what is here once more, and in
        # the wrong order when more than @most came in between.
        if opts[:before] || opts[:from], do: catch_up(socket), else: socket

      {:error, _} ->
        leave_hidden(socket)
    end
  end

  # What the page showed before it connected, see `params` in app.js.
  defp had(socket) do
    chat = socket.assigns.chat.id

    case connected?(socket) && get_connect_params(socket) do
      %{"chat" => %{"id" => ^chat, "from" => from}} when from in @numbers ->
        from

      _ ->
        nil
    end
  end

  defp number(nil), do: nil
  defp number(message), do: message.number

  # The issues that were made from messages here, and those that agents propose. What is new
  # goes under its message.
  defp load_made(%{assigns: %{current_scope: scope, chat: chat} = assigns} = socket) do
    with {:ok, made} <- Issues.from_messages(scope, chat.id),
         {:ok, plans} <- Plans.in_chat(scope, chat.id),
         {:ok, questions} <- Questions.in_chat(scope, chat.id),
         {:ok, meetings} <- Meetings.in_chat(scope, chat.id),
         {:ok, artifacts} <- Artifacts.in_chat(scope, chat.id) do
      questions = Enum.group_by(questions, & &1.message_number)
      meetings = Enum.group_by(meetings, & &1.message_number)
      artifacts = Enum.group_by(artifacts, & &1.message_number)

      changed =
        changed(assigns.made, made) ++
          changed(assigns.plans, plans) ++
          changed(assigns.questions, questions) ++
          changed(assigns.meetings, meetings) ++ changed(assigns.artifacts, artifacts)

      shown = Enum.filter(changed, &(assigns.first && &1 in assigns.first..assigns.last//1))

      socket =
        socket
        |> assign(made: made, plans: plans, questions: questions, meetings: meetings)
        |> assign(artifacts: artifacts)
        |> load_asking()

      Enum.reduce(Enum.uniq(shown), socket, &show_again(&2, &1))
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  # The numbers of the messages under which something else belongs now.
  defp changed(before, now) do
    for number <- Map.keys(Map.merge(before, now)),
        seen(before[number]) != seen(now[number]),
        do: number
  end

  defp seen(nil), do: nil
  defp seen(list) when is_list(list), do: Enum.map(list, &seen/1)
  defp seen(%Meeting{} = meeting), do: {meeting.id, meeting.state, meeting.items}
  defp seen(%{to_id: to} = question), do: {question.id, question.state, to}
  defp seen(%{id: id} = record), do: {id, Map.get(record, :version), Map.get(record, :state)}

  defp show_again(%{assigns: assigns} = socket, number) do
    case Chats.recent(assigns.current_scope, assigns.chat.id, before: number + 1, limit: 1) do
      {:ok, messages, _} ->
        stream_insert(socket, :messages, List.last(messages), update_only: true)

      {:error, _} ->
        socket
    end
  end

  # Asks for everything after the last one, also when the news of one got lost.
  # Top messages and replies are asked for from the same point, so neither can hide the
  # other when both came in while the news was away.
  defp catch_up(%{assigns: %{last: from}} = socket) do
    {socket, top} = catch_up_tops(socket, from)
    {socket, reply} = catch_up_replies(socket, from)
    assign(socket, last: max(top, reply))
  end

  # A thread's own page has no list of top messages.
  defp catch_up_tops(%{assigns: %{live_action: :thread}} = socket, from), do: {socket, from}

  defp catch_up_tops(%{assigns: assigns} = socket, from) do
    case Chats.since(assigns.current_scope, assigns.chat.id, from) do
      {:ok, [], _} ->
        {socket, from}

      {:ok, messages, more?} ->
        to = number(List.last(messages))

        socket =
          socket
          |> assign(empty?: false, first: socket.assigns.first || number(hd(messages)))
          |> stream(:messages, messages)

        if more?, do: catch_up_tops(socket, to), else: {socket, to}

      {:error, _} ->
        {leave_hidden(socket), from}
    end
  end

  # The replies that came since. A reply changes the count under its top message, and
  # comes into the thread beside the chat when that one is open.
  defp catch_up_replies(%{assigns: assigns} = socket, from) do
    case Chats.replies_since(assigns.current_scope, assigns.chat.id, from) do
      {:ok, [], _} ->
        {socket, from}

      {:ok, replies, more?} ->
        to = number(List.last(replies))
        tops = replies |> Enum.map(& &1.body["reply_to"]) |> Enum.uniq()

        socket =
          socket
          |> show_tops(tops)
          |> reopen(tops)

        if more?, do: catch_up_replies(socket, to), else: {socket, to}

      {:error, _} ->
        {leave_hidden(socket), from}
    end
  end

  # The top messages the chat shows, when a reply changed the count under them.
  defp show_tops(%{assigns: %{first: first}} = socket, tops) when first != nil do
    Enum.reduce(tops, socket, fn top, socket ->
      if top >= first, do: show_again(socket, top), else: socket
    end)
  end

  defp show_tops(socket, _tops), do: socket

  # The thread beside the chat, when a reply came into it.
  defp reopen(
         %{assigns: %{thread: %{top: %{number: top}}, chat: chat, current_scope: scope}} = socket,
         tops
       ) do
    if top in tops do
      case Chats.thread(scope, chat.id, top) do
        {:ok, thread} -> assign(socket, thread: thread)
        {:error, _} -> socket
      end
    else
      socket
    end
  end

  defp reopen(socket, _tops), do: socket

  @impl true
  def handle_event("post", params, %{assigns: assigns} = socket) do
    # Without one it's a top message.
    to = number_in("#{params["reply_to"]}")

    case Chats.post(assigns.current_scope, assigns.chat.id, params["id"], params["text"], to) do
      # The message goes along with the answer, so it takes the place of the waiting one.
      {:ok, reached} ->
        {:reply, %{sent: true}, socket |> tell(reached) |> catch_up()}

      {:error, reason} ->
        message =
          if reason == :archived,
            do: gettext("This chat is archived, so your message wasn't sent."),
            else: gettext("Your message wasn't sent. It's in the box again.")

        {:reply, %{sent: false}, socket |> put_flash(:error, message) |> load()}
    end
  end

  def handle_event("seen", %{"number" => number, "mentions" => mentions}, socket)
      when (number == 0 or number in @numbers) and is_list(mentions) do
    mentions = Enum.filter(mentions, &(&1 in @numbers))
    Chats.seen(socket.assigns.current_scope, socket.assigns.chat.id, number, mentions)
    {:noreply, socket}
  end

  def handle_event("earlier", _params, %{assigns: assigns} = socket) do
    case Chats.recent(assigns.current_scope, assigns.chat.id, before: assigns.first) do
      {:ok, messages, earlier?} ->
        {:noreply,
         socket
         |> assign(earlier?: earlier?, first: number(List.first(messages)) || assigns.first)
         |> stream(:messages, Enum.reverse(messages), at: 0)}

      {:error, _} ->
        {:noreply, leave_hidden(socket)}
    end
  end

  def handle_event("make-issue", %{"number" => number}, %{assigns: assigns} = socket) do
    case Issues.create_from_message(
           assigns.current_scope,
           assigns.chat.id,
           String.to_integer(number)
         ) do
      {:ok, issue} ->
        {:noreply, put_flash(socket, :info, gettext("%{ref} is on the board", ref: issue.ref))}

      {:error, _} ->
        {:noreply, refused(socket)}
    end
  end

  def handle_event(event, params, %{assigns: assigns} = socket)
      when event in ~w(plan plan-member) do
    socket =
      case PlanParts.decide(assigns.current_scope, params, assigns.names) do
        {:ok, text} ->
          put_flash(socket, :info, text)

        {:error, reason} ->
          refused(socket, if(reason == :moved, do: problem(reason)))
      end

    {:noreply, load_made(socket)}
  end

  def handle_event("typing", %{"ask" => params}, socket),
    do: {:noreply, assign(socket, :ask, to_form(params, as: :ask))}

  def handle_event("typing", %{"answer" => params}, socket),
    do: {:noreply, assign(socket, :answer, to_form(params, as: :answer))}

  def handle_event("typing", %{"settle" => params}, socket),
    do: {:noreply, MeetingParts.typing(socket, params)}

  def handle_event(event, params, socket) when event in @about_meetings,
    do: {:noreply, event |> MeetingParts.act(params, socket) |> catch_up() |> load_made()}

  # Who can be asked is only read when someone wants to.
  def handle_event("asking-someone", params, %{assigns: assigns} = socket) do
    able = if params["on"] == "true", do: QuestionParts.able(assigns.current_scope, assigns.id)
    {:noreply, assign(socket, askable: able, ask: to_form(%{}, as: :ask))}
  end

  def handle_event(
        "ask-someone",
        %{"ask" => %{"member" => id, "text" => text}},
        %{assigns: %{thread: %{top: top}} = assigns} = socket
      ) do
    about = {:chat, assigns.chat.id, top.number}

    case Questions.ask(assigns.current_scope, about, id, text) do
      {:ok, _} ->
        message = gettext("%{name} was asked", name: assigns.names[id])
        {:noreply, socket |> assign(:askable, nil) |> put_flash(:info, message) |> load_made()}

      {:error, _} ->
        {:noreply, refused(socket)}
    end
  end

  def handle_event(event, params, socket) when event in ~w(answer pass-question) do
    {:noreply,
     socket |> QuestionParts.answered(event, params, fn _ -> problem(:moved) end) |> load_made()}
  end

  def handle_event("bring-back", _params, %{assigns: assigns} = socket) do
    case Chats.bring_back(assigns.current_scope, assigns.chat.id) do
      {:ok, _} ->
        {:noreply, load(socket)}

      {:error, _} ->
        {:noreply, refused(socket)}
    end
  end

  def handle_event("join", _params, %{assigns: assigns} = socket) do
    socket =
      case Spaces.join(assigns.current_scope, assigns.id) do
        {:ok, space} ->
          put_flash(socket, :info, gettext("You joined %{space}", space: space.name))

        {:error, _} ->
          refused(socket)
      end

    {:noreply, load(socket)}
  end

  defp problem(:moved), do: gettext("It changed in the meantime, so have another look.")

  # Says so when a mention doesn't do what the writer may expect.
  defp tell(%{assigns: %{asleep: asleep}} = socket, %{told: told, absent: absent}) do
    agents = for %{kind: :agent} = agent <- told, do: agent
    # Their role has no model.
    asleep = for a <- agents, Enum.any?(asleep, &(&1.name == a.job)), do: a.name

    cond do
      absent != [] ->
        names = Enum.join(absent, ", ")

        put_flash(
          socket,
          :error,
          gettext("Not in this space, so not told: %{names}", names: names)
        )

      asleep != [] ->
        names = Enum.join(asleep, ", ")
        put_flash(socket, :info, gettext("No answer without a model yet: %{names}", names: names))

      agents != [] and not Runs.runner?() ->
        message = gettext("Agents can't answer now, because the program for them isn't ready.")
        put_flash(socket, :info, message)

      true ->
        socket
    end
  end

  @impl true
  def handle_info({:agentboard, {:message, _, _}}, socket), do: {:noreply, catch_up(socket)}

  def handle_info({:agentboard, {:event, _, _}}, socket),
    do: {:noreply, socket |> catch_up() |> load_made()}

  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  # A thread on a page of its own, where the chat would be. The same thread as beside the
  # chat, with the chat's header around it.
  @impl true
  def render(%{live_action: :thread} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={@chat.name}
      sub={gettext("Thread")}
      flush
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={@chat.id} /></:menu>

      <:actions :if={@thread}>
        <.button id="back-to-chat" navigate={thread_path(@space, @chat, @thread.top.number)}>
          {gettext("Back to the chat")}
        </.button>
      </:actions>

      <%!-- Each on its own, here and beside the chat: with a spread, every change on the page
      would show the whole thread again. --%>
      <.thread
        :if={@thread}
        thread={@thread}
        space={@space}
        chat={@chat}
        current_scope={@current_scope}
        mentionable={@mentionable}
        made={@made}
        plans={@plans}
        workers={@workers}
        artifacts={@artifacts}
        at={@at}
        questions={Map.get(@questions, @thread.top.number, [])}
        in_thread={@in_thread}
        asking={@asking}
        askable={@askable}
        ask={@ask}
        answer={@answer}
        page?
      />
      <span :if={@space.mine} id="seen" phx-hook=".Seen" hidden></span>

      <:foot>
        {ngettext("%{count} member", "%{count} members", @count)}. {readers(@space.access)}
        {speaks(@chat, @speak)}
      </:foot>
    </Layouts.app>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={@chat.name}
      sub={@chat.purpose}
      flush
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={@chat.id} /></:menu>

      <:actions :if={!@chat.archived_at}>
        <.button
          :if={:call_meetings in @space.may}
          id="call-meeting"
          class="btn small"
          navigate={~p"/spaces/#{@space.id}/meetings/new?chat=#{@chat.id}"}
        >
          {gettext("Call a meeting")}
        </.button>
        <.button
          :if={:arrange_chats in @space.may}
          id="change-chat"
          class="btn small"
          navigate={~p"/spaces/#{@space.id}/chats/#{@chat.id}/change"}
        >
          {gettext("Change")}
        </.button>
      </:actions>

      <MeetingParts.strips
        meetings={@meetings |> Map.values() |> List.flatten()}
        me={@current_scope.member.id}
      />
      <div id="talk" class="msgs" phx-hook=".Talk" data-at={here(@thread)}>
        <div :if={@earlier?} class="earlier">
          <.button id="earlier" class="btn small" phx-click="earlier">
            {gettext("Show earlier")}
          </.button>
        </div>
        <p :if={@empty?} id="chat-empty" class="empty">{gettext("No messages yet.")}</p>
        <div
          id="messages"
          role="log"
          aria-label={gettext("Messages")}
          phx-update="stream"
          data-chat={@chat.id}
        >
          <div
            :for={{id, message} <- @streams.messages}
            id={id}
            class={[
              "msg",
              mine?(message, @current_scope) && "forme",
              message.number == here(@thread) && "here"
            ]}
            data-number={message.number}
            data-mention={mine?(message, @current_scope)}
            data-sent={message.actor_id == @current_scope.member.id && message.body["id"]}
          >
            <.face member={message.actor} />
            <div>
              <.said_message
                message={message}
                id={id}
                space={@space}
                made={@made}
                plans={@plans}
                workers={@workers}
                artifacts={Map.get(@artifacts, message.number, [])}
                current_scope={@current_scope}
              />
              <.came_of_it
                questions={Map.get(@questions, message.number, [])}
                meetings={Map.get(@meetings, message.number, [])}
                to={thread_path(@space, @chat, message.number)}
              />
              <div class="acts">
                <.link
                  :if={:post in @space.may && !@chat.archived_at}
                  id={"reply-#{message.number}"}
                  class="link"
                  patch={thread_path(@space, @chat, message.number)}
                >{gettext("Reply")}</.link>
                <.link
                  :if={(message.replies || 0) > 0}
                  id={"replies-#{message.number}"}
                  class="link"
                  patch={thread_path(@space, @chat, message.number)}
                >
                  {ngettext("1 reply", "%{count} replies", message.replies)}
                  <span class="m">·
                  <.time id={"last-reply-#{message.number}"} at={message.last_reply_at} /></span>
                </.link>
                <.link
                  :if={(message.replies || 0) > 0}
                  id={"thread-page-#{message.number}"}
                  class="link"
                  navigate={thread_page_path(@space, @chat, message.number)}
                >{gettext("Full page")}</.link>
              </div>
            </div>
          </div>
        </div>
        <div :if={@space.mine} id="waiting" phx-update="ignore"></div>
      </div>
      <span :if={@space.mine} id="seen" phx-hook=".Seen" hidden></span>

      <.composer
        :if={:post in @space.may && !@chat.archived_at}
        id="composer"
        keep={"chat:#{@current_scope.member.id}:#{@chat.id}"}
        list="#waiting"
        messages="#messages"
        mentionable={@mentionable}
        scope={@current_scope}
        label={gettext("Message %{chat}", chat: @chat.name)}
        placeholder={gettext("Message %{chat}, or mention someone with @", chat: @chat.name)}
      />
      <.no_writing space={@space} chat={@chat} />

      <:panel :if={@thread}>
        <.thread
          thread={@thread}
          space={@space}
          chat={@chat}
          current_scope={@current_scope}
          mentionable={@mentionable}
          made={@made}
          plans={@plans}
          workers={@workers}
          artifacts={@artifacts}
          at={@at}
          questions={Map.get(@questions, @thread.top.number, [])}
          in_thread={@in_thread}
          asking={@asking}
          askable={@askable}
          ask={@ask}
          answer={@answer}
        />
      </:panel>

      <:foot>
        {ngettext("%{count} member", "%{count} members", @count)}. {readers(@space.access)}
        {speaks(@chat, @speak)}
      </:foot>
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".Talk">
      // Stays at the newest message, or at the one that was being read. It never sends
      // anything, because LiveView holds back changes to an element that waits for an answer.
      export default {
        mounted() {
          this.atEnd = true
          this.remember = () => {
            const box = this.el.getBoundingClientRect()
            this.atEnd = this.el.scrollHeight - this.el.scrollTop - box.height < 40
            const first = [...this.el.querySelectorAll("#messages > .msg")]
              .find(m => m.getBoundingClientRect().bottom > box.top)
            this.reading = first && {id: first.id, top: first.getBoundingClientRect().top - box.top}
          }
          this.keep = () => {
            const reading = !this.atEnd && this.reading && document.getElementById(this.reading.id)
            if (this.atEnd) this.el.scrollTop = this.el.scrollHeight
            else if (reading) {
              const top = reading.getBoundingClientRect().top - this.el.getBoundingClientRect().top
              this.el.scrollTop += top - this.reading.top
            }
          }
          this.toEnd = () => { this.atEnd = true; this.keep() }
          this.el.addEventListener("scroll", this.remember, {passive: true})
          this.el.addEventListener("agentboard:sent", this.toEnd)
          this.changes = new MutationObserver(this.keep)
          this.changes.observe(this.el, {childList: true, subtree: true})
          this.sizes = new ResizeObserver(this.keep)
          this.sizes.observe(this.el)
          // The address can name a message. It comes near the top, with what was before it.
          const at = document.getElementById("message-" + this.el.dataset.at)
          if (at) { this.atEnd = false; this.reading = {id: at.id, top: 60} }
          this.keep()
        },
        destroyed() { this.changes.disconnect(); this.sizes.disconnect() }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Seen">
      // Tells the server what was really on the screen: how far, once the newest message
      // shows, and which mentions. Not while the page is in the background.
      export default {
        mounted() {
          this.upTo = 0
          this.told = new Set()
          this.talk = document.getElementById("talk")
          this.messages = document.getElementById("messages")
          // After the frame, so that the list has found its place.
          this.look = () => {
            cancelAnimationFrame(this.frame)
            this.frame = requestAnimationFrame(() => this.check())
          }
          this.changes = new MutationObserver(this.look)
          this.changes.observe(document.body, {childList: true, subtree: true})
          document.addEventListener("scroll", this.look, {passive: true, capture: true})
          document.addEventListener("visibilitychange", this.look)
          this.look()
        },
        reconnected() { this.upTo = 0; this.told.clear(); this.look() },
        destroyed() {
          cancelAnimationFrame(this.frame)
          this.changes.disconnect()
          document.removeEventListener("scroll", this.look, {capture: true})
          document.removeEventListener("visibilitychange", this.look)
        },
        check() {
          if (document.hidden) return
          // The mentions of a list that show in the area it scrolls in. Either can be missing:
          // the chat on a thread's own page, and the thread in the chat.
          const shown = (area, list) => {
            if (!area || !list) return []
            const box = area.getBoundingClientRect()
            return [...list.querySelectorAll("[data-mention]")].filter(m => {
              const {top, bottom} = m.getBoundingClientRect()
              return !this.told.has(m.dataset.number) && bottom > box.top && top < box.bottom
            })
          }
          const mentions = [
            ...shown(this.talk, this.messages),
            ...shown(document.getElementById("thread-talk"), document.getElementById("thread-replies"))
          ]
          const last = this.talk && this.messages?.lastElementChild
          const atEnd = last &&
            last.getBoundingClientRect().bottom <= this.talk.getBoundingClientRect().bottom + 40
          const number = atEnd ? Math.max(this.upTo, Number(last.dataset.number)) : this.upTo
          const numbers = mentions.map(m => m.dataset.number)
          if (number === this.upTo && !numbers.length) return
          this.upTo = number
          numbers.forEach(n => this.told.add(n))
          // Without an answer, reconnected() looks again.
          this.pushEvent("seen", {number, mentions: numbers.map(Number)}).catch(() => {})
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Composer">
      // Owns a message box: the one in the chat and the one in an open thread. What was
      // typed and what has no answer yet is kept for this tab, under the box's own key,
      // so it also survives when the page is loaded again.
      const newId = () => {
        // crypto.randomUUID is missing on a page without https.
        const b = crypto.getRandomValues(new Uint8Array(16))
        b[6] = b[6] & 15 | 64
        b[8] = b[8] & 63 | 128
        const hex = [...b].map(x => x.toString(16).padStart(2, "0")).join("")
        return hex.replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, "$1-$2-$3-$4-$5")
      }
      export default {
        mounted() {
          this.box = this.el.querySelector("textarea")
          this.suggestions = this.el.querySelector(".mentions")
          this.listSelector = this.el.dataset.list
          this.messagesSelector = this.el.dataset.messages
          this.members = []
          this.membersJson = "[]"
          this.options = []
          this.selected = 0

          this.enter(true)

          this.box.addEventListener("input", () => { this.save(); this.suggest() })
          this.box.addEventListener("keydown", e => this.key(e))
          this.box.addEventListener("click", () => this.close())
          this.box.addEventListener("blur", () => this.close())
          this.el.querySelector("button.primary").addEventListener("click", () => {
            this.send()
            this.box.focus()
          })

          this.arrivals = new MutationObserver(() => this.settle())
          this.arrivalsFor = document.querySelector(this.messagesSelector)
          if (this.arrivalsFor) this.arrivals.observe(this.arrivalsFor, {childList: true})

          // The panel stays open when another thread is opened beside the chat, and its
          // body stays the same element.
          if (this.threadBody) {
            this.watch = new MutationObserver(() => this.retarget())
            this.watch.observe(this.threadBody, {
              attributes: true,
              attributeFilter: ["data-reply", "data-keep", "data-members"]
            })
          }
        },
        updated() { this.retarget() },
        reconnected() { this.settle(); this.waiting.forEach(m => this.push(m)) },
        destroyed() {
          if (this.watch) this.watch.disconnect()
          if (this.arrivals) this.arrivals.disconnect()
          if (this.list) this.list.replaceChildren()
          this.close()
        },

        // For a thread, where it points, which draft belongs to it and who can be
        // mentioned are on the body, which LiveView updates when another thread is
        // opened. The main box keeps them on itself.
        source() {
          const body = this.el.closest(".thread-body")
          this.threadBody = body
          const data = body ? body.dataset : this.el.dataset
          return {
            replyTo: data.reply || null,
            keep: data.keep,
            members: data.members || "[]"
          }
        },
        target() {
          const {replyTo, keep, members} = this.source()
          this.replyTo = replyTo
          this.keep = keep
          this.setMembers(members)
        },
        setMembers(json) {
          this.membersJson = json
          try { this.members = JSON.parse(json) || [] } catch { this.members = [] }
        },
        load(merge) {
          let kept = {}
          try { kept = JSON.parse(sessionStorage.getItem(this.keep)) || {} } catch {}
          this.waiting = kept.waiting || []
          if (merge) {
            // Someone may have typed more before the page was ready.
            if (kept.draft && kept.draft !== this.box.value) {
              this.box.value = [kept.draft, this.box.value].filter(Boolean).join("\n")
            }
          } else {
            this.box.value = kept.draft || ""
          }
        },
        // Come into the box this element now belongs to, with its draft and its waiting.
        enter(merge) {
          this.close()
          this.target()
          this.list = document.querySelector(this.listSelector)
          this.load(merge)
          this.settle()
          this.waiting.forEach(m => this.push(m))
          this.save()
        },
        retarget() {
          const {replyTo, keep, members} = this.source()
          if (keep !== this.keep) {
            // What was typed and still waits belongs to the thread it was written in.
            this.save()
            this.enter(false)
          } else if (replyTo !== this.replyTo || members !== this.membersJson) {
            this.replyTo = replyTo
            if (members !== this.membersJson) this.setMembers(members)
            if (document.activeElement === this.box) this.suggest()
          }
          const messages = document.querySelector(this.messagesSelector)
          if (messages && messages !== this.arrivalsFor) {
            this.arrivals.disconnect()
            this.arrivalsFor = messages
            this.arrivals.observe(messages, {childList: true})
          }
        },

        key(e) {
          if (this.isOpen()) {
            if (e.key === "ArrowDown" || e.key === "ArrowUp") {
              e.preventDefault()
              this.move(e.key === "ArrowDown" ? 1 : -1)
              return
            }
            if ((e.key === "Enter" || e.key === "Tab") && !e.shiftKey && !e.isComposing) {
              e.preventDefault()
              this.pick(this.selected)
              return
            }
            if (e.key === "Escape") {
              e.preventDefault()
              this.close()
              return
            }
            if (e.key === "ArrowLeft" || e.key === "ArrowRight") this.close()
          }
          if (e.key !== "Enter" || e.shiftKey || e.isComposing) return
          e.preventDefault()
          this.send()
        },
        // The @name being typed before the caret, if there is one.
        mention() {
          const before = this.box.value.slice(0, this.box.selectionStart)
          const m = before.match(/(?:^|[^\w@.\/-])@([a-z0-9-]*)$/i)
          if (!m) return null
          return {query: m[1], start: before.length - m[1].length - 1}
        },
        suggest() {
          const mention = this.mention()
          if (!mention) { this.close(); return }
          const query = mention.query.toLowerCase()
          const options = this.members
            .filter(m => m.name.toLowerCase().includes(query))
            .sort((a, b) =>
              Number(!a.name.toLowerCase().startsWith(query)) -
              Number(!b.name.toLowerCase().startsWith(query)))
          if (!options.length) { this.close(); return }
          const changed = options.length !== this.options.length ||
            options.some((m, i) => !this.options[i] || this.options[i].name !== m.name)
          this.options = options
          this.selected = changed ? 0 : Math.min(this.selected, options.length - 1)
          this.render()
          this.suggestions.hidden = false
        },
        close() {
          this.options = []
          this.selected = 0
          if (!this.suggestions) return
          this.suggestions.hidden = true
          this.suggestions.replaceChildren()
        },
        isOpen() {
          return this.options.length > 0 && this.suggestions && !this.suggestions.hidden
        },
        move(by) {
          if (!this.options.length) return
          const count = this.options.length
          this.selected = (this.selected + by + count) % count
          this.render()
          const item = this.suggestions.children[this.selected]
          if (item) item.scrollIntoView({block: "nearest"})
        },
        pick(index) {
          const mention = this.mention()
          const member = this.options[index]
          if (!mention || !member) { this.close(); return }
          const value = this.box.value
          let end = this.box.selectionStart
          while (end < value.length && /[a-z0-9-]/i.test(value[end])) end++
          const before = value.slice(0, mention.start)
          const insert = "@" + member.name + " "
          this.box.value = before + insert + value.slice(end)
          const caret = (before + insert).length
          this.box.setSelectionRange(caret, caret)
          this.close()
          this.save()
          this.box.focus()
        },
        render() {
          this.suggestions.replaceChildren(...this.options.map((member, i) => {
            const item = document.createElement("button")
            item.type = "button"
            item.className = "mention"
            item.setAttribute("role", "option")
            item.setAttribute("aria-selected", i === this.selected ? "true" : "false")
            item.dataset.name = member.name
            item.dataset.kind = member.kind
            const face = document.createElement("span")
            face.className = "face " + member.kind
            face.setAttribute("aria-hidden", "true")
            face.textContent = member.initials
            const name = document.createElement("b")
            name.textContent = "@" + member.name
            const kind = document.createElement("span")
            kind.className = "m"
            kind.textContent =
              member.any
                ? this.el.dataset.any
                : member.kind === "agent" ? this.el.dataset.agent : this.el.dataset.person
            item.append(face, name, kind)
            item.addEventListener("mousedown", e => {
              e.preventDefault()
              this.pick(i)
            })
            return item
          }))
        },

        send() {
          this.close()
          const text = this.box.value.trim()
          if (!text) return
          const message = {id: newId(), text}
          this.waiting.push(message)
          this.box.value = ""
          this.save()
          this.show()
          this.list.parentElement.dispatchEvent(new Event("agentboard:sent"))
          this.push(message)
        },
        push(message) {
          const sent = this.replyTo
            ? {...message, reply_to: Number(this.replyTo)}
            : message
          this.pushEvent("post", sent).then(({sent}) => {
            if (!this.waiting.some(m => m.id === message.id)) return
            if (!sent) this.box.value = [message.text, this.box.value].filter(Boolean).join("\n")
            this.done([message.id])
          }, () => {}) // No answer. It stays here until the page is connected again.
        },
        // Once a message is in the chat, it no longer waits.
        settle() {
          this.done(this.waiting.map(m => m.id)
            .filter(id => document.querySelector(`${this.messagesSelector} > [data-sent="${id}"]`)))
        },
        done(ids) {
          this.waiting = this.waiting.filter(m => !ids.includes(m.id))
          this.save()
          this.show()
        },
        save() {
          const kept = {draft: this.box.value, waiting: this.waiting}
          try {
            if (kept.draft || kept.waiting.length) sessionStorage.setItem(this.keep, JSON.stringify(kept))
            else sessionStorage.removeItem(this.keep)
          } catch {}
        },
        show() {
          const template = this.el.querySelector("template").content.firstElementChild
          this.list.replaceChildren(...this.waiting.map(m => {
            const item = template.cloneNode(true)
            item.querySelector(".said").textContent = m.text
            return item
          }))
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".ThreadTalk">
      // The same for the thread beside the chat: newest at the bottom, or the reply
      // the address points at.
      export default {
        mounted() {
          this.at = null
          this.atEnd = true
          this.remember = () => {
            this.atEnd = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 40
          }
          this.keep = () => {
            if (this.atEnd) this.el.scrollTop = this.el.scrollHeight
          }
          this.toEnd = () => {
            this.atEnd = true
            this.el.scrollTop = this.el.scrollHeight
          }
          this.el.addEventListener("scroll", this.remember, {passive: true})
          this.el.addEventListener("agentboard:sent", this.toEnd)
          this.changes = new MutationObserver(this.keep)
          this.changes.observe(this.el, {childList: true, subtree: true})
          this.open()
        },
        updated() {
          // The panel stays open when another thread is opened beside the chat.
          if (this.el.dataset.at !== this.at) this.open()
        },
        open() {
          this.at = this.el.dataset.at || null
          this.atEnd = false
          const at = this.at && document.getElementById(`thread-message-${this.at}`)
          if (at) {
            const box = this.el.getBoundingClientRect()
            const r = at.getBoundingClientRect()
            this.el.scrollTop += r.top - box.top - Math.max(0, (box.height - r.height) / 2)
            this.remember()
          } else {
            this.toEnd()
          }
          const box = document.querySelector("#thread-composer textarea")
          const top = this.el.querySelector("#thread-replies .msg.top")
          // One that a meeting is in opens where that is now.
          if (box && top && this.at === top.dataset.number) {
            box.focus()
            if ("now" in this.el.dataset) this.toEnd()
          }
        },
        destroyed() {
          this.el.removeEventListener("scroll", this.remember)
          this.el.removeEventListener("agentboard:sent", this.toEnd)
          this.changes.disconnect()
        }
      }
    </script>
    """
  end

  # Why someone can't write here, in the place the box would be: in the chat, and on a
  # thread's own page.
  attr :space, :map, required: true
  attr :chat, :map, required: true

  defp no_writing(assigns) do
    ~H"""
    <div :if={@chat.archived_at} id="chat-archived" class="compose">
      <span class="m">{gettext("This chat is archived. You can read it, but nobody writes in it.")}</span>
      <.button :if={:arrange_chats in @space.may} id="bring-back" phx-click="bring-back">{gettext(
        "Bring back"
      )}</.button>
    </div>
    <div
      :if={@space.mine && :post not in @space.may && !@chat.archived_at}
      id="no-writing"
      class="compose"
    >
      <span class="m">{gettext("Your role here doesn't let you write in chats.")}</span>
    </div>
    <div :if={!@space.mine && !@chat.archived_at} id="not-in" class="compose">
      <span class="m">{gettext("Join this space to write here.")}</span>
      <.button id="join-space" variant="primary" phx-click="join">{gettext("Join")}</.button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :keep, :string, default: nil
  attr :list, :string, required: true
  attr :messages, :string, required: true
  attr :mentionable, :list, default: nil
  attr :mentions, :string, default: "mentions"
  attr :scope, :any, required: true
  attr :label, :string, required: true
  attr :placeholder, :string, required: true

  defp composer(assigns) do
    ~H"""
    <form
      id={@id}
      class="compose"
      phx-hook=".Composer"
      phx-update="ignore"
      data-keep={@keep}
      data-list={@list}
      data-messages={@messages}
      data-members={if @mentionable, do: Jason.encode!(@mentionable)}
      data-person={gettext("Person")}
      data-agent={gettext("Agent")}
      data-any={gettext("Whichever agent has time")}
    >
      <div
        id={@mentions}
        class="mentions"
        role="listbox"
        aria-label={gettext("Members")}
        hidden
      >
      </div>
      <textarea
        name="text"
        class="entry"
        rows="1"
        maxlength={Chats.longest()}
        aria-label={@label}
        placeholder={@placeholder}
      ></textarea>
      <%!-- Not a submit button: before the page is ready, that would load it again. --%>
      <button id={"#{@id}-send"} type="button" class="btn primary">{gettext("Send")}</button>
      <template>
        <div class="msg waiting">
          <.face member={@scope.member} />
          <div>
            <div class="by">
              <b>{@scope.member.name}</b>
              <span class="m">{gettext("Sending…")}</span>
            </div>
            <div class="said"></div>
          </div>
        </div>
      </template>
    </form>
    """
  end

  attr :thread, :map, required: true
  attr :space, :map, required: true
  attr :chat, :map, required: true
  attr :current_scope, :any, required: true
  attr :mentionable, :list, default: []
  attr :made, :map, default: %{}
  attr :plans, :map, default: %{}
  attr :workers, :list, default: []
  attr :artifacts, :map, default: %{}
  attr :at, :any, default: nil
  attr :page?, :boolean, default: false, doc: "on a page of its own, where the chat would be"
  attr :questions, :list, required: true
  attr :in_thread, :map, required: true, doc: "its meetings, see `MeetingParts.load/1`"
  attr :asking, :list, required: true, doc: "the open questions, with who could answer them"
  attr :askable, :any, required: true, doc: "who can be asked something, while someone does that"
  attr :ask, :map, required: true
  attr :answer, :map, required: true

  defp thread(assigns) do
    %{in_thread: %{talks: talks}, thread: thread} = assigns

    assigns =
      assign(assigns,
        now: MeetingParts.open(talks),
        last: List.last(talks),
        # A meeting that ended has its minutes in a message.
        minutes: for(t <- talks, t.minutes != nil, into: %{}, do: {t.minutes, t}),
        said: MeetingParts.with_marks([thread.top | thread.replies], talks)
      )

    ~H"""
    <div id="thread" class={["thread-panel", @page? && "thread-page", @last && "with-agenda"]}>
      <div :if={!@page?} class="ptop">
        <span>{gettext("Thread")}</span>
        <.button
          id="thread-page"
          class="btn small"
          navigate={thread_page_path(@space, @chat, @thread.top.number)}
        >{gettext("Full page")}</.button>
        <.link
          id="close-thread"
          class="link"
          patch={thread_path(@space, @chat, nil)}
        >{gettext("Close")}</.link>
      </div>
      <MeetingParts.agenda
        :if={@last}
        talk={@last}
        page?={@page?}
        me={@current_scope.member.id}
        space={@space}
        in_thread={@in_thread}
      />
      <div
        id="thread-body"
        class="thread-body"
        data-reply={@thread.top.number}
        data-keep={"thread:#{@current_scope.member.id}:#{@chat.id}:#{@thread.top.number}"}
        data-members={Jason.encode!(@mentionable)}
      >
        <div id="thread-talk" class="msgs" phx-hook=".ThreadTalk" data-at={@at} data-now={@now && ""}>
          <div id="thread-replies" role="log">
            <%= for message <- @said do %>
              <MeetingParts.mark :if={message.kind != "message.posted"} event={message} />
              <div
                :if={message.kind == "message.posted"}
                id={"thread-message-#{message.number}"}
                class={[
                  "msg",
                  message.number == @thread.top.number && "top",
                  mine?(message, @current_scope) && "forme",
                  message.number == @at && "here"
                ]}
                data-number={message.number}
                data-mention={mine?(message, @current_scope)}
                data-sent={message.actor_id == @current_scope.member.id && message.body["id"]}
              >
                <.face member={message.actor} />
                <div>
                  <.said_message
                    message={message}
                    id={"thread-message-#{message.number}"}
                    space={@space}
                    made={@made}
                    plans={@plans}
                    workers={@workers}
                    artifacts={Map.get(@artifacts, message.number, [])}
                    current_scope={@current_scope}
                  />
                  <MeetingParts.after_it
                    :if={talk = @minutes[message.number]}
                    talk={talk}
                    writers={@in_thread.writers}
                    space={@space}
                  />
                  <div
                    :if={message.number == @thread.top.number && (@thread.top.replies || 0) > 0}
                    class="acts"
                  >
                    <span>
                      {ngettext("1 reply", "%{count} replies", @thread.top.replies)}
                      <span class="m">·
                      <.time
                        id={"thread-last-reply-#{message.number}"}
                        at={@thread.top.last_reply_at}
                      /></span>
                    </span>
                  </div>
                </div>
              </div>
            <% end %>
          </div>
          <div :if={@space.mine} id="thread-waiting" phx-update="ignore"></div>
          <MeetingParts.going_on :if={@now} talk={@now} me={@current_scope.member.id} />
          <.question
            :for={{q, able} <- @asking}
            question={q}
            able={able}
            me={@current_scope.member.id}
            form={@answer}
          />
          <.answered_questions questions={@questions} id="thread-answered" />
          <div :if={!@askable && !@chat.archived_at} class="acts">
            <.button
              :if={:work in @space.may}
              id="asking-someone"
              class="btn small"
              phx-click="asking-someone"
              phx-value-on="true"
            >{gettext("Ask someone…")}</.button>
            <.button
              :if={:call_meetings in @space.may && !@now}
              id="call-meeting-here"
              class="btn small"
              navigate={
                ~p"/spaces/#{@space.id}/meetings/new?chat=#{@chat.id}&at=#{@thread.top.number}"
              }
            >{gettext("Call a meeting")}</.button>
          </div>
          <.ask_form :if={@askable && :work in @space.may} form={@ask} able={@askable} />
        </div>
        <.composer
          :if={:post in @space.may && !@chat.archived_at}
          id="thread-composer"
          list="#thread-waiting"
          messages="#thread-replies"
          mentions="thread-mentions"
          scope={@current_scope}
          label={gettext("Reply in thread")}
          placeholder={gettext("Reply in thread")}
        />
        <div
          :if={@page?}
          class="thread-page-foot"
        >
          <.no_writing space={@space} chat={@chat} />
        </div>
      </div>
    </div>
    """
  end

  # What one message says, with the issue and plan that came of it.
  attr :message, :map, required: true
  attr :id, :string, required: true
  attr :space, :map, required: true
  attr :made, :map, required: true
  attr :plans, :map, required: true
  attr :workers, :list, required: true
  attr :artifacts, :list, required: true
  attr :current_scope, :any, required: true

  defp said_message(assigns) do
    ~H"""
    <div class="by">
      <b>{if @message.actor, do: @message.actor.name, else: gettext("An automation")}</b>
      <.time id={"#{@id}-at"} at={@message.at} />
      <span :if={@message.body["spoke_up"]} class="chip">{gettext("Spoke up")}</span>
      <MeetingParts.did :if={@message.body["meeting"]} message={@message} />
      <span :if={:work in @space.may && !@made[@message.number]} class="tools">
        <.button
          class="btn small make-issue"
          phx-click="make-issue"
          phx-value-number={@message.number}
        >{gettext("Make an issue")}</.button>
      </span>
    </div>
    <div :if={@message.body["text"] != ""} class="said" phx-no-format>{raw(said(@message.body, @space))}</div>
    <.link
      :if={issue = @made[@message.number]}
      class="link"
      navigate={~p"/spaces/#{@space.id}/board/#{issue.number}"}
    >{issue.ref} {issue.title}</.link>
    <.plan
      :if={plan = @plans[@message.number]}
      plan={plan}
      me={@current_scope.member.id}
      may?={:work in @space.may}
      workers={@workers}
    />
    <ArtifactParts.card :for={a <- @artifacts} artifact={a} />
    """
  end

  attr :questions, :list, required: true
  attr :meetings, :list, required: true
  attr :to, :string, required: true, doc: "where the thread is"

  # What someone asked about a message, and the meetings about it. The thread has all of it.
  defp came_of_it(assigns) do
    ~H"""
    <.link :for={q <- @questions} class="nowbox" patch={@to}>
      <b>{asks(q)}</b>
      <span class="d">
        {if q.state == :open,
          do: gettext("Waiting for %{name}.", name: q.to.name),
          else: gettext("Answered: %{text}", text: QuestionParts.answer(q))}
      </span>
    </.link>
    <MeetingParts.meeting_card :for={m <- @meetings} meeting={m} />
    """
  end

  # A thread on a page of its own.
  defp thread_page_path(space, chat, number),
    do: ~p"/spaces/#{space.id}/chats/#{chat.id}/threads/#{number}"

  defp mine?(message, scope), do: scope.member.name in (message.body["mentions"] || [])

  # The text of a message as markdown. The names of who was told stand out, and
  # issue numbers link to the board.
  defp said(%{"text" => text} = body, space) do
    Markdown.to_html(to_string(text),
      mentions: body["mentions"] || [],
      issues: [space: space.id, prefix: space.prefix]
    )
  end

  defp said(_, _), do: ""

  # How agents behave here.
  defp speaks(%{speak_up: true}, times) when times > 0 do
    ngettext(
      "Agents answer when mentioned, and may speak up once a day each.",
      "Agents answer when mentioned, and may speak up %{count} times a day each.",
      times
    )
  end

  defp speaks(_, _), do: gettext("Agents only answer when someone mentions them.")

  defp readers(:open), do: gettext("Everyone in the organisation can read this.")
  defp readers(_), do: gettext("Only they can read this.")
end
