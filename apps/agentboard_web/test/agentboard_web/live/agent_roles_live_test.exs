defmodule AgentboardWeb.AgentRolesLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{AgentRoles, Desk, Issues, Knowledge, Notes, Runs, Spaces}

  setup %{conn: conn} do
    owner = owner(name: "sam")
    dana = person(name: "dana")
    role("Engineer", model: "a/model")
    space = space(owner, :open, [dana])
    {:ok, _} = Spaces.let_in_role(scope(owner), space.id, "Engineer")

    %{
      sam: scope(owner),
      space: space,
      conn: log_in(conn, owner),
      as_dana: log_in(build_conn(), dana)
    }
  end

  defp saved(c, name) do
    {:ok, role} = AgentRoles.get(c.sam, name)
    role
  end

  defp made(c, title) do
    {:ok, issue} = Issues.create(c.sam, c.space.id, %{title: title, kind: "feature"})
    issue
  end

  defp next(c) do
    :ok = Desk.seen("r", [c.space.prefix], true)
    Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
  end

  test "the owner sets up a role, and never an agent", c do
    {:ok, view, _} = live(c.conn, ~p"/people")
    view |> element("#menu-roles") |> render_click()
    {:ok, view, _} = live(c.conn, ~p"/people/roles")
    assert has_element?(view, "#role-engineer .at-work", "0 of 3 at work")
    assert has_element?(view, "#role-planner .chip.warn", "No model yet")

    view |> element("#new-role") |> render_click()
    view |> form("#role-form", role: %{name: "engineer"}) |> render_submit()
    assert has_element?(view, "#role-form .error")
    new = %{name: "Tester", about: "Breaks things", model: "a/model", most: 2, dollars: "2.5"}
    view |> form("#role-form", role: new) |> render_submit()
    # It opens, and the list only shows how it does.
    assert_patch(view, ~p"/people/roles/tester")
    refute has_element?(view, "#role-form")
    assert has_element?(view, "#role", "Breaks things")
    assert %{most: 2, budget: 2_500_000, model: "a/model"} = saved(c, "Tester")

    # One step at a time, and to whole dollars.
    view |> element("#most-tester-more") |> render_click()
    view |> element("#budget-tester-less") |> render_click()
    assert %{most: 3, budget: 2_000_000} = saved(c, "Tester")
    view |> element("#budget-tester-more") |> render_click()
    assert %{budget: 3_000_000} = saved(c, "Tester")
    for _ <- 1..3, do: view |> element("#most-tester-less") |> render_click()
    assert has_element?(view, "#role .chip.warn", "Paused")
    assert has_element?(view, "#most-tester-less[disabled]")

    {:ok, view, _} = live(c.conn, ~p"/people/roles")
    assert has_element?(view, "#role-tester", "Breaks things")
    assert has_element?(view, "#role-tester .chip.warn", "Paused")
    refute has_element?(view, "#most-tester-more")
    refute has_element?(view, "#may")
  end

  test "the owner changes one on its page", c do
    {:ok, view, _} = live(c.conn, ~p"/people/roles/engineer")
    view |> element("#change-role") |> render_click()
    assert has_element?(view, "#role-form input[value='a/model']")
    refute has_element?(view, "#role_name")
    view |> form("#role-form", role: %{model: "what"}) |> render_submit()
    assert has_element?(view, "#role-form .error")
    view |> form("#role-form", role: %{model: "b/c", about: "Builds it"}) |> render_submit()
    assert has_element?(view, "#role", "Builds it")
    assert has_element?(view, "#role", "Runs on b/c")

    assert {:error, {:live_redirect, %{to: "/people/roles"}}} = live(c.conn, ~p"/people/roles/no")
  end

  test "the owner says what a role may do", c do
    {:ok, view, _} = live(c.conn, ~p"/people/roles/engineer?show=may")
    may = &%{"engineer" => %{commands: &1}}
    view |> form("#may-engineer-commands", may: may.("ask")) |> render_change()
    assert %{asks: [:commands]} = saved(c, "Engineer")
    assert has_element?(view, "#may-engineer-commands option[value=ask][selected]")
    assert has_element?(view, "#may-engineer-commands select.may-ask")
    view |> form("#may-engineer-commands", may: may.("false")) |> render_change()
    refute :commands in saved(c, "Engineer").allows

    view |> form("#may-engineer-delegate", on: "false") |> render_change()
    refute :delegate in saved(c, "Engineer").allows
  end

  test "others only look, also with a made-up request", c do
    {:ok, view, _} = live(c.as_dana, ~p"/people/roles")
    refute has_element?(view, "#new-role")
    {:ok, may, _} = live(c.as_dana, ~p"/people/roles/engineer?show=may")
    assert has_element?(may, "#may-engineer-files select[disabled]")
    {:ok, view, _} = live(c.as_dana, ~p"/people/roles/engineer")
    refute has_element?(view, "#change-role")
    assert has_element?(view, "#most-engineer-more[disabled]")
    before = saved(c, "Engineer")
    render_click(view, "most-engineer", %{"by" => "1"})
    render_click(view, "budget-engineer", %{"by" => "1"})
    render_change(view, "allow", %{"may" => %{"engineer" => %{"files" => "false"}}})
    render_click(view, "most-nothing", %{"by" => "1"})
    render_submit(view, "save", %{"role" => %{"name" => "Mine", "most" => "1", "dollars" => "1"}})
    assert has_element?(view, "#flash-error", "Only the owner")
    assert saved(c, "Engineer") == before
  end

  test "agents come by themselves, and the page shows who works and what waits", c do
    {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
    {:ok, view, _} = live(c.conn, ~p"/people/roles/engineer")
    assert has_element?(view, "#place-#{c.space.id}", "Takes work from Building")
    for title <- ~w(First Second), do: made(c, title)
    {run, _} = next(c)
    refute next(c)
    assert has_element?(view, "#agent-#{run.member_id}", "engineer-1")
    assert has_element?(view, "#agent-#{run.member_id} .chip.ok", "Running")
    {:ok, list, _} = live(c.conn, ~p"/people/roles")
    assert has_element?(list, "#crew-agent-#{run.member_id}.is-running")
    assert has_element?(list, "#role-engineer .waits", "1 issue waits")
    assert has_element?(view, "#waiting-issues", "Second")
    refute has_element?(view, "#waiting-issues", "First")

    # The board says so too, on the card and beside it.
    {:ok, board, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/2")
    assert has_element?(board, "#card-2", "Waits for Engineer")
    assert has_element?(board, "#for-agents", "with the role Engineer is free")
    {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 0})
    assert has_element?(board, "#card-2 .chip.warn", "Engineer is paused")
    assert has_element?(board, "#for-agents", "Engineer is paused")

    {:ok, _} = AgentRoles.change(c.sam, "Engineer", %{most: 1})
    :ok = Runs.stop(c.sam, run.id)
    assert has_element?(board, "#card-1 .chip.warn", "Someone took it")
    {:ok, board, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/1")
    board |> element("#let-agents") |> render_click()
    refute has_element?(board, "#card-1 .chip.warn")
    assert has_element?(board, "#history", "Wants an agent with the role Engineer")
  end

  test "people read what a role remembers, and can put it right", c do
    made(c, "Work")
    {_, scope} = next(c)
    {:ok, note} = Desk.remember(scope, "The tests need bash")
    {:ok, view, _} = live(c.conn, ~p"/people/roles/engineer")
    view |> element("#show-memory") |> render_click()
    assert has_element?(view, "#note-#{note.id}", "The tests need bash")
    assert has_element?(view, "#note-#{note.id}", "engineer-1 learned it")

    view |> element("#note-#{note.id} .fix") |> render_click()
    # An agent is faster. What was typed stays.
    view |> form("#fix-form", note: %{text: "They need zsh"}) |> render_change()
    {:ok, _} = Desk.correct_note(scope, note.id, "They need sh", 0)
    view |> form("#fix-form", note: %{text: "They need zsh"}) |> render_submit()
    assert has_element?(view, "#flash-error", "in the meantime")
    assert has_element?(view, "#note-#{note.id}", "They need sh")
    view |> form("#fix-form", note: %{text: "They need zsh"}) |> render_submit()
    assert has_element?(view, "#note-#{note.id}", "Corrected by sam")
    view |> element("#note-#{note.id} .restore") |> render_click()
    assert has_element?(view, "#note-#{note.id} > p", "They need sh")

    view |> element("#note-#{note.id} .share") |> render_click()
    assert {:ok, %{entries: [%{title: "They need sh"}]}} = Knowledge.list(c.sam, c.space.id)
    view |> element("#note-#{note.id} .forget") |> render_click()
    view |> element("#confirm-forget .danger") |> render_click()
    assert has_element?(view, "#no-notes")

    view |> element("#teach") |> render_click()
    view |> form("#teach-form", note: %{text: " "}) |> render_submit()
    assert has_element?(view, "#flash-error")
    view |> form("#teach-form", note: %{text: "Look twice"}) |> render_submit()
    assert has_element?(view, "#memory .note", "sam taught it")
  end

  test "notes from a space that someone can't see are only counted", c do
    {:ok, note} = Notes.teach(c.sam, c.space.id, "Engineer", "Secret")
    {:ok, view, _} = live(log_in(build_conn(), person()), ~p"/people/roles/engineer?show=memory")
    assert has_element?(view, "#note-#{note.id}")
    # They aren't in it, so they only read.
    refute has_element?(view, "#note-#{note.id} .fix")
    refute has_element?(view, "#teach")
    render_click(view, "forget", %{"about" => note.id})
    assert has_element?(view, "#note-#{note.id}")

    {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{access: :private})
    {:ok, view, _} = live(log_in(build_conn(), person()), ~p"/people/roles/engineer?show=memory")
    assert has_element?(view, "#hidden-notes", "1 more note")
    refute render(view) =~ "Secret"
  end

  test "someone asks a role that has no agents yet, and one comes", c do
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board")
    issue = made(c, "Work")
    {:ok, view2, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{issue.number}")
    view2 |> element("#asking-someone") |> render_click()
    ask = %{member: "role:Engineer", text: "How long?"}
    view2 |> form("#ask-form", ask: ask) |> render_submit()
    assert has_element?(view2, "#history", "engineer-1")
    assert has_element?(view, "#card-1")

    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/meetings/new")
    refute has_element?(view, "input[value='role:Engineer']")
    assert has_element?(view, ".come", "engineer-1")
  end

  test "a new space says which roles work in it", c do
    {:ok, view, _} = live(c.conn, ~p"/spaces/new")
    assert has_element?(view, "#let-in-planner[checked]")
    roles = ["", "Engineer"]
    view |> form("#space-form", space: %{name: "Shop", agent_roles: roles}) |> render_submit()
    shop = Enum.find(Spaces.mine(c.sam), &(&1.name == "Shop"))
    assert {:ok, [%{role: %{name: "Engineer"}}]} = Spaces.agent_roles(c.sam, shop.id)
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{shop.id}/workflow")
    assert has_element?(view, "#lacks", "Reviewer isn't let into this space")
  end
end
