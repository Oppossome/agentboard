defmodule AgentboardWeb.SessionControllerTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  import ExUnit.CaptureLog
  alias Agentboard.{Accounts, Members}

  defp problem(conn) do
    conn.resp_body
    |> LazyHTML.from_document()
    |> LazyHTML.query("#login-problem")
    |> LazyHTML.text()
  end

  defp try_login(conn, name, password),
    do: post(conn, ~p"/login", login: %{name: name, password: password})

  test "every page needs a login, and comes back afterwards", %{conn: conn} do
    for path <- [
          "/",
          "/people",
          "/people/new",
          "/spaces",
          "/spaces/new",
          "/spaces/x",
          "/spaces/x/members",
          "/spaces/x/rules",
          "/account"
        ],
        do: assert(redirected_to(get(conn, path)) == "/login")

    sam = person()
    conn = conn |> get("/people?show=agents") |> recycle() |> try_login(sam.name, password())
    assert redirected_to(conn) == "/people?show=agents"
  end

  test "a wrong password and an unknown name look the same", %{conn: conn} do
    sam = person()
    wrong = try_login(conn, sam.name, "wrong")
    unknown = try_login(conn, "nobody", "wrong")
    assert wrong.status == 422 and unknown.status == 422
    assert problem(wrong) != "" and problem(wrong) == problem(unknown)
    refute get_session(wrong, :session_token)
  end

  test "repeated tries have to wait", %{conn: conn} do
    for _ <- 1..5, do: try_login(conn, "nobody", "wrong")
    assert problem(try_login(conn, "nobody", "wrong")) =~ "Wait"
  end

  test "a strange request is no reason to crash", %{conn: conn} do
    assert post(conn, ~p"/login", login: %{name: %{a: 1}, password: "x"}).status == 200
    assert post(conn, ~p"/login", %{}).status == 200
  end

  test "logging out ends the session and closes open pages", %{conn: conn} do
    conn = log_in(conn, person())
    token = conn |> get(~p"/account") |> get_session(:session_token)
    id = Accounts.scope_for_session(token).session_id
    AgentboardWeb.Endpoint.subscribe("session:" <> id)

    assert redirected_to(delete(conn, ~p"/login")) == "/login"
    assert_receive %{event: "disconnect"}
    assert redirected_to(get(conn, ~p"/")) == "/login"
  end

  describe "a link" do
    setup do
      {:ok, {_, token}} = Members.add_person(scope(owner()), %{name: "dana"})
      %{token: token}
    end

    test "can be opened often, and used once", %{conn: conn, token: token} do
      for _ <- 1..3, do: assert(html_response(get(conn, ~p"/link/#{token}"), 200) =~ "link-form")
      new = %{password: "a brand new password", again: "a brand new password"}

      used = post(conn, ~p"/link/#{token}", account: new)
      assert redirected_to(used) == "/"
      assert {:ok, view, _} = live(recycle(used), ~p"/")
      assert has_element?(view, "#rail-you")

      assert html_response(get(conn, ~p"/link/#{token}"), 404) =~ "link-gone"
      assert html_response(post(conn, ~p"/link/#{token}", account: new), 404) =~ "link-gone"
    end

    test "keeps working after a mistake", %{conn: conn, token: token} do
      for {password, again} <- [{"short", "short"}, {"a brand new password", "another"}],
          do:
            assert(
              post(conn, ~p"/link/#{token}", account: %{password: password, again: again}).status ==
                422
            )

      assert get(conn, ~p"/link/#{token}").status == 200
    end

    test "never gets into the log", %{conn: conn, token: token} do
      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)

      log =
        capture_log(fn ->
          get(conn, ~p"/link/#{token}")
          post(conn, ~p"/link/#{token}", account: %{password: "short", again: "short"})
          get(conn, ~p"/login")
        end)

      assert log =~ "/login"
      refute log =~ token
    end
  end
end
