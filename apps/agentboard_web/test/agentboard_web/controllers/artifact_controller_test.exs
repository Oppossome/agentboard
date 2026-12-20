defmodule AgentboardWeb.ArtifactControllerTest do
  @moduledoc "How files of artifacts are sent. What a browser makes of it is in the browser test."
  use AgentboardWeb.ConnCase
  alias Agentboard.{Accounts, Artifacts, Desk, Spaces}
  alias AgentboardWeb.ArtifactController

  setup do
    [sam, dana] = [owner(name: "sam"), person(name: "dana")]
    ada = agent(name: "ada", model: "a/model")
    space = space(sam, :private, [dana, ada])
    issue(space)
    {_, run} = Desk.next(runner: "r", projects: [space.prefix], sandbox: true)

    files = %{"index.html" => "<h1>Hi</h1>", "js/app.js" => "1", "a.svg" => "<svg/>"}
    {:ok, artifact} = Desk.publish(run, %{title: "Report", about: ""}, files)
    address = ArtifactController.address(scope(dana), artifact.id, 1)
    %{sam: scope(sam), dana: dana, space: space, artifact: artifact, address: address}
  end

  # As a server gives it. Plug doesn't let tests set it in another way.
  defp from(host), do: Map.update!(build_conn(), :req_headers, &[{"host", host} | &1])

  defp ask(address, dest \\ nil) do
    conn = from("ab.example:4000")
    conn = if dest, do: put_req_header(conn, "sec-fetch-dest", dest), else: conn
    get(conn, address)
  end

  defp policy(conn) do
    [policy] = get_resp_header(conn, "content-security-policy")
    policy
  end

  test "every file has an origin of its own and loads nothing but its own files", c do
    for {path, type} <- [
          {"index.html", "text/html; charset=utf-8"},
          {"js/app.js", "text/javascript; charset=utf-8"},
          {"a.svg", "image/svg+xml; charset=utf-8"}
        ] do
      address = String.replace(c.address, "index.html", path)
      conn = ask(address)
      assert conn.status == 200
      assert get_resp_header(conn, "content-type") == [type]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert get_resp_header(conn, "set-cookie") == []

      own = "ab.example:4000" <> String.replace(c.address, "index.html", "")
      policy = policy(conn)
      assert policy =~ "sandbox allow-scripts;"
      assert policy =~ "default-src 'none'"
      assert policy =~ "connect-src http://#{own} https://#{own};"
      assert policy =~ "frame-ancestors 'self'"
      refute policy =~ "allow-same-origin"
    end
  end

  test "a page is only sent into a frame", c do
    assert ask(c.address, "iframe").status == 200
    assert ask(c.address, "document").status == 404
    assert ask(c.address, "object").status == 404
    svg = String.replace(c.address, "index.html", "a.svg")
    assert ask(svg, "image").status == 200
    assert ask(svg, "document").status == 404
  end

  test "without scripts in the space, the page can't run any", c do
    {:ok, _} = Spaces.change_settings(c.sam, c.space.id, %{"scripts" => "false"})
    policy = policy(ask(c.address))
    assert policy =~ "sandbox;"
    assert policy =~ "script-src 'none'"
    refute policy =~ "allow-scripts"
  end

  test "an address works only for someone who can see the space now", c do
    stranger = ArtifactController.address(scope(person()), c.artifact.id, 1)
    assert ask(stranger).status == 404
    assert ask(c.address).status == 200
    {:ok, _} = Spaces.remove(c.sam, c.space.id, c.dana.id)
    assert ask(c.address).status == 404
  end

  test "a closed account opens nothing", c do
    {:ok, _} = Accounts.close(c.sam, c.dana.id)
    assert ask(c.address).status == 404
  end

  test "one that was removed stops opening at once", c do
    {:ok, _} = Artifacts.remove(c.sam, c.artifact.id)
    conn = ask(c.address)
    assert conn.status == 404
    assert policy(conn) =~ "sandbox;"
  end

  test "another code, an old code and another host get nothing", c do
    assert ask("/artifacts/wrong/index.html").status == 404
    assert ask(String.replace(c.address, "index.html", "other.html")).status == 404
    assert ask(String.replace(c.address, "index.html", "")).status == 404

    long_ago = System.system_time(:second) - 60 * 60 - 1
    about = {c.dana.id, c.artifact.id, 1}
    old = Phoenix.Token.sign(@endpoint, "artifact", about, signed_at: long_ago)
    assert ask("/artifacts/#{old}/index.html").status == 404

    conn = get(from("a b; script-src *"), c.address)
    assert conn.status == 404
  end

  test "pages of agentboard show only artifacts in frames" do
    conn = get(from("ab.example"), "/login")
    assert policy(conn) =~ ~r"frame-src ab\.example/artifacts/(;|$)"
  end
end
