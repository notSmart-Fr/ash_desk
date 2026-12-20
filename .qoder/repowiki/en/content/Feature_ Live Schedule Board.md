# Feature: Live Schedule Board

<cite>
**Referenced Files in This Document**
- [schedule_board_live.ex](file://lib/ash_desk_web/live/schedule_board_live.ex)
- [schedule_board_live.html.heex](file://lib/ash_desk_web/live/schedule_board_live.html.heex)
- [booking.ex](file://lib/ash_desk/booking_domain/booking.ex)
- [facility.ex](file://lib/ash_desk/booking_domain/facility.ex)
- [booking_domain.ex](file://lib/ash_desk/booking_domain.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [endpoint.ex](file://lib/ash_desk_web/endpoint.ex)
- [schedule_board_live_test.exs](file://test/ash_desk_web/live/schedule_board_live_test.exs)
</cite>

## Table of Contents
1. [Introduction](#introduction)
2. [Project Structure](#project-structure)
3. [Core Components](#core-components)
4. [Architecture Overview](#architecture-overview)
5. [Detailed Component Analysis](#detailed-component-analysis)
6. [Dependency Analysis](#dependency-analysis)
7. [Performance Considerations](#performance-considerations)
8. [Troubleshooting Guide](#troubleshooting-guide)
9. [Conclusion](#conclusion)

## Introduction
The Live Schedule Board is a Phoenix LiveView that displays today's facility bookings as cards grouped by facility. It shows active, pending, and confirmed counts, marks confirmable bookings according to expiration, and updates every booking change through Phoenix PubSub without a full page reload. Users can confirm or cancel eligible bookings directly from each card, and the entire board refreshes after the change is published.

Key visual characteristics include:
- A header with a live indicator and UTC date summary.
- Facility cards arranged in responsive columns.
- Per-facility pricing, category, tier, cancellation policy, and active-count metadata.
- Booking rows showing time range, price, status badge, expiry, and action buttons.
- Empty states for facilities with no facilities or no today's bookings.

The component renders at the root path and embeds into the application layout through `Layouts.app`.

**Section sources**
- [schedule_board_live.ex:1-30](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L30)
- [schedule_board_live.html.heex:1-45](file://lib/ash_desk_web/live/schedule_board_live.html.heex#L1-L45)

## Project Structure
This feature spans one LiveView module, its HEEx template, and the underlying Ash resources it reads and mutates.

```mermaid
graph TB
  Router["Router<br/>route / to ScheduleBoardLive"] --> LiveView["ScheduleBoardLive<br/>mount, handle_event, load_board"]
  LiveView --> Endpt["Endpoint<br/>Phoenix.PubSub subscription"]
  LiveView --> FacilityRes["Facility resource<br/>read ordered facilities"]
  LiveView --> BookingRes["Booking resource<br/>read today window<br/>update confirm/cancel"]
  LiveView --> Template["HEEx template<br/>board, stats, cards, actions"]
  BookingRes --> Domain["BookingDomain<br/>state machine & notifiers"]
  Domain --> Domain["PubSub notifier<br/>broadcasts booking_changed"]
```

**Diagram sources**
- [router.ex:57-61](file://lib/ash_desk_web/router.ex#L57-L61)
- [schedule_board_live.ex:1-90](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L90)
- [booking.ex:1-60](file://lib/ash_desk/booking_domain/booking.ex#L1-L60)
- [schedule_board_live.html.heex:1-80](file://lib/ash_desk_web/live/schedule_board_live.html.heex#L1-L80)

**Section sources**
- [router.ex:57-61](file://lib/ash_desk_web/router.ex#L57-L61)
- [schedule_board_live.ex:1-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L40)

## Core Components
- **LiveView module**: Loads today's facilities and bookings, groups bookings by facility, computes statistics, marks `confirmable?`, subscribes to PubSub, handles `confirm` and `cancel` events, and reacts to `booking_changed`.
- **HEEx template**: Renders headers, stat chips, facility cards, empty states, and per-booking actions using Tailwind utility classes and helper functions such as `status_badge_class`, `time_range`, and policy/tier labels.
- **Ash resources**: `Facility` and `Booking`. The domain registers read and update actions used by the board.
- **Router entry**: Routes `/` to the LiveView under the browser pipeline.
- **Tests**: Validate rendering, availability of confirm/cancel actions, expired-hidden behavior, and real-time updates across multiple mounted views.

**Section sources**
- [schedule_board_live.ex:1-90](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L90)
- [schedule_board_live.html.heex:1-200](file://lib/ash_desk_web/live/schedule_board_live.html.heex#L1-L200)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [schedule_board_live_test.exs:1-40](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L40)

## Architecture Overview
The board uses Phoenix LiveView + Ash + Phoenix PubSub. The view subscribes when connected, queries facilities and bookings for the current UTC day, transforms the data into `boards` and `stats` assigns, and re-renders whenever a `booking_changed` broadcast arrives.

```mermaid
sequenceDiagram
  participant Browser as "Browser"
  participant Live as "ScheduleBoardLive"
  participant Endpoint as "Phoenix.Endpoint"
  participant Topic as "Phoenix.PubSub topic"
  participant Facility as "Facility resource"
  participant Booking as "Booking resource"

  Browser->>Live: GET "/"
  Live->>Endpoint: subscribe("bookings:changes") if connected
  Live->>Facility: Read all facilities (sorted)
  Live->>Booking: Read bookings inside today UTC window
  Booking-->>Live: Today bookings
  Live-->>Browser: Render HTML with boards, stats, cards
  Browser->>Live: phx-click "confirm" or "cancel"
  Live->>Booking: for_update(confirm or cancel) then update
  Booking-->>Live: success or error
  Live->>Topic: publish "booking_changed"
  Topic->>Live: handle_info(%{event: "booking_changed"})
  Live->>Booking: Reload today window
  Live-->>Browser: Re-render refreshed board
```

**Diagram sources**
- [schedule_board_live.ex:1-90](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L90)
- [schedule_board_live.html.heex:120-200](file://lib/ash_desk_web/live/schedule_board_live.html.heex#L120-L200)
- [booking.ex:100-160](file://lib/ash_desk/booking_domain/booking.ex#L100-L160)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

## Detailed Component Analysis

### ScheduleBoardLive module
- **Module responsibility**: Coordinates mount, real-time subscription, loading logic, event handling, and display helpers.
- **`mount/3` behavior**:
  - Subscribes via `Endpoint.subscribe(@topic)` only when `connected?(socket)` is true.
  - Assigns `page_title`.
  - Calls the private `load_board/1` helper to populate `@day`, `@boards`, and `@stats`.
  - Returns `{ :ok, socket }`.
- **`handle_event("confirm" | "cancel", %{"id" => id}, socket)`**:
  - Delegates to the private `transition/4` function.
- **Private `transition/4`**:
  - Fetches the booking with `Ash.get(Booking, id, actor: nil)`.
  - Applies the appropriate update with `Ash.Changeset.for_update(action, %{}, actor: nil)`.
  - Persists with `Ash.update(actor: nil)`.
  - On success: puts an informational flash and reloads the board.
  - On failure: puts an error flash and reloads the board.
- **Private `handle_info/2`**:
  - Matches `%Phoenix.Socket.Broadcast{event: "booking_changed"}` and returns a new socket with `load_board(socket)`.
  - Ignores other messages.
- **`load_board/1` responsibilities**:
  - Computes `now` as `DateTime.utc_now()`.
  - Defines `day_start` and `day_end` for the current UTC day.
  - Reads all facilities sorted by name ascending.
  - Reads bookings whose interval intersects the current UTC day (`start_time < day_end and end_time > day_start`), sorts by start and end.
  - Maps each booking to a map containing a boolean attribute `confirmable?`: `pending` and `expires_at` still greater than now.
  - Groups bookings by `facility_id`.
  - Builds `boards` list: one entry per facility containing the facility, its bookings, and `active_count` of pending or confirmed bookings.
  - Builds `stats` map with `facilities`, `active`, `pending`, and `confirmed` counts.
  - Assigns `:day`, `:boards`, `:stats`.

```mermaid
flowchart TD
  StartMount["mount/3"] --> Connected{"connected?"}
  Connected -->|Yes| Subscribe["Subscribe to @topic"]
  Connected -->|No| SkipSubscribe["Skip subscription"]
  Subscribe --> AssignTitle["Assign page_title"]
  SkipSubscribe --> AssignTitle
  AssignTitle --> LoadBoard["load_board/1"]
  LoadBoard --> NowCalc["Compute now, day_start, day_end"]
  NowCalc --> ReadFacilities["Read and sort facilities"]
  ReadFacilities --> ReadBookings["Read today-window bookings"]
  ReadBookings --> MapConfirmable["Map confirmable?"]
  MapConfirmable --> GroupFacility["Group by facility_id"]
  GroupFacility --> BuildBoards["Build boards + active_count"]
  BuildBoards --> BuildStats["Build stats"]
  BuildStats --> ReturnSocket["Assign day, boards, stats"]
  ReturnSocket --> Done(["{:ok, socket}"])
```

**Diagram sources**
- [schedule_board_live.ex:15-35](file://lib/ash_desk_web/live/schedule_board_live.ex#L15-L35)
- [schedule_board_live.ex:36-90](file://lib/ash_desk_web/live/schedule_board_live.ex#L36-L90)
- [schedule_board_live.ex:91-135](file://lib/ash_desk_web/live/schedule_board_live.ex#L91-L135)

**Section sources**
- [schedule_board_live.ex:1-135](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L135)

### Event handlers and update propagation
- `handle_event("confirm", ...)`:
  - Calls `transition(socket, id, :confirm, "Booking confirmed.")`.
  - The transition applies the `confirm` update on the booking and returns a flash plus a refreshed board.
- `handle_event("cancel", ...)`:
  - Calls `transition(socket, id, :cancel, "Booking cancelled.")`.
  - Similar flow with the `cancel` action.
- The board publishes and consumes `booking_changed`:
  - The booking resource enables PubSub notifications through its domain configuration.
  - When changes happen anywhere—through the UI, arbiter, admin interface, or scheduled expirer—the change is broadcast over the same topic.
  - The view's `handle_info` matches `booking_changed` and reloads the board, causing every mounted instance to render again.

```mermaid
sequenceDiagram
  participant UI as "User Click"
  participant View as "ScheduleBoardLive.handle_event"
  participant Transition as "ScheduleBoardLive.transition"
  participant BookingRes as "Booking resource"
  participant PubSub as "Phoenix.PubSub"
  participant BoardA as "Board Instance A"
  participant BoardB as "Board Instance B"

  UI->>View: phx-click="confirm"/"cancel"
  View->>Transition: transition(socket, id, action, message)
  Transition->>BookingRes: for_update(action) |> update
  BookingRes-->>Transition: ok updated
  Transition-->>View: put_flash + load_board
  PubSub-->>BoardA: handle_info("booking_changed")
  PubSub-->>BoardB: handle_info("booking_changed")
  BoardA->>BoardA: load_board
  BoardB->>BoardB: load_board
  BoardA-->>UI: Updated HTML
  BoardB-->>UI: Updated HTML
```

**Diagram sources**
- [schedule_board_live.ex:22-60](file://lib/ash_desk_web/live/schedule_board_live.ex#L22-L60)
- [booking.ex:120-160](file://lib/ash_desk/booking_domain/booking.ex#L120-L160)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

**Section sources**
- [schedule_board_live.ex:22-60](file://lib/ash_desk_web/live/schedule_board_live.ex#L22-L60)

### HEEx template structure and assign flow
The template starts with `Layouts.app` and builds:
- Header with live indicator, title, UTC day description, and stat chips rendered by `stat_chip`.
- Empty state when `@boards` is empty.
- Responsive grid for facility articles.
- Each article contains facility details: name, category, tier, capacity, listed hourly rate, cancellation policy, optional premium percentage, and `active_count`.
- Booking list per facility:
  - Each listing gets id `booking-#{booking.id}`.
  - Status icon, wrap class, badge, and card styling come from helpers such as `status_icon`, `status_badge_class`, `status_card_class`, and `status_icon_wrap_class`.
  - Policy label, money formatting, and time helpers are applied via `policy_label`, `money`, `time_range`, `percent`, and `expiry_label`.
  - Action buttons are shown for `pending` and `confirmed` statuses:
    - Confirm button is conditionally rendered only when `booking.confirmable?` is true.
    - Both buttons dispatch `phx-click` events `confirm` and `cancel` and pass `phx-value-id`.
    - Buttons use `phx-disable-with` during click processing.

Accessibility assumptions visible in the template:
- Semantic elements: `header`, `article`, `h1`, `h2`, `ul`, `li`, `dl`, `dt`, `dd`, and proper headings hierarchy.
- Interactive elements use `<button type="button">`.
- Lists use `role="list"`.
- Focus visibility is preserved through focus outline utilities included on actionable buttons.
- Contrast and dark mode classes accompany most color utilities.

Responsive styling assumptions:
- Layout transitions from single-column on small screens to two columns on `lg` and three on `2xl`.
- Header wraps flex items and scales typography with `sm:text-4xl` and `text-3xl`.
- Facility header switches column direction on larger screens.
- Card actions wrap flexibly and maintain readable spacing.

```mermaid
graph LR
  Layout["Layouts.app"] --> Header["Header + Live Badge + Stats"]
  Layout --> Grid["Facility Grid"]
  Grid --> Article["Facility Article"]
  Article --> Details["Facility Details<br/>name, category, tier, capacity, rate"]
  Article --> PolicyRow["Policy Row<br/>policy_label, premium percent, active_count"]
  Article --> Bookings{"Has bookings?"}
  Bookings -->|Yes| List["Booking List"]
  Bookings -->|No| EmptyState["No bookings today"]
  List --> Card["Booking Card<br/>time_range, money, status, expiry"]
  Card --> Actions["Actions<br/>confirm if confirmable?<br/>cancel"]
```

**Diagram sources**
- [schedule_board_live.html.heex:1-80](file://lib/ash_desk_web/live/schedule_board_live.html.heex#L1-L80)
- [schedule_board_live.html.heex:80-200](file://lib/ash_desk_web/live/schedule_board_live.html.heex#L80-L200)

**Section sources**
- [schedule_board_live.html.heex:1-200](file://lib/ash_desk_web/live/schedule_board_live.html.heex#L1-L200)

### Data model relationships relevant to the board
The board depends primarily on `Facility` and `Booking`. The board does not access hidden fields; it reads public attributes and computed display helpers.

```mermaid
erDiagram
  FACILITY {
    uuid id PK
    string name
    string category
    decimal listed_hourly_rate
    integer capacity
    enum required_tier
    enum cancellation_policy
    decimal cancellation_premium
  }

  BOOKING {
    uuid id PK
    uuid facility_id FK
    datetime start_time
    datetime end_time
    integer hours
    decimal agreed_hourly_rate
    decimal total_price
    enum cancellation_policy
    enum status
    datetime expires_at
  }

  FACILITY ||--o{ BOOKING : "bookings grouped by facility_id"
```

**Diagram sources**
- [facility.ex:1-151](file://lib/ash_desk/booking_domain/facility.ex#L1-L151)
- [booking.ex:1-120](file://lib/ash_desk/booking_domain/booking.ex#L1-L120)

## Dependency Analysis
- **LiveView dependencies**:
  - `AshDeskWeb.Endpoint` for subscription.
  - `AshDesk.BookingDomain.Facility` and `AshDesk.BookingDomain.Booking` for reads and updates.
  - Phoenix utilities: `assign`, `put_flash`, `DateTime`, `Calendar`.
- **Resource dependencies**:
  - `Booking` uses `AshStateMachine`, `AshOban`, and PubSub notifier.
  - Booking's JSON API exposes confirm and cancel routes internally, though the board performs server-side update transitions.
- **Routing dependency**:
  - Root path maps directly to `ScheduleBoardLive`.
- **Test dependency**:
  - `live/conn` tests validate initial render, empty state, confirm/cancel buttons, expired-hide rule, and real-time broadcasting between instances.

```mermaid
graph TB
  View["ScheduleBoardLive"] --> E["Phoenix.Endpoint"]
  View --> F["Facility resource"]
  View --> B["Booking resource"]
  B --> SM["AshStateMachine"]
  B --> OB["AshOban"]
  B --> PN["Ash.Notifier.PubSub"]
  R["Router /"] --> View
  Tests["ScheduleBoardLiveTest"] --> View
  Tests --> F
  Tests --> B
```

**Diagram sources**
- [schedule_board_live.ex:1-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L40)
- [booking.ex:1-60](file://lib/ash_desk/booking_domain/booking.ex#L1-L60)
- [router.ex:57-61](file://lib/ash_desk_web/router.ex#L57-L61)
- [schedule_board_live_test.exs:1-40](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L40)

**Section sources**
- [schedule_board_live.ex:1-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L40)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)
- [schedule_board_live_test.exs:1-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L201)

## Performance Considerations
- **Today window filter**: The query filters bookings by intersecting the UTC day range, limiting results compared to reading all bookings unfiltered.
- **Sorting order**: Facilities are sorted by `name`; bookings are sorted by `start_time`, then `end_time` for stable row ordering.
- **Grouping cost**: In-memory grouping uses `Enum.group_by(bookings, & &1.facility_id)`. For large booking sets, this adds an allocation proportional to the number of bookings returned by the filtered query.
- **Counting cost**: Active, pending, and confirmed counts iterate the in-memory booking list; for typical dashboards this is acceptable, but consider database-level aggregation if datasets grow substantially.
- **Subscription scope**: Only one subscription per mounted, connected LiveView is created during `mount`.
- **Real-time efficiency**: Broadcasting triggers a full board reload rather than diff-only patching. Keep mutation operations infrequent and ensure backend indexing supports the today filter.

[No sources needed since this section provides general guidance]

## Troubleshooting Guide

### Board does not show today's bookings
- Verify the current device clock timezone versus UTC. The board explicitly computes `DateTime.utc_now()` and calculates the UTC day window. Apparent “missing” bookings may result from non-UTC local times outside the calculated window.
- Confirm that the booking `start_time` and `end_time` overlap the UTC day boundaries used by the query.
- Check the endpoint and PubSub configuration. Subscription requires the Phoenix Endpoint module imported by `schedule_board_live.ex`.

**Section sources**
- [schedule_board_live.ex:91-135](file://lib/ash_desk_web/live/schedule_board_live.ex#L91-L135)
- [endpoint.ex](file://lib/ash_desk_web/endpoint.ex)

### Confirm or Cancel buttons do nothing
- Ensure the button ID reference matches the element id generated by the template: `#booking-#{booking.id}`.
- Confirm `phx-click` events match exactly `"confirm"` and `"cancel"`.
- Check browser console errors for failed JavaScript payload transmission or malformed `phx-value-id`.
- Verify that `transition` successfully resolves the booking by id and that the update succeeds or surfaces an error flash.

**Section sources**
- [schedule_board_live.html.heex:120-200](file://lib/ash_desk_web/live/schedule_board_live.html.heex#L120-L200)
- [schedule_board_live.ex:22-60](file://lib/ash_desk_web/live/schedule_board_live.ex#L22-L60)

### Booking changes do not propagate to other open boards
- Confirm both boards subscribed to the same topic: the LiveView uses the module-level `@topic = "bookings:changes"`.
- Ensure `connected?(socket)` succeeded so `Endpoint.subscribe(@topic)` ran; disconnected sockets skip subscription.
- Validate that the source of the change publishes `booking_changed`. Resource-level changes rely on domain-level notifier configuration and `AshNotifier.PubSub`.
- Look for duplicate topic names between environments if one board updates while another does not.

**Section sources**
- [schedule_board_live.ex:1-40](file://lib/ash_desk_web/live/schedule_board_live.ex#L1-L40)
- [booking_domain.ex:1-32](file://lib/ash_desk/booking_domain.ex#L1-L32)

### Confirmed button appears but cannot be clicked
- The confirm button is only rendered when `booking.status == :pending` and `expires_at` is still greater than `now`. If `expires_at` has passed, the button is absent by design.
- Tests verify that past-due pending bookings hide the confirm button but keep the cancel button present.

**Section sources**
- [schedule_board_live.ex:105-120](file://lib/ash_desk_web/live/schedule_board_live.ex#L105-L120)
- [schedule_board_live_test.exs:100-160](file://test/ash_desk_web/live/schedule_board_live_test.exs#L100-L160)

### Style customization through Tailwind and CSS layers
- Primary styling uses Tailwind utility classes in the HEEx markup for spacing, colors, borders, hover transitions, dark mode classes, and responsive breakpoints.
- Visual tokens for status cards, badges, dots, and icons are provided as helper strings in the LiveView module.
- Global fonts, base styles, and custom components can be extended in the asset CSS layer without modifying the Tailwind utilities directly.
- When customizing, prefer adding higher-level utility overrides or extending theme values before inserting ad-hoc inline styles.
- Cross-browser considerations for WebSocket-based reactivity:
  - Ensure modern browser support for LiveView’s WebSocket channel.
  - Avoid third-party scripts that detach DOM nodes unexpectedly during `phx-update`-driven re-renders.
  - Use developer tools to inspect Network → WS frames when verifying PubSub-driven refresh behavior.

[No sources needed since this section provides general guidance]

## Usage Examples

### Embedding the route in the router
The board is exposed at the root path within the browser pipeline:

- Route definition path: `/`
- Handler module: `AshDeskWeb.ScheduleBoardLive`

The example below shows how the route is configured conceptually. Replace or adjust only the mapping line if your router differs.

- Example file reference: [router.ex:57-61](file://lib/ash_desk_web/router.ex#L57-L61)

### Testing patterns for mounted state and events
Use `Phoenix.LiveViewTest.live/2` to obtain the view process and rendered HTML. Common assertions include:
- Page title or keyword text is present.
- Facility name, category, tier, capacity, and formatted price appear.
- Booking card id exists and contains the status text.
- Confirm and cancel buttons exist under the expected card selector.
- Expired pending bookings hide the confirm button but retain the cancel button.
- Two independent mounts react to each other's mutations through PubSub.

Example test references:
- Initial render, card presence, button availability: [schedule_board_live_test.exs:25-80](file://test/ash_desk_web/live/schedule_board_live_test.exs#L25-L80)
- Empty state when no bookings exist: [schedule_board_live_test.exs:82-98](file://test/ash_desk_web/live/schedule_board_live_test.exs#L82-L98)
- Hidden confirm button for overdue pending bookings: [schedule_board_live_test.exs:100-160](file://test/ash_desk_web/live/schedule_board_live_test.exs#L100-L160)
- Real-time multi-view confirmation, cancellation, and expiry broadcasts: [schedule_board_live_test.exs:162-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L162-L201)

**Section sources**
- [router.ex:57-61](file://lib/ash_desk_web/router.ex#L57-L61)
- [schedule_board_live_test.exs:1-201](file://test/ash_desk_web/live/schedule_board_live_test.exs#L1-L201)

## Conclusion
The Live Schedule Board cleanly combines Phoenix LiveView, Ash resources, and PubSub to provide a reactive scheduling experience. Its mounting logic isolates a deterministic UTC-day window, organizes data per facility, and derives clear counts and confirmability flags. User actions trigger controlled state transitions and broadcast updates so all open boards stay synchronized. Styling relies on responsive Tailwind utilities while semantic HTML and explicit button roles help maintain usability across devices. For production usage, verify the PubSub topic name, endpoint connectivity, and timezone alignment when diagnosing missing or stale updates.

[No sources needed since this section summarizes without analyzing specific files]