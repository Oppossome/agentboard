defmodule AgentboardWeb.BoardLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Desk, Issues, Spaces}

  setup %{conn: conn} do
    [sam, dana] = [person(name: "sam"), person(name: "dana")]
    space = space(sam, :open, [dana])
    %{sam: sam, dana: dana, space: space, as_sam: log_in(conn, sam), as_dana: log_in(conn, dana)}
  end

  test "someone adds an issue, and it's on the board", %{as_sam: conn, space: space} do
    {:ok, view, _} = live(conn, ~p"/spaces/#{space.id}/board")
    view |> element("#new-issue") |> render_click()

    view |> form("#issue-form", issue: %{title: " "}) |> render_submit()
    assert has_element?(view, "#issue-form .error")

    view |> form("#issue-form", issue: %{title: "Fix it", kind: "chore"}) |> render_submit()
    assert_patch(view, "/spaces/#{space.id}/board/1")
    assert has_element?(view, "#stage-ready #card-1[aria-current]", "Fix it")
    assert has_element?(view, "#panel #holder", "Nobody has it yet")
    assert has_element?(view, "#history", "Added")

    view |> element("#close-panel") |> render_click()
    refute has_element?(view, "#panel")
  end

  test "an issue goes all the way, with a list in between", c do
    issue(c.space)
    path = ~p"/spaces/#{c.space.id}/board/1"
    {:ok, sam, _} = live(c.as_sam, path)
    {:ok, dana, _} = live(c.as_dana, path)

    dana |> element("#claim") |> render_click()
    assert has_element?(sam, "#stage-build #card-1", "dana")
    refute has_element?(sam, "#hand-in")
    dana |> element("#hand-in") |> render_click()

    # It's for sam now, and dana can't check it.
    assert has_element?(sam, "#stage-review #card-1.you")
    assert has_element?(sam, "#rail-inbox .num", "1")
    assert has_element?(dana, "#waiting", "You can't check your own work.")
    refute has_element?(dana, "#approve")
    refute has_element?(dana, "#check-myself")

    sam |> element("#sending-back") |> render_click()
    sam |> form("#back-form", back: %{problems: " \n"}) |> render_submit()
    assert has_element?(sam, "#stage-review #card-1")
    sam |> form("#back-form", back: %{problems: "No tests\n\nTypo"}) |> render_submit()

    assert has_element?(dana, "#stage-build #card-1 .chip", "Sent back")
    assert has_element?(dana, "#sent-back li:last-child", "Typo")
    dana |> element("#hand-in") |> render_click()
    assert has_element?(sam, "#deciding h4", "version 2")
    sam |> element("#approve") |> render_click()
    assert has_element?(dana, "#stage-done #card-1")
    assert has_element?(dana, "#results .round:first-of-type .chip.ok")
    refute has_element?(sam, "#rail-inbox .num")
  end

  test "a card says for whom it waits, and what is yours comes first", c do
    for member <- [c.sam, c.dana] do
      issue = taken(c.space, member)
      {:ok, _} = Issues.result(scope(member), issue.id, issue.turn, :passed)
    end

    for {conn, mine, other, name} <- [{c.as_sam, 2, 1, "dana"}, {c.as_dana, 1, 2, "sam"}] do
      {:ok, view, _} = live(conn, ~p"/spaces/#{c.space.id}/board")
      assert has_element?(view, "#stage-review .card:first-child#card-#{mine}.you")
      assert has_element?(view, "#card-#{mine} .need.mine", "Review version 1")
      assert has_element?(view, "#card-#{other} .need:not(.mine)", "For #{name}")
      assert has_element?(view, "#stage-build .none1")
      assert has_element?(view, ".foot", "2 wait")
    end
  end

  test "a card shows what its agent does, as it happens", c do
    space = space(c.sam, :open, [agent(name: "ada", model: "a/model")])
    issue(space)
    :ok = Desk.seen("r", [space.prefix], true)
    {_, scope} = Desk.next(runner: "r", projects: [space.prefix], sandbox: true)
    {:ok, view, _} = live(c.as_sam, ~p"/spaces/#{space.id}/board/1")
    assert has_element?(view, "#card-1 .live .pulse")
    :ok = Desk.step(scope, :thinking, "Let me look")
    assert has_element?(view, "#card-1 .live", "Let me look")
    assert has_element?(view, "#agent-now", "Let me look")

    :ok = Desk.give_up(scope, :failed, "No such model")
    refute has_element?(view, "#card-1 .live")
  end

  test "whoever is too late is told who has it", %{as_sam: conn, space: space, dana: dana} do
    issue = issue(space)
    {:ok, view, _} = live(conn, ~p"/spaces/#{space.id}/board/1")
    {:ok, _} = Issues.claim(scope(dana), issue.id)
    # The click of someone who didn't see that yet.
    assert render_click(view, "claim") =~ "dana has it already."
    assert has_element?(view, "#holder", "dana")

    # Someone outside can't take it at all, so they come in first.
    assert {:error, :forbidden} = Issues.claim(scope(person()), issue.id)
    omar = person(name: "omar")
    {:ok, _} = Spaces.join(scope(omar), space.id)
    assert {:error, {:taken, "dana"}} = Issues.claim(scope(omar), issue.id)
  end

  test "what failed too often is decided by a person", c do
    issue =
      for _ <- 1..3, reduce: taken(c.space, c.dana) do
        issue ->
          {:ok, issue} = Issues.result(scope(c.dana), issue.id, issue.turn, :passed)
          {:ok, issue} = Issues.result(scope(c.sam), issue.id, issue.turn, {:failed, ["No"]})
          issue
      end

    {:ok, view, _} = live(c.as_sam, ~p"/")
    view |> element("#review-#{issue.id}", "failed too often") |> render_click()
    assert_redirect(view, "/spaces/#{c.space.id}/board/1")
    {:ok, view, _} = live(c.as_sam, ~p"/spaces/#{c.space.id}/board/1")
    view |> element("#decide-someone_else") |> render_click()
    assert has_element?(view, "#stage-ready #card-1")
    assert has_element?(view, "#results .round:nth-of-type(3)")
  end

  test "writing on it goes into its history", %{as_dana: conn, sam: sam, space: space} do
    issue = issue(space)
    {:ok, view, _} = live(conn, ~p"/spaces/#{space.id}/board/1")
    view |> form("#write", message: %{text: "Half done"}) |> render_submit()
    assert has_element?(view, "#history .item:first-child .said", "Half done")
    {:ok, _} = Issues.write(scope(sam), issue.id, "Thanks")
    assert has_element?(view, "#history .item:first-child .said", "Thanks")

    # The page has the same, also after switching.
    view |> element("#panel .ptop a", "Full page") |> render_click()
    assert has_element?(view, ".chatter #history .said", "Half done")
    assert page_title(view) =~ "#{issue.ref} Work"

    for n <- 1..60, do: {:ok, _} = Issues.write(scope(sam), issue.id, "Line #{n}")
    {:ok, view, _} = live(conn, ~p"/spaces/#{space.id}/issues/1")
    refute has_element?(view, "#history .said", "Half done")
    view |> element("#earlier") |> render_click()
    assert has_element?(view, "#history .said", "Half done")
    refute has_element?(view, "#earlier")
  end

  test "only what is yours", %{as_dana: conn, dana: dana, sam: sam, space: space} do
    issue(space)
    taken(space, dana)
    {:ok, issue} = Issues.claim(scope(sam), issue(space).id)
    {:ok, view, _} = live(conn, ~p"/spaces/#{space.id}/board")
    view |> element("#only-mine") |> render_click()
    assert has_element?(view, "#card-2")
    refute has_element?(view, "#card-1")
    refute has_element?(view, "#card-3")
    # Also what you are asked to check.
    {:ok, _} = Issues.result(scope(sam), issue.id, issue.turn, :passed)
    assert has_element?(view, "#card-3")
  end

  test "a visitor can look, and nothing else", %{conn: conn, space: space} do
    issue(space)
    {:ok, view, _} = conn |> log_in(person()) |> live(~p"/spaces/#{space.id}/board/1")
    for id <- ~w(claim new-issue write kind), do: refute(has_element?(view, "##{id}"))
    view |> element("#join-space") |> render_click()
    assert has_element?(view, "#claim")
  end

  test "an issue or a space that isn't there", %{
    conn: conn,
    as_dana: as_dana,
    space: space,
    sam: sam
  } do
    for path <- ~w(board/9 board/x board/-1 issues/99999999999999999999) do
      assert {:error, {:live_redirect, %{to: to}}} = live(as_dana, "/spaces/#{space.id}/#{path}")
      assert to == "/spaces/#{space.id}/board"
    end

    hidden = space(sam, :private)
    issue(hidden)
    conn = log_in(conn, owner())

    for id <- [hidden.id, Ecto.UUID.generate(), "x"],
        path <- ~w(board board/1 board/new issues/1 workflow workflow/stage workflow/automation) do
      assert {:error, {:live_redirect, %{to: "/spaces"}}} = live(conn, "/spaces/#{id}/#{path}")
    end
  end

  test "a message becomes an issue, and shows it", %{as_dana: conn, sam: sam, space: space} do
    chat = general(space)
    {:ok, _} = Agentboard.Chats.post(scope(sam), chat.id, Ecto.UUID.generate(), "Fix the import")
    {:ok, view, _} = live(conn, ~p"/spaces/#{space.id}")
    view |> element(".make-issue") |> render_click()
    assert has_element?(view, "#messages .msg .link", "Fix the import")
    refute has_element?(view, ".make-issue")
    {:ok, view, _} = live(conn, ~p"/spaces/#{space.id}/board/1")
    assert has_element?(view, "#panel dl a[href*='?at=']", "A message")
    {:ok, view, _} = live(conn, ~p"/spaces/#{space.id}")
    assert has_element?(view, "#messages .msg .link", "Fix the import")
  end

  test "a notice stays in the inbox until it's closed", %{
    as_dana: conn,
    dana: dana,
    sam: sam,
    space: space
  } do
    attrs = %{title: "Yours", kind: "feature", member: dana.id}
    {:ok, view, _} = live(conn, ~p"/")
    {:ok, _} = Issues.create(scope(sam), space.id, attrs)
    assert has_element?(view, "[id^=notice-]", "sam gave it to you")
    assert has_element?(view, "#rail-inbox .num", "1")
    view |> element("[id^=notice-] button") |> render_click()
    assert has_element?(view, "#inbox-empty")
  end

  test "alone, someone finishes without a review and says why", %{conn: conn, sam: sam} do
    space = space(sam)
    {:ok, issue} = Issues.claim(scope(sam), issue(space).id)
    {:ok, _} = Issues.result(scope(sam), issue.id, issue.turn, :passed)
    {:ok, inbox, _} = conn |> log_in(sam) |> live(~p"/")
    assert has_element?(inbox, "#review-#{issue.id}", "Nobody in A space can check")

    {:ok, view, _} = conn |> log_in(sam) |> live(~p"/spaces/#{space.id}/board/1")
    assert has_element?(view, "#waiting", "Nobody here can check it yet")
    refute has_element?(view, "#approve")
    view |> element("#skipping") |> render_click()
    view |> form("#skip-form", skip: %{reason: " "}) |> render_submit()
    assert has_element?(view, "#flash-error", "Say why")
    assert has_element?(view, "#stage-review #card-1")
    view |> form("#skip-form", skip: %{reason: "Only a typo"}) |> render_submit()
    assert has_element?(view, "#stage-done #card-1 .chip.warn", "Review skipped")
    assert has_element?(view, "#results .round .said", "Only a typo")
    refute has_element?(view, "#results .chip.ok")
    assert has_element?(view, "#history", "Skipped the review of")
    refute has_element?(inbox, "#review-#{issue.id}")
  end

  test "skipping is only for who may", %{sam: sam, dana: dana, space: space} = c do
    owner = owner()
    {:ok, _} = Agentboard.Workflows.require_person(scope(owner), "security", true)

    # As it was before a person looked at it.
    issue = taken(space, dana, "security")
    {:ok, issue} = Issues.result(scope(dana), issue.id, issue.turn, :passed)
    {:ok, _} = Issues.skip_review(scope(sam), issue.id, issue.turn, "The next one is enough")
    path = ~p"/spaces/#{space.id}/board/1"
    {:ok, theirs, _} = live(c.as_dana, path)
    refute has_element?(theirs, "#skipping")
    refute has_element?(theirs, "#skip-required")
    {:ok, view, _} = live(c.as_sam, path)
    assert has_element?(view, "#skip-required")
    refute has_element?(view, "#skipping")
    {:ok, people, _} = c.conn |> log_in(owner) |> live(~p"/people")
    people |> form("#allow-#{sam.id}", on: "true") |> render_change()
    assert has_element?(view, "#skipping")
    {:ok, people, _} = live(c.as_sam, ~p"/people")
    refute has_element?(people, "[id^=allow-]")
  end
end
