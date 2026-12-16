defmodule AgentboardWeb.SpaceLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.Spaces

  test "a hidden, a closed and a missing space give the same answer", %{conn: conn} do
    lead = person()
    conn = log_in(conn, owner())

    ids = [
      space(lead, :private).id,
      space(lead, :by_request).id,
      Ecto.UUID.generate(),
      "nonsense"
    ]

    answers =
      for id <- ids, path <- ["", "/activity", "/members", "/rules"] do
        assert {:error, {:live_redirect, redirect}} = live(conn, "/spaces/#{id}#{path}")
        redirect
      end

    assert [%{to: "/spaces"}] = Enum.uniq(answers)
  end

  test "new events appear by themselves, and can be filtered", %{conn: conn} do
    lead = person()
    space = space(lead, :open)
    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/activity")
    assert has_element?(view, "#event-1")

    {:ok, _} = Spaces.join(scope(person()), space.id)
    assert has_element?(view, "#events > #event-2:first-child")

    view |> element("#only-agents") |> render_click()
    assert has_element?(view, "#activity-empty")
    refute has_element?(view, "#event-1")
  end

  test "older events are behind a button", %{conn: conn} do
    lead = person()
    space = space(lead, :open)

    for n <- 1..60,
        do:
          {:ok, _} =
            Spaces.change_settings(scope(lead), space.id, %{
              access: if(rem(n, 2) == 1, do: :private, else: :open)
            })

    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/activity")
    assert has_element?(view, "#event-61")
    refute has_element?(view, "#event-1")
    view |> element("#earlier") |> render_click()
    assert has_element?(view, "#event-1")
    refute has_element?(view, "#earlier")
  end

  test "the lead brings in and removes", %{conn: conn} do
    [lead, agent] = [person(), agent()]
    space = space(lead, :private)
    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/members")

    view |> form("#bring-in", member: agent.id) |> render_change()
    assert has_element?(view, "#member-#{agent.id} .face.agent")
    refute has_element?(view, "#member-#{lead.id} button")
    view |> element("#member-#{agent.id} .remove") |> render_click()
    refute has_element?(view, "#members #member-#{agent.id}")
  end

  test "someone who is removed has to leave the page", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    {:ok, view, _} = conn |> log_in(member) |> live(~p"/spaces/#{space.id}/activity")
    {:ok, _} = Spaces.remove(scope(lead), space.id, member.id)
    assert_redirect(view, ~p"/spaces")
  end

  test "a member leaves, after being asked once more", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    {:ok, view, _} = conn |> log_in(member) |> live(~p"/spaces/#{space.id}/members")

    view |> element("#leave") |> render_click()
    view |> element("#confirm-leave button", "Cancel") |> render_click()
    refute has_element?(view, "#confirm-leave")

    view |> element("#leave") |> render_click()
    view |> element("#confirm-leave .danger") |> render_click()
    assert_redirect(view, ~p"/spaces")
    assert [] = Spaces.mine(scope(member))
  end

  test "the lead hands over, and only to a person", %{conn: conn} do
    [lead, member, agent] = [person(), person(), agent()]
    space = space(lead, :open, [member, agent])
    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/members")

    refute has_element?(view, "#leave")
    refute has_element?(view, "#member-#{agent.id} .make-lead")
    view |> element("#member-#{member.id} .make-lead") |> render_click()
    view |> element("#confirm-lead .danger") |> render_click()
    assert has_element?(view, "#member-#{member.id} .chip")
    assert has_element?(view, "#leave")
    refute has_element?(view, "#bring-in")
  end

  test "only the lead can change the rules", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :open)

    {:ok, view, _} = conn |> log_in(member) |> live(~p"/spaces/#{space.id}/rules")
    assert has_element?(view, "#not-lead")
    assert has_element?(view, "#settings select[disabled]")
    render_change(view, "settings", %{"settings" => %{"access" => "private"}})
    assert {:ok, %{access: :open}} = Spaces.get(scope(lead), space.id)

    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/rules")
    view |> form("#settings", settings: %{access: "private"}) |> render_change()
    assert {:ok, %{access: :private}} = Spaces.get(scope(lead), space.id)
  end
end
