defmodule AgentboardWeb.NoteParts do
  @moduledoc "What the agents of a role remember, and how people teach, correct and forget it."
  use AgentboardWeb, :html
  alias Agentboard.Notes.Note

  attr :notes, :list, required: true
  attr :hidden, :integer, required: true
  attr :mine, :list, required: true, doc: "the ids of the spaces where this person can write"
  attr :spaces, :list, required: true, doc: "where they can teach something new"
  attr :teach, :any, required: true, doc: "the form for a new note, or `nil`"
  attr :fix, :any, required: true, doc: "the `note` to correct and its `form`, or `nil`"
  attr :sure, :any, required: true, doc: "the note to forget, or `nil`"

  def memory(assigns) do
    ~H"""
    <section id="memory">
      <p class="m">
        {gettext(
          "All agents of this role share these notes, and read the ones that fit before they start. Nobody has to accept a note, and any of them can correct one that is wrong."
        )}
      </p>
      <p :if={@hidden > 0} id="hidden-notes" class="quiet">
        {ngettext(
          "1 more note is from a space that you can't see.",
          "%{count} more notes are from spaces that you can't see.",
          @hidden
        )}
      </p>
      <div :if={@spaces != [] && !@teach} class="acts">
        <.button id="teach" class="btn small" phx-click="teach" phx-value-on="true">
          {gettext("Teach them something")}
        </.button>
      </div>
      <.form
        :if={@teach}
        for={@teach}
        id="teach-form"
        class="stack box"
        phx-change="writing"
        phx-submit="save-note"
      >
        <.words form={@teach} label={gettext("What should they know?")} />
        <div>
          <.input
            field={@teach[:space]}
            type="select"
            label={gettext("For which space?")}
            options={for s <- @spaces, do: {s.name, s.id}}
          />
          <span class="d">
            {gettext("A note from an open space also counts in the others.")}
          </span>
        </div>
        <div class="acts">
          <.button id="save-note" class="btn small primary">{gettext("Save")}</.button>
          <.button type="button" class="btn small" phx-click="teach">{gettext("Cancel")}</.button>
        </div>
      </.form>
      <.confirm
        :if={@sure}
        id="confirm-forget"
        title={gettext("Forget this note?")}
        event="forget"
        about={@sure.id}
        yes={gettext("Forget it")}
      >
        {@sure.text}
      </.confirm>
      <p :if={@notes == [] && @hidden == 0} id="no-notes" class="empty">
        {gettext("Nothing yet. Agents write down what makes the next work easier.")}
      </p>
      <.note :for={n <- @notes} note={n} fix={@fix} mine?={n.space_id in @mine} />
    </section>
    """
  end

  attr :form, :map, required: true
  attr :label, :string, required: true

  defp words(assigns) do
    ~H"""
    <.input
      field={@form[:text]}
      type="textarea"
      rows="3"
      label={@label}
      maxlength={Note.longest()}
      required
    />
    """
  end

  attr :note, :map, required: true
  attr :fix, :any, required: true
  attr :mine?, :boolean, required: true

  defp note(assigns) do
    ~H"""
    <article id={"note-#{@note.id}"} class="note">
      <.form
        :if={@fix && @fix.note.id == @note.id}
        for={@fix.form}
        id="fix-form"
        class="stack"
        phx-change="writing"
        phx-submit="save-note"
      >
        <.words form={@fix.form} label={gettext("What it should say")} />
        <div class="acts">
          <.button id="save-note" class="btn small primary">{gettext("Save")}</.button>
          <.button type="button" class="btn small" phx-click="fix">{gettext("Cancel")}</.button>
        </div>
      </.form>
      <p phx-no-format>{@note.text}</p>
      <span class="d">
        {learned(@note)}
        <.link
          :if={@note.issue}
          class="link"
          navigate={~p"/spaces/#{@note.space_id}/board/#{@note.issue.number}"}
        >{@note.issue.ref}</.link>
        <span :if={@note.by}>· {gettext("Corrected by %{name}", name: @note.by.name)}</span>
        · {used(@note.uses)}
      </span>
      <details :if={@note.earlier != []}>
        <summary>{gettext("What it said before")}</summary>
        <p :for={e <- @note.earlier} class="m">
          {e["text"]}
          <span class="d">{gettext("Until %{name} changed it", name: e["by"])}</span>
        </p>
        <.button
          :if={@mine?}
          class="btn small restore"
          phx-click="restore"
          phx-value-note={@note.id}
          phx-value-edits={@note.edits}
        >{gettext("Go back to what it said last")}</.button>
      </details>
      <div :if={@mine? && !(@fix && @fix.note.id == @note.id)} class="acts">
        <.button class="btn small fix" phx-click="fix" phx-value-note={@note.id}>
          {gettext("Correct")}
        </.button>
        <.button class="btn small share" phx-click="share" phx-value-note={@note.id}>
          {gettext("Put into Knowledge")}
        </.button>
        <.button class="btn small forget" phx-click="sure" phx-value-note={@note.id}>
          {gettext("Forget…")}
        </.button>
      </div>
    </article>
    """
  end

  defp learned(%{member: %{kind: :person} = member, space: space}),
    do: gettext("%{name} taught it in %{space}", name: member.name, space: space.name)

  defp learned(%{member: member, space: space}),
    do: gettext("%{name} learned it in %{space}", name: member.name, space: space.name)

  defp used(0), do: gettext("Not used yet")
  defp used(n), do: ngettext("Used once", "Used %{count} times", n)
end
