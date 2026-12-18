defmodule AgentboardWeb.ChatLive do
  @moduledoc """
  A chat in a space, live for everyone who can read it.

  The message box belongs to the browser. Its hook shows a message at once, keeps
  it until the server has answered and sends it again after a lost connection. The
  browser picks the id of a message, so it's never there twice.

  A page that comes back says which messages it had, and gets everything from there on.

  Messages count as read when the newest one is on the screen, and a mention when it
  was on the screen itself. Until then they stay in the rail and in the inbox.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.SpaceParts
  import AgentboardWeb.PlanParts, only: [plan: 1]
  alias Agentboard.{Chats, Events, Issues, Plans, Runs, Spaces}
  alias AgentboardWeb.PlanParts

  # The numbers that an event can have.
  @numbers 1..0x7FFFFFFFFFFFFFFF

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)

    socket =
      socket
      |> assign(
        id: id,
        chat_id: params["chat"],
        at: at(params),
        first: nil,
        last: 0,
        earlier?: false,
        empty?: true,
        made: %{},
        plans: %{},
        threads: %{}
      )
      |> stream_configure(:messages, dom_id: &"message-#{&1.number}")
      |> load()

    {:ok, if(socket.redirected, do: socket, else: load_messages(socket))}
  end

  # The message to open at, when the address names one.
  defp at(%{"at" => at}) when is_binary(at) do
    case Integer.parse(at) do
      {n, ""} when n in @numbers -> n
      _ -> nil
    end
  end

  defp at(_), do: nil

  # Reads the space again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, members} <- Spaces.members(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, workers} <- Issues.workers(scope, id),
         %{} = chat <- chat(chats, socket.assigns.chat_id) do
      # Anyone who can read the space may know everyone in it, so the members are
      # just those there, without the writer.
      mentionable =
        for m <- members,
            m.id != scope.member.id,
            do: %{name: m.name, kind: m.kind, initials: initials(m.name)}

      socket =
        assign(socket,
          page_title: "#{chat.name} · #{space.name}",
          space: space,
          chats: chats,
          chat: chat,
          count: length(members),
          names: Map.new(members, &{&1.id, &1.name}),
          workers: for(w <- workers, do: {w.name, w.id}),
          mentionable: mentionable
        )

      if connected?(socket) do
        push_event(socket, "mentionable", %{members: mentionable})
      else
        socket
      end
    else
      _ -> leave_hidden(socket)
    end
  end

  defp chat([general | _], nil), do: general
  defp chat(chats, id), do: Enum.find(chats, &(&1.id == id))

  defp load_messages(%{assigns: %{current_scope: scope, chat: chat, at: at}} = socket) do
    {opts, last} = open_at(socket, scope, chat.id, at)

    socket = load_made(socket)

    case Chats.recent(scope, chat.id, opts) do
      {:ok, messages, earlier?} ->
        socket =
          socket
          |> assign(
            earlier?: earlier?,
            empty?: messages == [],
            first: number(List.first(messages))
          )
          |> assign(last: number(List.last(messages)) || last)
          |> load_threads(messages)
          |> stream(:messages, messages, reset: true)

        # What came before the one to open at is here. Now that one and everything after it.
        if opts[:before], do: catch_up(socket), else: socket

      {:error, _} ->
        leave_hidden(socket)
    end
  end

  # Where the page starts: at the message the address names, or where the page was.
  # A reply opens at its thread's top, with the reply itself marked.
  defp open_at(socket, scope, chat, at) do
    case had(socket) do
      nil when at != nil ->
        case Chats.thread(scope, chat, at) do
          {:ok, %{top: %{number: ^at}}} -> {[before: at], at - 1}
          {:ok, %{top: top}} -> {[before: top.number + 1], top.number}
          {:error, _} -> {[before: at], at - 1}
        end

      nil ->
        {[], 0}

      from ->
        {[from: from], 0}
    end
  end

  # What the page showed before it connected, see `params` in app.js.
  defp had(socket) do
    chat = socket.assigns.chat.id

    case connected?(socket) && get_connect_params(socket) do
      %{"chat" => %{"id" => ^chat, "from" => from}} when from in @numbers ->
        from

      _ ->
        nil
    end
  end

  defp number(nil), do: nil
  defp number(message), do: message.number

  # The issues that were made from messages here, and those that agents propose. What is new
  # goes under its message.
  defp load_made(%{assigns: %{current_scope: scope, chat: chat} = assigns} = socket) do
    with {:ok, made} <- Issues.from_messages(scope, chat.id),
         {:ok, plans} <- Plans.in_chat(scope, chat.id) do
      changed = changed(assigns.made, made) ++ changed(assigns.plans, plans)
      socket = assign(socket, made: made, plans: plans)

      if assigns.first do
        show_again(socket, Enum.uniq(changed))
      else
        socket
      end
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  # The numbers of the messages under which something else belongs now.
  defp changed(before, now) do
    for number <- Map.keys(Map.merge(before, now)),
        seen(before[number]) != seen(now[number]),
        do: number
  end

  defp seen(nil), do: nil
  defp seen(%{id: id} = record), do: {id, Map.get(record, :version), Map.get(record, :state)}

  # Shows these messages again with what belongs under them now: their threads, their
  # issues or plans.
  defp show_again(%{redirected: true} = socket, _numbers), do: socket
  defp show_again(socket, []), do: socket

  defp show_again(%{assigns: assigns} = socket, numbers) do
    case Chats.threads(assigns.current_scope, assigns.chat.id, numbers) do
      {:ok, threads} ->
        Enum.reduce(threads, socket, fn {_number, %{top: top, replies: replies}}, socket ->
          if shown?(assigns, top.number) do
            socket
            |> assign(threads: put_thread(socket.assigns.threads, top.number, replies))
            |> stream_insert(:messages, top, update_only: true)
          else
            socket
          end
        end)

      _ ->
        socket
    end
  end

  defp shown?(%{first: nil}, _number), do: false
  defp shown?(%{first: first, last: last}, number), do: number in first..last//1

  # The replies of the messages on the page, by the number of their top message.
  defp load_threads(
         %{assigns: %{current_scope: scope, chat: chat, threads: threads}} = socket,
         messages
       ) do
    numbers = for message <- messages, message.replies > 0, do: message.number

    if numbers == [] do
      socket
    else
      threads =
        case Chats.threads(scope, chat.id, numbers) do
          {:ok, found} ->
            Enum.reduce(found, threads, fn {number, %{replies: replies}}, acc ->
              put_thread(acc, number, replies)
            end)

          {:error, _} ->
            threads
        end

      assign(socket, threads: threads)
    end
  end

  defp put_thread(threads, number, []), do: Map.delete(threads, number)
  defp put_thread(threads, number, replies), do: Map.put(threads, number, replies)

  # Asks for everything after the last one, also when the news of one got lost.
  defp catch_up(%{assigns: assigns} = socket) do
    case Chats.since(assigns.current_scope, assigns.chat.id, assigns.last) do
      {:ok, [], _} ->
        socket

      {:ok, messages, more?} ->
        socket =
          socket
          |> assign(empty?: false, last: number(List.last(messages)))
          |> assign(first: assigns.first || number(hd(messages)))
          |> load_threads(messages)
          |> stream(:messages, messages)

        if more?, do: catch_up(socket), else: socket

      {:error, _} ->
        leave_hidden(socket)
    end
  end

  @impl true
  def handle_event("post", params, %{assigns: assigns} = socket) do
    case Chats.post(assigns.current_scope, assigns.chat.id, params["id"], params["text"]) do
      # The message goes along with the answer, so it takes the place of the waiting one.
      {:ok, reached} ->
        {:reply, %{sent: true}, socket |> tell(reached) |> catch_up()}

      {:error, reason} ->
        message =
          if reason == :archived,
            do: gettext("This chat is archived, so your message wasn't sent."),
            else: gettext("Your message wasn't sent. It's in the box again.")

        {:reply, %{sent: false}, socket |> put_flash(:error, message) |> load()}
    end
  end

  def handle_event("seen", %{"number" => number, "mentions" => mentions}, socket)
      when (number == 0 or number in @numbers) and is_list(mentions) do
    mentions = Enum.filter(mentions, &(&1 in @numbers))
    Chats.seen(socket.assigns.current_scope, socket.assigns.chat.id, number, mentions)
    {:noreply, socket}
  end

  def handle_event("earlier", _params, %{assigns: assigns} = socket) do
    case Chats.recent(assigns.current_scope, assigns.chat.id, before: assigns.first) do
      {:ok, messages, earlier?} ->
        {:noreply,
         socket
         |> assign(earlier?: earlier?, first: number(List.first(messages)) || assigns.first)
         |> load_threads(messages)
         |> stream(:messages, Enum.reverse(messages), at: 0)}

      {:error, _} ->
        {:noreply, leave_hidden(socket)}
    end
  end

  def handle_event("make-issue", %{"number" => number}, %{assigns: assigns} = socket) do
    case Issues.create_from_message(
           assigns.current_scope,
           assigns.chat.id,
           String.to_integer(number)
         ) do
      {:ok, issue} ->
        {:noreply, put_flash(socket, :info, gettext("%{ref} is on the board", ref: issue.ref))}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("That didn't work. Try again."))}
    end
  end

  def handle_event(event, params, %{assigns: assigns} = socket)
      when event in ~w(plan plan-member) do
    socket =
      case PlanParts.decide(assigns.current_scope, params, assigns.names) do
        {:ok, text} ->
          put_flash(socket, :info, text)

        {:error, reason} ->
          message =
            if reason == :moved,
              do: gettext("It changed in the meantime, so have another look."),
              else: gettext("That didn't work. Try again.")

          socket |> put_back() |> put_flash(:error, message)
      end

    {:noreply, load_made(socket)}
  end

  def handle_event("bring-back", _params, %{assigns: assigns} = socket) do
    case Chats.bring_back(assigns.current_scope, assigns.chat.id) do
      {:ok, _} ->
        {:noreply, load(socket)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("That didn't work. Try again."))}
    end
  end

  def handle_event("join", _params, %{assigns: assigns} = socket) do
    socket =
      case Spaces.join(assigns.current_scope, assigns.id) do
        {:ok, space} ->
          put_flash(socket, :info, gettext("You joined %{space}", space: space.name))

        {:error, _} ->
          put_flash(socket, :error, gettext("That didn't work. Try again."))
      end

    {:noreply, load(socket)}
  end

  # Says so when a mention doesn't do what the writer may expect.
  defp tell(socket, %{told: told, absent: absent}) do
    agents = for %{kind: :agent} = agent <- told, do: agent
    asleep = for %{model: nil, name: name} <- agents, do: name

    cond do
      absent != [] ->
        names = Enum.join(absent, ", ")

        put_flash(
          socket,
          :error,
          gettext("Not in this space, so not told: %{names}", names: names)
        )

      asleep != [] ->
        names = Enum.join(asleep, ", ")
        put_flash(socket, :info, gettext("No answer without a model yet: %{names}", names: names))

      agents != [] and not Runs.runner?() ->
        message = gettext("Agents can't answer now, because the program for them isn't ready.")
        put_flash(socket, :info, message)

      true ->
        socket
    end
  end

  @impl true
  def handle_info({:agentboard, {:event, _, number}}, socket),
    do: {:noreply, socket |> catch_up() |> load_made() |> show_again([number])}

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
      title={@chat.name}
      sub={@chat.purpose}
      flush
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={@chat.id} /></:menu>

      <:actions :if={:arrange_chats in @space.may && !@chat.archived_at}>
        <.button
          id="change-chat"
          class="btn small"
          navigate={~p"/spaces/#{@space.id}/chats/#{@chat.id}/change"}
        >
          {gettext("Change")}
        </.button>
      </:actions>

      <div id="talk" class="msgs" phx-hook=".Talk" data-at={@at}>
        <div :if={@earlier?} class="earlier">
          <.button id="earlier" class="btn small" phx-click="earlier">
            {gettext("Show earlier")}
          </.button>
        </div>
        <p :if={@empty?} id="chat-empty" class="empty">{gettext("No messages yet.")}</p>
        <div
          id="messages"
          role="log"
          aria-label={gettext("Messages")}
          phx-update="stream"
          data-chat={@chat.id}
        >
          <div
            :for={{id, message} <- @streams.messages}
            id={id}
            class={["msg", mine?(message, @current_scope) && "forme", message.number == @at && "here"]}
            data-number={message.number}
            data-mention={mine?(message, @current_scope)}
            data-sent={message.actor.id == @current_scope.member.id && message.body["id"]}
          >
            <.face member={message.actor} />
            <div>
              <.said_message
                message={message}
                id={id}
                space={@space}
                made={@made}
                plans={@plans}
                workers={@workers}
                current_scope={@current_scope}
              />
              <div :if={replies = @threads[message.number]} class="thread">
                <div class="thread-head m">
                  {ngettext("%{count} reply", "%{count} replies", length(replies))}
                </div>
                <div
                  :for={reply <- replies}
                  id={"message-#{reply.number}"}
                  class={[
                    "msg",
                    "reply",
                    mine?(reply, @current_scope) && "forme",
                    reply.number == @at && "here"
                  ]}
                  data-number={reply.number}
                  data-mention={mine?(reply, @current_scope)}
                >
                  <.face member={reply.actor} />
                  <div>
                    <.said_message
                      message={reply}
                      id={"message-#{reply.number}"}
                      space={@space}
                      made={@made}
                      plans={@plans}
                      workers={@workers}
                      current_scope={@current_scope}
                    />
                  </div>
                </div>
              </div>
            </div>
          </div>
        </div>
        <div :if={@space.mine} id="waiting" phx-update="ignore"></div>
      </div>
      <span :if={@space.mine} id="seen" phx-hook=".Seen" hidden></span>

      <form
        :if={:post in @space.may && !@chat.archived_at}
        id="composer"
        class="compose"
        phx-hook=".Composer"
        phx-update="ignore"
        data-keep={"chat:#{@current_scope.member.id}:#{@chat.id}"}
        data-members={Jason.encode!(@mentionable)}
        data-person={gettext("Person")}
        data-agent={gettext("Agent")}
      >
        <div
          id="mentions"
          class="mentions"
          role="listbox"
          aria-label={gettext("Members")}
          hidden
        ></div>
        <textarea
          name="text"
          class="entry"
          rows="1"
          maxlength={Chats.longest()}
          aria-label={gettext("Message %{chat}", chat: @chat.name)}
          placeholder={gettext("Message %{chat}, or mention someone with @", chat: @chat.name)}
        ></textarea>
        <%!-- Not a submit button: before the page is ready, that would load it again. --%>
        <button id="send" type="button" class="btn primary">{gettext("Send")}</button>
        <template>
          <div class="msg waiting">
            <.face member={@current_scope.member} />
            <div>
              <div class="by">
                <b>{@current_scope.member.name}</b>
                <span class="m">{gettext("Sending…")}</span>
              </div>
              <p class="said"></p>
            </div>
          </div>
        </template>
      </form>
      <div :if={@chat.archived_at} id="chat-archived" class="compose">
        <span class="m">{gettext("This chat is archived. You can read it, but nobody writes in it.")}</span>
        <.button :if={:arrange_chats in @space.may} id="bring-back" phx-click="bring-back">{gettext(
          "Bring back"
        )}</.button>
      </div>
      <div
        :if={@space.mine && :post not in @space.may && !@chat.archived_at}
        id="no-writing"
        class="compose"
      >
        <span class="m">{gettext("Your role here doesn't let you write in chats.")}</span>
      </div>
      <div :if={!@space.mine && !@chat.archived_at} id="not-in" class="compose">
        <span class="m">{gettext("Join this space to write here.")}</span>
        <.button id="join-space" variant="primary" phx-click="join">{gettext("Join")}</.button>
      </div>

      <:foot>
        {ngettext("%{count} member", "%{count} members", @count)}. {readers(@space.access)}
      </:foot>
    </Layouts.app>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".Talk">
      // Stays at the newest message, or at the one that was being read. It never sends
      // anything, because LiveView holds back changes to an element that waits for an answer.
      export default {
        mounted() {
          this.atEnd = true
          this.remember = () => {
            const box = this.el.getBoundingClientRect()
            this.atEnd = this.el.scrollHeight - this.el.scrollTop - box.height < 40
            const first = [...this.el.querySelectorAll("#messages > .msg")]
              .find(m => m.getBoundingClientRect().bottom > box.top)
            this.reading = first && {id: first.id, top: first.getBoundingClientRect().top - box.top}
          }
          this.keep = () => {
            const reading = !this.atEnd && this.reading && document.getElementById(this.reading.id)
            if (this.atEnd) this.el.scrollTop = this.el.scrollHeight
            else if (reading) {
              const top = reading.getBoundingClientRect().top - this.el.getBoundingClientRect().top
              this.el.scrollTop += top - this.reading.top
            }
          }
          this.toEnd = () => { this.atEnd = true; this.keep() }
          this.el.addEventListener("scroll", this.remember, {passive: true})
          this.el.addEventListener("agentboard:sent", this.toEnd)
          this.changes = new MutationObserver(this.keep)
          this.changes.observe(this.el, {childList: true, subtree: true})
          this.sizes = new ResizeObserver(this.keep)
          this.sizes.observe(this.el)
          // The address can name a message. It comes near the top, with what was before it.
          const at = document.getElementById("message-" + this.el.dataset.at)
          if (at) { this.atEnd = false; this.reading = {id: at.id, top: 60} }
          this.keep()
        },
        destroyed() { this.changes.disconnect(); this.sizes.disconnect() }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Seen">
      // Tells the server what was really on the screen: how far, once the newest message
      // shows, and which mentions. Not while the page is in the background.
      export default {
        mounted() {
          this.upTo = 0
          this.told = new Set()
          this.talk = document.getElementById("talk")
          this.messages = document.getElementById("messages")
          // After the frame, so that the list has found its place.
          this.look = () => {
            cancelAnimationFrame(this.frame)
            this.frame = requestAnimationFrame(() => this.check())
          }
          this.changes = new MutationObserver(this.look)
          this.changes.observe(this.messages, {childList: true, subtree: true})
          this.talk.addEventListener("scroll", this.look, {passive: true})
          document.addEventListener("visibilitychange", this.look)
          this.look()
        },
        reconnected() { this.upTo = 0; this.told.clear(); this.look() },
        destroyed() {
          cancelAnimationFrame(this.frame)
          this.changes.disconnect()
          this.talk.removeEventListener("scroll", this.look)
          document.removeEventListener("visibilitychange", this.look)
        },
        check() {
          if (document.hidden) return
          const box = this.talk.getBoundingClientRect(), last = this.messages.lastElementChild
          const atEnd = last && last.getBoundingClientRect().bottom <= box.bottom + 40
          const number = atEnd ? Math.max(this.upTo, Number(last.dataset.number)) : this.upTo
          const mentions = [...this.messages.querySelectorAll("[data-mention]")].filter(m => {
            const {top, bottom} = m.getBoundingClientRect()
            return !this.told.has(m.dataset.number) && bottom > box.top && top < box.bottom
          }).map(m => m.dataset.number)
          if (number === this.upTo && !mentions.length) return
          this.upTo = number
          mentions.forEach(m => this.told.add(m))
          // Without an answer, reconnected() looks again.
          this.pushEvent("seen", {number, mentions: mentions.map(Number)}).catch(() => {})
        }
      }
    </script>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Composer">
      // Owns the message box. What was typed and what has no answer yet is kept for this tab,
      // so it also survives when the page is loaded again.
      const newId = () => {
        // crypto.randomUUID is missing on a page without https.
        const b = crypto.getRandomValues(new Uint8Array(16))
        b[6] = b[6] & 15 | 64
        b[8] = b[8] & 63 | 128
        const hex = [...b].map(x => x.toString(16).padStart(2, "0")).join("")
        return hex.replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, "$1-$2-$3-$4-$5")
      }
      export default {
        mounted() {
          this.box = this.el.querySelector("textarea")
          this.list = document.getElementById("waiting")
          this.suggestions = this.el.querySelector("#mentions")
          this.members = []
          this.options = []
          this.selected = 0
          this.readMembers()
          let kept = {}
          try { kept = JSON.parse(sessionStorage.getItem(this.el.dataset.keep)) || {} } catch {}
          this.waiting = kept.waiting || []
          // Someone may have typed more before the page was ready.
          if (kept.draft && kept.draft !== this.box.value) {
            this.box.value = [kept.draft, this.box.value].filter(Boolean).join("\n")
          }

          this.handleEvent("mentionable", ({members}) => {
            this.members = members || []
            if (document.activeElement === this.box) this.suggest()
          })
          this.box.addEventListener("input", () => { this.save(); this.suggest() })
          this.box.addEventListener("keydown", e => this.key(e))
          this.box.addEventListener("click", () => this.close())
          this.box.addEventListener("blur", () => this.close())
          this.el.querySelector("#send").addEventListener("click", () => {
            this.send()
            this.box.focus()
          })

          const messages = document.getElementById("messages")
          this.arrivals = new MutationObserver(() => this.settle())
          this.arrivals.observe(messages, {childList: true})
          this.settle()
          this.waiting.forEach(m => this.push(m))
          this.save()
        },
        reconnected() { this.settle(); this.waiting.forEach(m => this.push(m)) },
        destroyed() {
          this.close()
          this.arrivals.disconnect()
          this.list.replaceChildren()
        },

        readMembers() {
          try { this.members = JSON.parse(this.el.dataset.members) || [] } catch { this.members = [] }
        },
        key(e) {
          if (this.isOpen()) {
            if (e.key === "ArrowDown" || e.key === "ArrowUp") {
              e.preventDefault()
              this.move(e.key === "ArrowDown" ? 1 : -1)
              return
            }
            if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
              e.preventDefault()
              this.pick(this.selected)
              return
            }
            if (e.key === "Tab" && !e.shiftKey && !e.isComposing) {
              e.preventDefault()
              this.pick(this.selected)
              return
            }
            if (e.key === "Escape") {
              e.preventDefault()
              this.close()
              return
            }
            if (e.key === "ArrowLeft" || e.key === "ArrowRight") this.close()
          }
          if (e.key !== "Enter" || e.shiftKey || e.isComposing) return
          e.preventDefault()
          this.send()
        },
        // The @name being typed before the caret, if there is one.
        mention() {
          const before = this.box.value.slice(0, this.box.selectionStart)
          const m = before.match(/(?:^|[^\w@.\/-])@([a-z0-9-]*)$/i)
          if (!m) return null
          return {query: m[1], start: before.length - m[1].length - 1}
        },
        suggest() {
          const mention = this.mention()
          if (!mention) { this.close(); return }
          const query = mention.query.toLowerCase()
          const options = this.members
            .filter(m => m.name.toLowerCase().includes(query))
            .sort((a, b) =>
              Number(!a.name.toLowerCase().startsWith(query)) -
              Number(!b.name.toLowerCase().startsWith(query)))
          if (!options.length) { this.close(); return }
          const changed = options.length !== this.options.length ||
            options.some((m, i) => !this.options[i] || this.options[i].name !== m.name)
          this.options = options
          this.selected = changed ? 0 : Math.min(this.selected, options.length - 1)
          this.render()
          this.suggestions.hidden = false
        },
        close() {
          this.options = []
          this.selected = 0
          if (!this.suggestions) return
          this.suggestions.hidden = true
          this.suggestions.replaceChildren()
        },
        isOpen() { return this.options.length > 0 && !this.suggestions.hidden },
        move(by) {
          if (!this.options.length) return
          const count = this.options.length
          this.selected = (this.selected + by + count) % count
          this.render()
          const item = this.suggestions.children[this.selected]
          if (item) item.scrollIntoView({block: "nearest"})
        },
        pick(index) {
          const mention = this.mention()
          const member = this.options[index]
          if (!mention || !member) { this.close(); return }
          const value = this.box.value
          let end = this.box.selectionStart
          while (end < value.length && /[a-z0-9-]/i.test(value[end])) end++
          const before = value.slice(0, mention.start)
          const insert = "@" + member.name + " "
          this.box.value = before + insert + value.slice(end)
          const caret = (before + insert).length
          this.box.setSelectionRange(caret, caret)
          this.close()
          this.save()
          this.box.focus()
        },
        render() {
          this.suggestions.replaceChildren(...this.options.map((member, i) => {
            const item = document.createElement("button")
            item.type = "button"
            item.className = "mention"
            item.setAttribute("role", "option")
            item.setAttribute("aria-selected", i === this.selected ? "true" : "false")
            item.dataset.name = member.name
            item.dataset.kind = member.kind
            const face = document.createElement("span")
            face.className = "face " + member.kind
            face.setAttribute("aria-hidden", "true")
            face.textContent = member.initials
            const name = document.createElement("b")
            name.textContent = "@" + member.name
            const kind = document.createElement("span")
            kind.className = "m"
            kind.textContent =
              member.kind === "agent" ? this.el.dataset.agent : this.el.dataset.person
            item.append(face, name, kind)
            item.addEventListener("mousedown", e => {
              e.preventDefault()
              this.pick(i)
            })
            return item
          }))
        },

        send() {
          this.close()
          const text = this.box.value.trim()
          if (!text) return
          const message = {id: newId(), text}
          this.waiting.push(message)
          this.box.value = ""
          this.save()
          this.show()
          this.list.parentElement.dispatchEvent(new Event("agentboard:sent"))
          this.push(message)
        },
        push(message) {
          this.pushEvent("post", message).then(({sent}) => {
            if (!this.waiting.some(m => m.id === message.id)) return
            if (!sent) this.box.value = [message.text, this.box.value].filter(Boolean).join("\n")
            this.done([message.id])
          }, () => {}) // No answer. It stays here until the page is connected again.
        },
        // Once a message is in the chat, it no longer waits.
        settle() {
          this.done(this.waiting.map(m => m.id)
            .filter(id => document.querySelector(`#messages > [data-sent="${id}"]`)))
        },
        done(ids) {
          this.waiting = this.waiting.filter(m => !ids.includes(m.id))
          this.save()
          this.show()
        },
        save() {
          const kept = {draft: this.box.value, waiting: this.waiting}
          try {
            if (kept.draft || kept.waiting.length) sessionStorage.setItem(this.el.dataset.keep, JSON.stringify(kept))
            else sessionStorage.removeItem(this.el.dataset.keep)
          } catch {}
        },
        show() {
          const template = this.el.querySelector("template").content.firstElementChild
          this.list.replaceChildren(...this.waiting.map(m => {
            const item = template.cloneNode(true)
            item.querySelector(".said").textContent = m.text
            return item
          }))
        }
      }
    </script>
    """
  end

  # What one message says, with the issue and plan that belong to it.
  attr :message, :map, required: true
  attr :id, :string, required: true
  attr :space, :map, required: true
  attr :made, :map, required: true
  attr :plans, :map, required: true
  attr :workers, :list, required: true
  attr :current_scope, :map, required: true

  defp said_message(assigns) do
    ~H"""
    <div class="by">
      <b>{@message.actor.name}</b> <.time id={"#{@id}-at"} at={@message.at} />
      <span :if={:work in @space.may && !@made[@message.number]} class="tools">
        <.button
          class="btn small make-issue"
          phx-click="make-issue"
          phx-value-number={@message.number}
        >{gettext("Make an issue")}</.button>
      </span>
    </div>
    <p class="said" phx-no-format><%= for part <- parts(@message.body) do %><b :if={part.name} class="at">{part.text}</b><%= if !part.name do %>{part.text}<% end %><% end %></p>
    <.link
      :if={issue = @made[@message.number]}
      class="link"
      navigate={~p"/spaces/#{@space.id}/board/#{issue.number}"}
    >{issue.ref} {issue.title}</.link>
    <.plan
      :if={plan = @plans[@message.number]}
      plan={plan}
      me={@current_scope.member.id}
      may?={:work in @space.may}
      workers={@workers}
    />
    """
  end

  defp mine?(message, scope), do: scope.member.name in (message.body["mentions"] || [])

  # The text in pieces, so that the names of who was told stand out.
  defp parts(%{"text" => text, "mentions" => [_ | _] = names}) do
    pattern = ~r/(?<![\w@.\/-])@(?:#{Enum.join(names, "|")})(?!\w|-\w)/iu

    for piece <- Regex.split(pattern, text, include_captures: true),
        do: %{text: piece, name: name?(piece, names)}
  end

  defp parts(%{"text" => text}), do: [%{text: text, name: false}]

  defp name?("@" <> name, names), do: String.downcase(name) in names
  defp name?(_, _), do: false

  defp readers(:open), do: gettext("Everyone in the organisation can read this.")
  defp readers(_), do: gettext("Only they can read this.")
end
