defmodule AshDeskWeb.Plugs.AgenticCors do
  @moduledoc """
  Adds permissive CORS headers to the public agent-discovery static assets only.

  Covered paths:

    * `/agent-manifest.json`
    * `/<name>.network.json`
    * `/links.json`
    * `/actions.js`
    * `/agent-mcp.json`
    * `/universal-bridge.js`
    * anything under `/.well-known/`

  `OPTIONS` requests on those paths are answered with `204` and the preflight
  headers. All other paths (including `/api/*` and `/`) are left untouched.
  """

  import Plug.Conn

  @behaviour Plug

  @exact_paths [
    "/agent-manifest.json",
    "/links.json",
    "/actions.js",
    "/agent-mcp.json",
    "/universal-bridge.js"
  ]
  @network_path ~r|^/[^/]+\.network\.json$|

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{request_path: path} = conn, _opts) do
    if agentic_path?(path) do
      conn = put_resp_header(conn, "access-control-allow-origin", "*")

      case conn.method do
        "OPTIONS" ->
          conn
          |> put_resp_header("access-control-allow-methods", "GET, HEAD, OPTIONS")
          |> put_resp_header("access-control-allow-headers", "Content-Type")
          |> put_resp_header("access-control-max-age", "86400")
          |> send_resp(204, "")
          |> halt()

        _ ->
          conn
      end
    else
      conn
    end
  end

  defp agentic_path?(path) do
    path in @exact_paths or Regex.match?(@network_path, path) or
      String.starts_with?(path, "/.well-known/")
  end
end
