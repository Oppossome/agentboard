defmodule AgentboardWeb.WorkflowLive do
  @moduledoc """
  The stages of a space and the automations between them. Only someone whose role allows it changes them, and
  only the owner what holds in every space.

  Each change here makes a whole new workflow with `Agentboard.Workflow`, and saves it.
  One in which an issue could get stuck is refused, and the page says why.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.PeopleParts, only: [why_not: 2]
  import AgentboardWeb.SpaceParts
  alias Agentboard.{AgentRoles, Chats, Events, Members, Spaces, Workflow, Workflows}
  alias Agentboard.Workflow.Automation

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)
    {:ok, socket |> assign(id: id, chosen: nil, sure: nil, stage_form: nil) |> load()}
  end

  @impl true
  def handle_params(_params, _uri, %{redirected: to} = socket) when to != nil,
    do: {:noreply, socket}

  def handle_params(params, _uri, %{assigns: %{live_action: :workflow}} = socket) do
    {:noreply,
     socket
     |> assign(chosen: params["stage"], sure: nil, stage_form: nil, page_title: title(socket))
     |> choose()}
  end

  def handle_params(_params, _uri, %{assigns: %{may?: false, id: id}} = socket),
    do: {:noreply, push_patch(socket, to: ~p"/spaces/#{id}/workflow")}

  def handle_params(_params, _uri, %{assigns: %{live_action: :stage} = assigns} = socket) do
    before = Enum.at(assigns.flow.stages, -2).id
    form = to_form(%{"what" => "person", "after" => before}, as: :new_stage)
    {:noreply, assign(socket, form: form, page_title: title(socket))}
  end

  def handle_params(_params, _uri, %{assigns: %{live_action: :automation} = assigns} = socket) do
    stages = assigns.flow.stages
    check = Enum.find(stages, Enum.at(stages, -2), &(&1.type == :check))
    person = Enum.find(stages, List.last(stages), &(&1.type == :check and &1.who == :person))
    params = %{"kind" => "security", "when" => "pass:#{check.id}", "then" => "send:#{person.id}"}

    {:noreply, assign(socket, form: to_form(params, as: :automation), page_title: title(socket))}
  end

  defp title(socket), do: "#{gettext("Workflow")} · #{socket.assigns.space.name}"

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, {settings, _}} <- Spaces.settings(scope, id),
         {:ok, found} <- Workflows.get(scope, id) do
      members = Members.list(scope)

      socket
      |> assign(
        space: space,
        chats: chats,
        flow: found.workflow,
        version: found.version,
        counts: found.counts,
        required: found.required,
        may?: :change_workflow in space.may,
        owner: Enum.find(members, & &1.owner),
        agent_roles: AgentRoles.list(scope),
        lacks: found.lacks,
        tests: settings.tests
      )
      |> choose()
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  # The stage that can be changed beside the others. A check, if nobody chose one.
  defp choose(%{assigns: %{flow: flow, chosen: chosen}} = socket) do
    stage =
      (chosen && Workflow.stage(flow, chosen)) ||
        Enum.find(flow.stages, Enum.at(flow.stages, 1), &(&1.type == :check))

    assign(socket, stage: stage)
  end

  @impl true
  def handle_event("typing", %{"stage" => params}, socket),
    do: {:noreply, assign(socket, :stage_form, params)}

  def handle_event("typing", %{"new_stage" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :new_stage))}

  def handle_event("typing", %{"automation" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :automation))}

  def handle_event("save-stage", %{"stage" => params}, %{assigns: assigns} = socket) do
    changes = %{name: String.trim(params["name"]), text: String.trim(params["text"] || "")}
    save(socket, Workflow.change_stage(assigns.flow, assigns.stage.id, changes))
  end

  def handle_event("set", %{"who" => who}, socket) do
    changes =
      case who do
        "agent:" <> role -> %{who: :agent, job: role}
        _ -> %{who: :person}
      end

    change(socket, changes)
  end

  def handle_event("set", %{"pass" => id}, socket), do: change(socket, %{pass: id})
  def handle_event("set", %{"fail" => id}, socket), do: change(socket, %{fail: id})

  def handle_event("set", %{"tests" => _, "on" => on}, socket),
    do: change(socket, %{tests: on == "true"})

  def handle_event("limit", %{"by" => by}, %{assigns: %{stage: %{limit: limit}}} = socket)
      when is_integer(limit) do
    limit = limit + if(by == "1", do: 1, else: -1)

    if limit in 1..Workflow.most_failures(),
      do: change(socket, %{limit: limit}),
      else: {:noreply, socket}
  end

  def handle_event("move", %{"by" => by}, %{assigns: assigns} = socket) do
    case Workflow.move_stage(assigns.flow, assigns.stage.id, if(by == "1", do: 1, else: -1)) do
      {:ok, flow} -> save(socket, flow)
      {:error, problems} -> refuse(socket, problems)
    end
  end

  def handle_event("remove-stage", %{"to" => ""}, socket), do: {:noreply, socket}

  def handle_event("remove-stage", params, %{assigns: assigns} = socket) do
    case Workflow.remove_stage(assigns.flow, assigns.stage.id) do
      {:ok, flow} -> save(socket, flow, params["to"])
      {:error, problems} -> refuse(socket, problems)
    end
  end

  def handle_event("add-stage", %{"new_stage" => params}, %{assigns: assigns} = socket) do
    what = Enum.find([:work, :agent], :person, &("#{&1}" == params["what"]))
    flow = assigns.flow

    case Workflow.add_stage(flow, params["after"], what, params["name"], params["text"]) do
      {:ok, flow, id} -> save(socket, flow, nil, ~p"/spaces/#{assigns.id}/workflow?stage=#{id}")
      {:error, problems} -> refuse(socket, problems)
    end
  end

  def handle_event("add-automation", %{"automation" => params}, %{assigns: assigns} = socket) do
    with [on, at] <- String.split(params["when"], ":", parts: 2),
         on when on != nil <- Enum.find([:pass, :fail, :enter, :wait, :stuck], &("#{&1}" == on)),
         {action, to} <- then_what(params["then"]) do
      new = %Automation{on: on, at: at, kind: params["kind"], action: action, to: to}

      new =
        if action in [:ask, :meet],
          do: %{new | job: params["job"] || "", text: String.trim(params["text"] || "")},
          else: new

      case Workflow.add_automation(assigns.flow, new) do
        {:ok, flow} -> save(socket, flow, nil, ~p"/spaces/#{assigns.id}/workflow")
        {:error, problems} -> refuse(socket, problems)
      end
    else
      _ -> refuse(socket, [:unknown])
    end
  end

  def handle_event("sure", _, socket), do: {:noreply, socket |> put_back() |> assign(:sure, nil)}

  def handle_event("switch", %{"index" => index} = params, %{assigns: assigns} = socket) do
    index = String.to_integer(index)
    flow = Workflow.switch_automation(assigns.flow, index, params["on"] == "true")

    # Turning off what protects important work takes another look.
    weaker? =
      Enum.any?(
        Workflow.strict_kinds(),
        &(Workflow.safe?(assigns.flow, &1) and not Workflow.safe?(flow, &1))
      )

    if weaker? and params["sure"] != "true",
      do: {:noreply, assign(socket, :sure, {:off, index})},
      else: save(socket, flow)
  end

  def handle_event("turn-off", %{"about" => index}, socket),
    do: handle_event("switch", %{"index" => index, "on" => "false", "sure" => "true"}, socket)

  def handle_event("remove-automation", %{"index" => index}, %{assigns: assigns} = socket),
    do: save(socket, Workflow.remove_automation(assigns.flow, String.to_integer(index)))

  def handle_event("preset", %{"name" => ""}, socket), do: {:noreply, socket}

  def handle_event("preset", %{"name" => name}, socket),
    do: {:noreply, assign(socket, :sure, {:preset, name})}

  def handle_event("use-preset", %{"about" => name}, %{assigns: assigns} = socket) do
    result = Workflows.use_ready_made(assigns.current_scope, assigns.id, assigns.version, name)

    saved(
      socket,
      result,
      gettext("This space uses “%{name}” now. You can change any part of it.", name: name)
    )
  end

  def handle_event("require", %{"kind" => kind} = params, %{assigns: assigns} = socket) do
    on? = params["on"] == "true"

    message =
      if on?,
        do: gettext("No space can finish this work without a person now"),
        else: gettext("Each space's lead decides again")

    saved(socket, Workflows.require_person(assigns.current_scope, kind, on?), message)
  end

  defp then_what("tell"), do: {:tell, nil}
  defp then_what("tests"), do: {:tests, nil}
  defp then_what("ask"), do: {:ask, nil}
  defp then_what("meet"), do: {:meet, nil}
  defp then_what("send:" <> id), do: {:send, id}
  defp then_what(_), do: nil

  defp change(%{assigns: assigns} = socket, changes),
    do: save(socket, Workflow.change_stage(assigns.flow, assigns.stage.id, changes))

  defp save(%{assigns: assigns} = socket, flow, move_to \\ nil, then_to \\ nil) do
    case Workflows.save(assigns.current_scope, assigns.id, assigns.version, flow, move_to) do
      {:ok, _} when then_to != nil ->
        {:noreply,
         socket |> put_flash(:info, gettext("Added")) |> load() |> push_patch(to: then_to)}

      result ->
        saved(socket, result, gettext("Saved. Activity shows who changed it."))
    end
  end

  defp saved(socket, result, message) do
    case result do
      {:ok, _} ->
        {:noreply,
         socket |> assign(sure: nil, stage_form: nil) |> put_flash(:info, message) |> load()}

      {:error, {:problems, problems}} ->
        refuse(socket, problems)

      {:error, {:has_issues, _}} ->
        refuse(socket, [:has_issues])

      {:error, :changed} ->
        refuse(socket, [:changed])

      {:error, _} ->
        refuse(socket, [:unknown])
    end
  end

  # Loads again, so that a choice that was refused doesn't stay on the screen.
  defp refuse(socket, problems) do
    text = problems |> Enum.map(&problem/1) |> Enum.uniq() |> Enum.join(" ")
    {:noreply, socket |> assign(:sure, nil) |> refused(text) |> load()}
  end

  defp problem(:ends), do: gettext("The first stage stays first, and the last stays last.")
  defp problem(:no_work), do: gettext("Someone has to work somewhere.")
  defp problem(:too_many), do: gettext("That's too much. Remove something first.")

  defp problem(:nothing_to_check),
    do: gettext("Put it after a stage where someone works, so there's something to check.")

  defp problem(:there_already), do: gettext("That automation is there already.")

  defp problem(:has_issues),
    do: gettext("There are issues in that stage. Choose where they should go.")

  defp problem(:changed),
    do: gettext("Someone changed the settings in the meantime, so have another look.")

  defp problem({:name, _}),
    do: gettext("Each stage needs a name of its own, with 24 letters at most.")

  defp problem({:pass, name}),
    do: gettext("%{stage} has to lead to a later stage. Change where it goes first.", stage: name)

  defp problem({:fail, name}) do
    gettext("%{stage} has to send work back to an earlier stage where someone works.",
      stage: name
    )
  end

  defp problem({:automation, _}) do
    gettext(
      "An automation would lead the wrong way. An issue goes on when it passes, and back to a stage where someone works when it fails. Only tests is for when it arrives where an agent checks. Asking and meetings need a few words, and are for when it arrives, waits or fails, or failed too often where an agent checks."
    )
  end

  defp problem({:needs_person, kind}) do
    gettext("The owner requires a person to check this kind of work in every space: %{kind}.",
      kind: kind(kind)
    )
  end

  defp problem(_), do: gettext("That didn't work. Try again.")

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  ## Showing it

  @impl true
  def render(%{live_action: :stage} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={gettext("New stage")}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:workflow} /></:menu>
      <.form for={@form} id="stage-form" class="stack" phx-change="typing" phx-submit="add-stage">
        <div>
          <.input
            field={@form[:name]}
            label={gettext("Name")}
            maxlength="24"
            required
            phx-mounted={JS.focus()}
          />
          <span class="d">{gettext("This is the column's name on the board")}</span>
        </div>
        <.input
          field={@form[:what]}
          type="select"
          label={gettext("What happens there?")}
          options={[
            {gettext("A person checks the work"), "person"},
            {gettext("An agent checks the work"), "agent"},
            {gettext("Someone works on it"), "work"}
          ]}
        />
        <.input
          field={@form[:after]}
          type="select"
          label={gettext("Comes after")}
          options={for s <- Enum.drop(@flow.stages, -1), do: {s.name, s.id}}
        />
        <.input
          field={@form[:text]}
          type="textarea"
          rows="3"
          maxlength="2000"
          label={gettext("What should they do there?")}
        />
        <div class="acts">
          <.button id="add-stage" variant="primary">{gettext("Add stage")}</.button>
          <.button patch={~p"/spaces/#{@space.id}/workflow"}>{gettext("Cancel")}</.button>
        </div>
      </.form>
      <:foot>{gettext("A stage that checks can pass an issue on or send it back")}</:foot>
    </Layouts.app>
    """
  end

  def render(%{live_action: :automation} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={gettext("New automation")}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:workflow} /></:menu>
      <.form
        for={@form}
        id="automation-form"
        class="stack"
        phx-change="typing"
        phx-submit="add-automation"
      >
        <.input
          field={@form[:kind]}
          type="select"
          label={gettext("When")}
          options={for k <- ["" | Workflow.kinds()] ++ ["touch"], do: {condition(k), k}}
        />
        <.input
          field={@form[:when]}
          type="select"
          label={gettext("does this")}
          options={events(@flow, @form.params["then"])}
        />
        <.input
          field={@form[:then]}
          type="select"
          label={gettext("then")}
          options={
            for(
              s <- @flow.stages,
              s.type != :wait,
              do: {gettext("send it to %{stage}", stage: s.name), "send:" <> s.id}
            ) ++
              [
                {gettext("tell %{name}", name: @space.lead.name), "tell"},
                {gettext("only run the tests, without a reviewer"), "tests"},
                {gettext("ask someone"), "ask"},
                {gettext("call a meeting"), "meet"}
              ]
          }
        />
        <.input
          :if={@form.params["then"] in ["ask", "meet"]}
          field={@form[:text]}
          label={
            if @form.params["then"] == "ask",
              do: gettext("What do you want to know?"),
              else: gettext("What should it settle?")
          }
          maxlength={Workflow.most_asked()}
          required
        />
        <div :if={@form.params["then"] in ["ask", "meet"]}>
          <.input
            field={@form[:job]}
            type="select"
            label={
              if @form.params["then"] == "ask",
                do: gettext("Who knows it?"),
                else: gettext("Who else should come?")
            }
            options={[
              {if(@form.params["then"] == "ask",
                 do: gettext("The person who knows best"),
                 else: gettext("Nobody else")
               ), ""}
              | for(r <- @agent_roles, do: {gettext("An agent: %{role}", role: r.name), r.name})
            ]}
          />
          <span class="d">
            {if @form.params["then"] == "ask",
              do:
                gettext("The work waits for the answer. If no agent can answer, a person is asked."),
              else:
                gettext(
                  "Whoever works on it comes, and whoever checked it last. The work waits for what comes of it."
                )}
          </span>
        </div>
        <div class="acts">
          <.button id="add-automation" variant="primary">{gettext("Add automation")}</.button>
          <.button patch={~p"/spaces/#{@space.id}/workflow"}>{gettext("Cancel")}</.button>
        </div>
      </.form>
      <:foot>
        {gettext(
          "An issue can only be sent on when it passes, and back when it fails. Only tests is for when it arrives where an agent checks."
        )}
      </:foot>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={gettext("Workflow")}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:workflow} /></:menu>
      <:actions :if={@may?}>
        <.pick
          id="preset"
          event="preset"
          name="name"
          saved=""
          options={[{gettext("Start from…"), ""} | Workflow.ready_made()]}
          label={gettext("Start from a ready-made workflow")}
        />
        <.button id="new-stage" variant="primary" patch={~p"/spaces/#{@space.id}/workflow/stage"}>{gettext(
          "Add a stage"
        )}</.button>
      </:actions>

      <div :if={!@may?} id="not-lead" class="box">
        {gettext("Your role here doesn't let you change this.")}
      </div>
      <.confirm
        :if={match?({:preset, _}, @sure)}
        id="confirm-preset"
        title={gettext("Replace this workflow with “%{name}”?", name: elem(@sure, 1))}
        event="use-preset"
        about={elem(@sure, 1)}
        yes={gettext("Replace it")}
      >
        {gettext(
          "Your stages and automations here are replaced. Issues that are being worked on or checked start again at its first working stage."
        )}
      </.confirm>

      <div class="flow" role="group" aria-label={gettext("Stages")}>
        <%= for {s, i} <- Enum.with_index(@flow.stages) do %>
          <span :if={i > 0} class="arrow" aria-hidden="true">›</span>
          <.link
            id={"flow-#{s.id}"}
            class={["stage", s.type, s.type == :check && s.who == :person && "human"]}
            patch={~p"/spaces/#{@space.id}/workflow?stage=#{s.id}"}
            aria-current={s.id == @stage.id && "true"}
          >
            <span class="d">{type(s.type)}</span><b>{s.name}</b>
            <span class="d">{who(s, @space)}</span>
            <span :if={@lacks[s.id]} class="d warn">{why_not(s.job, @lacks[s.id])}</span>
            <span class="d">
              {if s.fail,
                do: gettext("Fails: back to %{stage}", stage: Workflow.stage(@flow, s.fail).name),
                else: ngettext("1 issue", "%{count} issues", Map.get(@counts, s.id, 0))}
            </span>
          </.link>
        <% end %>
      </div>

      <div class="rules">
        <.stage_settings
          stage={@stage}
          flow={@flow}
          may?={@may?}
          agent_roles={@agent_roles}
          lacks={@lacks[@stage.id]}
          tests={@tests}
          here={Map.get(@counts, @stage.id, 0)}
          form={@stage_form}
        />
        <section>
          <h4>{gettext("Automations")}</h4>
          <.unsafe flow={@flow} />
          <%= for {a, i} <- Enum.with_index(@flow.automations) do %>
            <.confirm
              :if={@sure == {:off, i}}
              id="confirm-off"
              title={gettext("Turn this off?")}
              event="turn-off"
              about={to_string(i)}
              yes={gettext("Turn it off")}
            >
              {automation(a, @flow, @space)}. {gettext(
                "Without it, such work can be finished without a person."
              )}
            </.confirm>
            <div :if={@sure != {:off, i}} id={"automation-#{i}"} class={["line", a.off && "isoff"]}>
              <span>
                {automation(a, @flow, @space)}
                <span :if={Workflow.needed?(@flow, i, @required)} class="d">
                  {gettext("%{owner} requires this in every space", owner: owner(@owner))}
                </span>
                <span :if={a.action == :tests && @tests == ""} class="d">{gettext(
                  "Does nothing until the rules say how to run the tests"
                )}</span>
              </span>
              <.button
                :if={a.off && @may?}
                class="btn small remove"
                phx-click="remove-automation"
                phx-value-index={i}
              >{gettext("Remove")}</.button>
              <.switch
                id={"switch-#{i}"}
                event="switch"
                about={{"index", i}}
                on={!a.off}
                label={gettext("On")}
                disabled={!@may? || Workflow.needed?(@flow, i, @required)}
              />
            </div>
          <% end %>
          <p :if={@flow.automations == []} class="m">{gettext("None yet.")}</p>
          <div :if={@may?} class="acts">
            <.button
              id="new-automation"
              class="btn small"
              patch={~p"/spaces/#{@space.id}/workflow/automation"}
            >{gettext("Add an automation")}</.button>
          </div>

          <h4>{gettext("For every space")}</h4>
          <div :for={kind <- Workflow.strict_kinds()} class="line">
            <span>
              <b>{must(kind)}</b>
              <span class="d">{gettext("Then no space can turn it off")}</span>
            </span>
            <.switch
              id={"require-#{kind}"}
              event="require"
              about={{"kind", kind}}
              on={kind in @required}
              label={must(kind)}
              disabled={!@current_scope.member.owner}
            />
          </div>
          <span class="d">
            {gettext("Only %{owner}, who owns the organisation, can change these two.",
              owner: owner(@owner)
            )}
          </span>
        </section>
      </div>

      <:foot>
        {gettext(
          "Every stage is a column on the board. Members report a result, and the workflow decides where the issue goes."
        )}
      </:foot>
    </Layouts.app>
    """
  end

  attr :stage, :map, required: true
  attr :flow, :map, required: true
  attr :may?, :boolean, required: true
  attr :agent_roles, :list, required: true
  attr :lacks, :any, required: true, doc: "why no agent does it, or `nil`"
  attr :tests, :string, required: true, doc: "the command that runs them"
  attr :here, :integer, required: true
  attr :form, :any, required: true

  defp stage_settings(assigns) do
    %{stage: stage, flow: flow} = assigns
    at = Enum.find_index(flow.stages, &(&1.id == stage.id))
    works = Enum.count(flow.stages, &(&1.type == :work))

    assigns =
      assign(assigns,
        form: to_form(assigns.form || %{"name" => stage.name, "text" => stage.text}, as: :stage),
        middle?: stage.type in [:work, :check],
        later: flow.stages |> Enum.drop(at + 1) |> Enum.map(&{&1.name, &1.id}),
        earlier: for(%{type: :work} = s <- Enum.take(flow.stages, at), do: {s.name, s.id}),
        others: for(s <- flow.stages, s.id != stage.id, s.type != :done, do: {s.name, s.id}),
        removable?: stage.type == :check or works > 1
      )

    ~H"""
    <section id={"stage-#{@stage.id}"}>
      <h4>{@stage.name}</h4>
      <.form
        :if={@may?}
        for={@form}
        id={"stage-words-#{@stage.id}"}
        class="stack"
        phx-change="typing"
        phx-submit="save-stage"
      >
        <.input field={@form[:name]} label={gettext("Name")} maxlength="24" required />
        <.input
          :if={@middle?}
          field={@form[:text]}
          type="textarea"
          rows="3"
          maxlength="2000"
          label={gettext("What to do here")}
        />
        <div class="acts"><.button class="btn small">{gettext("Save")}</.button></div>
      </.form>
      <p :if={!@may? && @stage.text != ""}>{@stage.text}</p>

      <p :if={@stage.type == :wait} class="m">
        {gettext("Every workflow starts here. New issues wait until someone takes them.")}
      </p>
      <p :if={@stage.type == :done} class="m">{gettext("Every workflow ends here.")}</p>

      <div :if={@middle?} class="line">
        <span>
          <b>{gettext("Who does it")}</b>
          <span :if={@stage.type == :check} class="d">{gettext(
            "Never someone who worked on the issue"
          )}</span>
          <span :if={@stage.type == :check and @stage.who == :agent} class="d">{gettext(
            "If no agent can, a person does it"
          )}</span>
          <span :if={@stage.type == :work and @stage.who == :agent} class="d">{gettext(
            "People can take it too"
          )}</span>
          <span :if={@lacks} id="lacks" class="chip warn">{why_not(@stage.job, @lacks)}</span>
        </span>
        <.pick
          id="set-who"
          name="who"
          label={gettext("Who does it")}
          event="set"
          options={who_options(@stage, @agent_roles)}
          saved={who_value(@stage)}
          disabled={!@may?}
        />
      </div>
      <div :if={@stage.type == :check && @stage.who == :agent} class="line">
        <span>
          <b>{gettext("Run the tests first")}</b>
          <span class="d">
            {if @tests == "",
              do: gettext("The rules don't say how to run them yet, so nothing happens"),
              else: gettext("If they fail, it goes back without a reviewer")}
          </span>
        </span>
        <.switch
          id="set-tests"
          event="set"
          about={{"tests", "run"}}
          on={@stage.tests}
          label={gettext("Run the tests first")}
          disabled={!@may?}
        />
      </div>
      <div :if={@middle?} class="line">
        <span><b>{if @stage.type == :check,
          do: gettext("If it passes"),
          else: gettext("When it's handed in")}</b></span>
        <.pick
          id="set-pass"
          name="pass"
          label={gettext("Where it goes next")}
          event="set"
          options={@later}
          saved={@stage.pass}
          disabled={!@may?}
        />
      </div>
      <div :if={@stage.type == :check} class="line">
        <span>
          <b>{gettext("If it fails")}</b>
          <span class="d">{gettext("Back to whoever did the work, with the list of problems")}</span>
        </span>
        <.pick
          id="set-fail"
          name="fail"
          label={gettext("Where it goes if it fails")}
          event="set"
          options={@earlier}
          saved={@stage.fail}
          disabled={!@may?}
        />
      </div>
      <div :if={@stage.limit} class="line">
        <span>
          <b>{gettext("Failed too often")}</b>
          <span class="d">{gettext("Then a person decides what happens")}</span>
        </span>
        <.amount id="limit" at={@stage.limit} least={1} most={Workflow.most_failures()} may?={@may?}>
          {ngettext("1 time", "%{count} times", @stage.limit)}
        </.amount>
      </div>

      <div :if={@middle? && @may?} class="acts">
        <.button id="move-left" class="btn small" phx-click="move" phx-value-by="-1">{gettext(
          "Move left"
        )}</.button>
        <.button id="move-right" class="btn small" phx-click="move" phx-value-by="1">{gettext(
          "Move right"
        )}</.button>
        <.button
          :if={@removable? && @here == 0}
          id="remove-stage"
          class="btn small"
          phx-click="remove-stage"
        >{gettext("Remove stage")}</.button>
        <.pick
          :if={@removable? && @here > 0}
          id="remove-to"
          event="remove-stage"
          name="to"
          saved=""
          label={gettext("Remove this stage")}
          options={[
            {ngettext("Remove, and move 1 issue to…", "Remove, and move %{count} issues to…", @here),
             ""}
            | @others
          ]}
        />
      </div>
    </section>
    """
  end

  attr :flow, :map, required: true

  defp unsafe(assigns) do
    bare = Enum.reject(Workflow.strict_kinds(), &Workflow.safe?(assigns.flow, &1))

    title =
      case bare do
        [] -> nil
        ["security"] -> gettext("No person checks security work here.")
        ["data"] -> gettext("No person checks data work here.")
        _ -> gettext("No person checks security and data work here.")
      end

    assigns = assign(assigns, :title, title)

    ~H"""
    <div :if={@title} id="unsafe" class="box risk">
      <b>{@title}</b>
      <p>{gettext("Such an issue can be finished without a person looking at the finished work.")}</p>
    </div>
    """
  end

  defp type(:wait), do: gettext("Waiting")
  defp type(:work), do: gettext("Working")
  defp type(:check), do: gettext("Checking")
  defp type(:done), do: gettext("Done")

  defp who(%{type: :wait}, _), do: gettext("Free to take")
  defp who(%{type: :done}, _), do: gettext("Finished")

  defp who(%{type: :work, who: :person}, _), do: gettext("People")

  defp who(%{who: :person}, space),
    do: gettext("A person, usually %{name}", name: space.lead.name)

  defp who(%{job: role}, _), do: gettext("An agent: %{role}", role: role)

  defp who_options(stage, roles) do
    names = Enum.map(roles, & &1.name)
    names = if stage.type == :check, do: ["Reviewer" | names], else: names
    names = if stage.job == "", do: names, else: [stage.job | names]
    people = if stage.type == :check, do: gettext("A person"), else: gettext("People")

    [
      {people, "person"}
      | for(n <- Enum.uniq(names), do: {gettext("An agent: %{role}", role: n), "agent:" <> n})
    ]
  end

  defp who_value(%{who: :agent, job: job}), do: "agent:" <> job
  defp who_value(%{who: who}), do: to_string(who)

  defp condition(""), do: gettext("any issue")
  defp condition("feature"), do: gettext("a feature")
  defp condition("chore"), do: gettext("a chore")
  defp condition("data"), do: gettext("a data issue")
  defp condition("security"), do: gettext("a security issue")
  defp condition("touch"), do: gettext("an issue that touches logins or permissions")

  # Asking and meetings need someone whose work waits for what comes of it.
  defp events(flow, then) do
    for s <- flow.stages,
        on <- events_at(s),
        then not in ["ask", "meet"] or Workflow.escalates?(on, s),
        do: {event(on, s), "#{on}:#{s.id}"}
  end

  defp events_at(%{type: :check, who: :agent}), do: [:pass, :fail, :stuck, :enter, :wait]
  defp events_at(%{type: :check}), do: [:pass, :fail, :enter, :wait]
  defp events_at(%{type: :work}), do: [:pass, :enter, :wait]
  defp events_at(%{type: :wait}), do: [:wait]
  defp events_at(_), do: []

  defp event(:pass, %{type: :check, name: name}), do: gettext("passes %{stage}", stage: name)
  defp event(:pass, %{name: name}), do: gettext("leaves %{stage}", stage: name)
  defp event(:fail, %{name: name}), do: gettext("fails %{stage}", stage: name)
  defp event(:stuck, %{name: name}), do: gettext("fails %{stage} too often", stage: name)
  defp event(:enter, %{name: name}), do: gettext("arrives in %{stage}", stage: name)
  defp event(:wait, %{name: name}), do: gettext("waits 4 hours in %{stage}", stage: name)

  defp automation(a, flow, space) do
    what =
      case a.action do
        :send -> gettext("send it to %{stage}", stage: Workflow.stage(flow, a.to).name)
        :tell -> gettext("tell %{name}", name: space.lead.name)
        :tests -> gettext("only run the tests, without a reviewer")
        :ask -> gettext("ask %{who}: “%{text}”", who: whom(a), text: a.text)
        :meet -> gettext("call a meeting: “%{text}”", text: a.text)
      end

    gettext("When %{kind} %{event}, %{what}",
      kind: condition(a.kind),
      event: event(a.on, Workflow.stage(flow, a.at)),
      what: what
    )
  end

  defp whom(%{job: ""}), do: gettext("the person who knows best")
  defp whom(%{job: job}), do: gettext("an agent with the role %{role}", role: job)

  defp must("security"), do: gettext("Security work must reach a person")
  defp must("data"), do: gettext("Data work must reach a person")

  defp owner(nil), do: gettext("the owner")
  defp owner(owner), do: owner.name
end
