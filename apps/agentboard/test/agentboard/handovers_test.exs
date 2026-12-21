defmodule Agentboard.HandoversTest do
  @moduledoc "Agents that hand parts of their work to others, with some of their money."
  use Agentboard.DataCase
  import Agentboard.Fixtures

  alias Agentboard.{AgentRoles, Desk, Events, Handovers, Issues, Plans, Questions, Runs, Spaces}
  alias Agentboard.Issues.{AnswerTime, Claim, Handover, Question}
  alias Agentboard.Members.AgentRole
  alias Agentboard.Runs.{Run, Share}

  # ada gets the work, and bob and cyd are there to help. Each is the only one of a role, so
  # their money and their limits are apart.
  setup do
    owner = owner(name: "sam")
    ada = agent(name: "ada", model: "a/model")

    [bob, cyd] =
      for name <- ~w(bob cyd) do
        allows = Enum.map(Agentboard.Permissions.agent_role(), &to_string/1)
        job = String.capitalize(name)
        Repo.insert!(%AgentRole{name: job, slug: name, allows: allows})
        agent(name: name, model: "a/model", job: job)
      end

    space = space(owner, :open, [ada, bob, cyd])
    sam = scope(owner)
    {:ok, whole} = Issues.create(sam, space.id, %{title: "Shop", kind: "feature", member: ada.id})
    %{sam: sam, ada: ada, bob: bob, cyd: cyd, space: space, whole: whole}
  end

  # The run that an agent gets next, if it gets one.
  defp run(c, agent) do
    Enum.find_value(1..10, fn _ ->
      case Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true) do
        {%{member_id: id} = run, scope} when id == agent.id -> {run, scope}
        nil -> :none
        _ -> nil
      end
    end)
    |> case do
      :none -> Repo.get_by(Run, member_id: agent.id, state: :running) |> started(agent)
      found -> found
    end
  end

  defp started(nil, _), do: nil
  defp started(run, agent), do: {run, %Agentboard.Scope{member: agent, run_id: run.id}}

  defp work(c, agent, issue) do
    {run, scope} = run(c, agent)
    assert {run.kind, run.issue_id} == {:work, issue.id}
    scope
  end

  defp part(title, member, dollars \\ 1),
    do: %{"title" => title, "member" => member, "dollars" => dollars}

  defp hand_over(c, parts \\ [%{"title" => "Cart", "member" => "bob", "dollars" => 1}]) do
    {:ok, made} = c |> work(c.ada, c.whole) |> Desk.hand_over(parts)
    made
  end

  defp now(c, issue) do
    {:ok, found} = Issues.get(c.sam, c.space.id, issue.number)
    found
  end

  defp holder(c, issue) do
    claim = now(c, issue).issue.claim
    claim && claim.member.name
  end

  defp spend(scope, dollars) do
    {:ok, cost} = Desk.reserve(scope, round(dollars * 1_000_000))
    :ok = Desk.spent(cost, round(dollars * 1_000_000))
  end

  defp today(agent), do: Share.today(AgentRole.get(agent.job)) / 1_000_000

  # Without a commit a person checks it.
  defp finish(c, scope) do
    {:ok, issue} = Desk.hand_in(scope, nil)
    {:ok, done} = Issues.result(c.sam, issue.id, issue.turn, :passed)
    assert done.finished_at
  end

  defp kinds(c, issue) do
    {:ok, events} = Events.about(c.sam, c.space.id, issue.id)
    Enum.map(events, & &1.kind)
  end

  describe "handing over" do
    test "others do the parts at the same time, and then it goes on", c do
      [cart, pay] = hand_over(c, [part("Cart", "bob"), part("Pay", "cyd", 0.5)])
      assert {holder(c, cart), holder(c, pay)} == {"bob", "cyd"}
      assert cart.parent_id == c.whole.id
      assert "issue.handed_over" in kinds(c, c.whole)

      # It keeps the whole, and takes nothing new while it waits. Someone else does.
      other = issue(c.space)
      assert holder(c, c.whole) == "ada"
      assert now(c, c.whole).issue.claim.until == nil
      [bob, cyd] = [work(c, c.bob, cart), work(c, c.cyd, pay)]
      refute run(c, c.ada)
      assert holder(c, other) == "engineer-1"
      role("Engineer", most: 2)

      {:ok, brief} = Desk.brief(bob)
      assert %{from: "ada", issue: %{part_of: %{title: "Shop"}}} = brief
      assert brief.dollars == 1.0

      {:ok, _} = Desk.write(bob, "The cart is in cart.ex")
      finish(c, bob)
      refute run(c, c.ada)
      finish(c, cyd)

      {:ok, brief} = c |> work(c.ada, c.whole) |> Desk.brief()
      assert [cart, %{to: "cyd", finished: true}] = brief.handed_over
      assert %{title: "Cart", to: "bob", last_message: "The cart is in cart.ex"} = cart
      # Nobody loses it while it goes on.
      assert now(c, c.whole).issue.claim.until
      assert [:finished, :finished] = Repo.all(from h in Handover, select: h.outcome)
    end

    test "one part can wait for another", c do
      [cart, pay] =
        hand_over(c, [part("Cart", "bob"), Map.put(part("Pay", "cyd"), "after", [1])])

      assert holder(c, pay) == nil
      assert now(c, pay).issue.for.name == "cyd"
      refute run(c, c.ada)
      refute run(c, c.cyd)
      finish(c, work(c, c.bob, cart))
      assert work(c, c.cyd, pay)
    end

    test "parts of security work are that too", c do
      {:ok, _} = Issues.change_kind(c.sam, c.whole.id, "security")
      assert [%{kind: :security}] = hand_over(c)
    end

    test "only to agents here that can work, and never to itself", c do
      agent(model: "a/model", job: "Designer")
      bring_in(c.space, agent(job: "Planner"))
      role("Reviewer", allows: ["delegate"], model: "a/model")
      {:ok, _} = Spaces.let_in_role(c.sam, c.space.id, "Reviewer")
      scope = work(c, c.ada, c.whole)

      for name <- ["sam", "ada", "engineer-1", "Designer", "Planner", "Reviewer", nil] do
        assert {:error, text} = Desk.hand_over(scope, [part("Cart", name)])
        assert text =~ "helpers" or text =~ "nobody who works here"
      end

      {:ok, %{helpers: helpers}} = Desk.brief(scope)
      assert Enum.map(helpers, & &1.name) == ~w(Engineer Bob Cyd)
    end

    test "not without the permission, or where the space doesn't let them", c do
      scope = work(c, c.ada, c.whole)
      assert {:ok, %{delegate: true}} = Desk.tools(scope)

      {:ok, _} = AgentRoles.allow(c.sam, "Engineer", "delegate", false)
      assert {:ok, %{delegate: false}} = Desk.tools(scope)
      assert {:error, :forbidden} = Desk.hand_over(scope, [part("Cart", "bob")])
      {:ok, _} = AgentRoles.allow(c.sam, "Engineer", "delegate", true)

      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{deep: 0})
      assert {:error, :forbidden} = Desk.hand_over(scope, [part("Cart", "bob")])
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{deep: 1})

      # Once, and then no further.
      {:ok, [cart]} = Desk.hand_over(scope, [part("Cart", "bob")])
      bob = work(c, c.bob, cart)
      assert {:ok, %{delegate: false}} = Desk.tools(bob)
      assert {:error, :forbidden} = Desk.hand_over(bob, [part("Sum", "cyd", 0.5)])
      assert {:error, _} = Spaces.change_settings(c.sam, c.space.id, %{deep: 11})
    end

    test "not back to whoever it came from", c do
      [cart] = hand_over(c)
      bob = work(c, c.bob, cart)
      {:ok, [sum]} = Desk.hand_over(bob, [part("Sum", "Engineer", 0.5)])
      # Another one of that role gets it, and that one is new.
      assert holder(c, sum) == "engineer-1"
    end

    test "to several of one role, which has one budget", c do
      role("Engineer", most: 3)
      parts = for title <- ~w(Cart Pay Mail), do: part(title, "Engineer")
      made = hand_over(c, parts)
      assert for(p <- made, do: holder(c, p)) == ~w(engineer-1 engineer-2 engineer-3)
      # All that was set aside counts for the role, and what is spent of it only once.
      assert today(c.ada) == 3.0

      for _ <- 1..3,
          do:
            assert(
              {%{kind: :work}, _} =
                Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
            )

      run = Repo.one!(from r in Run, where: r.issue_id == ^hd(made).id)
      member = Repo.preload(run, :member).member
      scope = %Agentboard.Scope{member: member, run_id: run.id}
      spend(scope, 0.5)
      assert today(c.ada) == 3.0
      finish(c, scope)
      assert today(c.ada) == 2.5
    end

    test "it isn't done by its parts, because they aren't all of it", c do
      [cart] = hand_over(c)
      {:ok, _} = Issues.release(c.sam, c.whole.id)
      finish(c, work(c, c.bob, cart))
      assert %{stage: %{type: :wait}, waits?: false} = now(c, c.whole)
    end
  end

  describe "money" do
    test "is set aside, and what nobody spent comes back", c do
      spend(work(c, c.ada, c.whole), 1)
      [cart] = hand_over(c, [part("Cart", "bob", 3)])
      assert today(c.ada) == 4.0
      bob = work(c, c.bob, cart)
      spend(bob, 0.5)
      assert {today(c.ada), today(c.bob)} == {4.0, 0.5}
      finish(c, bob)
      assert {today(c.ada), today(c.bob)} == {1.5, 0.5}

      assert %{spent: 1_000_000, handed: 500_000} =
               Enum.find(Runs.agents(c.sam), &(&1.member.id == c.ada.id))
    end

    test "nobody passes on more than they have", c do
      scope = work(c, c.ada, c.whole)
      spend(scope, 1)
      # Five dollars a day is what an agent starts with.
      assert {:error, "You can hand over at most $4.0" <> _} =
               Desk.hand_over(scope, [part("Cart", "bob", 2), part("Pay", "cyd", 2.01)])

      for wrong <- [0, -1, "1", nil, 1.0e300],
          do: assert({:error, _} = Desk.hand_over(scope, [part("Cart", "bob", wrong)]))

      {:ok, [cart]} = Desk.hand_over(scope, [part("Cart", "bob", 2)])
      bob = work(c, c.bob, cart)
      spend(bob, 0.5)
      # Its own five dollars don't count here, only what it was given.
      assert {:error, "You can hand over at most $1.5" <> _} =
               Desk.hand_over(bob, [part("Sum", "cyd", 1.51)])

      {:ok, [sum]} = Desk.hand_over(bob, [part("Sum", "cyd", 1.5)])
      assert today(c.ada) == 3.0
      cyd = work(c, c.cyd, sum)
      assert {:error, {:no_money, :part}} = Desk.reserve(cyd, 1_500_001)
      spend(cyd, 1)
      finish(c, cyd)

      # What is left of it is there for whoever passed it on.
      bob = work(c, c.bob, cart)
      assert {:error, {:no_money, :part}} = Desk.reserve(bob, 500_001)
      assert {:ok, _} = Desk.reserve(bob, 500_000)
    end

    test "an agent that gave everything away has nothing left itself", c do
      [cart] = hand_over(c, [part("Cart", "bob", 5)])
      {:ok, _} = Issues.release(c.sam, c.whole.id)

      {:ok, _} =
        Issues.create(c.sam, c.space.id, %{title: "Next", kind: "chore", member: c.ada.id})

      refute run(c, c.ada)
      # Until it comes back.
      finish(c, work(c, c.bob, cart))
      assert run(c, c.ada)
    end

    test "can't be given and spent at the same moment", c do
      scope = work(c, c.ada, c.whole)
      hand = fn -> Desk.hand_over(scope, [part("Cart", "bob", 3)]) end
      spend = fn -> Desk.reserve(scope, 1_000_000) end

      results =
        [hand, spend, spend, hand, spend, spend, hand, spend]
        |> Task.async_stream(& &1.(), max_concurrency: 8, timeout: 20_000)
        |> Enum.map(fn {:ok, {result, _}} -> result end)

      assert :ok in results
      assert today(c.ada) <= 5.0
      assert Repo.aggregate(Handover, :count) <= 1
    end

    test "the day of whoever does it counts as well", c do
      role("Bob", budget: 200_000)
      [cart] = hand_over(c)
      bob = work(c, c.bob, cart)
      assert {:error, {:no_money, :role}} = Desk.reserve(bob, 200_001)
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{money: 0})
      assert {:error, {:no_money, :space}} = Desk.reserve(bob, 100)
    end

    test "what was set aside yesterday counts as far as it's left", c do
      [cart] = hand_over(c, [part("Cart", "bob", 3)])
      bob = work(c, c.bob, cart)
      spend(bob, 1)
      yesterday = DateTime.add(DateTime.utc_now(), -1, :day)
      Repo.update_all(Agentboard.Runs.Cost, set: [at: yesterday])
      Repo.update_all(Handover, set: [inserted_at: DateTime.add(yesterday, -1, :minute)])
      assert today(c.ada) == 2.0
      spend(bob, 0.25)
      assert today(c.ada) == 2.0
      finish(c, bob)
      assert today(c.ada) == 0.25
    end

    test "that is used up takes the part back to whoever gave it", c do
      [cart] = hand_over(c)
      {:ok, _} = c |> work(c.bob, cart) |> Desk.used_up()
      assert holder(c, cart) == "ada"
      ada = work(c, c.ada, cart)
      assert {:ok, %{messages: [%{text: "The money" <> _}], from: nil}} = Desk.brief(ada)
      # With its own money again.
      assert {:ok, _} = Desk.reserve(ada, 4_000_000)
    end
  end

  describe "a part that someone can't finish" do
    test "goes back up, and then to anyone", c do
      [cart] = hand_over(c)
      {:ok, [sum]} = c |> work(c.bob, cart) |> Desk.hand_over([part("Sum", "cyd", 0.5)])

      {:ok, _} = c |> work(c.cyd, sum) |> Desk.give_back("Too hard")
      assert holder(c, sum) == "bob"
      assert "issue.handed_back" in kinds(c, sum)
      {:ok, _} = c |> work(c.bob, sum) |> Desk.give_back("For me too")

      # bob handed that over itself, so nobody is above it. Now it's free for others.
      assert holder(c, sum) == nil
      assert now(c, sum).stage.type == :wait
      # And bob doesn't wait for ever.
      assert now(c, cart).issue.claim.until

      assert [:back] =
               Repo.all(from h in Handover, where: h.issue_id == ^sum.id, select: h.outcome)

      {:ok, _} = Issues.release(c.sam, cart.id)
      assert now(c, cart).issue.for.name == "ada"
    end

    test "after too many failures, or when its time is over", c do
      [cart] = hand_over(c)

      for _ <- 1..3 do
        c |> work(c.bob, cart) |> Desk.give_up(:failed, "No answer")

        Repo.update_all(from(r in Run, where: r.state == :failed),
          set: [ended_at: DateTime.add(DateTime.utc_now(), -1, :hour)]
        )
      end

      assert holder(c, cart) == "ada"

      {:ok, _} = c |> work(c.ada, cart) |> Desk.hand_over([part("Sum", "cyd")])
      claim = Repo.one!(from x in Claim, join: m in assoc(x, :member), where: m.name == "cyd")
      claim |> change(until: ~U[2020-01-01 00:00:00.000000Z]) |> Repo.update!()
      :ok = Agentboard.Issues.Expiry.perform(%Oban.Job{args: %{"claim" => claim.id}})
      assert [%{issue: %{title: "Sum"}}] = waiting_for(c, "ada")
    end

    test "when it leaves, also before it had the part", c do
      [cart, pay] =
        hand_over(c, [part("Cart", "bob"), Map.put(part("Pay", "cyd"), "after", [1])])

      let_go(c.space, c.cyd)
      assert now(c, pay).issue.for.name == "ada"
      let_go(c.space, c.bob)
      assert holder(c, cart) == "ada"
      # And when nobody is left above it.
      let_go(c.space, c.ada)
      assert {holder(c, cart), holder(c, c.whole)} == {nil, nil}
    end

    test "nobody goes back to a part that nobody will do", c do
      [cart] = hand_over(c)
      {:ok, _} = Issues.drop(c.sam, cart.id, "We don't sell anything")
      {:ok, brief} = c |> work(c.ada, c.whole) |> Desk.brief()
      assert [%{finished: false, nobody_does_it: "We don't sell" <> _}] = brief.handed_over
    end

    test "a plan for it stays with whoever does the pieces", c do
      [cart] = hand_over(c)
      pieces = [%{"title" => "One"}, %{"title" => "Two"}]
      {:ok, plan} = c |> work(c.bob, cart) |> Desk.propose("Too much", pieces)
      # A person decides, the one who gave the whole.
      assert plan.to_id == c.sam.member.id
      {:ok, _} = Plans.approve(c.sam, plan.id, plan.version)
      assert holder(c, cart) == nil
      assert Repo.one!(Handover).outcome == :split
      # ada can't go on with the whole yet, and others do the pieces.
      {run, _} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
      assert run.member_id != c.ada.id
      assert Repo.get!(Agentboard.Issues.Issue, run.issue_id).parent_id == cart.id
    end
  end

  defp waiting_for(c, name) do
    {:ok, board} = Issues.board(c.sam, c.space.id)
    for %{claim: %{member: %{name: ^name}}, title: "Sum"} = i <- board.issues, do: %{issue: i}
  end

  describe "asking upwards" do
    test "goes to the agent above, then the one above that, then a person", c do
      [cart] = hand_over(c)
      {:ok, [sum]} = c |> work(c.bob, cart) |> Desk.hand_over([part("Sum", "cyd", 0.5)])
      ask = %{kind: :question, text: "With tax?", options: ["Yes", "No"]}
      {:ok, question} = c |> work(c.cyd, sum) |> Desk.ask(ask)
      assert question.to_id == c.bob.id

      {%{kind: :advise}, bob} = run(c, c.bob)
      {:ok, _} = Desk.pass_question(bob, "I wasn't told")
      {%{kind: :advise}, ada} = run(c, c.ada)
      {:ok, _} = Desk.pass_question(ada, "Neither was I")

      assert [%{id: id, to_id: to}] = Questions.waiting(c.sam)
      assert {id, to} == {question.id, c.sam.member.id}
      {:ok, _} = Questions.answer(c.sam, id, {:option, 1})
      {:ok, %{answers: [%{answer: "Yes"}]}} = c |> work(c.cyd, sum) |> Desk.brief()
    end

    test "a person is asked when the agent above doesn't answer", c do
      [cart] = hand_over(c)
      ask = %{kind: :question, text: "With tax?", options: []}
      {:ok, question} = c |> work(c.bob, cart) |> Desk.ask(ask)
      assert question.to_id == c.ada.id
      args = %{"question" => question.id, "due" => DateTime.to_iso8601(question.due)}
      :ok = AnswerTime.perform(%Oban.Job{args: args})
      assert Repo.get!(Question, question.id).to_id == c.sam.member.id
    end

    test "only a person allows something", c do
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{commands: :list})
      [cart] = hand_over(c)
      ask = %{kind: :command, text: "May I?", words: ["make"]}
      {:ok, question} = c |> work(c.bob, cart) |> Desk.ask(ask)
      assert question.to_id == c.sam.member.id
    end
  end

  describe "seeing and stopping it" do
    test "a tree shows who works for whom", c do
      [cart] = hand_over(c)
      bob = work(c, c.bob, cart)
      spend(bob, 0.25)

      assert [%{member: %{name: "sam"}, below: [ada]}] = Handovers.tree(c.sam)
      assert %{member: %{name: "ada"}, state: :waiting, handover: nil, below: [part]} = ada
      assert %{member: %{name: "bob"}, issue: %{ref: _}, below: []} = part
      assert %{budget: 1_000_000, used: 250_000} = part.handover
      assert [%{name: "cyd"}] = Handovers.free(c.sam)

      assert {:ok, %{waits?: true, handover: nil}} = Handovers.of_issue(c.sam, c.whole.id)
      assert {:ok, %{waits?: false, handover: h}} = Handovers.of_issue(c.sam, cart.id)
      assert {h.from.name, h.used} == {"ada", 250_000}
    end

    test "nobody sees what happens in a space that they can't read", c do
      hand_over(c)
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{access: :private})
      outsider = scope(person())
      assert [] = Handovers.tree(outsider)
      assert {:error, :not_found} = Handovers.of_issue(outsider, c.whole.id)
      assert %{handed: 0} = Enum.find(Runs.agents(outsider), &(&1.member.id == c.ada.id))
    end

    test "stopping one gives the part back, and stopping a branch stops all of it", c do
      [cart, pay] = hand_over(c, [part("Cart", "bob"), part("Pay", "cyd")])
      finish(c, work(c, c.cyd, pay))
      bob = work(c, c.bob, cart)
      {:ok, _} = Issues.release(c.sam, cart.id)
      assert holder(c, cart) == "ada"
      refute Desk.alive?(bob)

      {:ok, [sum]} = c |> work(c.ada, cart) |> Desk.hand_over([part("Sum", "cyd", 0.5)])
      cyd = work(c, c.cyd, sum)
      # What came back to ada isn't handed over any more, but it's still part of its work.
      assert [%{below: [%{below: [part]} = ada]}] = Handovers.tree(c.sam)
      assert {ada.issue.id, ada.state} == {c.whole.id, :waiting}
      assert {part.member.name, part.issue.id, part.handover} == {"ada", cart.id, nil}
      assert [%{member: %{name: "cyd"}}] = part.below
      {:ok, _} = Handovers.stop(c.sam, c.whole.id)
      refute Desk.alive?(cyd)
      assert {holder(c, cart), holder(c, sum)} == {nil, nil}
      assert holder(c, c.whole) == nil
      assert now(c, pay).issue.finished_at
      assert Repo.aggregate(Handover.open(), :count) == 0
    end

    test "a branch in the middle goes back to whoever is above it", c do
      [cart] = hand_over(c)
      {:ok, [sum]} = c |> work(c.bob, cart) |> Desk.hand_over([part("Sum", "cyd", 0.5)])
      assert {:ok, _} = Handovers.stop(c.sam, cart.id)
      assert {holder(c, cart), holder(c, sum)} == {nil, nil}
      # ada gets it after what was below, which someone new does, or they could all wait for
      # each other.
      assert now(c, cart).issue.for.name == "ada"
      assert now(c, c.whole).issue.claim.until
      {run, scope} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
      assert run.issue_id == sum.id
      finish(c, scope)
      finish(c, work(c, c.ada, cart))
      assert work(c, c.ada, c.whole)
    end

    test "stopping only the whole leaves the parts to those who do them", c do
      [cart] = hand_over(c)
      {:ok, _} = Issues.release(c.sam, c.whole.id)
      assert [%{member: %{name: "bob"}, handover: %{}} = part] = Handovers.tree(c.sam)
      assert part.issue.id == cart.id
      # Nobody is there any more that it could go back to.
      assert {:ok, %{back_to: nil}} = Handovers.of_issue(c.sam, cart.id)
      {:ok, _} = Issues.release(c.sam, cart.id)
      assert holder(c, cart) == nil
    end

    test "a whole branch, with a part that waited for another", c do
      [cart, pay] =
        hand_over(c, [part("Cart", "bob"), Map.put(part("Pay", "cyd"), "after", [1])])

      {:ok, [sum]} = c |> work(c.bob, cart) |> Desk.hand_over([part("Sum", "cyd", 0.5)])
      {:ok, _} = Handovers.stop(c.sam, c.whole.id)

      for i <- [c.whole, cart, pay, sum] do
        assert %{stage: %{type: :wait}, issue: %{claim: nil, for: nil}} = now(c, i)
      end

      assert Repo.aggregate(Handover.open(), :count) == 0
      assert today(c.ada) == 0.0
      assert Handovers.tree(c.sam) == []
    end
  end
end
