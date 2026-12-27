defmodule AshDeskWeb.Plugs.NegotiationRateLimit do
  @moduledoc """
  Per-IP fixed-window rate limiter for `POST /api/negotiations`.

  Requests are matched by their normalized, decoded path segments so all
  routing variants of the negotiation endpoint (`/api/negotiations/`,
  `/api//negotiations`, percent-encoded segments, and the `/api/json` mount)
  share the same limiter. Every other method and path passes through
  untouched. The bucket key is derived only from the server-observed client
  IP: the first hop of `x-forwarded-for` when it is a valid IP within a
  bounded size, otherwise `conn.remote_ip`. Request bodies (including
  `caller_fingerprint`) are never inspected or used for the key.
  """

  import Plug.Conn

  alias AshDesk.NegotiationRateLimit

  @behaviour Plug

  @rate_limited_method "POST"
  @rate_limited_path "/api/negotiations"
  @rate_limited_segments [["api", "negotiations"], ["api", "json", "negotiations"]]
  @max_forwarded_for_bytes 1024
  @denied_message "Too many requests. Please try again later."

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    if rate_limited?(conn) do
      apply_limit(conn)
    else
      conn
    end
  end

  defp rate_limited?(%Plug.Conn{method: @rate_limited_method} = conn) do
    case decoded_path_segments(conn) do
      {:ok, segments} -> segments in @rate_limited_segments
      :error -> false
    end
  end

  defp rate_limited?(_conn), do: false

  defp apply_limit(conn) do
    {limit, window_ms} = NegotiationRateLimit.config()
    ip_key = client_ip(conn)
    now_ms = System.monotonic_time(:millisecond)

    case NegotiationRateLimit.hit(ip_key, limit, window_ms, now_ms) do
      {:allow, _count} ->
        conn

      {:deny, retry_after} ->
        :telemetry.execute(
          [:ash_desk, :negotiation_rate_limit, :denied],
          %{count: 1},
          %{method: @rate_limited_method, path: @rate_limited_path}
        )

        conn
        |> put_resp_content_type("application/json")
        |> put_resp_header("retry-after", Integer.to_string(retry_after))
        |> send_resp(429, Jason.encode!(%{errors: [%{detail: @denied_message}]}))
        |> halt()
    end
  end

  defp decoded_path_segments(conn) do
    segments =
      case conn.path_info do
        [] ->
          conn.request_path
          |> to_string()
          |> String.split("/", trim: true)

        segments ->
          segments
      end

    segments
    |> Enum.reduce_while({:ok, []}, fn segment, {:ok, acc} ->
      case safe_decode(segment) do
        {:ok, decoded} -> {:cont, {:ok, [decoded | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, decoded} -> {:ok, Enum.reverse(decoded)}
      :error -> :error
    end
  end

  defp safe_decode(segment) when is_binary(segment) do
    {:ok, URI.decode(segment)}
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  defp safe_decode(_segment), do: :error

  @doc """
  Returns the deterministic rate-limit key for the server-observed client IP.

  The first hop of a single valid `x-forwarded-for` header wins when it parses
  as an IP address; malformed, empty, duplicated or oversized headers fall back
  to `conn.remote_ip`. IPv4 and IPv6 addresses are normalized to lowercase
  textual form.
  """
  @spec client_ip(Plug.Conn.t()) :: String.t()
  def client_ip(conn) do
    case forwarded_ip(conn) do
      {:ok, ip} -> format_ip(ip)
      :error -> format_ip(conn.remote_ip)
    end
  end

  defp forwarded_ip(conn) do
    with [header] when is_binary(header) and byte_size(header) <= @max_forwarded_for_bytes <-
           get_req_header(conn, "x-forwarded-for"),
         first_hop <- header |> String.split(",", parts: 2) |> hd() |> String.trim(),
         true <- byte_size(first_hop) > 0,
         {:ok, ip} <- parse_ip(first_hop) do
      {:ok, ip}
    else
      _ -> :error
    end
  end

  defp parse_ip(value) do
    value
    |> String.to_charlist()
    |> :inet.parse_address()
  rescue
    _ -> {:error, :einval}
  catch
    _, _ -> {:error, :einval}
  end

  defp format_ip(ip) when is_tuple(ip) do
    ip |> :inet.ntoa() |> to_string() |> String.downcase()
  end
end
