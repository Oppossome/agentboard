defmodule Agentboard.NotificationsTest do
  use Agentboard.DataCase
  use Oban.Testing, repo: Agentboard.Repo
  import Agentboard.Fixtures
  alias Agentboard.{Accounts, Chats, Issues, Meetings, Notifications, Questions, Spaces}
  alias Agentboard.Notifications.Choices

  setup do
    before = Application.fetch_env!(:agentboard, :notifier)
    Application.put_env(:agentboard, :notifier, Agentboard.FakeSender)
    on_exit(fn -> Application.put_env(:agentboard, :notifier, before) end)

    [sam, dana] = [person(name: "sam"), person(name: "dana")]
    space = space(sam, :private, [dana])
    %{sam: logged_in(sam), dana: scope(dana), space: space, chat: general(space)}
  end

  defp logged_in(member) do
    {:ok, token} = Accounts.log_in(member.name, password(), "1.2.3.4")
    Accounts.scope_for_session(token)
  end

  defp browser(name, more \\ %{}) do
    {public, _} = :crypto.generate_key(:ecdh, :secp256r1)

    Map.merge(
      %{
        "endpoint" => "https://push.example.com/#{name}",
        "p256dh" => Base.url_encode64(public, padding: false),
        "auth" => Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false),
        "zone" => "Europe/Berlin"
      },
      more
    )
  end

  defp on(scope, name \\ "one"), do: {:ok, :on} = Notifications.turn_on(scope, browser(name))

  # Does what would happen in the next minute.
  defp soon do
    in_a_minute = DateTime.add(DateTime.utc_now(), 60)
    result = Oban.drain_queue(queue: :push, with_scheduled: in_a_minute, with_recursion: true)
    assert result.failure == 0
  end

  # And what waits for the end of the quiet hours, without waiting.
  defp in_the_morning(scope) do
    Repo.update_all(Choices, set: [quiet_from: nil, quiet_to: nil])
    [job] = for j <- all_enqueued(queue: :push), j.args["quiet"], do: j
    assert DateTime.compare(job.scheduled_at, DateTime.utc_now()) == :gt
    assert job.args["member"] == scope.member.id
    Oban.drain_queue(queue: :push, with_scheduled: true, with_recursion: true)
  end

  # Hours that are quiet at this moment, whenever the test runs.
  defp quiet_now(scope) do
    now = DateTime.utc_now()
    from = now |> DateTime.add(-2, :hour) |> DateTime.to_time() |> Time.truncate(:second)
    to = now |> DateTime.add(2, :hour) |> DateTime.to_time() |> Time.truncate(:second)
    attrs = %{"quiet_from" => from, "quiet_to" => to, "zone" => "UTC"}
    {:ok, _} = Notifications.change(scope, attrs)
  end

  defp ask(c, text) do
    {:ok, question} =
      Questions.ask(c.dana, {:issue, issue(c.space).id}, c.sam.member.id, text)

    question
  end

  defp mention(c),
    do: {:ok, _} = Chats.post(c.dana, c.chat.id, Ecto.UUID.generate(), "Look, @sam")

  defp meet(c, title) do
    attrs = %{"title" => title, "items" => ["Which?"], "members" => [c.sam.member.id]}
    {:ok, meeting} = Meetings.call(c.dana, c.space.id, attrs)
    meeting
  end

  describe "what is sent" do
    test "a meeting that starts, once", c do
      on(c.sam)
      meet(c, "Colors")
      soon()
      assert_received {:push, "https://push.example.com/one", [:meeting], push}
      assert push.still == Enum.map(push.items, & &1.tag)

      ask(c, "Anything else?")
      soon()
      refute_received {:push, _, _, _}
    end

    test "work that can't go on without them", c do
      on(c.sam)
      agent = agent()
      {:ok, _} = Spaces.bring_in(c.sam, c.space.id, agent.id)
      issue = issue(c.space)

      Repo.insert!(%Issues.Question{
        space_id: c.space.id,
        issue_id: issue.id,
        member_id: agent.id,
        to_id: c.sam.member.id,
        kind: :command,
        text: "",
        words: ["ls"]
      })

      {:ok, _} = Issues.write(c.dana, issue.id, "Hello")
      soon()
      assert_received {:push, _, [:question], _}
    end

    test "nothing that is gone again by then", c do
      on(c.sam)
      meeting = meet(c, "Colors")
      {:ok, _} = Meetings.answer(c.sam, meeting.id, :minutes)
      soon()
      refute_received {:push, _, _, _}
    end

    test "something that comes back to them, once more", c do
      omar = person(name: "omar")
      {:ok, _} = Spaces.bring_in(c.sam, c.space.id, omar.id)
      on(c.sam)
      question = hold(c)
      soon()
      assert_received {:push, _, [:question], _}

      {:ok, _} = Questions.give(c.sam, question.id, omar.id)
      soon()
      {:ok, _} = Questions.give(scope(omar), question.id, c.sam.member.id)
      soon()
      assert_received {:push, _, [:question], _}
      refute_received {:push, _, _, _}
    end

    test "nothing that was answered while the push service couldn't be reached", c do
      on(c.sam)
      meeting = meet(c, "Colors")
      Process.put(:push_answer, {:error, "Down"})
      in_a_minute = DateTime.add(DateTime.utc_now(), 60)
      Oban.drain_queue(queue: :push, with_scheduled: in_a_minute)
      Oban.drain_queue(queue: :push)
      assert_received {:push, _, [:meeting], _}

      {:ok, _} = Meetings.answer(c.sam, meeting.id, :minutes)
      Process.put(:push_answer, :ok)
      Oban.drain_queue(queue: :push, with_scheduled: true, with_recursion: true)
      refute_received {:push, _, _, _}
    end

    test "only what they chose, and nothing old after they change their mind", c do
      on(c.sam)
      mention(c)
      soon()
      refute_received {:push, _, _, _}

      {:ok, %{mention: true, hold: true}} = Notifications.change(c.sam, %{"mention" => "true"})
      soon()
      refute_received {:push, _, _, _}

      mention(c)
      soon()
      assert_received {:push, _, [:mention], _}
      refute_received {:push, _, _, _}
    end

    test "not what was there when they turned it on", c do
      meet(c, "Before")
      on(c.sam)
      meet(c, "After")
      soon()
      assert_received {:push, _, [:meeting], %{items: [%{about: %{title: "After"}}]}}
      refute_received {:push, _, _, _}
    end

    test "many at once as one, to each browser", c do
      on(c.sam, "one")
      on(c.sam, "two")
      for n <- 1..4, do: meet(c, "Meeting #{n}")
      soon()
      assert_received {:push, "https://push.example.com/one", [_, _, _, _], _}
      assert_received {:push, "https://push.example.com/two", [_, _, _, _], _}
      refute_received {:push, _, _, _}
    end

    test "an issue that waits for hours, though nobody did anything", c do
      on(c.sam)
      {:ok, _} = Notifications.change(c.sam, %{"rest" => "true"})
      issue = taken(c.space, c.dana.member)
      {:ok, _} = Issues.result(c.dana, issue.id, issue.turn, :passed)
      soon()
      assert_received {:push, _, [:review], _}

      [job] = all_enqueued(worker: Issues.WaitAlarm)
      :ok = perform_job(Issues.WaitAlarm, job.args)
      soon()
      assert_received {:push, _, [:notice], _}
      refute_received {:push, _, _, _}
    end
  end

  describe "quiet hours" do
    test "let what waits come in the morning, if it still does", c do
      on(c.sam)
      quiet_now(c.sam)
      gone = meet(c, "Gone by then")
      meet(c, "Still there")
      soon()
      refute_received {:push, _, _, _}

      {:ok, _} = Meetings.answer(c.sam, gone.id, :minutes)
      soon()
      in_the_morning(c.sam)
      assert_received {:push, _, [:meeting], %{items: [%{about: %{title: "Still there"}}]}}
      refute_received {:push, _, _, _}
    end

    test "let blocked work through, unless they don't want that", c do
      on(c.sam)
      quiet_now(c.sam)
      hold(c)
      soon()
      assert_received {:push, _, [:question], _}

      {:ok, _} = Notifications.change(c.sam, %{"through" => "false"})
      hold(c)
      soon()
      refute_received {:push, _, _, _}
      in_the_morning(c.sam)
      assert_received {:push, _, [:question], _}
    end

    defp hold(c) do
      question = ask(c, "Which?")
      question |> change(holds: true) |> Repo.update!()
    end

    test "end at that time of the day, where the person is" do
      choices = %Choices{
        quiet_from: ~T[22:00:00],
        quiet_to: ~T[07:00:00],
        zone: "Europe/Berlin"
      }

      until = &(&1 |> then(fn at -> Choices.quiet_until(choices, at) end))
      same = &(DateTime.compare(&1, &2) == :eq)

      # Winter, one hour ahead.
      assert until.(~U[2026-12-19 20:59:00Z]) == nil
      assert same.(until.(~U[2026-12-19 21:00:00Z]), ~U[2026-12-20 06:00:00Z])
      assert same.(until.(~U[2026-12-20 05:59:00Z]), ~U[2026-12-20 06:00:00Z])
      assert until.(~U[2026-12-20 06:00:00Z]) == nil
      # The clocks change during this night.
      assert same.(until.(~U[2026-03-28 22:00:00Z]), ~U[2026-03-29 05:00:00Z])

      # Within one day.
      choices = %{choices | quiet_from: ~T[12:00:00], quiet_to: ~T[13:00:00]}

      assert same.(
               Choices.quiet_until(choices, ~U[2026-12-19 11:30:00Z]),
               ~U[2026-12-19 12:00:00Z]
             )

      assert Choices.quiet_until(choices, ~U[2026-12-19 12:00:00Z]) == nil
      assert Choices.quiet_until(choices, ~U[2026-12-19 10:00:00Z]) == nil
    end

    test "need two ends and a place that exists", c do
      for attrs <- [
            %{"quiet_from" => "18:00"},
            %{"quiet_from" => "18:00", "quiet_to" => "18:00"},
            %{"zone" => "Mars/Olympus"},
            %{"zone" => "a\0"}
          ],
          do: assert({:error, %{valid?: false}} = Notifications.change(c.sam, attrs))
    end
  end

  describe "a browser" do
    test "is on until they log out there", c do
      on(c.sam)
      assert {:ok, %{browsers: ["https://push.example.com/one"]}} = Notifications.get(c.sam)
      meet(c, "Colors")
      {:ok, _} = Accounts.log_out(c.sam)
      soon()
      refute_received {:push, _, _, _}
      assert {:ok, %{browsers: []}} = Notifications.get(scope(c.sam.member))
    end

    test "is off after its session ran out", c do
      on(c.sam)
      old = DateTime.add(DateTime.utc_now(), -61, :day)
      Repo.update_all(Accounts.Session, set: [inserted_at: old])
      meet(c, "Colors")
      assert all_enqueued(queue: :push) == []
      assert {:ok, %{browsers: []}} = Notifications.get(c.sam)
    end

    test "belongs to whoever turned it on last", c do
      on(c.sam)
      dana = logged_in(c.dana.member)
      on(dana)
      assert {:ok, %{browsers: []}} = Notifications.get(c.sam)
      assert {:ok, %{browsers: [_]}} = Notifications.get(dana)
      # So only they can turn it off.
      {:ok, :off} = Notifications.turn_off(c.sam, "https://push.example.com/one")
      assert {:ok, %{browsers: [_]}} = Notifications.get(dana)
      {:ok, :off} = Notifications.turn_off(dana, "https://push.example.com/one")
      assert {:ok, %{browsers: []}} = Notifications.get(dana)
    end

    test "is forgotten when its push service says that it's gone", c do
      on(c.sam)
      Process.put(:push_answer, :gone)
      meet(c, "Colors")
      soon()
      assert {:ok, %{browsers: []}} = Notifications.get(c.sam)
    end

    test "has an address that the server may call, and a key that works", c do
      for more <- [
            %{"endpoint" => "http://push.example.com/one"},
            %{"endpoint" => "https://localhost/one"},
            %{"endpoint" => "https://127.0.0.1/one"},
            %{"endpoint" => "https://[::1]/one"},
            %{"endpoint" => "https://2130706433/one"},
            %{"endpoint" => "https://push.example.com:8080/one"},
            %{"endpoint" => "https://me@push.example.com/one"},
            %{"endpoint" => "https://db.internal/one"},
            %{"p256dh" => Base.url_encode64(<<4, 1::512>>, padding: false)},
            %{"p256dh" => "?"},
            %{"auth" => "AAAA"},
            %{"auth" => nil}
          ],
          do: assert({:error, :invalid} = Notifications.turn_on(c.sam, browser("one", more)))
    end

    test "needs a session, and agents have none", c do
      assert {:error, :forbidden} = Notifications.turn_on(c.dana, browser("one"))
      assert {:error, :forbidden} = Notifications.get(scope(agent()))
    end

    test "keeps the same key for ever", c do
      {:ok, %{key: key}} = Notifications.get(c.sam)
      assert {:ok, %{key: ^key}} = Notifications.get(c.dana)
      assert <<4, _::binary-size(64)>> = Base.url_decode64!(key, padding: false)
    end
  end
end
