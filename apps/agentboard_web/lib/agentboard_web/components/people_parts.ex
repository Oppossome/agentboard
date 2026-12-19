defmodule AgentboardWeb.PeopleParts do
  @moduledoc "What the pages about people and agents have in common."
  use AgentboardWeb, :html
  alias Agentboard.Permissions

  attr :current, :atom,
    required: true,
    doc: "`:everyone`, `:people`, `:agents`, `:work`, `:jobs` or nothing"

  def people_menu(assigns) do
    ~H"""
    <div class="mtop">
      <b>{gettext("People")}</b>
      <span class="d">{gettext("Everyone in the organisation")}</span>
    </div>
    <h4>{gettext("Directory")}</h4>
    <.nav id="menu-everyone" navigate={~p"/people"} current={@current == :everyone}>
      {gettext("Everyone")}
    </.nav>
    <.nav id="menu-people" navigate={~p"/people?show=people"} current={@current == :people}>
      {gettext("People")}
    </.nav>
    <.nav id="menu-agents" navigate={~p"/people?show=agents"} current={@current == :agents}>
      {gettext("Agents")}
    </.nav>
    <h4>{gettext("Agents at work")}</h4>
    <.nav id="menu-work" navigate={~p"/people/work"} current={@current == :work}>
      {gettext("Who works for whom")}
    </.nav>
    <.nav id="menu-jobs" navigate={~p"/people/jobs"} current={@current == :jobs}>
      {gettext("Agent jobs")}
    </.nav>
    """
  end

  attr :form, :map, required: true
  attr :jobs, :list, required: true

  @doc "What only an agent has."
  def agent_fields(assigns) do
    ~H"""
    <.input
      field={@form[:job]}
      type="select"
      label={gettext("Job")}
      options={for j <- @jobs, do: {j.name, j.name}}
    />
    <div>
      <.input
        field={@form[:model]}
        label={gettext("Model it runs on")}
        placeholder="anthropic/claude-sonnet-5.5"
        autocapitalize="none"
        autocomplete="off"
        spellcheck="false"
        maxlength="100"
      />
      <span class="d">
        {gettext("As OpenRouter calls it. Without one, the agent doesn't work or answer.")}
      </span>
    </div>
    <.input
      field={@form[:dollars]}
      type="number"
      min="0"
      max="100000"
      step="0.01"
      label={gettext("Dollars it can spend in a day")}
      required
    />
    """
  end

  attr :jobs, :list, required: true
  attr :change?, :boolean, required: true

  def job_table(assigns) do
    assigns = assign(assigns, :permissions, Permissions.job())

    ~H"""
    <div class="scroll">
      <table id="jobs" class="grid">
        <thead>
          <tr>
            <th>{gettext("What they may do")}</th>
            <th :for={{j, i} <- Enum.with_index(@jobs)}>
              {j.name}<span :if={!@change?} class="d">{j.about}</span>
              <button
                :if={@change?}
                id={"describe-#{i}"}
                type="button"
                class="d link about"
                phx-click="describe"
                phx-value-job={i}
                aria-label={gettext("Change what %{job} is for", job: j.name)}
              >
                {if j.about == "", do: gettext("Say what it's for"), else: j.about}
              </button>
            </th>
          </tr>
        </thead>
        <tbody>
          <tr :for={p <- @permissions}>
            <td>{permission(p)}</td>
            <td :for={{j, i} <- Enum.with_index(@jobs)}>
              <.pick
                :if={p in Permissions.ask()}
                id={"job-#{i}-#{p}"}
                event="allow"
                name={"may[#{i}][#{p}]"}
                saved={how(j, p)}
                options={[
                  {gettext("On its own"), "true"},
                  {gettext("Ask first"), "ask"},
                  {gettext("No"), "false"}
                ]}
                label={"#{j.name}: #{permission(p)}"}
                disabled={!@change?}
              />
              <.switch
                :if={p not in Permissions.ask()}
                id={"job-#{i}-#{p}"}
                event="allow"
                about={{"job[#{i}]", p}}
                on={p in j.allows}
                label={"#{j.name}: #{permission(p)}"}
                disabled={!@change?}
              />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp how(job, permission) do
    cond do
      permission in job.asks -> "ask"
      permission in job.allows -> "true"
      true -> "false"
    end
  end
end
