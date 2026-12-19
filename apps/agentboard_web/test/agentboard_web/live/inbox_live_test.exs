defmodule AgentboardWeb.InboxLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Chats, Spaces}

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

  test "a mention arrives by itself, and leads to the message", %{conn: conn} do
    [lead, dana] = [person(), person(name: "dana")]
    space = space(lead, :private, [dana])
    chat = general(space)
    {:ok, view, _html} = conn |> log_in(dana) |> live(~p"/")

    {:ok, _} = Chats.post(scope(lead), chat.id, Ecto.UUID.generate(), "Ready, @dana?")
    [%{message: %{number: number}}] = Chats.mentions(scope(dana))
    row = "#mention-#{space.id}-#{number}"
    assert has_element?(view, row, "Ready, @dana?")
    assert has_element?(view, "#rail-inbox .num", "1")
    assert has_element?(view, "#rail-space-#{space.id} .num", "1")

    :ok = Chats.seen(scope(dana), chat.id, number, [number])
    assert has_element?(view, "#inbox-empty")
    refute has_element?(view, "#rail-space-#{space.id} .num")

    {:ok, _} = Chats.post(scope(lead), chat.id, Ecto.UUID.generate(), "And now, @dana?")
    view |> element(".row") |> render_click()
    assert_redirect(view, "/spaces/#{space.id}/chats/#{chat.id}?at=#{number + 1}")
  end
end
