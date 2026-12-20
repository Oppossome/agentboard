defmodule AgentboardRunner.BesideTest do
  @moduledoc """
  Agents that are asked, that meet and that speak up, with models that follow a script and
  everything else real.
  """
  use Agentboard.DataCase
  import Agentboard.Fixtures
  import AgentboardRunner.FakeModel, only: [uses: 1, results: 1]
  alias Agentboard.{Chats, Desk, Issues, Meetings, Questions, Workflows}
  alias AgentboardRunner.{FakeModel, Project, Sandbox, Worker}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    owner = owner(name: "sam")
    ada = agent(name: "ada", model: "a/model")
    rex = agent(name: "rex", model: "a/model", job: "Reviewer")
    space = space(owner, :open, [ada, rex])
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
    %{sam: scope(owner), ada: ada, rex: rex, space: space, home: home, box: box}
  end

  defp use_workflow(c, name) do
    {:ok, %{version: version}} = Workflows.get(c.sam, c.space.id)
    {:ok, _} = Workflows.use_ready_made(c.sam, c.space.id, version, name)
  end

  defp script(answers), do: start_supervised!({FakeModel, answers})

  # One run, and whose it was.
  defp step(c, box \\ :same) do
    box = if box == :same, do: c.box, else: box

    case Desk.next(runner: "r", projects: [c.space.prefix], sandbox: box != nil) do
      nil ->
        nil

      {run, scope} ->
        Worker.run(run, scope, c.home, box)
        run = Repo.reload!(run)
        {run.kind, if(run.member_id == c.ada.id, do: :ada, else: :rex), run.state}
    end
  end

  defp names(request), do: Enum.map(request["tools"], & &1["function"]["name"])
  defp said(request), do: request["messages"] |> Enum.map_join("\n", &(&1["content"] || ""))

  defp tools(request, yes, no) do
    for tool <- yes, do: assert(tool in names(request))
    for tool <- no, do: refute(tool in names(request))
  end

  test "whoever did the work is asked about it, and sees what was handed in", c do
    use_workflow(c, "Build and review")
    issue = issue(c.space)

    script([
      uses([
        {"write_file", %{path: "shop.sh", text: "echo closed\n"}},
        {"hand_in", %{summary: "Done"}}
      ]),
      # Ada gets what it handed in, and changes nothing.
      fn request ->
        tools(request, ~w(read_file show_changes answer leave_to_a_person), ~w(
          write_file run hand_in approve ask call_meeting tick
        ))

        assert said(request) =~ "Why closed?"

        uses([
          {"read_file", %{path: "shop.sh"}},
          {"show_changes", %{}},
          {"hand_in", %{summary: ""}}
        ])
      end,
      fn request ->
        assert ["echo closed" <> _, changes, "You aren't allowed" <> _] = results(request)
        assert changes =~ "+echo closed"
        uses({"answer", %{text: "The shop closes at night"}})
      end,
      fn request ->
        assert said(request) =~ "The shop closes at night"
        assert said(request) =~ "neither does an answer or a meeting"
        uses({"approve", %{summary: "Fine"}})
      end
    ])

    assert {:work, :ada, :finished} = step(c)
    {:ok, _} = Questions.ask(c.sam, {:issue, issue.id}, c.ada.id, "Why closed?")
    assert {:advise, :ada, :finished} = step(c)
    assert {:review, :rex, :finished} = step(c)
    assert Project.reviews(c.home) == []
  end

  test "agents settle something in a meeting, and the work goes on with it", c do
    issue = issue(c.space)

    script([
      fn request ->
        tools(request, ~w(call_meeting ask hand_in), ~w(speak agree speak_up))
        meeting = %{title: "Opening", why: "Two ways", agenda: ["Open or closed?"]}
        uses({"call_meeting", Map.put(meeting, :with, ["Nobody"])})
      end,
      fn request ->
        assert ["That didn't work: there is nobody called nobody" <> _] = results(request)
        meeting = %{title: "Opening", why: "Two ways", agenda: ["Open or closed?"]}
        uses({"call_meeting", Map.put(meeting, :with, ["rex"])})
      end,
      fn request ->
        tools(
          request,
          ~w(speak propose_result let_a_person_decide read_file),
          ~w(hand_in write_file ask call_meeting answer show_changes)
        )

        assert said(request) =~ "Open or closed?"
        uses({"propose_result", %{result: "Open"}})
      end,
      fn request ->
        assert said(request) =~ "turns_left"
        assert said(request) =~ "The shop is closed"
        uses({"agree", %{}})
      end,
      fn _ -> uses({"agree", %{}}) end,
      fn request ->
        assert said(request) =~ "There was a meeting about it"
        assert said(request) =~ "Open or closed?"
        uses([{"write_file", %{path: "a", text: "b"}}, {"hand_in", %{summary: "Open"}}])
      end
    ])

    assert {:work, :ada, :finished} = step(c)
    assert {:turn, :ada, :finished} = step(c)
    {:ok, [%{message_number: at}]} = Meetings.in_chat(c.sam, general(c.space).id)
    id = Ecto.UUID.generate()
    {:ok, _} = Chats.post(c.sam, general(c.space).id, id, "The shop is closed", at)
    # They think again, so Rex has to agree with what is proposed, and Ada too.
    assert {:turn, :rex, :finished} = step(c)
    assert {:turn, :ada, :finished} = step(c)
    assert {:work, :ada, :finished} = step(c)
    {:ok, %{issue: %{meetings: [meeting]}}} = Issues.get(c.sam, c.space.id, issue.number)
    assert {:ok, %{meeting: %{state: :ended, items: [item]}}} = Meetings.get(c.sam, meeting.id)
    assert %{"result" => "Open"} = item
  end

  test "without a sandbox an agent still says what it knows, but looks nothing up", c do
    issue = issue(c.space)
    {:ok, _} = Issues.claim(c.sam, issue.id)
    {:ok, _} = Questions.ask(c.sam, {:issue, issue.id}, c.rex.id, "How long?")

    script([
      fn request ->
        tools(request, ~w(answer), ~w(read_file run))
        assert said(request) =~ "can't look at the project"
        uses({"answer", %{text: "A day, I think"}})
      end
    ])

    assert {:advise, :rex, :finished} = step(c, nil)
    assert [%{answer: "A day, I think"}] = Questions.asked(c.sam)
  end

  test "an agent speaks up or stays silent", c do
    chat = general(c.space)
    {:ok, _} = Chats.change(c.sam, chat.id, %{speak_up: true})
    {:ok, _} = Chats.post(c.sam, chat.id, Ecto.UUID.generate(), "Is the shop open?")
    at = DateTime.add(DateTime.utc_now(), -5, :minute)
    # Events never change, so only the test can make one older.
    Repo.query!("SET LOCAL session_replication_role = replica")
    Repo.update_all(from(e in "events", where: e.kind == "message.posted"), set: [at: at])
    Repo.query!("SET LOCAL session_replication_role = origin")

    silent = fn request ->
      tools(request, ~w(speak_up stay_silent read_file), ~w(ask answer write_file call_meeting))
      uses({"stay_silent", %{}})
    end

    script([silent, uses({"speak_up", %{text: "It is, see shop.sh"}})])
    assert {:listen, _, :finished} = step(c)
    assert {:listen, _, :finished} = step(c)
    assert nil == step(c)
    {:ok, messages, _} = Chats.recent(c.sam, chat.id)
    assert {_, [reply]} = thread(c.sam, chat.id, List.last(messages).number)
    assert reply.body["text"] == "It is, see shop.sh"
  end
end
