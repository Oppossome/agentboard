defmodule AgentboardWeb.HandingOnLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Desk, Issues, Spaces}

  setup %{conn: conn} do
    owner = owner(name: "sam")
    ada = agent(name: "ada", model: "a/model")
    role("Designer", model: "a/model")
    space = space(owner, :open, [ada])
    {:ok, _} = Spaces.let_in_role(scope(owner), space.id, "Designer")
    sam = scope(owner)
    {:ok, issue} = Issues.create(sam, space.id, %{title: "Shop", kind: "feature", member: ada.id})
    %{sam: sam, ada: ada, space: space, issue: issue, conn: log_in(conn, owner)}
  end

  defp work(c, agent) do
    :ok = Desk.seen("r", [c.space.prefix], true)

    Enum.find_value(1..5, fn _ ->
      case Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true) do
        {%{member_id: id}, scope} when id == agent.id -> scope
        _ -> nil
      end
    end)
  end

  test "an issue that was passed on says who gets it back", c do
    {:ok, _} = c |> work(c.ada) |> Desk.pass_to("Designer", "Draw the logo")

    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{c.issue.number}")
    assert has_element?(view, "#passed-on", "Draw the logo")
    assert has_element?(view, "#passed-on", "goes back to ada")
    assert has_element?(view, "#release", "Give it back to ada")

    view |> element("#release") |> render_click()
    {:ok, open} = Issues.get(c.sam, c.space.id, c.issue.number)
    assert open.issue.claim.member.id == c.ada.id
    refute has_element?(view, "#passed-on")
  end

  test "sub-issues show where they come from", c do
    {:ok, [cart]} =
      c |> work(c.ada) |> Desk.split_off([%{"title" => "Cart", "text" => "Do the cart"}])

    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{c.issue.number}")
    assert has_element?(view, "#parts", "Cart")

    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{cart.number}")
    assert has_element?(view, "#part-of", "Shop")
  end
end
