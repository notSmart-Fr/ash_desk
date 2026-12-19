defmodule AshDesk.BookingDomain do
  @moduledoc """
  The AshDesk booking hub domain: bookable facilities, state-machine driven
  bookings and the deterministic negotiation arbiter.
  """

  use Ash.Domain, extensions: [AshJsonApi.Domain, AshAi]

  json_api do
    authorize? true
  end

  tools do
    tool :list_facilities, AshDesk.BookingDomain.Facility, :read do
      description "List bookable facilities with their public pricing and cancellation policy."
    end

    tool :list_bookings, AshDesk.BookingDomain.Booking, :read do
      description "List bookings with their public booking details."
    end
  end

  resources do
    resource AshDesk.BookingDomain.Facility
    resource AshDesk.BookingDomain.Booking
    resource AshDesk.BookingDomain.NegotiationOffer
  end

  authorization do
    authorize :always
  end
end
