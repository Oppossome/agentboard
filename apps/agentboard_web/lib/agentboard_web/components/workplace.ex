defmodule AgentboardWeb.Workplace do
  @moduledoc "Parts that are about members and spaces, in the words of the guide."
  use Phoenix.Component
  use Gettext, backend: AgentboardWeb.Gettext

  @doc "Round is a person, square is an agent."
  attr :member, :map, required: true

  def face(assigns) do
    ~H"""
    <span class={["face", @member.kind]} aria-hidden="true">{initials(@member.name)}</span>
    """
  end

  # Two letters, or a letter and a number for coder-1 and coder-2.
  defp initials(name) do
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
      phx-update="ignore"
    >
      {Calendar.strftime(@at, "%Y-%m-%d %H:%M UTC")}
    </time>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".LocalTime">
      export default {
        mounted() {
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

  @doc "Asks once more before something that is hard to undo."
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :event, :string, required: true
  attr :member, :map, required: true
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
          phx-value-member={@member.id}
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
end
