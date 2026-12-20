defmodule AgentboardWeb.KnowledgeLiveTest do
  @moduledoc "Knowledge on the pages: writing it down, sorting it, finding it and deciding."
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Desk, Knowledge, Meetings}

  setup %{conn: conn} do
    [sam, dana, eve] = [owner(name: "sam"), person(name: "dana"), person(name: "eve")]
    ada = agent(name: "ada", model: "a/model")
    space = space(sam, :open, [dana, ada])

    %{
      conn: log_in(conn, sam),
      theirs: log_in(build_conn(), dana),
      guest: log_in(build_conn(), eve),
      sam: scope(sam),
      dana: scope(dana),
      space: space
    }
  end

  defp entry(scope, c, title, attrs \\ %{}) do
    attrs = Map.merge(%{"title" => title, "text" => "About #{title}"}, attrs)
    {:ok, entry} = Knowledge.create(scope, c.space.id, attrs)
    learn()
    entry
  end

  defp write(view, title, text) do
    view
    |> form("#entry-form", entry: %{title: title, text: text})
    |> render_submit()
  end

  test "a member proposes, and whoever keeps the knowledge finds it in the inbox", c do
    {:ok, view, _} = live(c.theirs, ~p"/spaces/#{c.space.id}/knowledge")
    assert has_element?(view, "#no-knowledge")
    view |> element("#new-entry") |> render_click()
    assert view |> element("#entry-form") |> render_submit(%{entry: %{title: "", text: ""}})
    assert has_element?(view, "#entry-form")
    write(view, "Deploys", "Only on Monday")
    assert has_element?(view, "#waits")
    refute has_element?(view, "#accept")

    {:ok, inbox, _} = live(c.conn, ~p"/?show=reviews")
    {:ok, %{entries: [%{id: id}]}} = Knowledge.list(c.sam, c.space.id)
    assert has_element?(inbox, "#entry-#{id}", "Deploys")

    {:ok, mine, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge/#{id}")
    assert has_element?(mine, "#menu-knowledge .num", "1")
    mine |> element("#accept") |> render_click()
    assert {:ok, %{state: :accepted}} = Knowledge.get(c.sam, id)
    refute has_element?(view, "#waits")
    refute has_element?(inbox, "#entry-#{id}")

    mine |> element("#outdate") |> render_click()
    assert has_element?(mine, "#old #pick-#{id}")
    {:ok, activity, _} = live(c.conn, ~p"/spaces/#{c.space.id}/activity")
    for what <- ["Proposed", "Accepted"], do: assert(render(activity) =~ "#{what} the knowledge")
  end

  test "someone decides only about what they read", c do
    entry = entry(c.dana, c, "Deploys")
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge/#{entry.id}")
    edits = entry.edits
    {:ok, _} = Knowledge.edit(c.dana, entry.id, edits, %{"text" => "Any day"})
    render_click(view, "decide", %{"state" => "accepted", "edits" => "#{edits}"})
    assert {:ok, %{state: :proposed}} = Knowledge.get(c.sam, entry.id)
    assert has_element?(view, "#flash-error")
  end

  test "a change by others doesn't take away what someone types", c do
    entry = entry(c.sam, c, "Deploys")
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge/#{entry.id}")
    view |> element("#edit") |> render_click()
    view |> form("#entry-form", entry: %{text: "Half"}) |> render_change()
    {:ok, _} = Knowledge.edit(c.sam, entry.id, entry.edits, %{"text" => "Other"})
    assert has_element?(view, "#entry-form textarea", "Half")
    view |> form("#entry-form") |> render_submit()
    assert {:ok, %{text: "Other"}} = Knowledge.get(c.sam, entry.id)
    assert has_element?(view, "#entry-form textarea", "Half")
  end

  test "folders can be made, filled, renamed and deleted without losing anything", c do
    entry = entry(c.sam, c, "Deploys")
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge")
    view |> element("#new-folder") |> render_click()
    view |> form("#folder-form", folder: %{name: "Server"}) |> render_submit()
    {:ok, %{folders: [%{id: id}]}} = Knowledge.list(c.sam, c.space.id)
    assert has_element?(view, "#folder h3", "Server")

    view |> element("#folder-inside") |> render_click()
    view |> form("#folder-form", folder: %{name: "Linux"}) |> render_submit()
    {:ok, %{folders: folders}} = Knowledge.list(c.sam, c.space.id)
    assert inner = Enum.find(folders, &(&1.path == "Server/Linux"))

    {:ok, page, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge/#{entry.id}")
    page |> element("#move") |> render_change(%{"folder" => inner.id})
    assert has_element?(page, "#folder-#{id} .m", "1")

    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge?folder=#{id}")
    view |> element("#rename-folder") |> render_click()
    view |> form("#folder-form", folder: %{name: "Machines"}) |> render_submit()
    assert has_element?(view, "#folder h3", "Machines")
    view |> element("#deleting-folder") |> render_click()
    view |> element("#confirm-delete button", "Delete it") |> render_click()
    assert {:ok, %{folder: %{path: "Linux"}}} = Knowledge.get(c.sam, entry.id)
    refute has_element?(view, "#folder")
  end

  test "search finds the same words and the same meaning", c do
    entry = entry(c.sam, c, "Deploys")
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge")
    view |> form("#search", q: "deploys") |> render_change()
    assert has_element?(view, "#found #pick-#{entry.id}")
    view |> form("#search", q: "xylophone") |> render_change()
    assert has_element?(view, "#nothing-found")
    view |> form("#search", q: "") |> render_change()
    refute has_element?(view, "#found")
  end

  test "a similar entry is pointed out once", c do
    entry = entry(c.sam, c, "Deploys")
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge/new")
    write(view, entry.title, entry.text)
    assert has_element?(view, "#same", "Deploys")
    write(view, entry.title, entry.text)
    assert {:ok, %{entries: [_, _]}} = Knowledge.list(c.sam, c.space.id)
  end

  test "what an agent looked for and didn't find can be answered or put aside", c do
    issue = issue(c.space)
    {_, run} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    {:ok, []} = Desk.look_up(run, "How do we deploy?")
    {:ok, []} = Desk.look_up(run, "Which color is the logo?")
    {:ok, %{gaps: gaps}} = Knowledge.list(c.sam, c.space.id)
    [deploy, color] = for q <- ~w(deploy color), do: Enum.find(gaps, &(&1.question =~ q))

    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge")
    view |> element("#gap-#{deploy.id}") |> render_click()
    assert has_element?(view, "#about-gap", "ada")
    write(view, "Deploys", "Only on Monday")
    refute has_element?(view, "#gap-#{deploy.id}")
    view |> element("#gap-#{color.id}") |> render_click()
    view |> element("#not-needed") |> render_click()
    refute has_element?(view, "#gaps")

    {:ok, board, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{issue.number}")
    assert has_element?(board, "#learned")
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/knowledge/new?issue=#{issue.number}")
    assert has_element?(view, "#about-issue")
    write(view, "Learned", "Something")
    assert has_element?(view, "#from-issue")
    assert has_element?(board, "#knowledge", "Learned")
  end

  test "the result of a meeting becomes knowledge", c do
    attrs = %{"title" => "Colors", "items" => ["Which?"], "members" => [c.dana.member.id]}
    {:ok, meeting} = Meetings.call(c.sam, c.space.id, attrs)
    {:ok, _} = Meetings.settle(c.sam, meeting.id, 0, "Green")
    {:ok, page, _} = live(c.conn, AgentboardWeb.MeetingParts.meeting_path(meeting))

    {:ok, view, _} =
      page |> element("#learned-#{meeting.id}") |> render_click() |> follow_redirect(c.conn)

    assert has_element?(view, "#entry-form textarea", "Green")
    view |> form("#entry-form") |> render_submit()
    assert has_element?(view, "#from-meeting", "Colors")
  end

  test "a guest reads and can't write, and a private space stays hidden", c do
    entry = entry(c.sam, c, "Deploys")
    {:ok, view, _} = live(c.guest, ~p"/spaces/#{c.space.id}/knowledge/#{entry.id}")
    for id <- ~w(new-entry new-folder edit outdate move), do: refute(has_element?(view, "##{id}"))
    render_click(view, "move", %{"folder" => ""})
    render_click(view, "decide", %{"state" => "outdated", "edits" => "#{entry.edits}"})
    assert {:ok, %{state: :accepted}} = Knowledge.get(c.sam, entry.id)

    private = space(c.sam.member, :private)
    to = ~p"/spaces/#{private.id}/knowledge"
    assert {:error, {:live_redirect, %{to: "/spaces"}}} = live(c.guest, to)
    assert {:error, {:live_redirect, %{to: ^to}}} = live(c.conn, "#{to}/#{entry.id}")
  end
end
