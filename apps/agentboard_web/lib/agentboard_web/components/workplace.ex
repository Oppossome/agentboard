defmodule AgentboardWeb.Workplace do
  @moduledoc "Parts that are about members and spaces, in the words of the guide."
  use Phoenix.Component
  use Gettext, backend: AgentboardWeb.Gettext

  @doc "Round is a person, square is an agent. What nobody did was agentboard itself."
  attr :member, :any, required: true

  def face(%{member: nil} = assigns) do
    ~H"""
    <span class="face program" aria-hidden="true">ab</span>
    """
  end

  def face(assigns) do
    ~H"""
    <span class={["face", @member.kind]} aria-hidden="true">{initials(@member.name)}</span>
    """
  end

  @doc "Two letters, or a letter and a number for coder-1 and coder-2."
  def initials(name) do
    if name =~ ~r/\d$/,
      do: String.first(name) <> String.last(name),
      else: String.slice(name, 0, 2)
  end

  attr :member, :map, required: true

  def who(assigns) do
    ~H"""
    <span class="who"><.face member={@member} />{@member.name}</span>
    """
  end

  @doc "One line in the menu."
  attr :id, :string, required: true
  attr :current, :boolean, default: false
  attr :num, :integer, default: 0
  attr :rest, :global, include: ~w(patch navigate)
  slot :inner_block, required: true

  def nav(assigns) do
    ~H"""
    <.link id={@id} class="nav" aria-current={@current && "page"} {@rest}>
      <span>{render_slot(@inner_block)}</span>
      <span :if={@num > 0} class="num">{count(@num)}</span>
    </.link>
    """
  end

  @doc "A number beside something. A large one is cut short."
  def count(n) when n > 99, do: "99+"
  def count(n), do: to_string(n)

  @doc "A moment, in the reader's own time zone once the page is ready."
  attr :id, :string, required: true
  attr :at, DateTime, required: true

  def time(assigns) do
    ~H"""
    <time
      id={@id}
      class="m"
      datetime={DateTime.to_iso8601(@at)}
      phx-hook=".LocalTime"
    >
      {Calendar.strftime(@at, "%Y-%m-%d %H:%M UTC")}
    </time>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".LocalTime">
      export default {
        mounted() {
          this.show()
        },
        updated() {
          this.show()
        },
        show() {
          const at = new Date(this.el.dateTime), today = at.toDateString() === new Date().toDateString()
          const time = {hour: "2-digit", minute: "2-digit"}
          this.el.textContent = today
            ? at.toLocaleTimeString([], time)
            : at.toLocaleString([], {...time, day: "numeric", month: "short", year: "numeric"})
        }
      }
    </script>
    """
  end

  @doc """
  A choice that is saved at once. A browser holds on to what was chosen while the
  cursor is there, also if the server refused it. `put_back/1` shows what is saved.
  """
  attr :id, :string, required: true
  attr :event, :string, required: true
  attr :name, :string, required: true
  attr :saved, :any, required: true
  attr :options, :list, required: true
  attr :label, :string, required: true
  attr :class, :any, default: nil
  attr :disabled, :boolean, default: false

  def pick(assigns) do
    ~H"""
    <form id={@id} phx-change={@event}>
      <select
        id={"#{@id}-choice"}
        name={@name}
        class={["sel", @class]}
        aria-label={@label}
        disabled={@disabled}
        phx-hook=".Saved"
        data-saved={to_string(@saved)}
      >
        {Phoenix.HTML.Form.options_for_select(@options, to_string(@saved))}
      </select>
    </form>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Saved">
      export default {
        mounted() {
          this.handleEvent("put-back", () => this.putBack())
        },
        updated() {
          this.putBack()
        },
        putBack() {
          const {el} = this, {saved} = el.dataset
          if (el.type === "checkbox") el.checked = saved === "true"
          else if (el.value !== saved) el.value = saved
        }
      }
    </script>
    """
  end

  @doc "Shows what is saved again in every `pick/1` and `switch/1`, after a refusal."
  def put_back(socket), do: Phoenix.LiveView.push_event(socket, "put-back", %{})

  @doc "Says that something wasn't done, and shows what is saved."
  def refused(socket, text \\ nil) do
    text = text || gettext("That didn't work. Try again.")
    socket |> put_back() |> Phoenix.LiveView.put_flash(:error, text)
  end

  @doc "Like `pick/1`, for something that is on or off."
  attr :id, :string, required: true
  attr :event, :string, required: true
  attr :on, :boolean, required: true
  attr :label, :string, required: true
  attr :disabled, :boolean, default: false
  attr :about, :any, required: true, doc: "the name and value that say which one it is"

  def switch(assigns) do
    ~H"""
    <form id={@id} phx-change={@event}>
      <input type="hidden" name={elem(@about, 0)} value={elem(@about, 1)} />
      <input type="hidden" name="on" value="false" />
      <input
        id={"#{@id}-choice"}
        type="checkbox"
        name="on"
        value="true"
        checked={@on}
        aria-label={@label}
        disabled={@disabled}
        phx-hook=".Saved"
        data-saved={to_string(@on)}
      />
    </form>
    """
  end

  attr :id, :string, required: true, doc: "also the event, which gets `by` as 1 or -1"
  attr :at, :integer, required: true
  attr :least, :integer, default: 0
  attr :most, :any, default: :infinity
  attr :may?, :boolean, required: true
  slot :inner_block, required: true

  @doc "A number that goes up and down, one step at a time."
  def amount(assigns) do
    ~H"""
    <div class="num">
      <button
        id={"#{@id}-less"}
        type="button"
        phx-click={@id}
        phx-value-by="-1"
        aria-label={gettext("Less")}
        disabled={!@may? or @at == @least}
      >−</button>
      <output id={@id}>{render_slot(@inner_block)}</output>
      <button
        id={"#{@id}-more"}
        type="button"
        phx-click={@id}
        phx-value-by="1"
        aria-label={gettext("More")}
        disabled={!@may? or @at == @most}
      >+</button>
    </div>
    """
  end

  # What it's about can't be called value: a browser sends the value of the button as that.
  @doc "Asks once more before something that is hard to undo."
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :event, :string, required: true
  attr :member, :map, default: nil
  attr :about, :string, default: nil, doc: "what else the event needs to know"
  attr :yes, :string, required: true
  slot :inner_block, required: true

  def confirm(assigns) do
    ~H"""
    <div id={@id} class="box risk" role="alertdialog" aria-label={@title}>
      <b>{@title}</b>
      <p>{render_slot(@inner_block)}</p>
      <div class="acts">
        <button
          type="button"
          class="btn small danger"
          phx-click={@event}
          phx-value-member={@member && @member.id}
          phx-value-about={@about}
        >
          {@yes}
        </button>
        <button type="button" class="btn small" phx-click="sure">{gettext("Cancel")}</button>
      </div>
    </div>
    """
  end

  def works_in(%{spaces: []}, nowhere), do: nowhere
  def works_in(%{spaces: spaces}, _nowhere), do: Enum.map_join(spaces, ", ", & &1.name)

  @doc "Who can join, in words. Also takes the text that is stored in an event."
  def access(access) when access in [:open, "open"], do: gettext("Open")
  def access(access) when access in [:by_request, "by_request"], do: gettext("By request")
  def access(access) when access in [:private, "private"], do: gettext("Private")

  def access_options, do: for(a <- [:open, :by_request, :private], do: {access(a), a})

  @doc "The name of a role. Those that aren't built in keep the name they were given."
  def role("Member"), do: gettext("Member")
  def role("Maintainer"), do: gettext("Maintainer")
  def role("Lead"), do: gettext("Lead")
  def role("Agent"), do: gettext("Agent")
  def role(name), do: name

  @doc "What a permission allows, in words."
  def permission(:work), do: gettext("Work on issues")
  def permission(:post), do: gettext("Write in chats")
  def permission(:review), do: gettext("Review the work of others")
  def permission(:files), do: gettext("Change files, in a copy of the project")
  def permission(:commands), do: gettext("Run commands, in a copy of the project")
  def permission(:call_meetings), do: gettext("Call meetings")
  def permission(:propose), do: gettext("Propose issues, for a person to approve")
  def permission(:speak_up), do: gettext("Speak up in chats without being asked")

  def permission(:delegate),
    do: gettext("Pass its issue to another role, or split off sub-issues")

  def permission(:arrange_chats), do: gettext("Start, rename and archive chats")
  def permission(:take_back), do: gettext("Take an issue back from someone")
  def permission(:manage_members), do: gettext("Bring people in and remove them")
  def permission(:manage_roles), do: gettext("Give roles, and change what they allow")
  def permission(:change_workflow), do: gettext("Change the workflow")
  def permission(:change_settings), do: gettext("Change the rules")
  def permission(:keep_knowledge), do: gettext("Accept, change and sort knowledge")

  def permission(:manage_artifacts),
    do: gettext("Remove artifacts, or go back to an older version")

  def permission(:skip_review), do: gettext("Finish work without a review, with a reason")

  @doc "A kind of work, in words. Also takes the text that is stored in an event."
  def kind(kind) when is_atom(kind), do: kind(to_string(kind))
  def kind("feature"), do: gettext("Feature")
  def kind("chore"), do: gettext("Chore")
  def kind("data"), do: gettext("Data")
  def kind("security"), do: gettext("Security")

  @doc "How urgent an issue is, in words. Also takes the text that is stored in an event."
  def priority(priority) when is_atom(priority), do: priority(to_string(priority))
  def priority("urgent"), do: gettext("Urgent")
  def priority("high"), do: gettext("High")
  def priority("normal"), do: gettext("Normal")
  def priority("low"), do: gettext("Low")

  def priority_options,
    do: for(p <- Agentboard.Issues.Issue.priorities(), do: {priority(p), p})

  def kind_options, do: for(k <- Agentboard.Workflow.kinds(), do: {kind(k), k})
end
