defmodule AgentboardWeb.SpacesLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.Spaces

  test "someone starts a space and lands in it", %{conn: conn} do
    conn = log_in(conn, person())
    {:ok, view, _} = live(conn, ~p"/spaces")
    view |> element("#new-space") |> render_click()
    assert view |> form("#space-form", space: %{name: " "}) |> render_submit() =~ "error"

    {:ok, view, _} =
      view
      |> form("#space-form", space: %{name: "Product", access: "private"})
      |> render_submit()
      |> follow_redirect(conn)

    assert has_element?(view, "#members")
    assert has_element?(view, ".rail [title=Product][aria-current]")
  end

  test "lists what you may know, with what you can do", %{conn: conn} do
    [me, lead] = [person(), person()]
    [open, closed, hidden] = for access <- [:open, :by_request, :private], do: space(lead, access)
    {:ok, view, _} = conn |> log_in(me) |> live(~p"/spaces")

    refute has_element?(view, "#space-#{hidden.id}")
    view |> element("#space-#{closed.id} button", "Ask to join") |> render_click()
    assert has_element?(view, "#space-#{closed.id}", "Asked")

    view |> element("#space-#{open.id} button", "Join") |> render_click()
    assert_redirect(view, ~p"/spaces/#{open.id}")

    # A made-up click on a space that isn't listed.
    {:ok, view, _} = conn |> log_in(me) |> live(~p"/spaces")
    refute render_click(view, "join", %{"id" => hidden.id}) =~ hidden.id
    assert [%{id: id}] = Spaces.mine(scope(me))
    assert id == open.id
  end

  test "the rail changes by itself", %{conn: conn} do
    [me, lead] = [person(), person()]
    space = space(lead, :private)
    {:ok, view, _} = conn |> log_in(me) |> live(~p"/people")

    {:ok, _} = Spaces.bring_in(scope(lead), space.id, me.id)
    assert has_element?(view, "#rail-space-#{space.id}")
    {:ok, _} = Spaces.remove(scope(lead), space.id, me.id)
    refute has_element?(view, "#rail-space-#{space.id}")
  end
end
