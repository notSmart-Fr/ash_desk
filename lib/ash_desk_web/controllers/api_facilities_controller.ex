defmodule AshDeskWeb.ApiFacilitiesController do
  @moduledoc """
  Thin JSON:API read endpoint for public facility listings at
  `GET /api/facilities`.

  `AshJsonApi` is not attached to the `Facility` resource because the locked
  policy meta test asserts that the Facility resource has no JSON:API routes.
  This controller runs the same public Ash read action (`:read`) as the
  anonymous actor and serializes only public attributes into a JSON:API
  document, so the policy layer continues to keep the hidden pricing floor out
  of the response.
  """

  use AshDeskWeb, :controller

  alias AshDesk.BookingDomain.Facility

  @public_fields [
    :name,
    :category,
    :listed_hourly_rate,
    :capacity,
    :required_tier,
    :cancellation_policy,
    :cancellation_premium
  ]

  def index(conn, _params) do
    facilities =
      Facility
      |> Ash.Query.select([:id | @public_fields])
      |> Ash.read!(actor: nil)
      |> Enum.sort_by(&{String.downcase(&1.name), &1.name, &1.id})

    data = Enum.map(facilities, &serialize_facility/1)

    conn
    |> put_resp_content_type("application/vnd.api+json", nil)
    |> send_resp(200, Jason.encode!(%{data: data}))
  end

  defp serialize_facility(facility) do
    %{
      id: facility.id,
      type: "facility",
      attributes: %{
        name: facility.name,
        category: facility.category,
        listed_hourly_rate: Decimal.to_string(facility.listed_hourly_rate),
        capacity: facility.capacity,
        required_tier: to_string(facility.required_tier),
        cancellation_policy: to_string(facility.cancellation_policy),
        cancellation_premium: Decimal.to_string(facility.cancellation_premium)
      }
    }
  end
end
