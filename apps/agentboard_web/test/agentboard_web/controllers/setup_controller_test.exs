defmodule AgentboardWeb.SetupControllerTest do
  @moduledoc "The first person becomes the owner, with the link from the console."
  use AgentboardWeb.ConnCase
  alias Agentboard.Accounts

  defp setup_path, do: ~p"/setup/#{Accounts.setup_token()}"

  defp has?(conn, selector),
    do: conn.resp_body |> LazyHTML.from_document() |> LazyHTML.query(selector) |> Enum.any?()

  test "someone becomes the owner and is logged in", %{conn: conn} do
    assert has?(get(conn, ~p"/login"), "#no-owner")
    path = setup_path()
    assert has?(get(conn, path), "#setup-form")

    failed = post(conn, path, owner: %{name: "sam", password: "a long password", again: "no"})
    assert failed.status == 422
    assert has?(failed, "#setup-form input[value=sam]")

    done =
      post(conn, path,
        owner: %{name: "sam", password: "a long password", again: "a long password"}
      )

    assert redirected_to(done) == "/"
    assert Accounts.owner?()
    assert {:ok, _} = Accounts.log_in("sam", "a long password", "192.0.2.1")

    # It doesn't work a second time, and the login page doesn't mention it any more.
    assert get(conn, path).status == 404
    refute has?(get(conn, ~p"/login"), "#no-owner")
  end

  test "a wrong link shows nothing", %{conn: conn} do
    response = get(conn, ~p"/setup/nonsense")
    assert response.status == 404
    assert has?(response, "#setup-gone")
    assert post(conn, ~p"/setup/nonsense", owner: %{name: "eve"}).status == 404
    refute Accounts.owner?()
  end
end
