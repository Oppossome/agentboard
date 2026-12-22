defmodule AgentboardWeb.PeopleParts do
  @moduledoc "What the pages about people and agents have in common."
  use AgentboardWeb, :html
  alias Agentboard.Members.AgentRole
  alias Agentboard.Permissions

  attr :current, :atom,
    required: true,
    doc: "`:everyone`, `:people`, `:agents`, `:roles` or nothing"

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
    <.nav id="menu-roles" navigate={~p"/people/roles"} current={@current == :roles}>
      {gettext("Agent roles")}
    </.nav>
    """
  end

  attr :form, :map, required: true

  @doc "What the owner sets up for an agent role, besides its name."
  def role_fields(assigns) do
    ~H"""
    <.input field={@form[:about]} label={gettext("What is it for?")} maxlength="100" />
    <div>
      <.input
        field={@form[:model]}
        label={gettext("Model its agents run on")}
        placeholder="anthropic/claude-sonnet-5.5"
        autocapitalize="none"
        autocomplete="off"
        spellcheck="false"
        maxlength="100"
      />
      <span class="d">
        {gettext("As OpenRouter calls it. Without one, its agents don't work or answer.")}
      </span>
    </div>
    <.input
      field={@form[:most]}
      type="number"
      min="0"
      max={AgentRole.most()}
      label={gettext("How many can work at once")}
      required
    />
    <.input
      field={@form[:dollars]}
      type="number"
      min="0"
      max="100000"
      step="0.01"
      label={gettext("Dollars a day, for all of them together")}
      required
    />
    """
  end

  @doc "What is saved of a role, as the fields of `role_fields/1`."
  def saved(role) do
    # 5 and 0.25, not 5.0.
    dollars =
      role.budget
      |> Decimal.new()
      |> Decimal.div(1_000_000)
      |> Decimal.normalize()
      |> Decimal.to_string(:normal)

    %{"about" => role.about, "model" => role.model, "most" => role.most, "dollars" => dollars}
  end

  attr :role, :map, required: true
  attr :working, :integer, required: true

  @doc "How many of a role are at work, of how many that can be."
  def places(assigns) do
    ~H"""
    <span class={[
      "chip",
      @working > 0 && "ok",
      (@role.most == 0 or @role.model == nil) && "warn"
    ]}>
      {cond do
        @role.model == nil -> gettext("No model yet")
        @role.most == 0 -> gettext("Paused")
        true -> gettext("%{n} of %{most} at work", n: @working, most: @role.most)
      end}
    </span>
    """
  end

  @doc """
  Why no agent of a role starts on something, in words, see `Agentboard.Issues.for_agents/2`.
  Also takes the text that is stored in an event.
  """
  def why_not(role, why) when is_atom(why), do: why_not(role, to_string(why))

  def why_not(role, "full"),
    do: gettext("Waits until an agent with the role %{role} is free", role: role)

  def why_not(role, "not_let_in"), do: gettext("%{role} isn't let into this space", role: role)
  def why_not(role, "no_model"), do: gettext("%{role} has no model yet", role: role)
  def why_not(role, "no_files"), do: gettext("%{role} may not change files here", role: role)

  def why_not(role, "no_money"),
    do: gettext("%{role} has used up its money for today", role: role)

  def why_not(role, "paused"), do: gettext("%{role} is paused", role: role)
  def why_not(role, "paused_here"), do: gettext("%{role} is paused in this space", role: role)
  def why_not(role, "unknown"), do: gettext("There is no agent role %{role} any more", role: role)

  def why_not(_, "no_money_here"),
    do: gettext("The agents here have used up their money for today")

  def why_not(role, "stopped"),
    do:
      gettext(
        "Someone took it from %{role}, so it waits until someone takes it or lets agents take it again",
        role: role
      )

  def why_not(role, "tried"),
    do:
      gettext(
        "Too many agents gave it back as %{role}. Someone takes it, or lets agents try again",
        role: role
      )

  attr :role, :map, required: true
  attr :change?, :boolean, required: true

  @doc "What a role may do, in every space. The rules of a space can allow less."
  def may_list(assigns) do
    assigns = assign(assigns, :permissions, Permissions.agent_role())

    ~H"""
    <div id="may">
      <div :for={p <- @permissions} class="line">
        <b>{permission(p)}</b>
        <.pick
          :if={p in Permissions.ask()}
          id={"may-#{@role.slug}-#{p}"}
          class={"may-#{how(@role, p)}"}
          event="allow"
          name={"may[#{@role.slug}][#{p}]"}
          saved={how(@role, p)}
          options={[
            {gettext("On its own"), "true"},
            {gettext("Ask first"), "ask"},
            {gettext("No"), "false"}
          ]}
          label={"#{@role.name}: #{permission(p)}"}
          disabled={!@change?}
        />
        <.switch
          :if={p not in Permissions.ask()}
          id={"may-#{@role.slug}-#{p}"}
          event="allow"
          about={{"role[#{@role.slug}]", p}}
          on={p in @role.allows}
          label={"#{@role.name}: #{permission(p)}"}
          disabled={!@change?}
        />
      </div>
    </div>
    """
  end

  defp how(role, permission) do
    cond do
      permission in role.asks -> "ask"
      permission in role.allows -> "true"
      true -> "false"
    end
  end
end
