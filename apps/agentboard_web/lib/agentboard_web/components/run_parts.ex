defmodule AgentboardWeb.RunParts do
  @moduledoc "What an agent does, how that went and what it costs, in words."
  use AgentboardWeb, :html
  alias AgentboardWeb.PeopleParts

  @doc "Whether someone can stop the work on an issue, or a run, in the space it's in."
  def may_stop?(scope, %{space_id: space_id}) do
    case Agentboard.Spaces.get(scope, space_id) do
      {:ok, space} -> :take_back in space.may
      _ -> false
    end
  end

  @doc "The first ten characters of a commit hash, to show it short."
  def short_commit(commit), do: String.slice(commit, 0, 10)

  @doc "Millionths of a dollar, as dollars. Small amounts keep the digits that matter."
  def dollars(millionths) do
    digits = if millionths > 0 and millionths < 100_000, do: 4, else: 2
    "$" <> :erlang.float_to_binary(millionths / 1_000_000, decimals: digits)
  end

  attr :agent, :map, required: true, doc: "as `Agentboard.Runs.agents/1` returns it"

  def state_chip(assigns) do
    ~H"""
    <span class={["chip", @agent.running? && "ok", state(@agent) in [:paused, :failed] && "warn"]}>
      {state_name(state(@agent))}
    </span>
    """
  end

  defp state(%{running?: true}), do: :running
  defp state(%{run: %{state: state}}) when state in [:paused, :failed], do: state
  defp state(_), do: :free

  defp state_name(:running), do: gettext("Running")
  defp state_name(:paused), do: gettext("Paused")
  defp state_name(:failed), do: gettext("Failed")
  defp state_name(:free), do: gettext("Not running")

  @doc """
  What happens to the work on an issue when it's stopped. `back_to` is the agent that gets it
  back because it passed the issue on, see `Agentboard.Issues.back_to/2`.
  """
  def after_stop(ref, nil) do
    gettext(
      "%{ref} is Ready again, with its notes and all changes. No agent takes it again by itself.",
      ref: ref
    )
  end

  def after_stop(ref, back_to) do
    gettext(
      "%{ref} goes back to %{name}, who passed it on, with its notes and all changes.",
      ref: ref,
      name: back_to.name
    )
  end

  @doc "The newest thing that an agent did, in one line."
  def newest(%{hidden?: true}), do: gettext("In a space that you can't see")
  def newest(%{run: %{state: state, reason: text}}) when state in [:paused, :failed], do: text
  def newest(%{step: %{text: text}}), do: text
  def newest(_), do: gettext("Nothing yet")

  attr :step, :any, required: true, doc: "from `Agentboard.Runs.doing/2`"

  @doc "What an agent does right now, in a line."
  def doing(assigns) do
    ~H"""
    <span :if={!@step}>{gettext("Starts")}</span>
    <span :if={@step}><b>{step_kind(@step.kind)}:</b> {@step.text}</span>
    """
  end

  attr :run, :map, required: true

  @doc "What a run is about, with a link to it."
  def about(assigns) do
    ~H"""
    <.link
      :if={@run.kind == :turn}
      class="link"
      navigate={AgentboardWeb.MeetingParts.meeting_path(@run.meeting)}
    >{gettext("The meeting “%{title}”", title: @run.meeting.title)}</.link>
    <.link
      :if={@run.issue && @run.kind != :turn}
      class="link"
      navigate={~p"/spaces/#{@run.space_id}/board/#{@run.issue.number}"}
    >{@run.issue.ref} {@run.issue.title}</.link>
    <.link
      :if={!@run.issue && @run.kind != :turn}
      class="link"
      navigate={chat_path(@run)}
    >{in_chat(@run)}</.link>
    """
  end

  # What someone asked it about a message is in the question.
  defp chat_path(%{question: %{chat_id: id, message_number: number}} = run),
    do: ~p"/spaces/#{run.space_id}/chats/#{id}?at=#{number}"

  defp chat_path(run),
    do: ~p"/spaces/#{run.space_id}/chats/#{run.chat_id}?at=#{run.message_number}"

  defp in_chat(%{question: %{chat: chat}}), do: gettext("A question in %{chat}", chat: chat.name)
  defp in_chat(%{kind: :listen, chat: chat}), do: gettext("Listens in %{chat}", chat: chat.name)
  defp in_chat(%{chat: chat}), do: gettext("A question in %{chat}", chat: chat.name)

  def step_kind(:thinking), do: gettext("Thinks")
  def step_kind(:read), do: gettext("Reads")
  def step_kind(:changed), do: gettext("Changes")
  def step_kind(:ran), do: gettext("Runs")
  def step_kind(:said), do: gettext("Says")
  def step_kind(:did), do: gettext("Does")

  @doc "Why no agent works in a space, or `nil`. See `Agentboard.Runs.readiness/2`."
  def not_ready(:ready), do: nil

  def not_ready(:no_runner),
    do:
      gettext(
        "Agents can't work now, because the program for them isn't ready. The server's terminal says why."
      )

  def not_ready(:no_sandbox),
    do:
      gettext(
        "Agents only answer in chats, because the sandbox for files and commands doesn't work on that computer."
      )

  def not_ready(:no_project),
    do: gettext("This space has no project for its agents yet. The README says how to add one.")

  @doc """
  Why an agent that has an issue isn't working on it right now. `crews` are the agent roles in
  its space, see `Agentboard.Spaces.agent_roles/2`.
  """
  def idle(agent, ready, run, crews) do
    crew = Enum.find(crews, &(&1.role.name == agent.job))

    cond do
      ready != :ready -> not_ready(ready)
      crew && crew.lacks -> PeopleParts.why_not(agent.job, crew.lacks)
      match?(%{state: state} when state in [:paused, :failed], run) -> run.reason
      crew && crew.full? -> PeopleParts.why_not(agent.job, :full)
      true -> gettext("%{name} starts in a moment.", name: agent.name)
    end
  end

  @doc "Why a test run or a merge doesn't happen right now, or `nil` while it does."
  def held_up(ready, _) when ready != :ready, do: not_ready(ready)

  def held_up(_, %{state: :failed, reason: reason}),
    do: gettext("It didn't work, and is tried again soon: %{reason}", reason: reason)

  def held_up(_, _), do: nil

  attr :used, :integer, required: true, doc: "in millionths of a dollar"
  attr :budget, :integer, required: true

  @doc "How much of some money is spent, also as a bar."
  def money_bar(assigns) do
    ~H"""
    <span class="d">{used(@used, @budget)}</span>
    <span class="bar"><i style={"width:#{min(100, div(@used * 100, max(@budget, 1)))}%"}></i></span>
    """
  end

  @doc "How much of some money is spent, in words."
  def used(used, budget),
    do: gettext("%{used} of %{budget}", used: dollars(used), budget: dollars(budget))

  attr :changes, :list, required: true

  @doc "What agents handed in, the newest first."
  def what_changed(assigns) do
    ~H"""
    <section :for={c <- Enum.reverse(@changes)} id={"change-#{c.id}"}>
      <h4>{gettext("What changed in version %{n}", n: c.version)}</h4>
      <p class="m">
        {gettext("Commit")} <code class="commit">{c.commit}</code>
        {gettext("on the branch")} <code>{c.branch}</code>
      </p>
      <p :if={c.merged} class="m">
        {gettext("In the project as")} <code class="commit">{c.merged}</code>
      </p>
      <details :for={f <- c.files} class="diff">
        <summary>
          <code>{f["path"]}</code>
          <span class="m">{lines(f)}</span>
        </summary>
        <pre :if={f["patch"] != ""} phx-no-format>{f["patch"]}</pre>
      </details>
      <p :if={length(c.paths) > length(c.files)} class="m">
        {ngettext("And 1 more file", "And %{count} more files", length(c.paths) - length(c.files))}
      </p>
    </section>
    """
  end

  defp lines(%{"added" => nil}), do: gettext("not text")
  defp lines(%{"added" => added, "removed" => removed}), do: "+#{added} −#{removed}"
end
