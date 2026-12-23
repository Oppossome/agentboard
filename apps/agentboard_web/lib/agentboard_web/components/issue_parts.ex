defmodule AgentboardWeb.IssueParts do
  @moduledoc "How an issue looks: its card on the board, and what its panel and its page show."
  use AgentboardWeb, :html
  alias Agentboard.Workflow
  alias AgentboardWeb.{PeopleParts, QuestionParts, RunParts}

  attr :issue, :map, required: true
  attr :me, :string, required: true, doc: "the id of the member who looks"
  attr :type, :atom, required: true, doc: "the type of the stage it's in"
  attr :need, :any, required: true, doc: "from `need/4`"
  attr :sent_back, :boolean, required: true
  attr :skipped, :boolean, required: true
  attr :meeting, :boolean, default: false, doc: "whether there is a meeting about it"
  attr :open, :boolean, required: true
  attr :to, :string, required: true
  attr :waits, :list, default: [], doc: "the names of open issues that come first"
  attr :for_agents, :any, default: nil, doc: "the role that it's for, and why none starts on it"
  attr :parts, :any, default: nil, doc: "how many of its parts are done, and how many there are"
  attr :plan, :any, default: nil, doc: "one that is made, or waits for someone"
  attr :part_of, :string, default: nil, doc: "the name of the issue that it's a part of"
  attr :running?, :boolean, default: false, doc: "whether an agent works on it right now"
  attr :step, :any, default: nil, doc: "the newest line of what that agent does"

  @doc """
  An issue on the board: who has it and what it is, a line of facts, and along the bottom what
  happens or what is needed. Only what waits for whoever looks is yellow there.
  """
  def card(assigns) do
    %{issue: issue} = assigns

    member =
      if issue.waiting in [:review, :stuck],
        do: issue.reviewer,
        else: holder(issue) || next(issue)

    assigns = assign(assigns, member: member, done?: issue.finished_at != nil)

    ~H"""
    <.link
      id={"card-#{@issue.number}"}
      class={["card", @need && @need.mine? && "you", @done? && "over"]}
      patch={@to}
      aria-current={@open && "true"}
    >
      <span class="main">
        <span :if={@member} title={@member.name}><.face member={@member} /></span>
        <span :if={!@member} class="face none" aria-hidden="true">?</span>
        <span class="about">
          <span class="name1">
            <b>{@issue.title}</b>
            <span
              :if={@issue.priority != :normal && !@done?}
              class={["prio", @issue.priority in [:urgent, :high] && "warn1"]}
            >{priority(@issue.priority)}</span>
          </span>
          <span class="facts1">
            <span>{@issue.ref}</span>
            <span :if={@part_of}>{gettext("in %{ref}", ref: @part_of)}</span>
            <span :if={@member || !@done?}>{name(@member, @me)}</span>
            <span :if={@issue.kind != :feature && !@done?}>{kind(@issue.kind)}</span>
            <span :if={@parts && !@done?} title={gettext("Sub-issues that are done")}>
              {gettext("%{done}/%{all} done", done: elem(@parts, 0), all: elem(@parts, 1))}
            </span>
            <span :if={@issue.waiting == :review && !@need && @issue.version > 1}>
              {gettext("Version %{n}", n: @issue.version)}
            </span>
          </span>
          <%= cond do %>
            <% @issue.dropped -> %>
              <span class="chip">{gettext("Won't be done")}</span>
            <% @plan && @plan.state == :asked -> %>
              <span class="chip">{gettext("Plan is made")}</span>
            <% @meeting -> %>
              <span class="chip">{gettext("In a meeting")}</span>
            <% @issue.waiting == :tests -> %>
              <span class="chip">{gettext("Tests run")}</span>
            <% @issue.waiting == :merge -> %>
              <span class="chip ok">{gettext("Merging")}</span>
            <% @need || waits?(assigns) || match?({_, :full}, @for_agents) -> %>
            <% match?({_, why} when why != nil, @for_agents) -> %>
              <span class="chip warn">{PeopleParts.why_not(
                elem(@for_agents, 0),
                elem(@for_agents, 1)
              )}</span>
            <% @type == :work && @sent_back -> %>
              <span class="chip warn">{gettext("Sent back")}</span>
            <% @skipped -> %>
              <span class="chip warn">{gettext("Review skipped")}</span>
            <% true -> %>
          <% end %>
        </span>
      </span>
      <%= cond do %>
        <% @need -> %>
          <span class={["need", @need.mine? && "mine"]}>
            <strong>{for_whom(@need)}</strong> {@need.what}
          </span>
        <% @running? -> %>
          <span class="live">
            <span class="pulse" role="img" aria-label={gettext("Running now")}></span>
            <span class="what"><RunParts.doing step={@step} /></span>
          </span>
        <% waits?(assigns) -> %>
          <span class="need">{waits_for(@waits)}</span>
        <% match?({_, :full}, @for_agents) -> %>
          <span class="need">{gettext("Waits for %{role}", role: elem(@for_agents, 0))}</span>
        <% true -> %>
      <% end %>
    </.link>
    """
  end

  defp waits?(%{type: type, waits: waits}), do: type == :wait and waits != []

  defp name(nil, _), do: gettext("Nobody yet")
  defp name(%{id: me}, me), do: gettext("You")
  defp name(member, _), do: member.name

  defp for_whom(%{mine?: true}), do: gettext("For you")
  defp for_whom(%{to: nil}), do: gettext("Nobody here can do this yet")
  defp for_whom(%{to: to}), do: gettext("For %{name}", name: to.name)

  @doc """
  What an issue needs from a person, or `nil`. `to` is who it's for, if anyone, and `mine?`
  whether that is `me`. `asking` are the questions that its work waits for.
  """
  def need(issue, plan, asking, me) do
    question = Enum.find(asking, List.first(asking), &(&1.to_id == me))

    case {issue, plan} do
      {%{finished_at: at}, _} when at != nil -> nil
      {_, %{state: :open}} -> needs(plan.to, gettext("Approve the plan"), me)
      _ -> check(issue, me) || (question && needs(question.to, QuestionParts.asks(question), me))
    end
  end

  defp check(issue, me) do
    cond do
      not needs_person?(issue) -> nil
      issue.waiting == :stuck -> needs(issue.reviewer, gettext("It failed too often"), me)
      true -> needs(issue.reviewer, gettext("Review version %{n}", n: issue.version), me)
    end
  end

  defp needs(to, what, me), do: %{to: to, what: what, mine?: to != nil and to.id == me}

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
