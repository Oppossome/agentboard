defmodule Agentboard.IssuesTest do
  use Agentboard.DataCase
  use Oban.Testing, repo: Agentboard.Repo
  import Agentboard.Fixtures
  alias Agentboard.{Chats, Events, Issues, Members, Spaces, Workflow, Workflows}
  alias Agentboard.Issues.{Claim, Expiry, WaitAlarm}

  setup do
    [sam, dana, omar] = for name <- ~w(sam dana omar), do: person(name: name)
    %{sam: sam, dana: dana, omar: omar, space: space(sam, :open, [dana, omar])}
  end

  defp now(space, issue) do
    {:ok, found} = Issues.get(scope(member(%{id: space.lead_id})), space.id, issue.number)
    found
  end

  defp member(%{id: id}), do: Repo.get!(Agentboard.Members.Member, id)

  defp pass(member, issue), do: Issues.result(scope(member), issue.id, issue.turn, :passed)
  defp fail(member, i, list), do: Issues.result(scope(member), i.id, i.turn, {:failed, list})

  defp kinds(space, issue) do
    {:ok, events} = Events.about(scope(member(%{id: space.lead_id})), space.id, issue.id)
    events |> Enum.map(& &1.kind) |> Enum.reverse()
  end

  defp use_workflow(lead, space, name) do
    {:ok, %{version: version}} = Workflows.get(scope(lead), space.id)
    {:ok, workflow} = Workflows.use_ready_made(scope(lead), space.id, version, name)
    workflow
  end

  describe "an issue" do
    test "gets the next number, and the name of its space", %{dana: dana, sam: sam} do
      space = space(sam)
      attrs = %{title: " Fix it ", kind: "chore"}
      assert {:ok, %{ref: "ASPA-1", title: "Fix it"}} = Issues.create(scope(sam), space.id, attrs)
      assert {:ok, %{ref: "ASPA-2"}} = Issues.create(scope(sam), space.id, attrs)
      assert {:error, :forbidden} = Issues.create(scope(dana), space.id, attrs)
    end

    test "needs a title and a kind that is known", %{space: space, sam: sam} do
      for attrs <- [
            %{title: " ", kind: "chore"},
            %{title: "X", kind: "other"},
            %{title: <<0>>, kind: "chore"},
            %{}
          ],
          do: assert({:error, %Ecto.Changeset{}} = Issues.create(scope(sam), space.id, attrs))
    end

    test "can be given to a person, who is told", %{space: space, sam: sam, dana: dana} do
      attrs = %{title: "Yours", kind: "feature", member: dana.id}
      assert {:ok, issue} = Issues.create(scope(sam), space.id, attrs)
      assert %{issue: %{stage: "build", claim: %{member: %{name: "dana"}}}} = now(space, issue)
      assert [%{kind: "given", body: %{"by" => "sam"}} = notice] = Issues.notices(scope(dana))

      # Nobody else can close it.
      assert {:error, :not_found} = Issues.close_notice(scope(sam), notice.id)
      assert :ok = Issues.close_notice(scope(dana), notice.id)
      assert [] = Issues.notices(scope(dana))

      outsider = person()

      for member <- [outsider.id, agent().id, "nonsense"],
          do: assert({:error, _} = Issues.create(scope(sam), space.id, %{attrs | member: member}))
    end

    test "keeps its history", %{space: space, dana: dana} do
      issue = taken(space, dana)
      {:ok, _} = Issues.write(scope(dana), issue.id, "Half done")

      assert ["issue.created", "stage.entered", "issue.claimed", "stage.entered", "issue.message"] =
               kinds(space, issue)

      {:ok, [newest | _]} = Events.about(scope(dana), space.id, issue.id)
      assert %{body: %{"text" => "Half done", "ref" => "ASP-1"}, actor: %{name: "dana"}} = newest
      assert {:ok, [_]} = Events.about(scope(dana), space.id, issue.id, after: newest.number - 1)

      assert {:ok, [_, _, _, _]} =
               Events.about(scope(dana), space.id, issue.id, before: newest.number)

      assert {:error, :invalid} = Issues.write(scope(dana), issue.id, " ")

      # Not through another space.
      other = space(dana)
      assert {:ok, []} = Events.about(scope(dana), other.id, issue.id)
    end
  end

  describe "a stage" do
    test "only changes through a result", %{space: space, sam: sam, dana: dana, omar: omar} do
      issue = issue(space)
      # It's Ready, so nobody can say it passed.
      assert {:error, :forbidden} = pass(dana, issue)

      {:ok, issue} = Issues.claim(scope(dana), issue.id)
      assert issue.stage == "build"
      assert {:error, :forbidden} = pass(omar, issue)
      # Work can't fail. Who can't do it gives it back.
      assert {:error, :invalid} = fail(dana, issue, ["Too hard"])

      {:ok, issue} = pass(dana, issue)
      assert %{stage: "review", version: 1, waiting: :review} = issue
      assert issue.reviewer_id == sam.id

      for other <- [dana, omar], do: assert({:error, :forbidden} = pass(other, issue))
      {:ok, done} = pass(sam, issue)
      assert %{stage: "done", finished_at: %DateTime{}} = done
      assert {:error, :finished} = Issues.claim(scope(dana), issue.id)
      assert {:error, :forbidden} = pass(sam, done)
    end

    test "isn't failed without a list of problems", %{space: space, sam: sam, dana: dana} do
      {:ok, issue} = pass(dana, taken(space, dana))
      assert {:error, :no_problems} = fail(sam, issue, [])

      for list <- [[" "], ["One", ""], "One", [1]],
          do: assert({:error, :invalid} = fail(sam, issue, list))

      assert {:error, :invalid} = Issues.result(scope(sam), issue.id, issue.turn, :failed)
      assert %{issue: %{stage: "review", results: []}} = now(space, issue)

      {:ok, issue} = fail(sam, issue, ["No tests", " Typo "])
      assert issue.stage == "build"
      assert %{issue: found} = now(space, issue)
      assert %{claim: %{member: %{name: "dana"}, until: %DateTime{}}} = found
      assert [%{passed: false, problems: ["No tests", "Typo"], version: 1}] = found.results
      {:ok, board} = Issues.board(scope(sam), space.id)
      assert issue.id in board.sent_back

      # And the database refuses it too.
      assert_raise Ecto.ConstraintError, ~r/a_failure_says_why/, fn ->
        Repo.insert!(
          struct(hd(found.results), id: nil, problems: [])
          |> Ecto.put_meta(state: :built)
        )
      end
    end

    test "isn't approved by someone who saw an earlier version", c do
      {:ok, first} = pass(c.dana, taken(c.space, c.dana))
      {:ok, issue} = fail(c.sam, first, ["Typo"])
      assert {:error, :moved} = pass(c.sam, first)
      {:ok, second} = pass(c.dana, issue)
      assert {:error, :moved} = pass(c.sam, first)
      assert second.version == 2
      assert {:ok, %{stage: "done"}} = pass(c.sam, second)
    end
  end

  describe "a review" do
    test "is never by someone who had the issue", %{
      space: space,
      sam: sam,
      dana: dana,
      omar: omar
    } do
      # The lead had it, then dana.
      issue = taken(space, sam)
      {:ok, _} = Issues.release(scope(sam), issue.id)
      {:ok, issue} = Issues.claim(scope(dana), issue.id)
      {:ok, issue} = pass(dana, issue)
      assert issue.reviewer_id == omar.id

      for had <- [sam, dana],
          do: assert({:error, :own_work} = Issues.ask_someone(scope(omar), issue.id, had.id))

      assert [%{id: id}] = Issues.waiting(scope(omar))
      assert id == issue.id
      assert [] = Issues.waiting(scope(sam))
    end

    test "waits if nobody else can do it, until someone comes", %{sam: sam, dana: dana} do
      space = space(sam)
      {:ok, issue} = pass(sam, taken(space, sam))
      assert %{waiting: :review, reviewer_id: nil} = issue
      assert {:error, :forbidden} = pass(sam, issue)
      assert {:error, :own_work} = Issues.ask_someone(scope(sam), issue.id, sam.id)
      # Who may skip it finds it in their inbox.
      assert [%{id: id}] = Issues.waiting(scope(sam))
      assert id == issue.id

      {:ok, _} = Spaces.bring_in(scope(sam), space.id, agent().id)
      assert %{issue: %{reviewer_id: nil}} = now(space, issue)
      {:ok, _} = Spaces.join(scope(dana), space.id)
      assert %{issue: %{reviewer_id: reviewer}} = now(space, issue)
      assert reviewer == dana.id
      assert [] = Issues.waiting(scope(sam))
      assert {:ok, %{stage: "done"}} = pass(dana, issue)
    end

    test "can be skipped with a reason, which isn't an approval", %{sam: sam, dana: dana} do
      space = space(sam, :open, [dana])
      {:ok, issue} = pass(dana, taken(space, dana))
      skip = &Issues.skip_review(scope(&1), issue.id, &2, &3)

      assert {:error, :forbidden} = skip.(dana, issue.turn, "Tiny")
      assert {:error, :moved} = skip.(sam, issue.turn - 1, "Tiny")
      for none <- ["", " ", nil], do: assert({:error, :no_reason} = skip.(sam, issue.turn, none))
      {:ok, done} = skip.(sam, issue.turn, " Tiny ")
      assert done.stage == "done"
      assert {:error, :forbidden} = skip.(sam, done.turn, "Again")

      assert %{issue: %{results: [result]}} = now(space, issue)
      assert %{passed: false, skipped: true, reason: "Tiny", version: 1} = result
      assert result.member.id == sam.id
      {:ok, events} = Events.about(scope(sam), space.id, issue.id)
      refute Enum.any?(events, &(&1.kind == "issue.passed"))

      assert %{body: %{"reason" => "Tiny", "required" => false}} =
               Enum.find(events, &(&1.kind == "issue.review_skipped"))

      {:ok, board} = Issues.board(scope(dana), space.id)
      assert board.skipped == MapSet.new([issue.id])
      assert board.sent_back == MapSet.new()

      # The database doesn't take one without a reason, or as a pass.
      for wrong <- [[reason: nil], [passed: true]] do
        assert_raise Ecto.ConstraintError, ~r/a_skip_says_why/, fn ->
          Repo.transact(
            fn ->
              Repo.insert!(struct(result, [id: nil] ++ wrong) |> Ecto.put_meta(state: :built))
            end,
            mode: :savepoint
          )
        end
      end
    end

    test "can't be skipped where the space forbids it", %{sam: sam} do
      space = space(sam)
      {:ok, issue} = pass(sam, taken(space, sam))
      {:ok, _} = Spaces.change_settings(scope(sam), space.id, %{"skip_review" => "false"})
      assert {:error, :forbidden} = Issues.skip_review(scope(sam), issue.id, issue.turn, "Tiny")
      assert %{skipping: :no} = now(space, issue)
      {:ok, _} = Spaces.change_settings(scope(sam), space.id, %{"skip_review" => "true"})
      assert {:ok, _} = Issues.skip_review(scope(sam), issue.id, issue.turn, "Tiny")
    end

    test "that the owner requires is only skipped with the owner's permission", %{sam: sam} do
      space = space(sam)
      owner = owner()
      {:ok, _} = Workflows.require_person(scope(owner), "security", true)
      skip = &Issues.skip_review(scope(sam), &1.id, &1.turn, "Nobody is here")

      # The first check has another by a person after it, so that one can go.
      {:ok, issue} = pass(sam, taken(space, sam, "security"))
      assert issue.stage == "review"
      assert {:ok, %{stage: "final", waiting: :review} = issue} = skip.(issue)
      assert {:error, :required} = skip.(issue)
      assert %{skipping: :required} = now(space, issue)

      assert {:error, :forbidden} =
               Members.allow(scope(sam), sam.id, "skip_required_review", true)

      {:ok, _} = Members.allow(scope(owner), sam.id, "skip_required_review", true)
      assert {:ok, %{stage: "done"}} = skip.(issue)
      {:ok, events} = Events.about(scope(sam), space.id, issue.id)

      assert [true, false] =
               for(%{kind: "issue.review_skipped", body: b} <- events, do: b["required"])

      # It can be taken away again, and is no use to someone who can't skip at all.
      {:ok, issue} = pass(sam, taken(space, sam, "security"))
      {:ok, issue} = skip.(issue)
      {:ok, _} = Members.allow(scope(owner), sam.id, "skip_required_review", false)
      assert {:error, :required} = skip.(issue)
      omar = person()
      {:ok, _} = Members.allow(scope(owner), omar.id, "skip_required_review", true)
      {:ok, _} = Spaces.join(scope(omar), space.id)
      assert {:error, :forbidden} = Issues.skip_review(scope(omar), issue.id, issue.turn, "Mine")
    end

    test "before more work can be skipped, and what comes after is still checked", c do
      %{sam: sam} = c
      space = space(sam)
      {:ok, _} = Workflows.require_person(scope(owner()), "data", true)
      use_workflow(sam, space, "Design first")
      skip = &Issues.skip_review(scope(sam), &1.id, &1.turn, "Nobody is here")
      {:ok, issue} = pass(sam, taken(space, sam, "data"))
      assert issue.stage == "agree"
      {:ok, issue} = skip.(issue)
      assert %{stage: "build", waiting: nil} = issue
      {:ok, %{sent_back: none}} = Issues.board(scope(sam), space.id)
      assert none == MapSet.new()
      {:ok, issue} = pass(sam, issue)
      {:ok, issue} = skip.(issue)
      assert {:error, :required} = skip.(issue)
    end

    test "can be taken over", %{space: space, sam: sam, dana: dana, omar: omar} do
      {:ok, issue} = pass(dana, taken(space, dana))
      {:ok, _} = Issues.ask_someone(scope(omar), issue.id, omar.id)
      assert {:error, :forbidden} = pass(sam, issue)
      assert {:ok, %{stage: "done"}} = pass(omar, issue)
      assert {:error, :moved} = Issues.ask_someone(scope(omar), issue.id, sam.id)
    end

    test "that fails too often is decided by a person", %{space: space, sam: sam, dana: dana} do
      issue =
        for n <- 1..3, reduce: taken(space, dana) do
          issue ->
            {:ok, issue} = pass(dana, issue)
            assert issue.version == n
            {:ok, issue} = fail(sam, issue, ["Still wrong"])
            issue
        end

      assert %{stage: "review", waiting: :stuck} = issue
      assert {:error, :forbidden} = pass(sam, issue)
      assert {:error, :forbidden} = Issues.decide(scope(dana), issue.id, issue.turn, :once_more)
      assert {:error, :moved} = Issues.decide(scope(sam), issue.id, issue.turn - 1, :once_more)

      {:ok, issue} = Issues.decide(scope(sam), issue.id, issue.turn, :once_more)
      assert %{stage: "build", waiting: nil} = issue
      {:ok, issue} = pass(dana, issue)
      {:ok, issue} = fail(sam, issue, ["Still wrong"])
      assert issue.waiting == :stuck

      {:ok, issue} = Issues.decide(scope(sam), issue.id, issue.turn, :someone_else)
      assert %{stage: "ready", waiting: nil} = issue
      assert %{issue: %{claim: nil, results: [_, _, _, _]}} = now(space, issue)
    end
  end

  describe "a claim" do
    test "belongs to one member, and others are told who", %{space: space, dana: dana, omar: omar} do
      issue = taken(space, dana)
      assert {:error, {:taken, "dana"}} = Issues.claim(scope(omar), issue.id)
      assert {:ok, _} = Issues.claim(scope(dana), issue.id)
      assert 1 = Repo.aggregate(Claim, :count)
    end

    test "that runs out makes the issue Ready, with its notes", c do
      %{space: space, sam: sam, dana: dana, omar: omar} = c
      {:ok, issue} = pass(dana, taken(space, dana))
      {:ok, _} = fail(sam, issue, ["No tests"])
      {:ok, _} = Issues.write(scope(dana), issue.id, "The parser is done")
      %{issue: %{claim: claim}} = now(space, issue)
      assert_enqueued(worker: Expiry, args: %{claim: claim.id}, scheduled_at: claim.until)

      # Not a moment before.
      assert :ok = perform_job(Expiry, %{claim: claim.id})
      assert %{issue: %{stage: "build"}} = now(space, issue)

      ran_out(claim)
      assert :ok = perform_job(Expiry, %{claim: claim.id})
      assert %{issue: found} = now(space, issue)
      assert %{stage: "ready", claim: nil, results: [%{problems: ["No tests"]}]} = found

      assert ["issue.message", "claim.expired", "stage.entered"] =
               Enum.take(kinds(space, issue), -3)

      assert [%{kind: "expired"}] = Issues.notices(scope(dana))

      # Once, and the next one to take it isn't affected.
      {:ok, _} = Issues.claim(scope(omar), issue.id)
      assert :ok = perform_job(Expiry, %{claim: claim.id})
      assert %{issue: %{claim: %{member: %{name: "omar"}}}} = now(space, issue)
    end

    test "can be renewed, and doesn't run out during a review", c do
      issue = taken(c.space, c.dana)
      %{issue: %{claim: claim}} = now(c.space, issue)
      ran_out(claim)
      assert {:error, :forbidden} = Issues.renew(scope(c.omar), issue.id)
      {:ok, _} = Issues.renew(scope(c.dana), issue.id)
      assert :ok = perform_job(Expiry, %{claim: claim.id})
      assert %{issue: %{stage: "build"} = issue} = now(c.space, issue)

      {:ok, _} = pass(c.dana, issue)
      assert :ok = perform_job(Expiry, %{claim: claim.id})
      assert %{issue: %{stage: "review", claim: %{until: nil}}} = now(c.space, issue)
    end

    test "is given back by its holder or the lead", %{
      space: space,
      sam: sam,
      dana: dana,
      omar: omar
    } do
      issue = taken(space, dana)
      assert {:error, :forbidden} = Issues.release(scope(omar), issue.id)
      {:ok, %{stage: "ready"}} = Issues.release(scope(sam), issue.id)
      assert [%{kind: "released"}] = Issues.notices(scope(dana))
      assert {:error, :forbidden} = Issues.release(scope(dana), issue.id)
    end

    defp ran_out(claim) do
      past = DateTime.add(DateTime.utc_now(), -1, :second)
      Repo.update_all(from(c in Claim, where: c.id == ^claim.id), set: [until: past])
    end
  end

  describe "security and data work" do
    test "goes to a person in the usual workflow", %{space: space, sam: sam, dana: dana} do
      {:ok, issue} = pass(dana, taken(space, dana, "security"))
      {:ok, issue} = pass(sam, issue)
      assert %{stage: "final", waiting: :review} = issue
      {:ok, %{stage: "done"}} = pass(sam, issue)
    end

    test "reaches a person if the owner requires it, however it's labelled", c do
      %{space: space, sam: sam, dana: dana} = c
      use_workflow(sam, space, "No review")
      # Without that, this space finishes it unseen.
      assert {:ok, %{stage: "done"}} = pass(dana, taken(space, dana, "security"))

      # Already being worked on when the owner decides.
      before = taken(space, dana, "data")
      owner = owner()
      assert {:error, :forbidden} = Workflows.require_person(scope(sam), "data", true)
      assert {:error, :not_found} = Workflows.require_person(scope(owner), "chore", true)

      for kind <- ~w(data security),
          do: {:ok, _} = Workflows.require_person(scope(owner), kind, true)

      assert Workflows.required() == ["security", "data"]

      relabelled = taken(space, dana, "chore")
      {:ok, _} = Issues.change_kind(scope(dana), relabelled.id, "security")

      for issue <- [before, relabelled, taken(space, dana, "security")] do
        assert {:ok, %{waiting: :review} = issue} = pass(dana, issue)
        assert {:ok, %{stage: "done"}} = pass(sam, issue)
      end

      assert {:ok, %{stage: "done"}} = pass(dana, taken(space, dana, "chore"))
    end

    test "reaches a person also when it's labelled after that check", c do
      %{space: space, sam: sam, dana: dana} = c
      owner = owner()
      {:ok, _} = Workflows.require_person(scope(owner), "security", true)
      {:ok, %{workflow: flow, version: version}} = Workflows.get(scope(sam), space.id)

      # A person checks security work first, and everything else goes past that.
      {:ok, flow, first} = Workflow.add_stage(flow, "build", :person, "First look", "")

      auto = %Workflow.Automation{
        on: :pass,
        at: "build",
        kind: "security",
        action: :send,
        to: first
      }

      flow = Workflow.change_stage(flow, "build", %{pass: "review"})
      {:ok, flow} = Workflow.add_automation(flow, auto)
      {:ok, flow} = Workflow.remove_stage(flow, "final")
      {:ok, _} = Workflows.save(scope(sam), space.id, version, flow)

      {:ok, issue} = pass(dana, taken(space, dana, "chore"))
      assert issue.stage == "review"
      {:ok, _} = Issues.change_kind(scope(dana), issue.id, "security")
      # An agent would do this review from the next milestones on, so that isn't enough.
      review_by_agent(sam, issue, fn issue ->
        assert %{stage: ^first, waiting: :review, version: 1} = issue
        assert {:ok, %{stage: "review"} = issue} = pass(sam, issue)
        review_by_agent(sam, issue, fn issue -> assert issue.stage == "done" end)
      end)

      # Only who saw this version counts, not who saw the one before.
      {:ok, issue} = pass(dana, taken(space, dana, "security"))
      {:ok, issue} = pass(sam, issue)
      {:ok, issue} = Issues.result(scope(sam), issue.id, issue.turn, {:failed, ["No"]})
      {:ok, _} = Issues.change_kind(scope(dana), issue.id, "chore")
      {:ok, issue} = pass(dana, issue)
      {:ok, _} = Issues.change_kind(scope(dana), issue.id, "security")

      review_by_agent(sam, issue, fn issue ->
        assert %{stage: ^first, waiting: :review, version: 2} = issue
      end)
    end

    # As if sam were an agent while they answer.
    defp review_by_agent(sam, issue, then) do
      c =
        Agentboard.Issues.Moves.context(Repo.get!(Spaces.Space, issue.space_id), sam)

      robot = agent()

      found =
        Repo.one!(from [issue: i] in Agentboard.Issues.Moves.query(), where: i.id == ^issue.id)

      {issue, _} = Agentboard.Issues.Moves.checked(%{c | actor: robot}, found, [])
      then.(issue)
    end

    test "only loses its label through a person", %{space: space, sam: sam, dana: dana} do
      agent = agent()
      {:ok, _} = Spaces.bring_in(scope(sam), space.id, agent.id)
      issue = issue(space)
      {:ok, _} = Issues.change_kind(scope(agent), issue.id, "security")

      for kind <- ~w(feature data),
          do: assert({:error, :forbidden} = Issues.change_kind(scope(agent), issue.id, kind))

      assert {:ok, %{kind: :feature}} = Issues.change_kind(scope(dana), issue.id, "feature")
      assert {:error, :invalid} = Issues.change_kind(scope(dana), issue.id, "touch")
    end
  end

  describe "the owner's requirement" do
    test "holds in every space, also new ones and hidden ones", %{sam: sam, space: space} do
      owner = owner()
      hidden = space(sam, :private)
      use_workflow(sam, hidden, "No review")
      {:ok, _} = Workflows.require_person(scope(owner), "data", true)

      {:ok, %{workflow: flow, version: version}} = Workflows.get(scope(sam), hidden.id)
      assert Workflow.check(flow, ["data"]) == :ok

      assert {:ok, [%{kind: "workflow.changed", actor: %{name: name}} | _]} =
               Events.recent(scope(sam), hidden.id)

      assert name == owner.name
      # The owner still can't see it.
      assert {:error, :not_found} = Workflows.get(scope(owner), hidden.id)

      bare = Workflow.ready_made("No review")

      assert {:error, {:problems, [{:needs_person, "data"}]}} =
               Workflows.save(scope(sam), hidden.id, version, bare)

      assert Workflow.safe?(use_workflow(sam, space, "No review"), "data")

      {:ok, new} = Spaces.create(scope(sam), %{name: "New", workflow: "No review"})
      {:ok, %{workflow: flow}} = Workflows.get(scope(sam), new.id)
      assert Workflow.safe?(flow, "data")

      {:ok, []} = Workflows.require_person(scope(owner), "data", false)
      {:ok, %{version: version}} = Workflows.get(scope(sam), new.id)
      assert {:ok, _} = Workflows.save(scope(sam), new.id, version, bare)
    end
  end

  describe "a workflow" do
    test "in which an issue could get stuck isn't saved", %{sam: sam, dana: dana, space: space} do
      {:ok, %{workflow: flow, version: 1}} = Workflows.get(scope(dana), space.id)
      broken = Workflow.change_stage(flow, "review", %{pass: "build"})

      assert {:error, {:problems, [{:pass, "Review"}]}} =
               Workflows.save(scope(sam), space.id, 1, broken)

      assert {:error, :forbidden} = Workflows.save(scope(dana), space.id, 1, flow)
      assert {:ok, ^flow} = Workflows.save(scope(sam), space.id, 1, flow)
      assert {:ok, %{workflow: ^flow, version: 1}} = Workflows.get(scope(sam), space.id)

      better = Workflow.change_stage(flow, "review", %{name: "Check"})
      assert {:ok, _} = Workflows.save(scope(sam), space.id, 1, better)
      assert {:error, :changed} = Workflows.save(scope(sam), space.id, 1, better)
      {:ok, [%{body: body} | _]} = Events.recent(scope(sam), space.id)
      assert [%{"field" => "name", "old" => "Review", "new" => "Check"}] = body["changes"]
    end

    test "counts for a stage until it's finished, and then the newest", c do
      {:ok, issue} = pass(c.dana, taken(c.space, c.dana))
      {:ok, %{workflow: flow}} = Workflows.get(scope(c.sam), c.space.id)
      flow = Workflow.change_stage(flow, "review", %{limit: 1, pass: "final"})
      {:ok, _} = Workflows.save(scope(c.sam), c.space.id, 1, flow)
      # It came in when 3 failures were fine.
      {:ok, issue} = fail(c.sam, issue, ["Typo"])
      assert issue.stage == "build"
      {:ok, issue} = pass(c.dana, issue)
      {:ok, issue} = pass(c.sam, issue)
      assert issue.stage == "final"
    end

    test "can lose a stage, if its issues get another one", %{sam: sam, dana: dana, space: space} do
      {:ok, issue} = pass(dana, taken(space, dana))
      {:ok, %{workflow: flow}} = Workflows.get(scope(sam), space.id)
      {:ok, smaller} = Workflow.remove_stage(flow, "review")
      assert {:error, {:has_issues, 1}} = Workflows.save(scope(sam), space.id, 1, smaller)

      for to <- ["done", "review"],
          do:
            assert(
              {:error, {:has_issues, 1}} = Workflows.save(scope(sam), space.id, 1, smaller, to)
            )

      assert {:ok, _} = Workflows.save(scope(sam), space.id, 1, smaller, "final")
      assert %{issue: %{stage: "final", version: 1, waiting: :review}} = now(space, issue)

      assert {:error, :moved} = pass(sam, issue)
      use_workflow(sam, space, "Writing")
      assert %{issue: %{stage: "draft", claim: %{member: %{name: "dana"}}}} = now(space, issue)
      assert {:ok, %{issues: [%{stage: "draft"}]}} = Issues.board(scope(sam), space.id)
    end

    test "tells the lead what waits too long, and nothing else happens", c do
      {:ok, issue} = pass(c.dana, taken(c.space, c.dana))
      assert [job] = all_enqueued(worker: WaitAlarm)
      assert_in_delta DateTime.diff(job.scheduled_at, DateTime.utc_now(), :minute), 240, 1
      assert :ok = perform_job(WaitAlarm, job.args)

      assert [%{kind: "told", body: %{"on" => "wait", "stage" => "Review"}}] =
               Issues.notices(scope(c.sam))

      assert %{issue: %{stage: "review"}} = now(c.space, issue)

      {:ok, _} = pass(c.sam, issue)
      assert :ok = perform_job(WaitAlarm, job.args)
      assert [_] = Issues.notices(scope(c.sam))
    end
  end

  describe "when someone leaves" do
    test "their work is Ready and their reviews go to someone else", c do
      %{space: space, sam: sam, dana: dana, omar: omar} = c
      working = taken(space, dana)
      {:ok, reviewing} = pass(sam, taken(space, sam))
      assert reviewing.reviewer_id == dana.id

      {:ok, _} = Spaces.leave(scope(dana), space.id)
      assert %{issue: %{stage: "ready", claim: nil}} = now(space, working)
      assert %{issue: %{stage: "review", reviewer: %{name: "omar"}}} = now(space, reviewing)
      assert [] = Issues.waiting(scope(dana))
      assert {:error, :forbidden} = Issues.claim(scope(dana), working.id)

      {:ok, _} = Spaces.remove(scope(sam), space.id, omar.id)
      # Nobody else is left, so it waits.
      assert %{issue: %{waiting: :review, reviewer: nil}} = now(space, reviewing)
    end

    test "or their account is closed, the new lead gets the reviews", c do
      %{space: space, sam: sam, dana: dana} = c
      {:ok, reviewing} = pass(dana, taken(space, dana))
      working = taken(space, sam)
      {:ok, _} = Agentboard.Accounts.close(scope(owner()), sam.id)
      space = Repo.get!(Spaces.Space, space.id)
      assert space.lead_id == dana.id
      assert %{issue: %{reviewer: %{name: "omar"}}} = now(space, reviewing)
      assert %{issue: %{stage: "ready"}} = now(space, working)

      # A private space without anyone left is sealed, with nothing going on in it.
      alone = person()
      sealed = space(alone, :private)
      taken(sealed, alone)

      {:ok, _} =
        Agentboard.Accounts.close(
          scope(Repo.get_by!(Agentboard.Members.Member, owner: true)),
          alone.id
        )

      assert ["ready"] =
               Repo.all(from i in Issues.Issue, where: i.space_id == ^sealed.id, select: i.stage)
    end
  end

  describe "a message" do
    test "becomes an issue once", %{space: space, sam: sam, dana: dana} do
      chat = general(space)
      text = "Fix the import\nIt stops at 100"
      {:ok, _} = Chats.post(scope(sam), chat.id, Ecto.UUID.generate(), text)
      {:ok, [%{number: number}], _} = Chats.recent(scope(sam), chat.id)

      assert {:ok, issue} = Issues.create_from_message(scope(dana), chat.id, number)
      assert %{title: "Fix the import", text: ^text, stage: "ready"} = issue
      assert {:ok, %{id: id}} = Issues.create_from_message(scope(sam), chat.id, number)
      assert id == issue.id
      assert {:ok, %{^number => %{ref: "ASP-1"}}} = Issues.from_messages(scope(sam), chat.id)

      for other <- [1, 0, number + 100],
          do:
            assert({:error, :not_found} = Issues.create_from_message(scope(sam), chat.id, other))

      {:ok, second} = Chats.create(scope(sam), space.id, %{name: "Other"})
      assert {:ok, _} = Issues.create_from_message(scope(sam), chat.id, number)
      assert {:ok, %{}} = Issues.from_messages(scope(sam), second.id)
    end
  end

  # Random work in random workflows, through the real functions and the database.
  test "in made-up workflows, every issue gets to the end and strict ones past a person", c do
    %{sam: sam, dana: dana} = c
    owner = owner()

    for kind <- ~w(data security),
        do: {:ok, _} = Workflows.require_person(scope(owner), kind, true)

    for n <- 1..12 do
      :rand.seed(:exsss, {4, 1, n})
      space = space(sam, :open, [dana])
      {:ok, %{workflow: flow, version: version}} = Workflows.get(scope(sam), space.id)
      flow = Enum.reduce(1..Enum.random(1..6), flow, fn i, flow -> changed(flow, i) end)

      case Workflows.save(scope(sam), space.id, version, flow) do
        {:ok, _} -> :ok
        {:error, {:problems, _}} -> :ok
      end

      for kind <- Workflow.kinds() do
        done = finish(taken(space, dana, kind), sam, dana, 0)
        %{issue: found} = now(space, done)

        if kind in Workflow.strict_kinds() do
          last = Enum.filter(found.results, &(&1.version == found.version))
          assert Enum.any?(last, & &1.passed), "#{kind} ended without a person: #{inspect(flow)}"
        end
      end
    end
  end

  defp changed(flow, i) do
    ids = for s <- flow.stages, s.type in [:work, :check], do: s.id
    id = Enum.random(ids)

    result =
      case Enum.random(1..4) do
        1 ->
          with {:ok, f, _} <-
                 Workflow.add_stage(
                   flow,
                   id,
                   Enum.random([:work, :person, :agent]),
                   "New #{i}",
                   ""
                 ),
               do: {:ok, f}

        2 ->
          Workflow.remove_stage(flow, id)

        3 ->
          Workflow.move_stage(flow, id, Enum.random([-1, 1]))

        4 ->
          {:ok, Workflow.change_stage(flow, id, %{pass: Enum.random(ids ++ ["done"])})}
      end

    case result do
      {:ok, new} -> if Workflow.check(new, ["security", "data"]) == :ok, do: new, else: flow
      {:error, _} -> flow
    end
  end

  defp finish(%{stage: "done"} = issue, _sam, _dana, _steps), do: issue

  defp finish(issue, sam, dana, steps) do
    assert steps < 100, "goes on forever"

    {:ok, issue} =
      cond do
        issue.waiting == :stuck -> Issues.decide(scope(sam), issue.id, issue.turn, :once_more)
        issue.waiting == nil -> pass(dana, issue)
        Enum.random(1..4) == 1 -> fail(sam, issue, ["Again"])
        true -> pass(sam, issue)
      end

    finish(issue, sam, dana, steps + 1)
  end
end
