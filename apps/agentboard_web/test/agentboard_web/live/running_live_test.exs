defmodule AgentboardWeb.RunningLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Desk, Issues, Runs, Spaces}

  setup do
    sam = person(name: "sam")
    ada = agent(name: "ada", model: "a/model")
    space = space(sam, :open, [ada])
    %{sam: sam, ada: ada, space: space, issue: issue(space)}
  end

  defp start(c) do
    :ok = Desk.seen("r", [c.space.prefix], true)
    Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
  end

  test "shows who is running and each line as it comes", %{conn: conn} = c do
    {:ok, view, _} = conn |> log_in(c.sam) |> live(~p"/running")
    assert has_element?(view, "#no-runner")
    assert has_element?(view, "#rail-running .runs", "0")

    {_run, scope} = start(c)
    assert has_element?(view, "#rail-running .runs", "1")
    refute has_element?(view, "#no-runner")
    assert has_element?(view, "#agent-#{c.ada.id} .pulse")
    assert has_element?(view, ".loghead", c.issue.ref)

    :ok = Desk.step(scope, :thinking, "Let me <b>look</b>")
    :ok = Desk.step(scope, :ran, "mix test", "1 test, 0 failures")
    assert has_element?(view, "#steps .step.thinking", "Let me <b>look</b>")
    assert has_element?(view, "#steps .step[data-kind=ran] pre", "1 test, 0 failures")

    view |> element("#only-thinking") |> render_click()
    refute has_element?(view, "#steps .step[data-kind=ran]")
    :ok = Desk.step(scope, :ran, "ls")
    refute has_element?(view, "#steps .step[data-kind=ran]")
    :ok = Desk.step(scope, :thinking, "Again")
    assert has_element?(view, "#steps .step.thinking", "Again")
    view |> element("#only-actions") |> render_click()
    assert has_element?(view, "#steps .step[data-kind=ran]", "ls")
    refute has_element?(view, "#steps .step.thinking")
  end

  test "whoever can take an issue back can stop it", %{conn: conn} = c do
    {run, scope} = start(c)
    {:ok, view, _} = conn |> log_in(c.sam) |> live(~p"/running/#{c.ada.id}")
    view |> element("#stop") |> render_click()
    view |> element("#confirm-stop .danger") |> render_click()
    refute Desk.alive?(scope)
    refute has_element?(view, "#stop")
    assert has_element?(view, "#rail-running .runs", "0")
    assert {:ok, %{stage: %{type: :wait}}} = Issues.get(scope(c.sam), c.space.id, 1)

    # Again, from a page that didn't hear of it.
    render_click(view, "stop", %{"about" => run.id})
    assert has_element?(view, ".flash", "It had ended already")
  end

  test "others can't stop it, also not with a made-up request", %{conn: conn} = c do
    {run, scope} = start(c)
    {:ok, view, _} = conn |> log_in(person()) |> live(~p"/running/#{c.ada.id}")
    assert has_element?(view, ".loghead", c.issue.ref)
    refute has_element?(view, "#stop")
    render_click(view, "stop", %{"about" => run.id})
    assert Desk.alive?(scope)
  end

  test "losing access to a space ends its log at once", %{conn: conn} = c do
    {_, scope} = start(c)
    :ok = Desk.step(scope, :thinking, "A secret plan")
    {:ok, view, _} = conn |> log_in(person()) |> live(~p"/running/#{c.ada.id}")
    assert has_element?(view, "#steps", "A secret plan")

    {:ok, _} = Spaces.change_settings(scope(c.sam), c.space.id, %{access: :private})
    :ok = Desk.step(scope, :thinking, "More of it")
    assert has_element?(view, "#hidden-log")
    refute has_element?(view, "#steps", "A secret plan")
    refute render(view) =~ "More of it"
    refute render(view) =~ c.issue.ref
    assert has_element?(view, "#agent-#{c.ada.id}", "In a space that you can't see")
  end

  test "the issue says what the agent does, and later what it changed", %{conn: conn} = c do
    path = ~p"/spaces/#{c.space.id}/board/1"
    {:ok, view, _} = conn |> log_in(c.sam) |> live(path)
    view |> form("#give", member: c.ada.id) |> render_change()
    assert has_element?(view, "#agent-now", "isn't working on it right now")
    assert has_element?(view, "#agent-now", "Agents can't work now")

    {_, scope} = start(c)
    assert has_element?(view, "#agent-now", "ada is working on it")

    commit = String.duplicate("a", 40)
    file = %{"path" => "lib/a.ex", "added" => 1, "removed" => 2, "patch" => "@@\n+new"}
    change = %{commit: commit, branch: "agentboard/as-1", files: [file], paths: ["lib/a.ex"]}
    {:ok, _} = Desk.hand_in(scope, change)
    refute has_element?(view, "#agent-now")
    assert has_element?(view, ".commit", commit)
    assert has_element?(view, ".diff code", "lib/a.ex")
    assert has_element?(view, ".diff pre", "+new")
    assert has_element?(view, "#history", "as commit aaaaaaaaaa")
  end

  test "a failed run says why, on the issue and in the log", %{conn: conn} = c do
    {_, scope} = start(c)
    :ok = Desk.give_up(scope, :failed, "No such model")
    {:ok, view, _} = conn |> log_in(c.sam) |> live(~p"/spaces/#{c.space.id}/board/1")
    assert has_element?(view, "#agent-now", "No such model")
    assert has_element?(view, "#history", "Couldn't go on with")
    {:ok, view, _} = conn |> log_in(c.sam) |> live(~p"/running")
    assert has_element?(view, ".loghead .chip.warn", "Failed")
    assert has_element?(view, ".quiet", "No such model")
    assert Runs.running(scope(c.sam)) == 0
  end

  test "can be about one space", %{conn: conn} = c do
    start(c)
    other = space(c.sam)
    {:ok, view, _} = conn |> log_in(c.sam) |> live(~p"/running")
    view |> element("#menu-in-#{other.id}") |> render_click()
    refute has_element?(view, "#agent-#{c.ada.id}")
    view |> element("#menu-in-#{c.space.id}") |> render_click()
    assert has_element?(view, "#agent-#{c.ada.id}")
    {:ok, _, _} = conn |> log_in(c.sam) |> live(~p"/running/nonsense?in=nonsense&only=x")
  end
end
