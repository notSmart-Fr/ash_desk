defmodule AshDeskWeb.HealthControllerTest do
  @moduledoc """
  Tests the `GET /healthz` readiness probe.
  """

  use AshDeskWeb.ConnCase, async: false

  setup do
    on_exit(fn -> Application.delete_env(:ash_desk, :database_health_check) end)
    :ok
  end

  test "GET /healthz returns 200 JSON when the database check succeeds", %{conn: conn} do
    conn = get(conn, "/healthz")

    assert conn.status == 200
    assert [content_type | _] = get_resp_header(conn, "content-type")
    assert content_type =~ "application/json"
    assert json_response(conn, 200) == %{"status" => "ok"}
  end

  test "GET /healthz returns 503 JSON when the database check fails", %{conn: conn} do
    Application.put_env(:ash_desk, :database_health_check, fn -> {:error, :connection_refused} end)

    conn = get(conn, "/healthz")

    assert conn.status == 503
    assert [content_type | _] = get_resp_header(conn, "content-type")
    assert content_type =~ "application/json"
    assert json_response(conn, 503) == %{"status" => "unavailable"}
    refute conn.resp_body =~ "connection_refused"
    refute conn.resp_body =~ "SELECT"
  end

  test "GET /healthz returns 503 without leaking details when the check raises or exits", %{
    conn: conn
  } do
    Application.put_env(:ash_desk, :database_health_check, fn ->
      raise "db boom secret"
    end)

    raised = get(conn, "/healthz")
    assert raised.status == 503
    refute raised.resp_body =~ "boom"
    refute raised.resp_body =~ "secret"

    Application.put_env(:ash_desk, :database_health_check, fn -> exit(:db_down_secret) end)

    exited = get(conn, "/healthz")
    assert exited.status == 503
    refute exited.resp_body =~ "db_down_secret"
  end
end
