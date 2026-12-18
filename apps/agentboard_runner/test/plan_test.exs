defmodule AgentboardRunner.PlanTest do
  @moduledoc "Agents that plan, with a model that follows a script and everything else real."
  use Agentboard.DataCase
  import Agentboard.Fixtures
  import AgentboardRunner.FakeModel, only: [says: 1, uses: 1, results: 1]
  alias Agentboard.{Chats, Desk, Issues, Plans}
  alias AgentboardRunner.{FakeModel, Project, Sandbox, Worker}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    owner = owner(name: "sam")
    agent = agent(name: "ada", model: "a/model")
    space = space(owner, :open, [agent])
    home = Path.join(dir, "home")
    {:ok, box} = Sandbox.new(home: home)
    from = Path.join(dir, "shop")
    File.mkdir_p!(from)
    File.write!(Path.join(from, "shop.sh"), "echo open\n")

    for args <- [~w(init -q -b main), ~w(add -A), ~w(commit -q -m Start)] do
      who = ~w(-c user.name=Sam -c user.email=sam@example.invalid)
      {_, 0} = System.cmd("git", who ++ args, cd: from)
    end

    :ok = Project.add(home, space.prefix, from)
    %{sam: scope(owner), agent: agent, space: space, home: home, box: box}
  end

  defp script(answers), do: start_supervised!({FakeModel, answers})

  defp work(c) do
    {run, scope} = Desk.next(runner: "r", projects: [c.space.prefix], sandbox: true)
    Worker.run(run, scope, c.home, c.box)
    Repo.reload!(run)
  end

  defp names(request), do: Enum.map(request["tools"], & &1["function"]["name"])
  defp said(request), do: request["messages"] |> Enum.map_join("\n", &(&1["content"] || ""))

  test "an agent reads the project and proposes parts, and changes nothing", c do
    {:ok, issue} =
      Issues.create(c.sam, c.space.id, %{
        title: "A cart",
        kind: "feature",
        checklist: ["It adds up"]
      })

    {:ok, _} = Plans.ask(c.sam, issue.id, c.agent.id)

    script([
      fn request ->
        for tool <- ~w(read_file propose_split), do: assert(tool in names(request))

        for tool <- ~w(write_file hand_in approve ask tick show_changes),
            do: refute(tool in names(request))

        assert said(request) =~ "asked to split an issue"
        assert said(request) =~ "It adds up"
        uses([{"read_file", %{path: "shop.sh"}}, {"write_file", %{path: "a", text: "b"}}])
      end,
      fn request ->
        assert ["echo open\n" <> _, "You aren't allowed" <> _] = results(request)
        uses({"propose_split", %{why: "Two steps", issues: [%{title: "Alone"}]}})
      end,
      fn request ->
        assert ["One part isn't a split."] = results(request)
        issues = [%{title: "Cart"}, %{title: "Sum", after: [1], member: "sam"}]
        uses({"propose_split", %{why: "Two steps", issues: issues}})
      end
    ])

    assert %{kind: :plan, state: :finished} = work(c)
    assert [%{why: "Two steps", parts: [%{"title" => "Cart"}, _]} = plan] = Plans.waiting(c.sam)
    # Its copy is gone, and there is none for the issue.
    assert [] = Project.reviews(c.home)
    refute File.exists?(Path.join([c.home, "copies", issue.id]))

    # What has to be different is in the next one.
    {:ok, _} = Plans.again(c.sam, plan.id, plan.version, "Start with the sum")

    FakeModel.more([
      fn request ->
        assert said(request) =~ "Start with the sum"
        assert said(request) =~ "You made the plan before"
        uses({"propose_split", %{why: "Now", issues: [%{title: "Sum"}, %{title: "Cart"}]}})
      end
    ])

    assert %{state: :finished} = work(c)
    assert [%{parts: [%{"title" => "Sum"}, _]}] = Plans.waiting(c.sam)
  end

  test "whoever has an issue can propose to split it, and ticks what's done", c do
    {:ok, issue} =
      Issues.create(c.sam, c.space.id, %{title: "A cart", kind: "feature", checklist: ["One"]})

    script([
      fn request ->
        assert "tick" in names(request)
        uses([{"tick", %{item: "Two"}}, {"tick", %{item: "One"}}])
      end,
      fn request ->
        assert ["That isn't on the checklist" <> _, "Ticked."] = results(request)
        uses({"propose_split", %{why: "Much", issues: [%{title: "a"}, %{title: "b"}]}})
      end
    ])

    assert %{kind: :work, state: :finished} = work(c)
    assert {:ok, %{issue: issue, plan: plan}} = Issues.get(c.sam, c.space.id, issue.number)
    assert [%{"done" => true}] = issue.checklist
    assert plan.state == :open

    {:ok, _} = Plans.decline(c.sam, plan.id, plan.version, "It's small")

    FakeModel.more([
      fn request ->
        assert said(request) =~ "Do it in one piece"
        assert said(request) =~ "It's small"
        uses({"hand_in", %{summary: "Done"}})
      end
    ])

    work(c)
  end

  test "what someone talked about becomes issues, after a mistake was put right", c do
    {:ok, _} = Chats.post(c.sam, general(c.space).id, Ecto.UUID.generate(), "@ada write it down")

    script([
      uses({"propose_issues", %{why: "From the chat", issues: [%{title: ""}]}}),
      fn request ->
        assert ["Issue 1: the title is missing" <> _] = results(request)
        uses({"propose_issues", %{why: "From the chat", issues: [%{title: "A cart"}]}})
      end,
      fn request ->
        assert ["They will be shown" <> _] = results(request)
        says("Look at it below.")
      end
    ])

    assert %{kind: :answer, state: :finished} = run = work(c)
    assert {:ok, plans} = Plans.in_chat(c.sam, general(c.space).id)
    {:ok, [top], false} = Chats.recent(c.sam, general(c.space).id)
    {:ok, %{replies: [reply]}} = Chats.thread(c.sam, general(c.space).id, top.number)
    assert %{parts: [%{"title" => "A cart"}], run_id: id} = plans[reply.number]
    assert id == run.id
    assert reply.body["text"] == "Look at it below."
  end

  test "someone who never says anything in the chat gives up", c do
    {:ok, _} = Chats.post(c.sam, general(c.space).id, Ecto.UUID.generate(), "@ada write it down")
    script(List.duplicate(uses({"propose_issues", %{}}), 30))
    assert %{state: :failed} = work(c)
    # More often where it can read the project.
    assert length(FakeModel.asked()) == 20
    assert List.last(FakeModel.asked())["messages"] |> List.last() |> Map.get("content") =~ "now"
  end
end
