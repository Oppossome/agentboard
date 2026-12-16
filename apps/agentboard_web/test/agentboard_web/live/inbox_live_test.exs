defmodule AgentboardWeb.InboxLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.Spaces

  test "opens on an empty inbox inside the app's frame", %{conn: conn} do
    {:ok, view, _html} = conn |> log_in(person()) |> live(~p"/")

    assert has_element?(view, "#app .rail #rail-inbox[aria-current]")
    assert has_element?(view, "#app #menu #menu-inbox-all[aria-current=page]")
    assert has_element?(view, "#app main #inbox-empty")
    assert has_element?(view, "#menu-button[aria-controls=menu]")
    assert page_title(view) == "Inbox · agentboard"
  end

  test "the lead lets someone in who asks, without reloading", %{conn: conn} do
    [lead, mei] = [person(), person(name: "mei")]
    space = space(lead, :by_request)
    {:ok, view, _html} = conn |> log_in(lead) |> live(~p"/")

    {:ok, _} = Spaces.ask_to_join(scope(mei), space.id)
    view |> element("#request-#{space.id}-#{mei.id}") |> render_click()
    assert has_element?(view, "#inbox-empty")
    assert [%{id: id}] = Spaces.mine(scope(mei))
    assert id == space.id
  end
end
