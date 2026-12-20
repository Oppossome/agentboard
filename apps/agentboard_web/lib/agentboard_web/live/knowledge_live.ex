defmodule AgentboardWeb.KnowledgeLive do
  @moduledoc """
  What the team has learned: entries in folders, and a search that finds them in any words.
  Agents find the same ones, once they're accepted.
  """
  use AgentboardWeb, :live_view
  import AgentboardWeb.{KnowledgeParts, SpaceParts}
  alias Agentboard.{Chats, Events, Issues, Knowledge, Meetings, Spaces}
  alias Agentboard.Knowledge.{Entry, Folder}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # Before reading, so that nothing falls between.
    if connected?(socket), do: Events.subscribe(socket.assigns.current_scope, id)

    {:ok,
     assign(socket,
       id: id,
       q: "",
       found: nil,
       # The folders that are unfolded.
       unfolded: MapSet.new(),
       entry: nil,
       folder: nil,
       # What is open on the right side: a form, or a question before something goes.
       doing: nil,
       form: nil,
       same: nil,
       from: %{}
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = socket |> assign(doing: nil, form: nil, same: nil, from: %{}) |> load()

    if socket.redirected,
      do: {:noreply, socket},
      else: {:noreply, open(socket, socket.assigns.live_action, params)}
  end

  # Reads everything again, through policy. Someone who lost access has to leave.
  defp load(%{assigns: %{current_scope: scope, id: id}} = socket) do
    with {:ok, space} <- Spaces.get(scope, id),
         {:ok, chats} <- Chats.list(scope, id),
         {:ok, knowledge} <- Knowledge.list(scope, id) do
      socket |> assign(space: space, chats: chats) |> assign(knowledge) |> search()
    else
      {:error, _} -> leave_hidden(socket)
    end
  end

  defp search(%{assigns: %{q: q} = assigns} = socket) do
    if String.trim(q) == "" do
      assign(socket, :found, nil)
    else
      # The same words mean the same, so the model is asked only once.
      vector = assigns.found && assigns.found.vector

      case Knowledge.search(assigns.current_scope, assigns.id, q, vector) do
        {:ok, found} -> assign(socket, :found, found)
        {:error, _} -> leave_hidden(socket)
      end
    end
  end

  defp open(%{assigns: assigns} = socket, :new, params) do
    if :post in assigns.space.may do
      {from, words} = from(assigns, params)

      folder =
        if Enum.any?(assigns.folders, &(&1.id == params["folder"])), do: params["folder"]

      assign(socket,
        page_title: "#{gettext("New entry")} · #{assigns.space.name}",
        entry: nil,
        folder: nil,
        doing: :entry,
        from: from,
        form: to_form(Map.put(words, "folder", folder), as: :entry)
      )
    else
      push_patch(socket, to: ~p"/spaces/#{assigns.id}/knowledge")
    end
  end

  defp open(%{assigns: assigns} = socket, :entry, %{"entry" => id}) do
    case Knowledge.get(assigns.current_scope, id) do
      {:ok, %{space_id: space} = entry} when space == assigns.id ->
        socket
        |> assign(entry: entry, folder: nil, page_title: "#{entry.title} · #{assigns.space.name}")
        |> unfold(entry.folder)

      _ ->
        socket
        |> put_flash(:error, gettext("That entry doesn't exist."))
        |> push_navigate(to: ~p"/spaces/#{assigns.id}/knowledge")
    end
  end

  defp open(%{assigns: assigns} = socket, :list, params) do
    folder = Enum.find(assigns.folders, &(&1.id == params["folder"]))

    socket
    |> assign(page_title: "#{gettext("Knowledge")} · #{assigns.space.name}")
    |> assign(entry: nil, folder: folder)
    |> unfold(folder && above(assigns.folders, folder))
  end

  # What it's learned from, and the words that are there already.
  defp from(assigns, %{"issue" => number}) do
    with {number, ""} <- Integer.parse(number),
         {:ok, %{issue: issue}} <- Issues.get(assigns.current_scope, assigns.id, number) do
      {%{issue: issue}, %{}}
    else
      _ -> {%{}, %{}}
    end
  end

  defp from(assigns, %{"meeting" => id}) do
    case Meetings.get(assigns.current_scope, id) do
      {:ok, %{meeting: %{space_id: space} = meeting}} when space == assigns.id ->
        results = for %{"result" => result} = i when result != nil <- meeting.items, do: i
        text = Enum.map_join(results, "\n\n", &"#{&1["text"]}\n#{&1["result"]}")
        {%{meeting: meeting}, %{"title" => meeting.title, "text" => text}}

      _ ->
        {%{}, %{}}
    end
  end

  defp from(assigns, %{"gap" => id}) do
    case Enum.find(assigns.gaps, &(&1.id == id)) do
      nil -> {%{}, %{}}
      gap -> {%{gap: gap}, %{}}
    end
  end

  defp from(_, _), do: {%{}, %{}}

  # Shows where something is.
  defp unfold(socket, nil), do: socket

  defp unfold(%{assigns: %{folders: folders} = assigns} = socket, folder) do
    ids = for f <- folders, Folder.within?(folder.path, f.path), do: f.id
    assign(socket, :unfolded, MapSet.union(assigns.unfolded, MapSet.new(ids)))
  end

  defp above(folders, folder) do
    path = Folder.above(folder.path)
    Enum.find(folders, &(&1.path == path))
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket),
    do: {:noreply, socket |> assign(q: q, found: nil) |> search()}

  def handle_event("folder", %{"folder" => id}, %{assigns: assigns} = socket) do
    open? = MapSet.member?(assigns.unfolded, id)
    change = if open?, do: &MapSet.delete/2, else: &MapSet.put/2

    {:noreply,
     socket
     |> assign(:unfolded, change.(assigns.unfolded, id))
     |> push_patch(to: ~p"/spaces/#{assigns.id}/knowledge?folder=#{id}")}
  end

  # What someone types is kept here, so that news from others doesn't replace it.
  def handle_event("typing", %{"entry" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :entry))}

  def handle_event("typing", %{"folder" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :folder))}

  def handle_event("doing", %{"what" => what}, %{assigns: assigns} = socket) do
    {doing, form} =
      case what do
        "folder" ->
          inside = assigns.folder && assigns.folder.id
          {:folder, to_form(%{"name" => "", "inside" => inside}, as: :folder)}

        "rename" ->
          {:rename, to_form(%{"name" => Folder.name(assigns.folder.path)}, as: :folder)}

        "delete" ->
          {:delete, nil}

        "edit" ->
          words = %{"title" => assigns.entry.title, "text" => assigns.entry.text}
          {{:edit, assigns.entry.edits}, to_form(words, as: :entry)}

        "nothing" ->
          {nil, nil}
      end

    {:noreply, assign(socket, doing: doing, form: form, same: nil)}
  end

  def handle_event("sure", _, socket), do: {:noreply, assign(socket, :doing, nil)}

  def handle_event("save-folder", %{"folder" => params}, %{assigns: assigns} = socket) do
    %{current_scope: scope, id: id, folder: folder} = assigns

    result =
      if assigns.doing == :rename and folder,
        do: Knowledge.rename_folder(scope, folder.id, params["name"]),
        else: Knowledge.add_folder(scope, id, params["name"], params["inside"])

    case result do
      {:ok, folder} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Saved"))
         |> push_patch(to: ~p"/spaces/#{id}/knowledge?folder=#{folder.id}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        errors = for {_, {text, more}} <- changeset.errors, do: {:name, {text, more}}
        form = to_form(params, as: :folder, errors: errors, action: :validate)
        {:noreply, assign(socket, :form, form)}

      {:error, _} ->
        {:noreply, socket |> refused() |> load()}
    end
  end

  def handle_event("delete-folder", _, %{assigns: assigns} = socket) do
    above = above(assigns.folders, assigns.folder)
    to = if above, do: ~p"/spaces/#{assigns.id}/knowledge?folder=#{above.id}"

    act(
      socket,
      Knowledge.delete_folder(assigns.current_scope, assigns.folder.id),
      gettext("Deleted. What was in it is in the folder around it."),
      to || ~p"/spaces/#{assigns.id}/knowledge"
    )
  end

  def handle_event("save-entry", %{"entry" => params}, %{assigns: assigns} = socket) do
    %{current_scope: scope, id: id, entry: entry} = assigns

    {:ok, same} =
      with {:error, _} <-
             Knowledge.similar(scope, id, params["title"], params["text"], entry && entry.id),
           do: {:ok, nil}

    # Pointed out once. Whoever saves it again has seen it.
    if same && (assigns.same == nil || assigns.same.id != same.id) do
      {:noreply, assign(socket, same: same, form: to_form(params, as: :entry))}
    else
      save(socket, params)
    end
  end

  def handle_event("move", %{"folder" => folder}, %{assigns: assigns} = socket) do
    case Knowledge.move(assigns.current_scope, assigns.entry.id, folder) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, gettext("Moved")) |> again()}
      {:error, _} -> {:noreply, socket |> refused() |> again()}
    end
  end

  def handle_event("decide", %{"state" => state, "edits" => edits}, %{assigns: assigns} = socket) do
    {state, said} =
      case state do
        "accepted" -> {:accepted, gettext("Accepted. Agents find it from now on.")}
        "rejected" -> {:rejected, gettext("Rejected")}
        "outdated" -> {:outdated, gettext("Agents don't get it any more")}
      end

    case Knowledge.decide(
           assigns.current_scope,
           assigns.entry.id,
           String.to_integer(edits),
           state
         ) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, said) |> again()}
      {:error, :changed} -> {:noreply, socket |> changed() |> again()}
      {:error, _} -> {:noreply, socket |> refused() |> again()}
    end
  end

  def handle_event("not-needed", _, %{assigns: assigns} = socket) do
    act(
      socket,
      Knowledge.close_gap(assigns.current_scope, assigns.from.gap.id),
      gettext("Removed from the list"),
      ~p"/spaces/#{assigns.id}/knowledge"
    )
  end

  defp save(%{assigns: %{doing: {:edit, edits}} = assigns} = socket, params) do
    case Knowledge.edit(assigns.current_scope, assigns.entry.id, edits, params) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Saved"))
         |> assign(doing: nil, form: nil, same: nil)
         |> again()}

      error ->
        not_saved(socket, params, error)
    end
  end

  defp save(%{assigns: assigns} = socket, params) do
    from = Map.new(assigns.from, fn {what, %{id: id}} -> {to_string(what), id} end)
    attrs = params |> Map.take(~w(title text folder)) |> Map.merge(from)

    case Knowledge.create(assigns.current_scope, assigns.id, attrs) do
      {:ok, entry} ->
        said =
          if entry.state == :accepted,
            do: gettext("Saved. Agents find it from now on."),
            else: gettext("Proposed. Agents find it once someone has accepted it.")

        {:noreply, socket |> put_flash(:info, said) |> push_patch(to: entry_path(entry))}

      error ->
        not_saved(socket, params, error)
    end
  end

  defp not_saved(socket, params, {:error, %Ecto.Changeset{} = changeset}) do
    form = to_form(params, as: :entry, errors: changeset.errors, action: :validate)
    {:noreply, assign(socket, :form, form)}
  end

  defp not_saved(socket, _, {:error, :changed}), do: {:noreply, changed(socket)}
  defp not_saved(socket, _, {:error, _}), do: {:noreply, socket |> refused() |> load()}

  defp act(socket, {:ok, _}, said, to),
    do: {:noreply, socket |> put_flash(:info, said) |> push_patch(to: to)}

  defp act(socket, {:error, _}, _, _), do: {:noreply, socket |> refused() |> load()}

  defp changed(socket) do
    put_flash(
      socket,
      :error,
      gettext("Someone changed it in the meantime. Read it again before you decide.")
    )
  end

  @impl true
  def handle_info({:agentboard, {:message, _, _}}, socket), do: {:noreply, socket}
  def handle_info({:agentboard, _}, socket), do: {:noreply, again(socket)}

  # The same page with what is new. A form that someone fills in stays.
  defp again(socket) do
    socket = load(socket)
    %{entry: entry, folder: folder} = assigns = socket.assigns

    cond do
      socket.redirected ->
        socket

      entry ->
        case Knowledge.get(assigns.current_scope, entry.id) do
          {:ok, entry} -> assign(socket, :entry, entry)
          {:error, _} -> push_patch(socket, to: ~p"/spaces/#{assigns.id}/knowledge")
        end

      folder ->
        case Enum.find(assigns.folders, &(&1.id == folder.id)) do
          nil -> push_patch(socket, to: ~p"/spaces/#{assigns.id}/knowledge")
          folder -> assign(socket, :folder, folder)
        end

      true ->
        socket
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={@space.id}
      crumb={@space.name}
      title={tab_name(:knowledge)}
      flush
    >
      <:menu><.space_menu space={@space} chats={@chats} rail={@rail} current={:knowledge} /></:menu>
      <:actions>
        <form id="search" phx-change="search" phx-submit="search">
          <input
            id="q"
            class="entry"
            type="search"
            name="q"
            value={@q}
            phx-debounce="250"
            autocomplete="off"
            maxlength="1000"
            aria-label={gettext("Search knowledge")}
            placeholder={gettext("Search in your own words")}
          />
        </form>
        <.button
          :if={:post in @space.may}
          id="new-entry"
          variant="primary"
          patch={
            ~p"/spaces/#{@space.id}/knowledge/new?#{if @folder, do: [folder: @folder.id], else: []}"
          }
        >{gettext("New entry")}</.button>
      </:actions>

      <div class="split">
        <nav id="entries" class="list" aria-label={gettext("Folders and entries")}>
          <.results :if={@found} found={@found} entry={@entry} />
          <.tree
            :if={!@found}
            folders={@folders}
            entries={@entries}
            unfolded={@unfolded}
            folder={@folder}
            entry={@entry}
            above={nil}
            depth={0}
          />
          <div :if={!@found}>
            <h4 :if={@folders != [] && Enum.any?(@entries, &(!&1.folder_id))}>
              {gettext("Not in a folder")}
            </h4>
            <.item :for={e <- @entries} :if={!e.folder_id} entry={e} open={@entry} />
            <p :if={@entries == [] && @folders == []} id="no-knowledge" class="empty">
              {gettext("Nothing here yet.")}
            </p>
            <div :if={:post in @space.may} class="acts">
              <.button id="new-folder" class="btn small" phx-click="doing" phx-value-what="folder">{gettext(
                "New folder"
              )}</.button>
            </div>
            <div :if={@gaps != []} id="gaps">
              <h4>{gettext("Looked for, not found")}</h4>
              <.link
                :for={g <- @gaps}
                id={"gap-#{g.id}"}
                class="pick"
                patch={~p"/spaces/#{@space.id}/knowledge/new?gap=#{g.id}"}
              >
                <span>
                  {g.question}
                  <span class="d">
                    {ngettext("%{name}, 1 time", "%{name}, %{count} times", g.times,
                      name: g.member.name
                    )}
                  </span>
                </span>
              </.link>
            </div>
            <details :if={@old != []} id="old" phx-mounted={JS.ignore_attributes("open")}>
              <summary>{gettext("Not used any more")}</summary>
              <.item :for={e <- @old} entry={e} open={@entry} />
            </details>
          </div>
        </nav>

        <div class="read">
          <%= cond do %>
            <% @doing == :entry || match?({:edit, _}, @doing) -> %>
              <.entry_form
                form={@form}
                folders={@folders}
                from={@from}
                same={@same}
                edit?={@doing != :entry}
                space={@space}
              />
            <% @doing in [:folder, :rename] -> %>
              <.folder_form form={@form} folders={@folders} rename?={@doing == :rename} />
            <% @folder -> %>
              <.folder
                folder={@folder}
                folders={@folders}
                entries={@entries}
                space={@space}
                sure?={@doing == :delete}
              />
            <% @entry -> %>
              <.entry entry={@entry} folders={@folders} space={@space} me={@current_scope.member} />
            <% true -> %>
              <p id="choose" class="m">
                {gettext(
                  "Short entries about what others here will need again. Agents get those that fit when they start on an issue, and can search all of them."
                )}
              </p>
          <% end %>
        </div>
      </div>

      <:foot>{foot(assigns)}</:foot>
    </Layouts.app>
    """
  end

  defp foot(%{found: nil} = assigns) do
    count = ngettext("1 entry", "%{count} entries", length(assigns.entries))

    if :keep_knowledge in assigns.space.may,
      do: count,
      else: count <> ". " <> gettext("Someone who keeps the knowledge here accepts new ones.")
  end

  defp foot(%{found: found}) do
    count = length(found.words) + length(found.meaning)

    if found.vector,
      do:
        ngettext(
          "1 found, by words and by meaning",
          "%{count} found, by words and by meaning",
          count
        ),
      else:
        ngettext(
          "1 found, only by words, because the model for meanings isn't there",
          "%{count} found, only by words, because the model for meanings isn't there",
          count
        )
  end

  attr :found, :map, required: true
  attr :entry, :any, required: true

  defp results(assigns) do
    ~H"""
    <div id="found">
      <h4 :if={@found.words != []}>{gettext("Same words")}</h4>
      <.item :for={e <- @found.words} entry={e} open={@entry} where?={true} />
      <h4 :if={@found.meaning != []}>{gettext("Similar meaning")}</h4>
      <.item :for={e <- @found.meaning} entry={e} open={@entry} where?={true} />
      <p :if={@found.words == [] && @found.meaning == []} id="nothing-found" class="empty">
        {gettext("Nothing here says that, in these words or others.")}
      </p>
    </div>
    """
  end

  attr :entry, :map, required: true
  attr :open, :any, required: true
  attr :depth, :integer, default: 0
  attr :where?, :boolean, default: false

  defp item(assigns) do
    ~H"""
    <.link
      id={"pick-#{@entry.id}"}
      class="pick"
      style={"padding-left: #{10 + 15 * @depth}px"}
      patch={entry_path(@entry)}
      aria-current={@open && @open.id == @entry.id && "true"}
    >
      <span>
        {@entry.title}
        <.state :if={@entry.state != :accepted} state={@entry.state} />
        <span :if={@where?} class="d">{folder_path(@entry.folder)}</span>
      </span>
    </.link>
    """
  end

  attr :folders, :list, required: true
  attr :entries, :list, required: true
  attr :unfolded, :any, required: true
  attr :folder, :any, required: true
  attr :entry, :any, required: true
  attr :above, :any, required: true
  attr :depth, :integer, required: true

  defp tree(assigns) do
    here = for f <- assigns.folders, Folder.above(f.path) == assigns.above, do: f
    assigns = assign(assigns, :here, here)

    ~H"""
    <div :for={f <- @here}>
      <button
        id={"folder-#{f.id}"}
        type="button"
        class="pick folder"
        style={"padding-left: #{10 + 15 * @depth}px"}
        phx-click="folder"
        phx-value-folder={f.id}
        aria-expanded={"#{MapSet.member?(@unfolded, f.id)}"}
        aria-current={@folder && @folder.id == f.id && "true"}
      >
        <b>{Folder.name(f.path)}</b><span class="m">{count(@entries, f)}</span>
      </button>
      <div :if={MapSet.member?(@unfolded, f.id)}>
        <.tree
          folders={@folders}
          entries={@entries}
          unfolded={@unfolded}
          folder={@folder}
          entry={@entry}
          above={f.path}
          depth={@depth + 1}
        />
        <.item
          :for={e <- @entries}
          :if={e.folder_id == f.id}
          entry={e}
          open={@entry}
          depth={@depth + 1}
        />
      </div>
    </div>
    """
  end

  # Also those in the folders inside.
  defp count(entries, folder),
    do: Enum.count(entries, &(&1.folder != nil and Folder.within?(&1.folder.path, folder.path)))

  attr :folder, :map, required: true
  attr :folders, :list, required: true
  attr :entries, :list, required: true
  attr :space, :map, required: true
  attr :sure?, :boolean, required: true

  defp folder(assigns) do
    inside = for f <- assigns.folders, Folder.above(f.path) == assigns.folder.path, do: f
    here = for e <- assigns.entries, e.folder_id == assigns.folder.id, do: e
    assigns = assign(assigns, inside: inside, here: here)

    ~H"""
    <div id="folder">
      <span class="m">{folder_path(Folder.above(@folder.path) || gettext("Folder"))}</span>
      <h3>{Folder.name(@folder.path)}</h3>
      <div :for={f <- @inside} class="line">
        <.link class="link" patch={~p"/spaces/#{@space.id}/knowledge?folder=#{f.id}"}>{Folder.name(
          f.path
        )}</.link>
        <span class="m">
          {ngettext("Folder, 1 entry", "Folder, %{count} entries", count(@entries, f))}
        </span>
      </div>
      <div :for={e <- @here} class="line">
        <.link class="link" patch={entry_path(e)}>{e.title}</.link>
        <span class="m">{if e.state == :proposed, do: gettext("Waits to be accepted"), else: used(e)}</span>
      </div>
      <p :if={@inside == [] && @here == []} class="m">{gettext("This folder is empty.")}</p>
      <div :if={:post in @space.may && !@sure?} class="acts">
        <.button id="folder-inside" class="btn small" phx-click="doing" phx-value-what="folder">{gettext(
          "New folder inside"
        )}</.button>
        <.button id="rename-folder" class="btn small" phx-click="doing" phx-value-what="rename">{gettext(
          "Rename"
        )}</.button>
        <.button id="deleting-folder" class="btn small" phx-click="doing" phx-value-what="delete">{gettext(
          "Delete folder…"
        )}</.button>
      </div>
      <.confirm
        :if={@sure?}
        id="confirm-delete"
        title={gettext("Delete this folder?")}
        event="delete-folder"
        yes={gettext("Delete it")}
      >
        {gettext("No entry gets lost. What is in it goes into the folder around it.")}
      </.confirm>
    </div>
    """
  end

  defp used(%{used: 0}), do: gettext("Not used yet")
  defp used(e), do: ngettext("Used by agents 1 time", "Used by agents %{count} times", e.used)

  attr :entry, :map, required: true
  attr :folders, :list, required: true
  attr :space, :map, required: true
  attr :me, :map, required: true

  defp entry(assigns) do
    %{entry: entry, space: space, me: me} = assigns
    keeps? = :keep_knowledge in space.may
    mine? = entry.by_id == me.id and entry.state == :proposed and :post in space.may
    assigns = assign(assigns, keeps?: keeps?, edit?: keeps? or mine?)

    ~H"""
    <article id={"entry-#{@entry.id}"}>
      <.state state={@entry.state} /> <span class="m">{folder_path(@entry.folder)}</span>
      <h3>{@entry.title}</h3>
      <p class="said">{@entry.text}</p>
      <div :if={@keeps? || @entry.state == :proposed} class="acts">
        <span :if={!@keeps?} id="waits" class="m">
          {gettext("Agents can't use it until someone accepts it.")}
        </span>
        <.button
          :if={@keeps? && @entry.state != :accepted}
          id="accept"
          class="btn primary"
          phx-click="decide"
          phx-value-state="accepted"
          phx-value-edits={@entry.edits}
        >{if @entry.state == :proposed, do: gettext("Accept"), else: gettext("Accept it again")}</.button>
        <.button
          :if={@keeps? && @entry.state == :proposed}
          id="reject"
          phx-click="decide"
          phx-value-state="rejected"
          phx-value-edits={@entry.edits}
        >{gettext("Reject")}</.button>
        <.button
          :if={@keeps? && @entry.state == :accepted}
          id="outdate"
          class="btn small"
          phx-click="decide"
          phx-value-state="outdated"
          phx-value-edits={@entry.edits}
        >{gettext("It isn't true any more")}</.button>
        <.button
          :if={@edit?}
          id="edit"
          class="btn small"
          phx-click="doing"
          phx-value-what="edit"
        >{gettext("Change it")}</.button>
      </div>
      <dl>
        <div>
          <dt>{gettext("Folder")}</dt>
          <dd>
            <.pick
              :if={:post in @space.may}
              id="move"
              event="move"
              name="folder"
              saved={@entry.folder_id || ""}
              options={folder_options(@folders)}
              label={gettext("Folder")}
            />
            <span :if={:post not in @space.may}>{folder_path(@entry.folder)}</span>
          </dd>
        </div>
        <div>
          <dt>{gettext("Written by")}</dt>
          <dd><.who member={@entry.by} /></dd>
        </div>
        <div :if={@entry.decided_by && @entry.decided_by_id != @entry.by_id}>
          <dt>{decided(@entry.state)}</dt>
          <dd><.who member={@entry.decided_by} /></dd>
        </div>
        <div :if={@entry.issue || @entry.meeting}>
          <dt>{gettext("Learned from")}</dt>
          <dd>
            <.link
              :if={@entry.issue}
              id="from-issue"
              class="link"
              navigate={~p"/spaces/#{@space.id}/board/#{@entry.issue.number}"}
            >{@entry.issue.ref} {@entry.issue.title}</.link>
            <.link
              :if={@entry.meeting}
              id="from-meeting"
              class="link"
              navigate={AgentboardWeb.MeetingParts.meeting_path(@entry.meeting)}
            >{@entry.meeting.title}</.link>
          </dd>
        </div>
        <div>
          <dt>{gettext("Last changed")}</dt>
          <dd>
            <.time
              id={"changed-#{@entry.id}-#{DateTime.to_unix(@entry.updated_at)}"}
              at={@entry.updated_at}
            />
          </dd>
        </div>
        <div>
          <dt>{gettext("Used")}</dt>
          <dd id="used">{used(@entry)}</dd>
        </div>
      </dl>
    </article>
    """
  end

  defp decided(:accepted), do: gettext("Accepted by")
  defp decided(:rejected), do: gettext("Rejected by")
  defp decided(_), do: gettext("Decided by")

  defp folder_options(folders, none \\ gettext("No folder")),
    do: [{none, ""} | for(f <- folders, do: {folder_path(f), f.id})]

  attr :form, :map, required: true
  attr :folders, :list, required: true
  attr :from, :map, required: true
  attr :same, :any, required: true
  attr :edit?, :boolean, required: true
  attr :space, :map, required: true

  defp entry_form(assigns) do
    ~H"""
    <.form for={@form} id="entry-form" class="stack" phx-change="typing" phx-submit="save-entry">
      <h3>{if @edit?, do: gettext("Change this entry"), else: gettext("New entry")}</h3>
      <div :if={@from[:gap]} id="about-gap" class="box">
        <b>{@from.gap.question}</b>
        <p>
          {ngettext(
            "%{name} looked for this and found nothing.",
            "Agents looked for this %{count} times and found nothing. %{name} asked last.",
            @from.gap.times,
            name: @from.gap.member.name
          )}
        </p>
        <div class="acts">
          <.button type="button" id="not-needed" class="btn small" phx-click="not-needed">{gettext(
            "Nobody has to write this down"
          )}</.button>
        </div>
      </div>
      <p :if={@from[:issue]} id="about-issue" class="box">
        {gettext("Learned from %{ref} %{title}", ref: @from.issue.ref, title: @from.issue.title)}
      </p>
      <p :if={@from[:meeting]} id="about-meeting" class="box">
        {gettext("Learned from the meeting %{title}", title: @from.meeting.title)}
      </p>
      <.input
        field={@form[:title]}
        label={gettext("What should others know?")}
        maxlength="200"
        required
        phx-mounted={JS.focus()}
      />
      <.input
        field={@form[:text]}
        type="textarea"
        rows="8"
        label={gettext("Explain it in a few sentences")}
        maxlength={Entry.longest()}
        required
      />
      <.input
        :if={!@edit?}
        field={@form[:folder]}
        type="select"
        label={gettext("Folder")}
        options={folder_options(@folders)}
      />
      <div :if={@same} id="same" class="box risk">
        <b>{gettext("There may be an entry like this already")}</b>
        <p>
          <.link class="link" href={entry_path(@same)} target="_blank">{@same.title}</.link>
        </p>
        <p>{gettext("With two answers, nobody knows which one counts.")}</p>
      </div>
      <div class="acts">
        <.button id="save" variant="primary">{if @same,
          do: gettext("Save anyway"),
          else: gettext("Save")}</.button>
        <.button :if={@edit?} type="button" phx-click="doing" phx-value-what="nothing">{gettext(
          "Cancel"
        )}</.button>
        <.button :if={!@edit?} patch={~p"/spaces/#{@space.id}/knowledge"}>{gettext("Cancel")}</.button>
      </div>
    </.form>
    """
  end

  attr :form, :map, required: true
  attr :folders, :list, required: true
  attr :rename?, :boolean, required: true

  defp folder_form(assigns) do
    ~H"""
    <.form for={@form} id="folder-form" class="stack" phx-change="typing" phx-submit="save-folder">
      <.input
        field={@form[:name]}
        label={if @rename?, do: gettext("New name"), else: gettext("Name of the folder")}
        maxlength={Folder.longest()}
        required
        phx-mounted={JS.focus()}
      />
      <.input
        :if={!@rename?}
        field={@form[:inside]}
        type="select"
        label={gettext("Inside")}
        options={folder_options(@folders, gettext("The top level"))}
      />
      <div class="acts">
        <.button id="save-folder" variant="primary">{gettext("Save")}</.button>
        <.button type="button" phx-click="doing" phx-value-what="nothing">{gettext("Cancel")}</.button>
      </div>
    </.form>
    """
  end
end
