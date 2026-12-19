defmodule AshDeskWeb.ScheduleBoardLive do
  @moduledoc """
  Live schedule board for today's (UTC) facility bookings.

  Subscribes to the booking PubSub topic so bookings created, confirmed,
  cancelled, expired or destroyed from any source (arbiter, admin, another
  visitor) show up without a page refresh.
  """

  use AshDeskWeb, :live_view

  alias AshDesk.BookingDomain.Booking
  alias AshDesk.BookingDomain.Facility

  require Ash.Query

  @topic "bookings:changes"

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      AshDeskWeb.Endpoint.subscribe(@topic)
    end

    socket =
      socket
      |> assign(:page_title, "Live schedule board")
      |> load_board()

    {:ok, socket}
  end

  @impl true
  def handle_event("confirm", %{"id" => id}, socket) do
    transition(socket, id, :confirm, "Booking confirmed.")
  end

  def handle_event("cancel", %{"id" => id}, socket) do
    transition(socket, id, :cancel, "Booking cancelled.")
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{event: "booking_changed"}, socket) do
    {:noreply, load_board(socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp transition(socket, id, action, success_message) do
    with {:ok, booking} <- Ash.get(Booking, id, actor: nil),
         {:ok, _updated} <-
           booking
           |> Ash.Changeset.for_update(action, %{}, actor: nil)
           |> Ash.update(actor: nil) do
      {:noreply, socket |> put_flash(:info, success_message) |> load_board()}
    else
      {:error, _error} ->
        {:noreply,
         socket
         |> put_flash(:error, "That booking could not be updated. It may have changed meanwhile.")
         |> load_board()}
    end
  end

  defp load_board(socket) do
    now = DateTime.utc_now()
    day_start = DateTime.new!(DateTime.to_date(now), ~T[00:00:00.000000], "Etc/UTC")
    day_end = DateTime.add(day_start, 1, :day)

    facilities =
      Facility
      |> Ash.Query.sort(name: :asc)
      |> Ash.read!(actor: nil)

    bookings =
      Booking
      |> Ash.Query.filter(start_time < ^day_end and end_time > ^day_start)
      |> Ash.Query.sort(start_time: :asc, end_time: :asc)
      |> Ash.read!(actor: nil)
      |> Enum.map(fn booking ->
        Map.put(
          booking,
          :confirmable?,
          booking.status == :pending and DateTime.compare(booking.expires_at, now) == :gt
        )
      end)

    bookings_by_facility = Enum.group_by(bookings, & &1.facility_id)

    boards =
      Enum.map(facilities, fn facility ->
        facility_bookings = Map.get(bookings_by_facility, facility.id, [])

        %{
          facility: facility,
          bookings: facility_bookings,
          active_count: Enum.count(facility_bookings, &(&1.status in [:pending, :confirmed]))
        }
      end)

    stats = %{
      facilities: length(facilities),
      active: Enum.count(bookings, &(&1.status in [:pending, :confirmed])),
      pending: Enum.count(bookings, &(&1.status == :pending)),
      confirmed: Enum.count(bookings, &(&1.status == :confirmed))
    }

    socket
    |> assign(:day, day_start)
    |> assign(:boards, boards)
    |> assign(:stats, stats)
  end

  defp money(%Decimal{} = amount) do
    "$" <> :erlang.float_to_binary(Decimal.to_float(Decimal.round(amount, 2)), decimals: 2)
  end

  defp percent(%Decimal{} = ratio) do
    ratio
    |> Decimal.mult(100)
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
    |> Kernel.<>("%")
  end

  defp time(%DateTime{} = datetime), do: Calendar.strftime(datetime, "%H:%M")

  defp time_range(booking), do: "#{time(booking.start_time)} – #{time(booking.end_time)}"

  defp expiry_label(%DateTime{} = datetime), do: Calendar.strftime(datetime, "%H:%M:%S UTC")

  defp policy_label(:non_refundable), do: "Non-refundable"
  defp policy_label(:flexible_24h), do: "Flexible 24h"
  defp policy_label(other), do: other |> to_string() |> String.replace("_", " ")

  defp tier_label(:standard), do: "Standard"
  defp tier_label(:pro), do: "Pro"
  defp tier_label(:enterprise), do: "Enterprise"
  defp tier_label(other), do: other |> to_string() |> String.capitalize()

  defp status_label(:pending), do: "Pending"
  defp status_label(:confirmed), do: "Confirmed"
  defp status_label(:cancelled), do: "Cancelled"
  defp status_label(:expired), do: "Expired"
  defp status_label(other), do: other |> to_string() |> String.capitalize()

  defp status_badge_class(:pending) do
    "bg-amber-50 text-amber-800 ring-amber-600/20 dark:bg-amber-400/10 dark:text-amber-300 dark:ring-amber-400/30"
  end

  defp status_badge_class(:confirmed) do
    "bg-emerald-50 text-emerald-800 ring-emerald-600/20 dark:bg-emerald-400/10 dark:text-emerald-300 dark:ring-emerald-400/30"
  end

  defp status_badge_class(:cancelled) do
    "bg-rose-50 text-rose-700 ring-rose-600/20 dark:bg-rose-400/10 dark:text-rose-300 dark:ring-rose-400/30"
  end

  defp status_badge_class(_status) do
    "bg-zinc-100 text-zinc-600 ring-zinc-500/20 dark:bg-zinc-800 dark:text-zinc-400 dark:ring-zinc-600/40"
  end

  defp status_dot_class(:pending), do: "bg-amber-500"
  defp status_dot_class(:confirmed), do: "bg-emerald-500"
  defp status_dot_class(:cancelled), do: "bg-rose-500"
  defp status_dot_class(_status), do: "bg-zinc-400"

  defp status_card_class(:pending) do
    "border-amber-200/80 bg-amber-50/60 dark:border-amber-400/20 dark:bg-amber-400/[0.06]"
  end

  defp status_card_class(:confirmed) do
    "border-emerald-200/80 bg-emerald-50/60 dark:border-emerald-400/20 dark:bg-emerald-400/[0.06]"
  end

  defp status_card_class(_status) do
    "border-zinc-200 bg-zinc-50/80 opacity-80 dark:border-zinc-800 dark:bg-zinc-900/50"
  end

  defp status_icon_wrap_class(:pending),
    do: "bg-amber-100 text-amber-700 dark:bg-amber-400/15 dark:text-amber-300"

  defp status_icon_wrap_class(:confirmed),
    do: "bg-emerald-100 text-emerald-700 dark:bg-emerald-400/15 dark:text-emerald-300"

  defp status_icon_wrap_class(:cancelled),
    do: "bg-rose-100 text-rose-700 dark:bg-rose-400/15 dark:text-rose-300"

  defp status_icon_wrap_class(_status),
    do: "bg-zinc-200/70 text-zinc-500 dark:bg-zinc-800 dark:text-zinc-400"

  defp status_icon(:pending), do: "hero-clock"
  defp status_icon(:confirmed), do: "hero-check-circle"
  defp status_icon(:cancelled), do: "hero-x-circle"
  defp status_icon(_status), do: "hero-minus-circle"

  attr :label, :string, required: true
  attr :value, :integer, required: true
  attr :icon, :string, required: true
  attr :accent, :string, default: "zinc"

  defp stat_chip(assigns) do
    ~H"""
    <div class="flex items-center gap-3 rounded-xl border border-zinc-200/80 bg-white/80 px-3.5 py-2.5 shadow-sm backdrop-blur dark:border-zinc-800 dark:bg-zinc-900/60">
      <span class={[
        "flex size-8 shrink-0 items-center justify-center rounded-lg",
        stat_accent_class(@accent)
      ]}>
        <.icon name={@icon} class="size-4" />
      </span>
      <div class="leading-tight">
        <p class="text-lg font-semibold tabular-nums tracking-tight text-zinc-900 dark:text-zinc-50">
          {@value}
        </p>
        <p class="text-[11px] font-medium uppercase tracking-[0.12em] text-zinc-500 dark:text-zinc-400">
          {@label}
        </p>
      </div>
    </div>
    """
  end

  defp stat_accent_class("indigo"),
    do: "bg-indigo-50 text-indigo-600 dark:bg-indigo-400/10 dark:text-indigo-300"

  defp stat_accent_class("emerald"),
    do: "bg-emerald-50 text-emerald-600 dark:bg-emerald-400/10 dark:text-emerald-300"

  defp stat_accent_class("amber"),
    do: "bg-amber-50 text-amber-600 dark:bg-amber-400/10 dark:text-amber-300"

  defp stat_accent_class("sky"), do: "bg-sky-50 text-sky-600 dark:bg-sky-400/10 dark:text-sky-300"

  defp stat_accent_class(_accent),
    do: "bg-zinc-100 text-zinc-600 dark:bg-zinc-800 dark:text-zinc-300"

  attr :status, :atom, required: true

  defp status_badge(assigns) do
    ~H"""
    <span class={[
      "inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-[11px] font-semibold ring-1 ring-inset",
      status_badge_class(@status)
    ]}>
      <span class={["size-1.5 rounded-full", status_dot_class(@status)]}></span>
      {status_label(@status)}
    </span>
    """
  end
end
