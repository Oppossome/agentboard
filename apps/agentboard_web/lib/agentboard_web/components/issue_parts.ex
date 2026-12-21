defmodule AgentboardWeb.IssueParts do
  @moduledoc "How an issue looks: its card on the board, and what its panel and its page show."
  use AgentboardWeb, :html
  alias Agentboard.Workflow
  alias AgentboardWeb.{PeopleParts, RunParts}

  attr :issue, :map, required: true
  attr :type, :atom, required: true, doc: "the type of the stage it's in"
  attr :sent_back, :boolean, required: true
  attr :skipped, :boolean, required: true
  attr :asking, :boolean, default: false, doc: "whether the work waits for a person's answer"
  attr :meeting, :boolean, default: false, doc: "whether there is a meeting about it"
  attr :open, :boolean, required: true
  attr :to, :string, required: true
  attr :waits, :list, default: [], doc: "the names of open issues that come first"
  attr :for_agents, :any, default: nil, doc: "the role that it's for, and why none starts on it"
  attr :parts, :any, default: nil, doc: "how many of its parts are done, and how many there are"
  attr :plan, :atom, default: nil, doc: "whether a plan is made, or waits for someone"
  attr :under, :string, default: nil, doc: "what it's a part of, or its epic"

  def card(assigns) do
    ~H"""
    <.link
      id={"card-#{@issue.number}"}
      class={["card", (needs_person?(@issue) || @asking || @plan == :open) && "you"]}
      patch={@to}
      aria-current={@open && "true"}
    >
      <span class="top"><span>{@issue.ref}</span><span>{kind(@issue.kind)}</span></span>
      <b>{@issue.title}</b>
      <span :if={@under} class="inepic">{@under}</span>
      <span class="end">
        <.maybe_who member={
          if @issue.waiting in [:review, :stuck],
            do: @issue.reviewer,
            else: holder(@issue) || next(@issue)
        } />
        <span :if={@parts} class="m">
          {gettext("%{done}/%{all} parts", done: elem(@parts, 0), all: elem(@parts, 1))}
        </span>
        <span
          :if={@issue.priority != :normal && !@issue.finished_at}
          class={["chip", @issue.priority in [:urgent, :high] && "warn"]}
        >{priority(@issue.priority)}</span>
        <%= cond do %>
          <% @issue.dropped -> %>
            <span class="chip">{gettext("Won't be done")}</span>
          <% @plan == :open -> %>
            <span class="chip warn">{gettext("Plan to approve")}</span>
          <% @plan == :asked -> %>
            <span class="chip">{gettext("Plan is made")}</span>
          <% @meeting -> %>
            <span class="chip">{gettext("In a meeting")}</span>
          <% @issue.waiting == :stuck -> %>
            <span class="chip warn">{gettext("Failed too often")}</span>
          <% @issue.waiting == :tests -> %>
            <span class="chip">{gettext("Tests run")}</span>
          <% @issue.waiting == :merge -> %>
            <span class="chip ok">{gettext("Merging")}</span>
          <% @issue.waiting && !needs_person?(@issue) -> %>
            <span :if={@issue.version > 1} class="m">
              {gettext("Version %{n}", n: @issue.version)}
            </span>
            <span class="chip">{gettext("Agent reviews")}</span>
          <% @issue.waiting -> %>
            <span :if={@issue.version > 1} class="m">
              {gettext("Version %{n}", n: @issue.version)}
            </span>
            <span class="chip warn">{gettext("Needs a person")}</span>
          <% @asking -> %>
            <span class="chip warn">{gettext("Needs an answer")}</span>
          <% @type == :wait && @waits != [] -> %>
            <span class="chip">{waits_for(@waits)}</span>
          <% match?({_, :full}, @for_agents) -> %>
            <span class="chip">{gettext("Waits for %{role}", role: elem(@for_agents, 0))}</span>
          <% match?({_, why} when why != nil, @for_agents) -> %>
            <span class="chip warn">{PeopleParts.why_not(elem(@for_agents, 0), elem(@for_agents, 1))}</span>
          <% @type == :work && @sent_back -> %>
            <span class="chip warn">{gettext("Sent back")}</span>
          <% @skipped -> %>
            <span class="chip warn">{gettext("Review skipped")}</span>
          <% true -> %>
        <% end %>
      </span>
    </.link>
    """
  end

  @doc "Whether it waits for a person, and not for an agent or the program."
  def needs_person?(%{waiting: waiting, reviewer: reviewer}),
    do: waiting in [:review, :stuck] and not match?(%{kind: :agent}, reviewer)

  def holder(%{claim: %{member: member}}), do: member
  def holder(_), do: nil

  # Who gets it once it doesn't wait any more.
  defp next(%{finished_at: nil, for: %Agentboard.Members.Member{} = member}), do: member
  defp next(_), do: nil

  @doc "The first few issues that one waits for."
  def waits_for([a, b, _ | _] = all),
    do: gettext("Waits for %{some} and %{n} more", some: "#{a}, #{b}", n: length(all) - 2)

  def waits_for(some), do: gettext("Waits for %{some}", some: Enum.join(some, ", "))

  attr :member, :map, required: true

  def maybe_who(assigns) do
    ~H"""
    <.who :if={@member} member={@member} />
    <span :if={!@member} class="m">{gettext("Nobody yet")}</span>
    """
  end

  attr :issue, :map, required: true
  attr :workflow, :map, required: true
  attr :kinds, :list, required: true, doc: "what the workflow takes it for"

  @doc "The stages this issue goes through, and where it is."
  def track(assigns) do
    %{issue: issue, workflow: flow} = assigns
    here = Enum.find_index(flow.stages, &(&1.id == issue.stage))
    checked = MapSet.new(issue.results, & &1.stage)
    coming = if issue.finished_at, do: [], else: coming(flow, issue, assigns.kinds)

    stages =
      for {s, i} <- Enum.with_index(flow.stages),
          i == here or s.type != :check or s.id in checked or s.id in coming do
        past? = i < here and (s.type != :check or s.id in checked)
        {s, if(i == here, do: "here", else: past? && "past")}
      end

    assigns = assign(assigns, :stages, stages)

    ~H"""
    <ol class="track" aria-label={gettext("Workflow")}>
      <li :for={{s, state} <- @stages} class={state} aria-current={state == "here" && "step"}>
        {s.name}
      </li>
    </ol>
    """
  end

  # If everything passes from here on.
  defp coming(flow, issue, kinds) do
    stage = Workflow.stage(flow, issue.stage)
    stage = if stage.type == :wait, do: Workflow.first_work(flow), else: stage
    flow |> Workflow.path(stage, kinds) |> Enum.map(& &1.id)
  end

  attr :results, :list, required: true

  def rounds(assigns) do
    ~H"""
    <section :if={@results != []} id="results">
      <h4>{gettext("Reviews")}</h4>
      <div :for={r <- Enum.reverse(@results)} id={"result-#{r.id}"} class="round">
        <div>
          <.who :if={r.member} member={r.member} />
          <b :if={r.how == :tests}>{gettext("Tests")}</b>
          <b :if={r.how == :merge}>{gettext("Merge")}</b>
          <span class={["chip", if(r.passed, do: "ok", else: "warn")]}>{outcome(r)}</span>
          <span class="d">
            {gettext("%{stage}, version %{n}", stage: r.stage_name, n: r.version)},
            <.time id={"result-#{r.id}-at"} at={r.inserted_at} />
            <code :if={r.commit} title={r.commit}>{RunParts.short_commit(r.commit)}</code>
          </span>
        </div>
        <.problems list={r.problems} />
        <p :if={r.skipped} class="said">{r.reason}</p>
        <p :if={r.summary} class="said">{r.summary}</p>
      </div>
    </section>
    """
  end

  defp outcome(%{passed: true}), do: gettext("Passed")
  defp outcome(%{skipped: true}), do: gettext("Skipped")
  defp outcome(_), do: gettext("Sent back")

  attr :list, :list, required: true

  def problems(assigns) do
    ~H"""
    <ul :if={@list != []}>
      <li :for={problem <- @list} class="said">{problem}</li>
    </ul>
    """
  end
end
