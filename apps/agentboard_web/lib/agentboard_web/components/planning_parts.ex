defmodule AgentboardWeb.PlanningParts do
  @moduledoc "What an issue says and what it waits for, in its panel and on its page."
  use AgentboardWeb, :html
  import AgentboardWeb.IssueParts, only: [holder: 1, maybe_who: 1]
  alias Agentboard.Issues

  attr :form, :map, required: true

  @doc "The words of an issue, to change them."
  def edit_form(assigns) do
    ~H"""
    <.form for={@form} id="edit-form" class="stack" phx-change="typing" phx-submit="edit">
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
        rows="6"
        label={gettext("Anything they should know?")}
      />
      <.checklist_input form={@form} />
      <div class="acts">
        <.button id="save-issue" class="btn small primary">{gettext("Save")}</.button>
        <.button type="button" class="btn small" phx-click="editing" phx-value-on="false">{gettext(
          "Cancel"
        )}</.button>
      </div>
    </.form>
    """
  end

  attr :form, :map, required: true

  def checklist_input(assigns) do
    ~H"""
    <div>
      <.input
        field={@form[:checklist]}
        type="textarea"
        rows="3"
        label={gettext("It's done when")}
      />
      <span class="d">{gettext("One line for each thing that someone can check")}</span>
    </div>
    """
  end

  @doc "The lines of a text, as a checklist."
  def lines(nil), do: []

  def lines(text),
    do: text |> String.split("\n") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  attr :issue, :map, required: true
  attr :may?, :boolean, required: true

  def checklist(assigns) do
    ~H"""
    <section :if={@issue.checklist != []} id="checklist">
      <h4>{gettext("It's done when")}</h4>
      <div :for={{item, n} <- Enum.with_index(@issue.checklist, 1)} class="tick">
        <.switch
          id={"tick-#{n}"}
          event="tick"
          on={item["done"]}
          label={item["text"]}
          disabled={!@may? || @issue.finished_at != nil}
          about={{"item", item["text"]}}
        />
        <label for={"tick-#{n}-choice"} class="said">{item["text"]}</label>
      </div>
    </section>
    """
  end

  attr :space, :map, required: true
  attr :parts, :list, required: true
  attr :types, :map, required: true, doc: "the name of each stage, by its id"
  attr :issue, :map, required: true

  @doc "The sub-issues that an agent split off. They are never all of the work."
  def parts(assigns) do
    ~H"""
    <section :if={@parts != []} id="parts">
      <h4>{gettext("Sub-issues")}</h4>
      <.other :for={p <- @parts} issue={p} space={@space} types={@types}>
        <.maybe_who member={holder(p) || p.for} />
      </.other>
      <p :if={!@issue.finished_at} class="m">
        {if holder(@issue),
          do:
            gettext("When all of them have ended, %{name} goes on with the rest.",
              name: holder(@issue).name
            ),
          else:
            gettext("When all of them have ended, it's Ready again, because they aren't all of it.")}
      </p>
    </section>
    """
  end

  attr :space, :map, required: true
  attr :issues, :list, required: true
  attr :types, :map, required: true, doc: "the name of each stage, by its id"

  @doc "What an approved plan made of an issue, which ended then."
  def split(assigns) do
    ~H"""
    <section :if={@issues != []} id="split-into">
      <h4>{gettext("Split up")}</h4>
      <p class="m">
        {gettext("Its work is in these issues now, which come after each other as the plan said.")}
      </p>
      <.other :for={i <- @issues} issue={i} space={@space} types={@types}>
        <.maybe_who member={holder(i) || i.for} />
      </.other>
    </section>
    """
  end

  attr :space, :map, required: true
  attr :issue, :map, required: true
  attr :first, :list, required: true
  attr :later, :list, required: true
  attr :types, :map, required: true
  attr :others, :list, required: true, doc: "what it could come after, as options"
  attr :may?, :boolean, required: true

  def comes_after(assigns) do
    ~H"""
    <section :if={@first != [] || @later != [] || (@may? && @others != [])} id="comes-after">
      <h4>
        {if @first == [] && (!@may? || @others == []),
          do: gettext("Comes before"),
          else: gettext("Comes after")}
      </h4>
      <.other :for={i <- @first} issue={i} space={@space} types={@types}>
        <.button
          :if={@may?}
          id={"not-after-#{i.number}"}
          class="btn small"
          aria-label={gettext("It doesn't come after %{ref}", ref: i.ref)}
          phx-click="not-after"
          phx-value-other={i.id}
        >{gettext("Remove")}</.button>
      </.other>
      <.pick
        :if={@may? && @others != []}
        id="after"
        event="after"
        name="other"
        saved=""
        options={[{gettext("Add an issue that has to be done first…"), ""} | @others]}
        label={gettext("Comes after")}
      />
      <p :if={@later != []} class="m">
        <span :if={@first != [] || (@may? && @others != [])}>{gettext("Before")}</span>
        <.link
          :for={i <- @later}
          class="link"
          patch={~p"/spaces/#{@space.id}/board/#{i.number}"}
        >{i.ref}</.link>
      </p>
    </section>
    """
  end

  attr :space, :map, required: true
  attr :issue, :map, required: true
  attr :types, :map, required: true
  slot :inner_block, required: true

  # Another issue, with where it is.
  defp other(assigns) do
    ~H"""
    <div id={"other-#{@issue.number}"} class="line other">
      <span>
        <.link class="link" patch={~p"/spaces/#{@space.id}/board/#{@issue.number}"}>{@issue.title}</.link>
        <span class="d">{@issue.ref}, {stage_of(@issue, @types)}</span>
      </span>
      {render_slot(@inner_block)}
    </div>
    """
  end

  defp stage_of(%{dropped: reason}, _) when reason != nil, do: gettext("won't be done")
  defp stage_of(issue, types), do: Map.get(types, issue.stage, issue.stage)

  attr :open?, :boolean, required: true
  attr :form, :map, required: true
  attr :parts?, :boolean, required: true

  def dropping(assigns) do
    ~H"""
    <div :if={!@open?} class="acts">
      <.button id="dropping" class="btn small" phx-click="dropping" phx-value-on="true">{gettext(
        "Won't do it…"
      )}</.button>
    </div>
    <.form
      :if={@open?}
      for={@form}
      id="drop-form"
      class="box risk stack"
      phx-change="typing"
      phx-submit="drop"
    >
      <b>{gettext("Will nobody do this?")}</b>
      <p>
        {if @parts?,
          do:
            gettext(
              "It goes to Done with your reason, and so do its open parts. Others don't wait for it any more."
            ),
          else: gettext("It goes to Done with your reason. Others don't wait for it any more.")}
      </p>
      <.input
        field={@form[:reason]}
        label={gettext("Why?")}
        autocomplete="off"
        maxlength="1000"
        required
        phx-mounted={JS.focus()}
      />
      <div class="acts">
        <button id="drop" class="btn small danger">{gettext("Nobody will do it")}</button>
        <.button type="button" class="btn small" phx-click="dropping" phx-value-on="false">{gettext(
          "Cancel"
        )}</.button>
      </div>
    </.form>
    """
  end
end
