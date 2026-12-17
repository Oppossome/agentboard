defmodule AgentboardWeb.WorkflowLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Issues, Workflow, Workflows}

  setup %{conn: conn} do
    sam = person(name: "sam")
    space = space(sam, :open)
    {:ok, view, _} = conn |> log_in(sam) |> live(~p"/spaces/#{space.id}/workflow")
    %{sam: sam, space: space, view: view}
  end

  defp flow(c) do
    {:ok, %{workflow: flow}} = Workflows.get(scope(c.sam), c.space.id)
    flow
  end

  test "the lead changes a stage", %{view: view} = c do
    assert has_element?(view, "#flow-review[aria-current]")
    view |> form("#stage-words-review", stage: %{name: "Check", text: "Look"}) |> render_submit()
    assert has_element?(view, "#flow-review", "Check")
    view |> element("#limit-less") |> render_click()
    view |> form("#set-who", who: "person") |> render_change()

    assert %{name: "Check", text: "Look", who: :person, limit: nil} =
             Workflow.stage(flow(c), "review")

    view |> form("#set-pass", pass: "final") |> render_change()
    assert %{pass: "final"} = Workflow.stage(flow(c), "review")
  end

  test "tests can run first, or be enough", %{view: view} = c do
    tests? = fn -> Workflow.stage(flow(c), "review").tests end
    assert tests?.()
    view |> form("#set-tests", on: "false") |> render_change()
    refute tests?.()

    # The usual workflow has a chore for which they are enough.
    row = "#automation-3"
    assert has_element?(view, row, "only run the tests")
    assert has_element?(view, row, "Does nothing until the rules say")

    {:ok, _} = Agentboard.Spaces.change_settings(scope(c.sam), c.space.id, %{tests: "mix test"})
    refute has_element?(view, row, "Does nothing until the rules say")
  end

  test "a change that could leave an issue stuck is refused, with why", %{view: view} = c do
    before = flow(c)
    view |> element("#move-right") |> render_click()
    assert has_element?(view, "#flash-error")
    assert flow(c) == before
  end

  test "a stage is added and removed", %{view: view} = c do
    view |> element("#new-stage") |> render_click()
    params = %{name: "Try it", what: "person", after: "review"}
    view |> form("#stage-form", new_stage: params) |> render_submit()
    assert has_element?(view, ".flow .stage[aria-current].human", "Try it")
    assert [_, _, _, %{name: "Try it", fail: "build"}, _, _] = flow(c).stages

    view |> element("#remove-stage") |> render_click()
    refute has_element?(view, ".flow", "Try it")

    # One with issues in it asks where they go.
    {:ok, issue} = Issues.claim(scope(c.sam), issue(c.space).id)
    {:ok, _} = Issues.result(scope(c.sam), issue.id, issue.turn, :passed)
    view |> element("#flow-review") |> render_click()
    refute has_element?(view, "#remove-stage")
    view |> form("#remove-to", to: "final") |> render_change()
    refute has_element?(view, "#flow-review")
    assert {:ok, %{issue: %{stage: "final"}}} = Issues.get(scope(c.sam), c.space.id, 1)
  end

  test "an automation is added, turned off and removed", %{view: view} = c do
    view |> element("#new-automation") |> render_click()
    wrong = %{kind: "chore", when: "pass:review", then: "send:build"}
    view |> form("#automation-form", automation: wrong) |> render_submit()
    assert has_element?(view, "#flash-error", "wrong way")

    right = %{kind: "chore", when: "pass:review", then: "send:final"}
    view |> form("#automation-form", automation: right) |> render_submit()
    assert_patch(view, "/spaces/#{c.space.id}/workflow")
    assert has_element?(view, "#automation-0", "a chore")
    view |> form("#switch-0", on: "false") |> render_change()
    assert has_element?(view, "#automation-0.isoff")
    view |> element("#automation-0 .remove") |> render_click()
    assert has_element?(view, "#automation-0", "a security issue")

    # This one protects security work, so it asks once more.
    view |> form("#switch-0", on: "false") |> render_change()
    refute hd(flow(c).automations).off
    view |> element("#confirm-off .danger") |> render_click()
    assert hd(flow(c).automations).off
    assert has_element?(view, "#unsafe", "security")
  end

  test "starts again from a ready-made one", %{view: view} = c do
    view |> form("#preset", name: "No review") |> render_change()
    view |> element("#confirm-preset .danger") |> render_click()
    assert flow(c) == Workflow.ready_made("No review")
  end

  test "only the owner decides for every space", %{view: view, conn: conn} = c do
    assert has_element?(view, "#require-data input[type=checkbox][disabled]")
    owner = owner(name: "olga")
    {:ok, theirs, _} = conn |> log_in(owner) |> live(~p"/spaces/#{c.space.id}/workflow")
    assert has_element?(theirs, "#not-lead")
    for id <- ~w(preset new-stage new-automation), do: refute(has_element?(theirs, "##{id}"))
    assert has_element?(theirs, "#set-who select[disabled]")

    theirs |> form("#require-data", on: "true") |> render_change()
    assert has_element?(view, "#automation-1", "olga requires this")
    assert has_element?(view, "#automation-1 input[type=checkbox][disabled]")
    view |> form("#set-pass", pass: "done") |> render_change()
    view |> element("#flow-final") |> render_click()
    view |> element("#remove-stage") |> render_click()
    assert has_element?(view, "#flash-error", "Data")
    assert has_element?(view, "#flow-final")
  end

  test "changes by someone who isn't the lead go to the board's page", %{conn: conn} = c do
    for path <- ["stage", "automation"] do
      assert {:error, {:live_redirect, %{to: to}}} =
               conn |> log_in(person()) |> live("/spaces/#{c.space.id}/workflow/#{path}")

      assert to == "/spaces/#{c.space.id}/workflow"
    end
  end
end
