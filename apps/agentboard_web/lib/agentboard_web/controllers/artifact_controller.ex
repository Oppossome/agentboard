defmodule AgentboardWeb.ArtifactController do
  @moduledoc """
  Sends the files of artifacts. They come from agents, which may have been misled, so a page
  must not be able to act as whoever opens it. That depends on the headers here, so every file
  goes through `show/2`, and there's no other way to get one:

    * `sandbox` gives the page an origin of its own. It can't read cookies or the page around
      it, and can't ask agentboard for anything as the visitor.
    * The other rules let it load only its own files. It can't send anything anywhere.

  A page without an origin asks for its files without the login cookie. So the address has a
  code that is for one member and one version, and only for a while. Whether that member can
  still see the space is asked again for every file.

  Pages of agentboard only show frames from here, see `frames/2`. Otherwise a script could
  send what it knows by opening another address in its own frame.
  """
  use AgentboardWeb, :controller
  alias Agentboard.{Artifacts, Scope}
  alias Agentboard.Members.Member
  alias AgentboardWeb.Endpoint

  @salt "artifact"
  # Seconds. Files that a page loads later than that are missing until it's opened again.
  @valid 60 * 60

  @doc "Where the first file of a version is for this member, for the next hour."
  def address(%Scope{member: member}, id, version) do
    code = Phoenix.Token.sign(Endpoint, @salt, {member.id, id, version})
    "/artifacts/#{code}/index.html"
  end

  def show(conn, %{"code" => code, "path" => path}) do
    with {:ok, host} <- host(conn),
         {:ok, {member, id, version}} <-
           Phoenix.Token.verify(Endpoint, @salt, code, max_age: @valid),
         {:ok, file} <-
           Artifacts.file(%Scope{member: %Member{id: member}}, id, version, Enum.join(path, "/")),
         true <- framed?(conn, file) do
      conn
      |> safe(policy(file.scripts, "#{host}/artifacts/#{code}/"))
      # Scripts that are modules, and fonts, are only loaded with this.
      |> put_resp_header("access-control-allow-origin", "*")
      |> put_resp_header("content-type", file.type)
      |> send_resp(200, file.content)
    else
      _ ->
        conn
        |> safe("sandbox; default-src 'none'; frame-ancestors 'self'")
        |> put_resp_header("content-type", "text/plain; charset=utf-8")
        |> send_resp(404, gettext("This page isn't here any more, or it has been open too long."))
    end
  end

  defp safe(conn, policy) do
    merge_resp_headers(conn, %{
      "content-security-policy" => policy,
      "x-content-type-options" => "nosniff",
      "referrer-policy" => "no-referrer",
      "x-dns-prefetch-control" => "off",
      "cache-control" => "no-store"
    })
  end

  defp policy(scripts?, own) do
    scripts = if scripts?, do: "#{own} 'unsafe-inline' 'unsafe-eval' blob: data:", else: "'none'"

    Enum.join(
      [
        if(scripts?, do: "sandbox allow-scripts", else: "sandbox"),
        "default-src 'none'",
        "script-src #{scripts}",
        "worker-src #{if scripts?, do: "blob: data:", else: "'none'"}",
        # Safari needs to be told the scheme here. A proxy may have changed which one it is.
        "connect-src http://#{own} https://#{own}",
        "style-src #{own} 'unsafe-inline'",
        "img-src #{own} data: blob:",
        "font-src #{own} data:",
        "media-src #{own} data: blob:",
        "frame-src 'none'",
        "base-uri 'none'",
        "form-action 'none'",
        "frame-ancestors 'self'"
      ],
      "; "
    )
  end

  # Opened by itself, nothing would say that it's from an agent, and it could go to other
  # addresses. Very old browsers don't say where they show a page.
  defp framed?(conn, %{type: "text/html" <> _}),
    do: get_req_header(conn, "sec-fetch-dest") in [[], ["iframe"]]

  # A picture of this type is a page too, when it's opened by itself.
  defp framed?(conn, %{type: "image/svg" <> _}),
    do: get_req_header(conn, "sec-fetch-dest") not in [["document"]]

  defp framed?(_, _), do: true

  @doc "A plug for the pages of agentboard: the only frames in them are artifacts."
  def frames(conn, _opts) do
    own =
      case host(conn) do
        {:ok, host} -> Enum.map_join(frame_paths(), " ", &(host <> &1))
        :error -> "'none'"
      end

    put_resp_header(
      conn,
      "content-security-policy",
      "base-uri 'self'; frame-ancestors 'self'; object-src 'none'; frame-src #{own}"
    )
  end

  # While agentboard is being developed, a frame notices changed code.
  if Application.compile_env(:agentboard_web, :dev_routes) do
    defp frame_paths, do: ["/artifacts/", "/phoenix/live_reload/"]
  else
    defp frame_paths, do: ["/artifacts/"]
  end

  # As the browser wrote it, also behind a proxy. It becomes part of a header.
  defp host(conn) do
    with [host] <- get_req_header(conn, "host"),
         true <- host =~ ~r/\A([a-z0-9._-]+|\[[0-9a-f:]+\])(:\d+)?\z/i do
      {:ok, host}
    else
      _ -> :error
    end
  end
end
