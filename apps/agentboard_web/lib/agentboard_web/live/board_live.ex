defmodule AgentboardWeb.BoardLive do
  @moduledoc """
  The board of a space, and an issue in a panel beside it or on a page of its own.

  Nobody drags a card. Someone says how their work went, and the workflow moves it.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.{Happened, IssueParts, PlanningParts, RunParts, SpaceParts}
  import AgentboardWeb.QuestionParts, only: [answered_questions: 1, ask_form: 1, question: 1]
  import AgentboardWeb.MeetingParts, only: [meeting_now: 1, meeting_results: 1]
  import AgentboardWeb.KnowledgeParts, only: [knowledge: 1]
  import AgentboardWeb.PeopleParts, only: [why_not: 2]
  import AgentboardWeb.PlanParts, only: [plan: 1]

  alias Agentboard.{
    Artifacts,
    Knowledge,
    Chats,
    Epics,
    Events,
    Issues,
    Plans,
    Questions,
    Runs,
    Spaces,
    Workflow
  }

  alias Agentboard.Issues.Plan
  alias AgentboardWeb.{ArtifactParts, PlanParts, QuestionParts}

  # What someone types about an issue that is open, each as an assign.
  @forms [:message, :edit, :drop, :again, :back, :ask, :answer, :skip]

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket) do
      Events.subscribe(socket.assigns.current_scope, id)
      Runs.follow(socket.assigns.current_scope)
    end

    {:ok,
     socket
     |> assign(id: id, number: nil, at: nil, open: nil, mine?: false, sent: 0, again?: false)
     |> assign(within: nil, epic: nil, query: "")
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
            editing?: false,
            dropping?: false,
            planning?: false,
            askable: nil,
            last: 0,
            first: 0,
            sent: socket.assigns.sent + 1,
            again?: false
          ),
        else: socket

    {:noreply,
     socket
     |> assign(at: at, number: number, mine?: params["show"] == "mine")
     |> filter(params["epic"])
     |> assign(preset: Map.take(params, ["parent", "epic"]))
     |> blank(@forms)
     |> open(params["number"])}
  end

  # What the board shows: everything, `"none"` for what is in no epic, or one epic.
  defp filter(%{redirected: redirected} = socket, _) when redirected != nil, do: socket

  defp filter(%{assigns: assigns} = socket, id) do
    epic = Enum.find(assigns.epics, &(&1.id == id))
    show = if epic, do: epic.id, else: if(id == "none", do: "none")

    query =
      cond do
        assigns.mine? -> "?show=mine"
        show -> "?epic=#{show}"
        true -> ""
      end

    assign(socket, within: show, epic: epic, query: query)
  end

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, members} <- Spaces.members(scope, id),
         {:ok, workers} <- Issues.workers(scope, id),
         {:ok, ready} <- Runs.readiness(scope, id),
         {:ok, doing} <- Runs.doing(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, planners} <- Plans.roles(scope, id),
         {:ok, crews} <- Spaces.agent_roles(scope, id),
         {:ok, for_agents} <- Issues.for_agents(scope, id),
         {:ok, epics} <- Epics.list(scope, id),
         {:ok, board} <- Issues.board(scope, id) do
      assign(socket,
        space: space,
        members: members,
        workers: workers,
        ready: ready,
        doing: doing,
        chats: chats,
        planners: planners,
        crews: crews,
        for_agents: for_agents,
        epics: epics,
        board: board,
        names: names(members),
        stages: Map.new(board.workflow.stages, &{&1.id, &1.name})
      )
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  # Members by their id.
  defp names(members), do: Map.new(members, &{&1.id, &1.name})

  defp open(%{redirected: redirected} = socket, _) when redirected != nil, do: socket

  defp open(%{assigns: %{live_action: :new} = assigns} = socket, _) do
    if :work in assigns.space.may do
      # A part serves the goal of the whole, and is the same kind of work.
      number = number(assigns.preset["parent"])
      whole = number && Enum.find(assigns.board.issues, &(&1.number == number && !&1.finished_at))

      preset = %{
        "kind" => if(whole, do: whole.kind, else: "feature"),
        "priority" => if(whole, do: whole.priority, else: "normal"),
        "epic" => if(whole, do: whole.epic_id, else: assigns.within)
      }

      assign(socket,
        page_title: "#{gettext("New issue")} · #{assigns.space.name}",
        open: nil,
        whole: whole,
        form: to_form(preset, as: :issue)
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
        |> assign(asking: QuestionParts.with_able(assigns.current_scope, open.issue.questions))
        |> assign(came_with(assigns.current_scope, open.issue))
        |> load_history()

      {:error, _} ->
        socket
        |> put_flash(:error, gettext("That issue doesn't exist."))
        |> push_navigate(to: ~p"/spaces/#{assigns.id}/board")
    end
  end

  # What others learned that fits, what was learned here, and the pages made for it.
  defp came_with(scope, issue) do
    with {:ok, knowledge} <- Knowledge.about_issue(scope, issue.id),
         {:ok, artifacts} <- Artifacts.of_issue(scope, issue.id) do
      %{knowledge: knowledge, artifacts: artifacts}
    else
      {:error, _} -> %{knowledge: %{fits: [], learned: []}, artifacts: []}
    end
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
        |> assign(earlier?: length(events) >= Events.page())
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
    attrs =
      Map.merge(params, %{
        "checklist" => lines(params["checklist"]),
        "parent" => assigns.whole && assigns.whole.id
      })

    case Issues.create(assigns.current_scope, assigns.id, attrs) do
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

  def handle_event("show-epic", %{"epic" => epic}, socket) do
    query = if epic == "", do: "", else: "?" <> URI.encode_query(epic: epic)
    {:noreply, push_patch(socket, to: ~p"/spaces/#{socket.assigns.id}/board" <> query)}
  end

  # What someone types is kept here, so that news from others doesn't replace it.
  def handle_event("claim", _, socket) do
    act(socket, &Issues.claim(&1, &2.id), &gettext("You have %{ref} now", ref: &1.ref))
  end

  def handle_event("give", %{"member" => ""}, socket), do: {:noreply, socket}

  def handle_event("let-agents", _, socket) do
    act(socket, &Issues.let_agents(&1, &2.id), fn issue ->
      gettext("Agents can take %{ref} again", ref: issue.ref)
    end)
  end

  def handle_event("give", %{"member" => member_id}, socket) do
    act(socket, &Issues.give(&1, &2.id, member_id), fn issue ->
      name = socket.assigns.names[member_id]

      if issue.for_id,
        do:
          gettext("%{name} gets %{ref} once it doesn't wait any more", name: name, ref: issue.ref),
        else: gettext("%{name} has %{ref} now", name: name, ref: issue.ref)
    end)
  end

  ## Planning

  def handle_event("editing", %{"on" => "true"}, %{assigns: %{open: %{issue: issue}}} = socket) do
    words = %{
      "title" => issue.title,
      "text" => issue.text,
      "checklist" => Enum.map_join(issue.checklist, "\n", & &1["text"])
    }

    {:noreply,
     assign(socket, editing?: true, edits: issue.edits, edit: to_form(words, as: :edit))}
  end

  def handle_event("editing", _, socket), do: {:noreply, assign(socket, :editing?, false)}

  def handle_event("edit", %{"edit" => params}, %{assigns: assigns} = socket) do
    issue = assigns.open.issue
    attrs = %{params | "checklist" => lines(params["checklist"])}

    case Issues.edit(assigns.current_scope, issue.id, assigns.edits, attrs) do
      {:ok, new} ->
        # An agent that works on it has nothing to do with words that are gone.
        agent = working_agent(%{asking: assigns.asking, stage: assigns.open.stage, issue: issue})

        message =
          if agent && new.edits != issue.edits,
            do: gettext("Saved. %{name} starts again with the new words.", name: agent.name),
            else: gettext("Saved")

        {:noreply, socket |> assign(:editing?, false) |> put_flash(:info, message) |> again()}

      {:error, %Ecto.Changeset{} = changeset} ->
        form = to_form(changeset, as: :edit, action: :save)
        {:noreply, assign(socket, :edit, %{form | params: params})}

      {:error, :changed} ->
        socket = again(socket)

        message =
          gettext(
            "Someone else changed it in the meantime. The history says what. Saving now replaces that."
          )

        # What was typed stays, and whoever saves it now has been told.
        {:noreply,
         socket
         |> assign(edits: socket.assigns.open.issue.edits, edit: to_form(params, as: :edit))
         |> put_flash(:error, message)}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, problem(reason)) |> again()}
    end
  end

  def handle_event("priority", %{"priority" => priority}, socket),
    do:
      act(socket, &Issues.edit(&1, &2.id, &2.edits, %{priority: priority}), fn _ ->
        gettext("Saved")
      end)

  def handle_event("epic", %{"epic" => epic}, socket),
    do:
      act(socket, &Issues.edit(&1, &2.id, &2.edits, %{epic: epic}), fn _ -> gettext("Saved") end)

  def handle_event("tick", %{"item" => item, "on" => on}, socket) do
    act(socket, &Issues.tick(&1, &2.id, item, on == "true"), fn issue ->
      if issue.finished_at, do: gettext("%{ref} is done", ref: issue.ref), else: gettext("Saved")
    end)
  end

  def handle_event("after", %{"other" => ""}, socket), do: {:noreply, socket}

  def handle_event("after", %{"other" => other}, socket) do
    act(
      socket,
      &Issues.wait_for(&1, &2.id, other, true),
      &gettext("Agents leave %{ref} alone until that is done", ref: &1.ref)
    )
  end

  def handle_event("not-after", %{"other" => other}, socket),
    do: act(socket, &Issues.wait_for(&1, &2.id, other, false), fn _ -> gettext("Saved") end)

  def handle_event("dropping", %{"on" => on}, socket),
    do: {:noreply, assign(socket, :dropping?, on == "true")}

  def handle_event("drop", %{"drop" => %{"reason" => reason}}, socket) do
    act(
      socket,
      &Issues.drop(&1, &2.id, reason),
      &gettext("Nobody does %{ref} now. It's in Done, with your reason.", ref: &1.ref)
    )
  end

  def handle_event("ask-for-plan", %{"member" => ""}, socket), do: {:noreply, socket}

  def handle_event("ask-for-plan", %{"member" => role}, socket) do
    act(socket, &Plans.ask(&1, &2.id, role), fn _ ->
      gettext(
        "An agent with the role %{role} makes a plan. Nothing starts before someone approves it.",
        role: role
      )
    end)
  end

  def handle_event("plan-again", %{"on" => on}, socket),
    do: {:noreply, assign(socket, :planning?, on == "true")}

  def handle_event(event, params, %{assigns: assigns} = socket)
      when event in ~w(plan plan-member plan-again) do
    case PlanParts.decide(assigns.current_scope, params, assigns.names) do
      {:ok, text} ->
        {:noreply, socket |> assign(:planning?, false) |> put_flash(:info, text) |> again()}

      {:error, reason} ->
        {:noreply, socket |> refused(problem(reason)) |> again()}
    end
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
    act(socket, &Issues.release(&1, &2.id), fn issue ->
      case socket.assigns.open.back_to do
        nil -> gettext("%{ref} is Ready again", ref: issue.ref)
        agent -> gettext("%{name} has %{ref} now", name: agent.name, ref: issue.ref)
      end
    end)
  end

  def handle_event(event, %{"turn" => turn}, socket) when event in ~w(hand-in approve) do
    act(socket, &Issues.result(&1, &2.id, number(turn), :passed), &moved(&1, socket))
  end

  def handle_event("sending-back", %{"on" => on}, socket),
    do: {:noreply, assign(socket, :sending_back?, on == "true")}

  def handle_event("send-back", %{"back" => %{"problems" => text, "turn" => turn}}, socket) do
    result = {:failed, lines(text)}
    act(socket, &Issues.result(&1, &2.id, number(turn), result), &moved(&1, socket))
  end

  def handle_event("skipping", %{"on" => on}, socket),
    do: {:noreply, assign(socket, :skipping?, on == "true")}

  def handle_event("skip", %{"skip" => %{"reason" => reason, "turn" => turn}}, socket) do
    act(socket, &Issues.skip_review(&1, &2.id, number(turn), reason), &moved(&1, socket))
  end

  def handle_event(event, params, %{assigns: %{names: names, current_scope: scope}} = socket)
      when event in ~w(answer pass-question) do
    case QuestionParts.act(scope, event, params) do
      :nothing -> {:noreply, socket}
      done -> act(socket, fn _, _ -> done end, &QuestionParts.done(&1, names, scope.member.id))
    end
  end

  # Who can be asked is only read when someone wants to.
  def handle_event("asking-someone", params, %{assigns: assigns} = socket) do
    able = if params["on"] == "true", do: QuestionParts.able(assigns.current_scope, assigns.id)
    {:noreply, assign(socket, askable: able, ask: to_form(%{}, as: :ask))}
  end

  def handle_event("ask-someone", %{"ask" => %{"member" => id, "text" => text}}, socket) do
    act(
      socket,
      &Questions.ask(&1, {:issue, &2.id}, id, text),
      fn _ -> gettext("%{name} was asked", name: socket.assigns.names[id]) end
    )
  end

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
         |> assign(first: first, earlier?: length(events) >= Events.page())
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

  defp blank(socket, forms),
    do: Enum.reduce(forms, socket, &assign(&2, &1, to_form(%{}, as: &1)))

  defp gave(%{assigns: assigns}, member_id) do
    if member_id == assigns.current_scope.member.id,
      do: gettext("It's for you now"),
      else: gettext("%{name} was asked", name: assigns.names[member_id])
  end

  defp act(%{assigns: assigns} = socket, change, message) do
    case change.(assigns.current_scope, assigns.open.issue) do
      {:ok, issue} ->
        {:noreply,
         socket
         |> assign(sending_back?: false, skipping?: false, dropping?: false, askable: nil)
         |> blank([:back, :skip, :answer])
         |> put_flash(:info, message.(issue))
         |> again()}

      {:error, reason} ->
        {:noreply, socket |> refused(problem(reason)) |> again()}
    end
  end

  defp again(socket) do
    socket = load(socket)
    if socket.redirected || !socket.assigns.open, do: socket, else: open(socket, :again)
  end

  defp failed(socket), do: socket |> refused() |> again()

  defp problem({:taken, name}), do: gettext("%{name} has it already.", name: name)
  defp problem(:finished), do: gettext("It's done already.")
  defp problem(:moved), do: gettext("It changed in the meantime, so have another look.")
  defp problem(:no_problems), do: gettext("Say what has to change first.")

  defp problem(:own_work),
    do: gettext("Whoever worked on it doesn't check it.")

  defp problem(:no_reason), do: gettext("Say why first.")

  defp problem(:circle),
    do: gettext("That one waits for this issue already, so both would wait for ever.")

  defp problem(:changed), do: gettext("It changed in the meantime, so have another look.")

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

  # A line in the log of an agent, maybe from elsewhere. There are many, so only what agents do
  # is read again.
  @impl true
  def handle_info({:agentboard, {:step, id}}, %{assigns: assigns} = socket) do
    with true <- is_map_key(assigns.names, id),
         {:ok, doing} <- Runs.doing(assigns.current_scope, assigns.id) do
      {:noreply, assign(socket, :doing, doing)}
    else
      false -> {:noreply, socket}
      {:error, _} -> {:noreply, leave_hidden(socket)}
    end
  end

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
          <h2 :if={!@editing?}>{@open.issue.title}</h2>
          <.details {detail_attrs(assigns)} />
          <%!-- Not in there, because this can be large and would be sent again each time. --%>
          <.what_changed changes={@open.issue.changes} />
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
      title={
        if @whole, do: gettext("New part of %{ref}", ref: @whole.ref), else: gettext("New issue")
      }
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
            field={@form[:priority]}
            type="select"
            label={gettext("How urgent is it?")}
            options={priority_options()}
          />
          <span class="d">{gettext("Agents take the most urgent one first")}</span>
        </div>
        <.input
          :if={open_epics(@epics) != []}
          field={@form[:epic]}
          type="select"
          label={gettext("Epic")}
          options={[{gettext("None"), ""} | open_epics(@epics)]}
        />
        <.checklist_input form={@form} />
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
          <span :if={@ready != :ready && @crews != []} class="d">
            {not_ready(@ready)}
          </span>
        </div>
        <div class="acts">
          <.button id="add-issue" variant="primary">{gettext("Add issue")}</.button>
          <.button patch={~p"/spaces/#{@space.id}/board" <> @query}>{gettext("Cancel")}</.button>
        </div>
      </.form>
    </Layouts.app>
    """
  end

  def render(assigns) do
    shown = Enum.filter(assigns.board.issues, &shown?(&1, assigns))

    me = assigns.current_scope.member.id
    %{plans: plans, asking: asking} = assigns.board
    needs = Map.new(shown, &{&1.id, need(&1, plans[&1.id], Map.get(asking, &1.id, []), me)})

    assigns =
      assign(assigns,
        columns: Enum.group_by(shown, & &1.stage),
        needs: needs,
        waiting: Enum.count(needs, fn {_, need} -> need end),
        some?: assigns.mine? or assigns.within != nil,
        refs: Map.new(assigns.board.issues, &{&1.id, &1.ref}),
        loose?: Enum.any?(assigns.board.issues, &(&1.epic_id == nil and &1.finished_at == nil))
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
          id="new-epic"
          navigate={~p"/spaces/#{@space.id}/epics/new"}
        >{gettext("New epic")}</.button>
        <.button
          :if={:work in @space.may}
          id="new-issue"
          variant="primary"
          patch={~p"/spaces/#{@space.id}/board/new" <> @query}
        >{gettext("New issue")}</.button>
        <.button :if={!@space.mine} id="join-space" variant="primary" phx-click="join">{gettext(
          "Join"
        )}</.button>
      </:actions>

      <nav class="pills" aria-label={gettext("Show")}>
        <.link class="pill" patch={~p"/spaces/#{@space.id}/board"} aria-current={!@some? && "true"}>{gettext(
          "Everything"
        )}</.link>
        <.link
          id="only-mine"
          class="pill"
          patch={~p"/spaces/#{@space.id}/board?show=mine"}
          aria-current={@mine? && "true"}
        >{gettext("Mine")}</.link>
        <.pick
          :if={@epics != [] || @within}
          id="one-epic"
          event="show-epic"
          name="epic"
          saved={@within}
          class={["pill", @within && "on"]}
          options={show_options(@epics, @within, @loose?)}
          label={gettext("Show one epic")}
        />
      </nav>
      <div :if={@epic} id="epic" class="strip">
        <span>
          <b>{@epic.name}</b>
          <span class="d">{@epic.goal}</span>
          <span class="d">{gettext("Led by %{name}", name: @epic.lead.name)}</span>
        </span>
        <span class="prog">
          <span class="m">
            {if @epic.finished_at,
              do: gettext("Finished"),
              else: gettext("%{done} of %{all} done", done: @epic.done, all: @epic.all)}
          </span>
          <span class="bar"><i style={"width:#{percent(@epic)}%"}></i></span>
        </span>
        <.button
          :if={:work in @space.may}
          id="change-epic"
          class="btn small"
          navigate={~p"/spaces/#{@space.id}/epics/#{@epic.id}"}
        >{gettext("Change")}</.button>
      </div>
      <div
        id="columns"
        class="cols"
        style={"--n:#{length(@board.workflow.stages)}"}
        data-open={@number}
        phx-hook=".InView"
      >
        <section :for={s <- @board.workflow.stages} id={"stage-#{s.id}"}>
          <h4>
            <span>{s.name}</span><span class="m">{if @some?,
              do: length(Map.get(@columns, s.id, [])),
              else: Map.get(@board.counts, s.id, 0)}</span>
          </h4>
          <div class="lane">
            <.card
              :for={i <- in_order(Map.get(@columns, s.id, []), s, @needs)}
              issue={i}
              me={@current_scope.member.id}
              type={s.type}
              need={@needs[i.id]}
              running?={@ready != :no_runner and is_map_key(@doing, i.id)}
              step={@doing[i.id]}
              sent_back={i.id in @board.sent_back}
              skipped={i.id in @board.skipped}
              meeting={i.id in @board.meeting}
              waits={Map.get(@board.waits, i.id, [])}
              for_agents={@for_agents[i.id]}
              parts={@board.parts[i.id]}
              plan={@board.plans[i.id]}
              part_of={@refs[i.parent_id]}
              open={i.number == @number}
              to={~p"/spaces/#{@space.id}/board/#{i.number}" <> @query}
            />
            <p
              :if={!@some? && Map.get(@board.counts, s.id, 0) > length(Map.get(@columns, s.id, []))}
              class="d"
            >
              {gettext("Only the newest are shown")}
            </p>
            <p :if={Map.get(@columns, s.id, []) == []} class="none1">{gettext("Nothing here")}</p>
          </div>
        </section>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".InView">
        // The panel takes room from the board, so the card that was opened comes back into view.
        // Only then, or the board would move away from where someone reads.
        export default {
          mounted() {
            this.show()
          },
          updated() {
            if (this.el.dataset.open !== this.shown) this.show()
          },
          show() {
            this.shown = this.el.dataset.open
            this.el.querySelector(".card[aria-current]")?.scrollIntoView({block: "nearest", inline: "nearest"})
          }
        }
      </script>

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
          <h3 :if={!@editing?}>{@open.issue.title}</h3>
          <.details {detail_attrs(assigns)} />
          <.what_changed changes={@open.issue.changes} />
          <.history streams={@streams} earlier?={@earlier?} />
        </div>
        <.writing :if={:work in @space.may} form={@message} sent={@sent} again?={@again?} />
      </:panel>
    </Layouts.app>
    """
  end

  defp shown?(issue, %{mine?: true} = assigns), do: mine?(issue, assigns)
  defp shown?(_, %{within: nil}), do: true
  defp shown?(issue, %{within: "none"}), do: issue.epic_id == nil
  defp shown?(issue, %{within: id}), do: issue.epic_id == id

  # What waits for whoever looks comes first. Not in Ready, which shows the order in which
  # agents take the work.
  defp in_order(issues, %{type: :wait}, _), do: issues

  defp in_order(issues, _, needs),
    do: Enum.sort_by(issues, &(not match?(%{mine?: true}, needs[&1.id])))

  # Only open epics, and the one that is shown.
  defp show_options(epics, within, loose?) do
    [{gettext("One epic…"), ""}] ++
      for(
        e <- epics,
        !e.finished_at || e.id == within,
        do: {"#{e.name}, #{e.done}/#{e.all}", e.id}
      ) ++ if(within == "none" || loose?, do: [{gettext("No epic"), "none"}], else: [])
  end

  defp percent(%{all: 0}), do: 0
  defp percent(epic), do: div(100 * epic.done, epic.all)

  defp open_epics(epics), do: for(%{finished_at: nil} = e <- epics, do: {e.name, e.id})

  defp mine?(issue, assigns) do
    me = assigns.current_scope.member.id
    match?(%{member_id: ^me}, issue.claim) or issue.reviewer_id == me
  end

  # Everyone else who can work here, people first.
  defp others(workers, scope),
    do: for({key, who} <- workers, key != scope.member.id, do: {QuestionParts.name(who), key})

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
    workers = others(assigns.workers, assigns.current_scope)

    %{
      issue: issue,
      stage: stage,
      kinds: assigns.open.kinds,
      asking: assigns.asking,
      knowledge: assigns.knowledge,
      artifacts: assigns.artifacts,
      answer: assigns.answer,
      askable: assigns.askable,
      ask: assigns.ask,
      workflow: assigns.board.workflow,
      space: assigns.space,
      back: assigns.back,
      sending_back?: assigns.sending_back?,
      skip: assigns.skip,
      skipping: skipping,
      skipping?: assigns.skipping?,
      others:
        any_agent(assigns) ++
          for(
            m <- reviewers ++ assigns.open.agents,
            m.id not in [me, issue.reviewer_id],
            do: {m.name, m.id}
          ),
      crews: assigns.crews,
      for_agents: assigns.for_agents[issue.id],
      workers: workers,
      ready: assigns.ready,
      step: assigns.doing[issue.id],
      me: me,
      mine?: match?(%{member_id: ^me}, issue.claim),
      asked?: for_someone? and issue.reviewer_id == me,
      could?: for_someone? and me in reviewer_ids,
      take_back?: :take_back in assigns.space.may,
      may?: :work in assigns.space.may and issue.finished_at == nil,
      open: assigns.open,
      stages: assigns.stages,
      epics: assigns.epics,
      planners: Enum.map(assigns.planners, &{gettext("Ask %{name}", name: &1.name), &1.name}),
      workers_and_me: [{gettext("Me"), me} | workers],
      after_options: after_options(assigns),
      editing?: assigns.editing?,
      edit: assigns.edit,
      dropping?: assigns.dropping?,
      drop: assigns.drop,
      planning?: assigns.planning?,
      again: assigns.again
    }
  end

  # Whichever agent of the role that checks it here has time.
  defp any_agent(%{open: %{checker: nil}}), do: []
  defp any_agent(%{open: %{checker: role}}), do: QuestionParts.choices([role])

  # What it could come after. Agentboard refuses what would go round in a circle.
  defp after_options(%{open: open, board: board}) do
    known = [open.issue.id | Enum.map(open.first ++ open.parts ++ open.later, & &1.id)]

    for %{finished_at: nil} = i <- board.issues,
        i.id not in known and i.id != open.issue.parent_id,
        do: {"#{i.ref} #{i.title}", i.id}
  end

  attr :issue, :map, required: true
  attr :stage, :map, required: true
  attr :kinds, :list, required: true
  attr :asking, :list, required: true, doc: "each open question, with who could answer it"
  attr :answer, :map, required: true
  attr :askable, :any, required: true, doc: "who can be asked something, while someone does that"
  attr :ask, :map, required: true
  attr :workflow, :map, required: true
  attr :space, :map, required: true
  attr :back, :map, required: true
  attr :sending_back?, :boolean, required: true
  attr :skip, :map, required: true
  attr :skipping, :atom, required: true
  attr :skipping?, :boolean, required: true
  attr :others, :list, required: true
  attr :workers, :list, required: true, doc: "who else can have it, as options"
  attr :knowledge, :map, required: true
  attr :artifacts, :list, required: true
  attr :ready, :atom, required: true, doc: "whether agents can work here"
  attr :step, :any, required: true, doc: "the newest line of what an agent does on it"
  attr :me, :string, required: true
  attr :mine?, :boolean, required: true
  attr :asked?, :boolean, required: true
  attr :could?, :boolean, required: true
  attr :take_back?, :boolean, required: true
  attr :may?, :boolean, required: true, doc: "whether they can change it"
  attr :open, :map, required: true, doc: "what `Agentboard.Issues.get/3` returned"
  attr :stages, :map, required: true, doc: "the name of each stage, by its id"
  attr :epics, :list, required: true
  attr :crews, :list, required: true, doc: "as `Agentboard.Spaces.agent_roles/2` returns them"
  attr :for_agents, :any, required: true, doc: "its role and why nobody starts, or `nil`"
  attr :planners, :list, required: true, doc: "who can make a plan, as options"
  attr :workers_and_me, :list, required: true
  attr :after_options, :list, required: true
  attr :editing?, :boolean, required: true
  attr :edit, :map, required: true
  attr :dropping?, :boolean, required: true
  attr :drop, :map, required: true
  attr :planning?, :boolean, required: true, doc: "whether someone says what the plan needs"
  attr :again, :map, required: true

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

    assigns =
      assign(assigns,
        redo: redo,
        agent: agent,
        run: run,
        running?: running?,
        task: task,
        deciding?: issue.waiting in [:review, :stuck],
        has: if(issue.waiting in [:review, :stuck], do: issue.reviewer, else: holder(issue)),
        waits: waits_why(assigns.open, assigns.stage)
      )

    ~H"""
    <.track issue={@issue} workflow={@workflow} kinds={@kinds} />
    <div :if={@issue.dropped} id="dropped" class="box">
      <b>{gettext("Nobody will do this")}</b>
      <p class="said">{@issue.dropped}</p>
    </div>

    <div
      :if={!@issue.finished_at}
      id="has-it"
      class={["hasit", (@asked? || (@deciding? && !@has)) && "risk"]}
    >
      <.face
        :if={@has || @task || @issue.waiting in [:tests, :merge]}
        member={if @issue.waiting not in [:tests, :merge], do: @has}
      />
      <span :if={!@has && @issue.waiting not in [:tests, :merge]} class="face none" aria-hidden="true">?</span>
      <%= cond do %>
        <% @agent -> %>
          <div id="agent-now">
            <b id="holder">
              {cond do
                @running? && @issue.waiting -> gettext("%{name} is checking it", name: @agent.name)
                @running? -> gettext("%{name} is working on it", name: @agent.name)
                @issue.waiting -> gettext("%{name} isn't checking it right now", name: @agent.name)
                true -> gettext("%{name} isn't working on it right now", name: @agent.name)
              end}
            </b>
            <span :if={@running?} class="pulse"></span>
            <span :if={@running?} class="d live1"><.doing step={@step} /></span>
            <span :if={!@running?} class="d">
              {if @open.parts != [] && @open.waits? && !@issue.waiting,
                do: gettext("It split off sub-issues, and goes on when all of them have ended."),
                else: idle(@agent, @ready, @run, @crews)}
            </span>
          </div>
        <% @issue.waiting in [:tests, :merge] -> %>
          <.by_itself issue={@issue} ready={@ready} task={@task} />
        <% @deciding? -> %>
          <div id={if !@asked?, do: "waiting"}>
            <b id="holder">
              {cond do
                @asked? -> gettext("It waits for you")
                @has -> gettext("Waiting for %{name}", name: @has.name)
                true -> gettext("Nobody here can check it yet")
              end}
            </b>
            <span :if={!@has} class="d">{gettext("It's for the next person who comes in.")}</span>
            <span :if={@mine? && !@asked?} class="d">{gettext("You can't check your own work.")}</span>
          </div>
        <% @has -> %>
          <div>
            <b id="holder">
              {cond do
                @mine? -> gettext("You're working on it")
                @has.kind == :person -> gettext("%{name} is working on it", name: @has.name)
                true -> gettext("%{name} has it", name: @has.name)
              end}
            </b>
            <span :if={@has.kind == :agent} class="d">{gettext("It goes on after an answer.")}</span>
          </div>
        <% true -> %>
          <div>
            <b id="holder">{gettext("Nobody has it yet")}</b>
            <span :if={@issue.for} class="d">
              {gettext("%{name} gets it once it doesn't wait any more.", name: @issue.for.name)}
            </span>
            <span :if={@waits} id="waits" class="d">{@waits}</span>
            <span :if={@for_agents && !@waits} id="for-agents" class="d">
              {starts(@for_agents, @ready)}
            </span>
          </div>
      <% end %>
      <div class="acts">
        <.button :if={@agent} id="see-agent" class="btn small" navigate={~p"/running/#{@agent.id}"}>{gettext(
          "See what it does"
        )}</.button>
        <%= if @stage.type == :wait && :work in @space.may do %>
          <.button id="claim" class="btn small primary" phx-click="claim">{gettext("Take it")}</.button>
          <.button
            :if={@for_agents && !@waits && off?(@for_agents)}
            id="let-agents"
            class="btn small"
            phx-click="let-agents"
          >{gettext("Let agents take it again")}</.button>
          <.pick
            :if={@workers != []}
            id="give"
            event="give"
            name="member"
            saved=""
            options={[{gettext("Give it to…"), ""} | @workers]}
            label={gettext("Give it to someone")}
          />
          <.pick
            :if={@planners != [] && !Plan.pending?(@open.plan)}
            id="ask-for-plan"
            event="ask-for-plan"
            name="member"
            saved=""
            options={[{gettext("Split it with a plan…"), ""} | @planners]}
            label={gettext("Ask an agent for a plan")}
          />
        <% end %>
        <%= if @stage.type == :work && @mine? && !@issue.waiting do %>
          <.button
            id="hand-in"
            class="btn small primary"
            phx-click="hand-in"
            phx-value-turn={@issue.turn}
          >{gettext("Hand it in")}</.button>
          <.button id="renew" class="btn small" phx-click="renew">{gettext("I'm still on it")}</.button>
          <.button id="release" class="btn small" phx-click="release">{gettext("Give it back")}</.button>
        <% end %>
        <.button
          :if={
            (@stage.type == :work && @take_back? && !@mine? && @issue.waiting != :stuck) ||
              (@issue.waiting == :merge && (@take_back? || @mine?))
          }
          id="release"
          class="btn small"
          phx-click="release"
        >{if @open.back_to,
          do: gettext("Give it back to %{name}", name: @open.back_to.name),
          else: gettext("Make it Ready again")}</.button>
        <%= if @deciding? && !@asked? do %>
          <.button
            :if={@could?}
            id="check-myself"
            class="btn small"
            phx-click="ask"
            phx-value-member={@me}
          >{gettext("Check it myself")}</.button>
          <.ask_other :if={@could?} others={@others} />
          <.button
            :if={@mine? && !@issue.reviewer}
            id="release"
            class="btn small"
            phx-click="release"
          >{gettext("Give it back")}</.button>
        <% end %>
      </div>
    </div>

    <div :if={@stage.type in [:work, :check] && @stage.text != "" && (@mine? || @asked?)} class="box">
      <b>{@stage.name}</b>
      <p>{@stage.text}</p>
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
    <div class="more">
      <.button
        :if={@may? && !@askable}
        id="asking-someone"
        class="btn calm"
        phx-click="asking-someone"
        phx-value-on="true"
      >{gettext("Ask someone…")}</.button>
      <.button
        :if={
          @may? && :call_meetings in @space.may && !Enum.any?(@issue.meetings, &(&1.state == :open))
        }
        id="call-meeting"
        class="btn calm"
        navigate={~p"/spaces/#{@space.id}/meetings/new?issue=#{@issue.number}"}
      >{gettext("Call a meeting")}</.button>
      <.button
        :if={@issue.waiting && @skipping == :yes && !@skipping?}
        id="skipping"
        class="btn calm"
        phx-click="skipping"
        phx-value-on="true"
      >{if after_check(assigns).type == :done,
        do: gettext("Finish without review…"),
        else: gettext("Skip this review…")}</.button>
      <.button
        :if={@may? && !@dropping?}
        id="dropping"
        class="btn calm"
        phx-click="dropping"
        phx-value-on="true"
      >{gettext("Won't do it…")}</.button>
    </div>
    <.ask_form :if={@may? && @askable} form={@ask} able={@askable} />
    <.skipping
      :if={@issue.waiting && @skipping != :no}
      issue={@issue}
      next={after_check(assigns)}
      allowed?={@skipping == :yes}
      open?={@skipping?}
      form={@skip}
    />
    <.drop_form :if={@may? && @dropping?} form={@drop} parts?={@open.parts != []} />

    <.meeting_now :for={m <- @issue.meetings} :if={m.state == :open} meeting={m} />
    <.question :for={{q, able} <- @asking} question={q} able={able} me={@me} form={@answer} />
    <.plan
      :if={@open.plan && @open.plan.state == :open}
      plan={@open.plan}
      me={@me}
      may?={@may?}
      workers={@workers_and_me}
      again?={@planning?}
      form={@again}
    />
    <.link
      :if={@open.plan && @open.plan.state == :asked}
      id="planning"
      class="nowbox"
      navigate={~p"/running/#{@open.plan.member_id}"}
    >
      <b>{gettext("%{name} makes a plan", name: @open.plan.member.name)}</b>
      <span class="d">
        {not_ready(@ready) || gettext("Nothing starts before someone approves it.")}
      </span>
    </.link>
    <p :if={@issue.back_to} id="passed-on" class="box">
      {gettext("%{name} passed it to an agent with the role %{role}: %{why}",
        name: @issue.back_to.name,
        role: @issue.agent_role,
        why: @issue.pass_reason
      )}
      {if @open.back_to,
        do: gettext("When it's handed in, it goes back to %{name}.", name: @open.back_to.name)}
    </p>
    <div :if={@redo} id="sent-back" class="box">
      <b>{sent_back_by(@redo)}</b>
      <.problems list={@redo.problems} />
    </div>

    <.edit_form :if={@editing?} form={@edit} />
    <div :if={!@editing?} id="words">
      <div class="sect">
        <h4>{gettext("Description")}</h4>
        <.button
          :if={@may?}
          id="editing"
          class="btn calm"
          phx-click="editing"
          phx-value-on="true"
        >{gettext("Change it")}</.button>
      </div>
      <p :if={@issue.text != ""} class="said">{@issue.text}</p>
      <p :if={@issue.text == ""} class="m">{gettext("No description.")}</p>
      <.checklist issue={@issue} may?={@may?} />
    </div>

    <ArtifactParts.card :for={a <- @artifacts} artifact={a} />

    <dl class="facts">
      <div :if={holder(@issue) && (@stage.type != :work || @issue.finished_at)}>
        <dt>{if @issue.finished_at, do: gettext("Done by"), else: gettext("Work by")}</dt>
        <dd id="worker"><.who member={holder(@issue)} /></dd>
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
        <dt>{gettext("Priority")}</dt>
        <dd>
          <.pick
            :if={@may?}
            id="priority"
            event="priority"
            name="priority"
            saved={@issue.priority}
            options={priority_options()}
            label={gettext("Priority")}
          />
          <span :if={!@may?}>{priority(@issue.priority)}</span>
        </dd>
      </div>
      <div :if={@epics != []}>
        <dt>{gettext("Epic")}</dt>
        <dd>
          <.pick
            :if={@may? && !@open.parent}
            id="in-epic"
            event="epic"
            name="epic"
            saved={@issue.epic_id}
            options={epic_options(@epics, @issue.epic_id)}
            label={gettext("Epic")}
          />
          <span :if={!@may? || @open.parent}>{if @issue.epic,
            do: @issue.epic.name,
            else: gettext("None")}</span>
        </dd>
      </div>
      <div :if={@open.parent}>
        <dt>{gettext("Part of")}</dt>
        <dd id="part-of">
          <.link class="link" patch={~p"/spaces/#{@space.id}/board/#{@open.parent.number}"}>{@open.parent.ref} {@open.parent.title}</.link>
        </dd>
      </div>
      <div :if={@open.split_from}>
        <dt>{gettext("Planned in")}</dt>
        <dd id="split-from">
          <.link class="link" patch={~p"/spaces/#{@space.id}/board/#{@open.split_from.number}"}>{@open.split_from.ref} {@open.split_from.title}</.link>
        </dd>
      </div>
      <div :if={@issue.claim && @issue.claim.until && !@issue.finished_at}>
        <dt>{gettext("Theirs until")}</dt>
        <dd>
          <.time
            id={"until-#{@issue.claim.id}-#{DateTime.to_unix(@issue.claim.until)}"}
            at={@issue.claim.until}
          />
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
            navigate={
              ~p"/spaces/#{@space.id}/chats/#{@issue.chat_id}" <>
                if(@issue.message_number, do: "?at=#{@issue.message_number}", else: "")
            }
          >{if @issue.message_number, do: gettext("A message"), else: gettext("A chat")}</.link>
        </dd>
      </div>
    </dl>

    <.split issues={@open.split_into} space={@space} types={@stages} />
    <.parts parts={@open.parts} issue={@issue} space={@space} types={@stages} />
    <.comes_after
      first={@open.first}
      later={@open.later}
      space={@space}
      types={@stages}
      others={@after_options}
      may?={@may?}
    />
    <.knowledge knowledge={@knowledge} issue={@issue} space={@space} />
    <.answered_questions questions={@issue.questions} />
    <.meeting_results meetings={@issue.meetings} />
    <.rounds results={@issue.results} />
    """
  end

  # Where the work goes when it passes the check that it waits for.
  defp after_check(%{workflow: workflow, issue: issue, kinds: kinds}) do
    stage = Workflow.stage(workflow, issue.stage)
    {next, _} = Workflow.onward(workflow, stage, kinds, :pass)
    next
  end

  # The one it's in stays, also when that is finished.
  defp epic_options(epics, saved) do
    [{gettext("None"), ""}] ++
      for(e <- epics, !e.finished_at || e.id == saved, do: {e.name, e.id})
  end

  # Why agents leave it alone.
  defp waits_why(%{waits?: true, plan: plan} = open, %{type: :wait}) do
    first = for %{finished_at: nil} = i <- open.first, do: i.ref
    parts = for %{finished_at: nil} = i <- open.parts, do: i.ref

    cond do
      Plan.pending?(plan) ->
        gettext("Agents leave it alone until someone has decided about the plan.")

      first != [] ->
        gettext("%{text}. Agents leave it alone until then, and a person can take it.",
          text: waits_for(first)
        )

      parts != [] ->
        gettext("It waits for its sub-issues. Agents go on with the rest when those have ended.")

      true ->
        nil
    end
  end

  defp waits_why(_, _), do: nil

  # When an agent takes it, or why none does.
  defp starts({role, nil}, :ready),
    do:
      gettext("An agent with the role %{role} takes it soon. A person can take it too.",
        role: role
      )

  defp starts({_, nil}, ready), do: not_ready(ready)
  defp starts({role, why}, _), do: why_not(role, why)

  # Agents leave it alone until someone lets them take it again.
  defp off?({_, why}), do: why in [:stopped, :tried]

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
    <div id="by-itself">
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

  # The agent whose turn it is. Not while the work waits for an answer or a meeting.
  defp working_agent(%{asking: asking, issue: issue} = at) do
    held? =
      Enum.any?(asking, fn {q, _} -> q.holds end) or
        Enum.any?(issue.meetings, &(&1.state == :open))

    if not held?, do: whose_turn(at)
  end

  defp whose_turn(%{issue: %{waiting: :review, reviewer: %{kind: :agent} = agent}}), do: agent
  defp whose_turn(%{issue: %{waiting: waiting}}) when waiting != nil, do: nil

  defp whose_turn(%{
         stage: %{type: :work},
         issue: %{claim: %{member: %{kind: :agent} = agent}}
       }),
       do: agent

  defp whose_turn(_), do: nil

  attr :issue, :map, required: true
  attr :next, :map, required: true, doc: "the stage it goes to"
  attr :allowed?, :boolean, required: true
  attr :open?, :boolean, required: true
  attr :form, :map, required: true

  # Not between the answers to a review, because it isn't one.
  defp skipping(assigns) do
    ~H"""
    <p :if={!@allowed?} id="skip-required" class="m">
      {gettext(
        "The owner requires a person's check for this kind of work, so you can't skip it. The owner can allow you to, under People."
      )}
    </p>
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
    next = after_check(assigns)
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
      options={[{gettext("Someone else knows better…"), ""} | @others]}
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
