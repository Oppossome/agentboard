defmodule AgentboardWeb.ReviewLiveTest do
  @moduledoc "What people see of agents that check work, merge it and ask."
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Desk, Issues, Questions, Spaces}

  setup %{conn: conn} do
    sam = person(name: "sam")
    dana = person(name: "dana")
    ada = agent(name: "ada", model: "a/model")
    rex = agent(name: "rex", model: "a/model", job: "Reviewer")
    space = space(sam, :open, [dana, ada, rex])
    issue(space)

    %{
      as_sam: log_in(conn, sam),
      as_dana: log_in(build_conn(), dana),
      sam: sam,
      dana: dana,
      space: space,
      path: ~p"/spaces/#{space.id}/board/1"
    }
  end

  defp next(c) do
    :ok = Desk.seen("r", [c.space.prefix], true)
    {_, scope} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    scope
  end

  defp hand_in(c, letter, path \\ "lib/a.ex") do
    files = [%{"path" => path, "added" => 1, "removed" => 0, "patch" => "+1"}]
    commit = String.duplicate(letter, 40)
    change = %{commit: commit, branch: "agentboard/as-1", files: files, paths: [path]}
    {:ok, _} = Desk.hand_in(next(c), change)
  end

  defp ask(c, question) do
    {:ok, question} = Desk.ask(next(c), question)
    question
  end

  @which %{kind: :question, text: "Which color?", why: "Both fit", options: ["Blue", "Red"]}
  @command %{kind: :command, text: "May I?", why: "To build it", words: ["make", "all"]}

  test "a round between two agents, up to the project", c do
    {:ok, view, _} = live(c.as_sam, c.path)
    hand_in(c, "a")
    assert has_element?(view, "#agent-now", "rex isn't checking it right now")
    scope = next(c)
    assert has_element?(view, "#agent-now", "rex is checking it")
    assert has_element?(view, "#check-myself")

    {:ok, _} = Desk.reviewed(scope, {:failed, ["No test"]})
    assert has_element?(view, "#panel, main", "Sent back by rex")
    hand_in(c, "b")
    {:ok, _} = Desk.reviewed(next(c), {:passed, "I ran the tests"})
    assert has_element?(view, "#by-itself", "goes into the project")
    refute has_element?(view, "#agent-now")
    refute has_element?(view, "#deciding")

    scope = next(c)
    {:ok, _} = Desk.done(scope, {:merged, String.duplicate("c", 40)})
    refute has_element?(view, "#by-itself")
    assert has_element?(view, "#history", "cccccccccc")

    # What agentboard does itself is in the space's history too.
    {:ok, activity, _} = live(c.as_dana, ~p"/spaces/#{c.space.id}/activity")
    assert has_element?(activity, "#events", "agentboard")
    activity |> element("main a, main button", "Agents") |> render_click()
    assert has_element?(activity, "#events")
  end

  test "what the tests or the merge sent back says so, without a name", c do
    {:ok, _} = Spaces.change_settings(scope(c.sam), c.space.id, %{tests: "mix test"})
    {:ok, flow, _} = live(c.as_sam, ~p"/spaces/#{c.space.id}/workflow?stage=review")
    flow |> element("#flow-review") |> render_click()
    assert has_element?(flow, "#set-tests input[checked]")

    {:ok, view, _} = live(c.as_sam, c.path)
    hand_in(c, "a")
    assert has_element?(view, "#by-itself", "The tests run")
    {:ok, _} = Desk.done(next(c), {:tested, ["1 test, 1 failure"]})
    assert has_element?(view, "main, aside", "Sent back, because the tests failed")

    {:ok, activity, _} = live(c.as_sam, ~p"/spaces/#{c.space.id}/activity")
    assert has_element?(activity, "#events")
  end

  test "a change of logins says so", c do
    {:ok, view, _} = live(c.as_sam, c.path)
    refute has_element?(view, "#touches")
    hand_in(c, "a", "lib/login.ex")
    assert has_element?(view, "#touches")
  end

  test "a question is in the inbox, and answered on the issue", c do
    {:ok, inbox, _} = live(c.as_sam, ~p"/")
    question = ask(c, @which)
    assert has_element?(inbox, "#question-#{question.id}", "Which color?")
    assert has_element?(inbox, "#rail-inbox .num", "1")
    inbox |> element("#question-#{question.id}") |> render_click()
    assert_redirect(inbox, c.path)

    {:ok, theirs, _} = live(c.as_dana, c.path)
    assert has_element?(theirs, "#question-#{question.id}", "Waiting for sam")
    refute has_element?(theirs, "button[phx-value-answer='1']")
    render_click(theirs, "answer", %{"question" => question.id, "answer" => "1"})
    assert [_] = Questions.waiting(scope(c.sam))

    {:ok, view, _} = live(c.as_sam, c.path)
    refute has_element?(view, "#agent-now")
    view |> element("button[phx-value-answer='2']") |> render_click()
    refute has_element?(view, "#question-#{question.id}")
    assert has_element?(view, "#answered-#{question.id}", "Red")
    assert has_element?(theirs, "#answered-#{question.id}", "Red")
    assert has_element?(view, "#agent-now")
  end

  test "someone else answers it, in their own words", c do
    question = ask(c, @which)
    {:ok, view, _} = live(c.as_sam, c.path)
    {:ok, theirs, _} = live(c.as_dana, c.path)

    view
    |> form("#pass-question-#{question.id}", to: %{question.id => c.dana.id})
    |> render_change()

    refute has_element?(view, "button[phx-value-answer='1']")
    assert has_element?(theirs, "button[phx-value-answer='1']")

    view |> element("button.myself") |> render_click()
    assert has_element?(view, "button[phx-value-answer='1']")
    theirs |> element("button.myself") |> render_click()

    theirs |> form(".own-answer", answer: %{text: "Gre"}) |> render_change()
    assert has_element?(theirs, ".own-answer input[value=Gre]")
    theirs |> form(".own-answer", answer: %{text: "Green"}) |> render_submit()
    assert has_element?(view, "#answered-#{question.id}", "Green")
    assert has_element?(view, "#answered-#{question.id}", "dana")
  end

  test "a command is allowed for this space from now on", c do
    {:ok, _} =
      Spaces.change_settings(scope(c.sam), c.space.id, %{commands: :list, command_list: []})

    question = ask(c, @command)
    {:ok, view, _} = live(c.as_sam, c.path)
    assert has_element?(view, "#question-#{question.id} .cmdbox", "make all")
    refute has_element?(view, ".own-answer")
    view |> element("button[phx-value-answer=always]") |> render_click()
    {:ok, {settings, _}} = Spaces.settings(scope(c.sam), c.space.id)
    assert settings.command_list == ["make all"]
    assert has_element?(view, "#answered-#{question.id}", "Always allow it here")
  end

  test "the parts of the inbox show what their names say", c do
    question = ask(c, @which)
    taken = taken(c.space, c.dana)
    {:ok, _} = Issues.result(scope(c.dana), taken.id, taken.turn, :passed)
    {:ok, issue} = Issues.ask_someone(scope(c.sam), taken.id, c.sam.id)

    {:ok, view, _} = live(c.as_sam, ~p"/")
    assert has_element?(view, "#menu-inbox-all", "2")
    view |> element("#menu-inbox-decisions") |> render_click()
    assert has_element?(view, "#menu-inbox-decisions[aria-current]")
    assert has_element?(view, "#question-#{question.id}")
    refute has_element?(view, "main a[href$='/board/#{issue.number}']")
    view |> element("#menu-inbox-reviews") |> render_click()
    refute has_element?(view, "#question-#{question.id}")
    assert has_element?(view, "main a[href$='/board/#{issue.number}']")
    view |> element("#menu-inbox-mentions") |> render_click()
    assert has_element?(view, "#inbox-empty")
    assert {:ok, _, _} = live(c.as_sam, ~p"/?show=nonsense")
  end
end
