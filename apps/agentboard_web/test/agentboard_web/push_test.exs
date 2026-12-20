defmodule AgentboardWeb.PushTest do
  use AgentboardWeb.ConnCase
  alias Agentboard.{Chats, Inbox, Meetings}
  alias Agentboard.Notifications.{Browser, Choices}
  alias AgentboardWeb.{Push, PushService}

  defp code(text), do: Base.url_decode64!(text, padding: false)

  setup do
    [sam, dana] = [person(name: "sam"), person(name: "dana")]
    space = space(dana, :private, [sam])
    {said, secrets} = PushService.browser()
    {:ok, browser} = Browser.new(said)
    keys = :crypto.generate_key(:ecdh, :secp256r1)
    %{sam: sam, dana: dana, space: space, browser: browser, secrets: secrets, keys: keys}
  end

  defp meet(c, title) do
    attrs = %{"title" => title, "items" => ["Which?"], "members" => [c.sam.id]}
    {:ok, meeting} = Meetings.call(scope(c.dana), c.space.id, attrs)
    meeting
  end

  defp to_send(c, choices \\ %Choices{}) do
    {inbox, _} = Inbox.read(scope(c.sam))
    items = Inbox.items(inbox)
    still = Enum.map(items, & &1.tag)
    %{browser: c.browser, choices: choices, keys: c.keys, items: items, still: still}
  end

  test "encrypts like the example in RFC 8291" do
    body =
      Push.encrypt(
        "When I grow up, I want to be a watermelon",
        code(
          "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
        ),
        code("BTBZMqHH6r4Tts7J_aSIgg"),
        {code(
           "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"
         ), code("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")},
        code("DGv6ra1nlYgDCS1FRnbzlw")
      )

    assert Base.url_encode64(body, padding: false) ==
             "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
  end

  test "sends what only the browser can read, and shows who sends it", c do
    PushService.answer(201)
    meeting = meet(c, "Colors")
    assert Push.deliver(to_send(c)) == :ok
    assert_received {:sent, conn, body}

    assert Plug.Conn.request_url(conn) == "https://push.example.com/one"
    headers = Map.new(conn.req_headers)
    # Req.Test leaves out the encoding.
    assert %{"ttl" => "86400", "urgency" => "high"} = headers
    assert headers["topic"] =~ ~r/\A[\w-]{1,32}\z/

    message = body |> PushService.decrypt(c.secrets) |> Jason.decode!()
    assert message["path"] == AgentboardWeb.MeetingParts.meeting_path(meeting)
    assert message["tags"] == message["still"]

    assert ["vapid t=" <> token, "k=" <> key] = String.split(headers["authorization"], ", ")
    {public, _} = c.keys
    assert code(key) == public
    [head, claims, signature] = String.split(token, ".")
    <<r::256, s::256>> = code(signature)
    der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})
    assert :crypto.verify(:ecdsa, :sha256, "#{head}.#{claims}", der, [public, :secp256r1])
    claims = claims |> code() |> Jason.decode!()
    assert %{"aud" => "https://push.example.com", "sub" => "https://" <> _, "exp" => exp} = claims
    assert (exp - System.os_time(:second)) in 1..86_400
  end

  test "says what it's about only to those who want that", c do
    meet(c, "Salaries")
    hidden = Push.message(to_send(c))
    assert hidden.title == "Something needs you"
    refute inspect(hidden) =~ "Salaries"

    shown = Push.message(to_send(c, %Choices{show: true}))
    assert shown.title == "Meeting now: Salaries"
    assert shown.body == "A meeting now in A space. Called by dana"
  end

  test "several become one that opens the inbox", c do
    for n <- 1..4, do: meet(c, "Meeting #{n}")
    message = Push.message(to_send(c))
    assert {message.title, message.path} == {"4 things need you", "/"}
    assert length(message.tags) == 4
    assert Push.message(to_send(c, %Choices{show: true})).body =~ "Meeting 1"
  end

  test "stays small enough, whatever someone writes", c do
    chat = general(c.space)
    text = "@sam " <> String.duplicate("\"👨‍👩‍👧‍👦\u0301\" ", 400)

    for _ <- 1..60,
        do: {:ok, _} = Chats.post(scope(c.dana), chat.id, Ecto.UUID.generate(), text)

    all = to_send(c, %Choices{show: true})

    for items <- [all.items, Enum.take(all.items, 1)] do
      PushService.answer(201)
      assert Push.deliver(%{all | items: items}) == :ok
      assert_received {:sent, _, body}
      assert byte_size(body) <= 4096
    end
  end

  test "every kind of thing has words and a place", c do
    meet(c, "Colors")
    issue = issue(c.space)
    agent = agent(name: "ada")
    about = %{space_id: c.space.id, space: c.space}
    issue = Map.merge(issue, %{space: c.space, reviewer_id: c.sam.id, waiting: :review})

    question =
      struct!(
        Agentboard.Issues.Question,
        Map.merge(about, %{
          id: "q",
          kind: :question,
          text: "Which?",
          answer: "This",
          issue: issue,
          member: agent
        })
      )

    plan = %{id: "p", version: 1, issue: issue, parts: [%{}], member: agent}
    meeting = %{id: "m", state: :ended, title: "Colors"}
    notice = %{id: "n", kind: "free", issue: issue}

    inbox = %{
      questions: [%{question | id: "a", holds: true}, %{question | id: "b", holds: false}],
      answers: [question],
      plans: [Map.merge(plan, about)],
      reviews: [issue],
      meetings: [Map.merge(meeting, about)],
      notices: [notice],
      requests: [%{space_id: c.space.id, space: "A space", member: c.dana}],
      mentions: []
    }

    items = Inbox.items(inbox)
    assert [:hold, :hold | _] = Enum.map(items, & &1.why)
    assert length(Enum.uniq_by(items, & &1.tag)) == 8

    for item <- items do
      push = %{items: [item], choices: %Choices{show: true}, still: []}
      assert %{title: title, path: "/" <> _, body: body} = Push.message(push)
      assert title != "" and is_binary(body)
    end
  end

  test "knows what an answer of the service means", c do
    meet(c, "Colors")

    for {status, headers, result} <- [
          {404, [], :gone},
          {410, [], :gone},
          {429, [{"retry-after", "30"}], {:later, 30}},
          {503, [], {:error, "The push service answered 503."}},
          {403, [], {:refused, "The push service answered 403."}},
          {302, [{"location", "http://127.0.0.1/"}], {:refused, "The push service answered 302."}}
        ] do
      PushService.answer(status, headers)
      assert Push.deliver(to_send(c)) == result
      assert_received {:sent, _, _}
      refute_received {:sent, _, _}
    end
  end
end
