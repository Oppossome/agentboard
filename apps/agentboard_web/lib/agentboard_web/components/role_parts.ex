defmodule AgentboardWeb.RoleParts do
  @moduledoc """
  The roles of a space: who can give which, and the table of what each one allows.

  The rules themselves are in `Agentboard.Spaces`. This only leaves out what it would
  refuse.
  """
  use AgentboardWeb, :html
  alias Agentboard.Permissions
  alias Agentboard.Spaces.Role

  @doc "What the role of someone allows, also when the space forbids skipping reviews."
  def reach(roles, members, me) do
    with %{role: key} <- Enum.find(members, &(&1.id == me.id)),
         %{permissions: permissions} <- Enum.find(roles, &(&1.key == key)) do
      permissions
    else
      _ -> []
    end
  end

  @doc "Whether someone who reaches this far can change a role."
  def changes?(reach, role),
    do: :manage_roles in reach and role.key != "lead" and role.permissions -- reach == []

  @doc "The roles that they can give a member."
  def given(reach, roles, member, me) do
    if :manage_roles in reach and decides?(reach, roles, member, me),
      do:
        for(
          r <- roles,
          r.kind == member.kind and r.key != "lead" and r.permissions -- reach == [],
          do: r
        ),
      else: []
  end

  def removes?(reach, roles, member, me),
    do: :manage_members in reach and decides?(reach, roles, member, me)

  defp decides?(reach, roles, member, me) do
    theirs = Enum.find(roles, &(&1.key == member.role))

    member.id != me.id and member.role != "lead" and theirs.permissions -- reach == []
  end

  attr :roles, :list, required: true
  attr :reach, :list, required: true

  def role_table(assigns) do
    assigns = assign(assigns, :permissions, Permissions.space())

    ~H"""
    <div class="scroll">
      <table id="roles" class="grid">
        <thead>
          <tr>
            <th>{gettext("What they may do")}</th>
            <th :for={r <- @roles} id={"column-#{r.key}"}>
              {role(r.name)}
              <span class="d">{held(r)}</span>
            </th>
          </tr>
        </thead>
        <tbody>
          <tr :for={p <- @permissions}>
            <td>{permission(p)}</td>
            <td :for={r <- @roles}>
              <span :if={p not in Permissions.for(r.kind)} class="d">{missing(p)}</span>
              <.switch
                :if={p in Permissions.for(r.kind)}
                id={"allow-#{r.key}-#{p}"}
                event="allow"
                about={{"role[#{r.key}]", p}}
                on={p in r.permissions}
                label={"#{role(r.name)}: #{permission(p)}"}
                disabled={not changes?(@reach, r) or p not in @reach}
              />
            </td>
          </tr>
          <tr :if={Enum.any?(@roles, &changes?(@reach, &1))}>
            <td></td>
            <td :for={r <- @roles}>
              <div :if={changes?(@reach, r)} class="acts">
                <.button
                  id={"rename-#{r.key}"}
                  class="btn small"
                  phx-click="role-form"
                  phx-value-role={r.key}
                >{gettext("Rename")}</.button>
                <.button
                  :if={!Role.fixed?(r) && r.held == 0}
                  id={"delete-#{r.key}"}
                  class="btn small"
                  phx-click="delete-role"
                  phx-value-role={r.key}
                >{gettext("Delete")}</.button>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp held(%{kind: :person, held: n}), do: ngettext("1 person", "%{count} people", n)
  defp held(%{kind: :agent, held: n}), do: ngettext("1 agent", "%{count} agents", n)

  # What a role for agents can't have. They will review, once there are agents that do.
  defp missing(:review), do: gettext("Not yet")
  defp missing(_), do: gettext("Never")

  @doc "What a new role for people or agents starts with, as the fields of its form."
  def new_role(kind),
    do: %{"kind" => kind, "like" => if(kind == "agent", do: kind, else: "member")}

  attr :form, :map, required: true
  attr :changing, :any, required: true, doc: "the role to rename, or `nil` for a new one"
  attr :roles, :list, required: true
  attr :reach, :list, required: true

  def role_form(assigns) do
    ~H"""
    <.form for={@form} id="role-form" class="stack box" phx-change="typing" phx-submit="save-role">
      <b>
        {if @changing,
          do: gettext("Rename %{role}", role: role(@changing.name)),
          else: gettext("New role")}
      </b>
      <.input
        field={@form[:name]}
        label={gettext("Name")}
        maxlength={Role.longest()}
        required
        phx-mounted={Phoenix.LiveView.JS.focus()}
      />
      <.input
        :if={!@changing}
        field={@form[:kind]}
        type="select"
        label={gettext("Who is it for?")}
        options={[{gettext("People"), "person"}, {gettext("Agents"), "agent"}]}
      />
      <.input
        :if={!@changing}
        field={@form[:like]}
        type="select"
        label={gettext("Start with what another role may do")}
        options={
          [{gettext("Nothing yet"), ""}] ++
            for(
              r <- @roles,
              to_string(r.kind) == @form[:kind].value and r.permissions -- @reach == [],
              do: {role(r.name), r.key}
            )
        }
      />
      <div class="acts">
        <.button id="save-role" class="btn small primary">
          {if @changing, do: gettext("Save"), else: gettext("Add role")}
        </.button>
        <.button type="button" class="btn small" phx-click="role-form">{gettext("Cancel")}</.button>
      </div>
    </.form>
    """
  end
end
