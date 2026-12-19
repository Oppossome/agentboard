defmodule AgentboardWeb.MeetingParts do
  @moduledoc "How a meeting looks from outside: on its issue, in the chat it came from and in a list."
  use AgentboardWeb, :html

  def meeting_path(meeting), do: ~p"/spaces/#{meeting.space_id}/meetings/#{meeting.id}"

  @doc "Who called it, in words."
  def called(%{automation: automation}) when automation != nil,
    do: gettext("Called by an automation")

  def called(%{by: nil}), do: gettext("Called by an automation")
  def called(%{by: by}), do: gettext("Called by %{name}", name: by.name)

  attr :meeting, :map, required: true

  @doc "One that goes on, with a link to it."
  def meeting_now(assigns) do
    ~H"""
    <.link id={"meeting-#{@meeting.id}"} class="nowbox" navigate={meeting_path(@meeting)}>
      <b>{gettext("Meeting now: %{title}", title: @meeting.title)}<span class="pulse"></span></b>
      <span class="d">{called(@meeting)}</span>
    </.link>
    """
  end

  attr :meetings, :list, required: true

  @doc "What came of those that ended, the newest first."
  def meeting_results(assigns) do
    assigns = assign(assigns, :ended, for(%{state: :ended} = m <- assigns.meetings, do: m))

    ~H"""
    <section :if={@ended != []} class="meeting-results">
      <h4>{gettext("Meetings")}</h4>
      <div :for={m <- Enum.reverse(@ended)} id={"meeting-#{m.id}"} class="round">
        <.link class="link" navigate={meeting_path(m)}>{m.title}</.link>
        <.results meeting={m} />
      </div>
    </section>
    """
  end

  attr :meeting, :map, required: true

  @doc "Each point with its result."
  def results(assigns) do
    ~H"""
    <ul>
      <li :for={i <- @meeting.items}>
        {i["text"]} <b>{i["result"] || gettext("Not settled")}</b>
      </li>
    </ul>
    """
  end
end
