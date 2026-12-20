defmodule AgentboardWeb.InboxLive do
  @moduledoc """
  What needs you, from all your spaces: questions and plans, issues to decide about, meetings, who asks to join,
  what happened to your issues and who mentions you. Also what you asked or passed on, until you
  have seen how it ended. What is here comes with the rail, see
  `AgentboardWeb.Auth`.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.InboxParts
  import AgentboardWeb.KnowledgeParts, only: [entry_path: 1]
  import AgentboardWeb.MeetingParts, only: [meeting_path: 1, results: 1]
  import AgentboardWeb.QuestionParts, only: [answer: 1, asked_about: 1, asks: 1, question_path: 1]
  alias Agentboard.{Issues, Meetings, Questions, Spaces}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, gettext("Inbox"))}
  end

  # The menu links to this page, so the address can change without a new page.
  @impl true
  def handle_params(params, _uri, socket) do
    part = if params["show"] in ["asked" | parts()], do: params["show"], else: "all"
    {:noreply, assign(socket, :part, part)}
  end

  @impl true
  def handle_event("let-in", %{"space" => space_id, "member" => member_id}, socket) do
    socket =
      case Spaces.let_in(socket.assigns.current_scope, space_id, member_id) do
        {:ok, member} -> put_flash(socket, :info, gettext("%{name} is in now", name: member.name))
        {:error, _} -> put_flash(socket, :error, gettext("That isn't waiting any more."))
      end

    {:noreply, socket}
  end

  def handle_event("close", %{"notice" => id}, socket) do
    Issues.close_notice(socket.assigns.current_scope, id)
    {:noreply, socket}
  end

  def handle_event("close", %{"answer" => id}, socket) do
    Questions.close(socket.assigns.current_scope, id)
    {:noreply, socket}
  end

  def handle_event("close", %{"minutes" => id}, socket) do
    Meetings.close(socket.assigns.current_scope, id)
    {:noreply, socket}
  end

  def handle_event("send-minutes", %{"meeting" => id}, socket) do
    socket =
      case Meetings.answer(socket.assigns.current_scope, id, :minutes) do
        {:ok, _} ->
          put_flash(socket, :info, gettext("They go on without you, and you get the minutes"))

        {:error, _} ->
          put_flash(socket, :error, gettext("That meeting is over."))
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    inbox = assigns.rail.inbox
    shown = only(inbox, assigns.part)

    assigns =
      assigns
      |> assign(shown)
      |> assign(
        count: size(inbox),
        empty?: assigns.part != "asked" and Enum.all?(shown, &(elem(&1, 1) == [])),
        invited: for(%{state: :open} = m <- shown.meetings, do: m),
        minutes: for(%{state: :ended} = m <- shown.meetings, do: m)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:inbox}
      title={@page_title}
    >
      <:menu><.inbox_menu inbox={@rail.inbox} asked={@rail.asked} part={@part} /></:menu>

      <p :if={@empty?} id="inbox-empty" class="empty">{gettext("Nothing needs you here.")}</p>
      <.waits :if={@part == "asked"} asked={@rail.asked} none?={@answers == []} />
      <h4 :if={
        @questions != [] || @plans != [] || @requests != [] || @reviews != [] || @invited != [] ||
          @knowledge != []
      }>
        {gettext("Someone is waiting")}
      </h4>
      <.link
        :for={q <- @questions}
        id={"question-#{q.id}"}
        class="row"
        navigate={question_path(q)}
      >
        <.face member={q.member} />
        <span>
          <b class="one">{asks(q)}</b>
          <span class="d">{asked_about(q)}</span>
        </span>
        <span class="m">{gettext("Decide")}</span>
      </.link>
      <div :for={m <- @invited} id={"invited-#{m.id}"} class="line">
        <span>
          <.link class="link" navigate={meeting_path(m)}>{m.title}</.link>
          <span class="d">
            {meeting_in(m)}
          </span>
        </span>
        <.button class="btn small primary" navigate={meeting_path(m)}>{gettext("Go to it")}</.button>
        <.button class="btn small" phx-click="send-minutes" phx-value-meeting={m.id}>{gettext(
          "Send me the minutes"
        )}</.button>
      </div>
      <.link
        :for={p <- @plans}
        id={"plan-#{p.id}"}
        class="row"
        navigate={plan_path(p)}
      >
        <.face member={p.member} />
        <span>
          <b class="one">{plan_title(p)}</b>
          <span class="d">{proposes(p)}</span>
        </span>
        <span class="m">{gettext("Decide")}</span>
      </.link>
      <.link
        :for={i <- @reviews}
        id={"review-#{i.id}"}
        class="row"
        navigate={~p"/spaces/#{i.space_id}/board/#{i.number}"}
      >
        <.face :if={i.claim} member={i.claim.member} />
        <span>
          <b>{i.title}</b>
          <span class="d">{needs_check(i)}</span>
        </span>
        <span class="m">{if i.waiting == :stuck || !i.reviewer_id,
          do: gettext("Decide"),
          else: gettext("Review")}</span>
      </.link>
      <.link
        :for={e <- @knowledge}
        id={"entry-#{e.id}"}
        class="row"
        navigate={entry_path(e)}
      >
        <.face member={e.by} />
        <span>
          <b class="one">{e.title}</b>
          <span class="d">{learned(e)}</span>
        </span>
        <span class="m">{gettext("Decide")}</span>
      </.link>
      <button
        :for={r <- @requests}
        id={"request-#{r.space_id}-#{r.member.id}"}
        type="button"
        class="row"
        phx-click="let-in"
        phx-value-space={r.space_id}
        phx-value-member={r.member.id}
      >
        <.face member={r.member} />
        <span>
          <b>{asks_to_join(r)}</b>
          <span class="d">{r.member.job}</span>
        </span>
        <span class="m">{gettext("Let in")}</span>
      </button>

      <h4 :if={@notices != [] || @answers != [] || @minutes != []}>{gettext("Good to know")}</h4>
      <div :for={q <- @answers} id={"asked-#{q.id}"} class="line">
        <span>
          <.link class="link" navigate={question_path(q)}>{asks(q)}</.link>
          <b class="said">{answer(q)}</b>
          <span class="d">
            {if q.answered_by,
              do:
                gettext("%{name} answered in %{space}", name: q.answered_by.name, space: q.space.name),
              else: gettext("Nobody answered in time, so this counted")}
          </span>
        </span>
        <.button class="btn small" phx-click="close" phx-value-answer={q.id}>{gettext("Got it")}</.button>
      </div>
      <div :for={m <- @minutes} id={"minutes-#{m.id}"} class="line">
        <div>
          <.link class="link" navigate={meeting_path(m)}>{m.title}</.link>
          <.results meeting={m} />
          <span class="d">{gettext("Minutes of a meeting in %{space}", space: m.space.name)}</span>
        </div>
        <.button class="btn small" phx-click="close" phx-value-minutes={m.id}>{gettext("Got it")}</.button>
      </div>
      <div :for={n <- @notices} id={"notice-#{n.id}"} class="line">
        <span>
          <.link class="link" navigate={~p"/spaces/#{n.issue.space_id}/board/#{n.issue.number}"}>{n.issue.ref} {n.issue.title}</.link>
          <span class="d">{notice(n)}</span>
        </span>
        <.button class="btn small" phx-click="close" phx-value-notice={n.id}>{gettext("Got it")}</.button>
      </div>

      <h4 :if={@mentions != []}>{gettext("When you have time")}</h4>
      <.link
        :for={m <- @mentions}
        id={"mention-#{m.chat.space_id}-#{m.message.number}"}
        class="row"
        navigate={mention_path(m)}
      >
        <.face member={m.member} />
        <span>
          <b class="one">{m.message.body["text"]}</b>
          <span class="d">{mentioned_in(m)}</span>
        </span>
        <.time id={"mention-#{m.chat.space_id}-#{m.message.number}-at"} at={m.message.at} />
      </.link>

      <:foot :if={@count == 0}>{gettext("You're up to date")}</:foot>
      <:foot :if={@count > 0}>
        {ngettext("1 thing needs you", "%{count} things need you", @count)}
      </:foot>
    </Layouts.app>
    """
  end

  attr :asked, :map, required: true
  attr :none?, :boolean, required: true, doc: "whether nothing else is on the page"

  # What others still have to do for them.
  defp waits(assigns) do
    ~H"""
    <p :if={@none? && @asked.questions == [] && @asked.issues == []} id="asked-empty" class="empty">
      {gettext("What you ask someone or pass on is here until you have seen how it ended.")}
    </p>
    <h4 :if={@asked.questions != [] || @asked.issues != []}>{gettext("Waiting for others")}</h4>
    <.link :for={q <- @asked.questions} id={"asked-#{q.id}"} class="row" navigate={question_path(q)}>
      <.face member={q.to} />
      <span>
        <b class="one">{asks(q)}</b>
        <span class="d">{gettext("%{name} was asked", name: q.to.name)}. {asked_about(q)}</span>
      </span>
      <.time id={"asked-#{q.id}-at"} at={q.inserted_at} />
    </.link>
    <.link
      :for={i <- @asked.issues}
      id={"passed-on-#{i.id}"}
      class="row"
      navigate={~p"/spaces/#{i.space_id}/board/#{i.number}"}
    >
      <.face member={i.reviewer} />
      <span>
        <b>{i.ref} {i.title}</b>
        <span class="d">
          {if i.reviewer,
            do: gettext("%{name} looks at it for you", name: i.reviewer.name),
            else: gettext("Nobody is left to check it")}
        </span>
      </span>
      <span class="m">{i.space.name}</span>
    </.link>
    """
  end
end
