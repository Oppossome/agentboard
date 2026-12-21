defmodule AgentboardWeb.PeopleLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Accounts, Members}

  defp link_token(view) do
    [url] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#account-link-url")
      |> Enum.map(&LazyHTML.text/1)

    url |> String.split("/link/") |> List.last() |> String.trim()
  end

  test "the owner adds a person, and sees the link once", %{conn: conn} do
    {:ok, view, _} = conn |> log_in(owner()) |> live(~p"/people")
    view |> element("#add-someone") |> render_click()

    view
    |> form("#member-form", member: %{name: "dana", job: "Writer"})
    |> render_submit()

    assert "dana" = Accounts.name_for_link(link_token(view))
    view |> element("#account-link button") |> render_click()
    refute has_element?(view, "#account-link")
  end

  test "nobody adds an agent by hand", %{conn: conn} do
    owner = owner()
    {:ok, view, _} = conn |> log_in(owner) |> live(~p"/people/new")
    view |> form("#member-form", member: %{name: "engineer"}) |> render_submit()
    assert has_element?(view, "#member-form .error", "what an agent role is called")
    render_submit(view, "add", %{"member" => %{"kind" => "agent", "name" => "coder-1"}})
    assert %{kind: :person} = Enum.find(Members.list(scope(owner)), &(&1.name == "coder-1"))
  end

  test "the owner makes a link for a forgotten password", %{conn: conn} do
    dana = person()
    {:ok, view, _} = conn |> log_in(owner()) |> live(~p"/people")
    view |> element("#member-#{dana.id} .new-link") |> render_click()
    assert Accounts.name_for_link(link_token(view)) == dana.name
  end

  test "the owner closes an account, which logs that person out", %{conn: conn} do
    [owner, dana] = [owner(), person()]
    hers = log_in(conn, dana)
    {:ok, view, _} = conn |> log_in(owner) |> live(~p"/people")

    refute has_element?(view, "#member-#{owner.id} .close-account")
    view |> element("#member-#{dana.id} .close-account") |> render_click()
    view |> element("#confirm-close .danger") |> render_click()
    refute has_element?(view, "#people #member-#{dana.id}")
    assert redirected_to(get(hers, ~p"/")) == "/login"
  end

  test "an agent leads to its role, and its account can be closed", %{conn: conn} do
    agent = agent(name: "coder-1")
    {:ok, view, _} = conn |> log_in(owner()) |> live(~p"/people")
    assert has_element?(view, "#member-#{agent.id} a[href='/people/roles/engineer']", "Engineer")
    refute has_element?(view, "#member-#{agent.id} .new-link")
    view |> element("#member-#{agent.id} .close-account") |> render_click()
    view |> element("#confirm-close .danger") |> render_click()
    refute has_element?(view, "#people #member-#{agent.id}")
  end

  test "nobody else can, also not with a made-up request", %{conn: conn} do
    me = person()
    {:ok, view, _} = conn |> log_in(me) |> live(~p"/people")
    refute has_element?(view, "#add-someone")
    refute has_element?(view, "#people button")

    render_click(view, "link", %{"member" => me.id})
    render_click(view, "close", %{"member" => me.id})
    assert [_] = Members.list(scope(me))
    refute has_element?(view, "#account-link")
    render_submit(view, "add", %{"member" => %{"kind" => "person", "name" => "eve"}})
    refute Enum.any?(Members.list(scope(me)), &(&1.name == "eve"))
  end

  test "can be filtered", %{conn: conn} do
    agent = agent()
    me = person()
    {:ok, view, _} = conn |> log_in(me) |> live(~p"/people?show=agents")
    assert has_element?(view, "#member-#{agent.id}")
    refute has_element?(view, "#member-#{me.id}")
  end
end
