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
    [lead, dana] = [person(), person()]
    space = space(lead, :private)
    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/members")

    view |> form("#bring-in", member: dana.id) |> render_change()
    assert has_element?(view, "#member-#{dana.id} .face.person")
    refute has_element?(view, "#member-#{lead.id} button")
    view |> element("#member-#{dana.id} .remove") |> render_click()
    refute has_element?(view, "#members #member-#{dana.id}")
  end

  test "whoever brings people in also lets agent roles in", %{conn: conn} do
    [lead, dana] = [person(), person()]
    role("Engineer", model: "a/model", most: 3)
    space = space(lead, :open, [dana])
    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/members")
    assert has_element?(view, "#no-crews")
    view |> form("#bring-in", member: "role:Engineer") |> render_change()
    assert has_element?(view, "#crew-engineer", "Building")
    assert has_element?(view, "#limit-engineer option[selected]", "3, as everywhere")

    # Nobody of them has to be there yet.
    {:ok, theirs, _} = build_conn() |> log_in(dana) |> live(~p"/spaces/#{space.id}/members")
    assert has_element?(theirs, "#limit-engineer select[disabled]")
    refute has_element?(theirs, "#crew-engineer .remove-role")

    for event <- [
          {"limit", %{"limit" => %{"engineer" => "0"}}},
          {"remove-role", %{"role" => "Engineer"}}
        ],
        do: render_change(theirs, elem(event, 0), elem(event, 1))

    assert {:ok, [%{most: nil}]} = Spaces.agent_roles(scope(lead), space.id)

    view |> form("#limit-engineer", limit: %{engineer: "0"}) |> render_change()
    assert has_element?(theirs, "#crew-engineer .chip.warn", "paused in this space")
    view |> form("#limit-engineer", limit: %{engineer: ""}) |> render_change()
    assert {:ok, [%{most: nil, lacks: nil}]} = Spaces.agent_roles(scope(lead), space.id)

    {:ok, activity, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/activity")
    assert has_element?(activity, "#events", "Paused the role Engineer here")
    view |> element("#crew-engineer .remove-role") |> render_click()
    assert has_element?(view, "#no-crews")
    render_change(view, "limit", %{"limit" => %{"nothing" => "x"}})
    render_change(view, "bring-in", %{"member" => "role:Nothing"})
    assert has_element?(view, "#flash-error")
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

  test "the rules say what agents can do with files, commands and money", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :open, [member])
    rules = fn -> elem(elem(Agentboard.Spaces.settings(scope(lead), space.id), 1), 0) end
    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/rules")
    assert has_element?(view, "#not-ready")

    view |> element("#money-more") |> render_click()
    assert has_element?(view, "#money", "$25")
    for _ <- 1..5, do: view |> element("#money-less") |> render_click()
    assert has_element?(view, "#money-less[disabled]")
    assert rules.().money == 0

    view |> form("#commands", settings: %{commands: "list"}) |> render_change()
    view |> form("#add-command-0", command: " mix   test ") |> render_submit()
    view |> form("#add-command-1", command: " ") |> render_submit()
    assert rules.().command_list == ["mix test"]
    view |> element("#command-list .cmd button") |> render_click()
    assert rules.().command_list == []

    view |> form("#files", on: "false") |> render_change()
    refute rules.().files
    assert has_element?(view, "#commands-choice[disabled]")

    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/activity")
    assert has_element?(view, "#events", "Added the command mix test")
    assert has_element?(view, "#events", "Agents can't change files here now")

    {:ok, view, _} = build_conn() |> log_in(member) |> live(~p"/spaces/#{space.id}/rules")
    assert has_element?(view, "#money-more[disabled]")
    render_click(view, "money", %{"by" => "1"})
    render_submit(view, "add-command", %{"command" => "rm"})
    assert %{money: 0, command_list: []} = rules.()
  end

  test "the rules say how tests run, what touches logins and how long to wait", %{conn: conn} do
    [lead, member] = [person(), person()]
    space = space(lead, :open, [member])
    rules = fn -> elem(elem(Agentboard.Spaces.settings(scope(lead), space.id), 1), 0) end
    {:ok, view, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/rules")

    view |> element("form:has(#tests)") |> render_submit(%{settings: %{tests: " mix test "}})
    assert rules.().tests == "mix test"
    assert has_element?(view, "#tests[value='mix test']")

    for _ <- 1..4, do: view |> element("#hours-less") |> render_click()
    assert rules.().answer_hours == 0
    assert has_element?(view, "#hours", "Never")
    assert has_element?(view, "#hours-less[disabled]")
    view |> element("#hours-more") |> render_click()
    assert has_element?(view, "#hours", "1 hour")

    view |> form("#touch form", word: "billing/") |> render_submit()
    assert "billing/" in rules.().touch
    view |> element("#touch button[phx-value-word='billing/']") |> render_click()
    refute "billing/" in rules.().touch

    {:ok, _, _} = conn |> log_in(lead) |> live(~p"/spaces/#{space.id}/activity")
    {:ok, view, _} = build_conn() |> log_in(member) |> live(~p"/spaces/#{space.id}/rules")
    assert has_element?(view, "#tests[disabled]")
    render_click(view, "hours", %{"by" => "1"})
    render_submit(view, "add-word", %{"word" => "x"})
    assert %{answer_hours: 1} = rules.()
    refute "x" in rules.().touch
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

  describe "roles" do
    setup %{conn: conn} do
      [sam, dana, omar] = for n <- ~w(sam dana omar), do: person(name: n)
      space = space(sam, :open, [dana, omar, agent(name: "coder-1")])
      {:ok, view, _} = conn |> log_in(sam) |> live(~p"/spaces/#{space.id}/members")
      {:ok, theirs, _} = conn |> log_in(dana) |> live(~p"/spaces/#{space.id}/members")
      %{sam: sam, dana: dana, omar: omar, space: space, view: view, theirs: theirs}
    end

    test "are given by the lead, and change what someone can do at once", c do
      refute has_element?(c.theirs, ".remove")
      refute has_element?(c.view, "#role-#{c.sam.id}")
      assert has_element?(c.view, "#member-#{c.sam.id} .chip", "Lead")
      refute has_element?(c.view, "#role-#{c.dana.id} option", "Lead")
      c.view |> form("#role-#{c.dana.id}", role: %{c.dana.id => "maintainer"}) |> render_change()
      assert has_element?(c.theirs, "#member-#{c.omar.id} .remove")
      refute has_element?(c.theirs, "#member-#{c.sam.id} .remove")
      refute has_element?(c.theirs, "[id^=role-]")
      assert has_element?(c.theirs, "#leave")
      c.theirs |> element("#member-#{c.omar.id} .remove") |> render_click()
      refute has_element?(c.view, "#member-#{c.omar.id}")
      {:ok, view, _} = live(log_in(c.conn, c.omar), ~p"/spaces/#{c.space.id}/activity")
      assert has_element?(view, "#events", "Changed the role of dana from Member to Maintainer")
    end

    test "are changed on their own page, and count at once for who has them", c do
      {:ok, roles, _} = live(log_in(c.conn, c.sam), ~p"/spaces/#{c.space.id}/roles")
      {:ok, others, _} = live(log_in(c.conn, c.dana), ~p"/spaces/#{c.space.id}/roles")
      {:ok, chat, _} = live(log_in(c.conn, c.dana), ~p"/spaces/#{c.space.id}")
      {:ok, board, _} = live(log_in(c.conn, c.dana), ~p"/spaces/#{c.space.id}/board")

      # Everyone can read them, and the lead's never changes.
      assert has_element?(others, "#allow-member-post input[type=checkbox][checked][disabled]")
      refute has_element?(others, "#new-role, [id^=rename-], [id^=delete-]")
      assert has_element?(roles, "#allow-lead-post input[type=checkbox][disabled]")
      refute has_element?(roles, "#rename-lead, #delete-member")

      assert has_element?(chat, "#composer") and has_element?(chat, "#new-chat")
      assert has_element?(board, "#new-issue")

      for p <- ~w(post arrange_chats work),
          do: roles |> form("#allow-member-#{p}", on: "false") |> render_change()

      refute has_element?(roles, "#allow-member-post input[checked]")
      refute has_element?(others, "#allow-member-post input[checked]")
      refute has_element?(chat, "#composer, #new-chat, #change-chat")
      assert has_element?(chat, "#no-writing")
      refute has_element?(board, "#new-issue")

      {:ok, view, _} = live(log_in(c.conn, c.omar), ~p"/spaces/#{c.space.id}/activity")

      assert has_element?(
               view,
               "#events",
               "No longer allows everyone with the role Member: Write"
             )
    end

    test "are only for people", c do
      {:ok, view, _} = live(log_in(c.conn, c.sam), ~p"/spaces/#{c.space.id}/roles")
      refute has_element?(view, "#column-agent")
      refute has_element?(c.view, "#members .face.agent")
      assert has_element?(c.view, "#agent-roles #crew-engineer")
    end

    test "can be added, renamed and deleted", c do
      {:ok, view, _} = live(log_in(c.conn, c.sam), ~p"/spaces/#{c.space.id}/roles")
      view |> element("#new-role") |> render_click()
      view |> form("#role-form", role: %{name: "member", like: "member"}) |> render_submit()
      assert has_element?(view, "#role-form .error", "already the name")
      view |> form("#role-form", role: %{name: "Tester", like: "member"}) |> render_submit()
      refute has_element?(view, "#role-form")

      {:ok, roles} = Spaces.roles(scope(c.sam), c.space.id)
      %{key: key} = Enum.find(roles, &(&1.name == "Tester"))
      assert has_element?(view, "#allow-#{key}-work input[checked]")
      view |> element("#rename-#{key}") |> render_click()
      view |> form("#role-form", role: %{name: "Checker"}) |> render_submit()
      assert has_element?(view, "#column-#{key}", "Checker")

      c.view |> form("#role-#{c.dana.id}", role: %{c.dana.id => key}) |> render_change()
      assert has_element?(view, "#column-#{key}", "1 person")
      refute has_element?(view, "#delete-#{key}")
      c.view |> form("#role-#{c.dana.id}", role: %{c.dana.id => "member"}) |> render_change()
      view |> element("#delete-#{key}") |> render_click()
      refute has_element?(view, "#column-#{key}")
    end

    test "don't allow skipping where the rules forbid it", c do
      {:ok, rules, _} = live(log_in(c.conn, c.sam), ~p"/spaces/#{c.space.id}/rules")
      rules |> form("#skip-review", on: "false") |> render_change()
      {:ok, roles, _} = live(log_in(c.conn, c.sam), ~p"/spaces/#{c.space.id}/roles")
      assert has_element?(roles, "#no-skipping")
      assert {:ok, %{may: may}} = Agentboard.Spaces.get(scope(c.sam), c.space.id)
      refute :skip_review in may
      {:ok, rules, _} = live(log_in(c.conn, c.dana), ~p"/spaces/#{c.space.id}/rules")
      assert has_element?(rules, "#skip-review input[type=checkbox][disabled]")
    end
  end
end
