defmodule AgentboardWeb.KnowledgeParts do
  @moduledoc "How knowledge looks outside of its own page, and the words for it."
  use AgentboardWeb, :html

  def entry_path(entry), do: ~p"/spaces/#{entry.space_id}/knowledge/#{entry.id}"

  defp state_name(:proposed), do: gettext("Proposed")
  defp state_name(:accepted), do: gettext("Accepted")
  defp state_name(:rejected), do: gettext("Rejected")
  defp state_name(:outdated), do: gettext("Outdated")

  @doc "The path of a folder, as people read it."
  def folder_path(nil), do: gettext("Not in a folder")
  def folder_path(%{path: path}), do: folder_path(path)
  def folder_path(path), do: String.replace(path, "/", " / ")

  attr :state, :atom, required: true

  def state(assigns) do
    ~H"""
    <span class={["chip", @state == :accepted && "ok", @state == :proposed && "warn"]}>{state_name(
      @state
    )}</span>
    """
  end

  attr :knowledge, :map, required: true, doc: "from `Agentboard.Knowledge.about_issue/2`"
  attr :issue, :map, required: true
  attr :space, :map, required: true

  @doc "What fits an issue, and what was learned from it."
  def knowledge(assigns) do
    ~H"""
    <section
      :if={@knowledge.fits != [] || @knowledge.learned != [] || :post in @space.may}
      id="knowledge"
    >
      <div class="sect">
        <h4>{gettext("Knowledge")}</h4>
        <.button
          :if={:post in @space.may}
          id="learned"
          class="btn calm"
          navigate={~p"/spaces/#{@space.id}/knowledge/new?issue=#{@issue.number}"}
        >{gettext("Write down what was learned")}</.button>
      </div>
      <div :for={e <- @knowledge.fits} id={"fits-#{e.id}"} class="line">
        <span>
          <.link class="link" navigate={entry_path(e)}>{e.title}</.link>
          <span class="d">{gettext("Seems to fit. Agents get it when they start.")}</span>
        </span>
      </div>
      <div :for={e <- @knowledge.learned} id={"learned-#{e.id}"} class="line">
        <span>
          <.link class="link" navigate={entry_path(e)}>{e.title}</.link>
          <span class="d">{gettext("Learned here")}</span>
        </span>
        <.state state={e.state} />
      </div>
    </section>
    """
  end
end
