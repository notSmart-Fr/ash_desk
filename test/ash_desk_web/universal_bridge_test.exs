defmodule AshDeskWeb.UniversalBridgeTest do
  @moduledoc """
  Tests that universal-bridge.js and the Weekend 3 discovery assets are served
  with the right CORS policy and content types, and runs the Node harness that
  registers the site actions into stub Cognizant and WebMCP hosts.
  """

  use AshDeskWeb.ConnCase, async: false

  @project_root Path.expand("../..", __DIR__)
  @harness Path.join(@project_root, "test/support/universal_bridge_harness.mjs")

  @exposed_paths [
    "/universal-bridge.js",
    "/agent-mcp.json",
    "/.well-known/agent-facts.json",
    "/.well-known/nsdeploy.json",
    "/.well-known/nsdeploy-agent.json"
  ]

  test "universal bridge and discovery assets are served with CORS and preflight", %{conn: conn} do
    for path <- @exposed_paths do
      response = get(conn, path)
      assert response.status == 200, "expected 200 for #{path}, got #{response.status}"
      assert get_resp_header(response, "access-control-allow-origin") == ["*"]

      preflight =
        build_conn()
        |> put_req_header("access-control-request-method", "GET")
        |> options(path)

      assert preflight.status == 204, "expected 204 preflight for #{path}"
      assert get_resp_header(preflight, "access-control-allow-origin") == ["*"]
      assert get_resp_header(preflight, "access-control-allow-methods") == ["GET, HEAD, OPTIONS"]
      assert get_resp_header(preflight, "access-control-allow-headers") == ["Content-Type"]
    end
  end

  test "static JSON assets use application/json while API responses stay JSON:API", %{conn: conn} do
    for path <- [
          "/agent-manifest.json",
          "/ash_desk.network.json",
          "/links.json",
          "/agent-mcp.json",
          "/.well-known/agent-facts.json",
          "/.well-known/nsdeploy.json",
          "/.well-known/nsdeploy-agent.json",
          "/bridge/agent-manifest.json"
        ] do
      response = get(conn, path)
      assert response.status == 200
      [content_type] = get_resp_header(response, "content-type")
      assert content_type =~ "application/json", "expected application/json for #{path}"
      refute content_type =~ "vnd.api", "static #{path} must not use the JSON:API vendor type"
    end

    [js_content_type] = conn |> get("/universal-bridge.js") |> get_resp_header("content-type")
    assert js_content_type =~ "javascript"

    assert MIME.from_path("agent-manifest.json") == "application/json"
    assert MIME.type("json") == "application/json"
    assert "json" in MIME.extensions("application/vnd.api+json")

    api_conn = get(conn, "/api/facilities")
    assert api_conn.status == 200
    [api_content_type] = get_resp_header(api_conn, "content-type")
    assert api_content_type =~ "application/vnd.api+json"
  end

  test "universal-bridge.js registers into stub Cognizant registry and WebMCP in Node" do
    assert File.exists?(@harness), "missing Node harness at #{@harness}"

    {output, status} =
      try do
        System.cmd("node", [@harness], cd: @project_root, stderr_to_stdout: true)
      rescue
        error in ErlangError ->
          flunk(
            "Node is required to run the universal-bridge harness, but it could not be started: " <>
              Exception.message(error)
          )
      end

    if status != 0 do
      flunk("universal-bridge harness failed (exit #{status}):\n#{output}")
    end

    assert output =~ "UNIVERSAL_BRIDGE_OK"
  end
end
