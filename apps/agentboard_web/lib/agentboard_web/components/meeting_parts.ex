defmodule AgentboardWeb.MeetingParts do
  @moduledoc """
  A meeting on the pages. From outside it's a link to its thread: on its issue, under its
  message and in the inbox. In its thread it's the agenda, whose turn it is, and what someone
  can do. `AgentboardWeb.ChatLive` shows the thread, and gives `load/1` and `act/3` its socket.
  """
  use AgentboardWeb, :html
  import Phoenix.LiveView, only: [connected?: 1, put_flash: 3]
  alias Agentboard.Meetings

  @doc "Where it is: its thread. A few from before meetings were threads have none."
  def meeting_path(%{chat_id: chat, message_number: n} = m) when chat != nil and n != nil,
    do: ~p"/spaces/#{m.space_id}/chats/#{chat}?at=#{n}"

  def meeting_path(m), do: ~p"/spaces/#{m.space_id}/meetings/#{m.id}"

  @doc "Who called it, in words."
  def called(%{by: nil}), do: gettext("Called by an automation")
  def called(%{by: by}), do: gettext("Called by %{name}", name: by.name)

  @doc "How far it is, in words."
  def how_far(%{state: :open} = meeting) do
    at = Enum.find_index(meeting.items, &(&1["result"] == nil)) || 0

    gettext("Item %{n} of %{count}: %{item}",
      n: at + 1,
      count: length(meeting.items),
      item: Enum.at(meeting.items, at)["text"]
    )
  end

  def how_far(meeting) do
    case for(%{"result" => result} when result != nil <- meeting.items, do: result) do
      [] -> gettext("It's over. Nothing was settled.")
      results -> gettext("Settled: %{results}", results: Enum.join(results, ". "))
    end
  end

  attr :meeting, :map, required: true

  @doc "One that goes on, with a link to it."
  def meeting_now(assigns) do
    ~H"""
    <.link id={"meeting-#{@meeting.id}"} class="nowbox" navigate={meeting_path(@meeting)}>
      <.card_title meeting={@meeting} />
      <span class="d">{called(@meeting)}</span>
    </.link>
    """
  end

  attr :meeting, :map, required: true

  @doc "One in the chat, under the message that its thread starts with."
  def meeting_card(assigns) do
    ~H"""
    <.link id={"card-of-#{@meeting.id}"} class="nowbox" patch={meeting_path(@meeting)}>
      <.card_title meeting={@meeting} />
      <span class="d">{how_far(@meeting)}</span>
    </.link>
    """
  end

  attr :meeting, :map, required: true

  defp card_title(assigns) do
    ~H"""
    <b>
      {if @meeting.state == :open,
        do: gettext("Meeting now: %{title}", title: @meeting.title),
        else: gettext("Meeting: %{title}", title: @meeting.title)}<span
        :if={@meeting.state == :open}
        class="pulse"
      ></span>
    </b>
    """
  end

  attr :meetings, :list, required: true

  @doc "What came of those that ended, the newest first."
  def meeting_results(assigns) do
    assigns = assign(assigns, :ended, for(%{state: :ended} = m <- assigns.meetings, do: m))

    ~H"""
    <section :if={@ended != []} class="meeting-results">
      <h4>{gettext("Meetings")}</h4>
      <div :for={m <- Enum.reverse(@ended)} id={"meeting-#{m.id}"} class="round">
        <.link class="link" navigate={meeting_path(m)}>{m.title}</.link>
        <.results meeting={m} />
      </div>
    </section>
    """
  end

  attr :meeting, :map, required: true

  @doc "Each point with its result."
  def results(assigns) do
    ~H"""
    <ul>
      <li :for={i <- @meeting.items}>
        {i["text"]} <b>{i["result"] || gettext("Not settled")}</b>
      </li>
    </ul>
    """
  end

  # How many of the open ones stand above a chat. The others are under their messages.
  @strips 3

  attr :meetings, :list, required: true
  attr :me, :string, required: true

  @doc "The ones that are open now, above their chat. Those of this member come first."
  def strips(assigns) do
    open = for %{state: :open} = m <- assigns.meetings, do: {m, seat(m, assigns.me)}
    {shown, more} = open |> Enum.sort_by(&is_nil(elem(&1, 1))) |> Enum.split(@strips)
    assigns = assign(assigns, shown: shown, more: length(more))

    ~H"""
    <div :for={{m, seat} <- @shown} id={"meeting-now-#{m.id}"} class="strip">
      <span><b>{gettext("Meeting now:")}</b> {m.title}</span>
      <.button class="btn small" patch={meeting_path(m)}>{if seat,
        do: gettext("Go to it"),
        else: gettext("See it")}</.button>
    </div>
    <div :if={@more > 0} id="more-meetings" class="strip">
      <span>{ngettext("1 more meeting is open here", "%{count} more meetings are open here", @more)}</span>
    </div>
    """
  end

  ## In its thread

  # What the components here need to know, which the page keeps as `:in_thread`:
  #
  #   * `talks` - its meetings, each as in `Meetings.get/2`
  #   * `writers` - the agent roles that can turn the results into issues, as options
  #   * `settling?` and `settle` - whether someone writes down a result, and the form for it
  #   * `sure?` - whether they're asked if the meeting should end
  @nothing_begun %{settling?: false, settle: to_form(%{}, as: :settle), sure?: false}

  @doc "What a page with a thread starts with."
  def start(socket),
    do: assign(socket, :in_thread, Map.merge(@nothing_begun, %{talks: [], writers: []}))

  @doc "Forgets what someone was about to do, which is for one thread."
  def reset(socket), do: put(socket, @nothing_begun)

  @doc "Keeps what someone types, so that news don't replace it."
  def typing(socket, params), do: put(socket, %{settle: to_form(params, as: :settle)})

  defp put(socket, changes), do: update(socket, :in_thread, &Map.merge(&1, changes))

  @doc """
  Reads the meetings of the `:thread`. The page knows from its `:meetings` whether there are
  any. Whoever reads the minutes here has seen them.
  """
  def load(%{assigns: %{thread: %{top: %{number: number}}, meetings: meetings}} = socket)
      when not is_map_key(meetings, number),
      do: put(socket, %{talks: [], writers: []})

  def load(%{assigns: %{thread: %{top: top}, chat: chat, current_scope: scope}} = socket) do
    case Meetings.in_thread(scope, chat.id, top.number) do
      {:ok, talks} ->
        if connected?(socket), do: Enum.each(talks, &seen(scope, &1.meeting))
        put(socket, %{talks: talks, writers: writers(socket.assigns, talks)})

      {:error, _} ->
        start(socket)
    end
  end

  defp seen(scope, %{state: :ended} = meeting) do
    if match?(%{seen_at: nil}, seat(meeting, scope.member.id)),
      do: Meetings.close(scope, meeting.id)
  end

  defp seen(_, _), do: :ok

  defp writers(assigns, talks) do
    with true <- Enum.any?(talks, &(&1.meeting.state == :ended)),
         {:ok, writers} <- Meetings.writers(assigns.current_scope, assigns.id) do
      for r <- writers, do: {gettext("Ask %{name}", name: r.name), r.name}
    else
      _ -> []
    end
  end

  @doc "The meeting that is open in a thread, or `nil`."
  def open(talks), do: Enum.find(talks, &(&1.meeting.state == :open))

  defp seat(meeting, member_id), do: Enum.find(meeting.seats, &(&1.member_id == member_id))

  @doc "The events that `act/3` takes."
  def events, do: ~w(answer-invitation settling settle sure finish make-issues)

  @doc "Does what someone chose about a meeting in the thread. The page reads it again then."
  def act("answer-invitation", %{"answer" => answer, "meeting" => id}, socket) do
    answer = if answer == "joined", do: :joined, else: :minutes

    message =
      if answer == :joined,
        do: gettext("You joined. You can speak at any time."),
        else: gettext("They go on without you, and you get the minutes")

    change(socket, &Meetings.answer(&1, id, answer), message)
  end

  def act("settling", %{"on" => on}, socket) do
    proposal =
      with %{meeting: meeting} <- open(socket.assigns.in_thread.talks), do: meeting.proposal

    socket |> typing(%{"result" => proposal || ""}) |> put(%{settling?: on == "true"})
  end

  def act("settle", %{"settle" => params}, socket) do
    point = String.to_integer(params["point"])
    settled = &Meetings.settle(&1, params["meeting"], point, params["result"])
    change(socket, settled, gettext("It's settled"))
  end

  def act("sure", params, socket), do: put(socket, %{sure?: params["on"] == "true"})

  def act("finish", %{"about" => id}, socket) do
    message = gettext("The meeting is over. The minutes are in the thread.")
    change(socket, &Meetings.finish(&1, id), message)
  end

  def act("make-issues", %{"to" => to}, socket) do
    case Map.to_list(to) do
      [{_, ""}] -> socket
      [{id, role}] -> make_issues(socket, id, role)
    end
  end

  defp make_issues(socket, id, role) do
    case Meetings.make_issues(socket.assigns.current_scope, id, role) do
      {:ok, role} ->
        put_flash(
          socket,
          :info,
          gettext(
            "An agent with the role %{role} proposes issues. Nothing is on the board before someone approves it.",
            role: role.name
          )
        )

      {:error, reason} ->
        refused(socket, problem(reason))
    end
  end

  defp change(socket, fun, message) do
    case fun.(socket.assigns.current_scope) do
      {:ok, _} -> socket |> reset() |> put_flash(:info, message)
      {:error, reason} -> put_flash(socket, :error, problem(reason))
    end
  end

  @doc "Why something about a meeting didn't work, in words."
  def problem(:nobody), do: gettext("Choose at least one other member.")
  def problem(:there_already), do: gettext("There is a meeting about this issue already.")
  def problem(:meeting_here), do: gettext("There is a meeting in this thread already.")
  def problem(:finished), do: gettext("The meeting is over.")
  def problem(:moved), do: gettext("It changed in the meantime, so have another look.")
  def problem(:asked_already), do: gettext("Someone asked for that already.")
  def problem(:archived), do: gettext("The chat is archived. Bring it back first.")

  def problem(:invalid),
    do: gettext("It needs a few words, and 1 to 10 points on the agenda.")

  def problem(_), do: gettext("That didn't work. Try again.")

  attr :talk, :map, required: true, doc: "one of the `talks`"
  attr :page?, :boolean, required: true, doc: "whether the thread has a page of its own"
  attr :me, :string, required: true
  attr :space, :map, required: true
  attr :in_thread, :map, required: true

  @doc "The agenda, beside a thread that has a page of its own, or on top of one beside the chat."
  def agenda(%{page?: true} = assigns) do
    ~H"""
    <aside id="meeting-agenda" class="agenda">
      <h3>{@talk.meeting.title}</h3>
      <p class="m how-far">{how_far(@talk.meeting)}</p>
      <.points meeting={@talk.meeting} me={@me} space={@space} in_thread={@in_thread} />
    </aside>
    """
  end

  def agenda(assigns) do
    ~H"""
    <div id="meeting-agenda" class="agenda fold">
      <h3>{@talk.meeting.title}</h3>
      <details
        id={"agenda-of-#{@talk.meeting.id}"}
        open={@talk.meeting.state == :open}
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary class="how-far">{how_far(@talk.meeting)}</summary>
        <.points meeting={@talk.meeting} me={@me} space={@space} in_thread={@in_thread} />
      </details>
    </div>
    """
  end

  attr :meeting, :map, required: true
  attr :me, :string, required: true
  attr :space, :map, required: true
  attr :in_thread, :map, required: true

  defp points(assigns) do
    %{meeting: meeting, space: space} = assigns
    on? = meeting.state == :open

    assigns =
      assign(assigns,
        on?: on?,
        at: on? && Enum.find_index(meeting.items, &(&1["result"] == nil)),
        settle?: on? and :work in space.may,
        finish?: on? and (meeting.by_id == assigns.me or :take_back in space.may),
        agents?: Enum.any?(meeting.seats, &(&1.member.kind == :agent))
      )

    ~H"""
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
      :if={@settle? && @in_thread.settling? && @at}
      for={@in_thread.settle}
      id="settle-form"
      class="stack"
      phx-change="typing"
      phx-submit="settle"
    >
      <input type="hidden" name="settle[meeting]" value={@meeting.id} />
      <input type="hidden" name="settle[point]" value={@at + 1} />
      <.input
        field={@in_thread.settle[:result]}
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
    <div :if={@settle? || @finish?} class="acts">
      <.button
        :if={@settle? && !@in_thread.settling?}
        id="settling"
        class="btn small"
        phx-click="settling"
        phx-value-on="true"
      >{gettext("Settle this point…")}</.button>
      <.button
        :if={@finish? && !@in_thread.sure?}
        id="finishing"
        class="btn small"
        phx-click="sure"
        phx-value-on="true"
      >{gettext("End meeting…")}</.button>
    </div>
    <.confirm
      :if={@finish? && @in_thread.sure?}
      id="confirm-finish"
      title={gettext("End this meeting?")}
      event="finish"
      about={@meeting.id}
      yes={gettext("End it")}
    >
      {gettext("Points without a result stay open, and work that waits for it goes on.")}
    </.confirm>
    <h4>{gettext("Taking part")}</h4>
    <div class="seats">
      <span :for={s <- @meeting.seats}>
        <.who member={s.member} />
        <span :if={s.answer != :joined} class="m">{answer_name(s.answer)}</span>
      </span>
    </div>
    <p class="m">
      {called(@meeting)}<span :if={@on? && @agents?}>. {gettext(
        "Agents speak one at a time, and have %{n} more turns together. Then a person decides.",
        n: max(@meeting.most - @meeting.said, 0)
      )}</span>
    </p>
    <p :if={@meeting.issue} class="m">
      {gettext("About")}
      <.link
        id="meeting-issue"
        class="link"
        navigate={~p"/spaces/#{@space.id}/board/#{@meeting.issue.number}"}
      >{@meeting.issue.ref} {@meeting.issue.title}</.link>
    </p>
    """
  end

  defp answer_name(:invited), do: gettext("Invited")
  defp answer_name(:minutes), do: gettext("Gets the minutes")

  @doc """
  The messages of a thread with what happened in its meetings between them, in order: where
  each one was called and what it settled, see `mark/1`.
  """
  def with_marks(messages, talks) do
    marks = for %{marks: marks} <- talks, mark <- marks, do: mark
    Enum.sort_by(messages ++ marks, & &1.number)
  end

  attr :event, :map, required: true

  @doc "Something that happened in a meeting, between what is said."
  def mark(%{event: %{kind: "meeting.called"}} = assigns) do
    ~H"""
    <div id={"mark-#{@event.number}"} class="starts">
      {gettext("Meeting starts: %{title}", title: @event.body["title"])}
    </div>
    """
  end

  def mark(assigns) do
    ~H"""
    <div id={"mark-#{@event.number}"} class="settled">
      {gettext("Settled: %{result}", result: @event.body["result"])}
    </div>
    """
  end

  attr :message, :map, required: true

  @doc "What an agent did with its turn, besides what it said."
  def did(assigns) do
    ~H"""
    <span :if={@message.body["what"] == "proposed"} class="chip">{gettext("Proposes")}</span>
    <span :if={@message.body["what"] == "agreed"} class="chip ok">{gettext("Agrees")}</span>
    """
  end

  attr :talk, :map, required: true
  attr :me, :string, required: true

  @doc "What is new at the end of the thread: an invitation, the proposal and whose turn it is."
  def going_on(assigns) do
    %{talk: %{meeting: meeting}, me: me} = assigns
    agreed = for s <- meeting.seats, s.member_id in meeting.agreed, do: s.member.name

    assigns =
      assign(assigns,
        meeting: meeting,
        agreed: agreed,
        invited?: match?(%{answer: :invited}, seat(meeting, me))
      )

    ~H"""
    <div :if={@invited?} id="invitation" class="box">
      <b>{gettext("You're invited.")}</b>
      <div class="acts">
        <.button
          id="join"
          class="btn small primary"
          phx-click="answer-invitation"
          phx-value-meeting={@meeting.id}
          phx-value-answer="joined"
        >{gettext("Join")}</.button>
        <.button
          id="send-minutes"
          class="btn small"
          phx-click="answer-invitation"
          phx-value-meeting={@meeting.id}
          phx-value-answer="minutes"
        >{gettext("Send me the minutes")}</.button>
      </div>
    </div>
    <div :if={@meeting.proposal} id="proposal" class="box">
      <b>{gettext("Proposed: %{result}", result: @meeting.proposal)}</b>
      <span class="d">
        {if @agreed == [],
          do: gettext("No agent has agreed to it yet"),
          else: gettext("Agreed so far: %{names}", names: Enum.join(@agreed, ", "))}
      </span>
    </div>
    <p :if={@meeting.turn_of} id="turn" class="m">
      {gettext("It's %{name}'s turn", name: @meeting.turn_of.name)}<span class="pulse"></span>
    </p>
    """
  end

  attr :talk, :map, required: true
  attr :writers, :list, required: true, doc: "who can write the results down, as options"
  attr :space, :map, required: true

  @doc "What can be done with the results, under the message with the minutes."
  def after_it(assigns) do
    %{talk: %{meeting: meeting, asked: asked}, space: space} = assigns
    settled? = Enum.any?(meeting.items, & &1["result"])
    under_way? = match?(%{under_way?: true}, asked)
    write? = settled? and [:work, :post] -- space.may == [] and not under_way?

    assigns =
      assign(assigns,
        meeting: meeting,
        asked: asked,
        write?: write?,
        keep?: settled? and :post in space.may
      )

    ~H"""
    <p :if={@asked && !@asked.plan} id={"asked-for-issues-#{@meeting.id}"} class="m">
      {if @asked.waiting?,
        do: gettext("%{name} was asked to propose issues.", name: @asked.agent.name),
        else:
          gettext("%{name} was asked to propose issues, but none came of it yet.",
            name: @asked.agent.name
          )}
    </p>
    <div :if={@keep? || (@write? && @writers != [])} class="acts">
      <.pick
        :if={@write? && @writers != []}
        id={"make-issues-#{@meeting.id}"}
        event="make-issues"
        name={"to[#{@meeting.id}]"}
        saved=""
        options={[{gettext("Turn into issues…"), ""} | @writers]}
        label={gettext("Ask an agent to turn the results into issues")}
      />
      <.button
        :if={@keep?}
        id={"learned-#{@meeting.id}"}
        class="btn small"
        navigate={~p"/spaces/#{@space.id}/knowledge/new?meeting=#{@meeting.id}"}
      >{gettext("Keep the result as knowledge")}</.button>
    </div>
    <p :if={@write? && @writers == []} id={"no-writers-#{@meeting.id}"} class="m">
      {gettext("An agent could turn the results into issues, but no agent role here may propose any.")}
    </p>
    """
  end
end
