defmodule AgentboardWeb.HandoversLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Desk, Issues, Runs, Spaces}

  # sam gave ada the shop, and ada hands the cart to bob and paying to cyd.
  setup %{conn: conn} do
    sam = person(name: "sam")
    [ada, bob, cyd] = for name <- ~w(ada bob cyd), do: agent(name: name, model: "a/model")
    space = space(sam, :open, [ada, bob, cyd])
    attrs = %{title: "Shop", kind: "feature", member: ada.id}
    {:ok, whole} = Issues.create(scope(sam), space.id, attrs)
    conn = log_in(conn, sam)
    %{conn: conn, sam: sam, ada: ada, bob: bob, cyd: cyd, space: space, whole: whole}
  end

  defp start(c) do
    :ok = Desk.seen("r", [c.space.prefix], true)
    Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
  end

  defp hand_over(c) do
    {_, scope} = start(c)
    parts = for {t, m} <- [{"Cart", "Engineer"}, {"Pay", "Engineer"}], do: part(t, m)
    {:ok, [cart, pay]} = Desk.hand_over(scope, parts)
    Map.merge(c, %{cart: cart, pay: pay})
  end

  defp part(title, member), do: %{"title" => title, "member" => member, "dollars" => 1}

  defp on_board(c, issue), do: ~p"/spaces/#{c.space.id}/board/#{issue.number}"

  test "shows who works for whom, and what it costs", c do
    {:ok, view, _} = live(c.conn, ~p"/people")
    view |> element("#menu-work") |> render_click()
    {:ok, view, _} = live(c.conn, ~p"/people/work")
    assert has_element?(view, "#giver-#{c.sam.id} + ul #work-#{c.whole.id}", "ada")
    assert has_element?(view, "#free", "bob")

    c = hand_over(c)
    assert has_element?(view, "#work-#{c.whole.id} + ul #work-#{c.cart.id}", "bob")
    assert has_element?(view, "#work-#{c.pay.id}", "$0.00 of $1.00")
    refute has_element?(view, "#free")

    {run, scope} = start(c)
    part = if run.member_id == c.bob.id, do: c.cart, else: c.pay
    assert has_element?(view, "#work-#{part.id} .pulse")
    {:ok, cost} = Desk.reserve(scope, 250_000)
    :ok = Desk.spent(cost, 250_000)
    send(view.pid, :again)
    assert has_element?(view, "#work-#{part.id}", "$0.25 of $1.00")
    assert has_element?(view, "#work-#{part.id} .bar i[style='width:25%']")
  end

  test "one is stopped, and its part goes back", c do
    c = hand_over(c)
    {:ok, view, _} = live(c.conn, ~p"/people/work")
    view |> element("#work-#{c.cart.id}") |> render_click()
    assert has_element?(view, "#chosen", "bob")
    refute has_element?(view, "#stop-branch")
    view |> element("#stop") |> render_click()
    assert has_element?(view, "#confirm-stop", "goes back to ada")
    view |> element("#confirm-stop .danger") |> render_click()
    # ada has it now, and did hand over the other one.
    assert has_element?(view, "#work-#{c.cart.id}", "ada")
    assert has_element?(view, "#work-#{c.pay.id}", "cyd")
    assert has_element?(view, "#free", "bob")
  end

  test "a whole branch is stopped", c do
    c = hand_over(c)
    {:ok, view, _} = live(c.conn, ~p"/people/work?open=#{c.whole.id}")
    assert has_element?(view, "#chosen", "waits for parts of this")
    view |> element("#stop-branch") |> render_click()
    assert has_element?(view, "#confirm-stop-branch", "Stop ada and 2 more?")
    view |> element("#confirm-stop-branch .danger") |> render_click()
    assert has_element?(view, "#no-work")

    for i <- [c.whole, c.cart, c.pay] do
      assert {:ok, %{stage: %{type: :wait}}} = Issues.get(scope(c.sam), c.space.id, i.number)
    end
  end

  test "others can't stop it, and don't see what is private", c do
    c = hand_over(c)
    {:ok, view, _} = build_conn() |> log_in(person()) |> live(~p"/people/work?open=#{c.whole.id}")
    assert has_element?(view, "#chosen")
    refute has_element?(view, "#stop")
    refute has_element?(view, "#stop-branch")

    for event <- ~w(stop stop-branch) do
      render_click(view, event, %{"about" => c.whole.id})
      assert has_element?(view, ".flash", "didn't work")
    end

    render_click(view, "stop", %{"about" => "nonsense"})
    render_click(view, "sure", %{"stop" => "nonsense"})

    {:ok, _} = Spaces.change_settings(scope(c.sam), c.space.id, %{access: :private})
    send(view.pid, :again)
    assert has_element?(view, "#no-work")
    refute render(view) =~ "Cart"
  end

  test "the issue says who handed it over, and who waits", c do
    {:ok, view, _} = live(c.conn, on_board(c, c.whole))
    c = hand_over(c)
    assert has_element?(view, "#agent-now", "goes on when all of them are finished")
    assert has_element?(view, "#parts", "ada goes on with the rest")
    assert has_element?(view, "#history", "Handed over parts of #{c.whole.ref}")
    assert has_element?(view, "#history", "to bob with $1.00")

    {:ok, view, _} = live(c.conn, on_board(c, c.cart))
    assert has_element?(view, "#handed-over", "ada handed it to bob. Spent: $0.00 of $1.00")
    assert has_element?(view, "#release", "Give it back to ada")
    view |> element("#release") |> render_click()
    assert has_element?(view, ".flash", "ada has")
    refute has_element?(view, "#handed-over")
    assert has_element?(view, "#history", "went back to ada, who handed it over")
  end

  test "the log says where the money went and what stopping does", c do
    c = hand_over(c)
    {:ok, view, _} = live(c.conn, ~p"/running/#{c.ada.id}")
    assert has_element?(view, "#handed", "$2.00 more went to agents")

    {_, _} = start(c)
    {_, _} = start(c)
    {:ok, view, _} = live(c.conn, ~p"/running/#{c.bob.id}")
    view |> element("#stop") |> render_click()
    assert has_element?(view, "#confirm-stop", "goes back to ada")
    assert Enum.count(Runs.agents(scope(c.sam)), & &1.running?) == 2
  end

  test "the rules say how far work can be handed down", c do
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/rules")
    assert has_element?(view, "#deep", "2 levels")
    for _ <- 1..2, do: view |> element("#deep-less") |> render_click()
    assert has_element?(view, "#deep", "Not at all")
    assert has_element?(view, "#deep-less[disabled]")
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/activity")
    assert has_element?(view, "#events", "don't hand work over here any more")
  end
end
