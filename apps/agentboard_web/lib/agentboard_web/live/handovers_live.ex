defmodule AgentboardWeb.HandoversLive do
  @moduledoc """
  Who works for whom: what people gave to agents, and what those handed on to others, with
  the money for it. Someone who can take work back stops one of them here, or a whole branch.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.{PeopleParts, RunParts}
  alias Agentboard.{Handovers, Issues, Spaces}

  # What was spent changes without anyone saying so.
  @again 10_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(@again, :again)
    {:ok, assign(socket, page_title: gettext("Who works for whom"), sure: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, socket |> assign(wanted: params["open"], sure: nil) |> load()}

  defp load(%{assigns: %{current_scope: scope, wanted: wanted}} = socket) do
    trees = Handovers.tree(scope)
    open = wanted && find(trees, wanted)

    assign(socket,
      trees: trees,
      free: Handovers.free(scope),
      open: open,
      handed: open && handed(scope, open),
      stop?: open != nil and may_stop?(scope, open.issue)
    )
  end

  defp find(branches, id) do
    Enum.find_value(branches, fn branch ->
      if branch.issue && branch.issue.id == id, do: branch, else: find(branch.below, id)
    end)
  end

  defp handed(scope, %{issue: issue}) do
    case Handovers.of_issue(scope, issue.id) do
      {:ok, handed} -> handed
      {:error, _} -> nil
    end
  end

  defp may_stop?(scope, issue) do
    case Spaces.get(scope, issue.space_id) do
      {:ok, space} -> :take_back in space.may
      _ -> false
    end
  end

  @impl true
  def handle_event("sure", params, socket),
    do: {:noreply, assign(socket, :sure, Enum.find(~w(one branch), &(&1 == params["stop"])))}

  def handle_event("stop", %{"about" => id}, socket),
    do: {:noreply, stopped(socket, Issues.release(socket.assigns.current_scope, id))}

  def handle_event("stop-branch", %{"about" => id}, socket),
    do: {:noreply, stopped(socket, Handovers.stop(socket.assigns.current_scope, id))}

  defp stopped(socket, result) do
    socket = assign(socket, :sure, nil)

    case result do
      {:ok, _} -> socket |> put_flash(:info, gettext("It stopped")) |> load()
      {:error, _} -> socket |> put_flash(:error, gettext("That didn't work.")) |> load()
    end
  end

  @impl true
  def handle_info(message, socket) when message == :again or elem(message, 0) == :agentboard,
    do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:people}
      title={gettext("Who works for whom")}
    >
      <:menu><.people_menu current={:work} /></:menu>
      <p :if={@trees == []} id="no-work" class="empty">
        {gettext(
          "No agent has work now. Give one an issue, and you see here who it hands parts of it to."
        )}
      </p>
      <.chosen
        :if={@open}
        branch={@open}
        back_to={@handed && @handed.back_to}
        stop?={@stop?}
        sure={@sure}
      />
      <div :if={@trees != []} id="trees" class="scroll">
        <ul :for={branch <- @trees} class="tree">
          <.branch branch={branch} open={@open && @open.issue.id} />
        </ul>
      </div>
      <section :if={@free != []} id="free">
        <h4>{gettext("Free")}</h4>
        <div class="acts"><.who :for={m <- @free} member={m} /></div>
      </section>
      <:foot>
        {gettext(
          "Each line is work that was given to someone. You see what is in spaces you're in and in open ones."
        )}
      </:foot>
    </Layouts.app>
    """
  end

  attr :branch, :map, required: true
  attr :open, :string, required: true, doc: "the id of the issue that is open, or `nil`"

  defp branch(assigns) do
    ~H"""
    <li>
      <div :if={!@branch.issue} id={"giver-#{@branch.member.id}"} class="node">
        <.who member={@branch.member} />
      </div>
      <.link
        :if={@branch.issue}
        id={"work-#{@branch.issue.id}"}
        class="node"
        patch={~p"/people/work?open=#{@branch.issue.id}"}
        aria-current={@branch.issue.id == @open && "true"}
      >
        <.who member={@branch.member} />
        <span :if={@branch.state == :running} class="pulse" title={gettext("Running")}></span>
        <span class="d">{@branch.issue.ref} {@branch.issue.title}</span>
        <.money_bar
          :if={@branch.handover}
          used={@branch.handover.used}
          budget={@branch.handover.budget}
        />
      </.link>
      <ul :if={@branch.below != []}>
        <.branch :for={b <- @branch.below} branch={b} open={@open} />
      </ul>
    </li>
    """
  end

  attr :branch, :map, required: true
  attr :back_to, :map, required: true
  attr :stop?, :boolean, required: true
  attr :sure, :string, required: true

  defp chosen(assigns) do
    ~H"""
    <div id="chosen" class="box">
      <b>{@branch.member.name}: {@branch.issue.ref} {@branch.issue.title}</b>
      <p>
        {doing(@branch)}
        <span :if={@branch.handover} id="spent">
          {gettext("Spent for this: %{used}.",
            used: used(@branch.handover.used, @branch.handover.budget)
          )}
        </span>
      </p>
      <div class="acts">
        <.button
          id="open-issue"
          class="btn small"
          navigate={~p"/spaces/#{@branch.issue.space_id}/board/#{@branch.issue.number}"}
        >{gettext("Open %{ref}", ref: @branch.issue.ref)}</.button>
        <.button id="open-log" class="btn small" navigate={~p"/running/#{@branch.member.id}"}>{gettext(
          "See what it does"
        )}</.button>
        <.button
          :if={@stop? && @branch.issue.claim}
          id="stop"
          class="btn small"
          phx-click="sure"
          phx-value-stop="one"
        >{gettext("Stop its work…")}</.button>
        <.button
          :if={@stop? && @branch.below != []}
          id="stop-branch"
          class="btn small"
          phx-click="sure"
          phx-value-stop="branch"
        >{gettext("Stop everyone below it too…")}</.button>
      </div>
    </div>
    <.confirm
      :if={@stop? && @sure == "one"}
      id="confirm-stop"
      title={gettext("Stop %{name}?", name: @branch.member.name)}
      event="stop"
      about={@branch.issue.id}
      yes={gettext("Stop it")}
    >
      {after_stop(@branch.issue.ref, @branch.member.name, @back_to)}
      <span :if={@branch.below != []}>
        {gettext("What it handed over goes on, and nobody waits for that then.")}
      </span>
    </.confirm>
    <.confirm
      :if={@stop? && @sure == "branch"}
      id="confirm-stop-branch"
      title={
        ngettext(
          "Stop %{name} and 1 more?",
          "Stop %{name} and %{count} more?",
          below(@branch),
          name: @branch.member.name
        )
      }
      event="stop-branch"
      about={@branch.issue.id}
      yes={gettext("Stop all of it")}
    >
      {after_stop(@branch.issue.ref, @branch.member.name, @back_to)}
      {gettext("All parts below it are Ready again too. What is finished already stays.")}
    </.confirm>
    """
  end

  defp below(%{below: below}), do: length(below) + Enum.sum_by(below, &below/1)

  defp doing(%{state: :running}), do: gettext("It's working on it.")

  defp doing(%{state: :waiting}),
    do: gettext("It waits for parts of this, and goes on when they're finished.")

  defp doing(%{issue: %{claim: nil}}), do: gettext("It gets this once it doesn't wait any more.")
  defp doing(_), do: gettext("It isn't working on it right now.")
end
