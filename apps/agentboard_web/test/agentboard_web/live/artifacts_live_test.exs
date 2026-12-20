defmodule AgentboardWeb.ArtifactsLiveTest do
  @moduledoc "The pages that agents published, where they're listed, opened and removed."
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Artifacts, Chats, Desk, Spaces}

  setup %{conn: conn} do
    [sam, dana] = [owner(name: "sam"), person(name: "dana")]
    ada = agent(name: "ada", model: "a/model")
    space = space(sam, :open, [dana, ada])
    issue = issue(space)

    %{
      conn: log_in(conn, sam),
      theirs: log_in(build_conn(), dana),
      sam: scope(sam),
      space: space,
      issue: issue
    }
  end

  defp next(c) do
    {_, run} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    run
  end

  defp publish(run) do
    files = %{"index.html" => "<h1>One</h1>"}
    {:ok, artifact} = Desk.publish(run, %{title: "Report", about: "Numbers"}, files)
    artifact
  end

  defp change(run, artifact, from) do
    files = %{"index.html" => "<h1>#{from + 1}</h1>"}
    {:ok, _} = Desk.change_artifact(run, artifact.id, from, %{}, files, [], "Larger")
  end

  # Where the page in the frame comes from.
  defp source(view) do
    view
    |> element("#open-artifact iframe")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.attribute("src")
  end

  test "one is listed, on its issue, and opens in a frame under a bar", c do
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/artifacts")
    assert has_element?(view, "#no-artifacts")
    run = next(c)
    %{id: id} = artifact = publish(run)
    assert has_element?(view, "#pick-#{id}", "Report")

    {:ok, board, _} = live(c.conn, ~p"/spaces/#{c.space.id}/board/#{c.issue.number}")
    assert has_element?(board, "#artifact-#{id}", "ada")

    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/artifacts/#{id}?version=1")
    assert has_element?(view, "#whose", "ada")
    assert has_element?(view, "iframe[sandbox='allow-scripts'][referrerpolicy='no-referrer']")
    assert ["/artifacts/" <> _] = source(view)

    {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{"scripts" => "false"})
    assert has_element?(view, "#frame-#{id}-1-plain iframe[sandbox='']")
    assert has_element?(view, "#for-issue")

    # The history tells about it.
    change(run, artifact, 1)
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/activity")
    assert render(view) =~ "Published the artifact"
    assert render(view) =~ "now version 2"
    assert has_element?(view, ".said", "Larger")
  end

  test "an open version stays until someone asks for the newer one, and can come back", c do
    run = next(c)
    %{id: id} = artifact = publish(run)
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}/artifacts/#{id}")
    path = ~p"/spaces/#{c.space.id}/artifacts/#{id}?version=1"
    refute has_element?(view, "#newer")

    change(run, artifact, 1)
    assert has_element?(view, "#frame-#{id}-1-scripts")
    assert has_element?(view, "#newer")

    view |> element("#show-newest") |> render_click()
    assert has_element?(view, "#frame-#{id}-2-scripts")
    view |> element("#version") |> render_change(%{"version" => "1"})
    assert has_element?(view, "#frame-#{id}-1-scripts")

    {:ok, theirs, _} = live(c.theirs, path)
    assert has_element?(theirs, "#newer")
    refute has_element?(theirs, "#go-back")
    refute has_element?(theirs, "#removing")

    view |> element("#go-back") |> render_click()
    assert has_element?(view, "#frame-#{id}-3-scripts")
    assert {:ok, %{content: "<h1>One</h1>"}} = Artifacts.file(c.sam, id, 3, "index.html")
  end

  test "whoever looked at an older one doesn't undo a version they haven't seen", c do
    run = next(c)
    artifact = publish(run)
    change(run, artifact, 1)
    path = ~p"/spaces/#{c.space.id}/artifacts/#{artifact.id}?version=1"
    {:ok, view, _} = live(c.conn, path)
    change(run, artifact, 2)
    render_click(view, "go-back", %{"newest" => "2"})
    assert {:ok, %{version: 3}} = Artifacts.get(c.sam, artifact.id)
    assert has_element?(view, "#newer")
  end

  test "one can be removed and brought back, by whoever may do that", c do
    %{id: id} = publish(next(c))
    path = ~p"/spaces/#{c.space.id}/artifacts/#{id}?version=1"
    {:ok, view, _} = live(c.conn, path)
    {:ok, theirs, _} = live(c.theirs, path)

    view |> element("#removing") |> render_click()
    view |> element("#confirm-remove button", "Remove it") |> render_click()
    for v <- [view, theirs], do: assert(has_element?(v, "#gone"))
    for v <- [view, theirs], do: refute(has_element?(v, "iframe"))
    assert has_element?(view, "#removed #pick-#{id}")
    refute has_element?(theirs, "#pick-#{id}")
    render_click(theirs, "bring-back", %{})
    assert {:ok, %{removed_at: at}} = Artifacts.get(c.sam, id)
    assert at

    view |> element("#bring-back") |> render_click()
    for v <- [view, theirs], do: assert(has_element?(v, "iframe"))
  end

  test "one that was made for an answer is under that message", c do
    next(c)
    {:ok, [chat | _]} = Chats.list(c.sam, c.space.id)
    {:ok, view, _} = live(c.conn, ~p"/spaces/#{c.space.id}")
    {:ok, _} = Chats.post(c.sam, chat.id, Ecto.UUID.generate(), "@ada a chart please")
    %{id: id, message_number: number} = publish(next(c))
    assert has_element?(view, "#message-#{number} #artifact-#{id}")
  end

  test "it opens only in its own space, and not for a stranger", c do
    %{id: id} = publish(next(c))
    other = space(c.sam.member, :private)
    to = ~p"/spaces/#{other.id}/artifacts"
    assert {:error, {:live_redirect, %{to: ^to}}} = live(c.conn, "#{to}/#{id}")
    assert {:error, {:live_redirect, %{to: "/spaces"}}} = live(c.theirs, to)
  end
end
