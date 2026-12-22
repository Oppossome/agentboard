defmodule Agentboard.HandingOnTest do
  @moduledoc """
  Agents that get help from others: they pass their issue to another role and get it back,
  split off sub-issues, or ask.
  """
  use Agentboard.DataCase
  import Agentboard.Fixtures

  alias Agentboard.{AgentRoles, Desk, Events, Issues, Questions, Runs, Spaces}
  alias Agentboard.Issues.{AnswerTime, Question}
  alias Agentboard.Members.AgentRole
  alias Agentboard.Runs.Run

  # ada gets the work, and bob and cyd are there to help. Each is the only one of a role.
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
      case next(c) do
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

  defp next(c), do: Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)

  defp started(nil, _), do: nil
  defp started(run, agent), do: {run, %Agentboard.Scope{member: agent, run_id: run.id}}

  defp work(c, agent, issue) do
    {run, scope} = run(c, agent)
    assert {run.kind, run.issue_id} == {:work, issue.id}
    scope
  end

  # Whoever works on an issue, after the runner started that.
  defp worker(c, issue) do
    Enum.each(1..5, fn _ -> next(c) end)
    run = Repo.get_by!(Run, issue_id: issue.id, kind: :work, state: :running)
    member = Repo.preload(run, :member).member
    %Agentboard.Scope{member: member, run_id: run.id}
  end

  defp sub(title), do: %{"title" => title, "text" => "Do #{title}"}

  defp split_off(c, parts \\ [sub("Cart")]) do
    {:ok, made} = c |> work(c.ada, c.whole) |> Desk.split_off(parts)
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

  defp pass(c, role \\ "Bob", why \\ "Draw the logo") do
    {:ok, _} = c |> work(c.ada, c.whole) |> Desk.pass_to(role, why)
  end

  describe "sub-issues" do
    test "go to whoever the workflow says, and the issue goes on after them", c do
      role("Engineer", most: 3)
      [cart, pay] = split_off(c, [sub("Cart"), sub("Pay")])
      assert cart.parent_id == c.whole.id
      assert {cart.for_id, cart.agent_role} == {nil, nil}
      assert "issue.split_off" in kinds(c, c.whole)

      # It keeps the issue, and its time stops while it waits.
      assert holder(c, c.whole) == "ada"
      assert now(c, c.whole).issue.claim.until == nil
      [one, two] = [worker(c, cart), worker(c, pay)]
      assert one.member.job == "Engineer"

      {:ok, brief} = Desk.brief(one)
      assert brief.issue.part_of.title == "Shop"
      refute brief.passed_by

      {:ok, _} = Desk.write(one, "The cart is in cart.ex")
      finish(c, one)
      assert now(c, c.whole).issue.claim.until == nil
      finish(c, two)

      {:ok, brief} = c |> work(c.ada, c.whole) |> Desk.brief()
      assert [cart, %{title: "Pay", finished: true}] = brief.sub_issues
      assert %{title: "Cart", finished: true, last_message: "The cart is in cart.ex"} = cart
      # It isn't done by them, because they weren't all of it.
      refute now(c, c.whole).issue.finished_at
      assert now(c, c.whole).issue.claim.until
    end

    test "nobody is named for them", c do
      [cart] = split_off(c, [Map.put(sub("Cart"), "member", "sam")])
      assert cart.for_id == nil
    end

    test "of security work are that too", c do
      {:ok, _} = Issues.change_kind(c.sam, c.whole.id, "security")
      assert [%{kind: :security}] = split_off(c)
    end

    test "not without the permission, and not deeper than the space allows", c do
      role("Engineer", most: 3)
      scope = work(c, c.ada, c.whole)
      assert {:ok, %{delegate: true, deeper: true}} = Desk.tools(scope)

      {:ok, _} = AgentRoles.allow(c.sam, "Engineer", "delegate", false)
      assert {:ok, %{delegate: false, deeper: false}} = Desk.tools(scope)
      assert {:error, :forbidden} = Desk.split_off(scope, [sub("Cart")])
      {:ok, _} = AgentRoles.allow(c.sam, "Engineer", "delegate", true)

      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{deep: 0})
      assert {:ok, %{delegate: true, deeper: false}} = Desk.tools(scope)
      assert {:error, :forbidden} = Desk.split_off(scope, [sub("Cart")])
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{deep: 1})

      # Once, and then no further.
      {:ok, [cart]} = Desk.split_off(scope, [sub("Cart")])
      other = worker(c, cart)
      assert {:ok, %{deeper: false}} = Desk.tools(other)
      assert {:error, :forbidden} = Desk.split_off(other, [sub("Sum")])
    end

    test "one that nobody finishes is Ready again, and the issue still waits for it", c do
      role("Engineer", most: 3)
      [cart] = split_off(c)
      {:ok, _} = Desk.give_back(worker(c, cart), "No idea")
      assert holder(c, cart) == nil
      assert holder(c, c.whole) == "ada"
      assert now(c, c.whole).issue.claim.until == nil
    end
  end

  describe "passing on" do
    test "an agent of the other role works on it, and hands it back", c do
      stage = now(c, c.whole).stage
      pass(c)
      assert holder(c, c.whole) == "bob"
      assert now(c, c.whole).stage.id == stage.id
      assert "issue.passed_on" in kinds(c, c.whole)

      bob = work(c, c.bob, c.whole)
      {:ok, brief} = Desk.brief(bob)
      assert brief.passed_by == %{name: "ada", why: "Draw the logo"}
      # It's ada's work, so bob doesn't pass it on.
      assert {:error, text} = Desk.pass_to(bob, "Cyd", "Not mine")
      assert text =~ "goes back"

      {:ok, _} = Desk.hand_in(bob, nil)
      found = now(c, c.whole)
      assert found.issue.claim.member.name == "ada"
      assert {found.stage.id, found.issue.version} == {stage.id, 0}
      assert {found.issue.agent_role, found.issue.back_to_id} == {nil, nil}
      assert "issue.passed_back" in kinds(c, c.whole)
      assert work(c, c.ada, c.whole)
    end

    test "comes back when the other gives it back, or is stopped", c do
      pass(c)
      {:ok, _} = c |> work(c.bob, c.whole) |> Desk.give_back("Can't draw")
      assert holder(c, c.whole) == "ada"

      pass(c)
      {run, _} = run(c, c.bob)
      :ok = Runs.stop(c.sam, run.id)
      assert holder(c, c.whole) == "ada"
      # Stopping bob doesn't stop ada.
      assert work(c, c.ada, c.whole)
    end

    test "comes back when its role isn't let in any more", c do
      pass(c)
      {:ok, _} = Spaces.remove_agent_role(c.sam, c.space.id, "Bob")
      assert holder(c, c.whole) == "ada"
      assert now(c, c.whole).issue.agent_role == nil
    end

    test "goes on in the workflow when whoever passed it can't work here any more", c do
      pass(c)
      bob = work(c, c.bob, c.whole)
      {:ok, _} = Spaces.remove_agent_role(c.sam, c.space.id, "Engineer")
      {:ok, _} = Desk.hand_in(bob, nil)
      found = now(c, c.whole)
      assert found.stage.type == :check
      assert found.issue.version == 1
    end

    test "only to another role that can work here, and with a reason", c do
      role("Reviewer", allows: ["delegate"], model: "a/model")
      {:ok, _} = Spaces.let_in_role(c.sam, c.space.id, "Reviewer")
      scope = work(c, c.ada, c.whole)

      for name <- ["Engineer", "ada", "Reviewer", "Nobody", nil] do
        assert {:error, text} = Desk.pass_to(scope, name, "Help")
        assert text =~ "role has to be one of: Bob, Cyd"
      end

      assert {:error, _} = Desk.pass_to(scope, "Bob", " ")
      {:ok, %{roles: roles}} = Desk.brief(scope)
      assert Enum.map(roles, & &1.name) == ~w(Bob Cyd)

      {:ok, _} = AgentRoles.allow(c.sam, "Engineer", "delegate", false)
      assert {:error, :forbidden} = Desk.pass_to(scope, "Bob", "Help")
    end
  end

  describe "asking upwards" do
    test "goes to whoever passed it on, and then to a person", c do
      pass(c)
      ask = %{kind: :question, text: "Which colour?", options: ["Red", "Blue"]}
      {:ok, question} = c |> work(c.bob, c.whole) |> Desk.ask(ask)
      assert question.to_id == c.ada.id

      {%{kind: :advise}, ada} = run(c, c.ada)
      {:ok, _} = Desk.pass_question(ada, "I wasn't told")
      assert [%{id: id, to_id: to}] = Questions.waiting(c.sam)
      assert {id, to} == {question.id, c.sam.member.id}
    end

    test "goes to the agent that waits for a sub-issue, and then a person", c do
      role("Engineer", most: 3)
      [cart] = split_off(c)
      ask = %{kind: :question, text: "With tax?", options: []}
      {:ok, question} = c |> worker(cart) |> Desk.ask(ask)
      assert question.to_id == c.ada.id
      args = %{"question" => question.id, "due" => DateTime.to_iso8601(question.due)}
      :ok = AnswerTime.perform(%Oban.Job{args: args})
      assert Repo.get!(Question, question.id).to_id == c.sam.member.id
    end

    test "goes up the whole way once, and never back down", c do
      role("Engineer", most: 3)
      [cart] = split_off(c)
      engineer = worker(c, cart)
      {:ok, _} = Desk.pass_to(engineer, "Bob", "Draw the cart")

      ask = %{kind: :question, text: "Which colour?", options: []}
      {:ok, question} = c |> work(c.bob, cart) |> Desk.ask(ask)
      assert question.to_id == engineer.member.id

      {%{kind: :advise}, scope} = run(c, engineer.member)
      {:ok, _} = Desk.pass_question(scope, "Ask ada")
      assert Repo.get!(Question, question.id).to_id == c.ada.id

      {%{kind: :advise}, ada} = run(c, c.ada)
      {:ok, _} = Desk.pass_question(ada, "I wasn't told")
      assert Repo.get!(Question, question.id).to_id == c.sam.member.id
    end

    test "only a person allows something", c do
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{commands: :list})
      pass(c)
      ask = %{kind: :command, text: "May I?", words: ["make"]}
      {:ok, question} = c |> work(c.bob, c.whole) |> Desk.ask(ask)
      assert question.to_id == c.sam.member.id
    end
  end
end
