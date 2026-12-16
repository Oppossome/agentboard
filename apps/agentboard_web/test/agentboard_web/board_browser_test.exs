defmodule AgentboardWeb.BoardBrowserTest do
  @moduledoc "The board and the workflow, where what the browser itself keeps matters."
  use AgentboardWeb.BrowserCase
  alias Agentboard.{Issues, Workflows}
  alias AgentboardWeb.Browser

  setup %{browser: browser, server: server} do
    [sam, dana] = [person(), person()]
    space = space(sam, :private, [dana])
    page = logged_in(browser, server, sam)
    %{page: page, sam: sam, dana: dana, space: space}
  end

  defp choose(page, where, value) do
    Browser.eval(page, """
    (() => {
      const select = document.querySelector("#{where}")
      select.focus()
      select.value = "#{value}"
      select.dispatchEvent(new Event("input", {bubbles: true}))
      select.dispatchEvent(new Event("change", {bubbles: true}))
    })()
    """)
  end

  defp click(page, where), do: Browser.eval(page, "document.querySelector('#{where}').click()")

  test "a choice that is refused doesn't stay on the screen", c do
    {:ok, _} = Workflows.require_person(scope(owner()), "data", true)
    go(c.page, c.server, "/spaces/#{c.space.id}/workflow")
    # Without this one, no person would look at data.
    click(c.page, "#flow-final")
    Browser.wait(c.page, "document.querySelector('#flow-final[aria-current]')")

    for _ <- 1..2 do
      choose(c.page, "#set-who select", "agent:Reviewer")
      Browser.wait(c.page, "document.querySelector('#flash-error')")
      Browser.wait(c.page, "document.querySelector('#set-who select').value === 'person'")
      click(c.page, "#flash-error button")
      Browser.wait(c.page, "!document.querySelector('#flash-error')")
    end

    # The same when someone thinks again.
    click(c.page, "#switch-0 input[type=checkbox]")
    Browser.wait(c.page, "document.querySelector('#confirm-off')")
    click(c.page, "#confirm-off button:not(.danger)")
    Browser.wait(c.page, "!document.querySelector('#confirm-off')")
    Browser.wait(c.page, "document.querySelector('#switch-0 input[type=checkbox]').checked")

    choose(c.page, "#preset select", "No review")
    Browser.wait(c.page, "document.querySelector('#confirm-preset')")
    click(c.page, "#confirm-preset button:not(.danger)")
    Browser.wait(c.page, "!document.querySelector('#confirm-preset')")
    Browser.wait(c.page, "document.querySelector('#preset select').value === ''")
  end

  test "what someone is writing stays when the issue changes", c do
    issue = issue(c.space)
    go(c.page, c.server, "/spaces/#{c.space.id}/board/1")
    Browser.eval(c.page, "document.querySelector('#write input').focus()")
    Browser.type(c.page, "Half a tho")
    {:ok, _} = Issues.claim(scope(c.dana), issue.id)
    Browser.wait(c.page, "!document.querySelector('#claim')")
    Browser.type(c.page, "ught")

    assert Browser.eval(c.page, "document.querySelector('#write input').value") ==
             "Half a thought"

    Browser.enter(c.page)

    Browser.wait(
      c.page,
      "document.querySelector('#history .said')?.textContent === 'Half a thought'"
    )

    Browser.wait(c.page, "document.querySelector('#write input').value === ''")
    assert Browser.eval(c.page, "document.activeElement.closest('#write') !== null")

    # The history goes along to the page and back.
    count = "document.querySelectorAll('#history .item').length"
    before = Browser.eval(c.page, count)

    for where <- ["#panel .ptop a", "#history"] do
      if where == "#history",
        do: Browser.eval(c.page, "history.back()"),
        else: click(c.page, where)

      Browser.wait(c.page, "#{where == "#history"} === !!document.querySelector('#panel')")
      Browser.wait(c.page, "#{count} === #{before}")
    end
  end
end
