defmodule Agentboard.DeskTest do
  @moduledoc "How a runner gets work for agents, and how that ends."
  use Agentboard.DataCase
  import Agentboard.Fixtures
  alias Agentboard.{Chats, Desk, Events, Issues, Members, Runs, Spaces, Workflow, Workflows}
  alias Agentboard.Runs.{Cost, Run, Runner}

  setup do
    owner = owner(name: "sam")
    agent = agent(name: "ada", model: "a/model")
    %{owner: owner, sam: scope(owner), agent: agent, space: space(owner, :open, [agent])}
  end

  defp next(space, opts \\ []),
    do: Desk.next(Keyword.merge([runner: "r", projects: [space.prefix], sandbox: true], opts))

  defp post(scope, space, text),
    do: {:ok, _} = Chats.post(scope, general(space).id, Ecto.UUID.generate(), text)

  defp brief(scope) do
    assert {:ok, %{messages: messages}} = Desk.brief(scope)
    Enum.map(messages, &{&1.text, &1.in_thread})
  end

  # As if the run ended some time ago.
  defp long_ago(run) do
    then = DateTime.add(DateTime.utc_now(), -1, :day)
    Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [ended_at: then])
  end

  defp kinds(scope, space) do
    {:ok, events} = Events.recent(scope, space.id)
    Enum.map(events, & &1.kind)
  end

  describe "finding work" do
    test "an agent with nothing to do takes the oldest issue, and works on it", c do
      refute next(c.space)
      [first, second] = [issue(c.space), issue(c.space)]
      assert {%Run{state: :running, model: "a/model", runner: "r"} = run, scope} = next(c.space)
      assert run.issue_id == first.id
      assert Desk.alive?(scope)
      assert ["run.started", "stage.entered", "issue.claimed" | _] = kinds(c.sam, c.space)

      # One thing at a time.
      refute next(c.space)
      other = agent(name: "bob", model: "a/model")
      {:ok, _} = Spaces.bring_in(c.sam, c.space.id, other.id)
      assert {%{issue_id: id}, _} = next(c.space)
      assert id == second.id
    end

    test "nothing new until what it handed in is merged", c do
      [first, second] = [issue(c.space), issue(c.space)]
      {%{issue_id: id}, scope} = next(c.space)
      assert id == first.id

      change = %{
        commit: String.duplicate("a", 40),
        branch: "agentboard/x-1",
        files: [],
        paths: []
      }

      {:ok, _} = Desk.hand_in(scope, change)

      # While a person checks it.
      refute next(c.space)
      {:ok, %{issue: issue}} = Issues.get(c.sam, c.space.id, first.number)
      {:ok, _} = Issues.result(c.sam, issue.id, issue.turn, :passed)

      # While it is merged.
      assert {%{kind: :merge}, merge} = next(c.space)
      refute next(c.space)
      {:ok, _} = Desk.done(merge, {:merged, String.duplicate("b", 40)})

      assert {%{issue_id: id}, _} = next(c.space)
      assert id == second.id
    end

    test "not without a model, a project, a sandbox, the permission or the right job", c do
      issue(c.space)
      refute next(c.space, projects: ["XX"])
      refute next(c.space, sandbox: false)

      Repo.update!(change(c.agent, model: nil))
      refute next(c.space)
      Repo.update!(change(Repo.reload!(c.agent), model: "a/model"))

      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{files: false})
      refute next(c.space)
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{files: true})

      flow = Workflow.ready_made("Design first")
      {:ok, %{version: version}} = Workflows.get(c.sam, c.space.id)
      {:ok, _} = Workflows.save(c.sam, c.space.id, version, flow)
      refute next(c.space)
      {:ok, _} = Members.change_agent(c.sam, c.agent.id, %{job: "Designer"})
      assert {_, _} = next(c.space)
    end

    test "an issue that someone gave it comes first, and one that it had is for others", c do
      issue(c.space)
      given = issue(c.space)
      {:ok, _} = Issues.give(c.sam, given.id, c.agent.id)
      assert {%{issue_id: id} = run, scope} = next(c.space)
      assert id == given.id

      assert :ok = Runs.stop(c.sam, run.id)
      refute Desk.alive?(scope)
      assert {:error, :forbidden} = Desk.brief(scope)
      assert {:error, :ended} = Runs.stop(c.sam, run.id)
      assert Repo.reload!(run).state == :stopped

      assert {%{issue_id: other}, _} = next(c.space)
      assert other != given.id
    end

    test "nobody gives an issue that someone has", c do
      issue = issue(c.space)
      assert {:error, :not_found} = Issues.give(c.sam, issue.id, person().id)
      assert {:ok, _} = Issues.give(c.sam, issue.id, c.owner.id)
      assert {:error, {:taken, "sam"}} = Issues.give(c.sam, issue.id, c.agent.id)
    end

    test "it's told what the owner says its job is for", c do
      issue(c.space)
      {:ok, _} = Agentboard.Jobs.describe(c.sam, "Engineer", "Builds it simply")
      assert {_, scope} = next(c.space)
      assert {:ok, %{job: "Engineer", job_about: "Builds it simply"}} = Desk.brief(scope)
    end

    test "a person who mentions it gets one answer, also while it works", c do
      issue(c.space)
      assert {_, _} = next(c.space)
      post(c.sam, c.space, "@ada how is it going?")
      assert {%{chat_id: chat, issue_id: nil} = run, scope} = next(c.space)
      assert chat == general(c.space).id

      assert {:ok, %{messages: [%{from: "sam", in_thread: true, text: "@ada how" <> _}]}} =
               Desk.brief(scope)

      refute next(c.space)

      assert :ok = Desk.answer(scope, "Fine. @sam sk-or-v1-abcdefghij0123456789")
      refute Desk.alive?(scope)
      assert Repo.reload!(run).state == :finished
      assert {:ok, [top], false} = Chats.recent(c.sam, chat)
      assert {_, [reply]} = thread(c.sam, chat, top.number)
      assert {reply.body["text"], reply.actor_id} == {"Fine. @sam [removed]", c.agent.id}
      refute next(c.space)
    end

    test "an agent mentioned in a top-level message answers in a thread under it", c do
      issue(c.space)
      assert {_, _} = next(c.space)
      post(c.sam, c.space, "Morning")
      post(c.sam, c.space, "@ada how is it going?")
      chat = general(c.space)
      {:ok, [_, asked], false} = Chats.recent(c.sam, chat.id)

      assert {%{chat_id: id}, scope} = next(c.space)
      assert id == chat.id

      assert brief(scope) == [
               {"Morning", false},
               {"@ada how is it going?", true}
             ]

      assert :ok = Desk.answer(scope, "Fine.")
      assert {top, [reply]} = thread(c.sam, chat.id, asked.number)
      assert top.number == asked.number
      assert {reply.body["text"], reply.actor_id} == {"Fine.", c.agent.id}
      assert {:ok, [_, last], false} = Chats.recent(c.sam, chat.id)
      assert {last.number, last.replies} == {asked.number, 1}
    end

    test "an agent asked in a thread sees the thread and answers there", c do
      issue(c.space)
      assert {_, _} = next(c.space)
      post(c.sam, c.space, "Morning")
      post(c.sam, c.space, "How is it going?")
      chat = general(c.space)
      {:ok, [_, one], false} = Chats.recent(c.sam, chat.id)

      {:ok, _} = Chats.post(c.sam, chat.id, Ecto.UUID.generate(), "@ada really?", one.number)

      assert {%{chat_id: id}, scope} = next(c.space)
      assert id == chat.id

      assert brief(scope) == [
               {"Morning", false},
               {"How is it going?", true},
               {"@ada really?", true}
             ]

      assert :ok = Desk.answer(scope, "Fine.")
      assert {_, [_, reply]} = thread(c.sam, chat.id, one.number)
      assert {reply.body["text"], reply.actor_id} == {"Fine.", c.agent.id}
      assert {:ok, [_, top], false} = Chats.recent(c.sam, chat.id)
      assert {top.number, top.replies} == {one.number, 2}
    end

    test "the thread in the brief is capped, and the mention stays in it", c do
      issue(c.space)
      assert {_, _} = next(c.space)
      chat = general(c.space)
      post(c.sam, c.space, "Morning")
      {:ok, [top], false} = Chats.recent(c.sam, chat.id)
      # An old mention, then more replies than fit in the brief.
      {:ok, _} = Chats.post(c.sam, chat.id, Ecto.UUID.generate(), "@ada start", top.number)

      Enum.each(1..35, fn n ->
        {:ok, _} = Chats.post(c.sam, chat.id, Ecto.UUID.generate(), "reply #{n}", top.number)
      end)

      assert {%{chat_id: id}, scope} = next(c.space)
      assert id == chat.id
      assert {:ok, %{messages: messages}} = Desk.brief(scope)
      assert length(messages) == 31
      assert Enum.all?(messages, & &1.in_thread)
      assert Enum.any?(messages, &(&1.text == "@ada start"))
      assert Enum.map(Enum.take(messages, -2), & &1.text) == ["reply 34", "reply 35"]
    end

    test "agents don't answer each other, nor what was written long ago", c do
      other = agent(name: "bob")
      {:ok, _} = Spaces.bring_in(c.sam, c.space.id, other.id)
      post(scope(other), c.space, "@ada hello")
      refute next(c.space)

      post(c.sam, c.space, "@ada hello")
      Repo.query!("SET LOCAL session_replication_role = replica")
      then = DateTime.add(DateTime.utc_now(), -2, :hour)
      Repo.update_all(Events.Event, set: [at: then])
      refute next(c.space)
    end
  end

  describe "how it ends" do
    setup c do
      issue = issue(c.space)
      {run, scope} = next(c.space)
      %{issue: issue, run: run, scope: scope}
    end

    test "with an exact commit", c do
      files = [%{"path" => "a", "added" => 1, "removed" => 0, "patch" => "+TOKEN=abcdefgh"}]
      commit = String.duplicate("a", 40)

      assert {:ok, _} =
               Desk.hand_in(c.scope, %{
                 commit: commit,
                 branch: "agentboard/as-1",
                 files: files,
                 paths: ["a"]
               })

      assert Repo.reload!(c.run).state == :finished
      assert {:ok, %{issue: issue, stage: stage}} = Issues.get(c.sam, c.space.id, 1)
      assert stage.type == :check
      assert [%{commit: ^commit, version: 1, files: [file]}] = issue.changes
      assert file["patch"] == "+TOKEN=[removed]"
      {:ok, events} = Events.recent(c.sam, c.space.id)
      assert Enum.any?(events, &(&1.body["commit"] == commit))
      assert {:error, :forbidden} = Desk.hand_in(c.scope, nil)
    end

    test "giving it back says why, and someone else goes on", c do
      assert {:error, _} = Desk.give_back(c.scope, " ")
      assert Desk.alive?(c.scope)
      assert {:ok, _} = Desk.give_back(c.scope, "I don't know how")
      assert Repo.reload!(c.run).state == :finished
      refute next(c.space)
      other = agent(name: "bob", model: "a/model")
      {:ok, _} = Spaces.bring_in(c.sam, c.space.id, other.id)
      assert {_, scope} = next(c.space)
      assert {:ok, %{messages: [%{from: "ada", text: "I don't know how"}]}} = Desk.brief(scope)
    end

    test "after a failure it waits, and after three it gives the issue back", c do
      ended =
        for n <- 1..3, reduce: {c.run, c.scope} do
          {run, scope} ->
            :ok = Desk.give_up(scope, :failed, "Broken")
            assert %{state: :failed, reason: "Broken"} = Repo.reload!(run)
            refute next(c.space)
            long_ago(run)
            if n < 3, do: next(c.space), else: next(c.space)
        end

      refute ended
      assert {:ok, %{stage: %{type: :wait}}} = Issues.get(c.sam, c.space.id, 1)
      assert Enum.count(kinds(c.sam, c.space), &(&1 == "run.failed")) == 3
    end

    test "without money it waits for the next day, or for more money", c do
      :ok = Desk.give_up(c.scope, :paused, "No money")
      refute next(c.space)
      {:ok, _} = Members.change_agent(c.sam, c.agent.id, %{dollars: "9"})
      assert {run, scope} = next(c.space)
      :ok = Desk.give_up(scope, :paused, "No money")
      refute next(c.space)
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{money: 30})
      assert {run2, scope} = next(c.space)
      assert run2.id != run.id
      :ok = Desk.give_up(scope, :paused, "No money")
      long_ago(run2)
      assert {_, _} = next(c.space)
    end

    test "when the runner is gone, another goes on from there", c do
      :ok = Desk.seen("r", [c.space.prefix], true)
      assert {:ok, :ready} = Runs.readiness(c.sam, c.space.id)
      assert Desk.alive?(c.scope)

      Repo.update_all(Runner, set: [seen_at: DateTime.add(DateTime.utc_now(), -60)])
      refute Runs.runner?()
      :ok = Desk.seen("other", [], true)
      refute Desk.alive?(c.scope)
      assert Repo.reload!(c.run).state == :lost
      assert {:ok, :no_project} = Runs.readiness(c.sam, c.space.id)
      :ok = Desk.seen("other", [c.space.prefix], false)
      assert {:ok, :no_sandbox} = Runs.readiness(c.sam, c.space.id)

      assert {%{issue_id: id} = run, _} = next(c.space, runner: "other")
      assert id == c.issue.id
      :ok = Desk.gone("other")
      assert Repo.reload!(run).state == :lost
      assert {:ok, :no_runner} = Runs.readiness(c.sam, c.space.id)
    end

    test "for an agent that isn't in the space any more", c do
      {:ok, _} = Spaces.remove(c.sam, c.space.id, c.agent.id)
      refute Desk.alive?(c.scope)
      assert Repo.reload!(c.run).state == :stopped
    end

    test "whoever can't take an issue back can't stop it", c do
      member = person()
      {:ok, _} = Spaces.bring_in(c.sam, c.space.id, member.id)
      assert {:error, :forbidden} = Runs.stop(scope(member), c.run.id)
      assert {:error, :not_found} = Runs.stop(c.sam, Ecto.UUID.generate())
      assert {:error, :not_found} = Runs.stop(c.sam, "nonsense")
      assert Desk.alive?(c.scope)
    end

    test "with what a person found, the same agent goes on", c do
      {:ok, _} = Desk.hand_in(c.scope, nil)
      refute next(c.space)
      {:ok, %{issue: issue, reviewers: [_ | _]}} = Issues.get(c.sam, c.space.id, 1)

      {:ok, _} =
        Issues.result(c.sam, issue.id, issue.turn, {:failed, ["Ugly"]})

      assert {_, scope} = next(c.space)
      assert {:ok, %{problems: [_], issue: %{version: 1}}} = Desk.brief(scope)
    end
  end

  describe "what it may do" do
    test "is asked again each time", c do
      issue(c.space)
      {_, scope} = next(c.space)
      assert {:ok, %{files: :change, commands: :any}} = Desk.tools(scope)
      list = ["mix  test", " ls "]
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{commands: :list, command_list: list})
      assert {:ok, %{commands: ["mix test", "ls"] = list}} = Desk.tools(scope)
      assert Desk.allowed?(list, ["mix", "test"])
      refute Desk.allowed?(list, ["mix test"])
      refute Desk.allowed?(list, ["mix", "test", "x"])
      assert Desk.allowed?(:any, ["x"])
      {:ok, _} = Agentboard.Jobs.allow(c.sam, "Engineer", "commands", false)
      assert {:ok, %{files: :change, commands: :none}} = Desk.tools(scope)
      refute Desk.allowed?(:none, ["ls"])
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{files: false})
      assert {:ok, %{files: :none}} = Desk.tools(scope)
    end
  end

  describe "money" do
    setup c do
      issue(c.space)
      {run, scope} = next(c.space)
      %{run: run, scope: scope}
    end

    test "the highest cost has to fit, and counts until the real one is known", c do
      assert {:error, {:no_money, :agent}} = Desk.reserve(c.scope, 5_000_001)
      assert {:ok, first} = Desk.reserve(c.scope, 3_000_000)
      assert {:error, {:no_money, :agent}} = Desk.reserve(c.scope, 2_000_001)
      :ok = Desk.spent(first, 1_000)
      assert {:ok, _} = Desk.reserve(c.scope, 4_999_000)
      assert {:error, {:no_money, :agent}} = Desk.reserve(c.scope, 1)
      assert Cost.today(member_id: c.agent.id) == 5_000_000
      assert [%{spent: 5_000_000}] = Runs.agents(c.sam)

      # Nothing more to do today, and tomorrow there is money again.
      :ok = Desk.give_up(c.scope, :paused, "No money")
      refute next(c.space)
      Repo.update_all(Cost, set: [at: DateTime.add(DateTime.utc_now(), -1, :day)])
      assert {:ok, _} = Members.change_agent(c.sam, c.agent.id, %{dollars: "1"})
      assert {_, scope} = next(c.space)
      assert {:ok, _} = Desk.reserve(scope, 1_000_000)
    end

    test "all agents of a space share what it has", c do
      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{money: 1})
      assert {:error, {:no_money, :space}} = Desk.reserve(c.scope, 1_000_001)
      assert {:ok, _} = Desk.reserve(c.scope, 1_000_000)
      other = agent(name: "bob", model: "a/model")
      {:ok, _} = Spaces.bring_in(c.sam, c.space.id, other.id)
      issue(c.space)
      refute next(c.space)
    end

    test "there is none after it was stopped", c do
      :ok = Runs.stop(c.sam, c.run.id)
      assert {:error, :forbidden} = Desk.reserve(c.scope, 1)
    end
  end

  describe "the log" do
    setup c do
      :ok = Desk.seen("r", [c.space.prefix], true)
      issue(c.space)
      {run, scope} = next(c.space)
      %{run: run, scope: scope}
    end

    test "is there at once, without secrets, and can be filtered", c do
      :ok = Runs.follow(c.sam)
      id = c.agent.id
      :ok = Desk.step(c.scope, :thinking, "Hm, TOKEN=abcdefgh")
      assert_receive {:agentboard, {:step, ^id}}
      :ok = Desk.step(c.scope, :ran, "mix test", "password: 'abcdefgh'")
      assert [first, second] = Runs.log(c.sam, id)
      assert %{text: "Hm, TOKEN=abcdefgh"} = first
      assert %{details: "password: '[removed]'"} = second
      assert [%{kind: :ran}] = Runs.log(c.sam, id, after: first.id)
      assert [%{kind: :thinking}] = Runs.log(c.sam, id, only: :thinking)
      assert [%{kind: :ran}] = Runs.log(c.sam, id, only: :actions)
      assert [] = Runs.log(c.sam, "nonsense")

      :ok = Desk.step(c.scope, :ran, "x", String.duplicate("y", 60_000))
      assert String.length(List.last(Runs.log(c.sam, id)).details) == 50_001
    end

    test "of a space that someone can't read only says that it runs", c do
      :ok = Desk.step(c.scope, :thinking, "Hm")
      {:ok, _} = Desk.reserve(c.scope, 10)
      outsider = scope(person())

      assert [%{running?: true, hidden?: false, run: %{issue: %{}}, step: %{text: "Hm"}}] =
               Runs.agents(outsider)

      {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{access: :private})

      assert [%{running?: true, hidden?: true, run: nil, step: nil, spent: 0}] =
               Runs.agents(outsider)

      assert [] = Runs.log(outsider, c.agent.id)
      assert Runs.running(outsider) == 1
      assert {:error, :not_found} = Runs.stop(outsider, c.run.id)
      assert [%{hidden?: false, spent: 10}] = Runs.agents(c.sam)
      assert Runs.running(scope(agent())) == 0
    end

    test "shows the newest thing first", c do
      :ok = Runs.subscribe(c.sam)
      :ok = Desk.step(c.scope, :did, "First")
      # Something it handed in would wait for a review first.
      {:ok, _} = Desk.give_back(c.scope, "Not for me")
      assert_receive {:agentboard, :runs_changed}
      assert [%{running?: false, run: %{state: :finished}}] = Runs.agents(c.sam)
      issue(c.space)
      assert {run, scope} = next(c.space)
      :ok = Desk.step(scope, :did, "Second")
      assert [%{running?: true, run: %{id: id}, step: %{text: "Second"}}] = Runs.agents(c.sam)
      assert id == run.id
      assert [%{text: "First"}, %{text: "Second"}] = Runs.log(c.sam, c.agent.id)
    end
  end
end
