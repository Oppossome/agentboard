defmodule Agentboard.AccessTest do
  @moduledoc """
  Tries every function that takes a scope as someone without access. A new
  function has to be added here, or the first test fails.
  """
  use Agentboard.DataCase
  import Agentboard.Fixtures, except: [issue: 1, issue: 2]

  alias Agentboard.{
    Accounts,
    AgentRoles,
    Artifacts,
    Chats,
    Epics,
    Events,
    Handovers,
    Inbox,
    Issues,
    Knowledge,
    Meetings,
    Members,
    Notes,
    Notifications,
    Permissions,
    Plans,
    Questions,
    Runs,
    Spaces,
    Workflow,
    Workflows
  }

  alias Agentboard.Spaces.Role

  # These are for someone who isn't logged in yet, or hold no data.
  @without_scope [
    {Accounts, :log_in, 3},
    {Accounts, :scope_for_session, 1},
    {Accounts, :name_for_link, 1},
    {Accounts, :use_link, 2},
    {Accounts, :session_days, 0},
    {Accounts, :link_days, 0},
    # Only while nobody owns agentboard, with the token from the console. See accounts_test.exs.
    {Accounts, :owner?, 0},
    {Accounts, :setup_token, 0},
    {Accounts, :setup_token?, 1},
    {Accounts, :become_owner, 3},
    {Chats, :longest, 0},
    {Events, :page, 0},
    # Only puts in order what `read/1` gave.
    {Inbox, :items, 1},
    {Issues, :claim_days, 0},
    {Issues, :title_length, 0},
    # Only for the code around it: a list of words, without who asked.
    {Workflows, :required, 0},
    # Yes or no, for a warning in every page.
    {Runs, :runner?, 0},
    # Finds only the notices of whoever asks, see issues_test.exs.
    {Issues, :close_notice, 2}
  ]

  # The id of the space's own chat, or the same wrong id when there is no such space.
  defp chat(space) do
    with {:ok, id} <- Ecto.UUID.cast(space.id),
         %{id: chat} <- Repo.get_by(Chats.Chat, space_id: id, name: "General") do
      chat
    else
      _ -> space.id
    end
  end

  # An issue of the space, or again the same wrong id.
  defp issue(space) do
    with {:ok, id} <- Ecto.UUID.cast(space.id),
         true <- Repo.exists?(from s in Spaces.Space, where: s.id == ^id) do
      issue = %Issues.Issue{
        space_id: id,
        by_id: space.lead_id,
        number: 1,
        title: "Work",
        kind: :feature,
        stage: "ready",
        settings_version: 1
      }

      found = Repo.get_by(Issues.Issue, space_id: id, number: 1)
      (found || Repo.insert!(issue)).id
    else
      _ -> space.id
    end
  end

  # A question about that issue, for the lead.
  defp question(space) do
    case issue(space) do
      id when id == space.id ->
        id

      id ->
        agent = agent()

        Repo.insert!(%Issues.Question{
          space_id: space.id,
          issue_id: id,
          member_id: agent.id,
          to_id: space.lead_id,
          kind: :question,
          text: "Which?",
          options: ["This"]
        }).id
    end
  end

  # Something that agents learned there.
  defp note(space) do
    case issue(space) do
      id when id == space.id ->
        id

      _ ->
        note = %Notes.Note{
          role: "Engineer",
          space_id: space.id,
          text: "Look",
          member_id: space.lead_id
        }

        Repo.insert!(note).id
    end
  end

  # A meeting in the space, called by the lead, or again the same wrong id.
  defp meeting(space) do
    case issue(space) do
      id when id == space.id ->
        id

      _ ->
        agent = agent()

        meeting =
          Repo.insert!(%Meetings.Meeting{
            space_id: space.id,
            by_id: space.lead_id,
            chat_id: general(space).id,
            message_number: System.unique_integer([:positive]),
            title: "Colors",
            items: [%{"text" => "Which?"}],
            most: 12
          })

        for {id, n} <- [{space.lead_id, 0}, {agent.id, 1}],
            do:
              Repo.insert!(%Meetings.Seat{
                meeting_id: meeting.id,
                member_id: id,
                position: n,
                answer: :joined
              })

        meeting.id
    end
  end

  defp agenda(space),
    do: %{"title" => "Colors", "items" => ["Which?"], "members" => [space.lead_id]}

  # An epic of the space, and a plan for that issue, or again the same wrong id.
  defp epic(space) do
    case issue(space) do
      id when id == space.id ->
        id

      _ ->
        epic = %Issues.Epic{space_id: space.id, lead_id: space.lead_id, name: "Payments"}
        Repo.insert!(epic).id
    end
  end

  defp plan(space) do
    case issue(space) do
      id when id == space.id ->
        id

      id ->
        Repo.update_all(Issues.Plan, set: [state: :withdrawn])

        part = %{
          "title" => "One",
          "text" => "",
          "kind" => "feature",
          "priority" => "normal",
          "checklist" => [],
          "after" => [],
          "member" => nil
        }

        Repo.insert!(%Issues.Plan{
          space_id: space.id,
          issue_id: id,
          member_id: agent().id,
          to_id: space.lead_id,
          state: :open,
          parts: [part, part]
        }).id
    end
  end

  # An entry, a folder, a gap and an artifact of the space, or again the same wrong id.
  defp entry(space) do
    in_issue(space, fn id ->
      %Knowledge.Entry{
        title: "One",
        text: "Two",
        state: :accepted,
        by_id: space.lead_id,
        issue_id: id
      }
    end)
  end

  defp folder(space),
    do: in_issue(space, fn _ -> %Knowledge.Folder{path: "F#{System.unique_integer()}"} end)

  defp gap(space),
    do: in_issue(space, fn _ -> %Knowledge.Gap{question: "Why?", member_id: space.lead_id} end)

  defp artifact(space) do
    in_issue(space, fn id ->
      %Artifacts.Artifact{title: "Chart", version: 1, member_id: agent().id, issue_id: id}
    end)
  end

  defp in_issue(space, record) do
    case issue(space) do
      id when id == space.id -> id
      id -> Repo.insert!(%{record.(id) | space_id: space.id}).id
    end
  end

  # A run in the space, or again the same wrong id.
  defp run(space) do
    case issue(space) do
      id when id == space.id ->
        id

      id ->
        agent = agent()

        claim =
          Repo.insert!(%Issues.Claim{
            issue_id: id,
            member_id: agent.id,
            number: System.unique_integer([:positive]),
            ended_at: DateTime.utc_now()
          })

        run = %Runs.Run{
          member_id: agent.id,
          space_id: space.id,
          issue_id: id,
          claim_id: claim.id,
          model: "a/model",
          runner: "test",
          state: :running
        }

        Repo.insert!(run).id
    end
  end

  # How to call each function that is about one space.
  defp in_space do
    %{
      {Artifacts, :list, 2} => &Artifacts.list(&1, &2.id),
      {Artifacts, :removed, 2} => &Artifacts.removed(&1, &2.id),
      {Artifacts, :of_issue, 2} => &Artifacts.of_issue(&1, issue(&2)),
      {Artifacts, :in_chat, 2} => &Artifacts.in_chat(&1, chat(&2)),
      {Artifacts, :get, 2} => &Artifacts.get(&1, artifact(&2)),
      {Artifacts, :file, 4} => &Artifacts.file(&1, artifact(&2), 1, "index.html"),
      {Artifacts, :remove, 2} => &Artifacts.remove(&1, artifact(&2)),
      {Artifacts, :bring_back, 2} => &Artifacts.bring_back(&1, artifact(&2)),
      {Artifacts, :go_back, 4} => &Artifacts.go_back(&1, artifact(&2), 1, 1),
      {Knowledge, :list, 2} => &Knowledge.list(&1, &2.id),
      {Knowledge, :get, 2} => &Knowledge.get(&1, entry(&2)),
      {Knowledge, :search, 3} => &Knowledge.search(&1, &2.id, "one"),
      {Knowledge, :search, 4} => &Knowledge.search(&1, &2.id, "a", nil),
      {Knowledge, :about_issue, 2} => &Knowledge.about_issue(&1, issue(&2)),
      {Knowledge, :similar, 4} => &Knowledge.similar(&1, &2.id, "One", "Two"),
      {Knowledge, :similar, 5} => &Knowledge.similar(&1, &2.id, "One", "Two", nil),
      {Knowledge, :create, 3} => &Knowledge.create(&1, &2.id, %{title: "New", text: "Text"}),
      {Knowledge, :edit, 4} => &Knowledge.edit(&1, entry(&2), 1, %{title: "Newer"}),
      {Knowledge, :decide, 4} => &Knowledge.decide(&1, entry(&2), 1, :outdated),
      {Knowledge, :move, 3} => &Knowledge.move(&1, entry(&2), nil),
      {Knowledge, :add_folder, 3} => &Knowledge.add_folder(&1, &2.id, "New"),
      {Knowledge, :add_folder, 4} => &Knowledge.add_folder(&1, &2.id, "Newer", nil),
      {Knowledge, :rename_folder, 3} => &Knowledge.rename_folder(&1, folder(&2), "Other"),
      {Knowledge, :delete_folder, 2} => &Knowledge.delete_folder(&1, folder(&2)),
      {Knowledge, :close_gap, 2} => &Knowledge.close_gap(&1, gap(&2)),
      {Chats, :list, 2} => &Chats.list(&1, &2.id),
      {Chats, :create, 3} => &Chats.create(&1, &2.id, %{name: "New"}),
      {Chats, :get, 2} => &Chats.get(&1, chat(&2)),
      {Chats, :change, 3} => &Chats.change(&1, chat(&2), %{purpose: "New"}),
      {Chats, :archive, 2} => &Chats.archive(&1, chat(&2)),
      {Chats, :bring_back, 2} => &Chats.bring_back(&1, chat(&2)),
      {Chats, :recent, 2} => &Chats.recent(&1, chat(&2)),
      {Chats, :recent, 3} => &Chats.recent(&1, chat(&2), before: 9),
      {Chats, :since, 3} => &Chats.since(&1, chat(&2), 0),
      {Chats, :replies_since, 3} => &Chats.replies_since(&1, chat(&2), 0),
      {Chats, :post, 4} => &Chats.post(&1, chat(&2), Ecto.UUID.generate(), "Hello"),
      {Chats, :post, 5} => &Chats.post(&1, chat(&2), Ecto.UUID.generate(), "Hello", 1),
      {Chats, :post_about, 6} =>
        &Chats.post_about(&1, chat(&2), Ecto.UUID.generate(), "Hello", 1, meeting(&2)),
      {Chats, :speak_up, 5} => &Chats.speak_up(&1, chat(&2), Ecto.UUID.generate(), "Hello", nil),
      {Chats, :thread, 3} => &Chats.thread(&1, chat(&2), 1),
      {Chats, :threads, 3} => &Chats.threads(&1, chat(&2), [1]),
      {Chats, :seen, 3} => &Chats.seen(&1, chat(&2), 1),
      {Chats, :seen, 4} => &Chats.seen(&1, chat(&2), 1, [1]),
      {Epics, :list, 2} => &Epics.list(&1, &2.id),
      {Epics, :create, 3} => &Epics.create(&1, &2.id, %{name: "New"}),
      {Epics, :change, 3} => &Epics.change(&1, epic(&2), %{name: "Newer"}),
      {Epics, :finish, 2} => &Epics.finish(&1, epic(&2)),
      {Epics, :reopen, 2} => &Epics.reopen(&1, epic(&2)),
      {Plans, :get, 2} => &Plans.get(&1, plan(&2)),
      {Plans, :in_chat, 2} => &Plans.in_chat(&1, chat(&2)),
      {Plans, :roles, 2} => &Plans.roles(&1, &2.id),
      {Plans, :ask, 3} => &Plans.ask(&1, issue(&2), &2.lead_id),
      {Plans, :change, 4} => &Plans.change(&1, plan(&2), 1, {:member, 1, nil}),
      {Plans, :approve, 3} => &Plans.approve(&1, plan(&2), 1),
      {Plans, :decline, 3} => &Plans.decline(&1, plan(&2), 1),
      {Plans, :decline, 4} => &Plans.decline(&1, plan(&2), 1, "No"),
      {Plans, :again, 4} => &Plans.again(&1, plan(&2), 1, "Smaller"),
      {Events, :subscribe, 2} => &Events.subscribe(&1, &2.id),
      {Events, :since, 3} => &Events.since(&1, &2.id, 0),
      {Events, :recent, 2} => &Events.recent(&1, &2.id),
      {Events, :recent, 3} => &Events.recent(&1, &2.id, by: :person),
      {Events, :about, 3} => &Events.about(&1, &2.id, issue(&2)),
      {Events, :about, 4} => &Events.about(&1, &2.id, issue(&2), before: 9),
      {Handovers, :of_issue, 2} => &Handovers.of_issue(&1, issue(&2)),
      {Handovers, :stop, 2} => &Handovers.stop(&1, issue(&2)),
      {Issues, :board, 2} => &Issues.board(&1, &2.id),
      {Issues, :get, 3} => &(issue(&2) && Issues.get(&1, &2.id, 1)),
      {Issues, :create, 3} => &Issues.create(&1, &2.id, %{title: "New", kind: "chore"}),
      {Issues, :create_from_message, 3} => &Issues.create_from_message(&1, chat(&2), 1),
      {Issues, :from_messages, 2} => &Issues.from_messages(&1, chat(&2)),
      {Issues, :claim, 2} => &Issues.claim(&1, issue(&2)),
      {Issues, :give, 3} => &Issues.give(&1, issue(&2), &2.lead_id),
      {Issues, :renew, 2} => &Issues.renew(&1, issue(&2)),
      {Issues, :release, 2} => &Issues.release(&1, issue(&2)),
      {Issues, :result, 4} => &Issues.result(&1, issue(&2), 1, :passed),
      {Issues, :result, 5} => &Issues.result(&1, issue(&2), 1, :passed, nil),
      {Issues, :skip_review, 4} => &Issues.skip_review(&1, issue(&2), 1, "Why"),
      {Issues, :decide, 4} => &Issues.decide(&1, issue(&2), 1, :once_more),
      {Issues, :ask_someone, 3} => &Issues.ask_someone(&1, issue(&2), &2.lead_id),
      {Issues, :change_kind, 3} => &Issues.change_kind(&1, issue(&2), "data"),
      {Issues, :edit, 4} => &Issues.edit(&1, issue(&2), 0, %{priority: "high"}),
      {Issues, :tick, 4} => &Issues.tick(&1, issue(&2), "Nothing", true),
      {Issues, :wait_for, 4} => &Issues.wait_for(&1, issue(&2), issue(&2), true),
      {Issues, :drop, 3} => &Issues.drop(&1, issue(&2), "No"),
      {Issues, :write, 3} => &Issues.write(&1, issue(&2), "Hello"),
      {Issues, :workers, 2} => &Issues.workers(&1, &2.id),
      {Issues, :for_agents, 2} => &Issues.for_agents(&1, &2.id),
      {Meetings, :in_chat, 2} => &Meetings.in_chat(&1, chat(&2)),
      {Meetings, :in_thread, 3} => &Meetings.in_thread(&1, chat(&2), 1),
      {Meetings, :get, 2} => &Meetings.get(&1, meeting(&2)),
      {Meetings, :able, 2} => &Meetings.able(&1, &2.id),
      {Meetings, :call, 3} => &Meetings.call(&1, &2.id, agenda(&2)),
      {Meetings, :answer, 3} => &Meetings.answer(&1, meeting(&2), :joined),
      {Meetings, :settle, 4} => &Meetings.settle(&1, meeting(&2), 1, "Blue"),
      {Meetings, :finish, 2} => &Meetings.finish(&1, meeting(&2)),
      {Meetings, :close, 2} => &Meetings.close(&1, meeting(&2)),
      {Meetings, :writers, 2} => &Meetings.writers(&1, &2.id),
      {Meetings, :make_issues, 3} => &Meetings.make_issues(&1, meeting(&2), &2.lead_id),
      {Questions, :able, 2} => &Questions.able(&1, &2.id),
      {Questions, :agents, 2} => &Questions.agents(&1, question(&2)),
      {Questions, :ask, 4} => &Questions.ask(&1, {:issue, issue(&2)}, &2.lead_id, "Why?"),
      {Questions, :close, 2} => &Questions.close(&1, question(&2)),
      {Questions, :in_chat, 2} => &Questions.in_chat(&1, chat(&2)),
      {Questions, :between_agents, 2} => &Questions.between_agents(&1, &2.id),
      {Questions, :people, 2} => &Questions.people(&1, question(&2)),
      {Questions, :answer, 3} => &Questions.answer(&1, question(&2), {:option, 1}),
      {Questions, :give, 3} => &Questions.give(&1, question(&2), &2.lead_id),
      {Runs, :readiness, 2} => &Runs.readiness(&1, &2.id),
      {Runs, :stop, 2} => &Runs.stop(&1, run(&2)),
      {Workflows, :get, 2} => &Workflows.get(&1, &2.id),
      {Workflows, :save, 4} => &Workflows.save(&1, &2.id, 1, Workflow.ready_made("No review")),
      {Workflows, :save, 5} =>
        &Workflows.save(&1, &2.id, 1, Workflow.ready_made("No review"), "build"),
      {Workflows, :use_ready_made, 4} => &Workflows.use_ready_made(&1, &2.id, 1, "No review"),
      {Spaces, :get, 2} => &Spaces.get(&1, &2.id),
      {Spaces, :members, 2} => &Spaces.members(&1, &2.id),
      {Spaces, :settings, 2} => &Spaces.settings(&1, &2.id),
      {Spaces, :join, 2} => &Spaces.join(&1, &2.id),
      {Spaces, :ask_to_join, 2} => &Spaces.ask_to_join(&1, &2.id),
      {Spaces, :let_in, 3} => &Spaces.let_in(&1, &2.id, &2.lead_id),
      {Spaces, :bring_in, 3} => &Spaces.bring_in(&1, &2.id, &2.lead_id),
      {Spaces, :remove, 3} => &Spaces.remove(&1, &2.id, &2.lead_id),
      {Spaces, :give_role, 4} => &Spaces.give_role(&1, &2.id, &2.lead_id, "maintainer"),
      {Spaces, :roles, 2} => &Spaces.roles(&1, &2.id),
      {Spaces, :add_role, 3} => &Spaces.add_role(&1, &2.id, %{name: "New"}),
      {Spaces, :add_role, 4} => &Spaces.add_role(&1, &2.id, %{name: "Newer"}, nil),
      {Spaces, :rename_role, 4} => &Spaces.rename_role(&1, &2.id, "member", %{name: "All"}),
      {Spaces, :allow_role, 5} =>
        &Spaces.allow_role(&1, &2.id, "member", "change_settings", true),
      {Spaces, :delete_role, 3} => &Spaces.delete_role(&1, &2.id, "maintainer"),
      {Spaces, :leave, 2} => &Spaces.leave(&1, &2.id),
      {Spaces, :agent_roles, 2} => &Spaces.agent_roles(&1, &2.id),
      {Spaces, :let_in_role, 3} => &Spaces.let_in_role(&1, &2.id, "Designer"),
      {Spaces, :limit_role, 4} => &Spaces.limit_role(&1, &2.id, "Designer", 1),
      {Spaces, :remove_agent_role, 3} => &Spaces.remove_agent_role(&1, &2.id, "Designer"),
      {Notes, :teach, 4} => &Notes.teach(&1, &2.id, "Engineer", "Look twice"),
      {Notes, :correct, 4} => &Notes.correct(&1, note(&2), "Look once", 0),
      {Notes, :restore, 3} => &Notes.restore(&1, note(&2), 0),
      {Notes, :forget, 2} => &Notes.forget(&1, note(&2)),
      {Notes, :share, 2} => &Notes.share(&1, note(&2)),
      {Spaces, :hand_over, 3} => &Spaces.hand_over(&1, &2.id, &2.lead_id),
      {Spaces, :change_settings, 3} => &Spaces.change_settings(&1, &2.id, %{access: :open})
    }
  end

  # And those about the organisation, with who has no access and what they get.
  defp in_organisation(member) do
    %{
      {Members, :add_person, 2} => &Members.add_person(&1, %{name: "new"}),
      {Members, :allow, 4} => &Members.allow(&1, member.id, "skip_required_review", true),
      {AgentRoles, :add, 2} => &AgentRoles.add(&1, %{name: "New"}),
      {AgentRoles, :allow, 4} => &AgentRoles.allow(&1, "Engineer", "files", true),
      {AgentRoles, :change, 3} => &AgentRoles.change(&1, "Engineer", %{about: "Mine"}),
      {Accounts, :make_link, 2} => &Accounts.make_link(&1, member.id),
      {Accounts, :close, 2} => &Accounts.close(&1, member.id),
      {Accounts, :change_password, 3} =>
        &Accounts.change_password(&1, password(), "another long password"),
      {Accounts, :log_out, 1} => &Accounts.log_out/1,
      {Spaces, :create, 2} => &Spaces.create(&1, %{name: "New"}),
      {Workflows, :require_person, 3} => &Workflows.require_person(&1, "data", true),
      {Events, :subscribe, 1} => &Events.subscribe/1,
      {Notifications, :get, 1} => &Notifications.get/1,
      {Notifications, :change, 2} => &Notifications.change(&1, %{"show" => true}),
      {Notifications, :turn_on, 2} => &Notifications.turn_on(&1, %{}),
      {Notifications, :turn_off, 2} => &Notifications.turn_off(&1, "https://push.example.com"),
      {Runs, :subscribe, 1} => &Runs.subscribe/1,
      {Runs, :follow, 1} => &Runs.follow/1,
      # Everyone can look at a role. What an agent remembers is tried in notes_test.exs.
      {AgentRoles, :get, 2} => &AgentRoles.get(&1, "Engineer"),
      {Notes, :list, 2} => &Notes.list(&1, "Engineer")
    }
  end

  defp lists do
    %{
      {Handovers, :tree, 1} => &Handovers.tree/1,
      {Handovers, :free, 1} => &Handovers.free/1,
      {Inbox, :read, 1} =>
        &(Inbox.read(&1)
          |> Tuple.to_list()
          |> Enum.flat_map(fn m -> Map.values(m) end)
          |> Enum.concat()),
      {Issues, :waiting, 1} => &Issues.waiting/1,
      {Issues, :notices, 1} => &Issues.notices/1,
      {Plans, :waiting, 1} => &Plans.waiting/1,
      {Issues, :passed_on, 1} => &Issues.passed_on/1,
      {Knowledge, :waiting, 1} => &Knowledge.waiting/1,
      {Meetings, :waiting, 1} => &Meetings.waiting/1,
      {Questions, :asked, 1} => &Questions.asked/1,
      {Questions, :waiting, 1} => &Questions.waiting/1,
      {Chats, :unread, 1} => &Chats.unread/1,
      {Chats, :mentions, 1} => &Chats.mentions/1,
      {AgentRoles, :list, 1} => &AgentRoles.list/1,
      {AgentRoles, :now, 1} => &(&1 |> AgentRoles.now() |> Map.to_list()),
      {AgentRoles, :places, 2} => &AgentRoles.places(&1, "Engineer"),
      {Notes, :spaces, 2} => &Notes.spaces(&1, "Engineer"),
      {Members, :list, 1} => &Members.list/1,
      {Runs, :agents, 1} => &Runs.agents/1,
      {Runs, :log, 2} => &Runs.log(&1, Ecto.UUID.generate()),
      {Runs, :log, 3} => &Runs.log(&1, Ecto.UUID.generate(), only: :thinking),
      {Spaces, :list, 1} => &Spaces.list/1,
      {Spaces, :mine, 1} => &Spaces.mine/1,
      {Spaces, :requests, 1} => &Spaces.requests/1
    }
  end

  test "every public function is tried here" do
    public =
      for module <- [
            Accounts,
            AgentRoles,
            Artifacts,
            Chats,
            Epics,
            Events,
            Handovers,
            Inbox,
            Issues,
            Knowledge,
            Meetings,
            Members,
            Notes,
            Notifications,
            Plans,
            Questions,
            Runs,
            Spaces,
            Workflows
          ],
          {name, arity} <- module.__info__(:functions),
          do: {module, name, arity}

    tried =
      Enum.concat([
        @without_scope,
        # A number, see runs_test.exs.
        [{Runs, :running, 1}],
        Map.keys(in_space()),
        Map.keys(in_organisation(%{id: nil})),
        Map.keys(lists())
      ])

    assert Enum.sort(public) == Enum.sort(tried)
  end

  test "without logging in there is nothing" do
    owner = owner()
    space = space(owner, :open)

    for {_, call} <- in_organisation(owner), do: assert({:error, :forbidden} = call.(nil))
    for {_, call} <- lists(), do: assert([] = call.(nil))
    assert 0 = Runs.running(nil)

    for {_, call} <- in_space(), do: assert({:error, :forbidden} = call.(nil, space))
  end

  test "a private space looks the same as one that doesn't exist, also for the owner" do
    space = space(person(), :private)
    missing = %{space | id: Ecto.UUID.generate()}
    nonsense = %{space | id: "nonsense"}

    for outsider <- [person(), owner(), agent()], {_, call} <- in_space() do
      assert {:error, :not_found} = call.(scope(outsider), space)
      assert {:error, :not_found} = call.(scope(outsider), missing)
      assert {:error, :not_found} = call.(scope(outsider), nonsense)
    end

    assert [] =
             Repo.all(
               from sm in "space_members", where: sm.member_id != ^dump(space.lead_id), select: 1
             )
  end

  test "a space by request shows its name, and nothing else" do
    space = space(person(), :by_request)
    outsider = scope(person())

    assert [%{name: "A space", mine: false}] = Spaces.list(outsider)

    for {{_, name, _}, call} <- in_space(),
        name != :ask_to_join,
        do: assert({:error, :forbidden} = call.(outsider, space))
  end

  test "an open space can be read, but only its lead changes it" do
    space = space(person(), :open)
    outsider = scope(person())

    for {{_, name, _}, call} <- in_space(),
        name in [
          :let_in,
          :bring_in,
          :let_in_role,
          :limit_role,
          :remove_agent_role,
          :teach,
          :correct,
          :restore,
          :forget,
          :share,
          :remove,
          :change_settings,
          :leave,
          :hand_over,
          :give_role,
          :add_role,
          :rename_role,
          :allow_role,
          :delete_role,
          :skip_review,
          :post,
          :speak_up,
          :able,
          :call,
          :say,
          :settle,
          :close,
          :seen,
          :create,
          :change,
          :archive,
          :bring_back,
          :create_from_message,
          :claim,
          :give,
          :stop,
          :renew,
          :release,
          :result,
          :decide,
          :ask_someone,
          :answer,
          :change_kind,
          :edit,
          :tick,
          :wait_for,
          :drop,
          :write,
          :finish,
          :reopen,
          :ask,
          :approve,
          :decline,
          :again,
          :similar,
          :move,
          :add_folder,
          :rename_folder,
          :delete_folder,
          :close_gap,
          :removed,
          :go_back,
          :save,
          :use_ready_made
        ],
        do: assert({:error, :forbidden} = call.(outsider, space))

    assert {:ok, _} = Spaces.get(outsider, space.id)
    assert {:ok, [_]} = Events.recent(outsider, space.id)
    assert {:ok, [], false} = Chats.recent(outsider, chat(space))
  end

  test "an agent only knows its own spaces, and never changes who is in them" do
    agent = agent()
    space(person(), :open)
    space(person(), :by_request)
    space = space(person(), :open, [agent])

    assert [%{id: id}] = Spaces.list(scope(agent))
    assert id == space.id

    assert Enum.sort(Enum.map(Members.list(scope(agent)), & &1.id)) ==
             Enum.sort([agent.id, space.lead_id])

    assert {:ok, _} = Events.recent(scope(agent), space.id)

    for {{module, name, _}, call} <- in_space(),
        # Adding work is fine, changing the space is not.
        {module, name} not in [
          {Issues, :create},
          {Epics, :create},
          {Epics, :change},
          {Knowledge, :create}
        ],
        name in [
          :join,
          :ask_to_join,
          :let_in,
          :bring_in,
          :let_in_role,
          :limit_role,
          :remove_agent_role,
          :teach,
          :correct,
          :restore,
          :forget,
          :share,
          :remove,
          :change_settings,
          :leave,
          :hand_over,
          :give_role,
          :add_role,
          :rename_role,
          :allow_role,
          :delete_role,
          :skip_review,
          :create,
          :change,
          :archive,
          :bring_back,
          :decide,
          :ask_someone,
          :answer,
          :call,
          :say,
          :settle,
          :drop,
          :ask,
          :approve,
          :decline,
          :again,
          :save,
          :removed,
          :go_back,
          :use_ready_made
        ],
        do: assert({:error, :forbidden} = call.(scope(agent), space))

    for {{_, name, _}, call} <- in_organisation(agent),
        name not in [:subscribe, :follow, :get, :list],
        do: assert({:error, :forbidden} = call.(scope(agent)))
  end

  test "only the owner adds members and makes links" do
    member = person()
    calls = in_organisation(member)

    for key <- [
          {Members, :add_person, 2},
          {Members, :allow, 4},
          {AgentRoles, :add, 2},
          {AgentRoles, :allow, 4},
          {AgentRoles, :change, 3},
          {Accounts, :make_link, 2},
          {Accounts, :close, 2},
          {Workflows, :require_person, 3}
        ],
        do: assert({:error, :forbidden} = calls[key].(scope(member)))
  end

  test "lists don't give away a private space" do
    insider = person(name: "insider")
    space(insider, :private)
    outsider = scope(person())

    assert [] = Spaces.list(outsider)
    assert [] = Spaces.mine(outsider)
    assert [] = Spaces.requests(outsider)
    assert %{spaces: []} = Enum.find(Members.list(outsider), &(&1.name == "insider"))

    # Nor does another space that the insider is in.
    open = space(insider, :open)
    assert {:ok, [%{spaces: []}]} = Spaces.members(outsider, open.id)
    assert {:ok, [%{spaces: [_]}]} = Spaces.members(scope(insider), open.id)
  end

  test "access ends at once when someone is removed" do
    [lead, member] = [person(), person()]
    space = space(lead, :private, [member])
    assert {:ok, _} = Spaces.get(scope(member), space.id)

    {:ok, _} = Spaces.remove(scope(lead), space.id, member.id)
    for {_, call} <- in_space(), do: assert({:error, :not_found} = call.(scope(member), space))
  end

  # What each function needs, for someone who is in the space. Those that aren't here are
  # for everyone in it.
  @needs %{
    work: ~w(create_issue create_from_message claim give renew change_kind write answer
             edit tick wait_for drop finish reopen change_plan ask approve decline again
             able meeting_settle meeting_make_issues)a,
    take_back: ~w(stop)a,
    post: ~w(post post_about similar knowledge_create knowledge_edit move add_folder
             rename_folder delete_folder close_gap teach correct restore forget share)a,
    call_meetings: ~w(meeting_call meeting_able)a,
    review: ~w(decide ask_someone)a,
    arrange_chats: ~w(create change archive bring_back)a,
    manage_members: ~w(let_in bring_in remove let_in_role limit_role remove_agent_role)a,
    manage_roles: ~w(give_role add_role rename_role allow_role delete_role)a,
    change_workflow: ~w(save use_ready_made)a,
    change_settings: ~w(change_settings)a,
    keep_knowledge: ~w(knowledge_decide)a,
    manage_artifacts: ~w(removed artifact_remove artifact_bring_back go_back)a,
    skip_review: ~w(skip_review)a,
    # Only the lead, whatever a role says.
    nobody: ~w(hand_over)a
  }

  test "an agent role never allows what agents never do" do
    never =
      ~w(manage_members manage_roles change_workflow change_settings skip_review keep_knowledge
         manage_artifacts)a

    can = Permissions.agent() ++ Permissions.agent_role()
    assert can -- never == can
    # Not even if it got into the database, which refuses it.
    Repo.query!("ALTER TABLE agent_roles DROP CONSTRAINT agents_never_get_these")
    agent = agent()
    space = space(person(), :open, [agent])
    role("Engineer", allows: Enum.map(never, &to_string/1), asks: [])
    assert Agentboard.Policy.permissions(agent, space) == Permissions.agent()
    for p <- never, do: refute(Repo.exists?(Agentboard.Policy.agents_who(space, p)))
  end

  test "a role allows exactly what its permissions say, for people and agents alike" do
    all =
      for(p <- Permissions.space(), do: {:person, p}) ++
        for p <- Permissions.agent_role(), do: {:agent, p}

    for {kind, permission} <- all do
      member = if kind == :person, do: person(), else: agent()
      space = space(person(), :open, [member])
      name = to_string(permission)

      if kind == :agent do
        role("Engineer", allows: [name], model: "a/model")
      else
        Repo.insert!(%Role{space_id: space.id, key: name, name: name, permissions: [name]})

        Repo.update_all(from(sm in "space_people", where: sm.member_id == ^dump(member.id)),
          set: [role: name]
        )
      end

      has = if kind == :agent, do: [permission | Permissions.agent()], else: [permission]

      for {{module, name, _}, call} <- in_space(), name != :leave do
        name =
          if {module, name} in [{Issues, :create}, {Epics, :create}],
            do: :create_issue,
            else: name

        name = if module in [Epics, Plans] and name == :change, do: :change_plan, else: name
        # Only a person lets someone else answer.
        name = if {module, name} == {Questions, :give}, do: :answer, else: name
        # A meeting has rules of its own for some of these words.
        words = ~w(create edit decide)a
        name = if module == Knowledge and name in words, do: :"knowledge_#{name}", else: name

        name =
          if module == Artifacts and name in ~w(remove bring_back)a,
            do: :"artifact_#{name}",
            else: name

        name = if module == Meetings, do: :"meeting_#{name}", else: name
        needs = Enum.find_value(@needs, fn {need, names} -> name in names && need end)

        # Agents don't change what others remember, except through the Desk.
        allowed? = needs in has and not (module == Notes and kind == :agent)

        answer = call.(scope(member), space)

        cond do
          needs != nil and not allowed? ->
            assert {name, permission, answer} == {name, permission, {:error, :forbidden}}

          # These ask for more than the permission, such as who has the issue.
          name in ~w(knowledge_edit speak_up close meeting_close meeting_call meeting_settle meeting_finish meeting_answer meeting_make_issues change_plan drop ask approve decline again stop renew release result answer decide ask_someone skip_review give_role remove_agent_role limit_role restore rename_role allow_role delete_role remove archive bring_back join ask_to_join)a ->
            :ok

          true ->
            refute {name, permission, answer} == {name, permission, {:error, :forbidden}}
        end
      end
    end
  end

  test "a space starts with three roles, and the lead's has every permission" do
    lead = person()
    {:ok, roles} = Spaces.roles(scope(lead), space(lead).id)
    roles = Map.new(roles, &{&1.key, &1.permissions})
    assert Map.keys(roles) == ~w(lead maintainer member)
    assert roles["lead"] == Permissions.space()
    assert roles["lead"] -- roles["maintainer"] == [:manage_roles]
    assert roles["member"] == ~w(work post review call_meetings arrange_chats)a
  end

  defp dump(id), do: Ecto.UUID.dump!(id)
end
