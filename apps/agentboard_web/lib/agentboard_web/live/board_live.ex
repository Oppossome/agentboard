defmodule AgentboardWeb.BoardLive do
  @moduledoc """
  The board of a space, and an issue in a panel beside it or on a page of its own.

  Nobody drags a card. Someone says how their work went, and the workflow moves it.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.{Happened, IssueParts, RunParts, SpaceParts}
  import AgentboardWeb.QuestionParts, only: [answered: 1, question: 1]
  alias Agentboard.{Chats, Events, Issues, Questions, Runs, Spaces, Workflow}
  alias AgentboardWeb.QuestionParts

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)

    {:ok,
     socket
     |> assign(id: id, number: nil, at: nil, open: nil, mine?: false, sent: 0, again?: false)
     |> stream_configure(:history, dom_id: &"happened-#{&1.number}")
     |> load()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    number = number(params["number"])
    # The panel and the page each have a list of their own, so it starts again.
    at = {socket.assigns.live_action, number}

    socket =
      if at != socket.assigns.at,
        do:
          assign(socket,
            sending_back?: false,
            skipping?: false,
            last: 0,
            first: 0,
            sent: socket.assigns.sent + 1,
            again?: false
          ),
        else: socket

    {:noreply,
     socket
     |> assign(at: at, number: number, mine?: params["show"] == "mine")
     |> assign(message: to_form(%{}, as: :message), back: to_form(%{}, as: :back))
     |> assign(skip: to_form(%{}, as: :skip), answer: to_form(%{}, as: :answer))
     |> open(params["number"])}
  end

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, members} <- Spaces.members(scope, id),
         {:ok, workers} <- Issues.workers(scope, id),
         {:ok, ready} <- Runs.readiness(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, board} <- Issues.board(scope, id) do
      assign(socket,
        space: space,
        members: members,
        workers: workers,
        ready: ready,
        chats: chats,
        board: board,
        types: Map.new(board.workflow.stages, &{&1.id, &1.type})
      )
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  defp open(%{redirected: redirected} = socket, _) when redirected != nil, do: socket

  defp open(%{assigns: %{live_action: :new} = assigns} = socket, _) do
    if :work in assigns.space.may do
      assign(socket,
        page_title: "#{gettext("New issue")} · #{assigns.space.name}",
        open: nil,
        form: to_form(%{"kind" => "feature"}, as: :issue)
      )
    else
      push_navigate(socket, to: ~p"/spaces/#{assigns.id}/board")
    end
  end

  defp open(%{assigns: assigns} = socket, nil),
    do: assign(socket, page_title: "#{gettext("Board")} · #{assigns.space.name}", open: nil)

  defp open(%{assigns: assigns} = socket, _) do
    case Issues.get(assigns.current_scope, assigns.id, assigns.number) do
      {:ok, open} ->
        socket
        |> assign(page_title: "#{open.issue.ref} #{open.issue.title}", open: open)
        |> assign(asking: asking(assigns.current_scope, open.issue))
        |> load_history()

      {:error, _} ->
        socket
        |> put_flash(:error, gettext("That issue doesn't exist."))
        |> push_navigate(to: ~p"/spaces/#{assigns.id}/board")
    end
  end

  # Each question that is open, with who may answer it.
  defp asking(scope, issue) do
    for %{state: :open} = q <- issue.questions,
        {:ok, people} <- [Questions.people(scope, q.id)],
        do: {q, people}
  end

  # All of it the first time, and later only what is new.
  defp load_history(%{assigns: %{open: %{issue: issue}, last: last} = assigns} = socket) do
    opts = if last > 0, do: [after: last], else: []

    case Events.about(assigns.current_scope, assigns.id, issue.id, opts) do
      {:ok, []} ->
        socket

      {:ok, events} when last > 0 ->
        socket = assign(socket, last: hd(events).number)
        Enum.reduce(Enum.reverse(events), socket, &stream_insert(&2, :history, &1, at: 0))

      {:ok, events} ->
        socket
        |> assign(last: hd(events).number, first: List.last(events).number)
        |> assign(earlier?: length(events) >= 50)
        |> stream(:history, events, reset: true)

      {:error, _} ->
        leave_hidden(socket)
    end
  end

  # Numbers start at 1, so 0 is an issue that doesn't exist.
  defp number(nil), do: nil

  defp number(text) do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> 0
    end
  end

  @impl true
  def handle_event("create", %{"issue" => params}, %{assigns: assigns} = socket) do
    case Issues.create(assigns.current_scope, assigns.id, params) do
      {:ok, issue} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Added %{ref}", ref: issue.ref))
         |> load()
         |> push_patch(to: ~p"/spaces/#{assigns.id}/board/#{issue.number}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        form = to_form(changeset, as: :issue, action: :insert)
        {:noreply, assign(socket, :form, %{form | params: params})}

      {:error, _} ->
        {:noreply, failed(socket)}
    end
  end

  # What someone types is kept here, so that news from others doesn't replace it.
  def handle_event("typing", %{"issue" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :issue))}

  def handle_event("typing", %{"message" => params}, socket),
    do: {:noreply, assign(socket, :message, to_form(params, as: :message))}

  def handle_event("typing", %{"back" => params}, socket),
    do: {:noreply, assign(socket, :back, to_form(params, as: :back))}

  def handle_event("claim", _, socket) do
    act(socket, &Issues.claim(&1, &2.id), &gettext("You have %{ref} now", ref: &1.ref))
  end

  def handle_event("give", %{"member" => ""}, socket), do: {:noreply, socket}

  def handle_event("give", %{"member" => member_id}, socket) do
    act(socket, &Issues.give(&1, &2.id, member_id), fn issue ->
      name = Enum.find_value(socket.assigns.members, &(&1.id == member_id && &1.name))
      gettext("%{name} has %{ref} now", name: name, ref: issue.ref)
    end)
  end

  def handle_event("renew", _, socket) do
    act(socket, &Issues.renew(&1, &2.id), fn _ ->
      ngettext(
        "You have it for another day",
        "You have it for another %{count} days",
        Issues.claim_days()
      )
    end)
  end

  def handle_event("release", _, socket) do
    act(socket, &Issues.release(&1, &2.id), &gettext("%{ref} is Ready again", ref: &1.ref))
  end

  def handle_event("hand-in", %{"turn" => turn}, socket) do
    act(socket, &Issues.result(&1, &2.id, number(turn), :passed), &moved(&1, socket))
  end

  def handle_event("approve", %{"turn" => turn}, socket) do
    act(socket, &Issues.result(&1, &2.id, number(turn), :passed), &moved(&1, socket))
  end

  def handle_event("sending-back", %{"on" => on}, socket),
    do: {:noreply, assign(socket, :sending_back?, on == "true")}

  def handle_event("send-back", %{"back" => %{"problems" => text, "turn" => turn}}, socket) do
    problems = text |> String.split("\n") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    act(
      socket,
      &Issues.result(&1, &2.id, number(turn), {:failed, problems}),
      &moved(&1, socket)
    )
  end

  def handle_event("skipping", %{"on" => on}, socket),
    do: {:noreply, assign(socket, :skipping?, on == "true")}

  def handle_event("skip", %{"skip" => %{"reason" => reason, "turn" => turn}}, socket) do
    act(socket, &Issues.skip_review(&1, &2.id, number(turn), reason), &moved(&1, socket))
  end

  def handle_event("answer", %{"answer" => %{"question" => id, "text" => text}}, socket),
    do:
      act(socket, fn scope, _ -> Questions.answer(scope, id, text) end, &answered_by(&1, socket))

  def handle_event("answer", %{"question" => id, "answer" => value}, socket) do
    answer = QuestionParts.read(value)
    act(socket, fn scope, _ -> Questions.answer(scope, id, answer) end, &answered_by(&1, socket))
  end

  def handle_event("pass-question", %{"question" => id, "to" => to}, socket),
    do: pass_question(socket, id, to)

  def handle_event("pass-question", %{"to" => to}, socket) do
    case Map.to_list(to) do
      [{_, ""}] -> {:noreply, socket}
      [{id, member_id}] -> pass_question(socket, id, member_id)
    end
  end

  def handle_event("typing", %{"answer" => params}, socket),
    do: {:noreply, assign(socket, :answer, to_form(params, as: :answer))}

  def handle_event("typing", %{"skip" => params}, socket),
    do: {:noreply, assign(socket, :skip, to_form(params, as: :skip))}

  def handle_event("decide", %{"answer" => answer, "turn" => turn}, socket) do
    answer = if answer == "once_more", do: :once_more, else: :someone_else
    act(socket, &Issues.decide(&1, &2.id, number(turn), answer), &moved(&1, socket))
  end

  def handle_event("ask", %{"member" => ""}, socket), do: {:noreply, socket}

  def handle_event("ask", %{"member" => member_id}, socket) do
    act(socket, &Issues.ask_someone(&1, &2.id, member_id), fn _ -> gave(socket, member_id) end)
  end

  def handle_event("kind", %{"kind" => kind}, socket),
    do: act(socket, &Issues.change_kind(&1, &2.id, kind), fn _ -> gettext("Saved") end)

  def handle_event("write", %{"message" => %{"text" => text}}, %{assigns: assigns} = socket) do
    case Issues.write(assigns.current_scope, assigns.open.issue.id, text) do
      {:ok, _} ->
        # A new box, because the browser keeps what is in the one that has the cursor.
        {:noreply,
         socket
         |> assign(message: to_form(%{}, as: :message), sent: assigns.sent + 1, again?: true)
         |> load_history()}

      {:error, :invalid} ->
        {:noreply, socket}

      {:error, _} ->
        {:noreply, failed(socket)}
    end
  end

  def handle_event("earlier", _, %{assigns: assigns} = socket) do
    case Events.about(assigns.current_scope, assigns.id, assigns.open.issue.id,
           before: assigns.first
         ) do
      {:ok, events} ->
        first = if events == [], do: assigns.first, else: List.last(events).number

        {:noreply,
         socket
         |> assign(first: first, earlier?: length(events) >= 50)
         |> stream(:history, events, at: -1)}

      {:error, _} ->
        {:noreply, leave_hidden(socket)}
    end
  end

  def handle_event("join", _, %{assigns: assigns} = socket) do
    case Spaces.join(assigns.current_scope, assigns.id) do
      {:ok, _} -> {:noreply, load(socket)}
      {:error, _} -> {:noreply, failed(socket)}
    end
  end

  defp pass_question(socket, id, member_id) do
    act(socket, fn scope, _ -> Questions.give(scope, id, member_id) end, fn _ ->
      gave(socket, member_id)
    end)
  end

  defp gave(%{assigns: assigns}, member_id) do
    name = Enum.find_value(assigns.members, &(&1.id == member_id && &1.name))

    if member_id == assigns.current_scope.member.id,
      do: gettext("It's for you now"),
      else: gettext("%{name} was asked", name: name)
  end

  defp answered_by(question, socket) do
    name = Enum.find_value(socket.assigns.members, &(&1.id == question.member_id && &1.name))
    gettext("%{name} has your answer", name: name)
  end

  defp act(%{assigns: assigns} = socket, change, message) do
    case change.(assigns.current_scope, assigns.open.issue) do
      {:ok, issue} ->
        {:noreply,
         socket
         |> assign(sending_back?: false, back: to_form(%{}, as: :back))
         |> assign(skipping?: false, skip: to_form(%{}, as: :skip))
         |> assign(answer: to_form(%{}, as: :answer))
         |> put_flash(:info, message.(issue))
         |> again()}

      {:error, reason} ->
        {:noreply, socket |> put_back() |> put_flash(:error, problem(reason)) |> again()}
    end
  end

  defp again(socket) do
    socket = load(socket)
    if socket.redirected || !socket.assigns.open, do: socket, else: open(socket, :again)
  end

  defp failed(socket),
    do:
      socket
      |> put_back()
      |> put_flash(:error, gettext("That didn't work. Try again."))
      |> again()

  defp problem({:taken, name}), do: gettext("%{name} has it already.", name: name)
  defp problem(:finished), do: gettext("It's done already.")
  defp problem(:moved), do: gettext("It changed in the meantime, so have another look.")
  defp problem(:no_problems), do: gettext("Say what has to change first.")

  defp problem(:own_work),
    do: gettext("Whoever worked on it doesn't check it.")

  defp problem(:no_reason), do: gettext("Say why first.")

  defp problem(:required),
    do:
      gettext(
        "The owner requires a person's check for this. Only who the owner allows can skip it."
      )

  defp problem(_), do: gettext("That didn't work. Try again.")

  defp moved(issue, socket) do
    stage = Workflow.stage(socket.assigns.board.workflow, issue.stage)

    cond do
      issue.finished_at -> gettext("%{ref} is done", ref: issue.ref)
      issue.waiting == :stuck -> gettext("That's the limit, so a person decides now")
      issue.waiting == :merge -> gettext("%{ref} goes into the project now", ref: issue.ref)
      stage -> gettext("%{ref} is in %{stage} now", ref: issue.ref, stage: stage.name)
      true -> gettext("Saved")
    end
  end

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, again(socket)}

  ## Showing it

  @impl true
  def render(%{live_action: :page} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={gettext("Issue %{ref}", ref: @open.issue.ref)}
      flush
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:board} /></:menu>
      <:actions>
        <.button patch={~p"/spaces/#{@space.id}/board/#{@number}"}>{gettext("Show on the board")}</.button>
      </:actions>
      <div class="page">
        <article>
          <h2>{@open.issue.title}</h2>
          <.details {detail_attrs(assigns)} />
        </article>
        <aside class="chatter" aria-label={gettext("History")}>
          <.writing :if={:work in @space.may} form={@message} sent={@sent} again?={@again?} />
          <.history streams={@streams} earlier?={@earlier?} />
        </aside>
      </div>
    </Layouts.app>
    """
  end

  def render(%{live_action: :new} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={gettext("New issue")}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:board} /></:menu>
      <.form for={@form} id="issue-form" class="stack" phx-change="typing" phx-submit="create">
        <.input
          field={@form[:title]}
          label={gettext("What needs doing?")}
          maxlength={Issues.title_length()}
          required
          phx-mounted={JS.focus()}
        />
        <.input
          field={@form[:text]}
          type="textarea"
          rows="4"
          label={gettext("Anything they should know?")}
        />
        <div>
          <.input
            field={@form[:kind]}
            type="select"
            label={gettext("What kind of work is it?")}
            options={kind_options()}
          />
          <span class="d">{kind_hint(@board.workflow)}</span>
        </div>
        <div>
          <.input
            field={@form[:member]}
            type="select"
            label={gettext("Who should do it?")}
            options={
              [{gettext("Whoever is free"), ""}, {gettext("Me"), @current_scope.member.id}] ++
                others(@workers, @current_scope)
            }
          />
          <span :if={@ready != :ready && Enum.any?(@workers, &(&1.kind == :agent))} class="d">
            {not_ready(@ready)}
          </span>
        </div>
        <div class="acts">
          <.button id="add-issue" variant="primary">{gettext("Add issue")}</.button>
          <.button patch={~p"/spaces/#{@space.id}/board"}>{gettext("Cancel")}</.button>
        </div>
      </.form>
    </Layouts.app>
    """
  end

  def render(assigns) do
    shown =
      if assigns.mine?,
        do: Enum.filter(assigns.board.issues, &mine?(&1, assigns)),
        else: assigns.board.issues

    assigns =
      assign(assigns,
        columns: Enum.group_by(shown, & &1.stage),
        waiting:
          Enum.count(shown, &(needs_person?(&1) or MapSet.member?(assigns.board.asking, &1.id))),
        query: if(assigns.mine?, do: "?show=mine", else: "")
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={gettext("Board")}
      flush
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:board} /></:menu>
      <:actions>
        <.button navigate={~p"/spaces/#{@space.id}/workflow"}>{gettext("Workflow")}</.button>
        <.button
          :if={:work in @space.may}
          id="new-issue"
          variant="primary"
          patch={~p"/spaces/#{@space.id}/board/new"}
        >{gettext("New issue")}</.button>
        <.button :if={!@space.mine} id="join-space" variant="primary" phx-click="join">{gettext(
          "Join"
        )}</.button>
      </:actions>

      <nav class="pills" aria-label={gettext("Show")}>
        <.link class="pill" patch={~p"/spaces/#{@space.id}/board"} aria-current={!@mine? && "true"}>{gettext(
          "Everything"
        )}</.link>
        <.link
          id="only-mine"
          class="pill"
          patch={~p"/spaces/#{@space.id}/board?show=mine"}
          aria-current={@mine? && "true"}
        >{gettext("Mine")}</.link>
      </nav>
      <div class="cols" style={"--n:#{length(@board.workflow.stages)}"}>
        <section :for={s <- @board.workflow.stages} id={"stage-#{s.id}"}>
          <h4>
            {s.name}<span class="m">{if @mine?,
              do: length(Map.get(@columns, s.id, [])),
              else: Map.get(@board.counts, s.id, 0)}</span>
          </h4>
          <.card
            :for={i <- Map.get(@columns, s.id, [])}
            issue={i}
            type={s.type}
            sent_back={i.id in @board.sent_back}
            skipped={i.id in @board.skipped}
            asking={i.id in @board.asking}
            open={i.number == @number}
            to={~p"/spaces/#{@space.id}/board/#{i.number}" <> @query}
          />
          <p
            :if={!@mine? && Map.get(@board.counts, s.id, 0) > length(Map.get(@columns, s.id, []))}
            class="d"
          >
            {gettext("Only the newest are shown")}
          </p>
        </section>
      </div>

      <:foot>{ngettext("1 waits for a person", "%{count} wait for a person", @waiting)}</:foot>

      <:panel :if={@open}>
        <div class="ptop">
          <span class="m">{@open.issue.ref}</span>
          <.button class="btn small" patch={~p"/spaces/#{@space.id}/issues/#{@number}"}>{gettext(
            "Full page"
          )}</.button>
          <.button id="close-panel" class="btn small" patch={~p"/spaces/#{@space.id}/board" <> @query}>
            {gettext("Close")}
          </.button>
        </div>
        <div class="pin">
          <h3>{@open.issue.title}</h3>
          <.details {detail_attrs(assigns)} />
          <.history streams={@streams} earlier?={@earlier?} />
        </div>
        <.writing :if={:work in @space.may} form={@message} sent={@sent} again?={@again?} />
      </:panel>
    </Layouts.app>
    """
  end

  defp mine?(issue, assigns) do
    me = assigns.current_scope.member.id
    match?(%{member_id: ^me}, issue.claim) or issue.reviewer_id == me
  end

  # Everyone else who can work here, people first.
  defp others(workers, scope) do
    {people, agents} =
      workers
      |> Enum.reject(&(&1.id == scope.member.id))
      |> Enum.split_with(&(&1.kind == :person))

    Enum.map(people, &{&1.name, &1.id}) ++
      Enum.map(agents, &{gettext("%{name}, an agent", name: &1.name), &1.id})
  end

  defp kind_hint(workflow) do
    if Enum.all?(Workflow.strict_kinds(), &Workflow.safe?(workflow, &1)),
      do: gettext("Here, security and data work gets a final check by a person."),
      else: gettext("The workflow can use this, for example to ask for a person's check.")
  end

  defp detail_attrs(assigns) do
    %{issue: issue, stage: stage, reviewers: reviewers, skipping: skipping} = assigns.open
    for_someone? = assigns.space.mine and issue.waiting in [:review, :stuck]
    me = assigns.current_scope.member.id
    reviewer_ids = Enum.map(reviewers, & &1.id)

    %{
      issue: issue,
      stage: stage,
      kinds: assigns.open.kinds,
      asking: assigns.asking,
      answer: assigns.answer,
      workflow: assigns.board.workflow,
      space: assigns.space,
      back: assigns.back,
      sending_back?: assigns.sending_back?,
      skip: assigns.skip,
      skipping: skipping,
      skipping?: assigns.skipping?,
      others: Enum.reject(reviewers ++ assigns.open.agents, &(&1.id in [me, issue.reviewer_id])),
      workers: others(assigns.workers, assigns.current_scope),
      ready: assigns.ready,
      me: me,
      mine?: match?(%{member_id: ^me}, issue.claim),
      asked?: for_someone? and issue.reviewer_id == me,
      could?: for_someone? and me in reviewer_ids,
      take_back?: :take_back in assigns.space.may
    }
  end

  attr :issue, :map, required: true
  attr :stage, :map, required: true
  attr :kinds, :list, required: true
  attr :asking, :list, required: true, doc: "each open question, with who may answer it"
  attr :answer, :map, required: true
  attr :workflow, :map, required: true
  attr :space, :map, required: true
  attr :back, :map, required: true
  attr :sending_back?, :boolean, required: true
  attr :skip, :map, required: true
  attr :skipping, :atom, required: true
  attr :skipping?, :boolean, required: true
  attr :others, :list, required: true
  attr :workers, :list, required: true, doc: "who else can have it, as options"
  attr :ready, :atom, required: true, doc: "whether agents can work here"
  attr :me, :string, required: true
  attr :mine?, :boolean, required: true
  attr :asked?, :boolean, required: true
  attr :could?, :boolean, required: true
  attr :take_back?, :boolean, required: true

  defp details(assigns) do
    last = List.last(assigns.issue.results)
    redo = if assigns.stage.type == :work && last && !last.passed && !last.skipped, do: last
    issue = assigns.issue
    agent = working_agent(assigns)

    run =
      agent && newest_run(issue, &(&1.member_id == agent.id and &1.claim_id == issue.claim.id))

    task =
      newest_run(issue, &(&1.kind == issue.waiting and &1.turn == issue.turn))

    running? = run != nil and run.state == :running and assigns.ready != :no_runner
    assigns = assign(assigns, redo: redo, agent: agent, run: run, running?: running?, task: task)

    ~H"""
    <.track issue={@issue} workflow={@workflow} kinds={@kinds} />
    <.question :for={{q, people} <- @asking} question={q} people={people} me={@me} form={@answer} />
    <.link :if={@agent} id="agent-now" class="nowbox" navigate={~p"/running/#{@agent.id}"}>
      <b :if={@running?}>
        {if @issue.waiting,
          do: gettext("%{name} is checking it", name: @agent.name),
          else: gettext("%{name} is working on it", name: @agent.name)}<span class="pulse"></span>
      </b>
      <span :if={@running?} class="d">{gettext("See what it does")}</span>
      <b :if={!@running?}>
        {if @issue.waiting,
          do: gettext("%{name} isn't checking it right now", name: @agent.name),
          else: gettext("%{name} isn't working on it right now", name: @agent.name)}
      </b>
      <span :if={!@running?} class="d">{idle(@agent, @ready, @run)}</span>
    </.link>
    <.by_itself :if={@issue.waiting in [:tests, :merge]} issue={@issue} ready={@ready} task={@task} />
    <p :if={@issue.text != ""} class="said">{@issue.text}</p>
    <p :if={@issue.text == ""} class="m">{gettext("No description.")}</p>

    <div :if={@redo} id="sent-back" class="box">
      <b>{sent_back_by(@redo)}</b>
      <.problems list={@redo.problems} />
    </div>

    <dl>
      <div>
        <dt>{gettext("Who does the work")}</dt>
        <dd id="holder"><.maybe_who member={holder(@issue)} /></dd>
      </div>
      <div :if={@issue.waiting in [:review, :stuck]}>
        <dt>
          {if @issue.waiting == :stuck, do: gettext("Who decides"), else: gettext("Who reviews it")}
        </dt>
        <dd id="reviewer"><.maybe_who member={@issue.reviewer} /></dd>
      </div>
      <div :if={@issue.claim && @issue.claim.until}>
        <dt>{gettext("Theirs until")}</dt>
        <dd>
          <.time
            id={"until-#{@issue.claim.id}-#{DateTime.to_unix(@issue.claim.until)}"}
            at={@issue.claim.until}
          />
        </dd>
      </div>
      <div>
        <dt>{gettext("Kind")}</dt>
        <dd>
          <.pick
            :if={:work in @space.may && !@issue.finished_at}
            id="kind"
            event="kind"
            name="kind"
            saved={@issue.kind}
            options={kind_options()}
            label={gettext("Kind")}
          />
          <span :if={:work not in @space.may || @issue.finished_at}>{kind(@issue.kind)}</span>
          <span :if={"touch" in @kinds} id="touches" class="chip warn">{gettext("Touches logins")}</span>
        </dd>
      </div>
      <div>
        <dt>{gettext("Added by")}</dt>
        <dd><.who member={@issue.by} /></dd>
      </div>
      <div :if={@issue.chat_id}>
        <dt>{gettext("Came from")}</dt>
        <dd>
          <.link
            class="link"
            navigate={~p"/spaces/#{@space.id}/chats/#{@issue.chat_id}?at=#{@issue.message_number}"}
          >{gettext("A message")}</.link>
        </dd>
      </div>
    </dl>

    <div :if={@stage.type in [:work, :check] && @stage.text != "" && (@mine? || @asked?)} class="box">
      <b>{@stage.name}</b>
      <p>{@stage.text}</p>
    </div>

    <div :if={@stage.type == :wait && :work in @space.may} class="acts">
      <.button id="claim" class="btn small primary" phx-click="claim">{gettext("Take it")}</.button>
      <.pick
        :if={@workers != []}
        id="give"
        event="give"
        name="member"
        saved=""
        options={[{gettext("Give it to…"), ""} | @workers]}
        label={gettext("Give it to someone")}
      />
    </div>
    <div :if={@stage.type == :work && @mine? && !@issue.waiting} class="acts">
      <.button id="hand-in" class="btn small primary" phx-click="hand-in" phx-value-turn={@issue.turn}>{gettext(
        "Hand it in"
      )}</.button>
      <.button id="renew" class="btn small" phx-click="renew">{gettext("I'm still on it")}</.button>
      <.button id="release" class="btn small" phx-click="release">{gettext("Give it back")}</.button>
    </div>
    <div
      :if={
        (@stage.type == :work && @take_back? && !@mine? && @issue.waiting != :stuck) ||
          (@issue.waiting == :merge && (@take_back? || @mine?))
      }
      class="acts"
    >
      <.button id="release" class="btn small" phx-click="release">{gettext("Make it Ready again")}</.button>
    </div>

    <.deciding
      :if={@asked?}
      issue={@issue}
      workflow={@workflow}
      kinds={@kinds}
      back={@back}
      sending_back?={@sending_back?}
      others={@others}
    />
    <div :if={@issue.waiting in [:review, :stuck] && !@asked?} id="waiting" class="box">
      <span :if={@issue.reviewer}>{gettext("Waiting for %{name}.", name: @issue.reviewer.name)}</span>
      <span :if={!@issue.reviewer}>{gettext(
        "Nobody here can check it yet. It's for the next person who comes in."
      )}</span>
      <.button
        :if={@could?}
        id="check-myself"
        class="btn small"
        phx-click="ask"
        phx-value-member={@me}
      >{gettext("Check it myself")}</.button>
      <.ask_other :if={@could?} others={@others} />
      <span :if={@mine?}>{gettext("You can't check your own work.")}</span>
      <.button
        :if={@mine? && !@issue.reviewer}
        id="release"
        class="btn small"
        phx-click="release"
      >{gettext("Give it back")}</.button>
    </div>
    <.skipping
      :if={@issue.waiting && @skipping != :no}
      issue={@issue}
      workflow={@workflow}
      kinds={@kinds}
      allowed?={@skipping == :yes}
      open?={@skipping?}
      form={@skip}
    />

    <.answered questions={@issue.questions} />
    <.rounds results={@issue.results} />
    <.what_changed changes={@issue.changes} />
    """
  end

  defp newest_run(%{runs: runs}, fits?), do: runs |> Enum.reverse() |> Enum.find(fits?)

  defp sent_back_by(%{how: :tests}), do: gettext("Sent back, because the tests failed")

  defp sent_back_by(%{how: :merge}),
    do: gettext("Sent back, because it doesn't fit into the project any more")

  defp sent_back_by(%{member: member}), do: gettext("Sent back by %{name}", name: member.name)

  attr :issue, :map, required: true
  attr :ready, :atom, required: true
  attr :task, :any, required: true, doc: "the run that does it, or the last one that tried"

  # Nobody has to do anything then.
  defp by_itself(assigns) do
    ~H"""
    <div id="by-itself" class="nowbox">
      <b>
        {if @issue.waiting == :tests,
          do: gettext("The tests run, before anyone checks it"),
          else: gettext("Nobody has to check it any more. It goes into the project")}
        <span :if={@task && @task.state == :running && @ready == :ready} class="pulse"></span>
      </b>
      <span :if={held_up(@ready, @task)} class="d">{held_up(@ready, @task)}</span>
    </div>
    """
  end

  # The agent whose turn it is. Not while it waits for an answer.
  defp working_agent(%{asking: [_ | _]}), do: nil

  defp working_agent(%{issue: %{waiting: :review, reviewer: %{kind: :agent} = agent}}), do: agent
  defp working_agent(%{issue: %{waiting: waiting}}) when waiting != nil, do: nil

  defp working_agent(%{
         stage: %{type: :work},
         issue: %{claim: %{member: %{kind: :agent} = agent}}
       }),
       do: agent

  defp working_agent(_), do: nil

  attr :issue, :map, required: true
  attr :workflow, :map, required: true
  attr :kinds, :list, required: true
  attr :allowed?, :boolean, required: true
  attr :open?, :boolean, required: true
  attr :form, :map, required: true

  # Not between the answers to a review, because it isn't one.
  defp skipping(assigns) do
    stage = Workflow.stage(assigns.workflow, assigns.issue.stage)
    {next, _} = Workflow.onward(assigns.workflow, stage, assigns.kinds, :pass)
    assigns = assign(assigns, :next, next)

    ~H"""
    <p :if={!@allowed?} id="skip-required" class="m">
      {gettext(
        "The owner requires a person's check for this kind of work, so you can't skip it. The owner can allow you to, under People."
      )}
    </p>
    <div :if={@allowed? && !@open?} class="acts">
      <.button id="skipping" class="btn small" phx-click="skipping" phx-value-on="true">
        {if @next.type == :done,
          do: gettext("Finish without review…"),
          else: gettext("Skip this review…")}
      </.button>
    </div>
    <.form
      :if={@allowed? && @open?}
      for={@form}
      id="skip-form"
      class="box risk stack"
      phx-change="typing"
      phx-submit="skip"
    >
      <b>{if @next.type == :done,
        do: gettext("Finish %{ref} without this review?", ref: @issue.ref),
        else:
          gettext("Send %{ref} on to %{stage} without this review?",
            ref: @issue.ref,
            stage: @next.name
          )}</b>
      <p>
        {gettext(
          "Everyone here can see that you skipped it, and why. It doesn't count as an approval."
        )}
      </p>
      <input type="hidden" name="skip[turn]" value={@issue.turn} />
      <.input
        field={@form[:reason]}
        label={gettext("Why?")}
        autocomplete="off"
        maxlength="1000"
        required
        phx-mounted={JS.focus()}
      />
      <div class="acts">
        <button id="skip" class="btn small danger">
          {if @next.type == :done,
            do: gettext("Finish without review"),
            else: gettext("Skip this review")}
        </button>
        <.button type="button" class="btn small" phx-click="skipping" phx-value-on="false">{gettext(
          "Cancel"
        )}</.button>
      </div>
    </.form>
    """
  end

  attr :issue, :map, required: true
  attr :workflow, :map, required: true
  attr :kinds, :list, required: true
  attr :back, :map, required: true
  attr :sending_back?, :boolean, required: true
  attr :others, :list, required: true

  defp deciding(%{issue: %{waiting: :stuck}} = assigns) do
    ~H"""
    <section id="deciding">
      <h4>{gettext("It failed too often. What now?")}</h4>
      <button
        :for={{answer, title, text} <- answers()}
        id={"decide-#{answer}"}
        type="button"
        class="opt"
        phx-click="decide"
        phx-value-answer={answer}
        phx-value-turn={@issue.turn}
      >
        <b>{title}</b><span class="d">{text}</span>
      </button>
      <.ask_other others={@others} />
    </section>
    """
  end

  defp deciding(assigns) do
    stage = Workflow.stage(assigns.workflow, assigns.issue.stage)
    {next, _} = Workflow.onward(assigns.workflow, stage, assigns.kinds, :pass)
    files? = Enum.any?(assigns.issue.changes, &(&1.version == assigns.issue.version))
    assigns = assign(assigns, next: next, files?: files?)

    ~H"""
    <section id="deciding">
      <h4>{gettext("Your check of version %{n}", n: @issue.version)}</h4>
      <.form
        :if={@sending_back?}
        for={@back}
        id="back-form"
        class="stack"
        phx-change="typing"
        phx-submit="send-back"
      >
        <input type="hidden" name="back[turn]" value={@issue.turn} />
        <.input
          field={@back[:problems]}
          type="textarea"
          rows="4"
          label={gettext("What has to change? One thing per line")}
          required
          phx-mounted={JS.focus()}
        />
        <div class="acts">
          <.button id="send-back" variant="primary">{gettext("Send it back")}</.button>
          <.button type="button" phx-click="sending-back" phx-value-on="false">{gettext("Cancel")}</.button>
        </div>
      </.form>
      <div :if={!@sending_back?}>
        <button
          id="approve"
          type="button"
          class="opt"
          phx-click="approve"
          phx-value-turn={@issue.turn}
        >
          <b>{gettext("Approve it")}</b>
          <span class="d">
            {if @next.type == :done,
              do:
                if(@files?,
                  do: gettext("Then it goes into the project, and is done"),
                  else: gettext("Then it's done")
                ),
              else: gettext("It goes on to %{stage}", stage: @next.name)}
          </span>
        </button>
        <button
          id="sending-back"
          type="button"
          class="opt"
          phx-click="sending-back"
          phx-value-on="true"
        >
          <b>{gettext("Send it back")}</b>
          <span class="d">{gettext("Say what has to change")}</span>
        </button>
        <p class="m">{gettext("It waits for you. Silence never approves it.")}</p>
        <.ask_other others={@others} />
      </div>
    </section>
    """
  end

  attr :others, :list, required: true

  defp ask_other(assigns) do
    ~H"""
    <.pick
      :if={@others != []}
      id="ask"
      event="ask"
      name="member"
      saved=""
      options={[{gettext("Someone else knows better…"), ""} | Enum.map(@others, &{&1.name, &1.id})]}
      label={gettext("Pass it on")}
    />
    """
  end

  defp answers do
    [
      {"once_more", gettext("Let it be tried once more"), gettext("With the latest list")},
      {"someone_else", gettext("Give it to someone else"),
       gettext("It goes back to Ready, with its notes")}
    ]
  end

  attr :streams, :map, required: true
  attr :earlier?, :boolean, required: true

  defp history(assigns) do
    ~H"""
    <div class="histhead">
      <h4>{gettext("History")}</h4>
    </div>
    <div id="history" phx-update="stream">
      <.happened :for={{id, event} <- @streams.history} id={id} event={event} />
    </div>
    <div :if={@earlier?} class="acts">
      <.button id="earlier" class="btn small" phx-click="earlier">{gettext("Show earlier")}</.button>
    </div>
    """
  end

  attr :form, :map, required: true
  attr :sent, :integer, required: true
  attr :again?, :boolean, required: true, doc: "whether someone just sent one, and may go on"

  defp writing(assigns) do
    ~H"""
    <.form for={@form} id="write" class="compose" phx-change="typing" phx-submit="write">
      <input
        id={"write-text-#{@sent}"}
        phx-mounted={@again? && JS.focus()}
        name="message[text]"
        value={@form[:text].value}
        class="entry"
        autocomplete="off"
        maxlength="10000"
        aria-label={gettext("Message about this issue")}
        placeholder={gettext("Message about this issue")}
      />
      <.button variant="primary">{gettext("Send")}</.button>
    </.form>
    """
  end
end
