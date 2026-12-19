defmodule AshDesk.NegotiationOfferTest do
  @moduledoc """
  Deterministic arbiter tests for `AshDesk.BookingDomain.NegotiationOffer.submit_offer/6`.
  """

  use AshDesk.DataCase, async: false

  import AshDesk.Fixtures

  require Ash.Query

  alias AshDesk.BookingDomain.{Booking, NegotiationOffer}

  @rejection_message "The proposed budget was not accepted for this request."
  @probe_limit_message "Too many offer attempts for this facility. Try again later."
  @duplicate_message "An offer for these slot parameters has already been submitted by this caller."
  @conflict_message "That time slot is already booked for this facility."

  setup do
    standard =
      facility_fixture(%{
        listed_hourly_rate: Decimal.new("100.00"),
        cancellation_policy: :non_refundable,
        cancellation_premium: Decimal.new("0.10"),
        min_acceptable_rate: Decimal.new("70.00")
      })

    flexible =
      facility_fixture(%{
        listed_hourly_rate: Decimal.new("100.00"),
        cancellation_policy: :flexible_24h,
        cancellation_premium: Decimal.new("0.10"),
        min_acceptable_rate: Decimal.new("70.00")
      })

    start_time = DateTime.add(DateTime.utc_now(), 2, :day) |> DateTime.truncate(:second)

    {:ok, standard: standard, flexible: flexible, start_time: start_time}
  end

  defp submit(facility, max_budget, opts) do
    NegotiationOffer.submit_offer(
      facility.id,
      Keyword.fetch!(opts, :start_time),
      Keyword.get(opts, :hours, 1),
      Decimal.new(max_budget),
      Keyword.get(opts, :caller_fingerprint, "agent-#{System.unique_integer([:positive])}"),
      Keyword.get(opts, :flexible, false)
    )
  end

  describe "agreements" do
    test "agrees at the listed rate when the budget covers the published quote", %{
      standard: facility,
      start_time: start
    } do
      result =
        submit(facility, "230.00", start_time: start, hours: 2, caller_fingerprint: "agent-a")

      assert {:ok, agreement} = result

      assert Map.keys(agreement) |> Enum.sort() ==
               [
                 :agreed_rate,
                 :agreed_rate_unit,
                 :booking_id,
                 :cancellation_policy,
                 :expires_at,
                 :hours,
                 :status,
                 :status_url,
                 :total_price
               ]

      assert agreement.status == :agreed
      assert agreement.agreed_rate_unit == :hourly
      assert Decimal.equal?(agreement.agreed_rate, Decimal.new("100.00"))
      assert Decimal.equal?(agreement.total_price, Decimal.new("200.00"))
      assert agreement.hours == 2
      assert agreement.cancellation_policy == :non_refundable
      assert agreement.status_url == "/api/bookings/#{agreement.booking_id}/status"

      booking = Ash.get!(Booking, agreement.booking_id, actor: admin_actor())
      assert booking.status == :pending
      assert booking.facility_id == facility.id
      assert DateTime.compare(booking.start_time, start) == :eq
      assert DateTime.compare(booking.end_time, DateTime.add(start, 7200, :second)) == :eq
      assert booking.hours == 2
      assert Decimal.equal?(booking.agreed_hourly_rate, Decimal.new("100.00"))
      assert Decimal.equal?(booking.total_price, Decimal.new("200.00"))
      assert booking.cancellation_policy == :non_refundable
      assert DateTime.compare(booking.expires_at, agreement.expires_at) == :eq

      selected =
        Booking
        |> Ash.Query.filter(id == ^agreement.booking_id)
        |> Ash.Query.select([:caller_fingerprint])
        |> Ash.read_one!(actor: admin_actor())

      assert selected.caller_fingerprint == "agent-a"

      seconds_until_expiry = DateTime.diff(booking.expires_at, DateTime.utc_now(), :second)
      assert seconds_until_expiry in 590..600

      [offer] = offer_attempts_for("agent-a")
      assert offer.outcome == :agreed
      assert offer.booking_id == booking.id
      assert Decimal.equal?(offer.agreed_hourly_rate, Decimal.new("100.00"))
      assert offer.counts_as_probe == false
    end

    test "agrees at a budget-derived hourly rate between the hidden floor and the public quote",
         %{
           standard: facility,
           start_time: start
         } do
      assert {:ok, agreement} =
               submit(facility, "80.00",
                 start_time: start,
                 hours: 1,
                 caller_fingerprint: "agent-b"
               )

      assert agreement.status == :agreed
      assert Decimal.equal?(agreement.agreed_rate, Decimal.new("80"))
      assert Decimal.equal?(agreement.total_price, Decimal.new("80"))
      assert agreement.cancellation_policy == :non_refundable

      assert {:ok, multi_hour} =
               submit(facility, "150.00",
                 start_time: DateTime.add(start, 3600, :second),
                 hours: 2,
                 caller_fingerprint: "agent-c"
               )

      assert Decimal.equal?(multi_hour.agreed_rate, Decimal.new("75"))
      assert Decimal.equal?(multi_hour.total_price, Decimal.new("150"))

      # Below-quote agreements count as probes
      assert Enum.all?(offer_attempts_for("agent-b"), &(&1.counts_as_probe == true))
      assert Enum.all?(offer_attempts_for("agent-c"), &(&1.counts_as_probe == true))
    end

    test "applies the flexible cancellation premium to the public rate and effective floor", %{
      flexible: facility,
      start_time: start
    } do
      # Public flexible quote: 100 * 1.10 = 110/hr
      assert {:ok, at_quote} =
               submit(facility, "120.00",
                 start_time: DateTime.add(start, 0, :second),
                 flexible: true,
                 caller_fingerprint: "agent-flex-1"
               )

      assert at_quote.cancellation_policy == :flexible_24h
      assert Decimal.equal?(at_quote.agreed_rate, Decimal.new("110"))
      assert Decimal.equal?(at_quote.total_price, Decimal.new("110"))

      # Effective floor: 70 * 1.10 = 77/hr; budget 80 is above the flexible floor
      assert {:ok, negotiated} =
               submit(facility, "80.00",
                 start_time: DateTime.add(start, 3600, :second),
                 flexible: true,
                 caller_fingerprint: "agent-flex-2"
               )

      assert negotiated.cancellation_policy == :flexible_24h
      assert Decimal.equal?(negotiated.agreed_rate, Decimal.new("80"))

      # 76 clears the base floor (70) but not the flexible floor (77)
      assert {:ok, %{status: :rejected, reason: "budget_not_accepted", message: message}} =
               submit(facility, "76.00",
                 start_time: DateTime.add(start, 7200, :second),
                 flexible: true,
                 caller_fingerprint: "agent-flex-3"
               )

      assert message == @rejection_message

      [offer] = offer_attempts_for("agent-flex-3")
      assert offer.outcome == :rejected
      assert offer.booking_id == nil

      # Without the flexible flag, the standard quote and base floor apply
      assert {:ok, standard_quote} =
               submit(facility, "80.00",
                 start_time: DateTime.add(start, 10_800, :second),
                 flexible: false,
                 caller_fingerprint: "agent-flex-4"
               )

      assert standard_quote.cancellation_policy == :non_refundable
      assert Decimal.equal?(standard_quote.agreed_rate, Decimal.new("80"))
    end

    test "falls back to non-refundable pricing when the facility does not offer flexible cancellation",
         %{
           standard: facility,
           start_time: start
         } do
      assert {:ok, agreement} =
               submit(facility, "80.00",
                 start_time: start,
                 flexible: true,
                 caller_fingerprint: "agent-fallback"
               )

      assert agreement.cancellation_policy == :non_refundable
      assert Decimal.equal?(agreement.agreed_rate, Decimal.new("80"))

      booking = Ash.get!(Booking, agreement.booking_id, actor: admin_actor())
      assert booking.cancellation_policy == :non_refundable
    end
  end

  describe "rejections" do
    test "rejects below-floor budgets with a generic message that never leaks the floor", %{
      standard: facility,
      start_time: start
    } do
      result = submit(facility, "69.00", start_time: start, caller_fingerprint: "agent-low")

      assert {:ok, rejection} = result
      assert Map.keys(rejection) |> Enum.sort() == [:message, :reason, :status]
      assert rejection.status == :rejected
      assert rejection.reason == "budget_not_accepted"
      assert rejection.message == @rejection_message

      refute rejection.message =~ "70"
      refute rejection.message =~ "floor"
      refute rejection.message =~ "minimum"
      refute inspect(rejection) =~ "70"
      refute inspect(rejection) =~ "min_acceptable_rate"

      assert bookings_for_facility(facility) == []

      [offer] = offer_attempts_for("agent-low")
      assert offer.outcome == :rejected
      assert offer.agreed_hourly_rate == nil
      assert offer.booking_id == nil
      assert offer.counts_as_probe == true
      assert Decimal.equal?(offer.max_budget, Decimal.new("69.00"))
    end

    test "rejects a probing repeat from the same caller without creating extra attempts", %{
      standard: facility,
      start_time: start
    } do
      assert {:ok, %{status: :rejected}} =
               submit(facility, "50.00", start_time: start, caller_fingerprint: "prober")

      assert {:error, duplicate_error} =
               submit(facility, "500.00", start_time: start, caller_fingerprint: "prober")

      assert Exception.message(duplicate_error) =~ @duplicate_message
      refute Exception.message(duplicate_error) =~ "70"

      # Same probe again (and with flexible toggled, which is not part of the identity)
      assert {:error, _} =
               submit(facility, "500.00", start_time: start, caller_fingerprint: "prober")

      assert {:error, _} =
               submit(facility, "500.00",
                 start_time: start,
                 flexible: true,
                 caller_fingerprint: "prober"
               )

      assert length(offer_attempts_for("prober")) == 1
      assert bookings_for_facility(facility) == []

      [offer] = offer_attempts_for("prober")
      assert offer.outcome == :rejected
      assert offer.booking_id == nil
    end

    test "returns a clean generic conflict error when another caller already booked the slot", %{
      standard: facility,
      start_time: start
    } do
      assert {:ok, %{status: :agreed}} =
               submit(facility, "100.00", start_time: start, caller_fingerprint: "winner")

      result = submit(facility, "120.00", start_time: start, caller_fingerprint: "latecomer")
      assert {:error, conflict_error} = result

      assert %Ash.Error.Invalid{
               errors: [%Ash.Error.Changes.InvalidAttribute{message: message}]
             } = conflict_error

      assert message == @conflict_message
      refute message =~ "70"

      rendered = Exception.message(conflict_error)
      assert rendered =~ @conflict_message
      refute rendered =~ "bookings_no_overlap"
      refute rendered =~ "exclusion"
      refute rendered =~ "constraint"
      refute rendered =~ "tsrange"
      refute rendered =~ "Postgrex"
      refute rendered =~ "70.00"

      assert length(bookings_for_facility(facility)) == 1

      [offer] = offer_attempts_for("latecomer")
      assert offer.outcome == :conflict
      assert offer.agreed_hourly_rate == nil
      assert offer.booking_id == nil
      assert offer.counts_as_probe == true

      # The conflicted caller cannot retry the same slot parameters either
      assert {:error, duplicate_error} =
               submit(facility, "130.00", start_time: start, caller_fingerprint: "latecomer")

      assert Exception.message(duplicate_error) =~ @duplicate_message
    end
  end

  describe "probe budget" do
    test "refuses further probes for the same caller and facility once the budget is spent", %{
      standard: facility,
      start_time: start
    } do
      for offset <- [0, 3600, 7200] do
        assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "probe-budget"
                 )
      end

      assert length(offer_attempts_for("probe-budget")) == 3
      assert bookings_for_facility(facility) == []

      refused_start = DateTime.add(start, 10_800, :second)

      low =
        submit(facility, "50.00", start_time: refused_start, caller_fingerprint: "probe-budget")

      high =
        submit(facility, "500.00", start_time: refused_start, caller_fingerprint: "probe-budget")

      assert {:ok, refusal} = low
      assert Map.keys(refusal) |> Enum.sort() == [:message, :reason, :status]
      assert refusal.status == :rejected
      assert refusal.reason == "offer_limit_reached"
      assert refusal.message == @probe_limit_message
      refute refusal.message =~ "70"
      refute refusal.message =~ "floor"
      refute refusal.message =~ "minimum"
      refute inspect(refusal) =~ "min_acceptable_rate"

      # The refusal is identical whether the budget would have been low or high
      assert high == low

      # Varying hours or the flexible flag does not bypass the limit
      assert {:ok, %{reason: "offer_limit_reached"}} =
               submit(facility, "500.00",
                 start_time: DateTime.add(start, 14_400, :second),
                 hours: 2,
                 caller_fingerprint: "probe-budget"
               )

      assert {:ok, %{reason: "offer_limit_reached"}} =
               submit(facility, "500.00",
                 start_time: DateTime.add(start, 18_000, :second),
                 flexible: true,
                 caller_fingerprint: "probe-budget"
               )

      assert length(offer_attempts_for("probe-budget")) == 3
      assert bookings_for_facility(facility) == []
    end

    test "identical-parameter repeats still return the duplicate-attempt error after the budget is spent",
         %{standard: facility, start_time: start} do
      for offset <- [0, 3600, 7200] do
        assert {:ok, %{status: :rejected}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "dup-after-limit"
                 )
      end

      assert {:error, duplicate_error} =
               submit(facility, "500.00",
                 start_time: start,
                 caller_fingerprint: "dup-after-limit"
               )

      assert Exception.message(duplicate_error) =~ @duplicate_message
      assert length(offer_attempts_for("dup-after-limit")) == 3
    end

    test "keeps the probe budget scoped per caller and per facility", %{
      standard: facility,
      flexible: flexible,
      start_time: start
    } do
      for offset <- [0, 3600, 7200] do
        assert {:ok, %{status: :rejected}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "scoped-prober"
                 )
      end

      assert {:ok, %{reason: "offer_limit_reached"}} =
               submit(facility, "500.00",
                 start_time: DateTime.add(start, 10_800, :second),
                 caller_fingerprint: "scoped-prober"
               )

      # Another caller can still negotiate the same facility
      assert {:ok, %{status: :agreed}} =
               submit(facility, "100.00",
                 start_time: DateTime.add(start, 14_400, :second),
                 caller_fingerprint: "innocent-caller"
               )

      # The limited caller can still negotiate a different facility
      assert {:ok, %{status: :agreed}} =
               submit(flexible, "150.00",
                 start_time: DateTime.add(start, 18_000, :second),
                 caller_fingerprint: "scoped-prober"
               )
    end

    test "agreed offers do not consume the probe budget", %{standard: facility, start_time: start} do
      assert {:ok, %{status: :agreed}} =
               submit(facility, "100.00",
                 start_time: DateTime.add(start, 0, :second),
                 caller_fingerprint: "agreed-heavy"
               )

      assert {:ok, %{status: :agreed}} =
               submit(facility, "100.00",
                 start_time: DateTime.add(start, 3600, :second),
                 caller_fingerprint: "agreed-heavy"
               )

      # The full budget of three rejected probes is still available
      for offset <- [7200, 10_800, 14_400] do
        assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "agreed-heavy"
                 )
      end

      assert {:ok, %{reason: "offer_limit_reached"}} =
               submit(facility, "50.00",
                 start_time: DateTime.add(start, 18_000, :second),
                 caller_fingerprint: "agreed-heavy"
               )

      # An agreed offer for another slot does not lock the caller out of the remaining budget
      assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
               submit(facility, "50.00",
                 start_time: DateTime.add(start, 18_000, :second),
                 caller_fingerprint: "mixed-caller"
               )

      assert {:ok, %{status: :agreed}} =
               submit(facility, "100.00",
                 start_time: DateTime.add(start, 21_600, :second),
                 caller_fingerprint: "mixed-caller"
               )

      for offset <- [25_200, 28_800] do
        assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "mixed-caller"
                 )
      end

      assert {:ok, %{reason: "offer_limit_reached"}} =
               submit(facility, "500.00",
                 start_time: DateTime.add(start, 32_400, :second),
                 caller_fingerprint: "mixed-caller"
               )
    end

    test "validation errors and invalid start times do not consume the probe budget", %{
      standard: facility,
      start_time: start
    } do
      past = DateTime.add(DateTime.utc_now(), -3600, :second) |> DateTime.truncate(:second)
      too_far = DateTime.add(DateTime.utc_now(), 366 * 86_400, :second)

      assert {:error, _} =
               submit(facility, "50.00",
                 start_time: start,
                 hours: 0,
                 caller_fingerprint: "invalid-heavy"
               )

      assert {:error, _} =
               submit(facility, "-1.00", start_time: start, caller_fingerprint: "invalid-heavy")

      assert {:error, _} =
               submit(facility, "500.00", start_time: past, caller_fingerprint: "invalid-heavy")

      assert {:error, _} =
               submit(facility, "500.00",
                 start_time: too_far,
                 caller_fingerprint: "invalid-heavy"
               )

      assert offer_attempts_for("invalid-heavy") == []

      for offset <- [0, 3600, 7200] do
        assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "invalid-heavy"
                 )
      end

      assert {:ok, %{reason: "offer_limit_reached"}} =
               submit(facility, "50.00",
                 start_time: DateTime.add(start, 10_800, :second),
                 caller_fingerprint: "invalid-heavy"
               )
    end
  end

  describe "identity scoping" do
    test "allows other callers and other slot parameters after a rejection", %{
      standard: facility,
      start_time: start
    } do
      assert {:ok, %{status: :rejected}} =
               submit(facility, "50.00", start_time: start, caller_fingerprint: "a1")

      # Different caller, same slot
      assert {:ok, %{status: :agreed}} =
               submit(facility, "100.00", start_time: start, caller_fingerprint: "b1")

      # Same caller, different start time
      next_slot = DateTime.add(start, 3600, :second)

      assert {:ok, %{status: :agreed}} =
               submit(facility, "100.00", start_time: next_slot, caller_fingerprint: "a1")

      # Same caller, different hours (different identity)
      assert {:ok, %{status: :rejected}} =
               submit(facility, "100.00", start_time: start, hours: 2, caller_fingerprint: "a1")

      assert length(offer_attempts_for("a1")) == 3
      assert length(bookings_for_facility(facility)) == 2
    end
  end

  describe "start_time validation" do
    test "rejects a start_time in the past with a clean error and records nothing", %{
      standard: facility
    } do
      past = DateTime.add(DateTime.utc_now(), -3600, :second) |> DateTime.truncate(:second)

      assert {:error, error} =
               submit(facility, "500.00", start_time: past, caller_fingerprint: "past-caller")

      assert %Ash.Error.Invalid{} = error
      assert Exception.message(error) =~ "must be in the future"
      assert offer_attempts_for("past-caller") == []
      assert bookings_for_facility(facility) == []
    end

    test "rejects a start_time more than 365 days in the future", %{standard: facility} do
      too_far = DateTime.add(DateTime.utc_now(), 366 * 86_400, :second)

      assert {:error, error} =
               submit(facility, "500.00", start_time: too_far, caller_fingerprint: "far-caller")

      assert %Ash.Error.Invalid{} = error
      assert Exception.message(error) =~ "must be within the next 365 days"
      assert offer_attempts_for("far-caller") == []
      assert bookings_for_facility(facility) == []
    end

    test "accepts a valid near-future slot", %{standard: facility} do
      soon = DateTime.add(DateTime.utc_now(), 600, :second) |> DateTime.truncate(:second)

      assert {:ok, %{status: :agreed}} =
               submit(facility, "120.00", start_time: soon, caller_fingerprint: "near-future")
    end
  end

  describe "invalid input" do
    test "rejects invalid arguments without recording meaningful state", %{
      standard: facility,
      start_time: start
    } do
      assert {:error, _} =
               submit(facility, "100.00",
                 start_time: start,
                 hours: 0,
                 caller_fingerprint: "invalid-hours"
               )

      assert {:error, _} =
               submit(facility, "-1.00", start_time: start, caller_fingerprint: "invalid-budget")

      for blank <- ["", "   ", "\t\n"] do
        assert {:error, _} =
                 NegotiationOffer.submit_offer(
                   facility.id,
                   start,
                   1,
                   Decimal.new("100.00"),
                   blank
                 )
      end

      assert {:error, _} =
               NegotiationOffer.submit_offer(
                 Ecto.UUID.generate(),
                 start,
                 1,
                 Decimal.new("100.00"),
                 "ghost-facility"
               )

      assert offer_attempts_for("ghost-facility") == []
      assert bookings_for_facility(facility) == []
    end

    test "trims caller_fingerprint so identity and budget are scoped to the trimmed value", %{
      standard: facility,
      start_time: start
    } do
      assert {:ok, %{status: :rejected}} =
               submit(facility, "50.00",
                 start_time: start,
                 caller_fingerprint: "  padded-agent  "
               )

      [offer] = offer_attempts_for("padded-agent")
      assert offer.caller_fingerprint == "padded-agent"

      assert {:error, duplicate_error} =
               submit(facility, "500.00", start_time: start, caller_fingerprint: "padded-agent")

      assert Exception.message(duplicate_error) =~ @duplicate_message
      assert length(offer_attempts_for("padded-agent")) == 1
      assert bookings_for_facility(facility) == []
    end

    test "rejects an overlong caller_fingerprint with a clean validation error", %{
      standard: facility,
      start_time: start
    } do
      overlong = String.duplicate("a", 300)

      assert {:error, error} =
               submit(facility, "500.00", start_time: start, caller_fingerprint: overlong)

      assert %Ash.Error.Invalid{} = error
      rendered = Exception.message(error)
      refute rendered =~ "index row"
      refute rendered =~ "too long"
      refute rendered =~ "Postgrex"
      assert offer_attempts_for(overlong) == []
      assert bookings_for_facility(facility) == []
    end

    test "normalizes caller_fingerprint case so differently-cased ids share identity and budget",
         %{standard: facility, start_time: start} do
      assert {:ok, %{status: :rejected}} =
               submit(facility, "50.00",
                 start_time: start,
                 caller_fingerprint: "  Case-Agent  "
               )

      [offer] = offer_attempts_for("case-agent")
      assert offer.caller_fingerprint == "case-agent"

      assert {:error, duplicate_error} =
               submit(facility, "500.00", start_time: start, caller_fingerprint: "CASE-AGENT")

      assert Exception.message(duplicate_error) =~ @duplicate_message

      for offset <- [3600, 7200] do
        assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "CaSe-AgEnT"
                 )
      end

      assert {:ok, %{status: :rejected, reason: "offer_limit_reached"}} =
               submit(facility, "500.00",
                 start_time: DateTime.add(start, 10_800, :second),
                 caller_fingerprint: "case-agent"
               )

      offers = offer_attempts_for("case-agent")
      assert length(offers) == 3
      assert Enum.all?(offers, &(&1.caller_fingerprint == "case-agent"))
      assert bookings_for_facility(facility) == []
    end
  end

  describe "probe accounting for agreed offers" do
    test "agreed-below-quote offers consume the probe budget", %{
      standard: facility,
      start_time: start
    } do
      for {budget, offset} <- [{"80.00", 0}, {"85.00", 3600}, {"90.00", 7200}] do
        assert {:ok, %{status: :agreed}} =
                 submit(facility, budget,
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "below-quote-prober"
                 )
      end

      assert length(bookings_for_facility(facility)) == 3

      offers = offer_attempts_for("below-quote-prober")
      assert length(offers) == 3
      assert Enum.all?(offers, &(&1.outcome == :agreed and &1.counts_as_probe == true))

      refused =
        submit(facility, "5000.00",
          start_time: DateTime.add(start, 10_800, :second),
          caller_fingerprint: "below-quote-prober"
        )

      assert {:ok, refusal} = refused
      assert refusal.status == :rejected
      assert refusal.reason == "offer_limit_reached"
      assert refusal.message == @probe_limit_message

      assert length(offer_attempts_for("below-quote-prober")) == 3
      assert length(bookings_for_facility(facility)) == 3
    end

    test "agreed-at-or-above-quote offers are free and do not consume the probe budget", %{
      standard: facility,
      start_time: start
    } do
      for offset <- [0, 3600, 7200, 10_800] do
        assert {:ok, %{status: :agreed}} =
                 submit(facility, "100.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "at-quote-caller"
                 )
      end

      free_offers = offer_attempts_for("at-quote-caller")
      assert length(free_offers) == 4
      assert Enum.all?(free_offers, &(&1.counts_as_probe == false))

      # A subsequent below-quote probe is still evaluated rather than refused
      for offset <- [14_400, 18_000, 21_600] do
        assert {:ok, %{status: :agreed}} =
                 submit(facility, "80.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "at-quote-caller"
                 )
      end

      assert length(bookings_for_facility(facility)) == 7

      assert {:ok, %{status: :rejected, reason: "offer_limit_reached"}} =
               submit(facility, "500.00",
                 start_time: DateTime.add(start, 25_200, :second),
                 caller_fingerprint: "at-quote-caller"
               )

      assert length(bookings_for_facility(facility)) == 7
    end

    test "probe accounting rows older than the rolling 24-hour window do not count", %{
      standard: facility,
      start_time: start
    } do
      for offset <- [0, 3600, 7200] do
        assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "window-caller"
                 )
      end

      old_inserted_at =
        DateTime.add(DateTime.utc_now(), -25 * 3600, :second) |> DateTime.truncate(:second)

      Repo.update_all(
        from(o in NegotiationOffer, where: o.caller_fingerprint == ^"window-caller"),
        set: [inserted_at: old_inserted_at]
      )

      assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
               submit(facility, "50.00",
                 start_time: DateTime.add(start, 10_800, :second),
                 caller_fingerprint: "window-caller"
               )

      assert length(offer_attempts_for("window-caller")) == 4

      # Two more fresh outcomes spend the new budget; the next new attempt is refused
      for offset <- [14_400, 18_000] do
        assert {:ok, %{status: :rejected, reason: "budget_not_accepted"}} =
                 submit(facility, "50.00",
                   start_time: DateTime.add(start, offset, :second),
                   caller_fingerprint: "window-caller"
                 )
      end

      assert {:ok, %{status: :rejected, reason: "offer_limit_reached"}} =
               submit(facility, "500.00",
                 start_time: DateTime.add(start, 21_600, :second),
                 caller_fingerprint: "window-caller"
               )

      assert length(offer_attempts_for("window-caller")) == 6
    end
  end

  describe "concurrent probe claims" do
    test "concurrent submissions cannot exceed the probe budget", %{
      standard: facility,
      start_time: start
    } do
      results =
        0..7
        |> Task.async_stream(
          fn offset ->
            NegotiationOffer.submit_offer(
              facility.id,
              DateTime.add(start, offset * 3600, :second),
              1,
              Decimal.new("50.00"),
              "race-caller"
            )
          end,
          max_concurrency: 8,
          timeout: 30_000
        )
        |> Enum.map(fn {:ok, result} -> result end)

      budget_rejections =
        Enum.count(results, fn
          {:ok, %{status: :rejected, reason: "budget_not_accepted"}} -> true
          _ -> false
        end)

      limit_refusals =
        Enum.count(results, fn
          {:ok, %{status: :rejected, reason: "offer_limit_reached"}} -> true
          _ -> false
        end)

      assert budget_rejections == 3
      assert limit_refusals == 5

      offers = offer_attempts_for("race-caller")
      assert length(offers) == 3
      assert Enum.all?(offers, &(&1.counts_as_probe == true))
      assert bookings_for_facility(facility) == []
    end
  end

  describe "error classification helpers" do
    test "booking_conflict_error?/1 only matches exclusion-constraint errors" do
      conflict =
        Ash.Error.Invalid.exception(
          errors: [
            Ash.Error.Changes.InvalidAttribute.exception(
              field: :start_time,
              message: "conflict",
              private_vars: [constraint: "bookings_no_overlap", constraint_type: :exclusion]
            )
          ]
        )

      assert NegotiationOffer.booking_conflict_error?(conflict)

      assert NegotiationOffer.booking_conflict_error?(%Postgrex.Error{
               postgres: %{code: :exclusion_violation}
             })

      other =
        Ash.Error.Invalid.exception(
          errors: [
            Ash.Error.Changes.InvalidAttribute.exception(
              field: :start_time,
              message: "some other failure"
            )
          ]
        )

      refute NegotiationOffer.booking_conflict_error?(other)
      refute NegotiationOffer.booking_conflict_error?(%Ash.Error.Invalid{})
    end
  end
end
