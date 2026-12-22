defmodule AgentboardWeb.AgentRolesBrowserTest do
  @moduledoc "Whether the buttons and choices of agent roles work in a real browser."
  use AgentboardWeb.BrowserCase
  alias Agentboard.{AgentRoles, Desk, Notes, Runs, Spaces}
  alias AgentboardWeb.Browser

  setup %{browser: browser, server: port} do
    sam = owner(name: "sam")
    role("Engineer", model: "a/model")
    space = space(sam)
    {:ok, _} = Spaces.let_in_role(scope(sam), space.id, "Engineer")
    %{sam: scope(sam), space: space, port: port, page: logged_in(browser, port, sam)}
  end

  defp click(c, selector) do
    Browser.wait(c.page, "document.querySelector('.phx-connected #{selector}:not([disabled])')")
    Browser.eval(c.page, "document.querySelector('#{selector}').click()")
  end

  defp choose(c, selector, value) do
    Browser.wait(c.page, "document.querySelector('.phx-connected #{selector}')")

    Browser.eval(c.page, """
    (() => { const e = document.querySelector('#{selector}'); e.value = '#{value}'
    e.dispatchEvent(new Event('input', {bubbles: true})) })()
    """)
  end

  defp shows(c, selector, text) do
    Browser.wait(
      c.page,
      "document.querySelector('#{selector}')?.innerText.includes(#{Jason.encode!(text)})"
    )
  end

  test "the owner sets the limits and what a role may do", c do
    go(c.page, c.port, "/people/roles/engineer")
    click(c, "#most-engineer-less")
    shows(c, "#most-engineer", "2")
    click(c, "#budget-engineer-more")
    click(c, "#show-may")
    choose(c, "#may-engineer-commands select", "ask")
    shows(c, ".flash", "Saved for every agent")
    assert {:ok, %{most: 2, asks: [:commands]}} = AgentRoles.get(c.sam, "Engineer")
    # One that is only on or off.
    click(c, "#may-engineer-delegate input[type=checkbox]")
    Browser.wait(c.page, "document.querySelector('#may-engineer-delegate [data-saved=false]')")
    {:ok, role} = AgentRoles.get(c.sam, "Engineer")
    refute :delegate in role.allows
  end

  test "a note is corrected, put back and forgotten", c do
    {:ok, note} = Notes.teach(c.sam, c.space.id, "Engineer", "Use bash")
    go(c.page, c.port, "/people/roles/engineer?show=memory")
    click(c, "#note-#{note.id} .fix")
    choose(c, "#fix-form textarea", "Use sh")
    Browser.eval(c.page, "document.querySelector('#fix-form').requestSubmit()")
    shows(c, "#note-#{note.id}", "Corrected by sam")
    click(c, "#note-#{note.id} .restore")
    shows(c, ".flash", "earlier words")
    click(c, "#note-#{note.id} .forget")
    click(c, "#confirm-forget .danger")
    Browser.wait(c.page, "document.querySelector('#no-notes')")
  end

  test "a space limits a role, lets it go and lets it in again", c do
    go(c.page, c.port, "/spaces/#{c.space.id}/members")
    choose(c, "#limit-engineer select", "0")
    shows(c, "#crew-engineer", "paused in this space")
    choose(c, "#limit-engineer select", "")
    Browser.wait(c.page, "!document.querySelector('#crew-engineer .chip.warn')")
    click(c, "#crew-engineer .remove-role")
    Browser.wait(c.page, "document.querySelector('#no-crews')")
    choose(c, "#bring-in select", "role:Engineer")
    shows(c, "#crew-engineer", "Building")
  end

  test "a person lets agents take an issue again from the board", c do
    issue = issue(c.space)
    :ok = Desk.seen("r", [c.space.prefix], true)
    {run, _} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    :ok = Runs.stop(c.sam, run.id)
    go(c.page, c.port, "/spaces/#{c.space.id}/board/#{issue.number}")
    click(c, "#let-agents")
    shows(c, "#history", "Wants an agent with the role Engineer")
  end
end
