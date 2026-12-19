# Script for populating the database. You can run it as:
#
#     mix run priv/repo/seeds.exs
#
# The seed is idempotent: facilities are looked up by name and only created
# when missing, so running it repeatedly leaves the data unchanged.

alias AshDesk.BookingDomain.Facility

require Ash.Query

admin = %{admin: true}

facilities = [
  %{
    name: "Skyline Glass Boardroom",
    category: "Boardroom",
    listed_hourly_rate: Decimal.new("240.00"),
    capacity: 14,
    required_tier: :enterprise,
    cancellation_policy: :flexible_24h,
    cancellation_premium: Decimal.new("0.15"),
    min_acceptable_rate: Decimal.new("170.00")
  },
  %{
    name: "Harbor View Podcast Studio",
    category: "Studio",
    listed_hourly_rate: Decimal.new("95.00"),
    capacity: 4,
    required_tier: :standard,
    cancellation_policy: :non_refundable,
    cancellation_premium: Decimal.new("0"),
    min_acceptable_rate: Decimal.new("60.00")
  },
  %{
    name: "Aurora Training Loft",
    category: "Workshop",
    listed_hourly_rate: Decimal.new("150.00"),
    capacity: 30,
    required_tier: :pro,
    cancellation_policy: :flexible_24h,
    cancellation_premium: Decimal.new("0.10"),
    min_acceptable_rate: Decimal.new("110.00")
  }
]

Enum.each(facilities, fn attrs ->
  existing =
    Facility
    |> Ash.Query.filter(name == ^attrs.name)
    |> Ash.read_one!(actor: admin)

  case existing do
    nil ->
      case Ash.create(Facility, attrs, actor: admin) do
        {:ok, facility} ->
          IO.puts("Seeded facility #{facility.name} (#{facility.id})")

        {:error, error} ->
          raise "Failed to seed #{attrs.name}: #{inspect(error)}"
      end

    facility ->
      IO.puts("Facility #{facility.name} already present (#{facility.id})")
  end
end)
