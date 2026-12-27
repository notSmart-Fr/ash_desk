defmodule AshDesk.NegotiationRateLimit do
  @moduledoc """
  ETS-backed fixed-window rate-limit counter for the public
  `POST /api/negotiations` endpoint.

  The table is owned by this supervised process so it exists before the
  endpoint accepts requests and is recreated if the owner restarts. Bucket keys
  include the fixed-window index, so a new window starts from zero without an
  explicit reset, and counters are updated atomically with
  `:ets.update_counter/4` so concurrent requests cannot overshoot the limit.
  Stale buckets are pruned periodically.
  """

  use GenServer

  @table :ash_desk_negotiation_rate_limit
  @default_limit 10
  @default_window_ms 60_000
  @prune_interval_ms 60_000

  @type decision :: {:allow, non_neg_integer()} | {:deny, pos_integer()}

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def table, do: @table

  @doc """
  Records one request for `ip_key` in the fixed window containing `now_ms`.

  Returns `{:allow, count}` while the count is within `limit`, otherwise
  `{:deny, retry_after_seconds}`.
  """
  @spec hit(String.t(), pos_integer(), pos_integer(), integer()) :: decision()
  def hit(ip_key, limit, window_ms, now_ms) do
    bucket = Integer.floor_div(now_ms, window_ms)
    key = {ip_key, bucket}

    try do
      count = :ets.update_counter(@table, key, {2, 1}, {key, 0})

      if count <= limit do
        {:allow, count}
      else
        remaining_ms = (bucket + 1) * window_ms - now_ms
        {:deny, max(div(remaining_ms + 999, 1000), 1)}
      end
    rescue
      # Fail open if the table is temporarily unavailable during an owner restart.
      ArgumentError -> {:allow, 0}
    end
  end

  @doc "Returns the configured `{limit, window_ms}` with safe fallbacks."
  @spec config() :: {pos_integer(), pos_integer()}
  def config do
    cfg = Application.get_env(:ash_desk, :negotiation_rate_limit, [])

    {limit, window_ms} =
      if Keyword.keyword?(cfg) do
        {Keyword.get(cfg, :limit), Keyword.get(cfg, :window_ms)}
      else
        {nil, nil}
      end

    {positive_int(limit, @default_limit), positive_int(window_ms, @default_window_ms)}
  end

  @doc "Clears all buckets. Intended for test isolation."
  @spec reset() :: :ok
  def reset do
    if :ets.whereis(@table) != :undefined, do: :ets.delete_all_objects(@table)
    :ok
  end

  @impl true
  def init(:ok) do
    :ets.new(@table, [
      :named_table,
      :set,
      :public,
      {:read_concurrency, true},
      {:write_concurrency, true}
    ])

    schedule_prune()
    {:ok, %{}}
  end

  @impl true
  def handle_info(:prune, state) do
    prune()
    schedule_prune()
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp schedule_prune do
    Process.send_after(self(), :prune, @prune_interval_ms)
  end

  defp prune do
    {_limit, window_ms} = config()
    current_bucket = Integer.floor_div(System.monotonic_time(:millisecond), window_ms)

    :ets.select_delete(@table, [
      {{{:_, :"$1"}, :_}, [{:<, :"$1", current_bucket}], [true]}
    ])
  end

  defp positive_int(value, _default) when is_integer(value) and value > 0, do: value
  defp positive_int(_value, default), do: default
end
