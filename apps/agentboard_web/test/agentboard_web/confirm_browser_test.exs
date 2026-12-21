defmodule AgentboardWeb.ConfirmBrowserTest do
  @moduledoc """
  Whether a question before something that can't be undone tells the server what it's about.
  Only a browser shows that: it adds things to a click that the other tests don't.
  """
  use AgentboardWeb.BrowserCase
  alias Agentboard.{Desk, Handovers, Issues, Runs, Workflows}
  alias AgentboardWeb.Browser

  setup %{browser: browser, server: port} do
    sam = person(name: "sam")
    ada = agent(name: "ada", model: "a/model")
    bob = agent(name: "bob", model: "a/model")
    space = space(sam, :open, [ada, bob])
    attrs = %{title: "Shop", kind: "feature", member: ada.id}
    {:ok, whole} = Issues.create(scope(sam), space.id, attrs)
    :ok = Desk.seen("r", [space.prefix], true)
    {_, run} = Desk.next(runner: "r", projects: [space.prefix], sandbox: true)
    page = logged_in(browser, port, sam)
    Browser.wait(page, "document.querySelector('.phx-connected')")
    url = "http://localhost:#{port}"
    %{sam: scope(sam), ada: ada, space: space, whole: whole, run: run, page: page, url: url}
  end

  defp click(c, selector) do
    Browser.wait(c.page, "document.querySelector('.phx-connected #{selector}')")
    Browser.eval(c.page, "document.querySelector('#{selector}').click()")
  end

  test "an agent is stopped", c do
    Browser.visit(c.page, "#{c.url}/running/#{c.ada.id}")
    click(c, "#stop")
    click(c, "#confirm-stop .danger")
    Browser.wait(c.page, "document.querySelector('.flash')?.innerText.includes('It stopped')")
    assert Runs.running(c.sam) == 0
  end

  test "a branch is stopped", c do
    part = %{"title" => "Cart", "member" => "Engineer", "dollars" => 1}
    {:ok, [_]} = Desk.hand_over(c.run, [part])
    Browser.visit(c.page, "#{c.url}/people/work")
    click(c, "#work-#{c.whole.id}")
    click(c, "#stop-branch")
    click(c, "#confirm-stop-branch .danger")
    Browser.wait(c.page, "document.querySelector('#no-work')")
    assert Handovers.tree(c.sam) == []
  end

  test "a ready-made workflow is used", c do
    Browser.visit(c.page, "#{c.url}/spaces/#{c.space.id}/workflow")
    Browser.wait(c.page, "document.querySelector('.phx-connected select[name=name]')")

    Browser.eval(c.page, """
    const select = document.querySelector("select[name=name]")
    select.value = "No review"
    select.dispatchEvent(new Event("input", {bubbles: true}))
    """)

    click(c, "[role=alertdialog] .danger")
    Browser.wait(c.page, "document.querySelector('.flash')?.innerText.includes('No review')")
    {:ok, %{version: version}} = Workflows.get(c.sam, c.space.id)
    assert version == 2
  end
end
