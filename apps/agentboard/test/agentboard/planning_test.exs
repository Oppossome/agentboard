defmodule Agentboard.PlanningTest do
  @moduledoc "Epics, priorities, what waits for what, and changing an issue."
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Epics, Events, Issues, Spaces, Workflow, Workflows}
  alias Agentboard.Issues.Issue

  setup do
    lead = person(name: "sam")
    member = person(name: "kim")
    agent = agent(name: "ada", model: "a/model")
    space = space(lead, :open, [member, agent])

    %{
      lead: lead,
      sam: scope(lead),
      member: member,
      kim: scope(member),
      agent: agent,
      ada: scope(agent),
      space: space
    }
  end

  defp get(c, issue) do
    {:ok, found} = Issues.get(c.sam, c.space.id, issue.number)
    found
  end

  defp create(c, attrs) do
    attrs = Map.merge(%{title: "Work", kind: "feature"}, Map.new(attrs))
    {:ok, issue} = Issues.create(c.sam, c.space.id, attrs)
    issue
  end

  # Finished without a check, by whoever asks.
  defp no_review(c) do
    {:ok, %{version: version}} = Workflows.get(c.sam, c.space.id)
    {:ok, _} = Workflows.save(c.sam, c.space.id, version, Workflow.ready_made("No review"))
  end

  defp finish(c, issue) do
    {:ok, issue} = Issues.claim(c.kim, issue.id)
    {:ok, issue} = Issues.result(c.kim, issue.id, issue.turn, :passed)
    assert issue.finished_at
    issue
  end

  defp kinds(c) do
    {:ok, events} = Events.recent(c.sam, c.space.id)
    Enum.map(events, & &1.kind)
  end

  describe "changing an issue" do
    test "all of it can change, and the history says what", c do
      {:ok, epic} = Epics.create(c.sam, c.space.id, %{name: "Payments"})
      issue = create(c, checklist: ["One", "Two"])
      {:ok, _} = Issues.tick(c.kim, issue.id, "One", true)

      assert {:ok, %{edits: 1} = new} =
               Issues.edit(c.kim, issue.id, 0, %{
                 title: " Better ",
                 text: "More",
                 priority: "urgent",
                 epic: epic.id,
                 checklist: ["One", "Three"]
               })

      assert %{title: "Better", text: "More", priority: :urgent, epic_id: epic_id} = new
      assert epic_id == epic.id
      # What was done stays done.
      assert [%{"text" => "One", "done" => true}, %{"text" => "Three", "done" => false}] =
               new.checklist

      {:ok, events} = Events.about(c.sam, c.space.id, issue.id)
      changed = for %{kind: "issue.changed", body: b} <- events, into: %{}, do: {b["field"], b}
      assert %{"old" => "Work", "new" => "Better"} = changed["title"]
      assert %{"old" => "normal", "new" => "urgent"} = changed["priority"]
      assert %{"old" => nil, "new" => "Payments"} = changed["epic"]
      assert %{"old" => "One\nTwo", "new" => "One\nThree"} = changed["checklist"]

      assert {:ok, %{edits: 1}} = Issues.edit(c.kim, issue.id, 1, %{title: "Better"})
      assert {:ok, %{epic_id: nil}} = Issues.edit(c.kim, issue.id, 1, %{epic: ""})
    end

    test "nobody undoes what someone else changed in the meantime", c do
      issue = create(c, [])
      {:ok, _} = Issues.edit(c.sam, issue.id, 0, %{title: "Mine"})
      assert {:error, :changed} = Issues.edit(c.kim, issue.id, 0, %{title: "Theirs"})
      assert %{issue: %{title: "Mine"}} = get(c, issue)
    end

    test "what can't be right is refused", c do
      issue = create(c, [])
      other = space(person())

      {:ok, epic} =
        Epics.create(scope(Repo.get!(Agentboard.Members.Member, other.lead_id)), other.id, %{
          name: "Far away"
        })

      for attrs <- [
            %{title: ""},
            %{priority: "now"},
            %{epic: epic.id},
            %{epic: "nonsense"},
            %{checklist: [""]},
            %{checklist: List.duplicate("a", 21)},
            %{text: "a\0b"}
          ],
          do: assert({:error, %Ecto.Changeset{}} = Issues.edit(c.kim, issue.id, 0, attrs))

      assert {:error, :not_found} = Issues.tick(c.kim, issue.id, "Nothing", true)
      no_review(c)
      finish(c, issue)
      assert {:error, :finished} = Issues.edit(c.kim, issue.id, 0, %{title: "Late"})
    end
  end

  describe "waiting for other issues" do
    test "an agent leaves it alone, and a person can still take it", c do
      [first, second] = [create(c, []), create(c, [])]
      assert {:ok, _} = Issues.wait_for(c.kim, second.id, first.id, true)
      assert %{waits?: true, first: [%{id: id}]} = get(c, second)
      assert id == first.id
      assert %{waits?: false, later: [_]} = get(c, first)
      assert {:ok, %{waits: waits}} = Issues.board(c.sam, c.space.id)
      assert waits == %{second.id => [first.ref]}

      assert {:error, :waits} = Issues.claim(c.ada, second.id)
      assert {:ok, _} = Issues.claim(c.kim, second.id)
    end

    test "two never wait for each other, also not over others", c do
      [a, b, d] = for _ <- 1..3, do: create(c, [])
      part = create(c, parent: a.id)
      {:ok, _} = Issues.wait_for(c.sam, b.id, a.id, true)
      {:ok, _} = Issues.wait_for(c.sam, d.id, b.id, true)

      assert {:error, :circle} = Issues.wait_for(c.sam, a.id, d.id, true)
      assert {:error, :circle} = Issues.wait_for(c.sam, a.id, a.id, true)
      # The whole waits for its part already, so the part can't come after it, or after what does.
      assert {:error, :circle} = Issues.wait_for(c.sam, part.id, a.id, true)
      assert {:error, :circle} = Issues.wait_for(c.sam, part.id, d.id, true)
      assert {:ok, _} = Issues.wait_for(c.sam, d.id, b.id, false)
      assert {:ok, _} = Issues.wait_for(c.sam, a.id, d.id, true)
    end

    test "not for one in another space, or one that is finished", c do
      no_review(c)
      issue = create(c, [])
      far = issue(space(person()))
      assert {:error, :not_found} = Issues.wait_for(c.sam, issue.id, far.id, true)
      done = finish(c, create(c, []))
      assert {:error, :finished} = Issues.wait_for(c.sam, issue.id, done.id, true)
    end

    test "whoever it was given to gets it once it's free", c do
      no_review(c)
      [first, second] = [create(c, []), create(c, [])]
      {:ok, _} = Issues.wait_for(c.sam, second.id, first.id, true)
      {:ok, given} = Issues.give(c.sam, second.id, c.agent.id)
      assert given.for_id == c.agent.id
      assert %{stage: %{type: :wait}} = get(c, second)

      finish(c, first)
      assert %{stage: %{type: :work}, issue: %{claim: claim, for_id: nil}} = get(c, second)
      assert claim.member_id == c.agent.id
      assert ["stage.entered", "issue.given" | _] = kinds(c)
    end

    test "also after the last thing it waited for was taken away", c do
      [first, second] = [create(c, []), create(c, [])]
      {:ok, _} = Issues.wait_for(c.sam, second.id, first.id, true)
      {:ok, _} = Issues.give(c.sam, second.id, c.member.id)
      {:ok, _} = Issues.wait_for(c.sam, second.id, first.id, false)
      assert %{issue: %{claim: %{member_id: id}}} = get(c, second)
      assert id == c.member.id
      assert [%{kind: "free"}] = Issues.notices(c.kim)
    end

    test "someone who left doesn't get it", c do
      no_review(c)
      [first, second] = [create(c, []), create(c, [])]
      {:ok, _} = Issues.wait_for(c.sam, second.id, first.id, true)
      {:ok, _} = Issues.give(c.sam, second.id, c.agent.id)
      {:ok, _} = Spaces.remove(c.sam, c.space.id, c.agent.id)
      assert %{issue: %{for_id: nil}} = get(c, second)
      finish(c, first)
      assert %{stage: %{type: :wait}} = get(c, second)
    end
  end

  describe "parts" do
    test "the whole is done with the last of them", c do
      no_review(c)
      whole = create(c, [])
      parts = [create(c, parent: whole.id), create(c, parent: whole.id)]
      assert %{waits?: true, parts: [_, _]} = get(c, whole)
      assert {:ok, %{parts: counts}} = Issues.board(c.sam, c.space.id)
      assert counts == %{whole.id => {0, 2}}

      finish(c, hd(parts))
      refute get(c, whole).issue.finished_at
      finish(c, List.last(parts))
      assert get(c, whole).issue.finished_at
      assert "issue.parts_done" in kinds(c)
    end

    test "not while something on its checklist is open", c do
      no_review(c)
      whole = create(c, checklist: ["Try all of it"])
      finish(c, create(c, parent: whole.id))
      assert %{waits?: false, issue: %{finished_at: nil}} = get(c, whole)
      {:ok, _} = Issues.tick(c.kim, whole.id, "Try all of it", true)
      assert get(c, whole).issue.finished_at
    end

    test "also up over several levels", c do
      no_review(c)
      top = create(c, [])
      middle = create(c, parent: top.id)
      finish(c, create(c, parent: middle.id))
      assert get(c, middle).issue.finished_at
      assert get(c, top).issue.finished_at
    end

    test "parts of security work are that too, and get the same checks", c do
      whole = create(c, kind: "security")
      assert %{kind: :security} = create(c, parent: whole.id, kind: "chore")
      assert %{kind: :data} = create(c, parent: whole.id, kind: "data")
    end

    test "work that became security later isn't done by parts that nobody looked at", c do
      no_review(c)
      whole = create(c, [])
      part = create(c, parent: whole.id)
      {:ok, _} = Issues.change_kind(c.sam, whole.id, "security")
      finish(c, part)
      refute get(c, whole).issue.finished_at
    end

    test "work that was handed in for the whole still has to be checked", c do
      whole = create(c, [])
      {:ok, issue} = Issues.claim(c.kim, whole.id)
      {:ok, issue} = Issues.result(c.kim, whole.id, issue.turn, :passed)
      {:ok, _} = Issues.result(c.sam, whole.id, issue.turn, {:failed, ["No"]})
      {:ok, _} = Issues.release(c.kim, whole.id)

      part = create(c, parent: whole.id)
      {:ok, issue} = Issues.claim(c.kim, part.id)
      {:ok, issue} = Issues.result(c.kim, part.id, issue.turn, :passed)
      {:ok, _} = Issues.result(c.sam, part.id, issue.turn, :passed)
      assert get(c, part).issue.finished_at
      assert %{waits?: false, issue: %{finished_at: nil}} = get(c, whole)
    end

    test "they have the epic of the whole, also when that changes", c do
      {:ok, a} = Epics.create(c.sam, c.space.id, %{name: "A"})
      {:ok, b} = Epics.create(c.sam, c.space.id, %{name: "B"})
      whole = create(c, epic: a.id)
      part = create(c, parent: whole.id)
      assert part.epic_id == a.id
      {:ok, _} = Issues.edit(c.sam, whole.id, 0, %{epic: b.id})
      assert get(c, part).issue.epic_id == b.id
    end
  end

  describe "what nobody will do" do
    test "is finished with its reason, and others don't wait for it", c do
      [first, second] = [create(c, []), create(c, [])]
      {:ok, _} = Issues.wait_for(c.sam, second.id, first.id, true)
      assert {:error, :no_reason} = Issues.drop(c.kim, first.id, " ")
      assert {:error, :forbidden} = Issues.drop(c.ada, first.id, "No")
      assert {:ok, %{dropped: "Not needed"}} = Issues.drop(c.kim, first.id, "Not needed")
      assert get(c, first).issue.finished_at
      refute get(c, second).waits?
      assert {:error, :finished} = Issues.drop(c.kim, first.id, "Again")
    end

    test "takes its parts with it, and only one part doesn't finish the whole", c do
      whole = create(c, [])
      [a, b] = [create(c, parent: whole.id), create(c, parent: whole.id)]
      {:ok, _} = Issues.drop(c.kim, a.id, "No")
      {:ok, _} = Issues.drop(c.kim, b.id, "No")
      # Nothing was done, so the whole isn't either.
      refute get(c, whole).issue.finished_at

      open = create(c, parent: whole.id)
      {:ok, _} = Issues.drop(c.kim, whole.id, "Not at all")
      assert %{dropped: "Not at all"} = get(c, whole).issue
      assert %{dropped: "Not at all"} = get(c, open).issue
      refute "issue.parts_done" in kinds(c)
    end

    test "taking it from someone else needs the permission for that", c do
      issue = create(c, [])
      {:ok, _} = Issues.claim(c.sam, issue.id)
      assert {:error, :forbidden} = Issues.drop(c.kim, issue.id, "No")

      other = create(c, [])
      {:ok, _} = Issues.claim(c.kim, other.id)
      assert {:ok, _} = Issues.drop(c.sam, other.id, "No")
      assert [%{kind: "dropped", body: %{"by" => "sam"}}] = Issues.notices(c.kim)
    end
  end

  describe "epics" do
    test "count what is done, without what was split or dropped", c do
      no_review(c)
      {:ok, epic} = Epics.create(c.kim, c.space.id, %{name: "Payments", goal: "People can pay"})
      assert epic.lead_id == c.member.id
      whole = create(c, epic: epic.id)
      finish(c, create(c, parent: whole.id))
      whole = create(c, epic: epic.id)
      [a, _] = [create(c, parent: whole.id), create(c, parent: whole.id)]
      {:ok, _} = Issues.drop(c.sam, a.id, "No")
      assert {:ok, [%{done: 1, all: 2, lead: %{name: "kim"}}]} = Epics.list(c.sam, c.space.id)
    end

    test "can change, be finished and go on", c do
      {:ok, epic} = Epics.create(c.kim, c.space.id, %{name: "Payments"})
      assert {:ok, %{name: "Pay"}} = Epics.change(c.sam, epic.id, %{name: "Pay"})
      assert {:ok, %{lead_id: id}} = Epics.change(c.sam, epic.id, %{"lead" => c.lead.id})
      assert id == c.lead.id
      assert {:error, :not_found} = Epics.change(c.sam, epic.id, %{"lead" => c.agent.id})
      assert {:error, %Ecto.Changeset{}} = Epics.change(c.sam, epic.id, %{name: ""})
      assert {:ok, %{finished_at: %DateTime{}}} = Epics.finish(c.sam, epic.id)
      assert {:ok, %{finished_at: nil}} = Epics.reopen(c.sam, epic.id)
      assert ["epic.reopened", "epic.finished", "epic.changed" | _] = kinds(c)
    end
  end

  test "the board shows the most urgent first", c do
    create(c, title: "low", priority: "low")
    create(c, title: "normal")
    create(c, title: "urgent", priority: "urgent")
    {:ok, %{issues: issues}} = Issues.board(c.sam, c.space.id)
    assert ~w(urgent normal low) = Enum.map(issues, & &1.title)
    assert [:urgent, :high, :normal, :low] = Issue.priorities()
  end
end
