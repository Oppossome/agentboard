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
    |> form("#member-form", member: %{kind: "person", name: "dana", job: "Writer"})
    |> render_submit()

    assert "dana" = Accounts.name_for_link(link_token(view))
    view |> element("#account-link button") |> render_click()
    refute has_element?(view, "#account-link")
  end

  test "the owner adds an agent, which gets no link", %{conn: conn} do
    owner = owner()
    {:ok, view, _} = conn |> log_in(owner) |> live(~p"/people/new")
    view |> form("#member-form", member: %{kind: "agent"}) |> render_change()
    assert has_element?(view, "#member_job option[selected]", "Engineer")
    view |> form("#member-form", member: %{name: "bad name", model: "what"}) |> render_submit()
    assert has_element?(view, "#member-form .error")
    agent = %{name: "coder-1", model: "a/model", job: "Planner", dollars: "2.5"}
    view |> form("#member-form", member: agent) |> render_submit()

    assert agent = Enum.find(Members.list(scope(owner)), &(&1.name == "coder-1"))
    assert %{model: "a/model", job: "Planner", budget: 2_500_000} = agent
    assert has_element?(view, "#member-#{agent.id} .face.agent")
    refute has_element?(view, "#member-#{agent.id} .new-link")
    refute has_element?(view, "#account-link")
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

  test "the owner changes an agent and closes its account", %{conn: conn} do
    owner = owner()
    agent = agent(name: "coder-1")
    {:ok, view, _} = conn |> log_in(owner) |> live(~p"/people")
    assert has_element?(view, "#member-#{agent.id}", "No model yet")
    view |> element("#member-#{agent.id} .change-agent") |> render_click()
    view |> form("#agent-form", member: %{dollars: "-1"}) |> render_submit()
    assert has_element?(view, "#agent-form .error")
    view |> form("#agent-form", member: %{dollars: "3", model: "b/c"}) |> render_submit()
    assert has_element?(view, "#member-#{agent.id}", "b/c, up to $3.00 a day")

    view |> element("#member-#{agent.id} .close-account") |> render_click()
    view |> element("#confirm-close .danger") |> render_click()
    refute has_element?(view, "#people #member-#{agent.id}")

    # Nobody else gets the form.
    other = agent()
    {:ok, view, _} = build_conn() |> log_in(person()) |> live(~p"/people")
    render_patch(view, ~p"/people/#{other.id}/change")
    refute has_element?(view, "#agent-form")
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
