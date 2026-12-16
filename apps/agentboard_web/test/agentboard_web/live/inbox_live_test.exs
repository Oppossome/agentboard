defmodule AgentboardWeb.InboxLiveTest do
  use AgentboardWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "opens on an empty inbox inside the app's frame", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#app .rail #rail-inbox[aria-current]")
    assert has_element?(view, "#app #menu #menu-inbox-all[aria-current=page]")
    assert has_element?(view, "#app main #inbox-empty")
  end

  test "the menu button says which part it opens", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#menu-button[aria-controls=menu]")
  end

  test "the title names the page and the product", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert page_title(view) == "Inbox · agentboard"
  end
end
