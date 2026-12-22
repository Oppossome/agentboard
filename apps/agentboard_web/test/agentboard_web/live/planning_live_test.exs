defmodule AgentboardWeb.PlanningLiveTest do
  @moduledoc "Changing issues, epics, and the plans that agents make, on the screens."
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.{Chats, Desk, Epics, Issues, Plans}

  setup %{conn: conn} do
    [sam, dana] = [person(name: "sam"), person(name: "dana")]
    pam = agent(name: "pam", job: "Planner", model: "a/model")
    space = space(sam, :open, [dana, pam])

    %{
      sam: sam,
      dana: dana,
      pam: pam,
      space: space,
      board: ~p"/spaces/#{space.id}/board",
      as_sam: log_in(conn, sam),
      as_dana: log_in(build_conn(), dana)
    }
  end

  defp next(c) do
    :ok = Desk.seen("r", [c.space.prefix], true)
    {_, scope} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    scope
  end

  defp create(c, attrs) do
    attrs = Map.merge(%{title: "Work", kind: "feature"}, Map.new(attrs))
    {:ok, issue} = Issues.create(scope(c.sam), c.space.id, attrs)
    issue
  end

  defp issue_now(c, number) do
    {:ok, %{issue: issue}} = Issues.get(scope(c.sam), c.space.id, number)
    issue
  end

  defp choose(view, where, value),
    do: view |> element(where) |> render_change(value)

  describe "an issue" do
    test "gets a priority, an epic and a checklist when it's added", c do
      {:ok, epic} = Epics.create(scope(c.sam), c.space.id, %{name: "Pay", goal: "Money"})
      {:ok, view, _} = live(c.as_sam, c.board <> "?epic=#{epic.id}")
      view |> element("#new-issue") |> render_click()
      assert has_element?(view, "#issue-form option[selected][value='#{epic.id}']")

      view
      |> form("#issue-form", issue: %{title: "A", priority: "urgent", checklist: "One\n\n Two "})
      |> render_submit()

      assert has_element?(view, "#card-1", "Urgent")
      assert has_element?(view, "#checklist", "Two")
      assert has_element?(view, "#in-epic option[selected]", "Pay")
      assert %{priority: :urgent, checklist: [_, _]} = issue_now(c, 1)
    end

    test "is changed, and whoever is late hears of it and keeps their words", c do
      create(c, title: "Old", text: "Before")
      {:ok, sam, _} = live(c.as_sam, c.board <> "/1")
      {:ok, dana, _} = live(c.as_dana, c.board <> "/1")
      for view <- [sam, dana], do: view |> element("#editing") |> render_click()

      sam |> form("#edit-form", edit: %{title: " "}) |> render_submit()
      assert has_element?(sam, "#edit-form .error")
      sam |> form("#edit-form", edit: %{title: "New", text: "After"}) |> render_submit()
      refute has_element?(sam, "#edit-form")
      assert has_element?(sam, "#words", "After")

      # Another priority isn't a change of the words.
      sam |> element("#editing") |> render_click()
      choose(sam, "#priority", %{"priority" => "low"})
      sam |> form("#edit-form", edit: %{title: "New", text: "Again"}) |> render_submit()
      assert has_element?(sam, "#words", "Again")
      assert has_element?(sam, "#history", "Before")

      dana |> form("#edit-form", edit: %{title: "Mine"}) |> render_submit()
      assert has_element?(dana, "#flash-error", "Someone else changed it")
      assert has_element?(dana, "#edit-form input[value='Mine']")
      assert issue_now(c, 1).title == "New"
      dana |> form("#edit-form") |> render_submit()
      assert issue_now(c, 1).title == "Mine"
    end

    test "is ticked off, and gets another priority", c do
      create(c, checklist: ["One", "Two"])
      {:ok, view, _} = live(c.as_sam, c.board <> "/1")
      choose(view, "#tick-2", %{"item" => "Two", "on" => "true"})
      assert has_element?(view, "#tick-2 input[checked]")
      refute has_element?(view, "#tick-1 input[checked]")
      choose(view, "#priority", %{"priority" => "low"})
      assert has_element?(view, "#card-1", "Low")
      assert has_element?(view, "#history", "Ticked")
    end

    test "waits for another, but not in a circle", c do
      [one, two] = [create(c, title: "One"), create(c, title: "Two")]
      {:ok, view, _} = live(c.as_sam, c.board <> "/2")
      choose(view, "#after", %{"other" => one.id})
      assert has_element?(view, "#card-2", "Waits for #{one.ref}")
      assert has_element?(view, "#waits", one.ref)
      assert has_element?(view, "#comes-after", "One")

      {:ok, other, _} = live(c.as_sam, c.board <> "/1")
      assert has_element?(other, "#comes-after", two.ref)
      # It isn't offered, so this is someone who is late.
      render_change(other, "after", %{"other" => two.id})
      assert has_element?(other, "#flash-error", "for ever")

      view |> element("#not-after-1") |> render_click()
      refute has_element?(view, "#waits")
    end

    test "shows its sub-issues, and waits for them", c do
      whole = create(c, title: "Whole", priority: "high")
      create(c, title: "Part", parent: whole.id)
      {:ok, view, _} = live(c.as_sam, c.board <> "/2")
      assert has_element?(view, "#part-of", "Whole")
      assert has_element?(view, "#card-2", "Part of")

      {:ok, whole, _} = live(c.as_dana, c.board <> "/1")
      assert has_element?(whole, "#parts #other-2", "Part")
      assert has_element?(whole, "#waits", "its sub-issues")

      view |> element("#dropping") |> render_click()
      view |> form("#drop-form", drop: %{reason: "Not needed"}) |> render_submit()
      assert has_element?(view, "#dropped", "Not needed")
      assert has_element?(whole, "#other-2", "won't be done")
      refute has_element?(view, "#editing")
      refute has_element?(view, "#priority")
    end

    test "isn't changed by someone who only looks", c do
      create(c, checklist: ["One"])
      {:ok, view, _} = live(log_in(build_conn(), person()), c.board <> "/1")
      assert has_element?(view, "#tick-1 input[disabled]")

      for id <- ~w(editing priority in-epic after dropping ask-for-plan),
          do: refute(has_element?(view, "##{id}"))

      render_change(view, "priority", %{"priority" => "low"})
      assert issue_now(c, 1).priority == :normal
    end
  end

  test "an epic is started, filled, filtered by and finished", c do
    create(c, title: "Loose")
    {:ok, view, _} = live(c.as_sam, c.board)

    {:ok, view, _} =
      view |> element("#new-epic") |> render_click() |> follow_redirect(c.as_sam)

    view |> form("#epic-form", epic: %{name: " "}) |> render_submit()
    assert has_element?(view, "#epic-form .error")

    {:ok, view, _} =
      view
      |> form("#epic-form", epic: %{name: "Pay", goal: "Money"})
      |> render_submit()
      |> follow_redirect(c.as_sam)

    assert has_element?(view, "#epic", "Money")
    refute has_element?(view, "#card-1")
    view |> element("#no-epic") |> render_click()
    assert has_element?(view, "#card-1")
    view |> element("#card-1") |> render_click()
    [epic] = with {:ok, epics} <- Epics.list(scope(c.sam), c.space.id), do: epics
    choose(view, "#in-epic", %{"epic" => epic.id})
    refute has_element?(view, "#card-1")
    view |> element("#epic-#{epic.id}") |> render_click()
    assert has_element?(view, "#card-1")
    assert has_element?(view, "#epic", "0 of 1 done")

    {:ok, page, _} =
      view |> element("#change-epic") |> render_click() |> follow_redirect(c.as_sam)

    page |> form("#epic-form", epic: %{name: "Paying"}) |> render_submit()
    {:ok, page, _} = live(c.as_sam, ~p"/spaces/#{c.space.id}/epics/#{epic.id}")
    assert has_element?(page, "#epic-form input[value=Paying]")
    # Only people can lead it.
    assert has_element?(page, "#epic-form option[value='#{c.sam.id}']")
    refute has_element?(page, "#epic-form option", "Engineer")

    {:ok, view, _} =
      page |> element("#finish-epic") |> render_click() |> follow_redirect(c.as_sam)

    assert has_element?(view, "#epic", "Finished")

    # Someone who only looks gets no page for it.
    visitor = log_in(build_conn(), person())
    assert {:error, {_, %{to: to}}} = live(visitor, ~p"/spaces/#{c.space.id}/epics/#{epic.id}")
    assert to == c.board
    {:ok, activity, _} = live(c.as_sam, ~p"/spaces/#{c.space.id}/activity")
    assert has_element?(activity, "#events", "Paying")
  end

  describe "a plan" do
    @parts [
      %{"title" => "First", "checklist" => ["It works"]},
      %{"title" => "Second", "after" => [1]},
      %{"title" => "Third"}
    ]

    test "is asked for, changed and approved", c do
      issue = create(c, title: "Large")
      {:ok, view, _} = live(c.as_sam, c.board <> "/1")
      choose(view, "#ask-for-plan", %{"member" => "Planner"})
      assert has_element?(view, "#planning", "pam")
      refute has_element?(view, "#ask-for-plan")
      scope = next(c)
      {:ok, running, _} = live(c.as_sam, ~p"/running")
      assert has_element?(running, "main", "Large")
      {:ok, plan} = Desk.propose(scope, "Three steps", @parts)

      assert has_element?(view, "#plan-#{plan.id}", "Three steps")
      assert has_element?(view, "#rail-inbox .num", "1")
      {:ok, inbox, _} = live(c.as_sam, ~p"/")
      assert has_element?(inbox, "#plan-#{plan.id}[href='#{c.board}/1']", issue.ref)

      # Two people look at it. What the second one saw is gone.
      {:ok, dana, _} = live(c.as_dana, c.board <> "/1")
      view |> element("#remove-#{plan.id}-3") |> render_click()
      old = %{"do" => "approve", "plan" => plan.id, "version" => "#{plan.version}"}
      render_click(dana, "plan", old)
      assert has_element?(dana, "#flash-error", "another look")
      choose(dana, "#who-#{plan.id}-1", who(dana, plan, 1, c.dana.id))
      dana |> element("#approve-#{plan.id}") |> render_click()

      refute has_element?(view, "#plan-#{plan.id}")
      assert has_element?(view, "#split-into #other-2", "dana")
      assert has_element?(view, "#history", "Split #{issue.ref} into")
      assert has_element?(view, "#history", "because a plan took its place")
      assert has_element?(view, "#stage-build #card-2")
      assert has_element?(view, "#card-3", "Waits for")
      refute has_element?(view, "#card-4")
      refute has_element?(inbox, "#plan-#{plan.id}")
      assert has_element?(view, "#history", "Approved the plan")
    end

    test "goes back with what has to change, or isn't wanted", c do
      issue = create(c, title: "Large")
      {:ok, _} = Plans.ask(scope(c.sam), issue.id, "Planner")
      {:ok, plan} = Desk.propose(next(c), "Three steps", @parts)
      {:ok, view, _} = live(c.as_sam, c.board <> "/1")
      view |> element("#again-#{plan.id}") |> render_click()
      view |> form("#again-form", again: %{text: "Smaller"}) |> render_submit()
      refute has_element?(view, "#again-form")
      assert has_element?(view, "#planning")
      assert has_element?(view, "#history", "Smaller")
      {:ok, plan} = Desk.propose(next(c), "One step", Enum.take(@parts, 2))
      view |> element("#decline-#{plan.id}") |> render_click()
      refute has_element?(view, "#plan-#{plan.id}")
      assert has_element?(view, "#ask-for-plan")
      refute has_element?(view, "#waits")
    end

    test "from a chat is shown under its message", c do
      chat = general(c.space)
      path = ~p"/spaces/#{c.space.id}/chats/#{chat.id}"
      {:ok, view, _} = live(c.as_dana, path)
      {:ok, _} = Chats.post(scope(c.dana), chat.id, Ecto.UUID.generate(), "@pam write it down")
      :ok = Desk.answer(next(c), "Like this?", {"Two things", @parts})
      [plan] = Plans.waiting(scope(c.dana))
      at_path = "#{path}?at=#{plan.message_number}"
      render_patch(view, at_path)
      assert has_element?(view, "#plan-#{plan.id}", "Two things")
      refute has_element?(view, "#again-#{plan.id}")

      {:ok, inbox, _} = live(c.as_dana, ~p"/")

      assert has_element?(
               inbox,
               "#plan-#{plan.id}[href='#{path}?at=#{plan.message_number}']"
             )

      {:ok, visitor, _} = live(log_in(build_conn(), person()), at_path)
      assert has_element?(visitor, "#plan-#{plan.id}")
      refute has_element?(visitor, "#approve-#{plan.id}")

      view |> element("#remove-#{plan.id}-1") |> render_click()
      assert has_element?(view, "#plan-#{plan.id}", "Can start now")
      view |> element("#approve-#{plan.id}") |> render_click()
      refute has_element?(view, "#approve-#{plan.id}")
      refute has_element?(inbox, "#plan-#{plan.id}")
      assert %{title: "Second"} = issue_now(c, 1)
      {:ok, board, _} = live(c.as_dana, c.board <> "/1")
      assert has_element?(board, "#history")
      {:ok, _, _} = live(c.as_dana, ~p"/spaces/#{c.space.id}/activity")
    end

    defp who(view, plan, n, member) do
      [name] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#who-#{plan.id}-#{n}-choice")
        |> LazyHTML.attribute("name")

      [_, version] = Regex.run(~r/\]\[(\d+)\]\[/, name)
      %{"who" => %{plan.id => %{version => %{"#{n}" => member}}}}
    end
  end
end
