defmodule AgentboardWeb.BoardBrowserTest do
  @moduledoc "The board and the workflow, where what the browser itself keeps matters."
  use AgentboardWeb.BrowserCase
  alias Agentboard.{Epics, Issues, Workflows}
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

  test "columns keep their width, and an opened card comes into view", c do
    {:ok, epic} = Epics.create(scope(c.sam), c.space.id, %{name: "Pay"})
    issue = issue(c.space)
    issue(c.space)
    {:ok, _} = Issues.edit(scope(c.sam), issue.id, 0, %{epic: epic.id})
    {:ok, issue} = Issues.claim(scope(c.dana), issue.id)
    {:ok, _} = Issues.result(scope(c.dana), issue.id, issue.turn, :passed)

    go(c.page, c.server, "/spaces/#{c.space.id}/board")
    widths = "[...document.querySelectorAll('.cols section')].map(s => s.offsetWidth)"
    assert Enum.all?(Browser.eval(c.page, widths), &(&1 >= 264))

    seen = """
    (() => {
      const [card, all] = [".card[aria-current]", ".cols"].map(w =>
        document.querySelector(w).getBoundingClientRect())
      return card.left >= all.left && card.right <= all.right
    })()
    """

    click(c.page, "#card-1")
    Browser.wait(c.page, "document.querySelector('#panel') && #{seen}")

    choose(c.page, "#one-epic select", epic.id)
    Browser.wait(c.page, "location.search === '?epic=#{epic.id}'")
    Browser.wait(c.page, "!document.querySelector('#card-2')")
    # The browser goes back, and the choice with it.
    Browser.eval(c.page, "history.back()")
    Browser.wait(c.page, "document.querySelector('#card-2')")
    Browser.wait(c.page, "document.querySelector('#one-epic select').value === ''")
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
