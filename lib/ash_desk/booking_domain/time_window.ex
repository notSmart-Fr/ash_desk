defmodule AshDesk.BookingDomain.TimeWindow do
  @moduledoc """
  Clock helpers for booking slot validation. Kept as remote captures so Ash
  validations can evaluate them at runtime.
  """

  @horizon_seconds 365 * 86_400

  def now, do: DateTime.utc_now()

  def latest_start, do: DateTime.add(now(), @horizon_seconds, :second)
end
