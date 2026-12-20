defmodule AgentboardWeb.ArtifactBrowserTest do
  @moduledoc "Artifacts in a browser: one that attacks gets nowhere, and an open one stays."
  use AgentboardWeb.BrowserCase
  alias Agentboard.Desk
  alias AgentboardWeb.{Browser, Hostile}

  setup %{browser: browser, server: server} do
    sam = person()
    ada = agent(model: "a/model")
    space = space(sam, :private, [ada])
    issue(space)
    {_, run} = Desk.next(runner: "r", projects: [space.prefix], sandbox: true)
    %{page: logged_in(browser, server, sam), space: space, run: run}
  end

  @frame "document.querySelector('#open-artifact iframe')"

  defp publish(c, files) do
    {:ok, artifact} = Desk.publish(c.run, %{title: "Report", about: ""}, files)
    artifact
  end

  defp open(c, artifact) do
    path = "/spaces/#{c.space.id}/artifacts/#{artifact.id}?version=1"
    go(c.page, c.server, path)
    path
  end

  defp reload(page) do
    # The listener has to be there before it speaks, so the frame is loaded once more.
    Browser.eval(page, Hostile.listen())
    Browser.eval(page, "#{@frame}.src = #{@frame}.src")
  end

  test "a hostile page reaches neither agentboard nor another site", c do
    {:ok, other} = start_supervised({Bandit, plug: {Hostile, self()}, port: 0, ip: :loopback})
    {:ok, {_, port}} = ThousandIsland.listener_info(other)
    away = "http://localhost:#{port}"
    path = open(c, publish(c, Hostile.files(away)))
    reload(c.page)
    Browser.wait(c.page, "heard.looked", 40)
    heard = Browser.eval(c.page, "heard")

    for what <- Hostile.refused(), do: assert({what, heard[what]} == {what, "no"})
    assert heard["worker"] in ["no", nil]
    assert heard["origin"] == "null"

    # Its own files all work.
    assert %{"ownScript" => "true", "ownModule" => "true", "ownData" => "7"} = heard
    assert %{"ownStyle" => "rgb(1, 2, 3)", "ownPicture" => "5"} = heard

    for way <- Hostile.ways() -- ~w(self) do
      Browser.eval(c.page, "#{@frame}.contentWindow.postMessage('#{way}', '*')")
      if way != "login", do: Browser.wait(c.page, "tried.includes('#{way}')")
    end

    # A new start, because it left already.
    reload(c.page)
    Browser.wait(c.page, "heard.looked", 40)
    Browser.eval(c.page, "#{@frame}.contentWindow.postMessage('self', '*')")
    refute_receive {:reached, _}, 2_000
    assert Browser.eval(c.page, "location.pathname + location.search") == path
    assert Browser.eval(c.page, "heard.popup") in ["null", "no", nil]
  end

  test "an open page isn't loaded again, also not after a bad connection", c do
    files = %{
      "index.html" => """
      <script>
      const id = Math.random()
      setInterval(() => parent.postMessage({got: {id}}, "*"), 100)
      </script>
      """
    }

    artifact = publish(c, files)
    go(c.page, c.server, "/spaces/#{c.space.id}/board")
    Browser.eval(c.page, "document.querySelector('#menu-artifacts').click()")
    Browser.wait(c.page, "document.querySelector('#pick-#{artifact.id}')")
    Browser.eval(c.page, Hostile.listen())
    Browser.eval(c.page, "document.querySelector('#pick-#{artifact.id}').click()")
    Browser.wait(c.page, "location.search === '?version=1' && heard.id")
    id = Browser.eval(c.page, "heard.id")

    change = %{"index.html" => "<h1>Two</h1>"}
    {:ok, _} = Desk.change_artifact(c.run, artifact.id, 1, %{}, change, [], "Other")
    Browser.wait(c.page, "document.querySelector('#newer')")
    Browser.eval(c.page, "window.heard = {}")
    Browser.eval(c.page, "liveSocket.disconnect()")
    Browser.eval(c.page, "liveSocket.connect()")
    Browser.wait(c.page, "document.querySelector('[data-phx-main].phx-connected')")
    Browser.wait(c.page, "heard.id")
    assert Browser.eval(c.page, "heard.id") == id

    # The choice is a real select here.
    Browser.eval(c.page, """
    const choice = document.querySelector("#version-choice")
    choice.value = "2"
    choice.dispatchEvent(new Event("change", {bubbles: true}))
    """)

    Browser.wait(c.page, "location.search === '?version=2'")
    Browser.wait(c.page, "!document.querySelector('#newer')")
  end
end
