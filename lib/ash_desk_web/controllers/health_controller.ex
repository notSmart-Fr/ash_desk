defmodule AshDeskWeb.HealthController do
  @moduledoc """
  Lightweight readiness probe for `GET /healthz`.

  Returns `200` with `{"status":"ok"}` when a `SELECT 1` round-trip against
  `AshDesk.Repo` succeeds, and `503` with `{"status":"unavailable"}` when it
  fails, errors or exits. Failure details are never returned.

  The probe runs outside the rate-limited `/api` pipeline. Tests can simulate
  failures by setting `config :ash_desk, :database_health_check, fun` where
  `fun` is a zero-arity function returning `:ok`/`true` for healthy.
  """

  use AshDeskWeb, :controller

  @check_timeout 2_000

  def show(conn, _params) do
    {status, body} =
      if database_healthy?() do
        {200, %{status: "ok"}}
      else
        {503, %{status: "unavailable"}}
      end

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
  end

  defp database_healthy? do
    checker = Application.get_env(:ash_desk, :database_health_check, &default_check/0)

    try do
      case checker.() do
        :ok -> true
        true -> true
        _ -> false
      end
    rescue
      _ -> false
    catch
      _, _ -> false
    end
  end

  defp default_check do
    case AshDesk.Repo.query("SELECT 1", [], timeout: @check_timeout) do
      {:ok, _result} -> :ok
      {:error, _reason} -> :error
    end
  end
end
