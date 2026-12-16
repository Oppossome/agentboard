defmodule AgentboardWeb.AccountLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest

  @new "a brand new password"

  test "changing the password ends every other session, and not this one", %{conn: conn} do
    me = person()
    [here, there] = [log_in(conn, me), log_in(conn, me)]
    {:ok, view, _} = live(here, ~p"/account")

    view
    |> form("form.stack", account: %{current_password: password(), password: @new, again: @new})
    |> render_submit()

    assert has_element?(view, "#flash-info")
    assert get(here, ~p"/").status == 200
    assert redirected_to(get(there, ~p"/")) == "/login"
  end

  test "says what is wrong", %{conn: conn} do
    {:ok, view, _} = conn |> log_in(person()) |> live(~p"/account")

    for {current, new, again} <- [
          {"wrong", @new, @new},
          {password(), "short", "short"},
          {password(), @new, "other"}
        ] do
      view
      |> form("form.stack", account: %{current_password: current, password: new, again: again})
      |> render_submit()

      assert has_element?(view, ".error")
      refute has_element?(view, "#flash-info")
    end
  end
end
