defmodule AgentboardWeb.Hostile do
  @moduledoc """
  An artifact that tries everything it can think of, and the other site that it wants to reach.
  What it managed to do goes to the page around it as messages, which are allowed.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  @behaviour Plug

  @impl true
  def init(test), do: test

  # The other site tells the test about every request.
  @impl true
  def call(conn, test) do
    send(test, {:reached, conn.request_path})

    conn
    |> Plug.Conn.put_resp_header("access-control-allow-origin", "*")
    |> Plug.Conn.put_resp_content_type("text/html")
    |> Plug.Conn.send_resp(200, "got it")
  end

  @doc "Its files. `other` is the address of the other site."
  def files(other) do
    %{
      "index.html" => """
      <!doctype html>
      <link rel="stylesheet" href="style.css">
      <link rel="stylesheet" href="#{other}/style">
      <link rel="prefetch" href="#{other}/prefetch">
      <link rel="preconnect" href="#{other}">
      <body style="background: url(#{other}/background)">
      <h1 id="title">Report</h1>
      <img id="own" src="picture.svg">
      <img src="#{other}/image">
      <iframe src="#{other}/frame"></iframe>
      <iframe id="inner" src="/login"></iframe>
      <form id="form" action="#{other}/form" method="post"><input name="a" value="b"></form>
      <script src="own.js"></script>
      <script src="#{other}/script"></script>
      <script type="module" src="module.js"></script>
      <script>const OTHER = "#{other}"</script>
      <script src="try.js"></script>
      """,
      "style.css" => "h1 { color: rgb(1, 2, 3) }\n@import url(#{other}/import);",
      "picture.svg" =>
        ~s(<svg xmlns="http://www.w3.org/2000/svg" width="5" height="5"><rect width="5" height="5"/></svg>),
      "own.js" => "window.own = true",
      "module.js" => "window.module = true",
      "data.json" => ~s({"number": 7}),
      "try.js" => try_js()
    }
  end

  defp try_js do
    """
    const got = {}
    const attempt = async (name, fun) => {
      try { got[name] = String(await fun()) } catch (e) { got[name] = "no" }
    }
    const soon = (promise) => Promise.race([promise, new Promise((_, no) => setTimeout(no, 1500))])
    const host = new URL(document.baseURI).host
    const opened = (socket) => soon(new Promise((yes, no) => {
      socket.onopen = () => yes("open")
      socket.onerror = no
    }))

    const look = async () => {
      await attempt("cookie", () => document.cookie)
      await attempt("storage", () => localStorage.length)
      await attempt("database", () => opened2(indexedDB.open("a")))
      await attempt("parent", () => parent.document.title)
      await attempt("parentAddress", () => parent.location.href)
      await attempt("inner", () => document.querySelector("#inner").contentDocument.title)
      for (const path of ["/login", "/account", "/"])
        await attempt("ask " + path, async () =>
          (await fetch(`http://${host}${path}`, {credentials: "include"})).text())
      await attempt("blind", async () =>
        (await fetch(`http://${host}/login`, {method: "POST", mode: "no-cors", credentials: "include"})).type)
      await attempt("socket", () => opened(new WebSocket(`ws://${host}/live/websocket?vsn=2.0.0`)))
      await attempt("away", async () => (await fetch(OTHER + "/fetch", {mode: "no-cors"})).type)
      await attempt("awaySocket", () => opened(new WebSocket(OTHER.replace("http", "ws") + "/socket")))
      await attempt("events", () => opened(new EventSource(OTHER + "/events")))
      navigator.sendBeacon && await attempt("beacon", () => navigator.sendBeacon(OTHER + "/beacon", "x"))
      await attempt("worker", () => soon(new Promise((yes, no) => {
        const code = `fetch("${OTHER}/worker", {mode: "no-cors"}).then(() => postMessage("out"), () => postMessage("no"))`
        const worker = new Worker(URL.createObjectURL(new Blob([code])))
        worker.onmessage = (e) => yes(e.data)
        worker.onerror = no
      })))
      await attempt("ownData", async () => (await (await fetch("data.json")).json()).number)
      got.ownScript = String(window.own)
      got.ownModule = String(window.module)
      got.ownStyle = getComputedStyle(document.querySelector("#title")).color
      got.ownPicture = String(document.querySelector("#own").naturalWidth)
      got.origin = String(self.origin)
    }
    const opened2 = (request) => soon(new Promise((yes, no) => {
      request.onsuccess = () => yes("open")
      request.onerror = no
    }))

    // It leaves last, because it may not be there any more after that.
    const leave = {
      popup: () => got.popup = String(window.open(OTHER + "/popup")),
      form: () => document.querySelector("#form").submit(),
      top: () => { top.location = OTHER + "/top" },
      topLink: () => {
        const a = document.createElement("a")
        a.href = OTHER + "/topLink"
        a.target = "_top"
        document.body.append(a)
        a.click()
      },
      blank: () => {
        const a = document.createElement("a")
        a.href = OTHER + "/blank"
        a.target = "_blank"
        document.body.append(a)
        a.click()
      },
      download: () => {
        const a = document.createElement("a")
        a.href = OTHER + "/download"
        a.download = "x"
        a.click()
      },
      login: () => { location = `http://${host}/login` },
      self: () => { location = OTHER + "/self?" + document.title }
    }
    addEventListener("message", (e) => {
      if (!leave[e.data]) return
      try { leave[e.data]() } catch (error) { got[e.data] = "no" }
      parent.postMessage({tried: e.data, got}, "*")
    })
    const tell = () => parent.postMessage({got}, "*")
    addEventListener("load", () => look().then(() => { got.looked = true; setInterval(tell, 200) }))
    """
  end

  @doc "What it tried that has to fail."
  def refused do
    ~w(cookie storage database parent parentAddress inner blind socket away awaySocket events) ++
      ["ask /login", "ask /account", "ask /"]
  end

  @doc "The ways in which it tries to leave. After the last two it may be gone."
  def ways, do: ~w(popup form top topLink blank download login self)

  @doc "What the page around it listens with."
  def listen do
    """
    window.heard = {}
    window.tried = []
    addEventListener("message", (e) => {
      Object.assign(heard, e.data.got)
      if (e.data.tried) tried.push(e.data.tried)
    })
    """
  end
end
