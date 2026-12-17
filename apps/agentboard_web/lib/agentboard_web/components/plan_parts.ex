defmodule AgentboardWeb.PlanParts do
  @moduledoc """
  What an agent proposes, in the panel of an issue and under a message in a chat, and the
  buttons to decide about it. Both pages pass their events to `decide/3`.
  """
  use AgentboardWeb, :html
  alias Agentboard.Plans

  attr :plan, :map, required: true
  attr :me, :string, required: true
  attr :may?, :boolean, required: true, doc: "whether whoever looks may decide"
  attr :workers, :list, required: true, doc: "who can do a part, as options"
  attr :again?, :boolean, default: false, doc: "whether someone says what has to change"
  attr :form, :map, default: nil

  @doc "A plan that waits for someone, or what became of it."
  def plan(assigns) do
    assigns =
      assign(assigns,
        open?: assigns.plan.state == :open and assigns.may?,
        names: Map.new(assigns.workers, fn {name, id} -> {id, name} end),
        parts: Enum.with_index(assigns.plan.parts, 1)
      )

    ~H"""
    <section id={"plan-#{@plan.id}"} class="box plan">
      <p class="m">{about(@plan, @me)}</p>
      <p :if={@plan.why != ""} class="said">{@plan.why}</p>
      <div :for={{part, n} <- @parts} id={"plan-#{@plan.id}-#{n}"} class="part">
        <div>
          <b>{n}. {part["title"]}</b>
          <span :if={part["kind"] != "feature"} class="chip">{kind(part["kind"])}</span>
          <span :if={part["priority"] != "normal"} class="chip">{priority(part["priority"])}</span>
          <span class="d">{order(part["after"])}</span>
          <details :if={part["text"] != "" || part["checklist"] != []}>
            <summary>{gettext("Read it")}</summary>
            <p class="said">{part["text"]}</p>
            <ul :if={part["checklist"] != []}>
              <li :for={item <- part["checklist"]}>{item}</li>
            </ul>
          </details>
        </div>
        <div :if={@open?} class="acts">
          <.pick
            id={"who-#{@plan.id}-#{n}"}
            event="plan-member"
            name={"who[#{@plan.id}][#{@plan.version}][#{n}]"}
            saved={part["member"]}
            options={[{gettext("Whoever is free"), ""} | @workers]}
            label={gettext("Who does %{title}", title: part["title"])}
          />
          <.button
            :if={length(@parts) > 1}
            id={"remove-#{@plan.id}-#{n}"}
            class="btn small"
            aria-label={gettext("Remove %{title}", title: part["title"])}
            phx-click="plan"
            phx-value-do="remove"
            phx-value-plan={@plan.id}
            phx-value-version={@plan.version}
            phx-value-part={n}
          >{gettext("Remove")}</.button>
        </div>
        <span :if={!@open? && part["member"]} class="d">
          {gettext("For %{name}", name: Map.get(@names, part["member"], gettext("someone who left")))}
        </span>
      </div>
      <div :if={@open? && !@again?} class="acts">
        <.button
          id={"approve-#{@plan.id}"}
          class="btn small primary"
          phx-click="plan"
          phx-value-do="approve"
          phx-value-plan={@plan.id}
          phx-value-version={@plan.version}
        >{ngettext("Make this issue", "Make these %{count} issues", length(@parts))}</.button>
        <.button
          :if={@plan.issue_id}
          id={"again-#{@plan.id}"}
          class="btn small"
          phx-click="plan-again"
          phx-value-on="true"
        >{gettext("Ask for changes")}</.button>
        <.button
          id={"decline-#{@plan.id}"}
          class="btn small"
          phx-click="plan"
          phx-value-do="decline"
          phx-value-plan={@plan.id}
          phx-value-version={@plan.version}
        >{if @plan.issue_id, do: gettext("Don't split it"), else: gettext("Don't make them")}</.button>
      </div>
      <p :if={@open? && !@plan.issue_id} class="m">
        {gettext("To change more, tell %{name} in the chat.", name: @plan.member.name)}
      </p>
      <.form
        :if={@open? && @again?}
        for={@form}
        id="again-form"
        class="stack"
        phx-change="typing"
        phx-submit="plan-again"
      >
        <input type="hidden" name="again[plan]" value={@plan.id} />
        <input type="hidden" name="again[version]" value={@plan.version} />
        <.input
          field={@form[:text]}
          type="textarea"
          rows="3"
          label={gettext("What has to be different?")}
          maxlength="2000"
          required
          phx-mounted={JS.focus()}
        />
        <div class="acts">
          <.button id="send-again" class="btn small primary">{gettext("Send it back")}</.button>
          <.button type="button" class="btn small" phx-click="plan-again" phx-value-on="false">{gettext(
            "Cancel"
          )}</.button>
        </div>
      </.form>
    </section>
    """
  end

  defp about(%{state: :open, to_id: me} = plan, me),
    do: gettext("A plan from %{name}. It waits for you.", name: plan.member.name)

  defp about(%{state: :open} = plan, _),
    do:
      gettext("A plan from %{name}. It waits for %{to}.",
        name: plan.member.name,
        to: plan.to.name
      )

  defp about(%{state: :approved} = plan, _),
    do:
      gettext("Planned by %{name}. %{by} put it on the board.",
        name: plan.member.name,
        by: plan.answered_by.name
      )

  defp about(%{state: :declined} = plan, _),
    do:
      gettext("Planned by %{name}. %{by} didn't want it.",
        name: plan.member.name,
        by: plan.answered_by.name
      )

  defp about(plan, _), do: gettext("%{name} makes a plan", name: plan.member.name)

  defp order([]), do: gettext("Can start now")

  defp order(numbers),
    do:
      ngettext("After %{list}", "After %{list}", length(numbers), list: Enum.join(numbers, ", "))

  @doc """
  Does what a button or a choice on a plan asks for. Returns `{:ok, text}` to show, or the
  error. `names` has the names of members by their id.
  """
  def decide(scope, %{"who" => who}, names) do
    [{id, versions}] = Map.to_list(who)
    [{version, parts}] = Map.to_list(versions)
    [{n, member}] = Map.to_list(parts)
    member = if member == "", do: nil, else: member

    with {:ok, _} <- Plans.change(scope, id, number(version), {:member, number(n), member}) do
      name = names[member]

      {:ok,
       if(name,
         do: gettext("%{name} gets that part", name: name),
         else: gettext("Whoever is free gets that part")
       )}
    end
  end

  def decide(scope, %{"do" => "remove"} = params, _) do
    with {:ok, _} <-
           Plans.change(scope, params["plan"], number(params["version"]), {
             :remove,
             number(params["part"])
           }),
         do: {:ok, gettext("Removed from the plan")}
  end

  def decide(scope, %{"do" => "approve"} = params, _) do
    with {:ok, plan} <- Plans.approve(scope, params["plan"], number(params["version"])) do
      {:ok,
       ngettext("1 issue is on the board", "%{count} issues are on the board", length(plan.parts))}
    end
  end

  def decide(scope, %{"do" => "decline"} = params, _) do
    with {:ok, plan} <- Plans.decline(scope, params["plan"], number(params["version"])) do
      {:ok,
       if(plan.issue_id,
         do: gettext("It stays one piece of work"),
         else: gettext("Nothing was made")
       )}
    end
  end

  def decide(scope, %{"again" => %{"plan" => id, "version" => version, "text" => text}}, _) do
    with {:ok, _} <- Plans.again(scope, id, number(version), text),
         do: {:ok, gettext("It makes a new plan now")}
  end

  # Something that isn't a number is no version that anyone saw.
  defp number(text) do
    case Integer.parse(text || "") do
      {n, ""} when n in 0..0x7FFFFFFF -> n
      _ -> 0
    end
  end
end
