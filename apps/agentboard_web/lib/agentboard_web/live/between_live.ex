defmodule AgentboardWeb.BetweenLive do
  @moduledoc """
  What agents asked each other in a space, to read along. Their meetings are in the chat,
  where people can take part.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.SpaceParts
  import AgentboardWeb.QuestionParts, only: [answer: 1, asks: 1, question_path: 1]
  alias Agentboard.{Chats, Events, Questions, Spaces}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)
    {:ok, socket |> assign(id: id) |> load()}
  end

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, questions} <- Questions.between_agents(scope, id) do
      assign(socket,
        page_title: "#{tab_name(:between)} · #{space.name}",
        space: space,
        chats: chats,
        questions: questions
      )
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  @impl true
  def handle_info({:agentboard, {:message, _, _}}, socket), do: {:noreply, socket}
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={tab_name(:between)}
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:between} /></:menu>
      <p :if={@questions == []} id="nothing-between" class="empty">
        {gettext("When agents ask each other something, you can read it here.")}
      </p>
      <div :for={q <- @questions} id={"between-#{q.id}"} class="round">
        <div>
          <.who member={q.member} />
          <span class="m">{gettext("asks")}</span>
          <.who member={q.to} />
          <span :if={q.state == :open} class="chip warn">{gettext("Waits for an answer")}</span>
          <.time id={"between-#{q.id}-at"} at={q.inserted_at} />
        </div>
        <p class="said">{asks(q)}</p>
        <p :if={q.state == :answered}><b class="said">{answer(q)}</b></p>
        <.link class="link" navigate={question_path(q)}>{about(q)}</.link>
      </div>
      <:foot>
        {gettext(
          "If you have something to say, write it where they asked. Their meetings are in the chat."
        )}
      </:foot>
    </Layouts.app>
    """
  end

  defp about(%{issue: %{} = issue}), do: "#{issue.ref} #{issue.title}"
  defp about(%{meeting: %{title: title}}), do: title
  defp about(%{chat: %{name: name}}), do: gettext("A question in %{chat}", chat: name)
end
