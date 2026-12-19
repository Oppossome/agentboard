defmodule AgentboardWeb.NotificationsLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.Notifications
  alias AgentboardWeb.PushService

  setup %{conn: conn} do
    sam = person(name: "sam")
    {:ok, view, _html} = conn |> log_in(sam) |> live(~p"/")

    {:ok, view, _html} =
      view |> element("#menu-notifications") |> render_click() |> follow(conn, sam)

    {said, _} = PushService.browser()
    %{view: view, sam: scope(sam), said: said}
  end

  defp follow(result, conn, member), do: follow_redirect(result, log_in(conn, member))

  defp ready(c, more \\ %{}),
    do:
      render_hook(
        c.view,
        "browser",
        Map.merge(%{"state" => "ready", "zone" => "Europe/Berlin"}, more)
      )

  defp turn_on(c), do: render_hook(c.view, "turn-on", c.said)

  defp saved(c) do
    {:ok, saved} = Notifications.get(c.sam)
    saved
  end

  test "is on only after this browser says so", c do
    assert has_element?(c.view, "#this-browser[disabled]")
    ready(c)
    assert has_element?(c.view, "#this-browser:not([disabled])[data-on=false]")
    assert has_element?(c.view, "#tell-hold-choice[disabled]")

    turn_on(c)
    assert has_element?(c.view, "#this-browser[data-on=true]")
    assert has_element?(c.view, "#tell-hold-choice:not([disabled])[checked]")
    assert saved(c).choices.zone == "Europe/Berlin"

    render_hook(c.view, "turn-off", %{})
    assert has_element?(c.view, "#this-browser[data-on=false]")
    assert saved(c).browsers == []
  end

  test "shows in another browser that it's on elsewhere", c do
    turn_on(c)
    ready(c, %{"endpoint" => "https://push.example.com/other"})
    assert has_element?(c.view, "#this-browser[data-on=false]")
    assert has_element?(c.view, "#other-browsers")
    assert has_element?(c.view, "#tell-hold-choice:not([disabled])")
  end

  test "says why it can't be turned on", c do
    for state <- ~w(denied insecure unable) do
      before = render(element(c.view, "#browser-state"))
      ready(c, %{"state" => state})
      assert has_element?(c.view, "#this-browser[disabled]")
      refute render(element(c.view, "#browser-state")) == before
    end

    render_hook(c.view, "turn-on", %{})
    assert has_element?(c.view, ".flash.error")
    assert saved(c).browsers == []
  end

  test "keeps what someone chooses", c do
    turn_on(c)
    ready(c, %{"endpoint" => c.said["endpoint"], "zone" => "America/New_York"})
    c.view |> form("#tell-mention") |> render_change(%{"on" => "true"})
    c.view |> form("#tell-hold") |> render_change(%{"on" => "false"})
    assert %{choices: %{mention: true, hold: false, quiet_from: nil}} = saved(c)

    c.view |> form("#quiet") |> render_change(%{"hours" => "18:00-08:00"})
    assert %{choices: %{quiet_from: ~T[18:00:00], quiet_to: ~T[08:00:00]}} = saved(c)
    assert has_element?(c.view, "#zone", "Europe/Berlin")

    c.view |> element("#use-zone") |> render_click()
    assert has_element?(c.view, "#zone", "America/New_York")
    refute has_element?(c.view, "#use-zone")

    c.view |> form("#quiet") |> render_change(%{"hours" => "none"})
    assert %{choices: %{quiet_from: nil, quiet_to: nil}} = saved(c)
  end

  test "the files that a browser needs are where it looks", %{conn: conn} do
    assert conn |> get("/sw.js") |> response(200) =~ "showNotification"

    assert %{"icons" => icons} =
             conn |> get("/manifest.webmanifest") |> response(200) |> Jason.decode!()

    for %{"src" => path} <- icons, do: assert(conn |> get(path) |> response(200))
  end
end
