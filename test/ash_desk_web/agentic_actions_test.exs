defmodule AshDeskWeb.AgenticActionsTest do
  @moduledoc """
  Runs the Node harness at `test/support/agentic_actions_harness.mjs`, which
  imports `priv/static/actions.js` and the copied browser runtime with stubbed
  `fetch`/`localStorage` to verify registration, request payloads (including
  the server's required caller field name) and read-before-write guards.
  """

  use ExUnit.Case, async: false

  @project_root Path.expand("../..", __DIR__)
  @harness Path.join(@project_root, "test/support/agentic_actions_harness.mjs")

  test "actions.js registers, builds the right payloads and guards writes in the Node harness" do
    assert File.exists?(@harness), "missing Node harness at #{@harness}"

    {output, status} =
      try do
        System.cmd("node", [@harness], cd: @project_root, stderr_to_stdout: true)
      rescue
        error in ErlangError ->
          flunk(
            "Node is required to run the actions.js harness, but it could not be started: " <>
              Exception.message(error)
          )
      end

    if status != 0 do
      flunk("Node harness failed (exit #{status}):\n#{output}")
    end

    assert output =~ "HARNESS_OK"
  end
end
