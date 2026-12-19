defmodule AshDeskWeb.AgenticAssetsTest do
  @moduledoc """
  Tests the static agentic assets, their CORS policy and the hand-written
  manifest/network metadata.
  """

  use AshDeskWeb.ConnCase, async: false

  import AshDesk.Fixtures

  @static_dir Path.expand("../../priv/static", __DIR__)
  @forbidden ~r/min_acceptable_rate|caller_fingerprint/i

  defp static_files(dir) do
    dir
    |> File.ls!()
    |> Enum.flat_map(fn entry ->
      path = Path.join(dir, entry)

      if File.dir?(path) do
        static_files(path)
      else
        [path]
      end
    end)
  end

  test "static agentic assets are served", %{conn: conn} do
    for path <- [
          "/agent-manifest.json",
          "/ash_desk.network.json",
          "/links.json",
          "/actions.js",
          "/runtime/actions.js",
          "/bridge/action-bridge.html",
          "/bridge/agent-manifest.json"
        ] do
      conn = get(conn, path)
      assert conn.status == 200, "expected 200 for #{path}, got #{conn.status}"
    end
  end

  test "CORS headers are set only on public discovery and agentic assets", %{conn: conn} do
    for path <- [
          "/agent-manifest.json",
          "/ash_desk.network.json",
          "/links.json",
          "/actions.js",
          "/.well-known/search",
          "/.well-known/anything"
        ] do
      conn = get(conn, path)

      assert get_resp_header(conn, "access-control-allow-origin") == ["*"],
             "missing CORS on #{path}"
    end

    # Any root-level <name>.network.json is covered; nested paths are not.
    conn = get(conn, "/other.network.json")
    assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

    conn = get(conn, "/nested/other.network.json")
    assert get_resp_header(conn, "access-control-allow-origin") == []

    # Preflight requests on covered paths return 204 with preflight headers.
    for path <- [
          "/agent-manifest.json",
          "/ash_desk.network.json",
          "/links.json",
          "/actions.js",
          "/.well-known/search"
        ] do
      conn =
        build_conn()
        |> put_req_header("access-control-request-method", "GET")
        |> options(path)

      assert conn.status == 204, "expected 204 preflight for #{path}, got #{conn.status}"
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
      assert get_resp_header(conn, "access-control-allow-methods") == ["GET, HEAD, OPTIONS"]
      assert get_resp_header(conn, "access-control-allow-headers") == ["Content-Type"]
      assert get_resp_header(conn, "access-control-max-age") == ["86400"]
    end

    # API responses and the site root never get CORS headers.
    facility = facility_fixture(%{min_acceptable_rate: Decimal.new("71.23")})
    booking = booking_fixture(facility)

    conn = get(conn, "/api/bookings/#{booking.id}/status")
    assert conn.status == 200
    assert get_resp_header(conn, "access-control-allow-origin") == []

    conn = options(conn, "/api/bookings/#{booking.id}/status")
    assert get_resp_header(conn, "access-control-allow-origin") == []

    conn = get(conn, "/")
    assert conn.status == 200
    assert get_resp_header(conn, "access-control-allow-origin") == []
  end

  test "agent-manifest.json metadata matches the actions and network" do
    manifest = read_json("/agent-manifest.json")
    network = read_json("/ash_desk.network.json")

    assert manifest["brand"] == "AshDesk Assistant"

    assert [network_entry] = manifest["networks"]
    assert network_entry["name"] == "ash_desk"
    assert network_entry["front_man"] == "ash_desk_assistant"
    assert network_entry["hocon"] == "./ash_desk.network.json"
    assert network_entry["tags"] == ["agentified-website"]

    assert network_entry["sample_queries"] == network["metadata"]["sample_queries"]
    assert length(network_entry["sample_queries"]) == 6
    assert network_entry["sample_queries"] == Enum.uniq(network_entry["sample_queries"])

    assert manifest["llm_router"] == %{
             "base_url" => "https://api.otari.ai/api/v1",
             "mock" => false,
             "byok_router" => "https://api.otari.ai/api/v1"
           }

    assert manifest["allowed_peers"] == []
    assert manifest["peer_policy"]["mode"] == "closed"
    assert manifest["peer_policy"]["deny_origins"] == []

    assert manifest["agent_mcp"] == %{
             "protocol" => "nsdeploy-agent-mcp/v1",
             "network" => "ash_desk",
             "front_man" => "ash_desk_assistant",
             "available" => false,
             "reason" =>
               "This is a static bundle; a public MCP facade requires an application host."
           }

    assert manifest["linking"]["protocol"] == "nsdeploy-link/v1"
    assert manifest["linking"]["imports"] == []
    assert manifest["linking"]["link_updates"] == %{"mode" => "browser-local"}

    assert [export] = manifest["linking"]["exports"]

    assert export == %{
             "network" => "ash_desk",
             "front_man" => "ash_desk_assistant",
             "aliases" => ["ash_desk", "ash_desk_assistant"],
             "url" => "ash_desk"
           }

    assert manifest["deployment"] == %{
             "mode" => "static",
             "self_contained_runtime" => true,
             "browser_mock" => false,
             "direct_byok" => true,
             "direct_mcp_requires_cors" => true,
             "public_mcp_facade" => false
           }

    actions = manifest["actions"]
    assert actions["version"] == 1
    assert actions["module"] == "./actions.js"
    assert actions["bridge"] == "./bridge/action-bridge.html"
    assert Enum.sort(actions["agentTools"]) == agent_tool_names()

    metadata = actions["toolMetadata"]

    assert metadata["search_facilities"] == %{
             "method" => "GET",
             "path" => "/api/facilities",
             "effect" => "read",
             "irreversible" => false
           }

    assert metadata["booking_status"] == %{
             "method" => "GET",
             "path" => "/api/bookings/:id/status",
             "effect" => "read",
             "irreversible" => false
           }

    for tool <- ["submit_offer", "confirm_booking", "cancel_booking"] do
      assert metadata[tool]["effect"] == "irreversible"
      assert metadata[tool]["irreversible"] == true
    end

    assert metadata["submit_offer"]["method"] == "POST"
    assert metadata["submit_offer"]["path"] == "/api/negotiations"
    assert metadata["confirm_booking"]["method"] == "PATCH"
    assert metadata["confirm_booking"]["path"] == "/api/bookings/:id/confirm"
    assert metadata["cancel_booking"]["method"] == "PATCH"
    assert metadata["cancel_booking"]["path"] == "/api/bookings/:id/cancel"
    assert Map.keys(metadata) |> Enum.sort() == Enum.sort(actions["agentTools"])
  end

  test "actions.js registers exactly the manifest agentTools" do
    source = File.read!(Path.join(@static_dir, "actions.js"))

    registered =
      Regex.scan(~r/^\s{4}name: "([a-z_]+)",$/m, source)
      |> Enum.map(fn [_, name] -> name end)

    assert Enum.sort(registered) ==
             Enum.sort([
               "search_facilities",
               "booking_status",
               "submit_offer",
               "confirm_booking",
               "cancel_booking"
             ])

    # No imports and an exported registerActions function.
    refute source =~ ~r/^\s*import\s/m
    assert source =~ "export function registerActions(registry)"
  end

  test "ash_desk.network.json is well formed and wires specialists to website tools" do
    raw = File.read!(Path.join(@static_dir, "ash_desk.network.json"))
    network = Jason.decode!(raw)

    refute raw =~ "TODO"
    refute Regex.match?(~r/<[A-Za-z][a-z_]*>/, raw)

    assert network["llm_config"] == %{"model_name" => "alibaba/qwen3.8-flash"}
    assert network["max_steps"] == 12
    assert network["cruse"] == %{"version" => 1}

    replacements = network["commondefs"]["replacement_strings"]
    assert replacements["site_name"] == "AshDesk"

    for key <- ["grounding_rules", "result_rules", "cruse_rules"] do
      assert is_binary(replacements[key]) and replacements[key] != ""
      refute replacements[key] =~ "TODO"
    end

    tools = network["tools"]
    agents = Enum.filter(tools, &(!Map.has_key?(&1, "toolbox")))
    toolbox_entries = Enum.filter(tools, &Map.has_key?(&1, "toolbox"))

    assert Enum.map(agents, & &1["name"]) == [
             "ash_desk_assistant",
             "facility_specialist",
             "booking_specialist",
             "arbiter_specialist"
           ]

    agent_names = MapSet.new(Enum.map(agents, & &1["name"]))

    for agent <- agents do
      assert agent["function"]["parameters"]["required"] == ["request"]
      assert agent["function"]["parameters"]["properties"]["request"]["type"] == "string"
      assert is_binary(agent["instructions"]) and agent["instructions"] != ""

      listed = agent["tools"]
      assert is_list(listed) and listed != []

      # Every referenced website_* tool must be listed for that agent.
      mentioned =
        Regex.scan(~r/website_[a-z_]+/, agent["instructions"])
        |> Enum.map(fn [name] -> name end)
        |> Enum.uniq()

      for name <- mentioned do
        assert name in listed, "#{agent["name"]} mentions #{name} but does not list it"
      end

      # Every listed specialist or website tool exists in the network.
      for tool <- listed do
        assert agent_names |> MapSet.member?(tool) or String.starts_with?(tool, "website_"),
               "#{agent["name"]} lists unknown tool #{tool}"
      end
    end

    [front_man, facility_specialist, booking_specialist, arbiter_specialist] = agents

    assert front_man["tools"] == [
             "facility_specialist",
             "booking_specialist",
             "arbiter_specialist"
           ]

    # The front man never gets irreversible tools directly.
    refute Enum.any?(
             front_man["tools"],
             &(&1 in ["website_confirm_booking", "website_cancel_booking", "website_submit_offer"])
           )

    assert facility_specialist["tools"] == ["website_search_facilities"]

    assert booking_specialist["tools"] == [
             "website_booking_status",
             "website_confirm_booking",
             "website_cancel_booking"
           ]

    assert arbiter_specialist["tools"] == [
             "website_submit_offer",
             "website_booking_status",
             "website_search_facilities"
           ]

    expected_toolbox =
      Enum.map(
        [
          "search_facilities",
          "booking_status",
          "submit_offer",
          "confirm_booking",
          "cancel_booking"
        ],
        fn action ->
          %{"name" => "website_#{action}", "toolbox" => "website_#{action}"}
        end
      )

    assert toolbox_entries == expected_toolbox

    # Every website_* tool any agent lists has a matching toolbox entry.
    toolbox_names = MapSet.new(Enum.map(toolbox_entries, & &1["name"]))

    for agent <- agents, tool <- agent["tools"], String.starts_with?(tool, "website_") do
      assert MapSet.member?(toolbox_names, tool), "missing toolbox entry for #{tool}"
    end
  end

  test "links.json and bridge files match the reference shapes" do
    assert read_json("/links.json") == %{"version" => 1, "networks" => %{"ash_desk" => %{}}}

    assert read_json("/bridge/agent-manifest.json") == %{
             "networks" => [%{"name" => "ash_desk"}],
             "actions" => %{"version" => 1}
           }

    bridge = File.read!(Path.join(@static_dir, "bridge/action-bridge.html"))
    assert bridge =~ ~s(src="../runtime/action-bridge.js")
    refute bridge =~ "\r"
    assert String.ends_with?(bridge, "\n")
  end

  test "no static file contains the private pricing field or caller identifier" do
    files = static_files(@static_dir)
    assert length(files) > 30

    for path <- files do
      content = File.read!(path)

      refute Regex.match?(@forbidden, content),
             "forbidden identifier found in #{Path.relative_to(path, Path.expand("../..", __DIR__))}"
    end
  end

  defp read_json(path) do
    @static_dir
    |> Path.join(String.trim_leading(path, "/"))
    |> File.read!()
    |> Jason.decode!()
  end

  defp agent_tool_names do
    source = File.read!(Path.join(@static_dir, "actions.js"))

    Regex.scan(~r/^\s{4}name: "([a-z_]+)",$/m, source)
    |> Enum.map(fn [_, name] -> name end)
    |> Enum.sort()
  end
end
