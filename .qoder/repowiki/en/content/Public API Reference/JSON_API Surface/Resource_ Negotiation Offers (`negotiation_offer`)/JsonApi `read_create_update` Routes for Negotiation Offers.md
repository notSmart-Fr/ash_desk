# JsonApi `read/create/update` Routes for Negotiation Offers

<cite>
**Referenced Files in This Document**
- [negotiation_offer.ex](file://lib/ash_desk/booking_domain/negotiation_offer.ex)
- [router.ex](file://lib/ash_desk_web/router.ex)
- [ash_json_api_router.ex](file://lib/ash_desk_web/ash_json_api_router.ex)
- [config.exs](file://config/config.exs)
- [mix.exs](file://mix.exs)
- [negotiation_offer_test.exs](file://test/ash_desk/negotiation_offer_test.exs)
</cite>

## Table of Contents
1. [Introduction](#introduction)
2. [Project Structure and Route Registration](#project-structure-and-route-registration)
3. [Route Matrix](#route-matrix)
4. [Accept Scopes: `create` versus `update`](#accept-scopes-create-versus-update)
5. [Authentication, Authorization, and Read Exposure](#authentication-authorization-and-read-exposure)
6. [Example Requests and Responses](#example-requests-and-responses)
7. [Relationship to the Higher-Level `/negotiations` Arbiter](#relationship-to-the-higher-level-negotiations-arbiter)
8. [Dependency Analysis](#dependency-analysis)
9. [Troubleshooting Guide](#troubleshooting-guide)
10. [Conclusion](#conclusion)

## Introduction

This document specifies how the `NegotiationOffer` resource exposes standard JSON:API routes through AshJsonApi, and how its default `read`, `create`, and `update` actions behave under two path prefixes:

- Long prefix: `/api/json/negotiation_offers`
- Short prefix: `/api/negotiation_offers`

The resource participates in the deterministic negotiation arbiter described in its own documentation: it records one attempt per `(caller_fingerprint, facility_id, start_time, hours)` combination, computes an accepted hourly rate from the facility's public pricing rules, optionally creates a booking, and records post-attempt outcome state such as whether the offer agreed, at what rate, whether it consumed the caller's anti-probing budget, and which related booking belongs to it.

The central distinction documented here is that the `create` action accepts the full offer-invocation shape, while `update` only accepts four post-attempt state fields. The `read` action additionally has restrictive access policy behavior, so callers must understand both the field-level accept lists and the authorization requirements before relying on listing or retrieving individual offers.

## Project Structure and Route Registration

Two Phoenix scopes forward matching requests to the same AshJsonApi router, and that router registers the `BookingDomain` domain containing `NegotiationOffer`.

| Path scope | Pipeline | Router target | Effective JsonApi namespace |
|---|---|---|---|
| `/api/json/*` | `:api`, accepting `application/json` | `AshDeskWeb.AshJsonApiRouter` | Default short name `negotiation_offer` |
| `/api/*` | `:api`, accepting `application/json` | Same `AshDeskWeb.AshJsonApiRouter` | Same `negegotiation_offer` |

Both scopes apply the `:api` pipeline whose only explicit constraint is `plug :accepts, ["json"]`, so the incoming request's `Accept` header must include the application's JSON type. Configuration adds `"json"` → `application/json` and maps the vendor JSON:API type `application/vnd.api+json` to the `"json"` extension used by Phoenix routing. Consequently, clients may use either media type, but Phoenix must recognize the request as JSON for the `:api` pipeline to accept it.

The router does not define explicit `GET`, `POST`, or `PUT/PATCH` segments for negotiation offers. It forwards the remaining path directly to `AshJsonApi.Router`, which derives the standard plural-resource URL conventions from the domain, resource, and action configuration.

```mermaid
graph TB
    Client["JSON:API Client"] --> ApiPrefix["/api/json prefix"]
    Client --> ApiShort["/api prefix"]
    ApiPrefix --> ApiPipeline[":api plug accepting json"]
    ApiShort --> ApiPipeline
    ApiPipeline --> JsonApiRouter["AshDeskWeb.AshJsonApiRouter"]
    JsonApiRouter --> BookingDomain["AshDesk.BookingDomain"]
    BookingDomain --> NegotiationOffer["NegotiationOffer resource"]
    NegotiationOffer --> ReadAction[":read primary action"]
    NegotiationOffer --> CreateAction[":create primary action"]
    NegotiationOffer --> UpdateAction[":update primary action"]
```

**Diagram sources**
- [router.ex:20-37](file://lib/ash_desk_web/router.ex#L20-L37)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:95-117](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L95-L117)

**Section sources**
- [router.ex:20-37](file://lib/ash_desk_web/router.ex#L20-L37)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [config.exs:35-41](file://config/config.exs#L35-L41)
- [mix.exs:57-58](file://mix.exs#L57-L58)

## Route Matrix

The table below summarizes every requested route, including its method, canonical URL form, relevant action, body behavior, and effective field permissions.

| HTTP method | Long prefix URL | Short prefix URL | Action | Primary behavior | Accepted input fields |
|---|---|---|---|---|---|
| `GET` | `/api/json/negotiation_offers` | `/api/negotiation_offers` | `:read` | Returns negotiation attempts belonging to the current page filter; returns an error unless authorized | No client fields are written. Only attributes marked `public? true` appear in response data. |
| `POST` | `/api/json/negotiation_offers` | `/api/negotiation_offers` | `:create` | Attempts to insert a new offer row and can be used by administrative tooling to write complete attempt records | `facility_id`, `start_time`, `hours`, `max_budget`, `caller_fingerprint`, `include_flexible_cancellation`, `outcome`, `agreed_hourly_rate`, `booking_id`, `counts_as_probe` |
| `PUT` / `PATCH` | `/api/json/negotiation_offers/:id` | `/api/negotiation_offers/:id` | `:update` | Updates post-attempt outcome metadata on one existing offer row | `outcome`, `agreed_hourly_rate`, `booking_id`, `counts_as_probe` |
| `POST` | `/api/negotiations` | Not registered under this path | Custom `submit_offer` action | Deterministic arbiter invocation, not one of the three standard CRUD routes covered here | Positional arguments mapped into `facility_id`, `start_time`, `hours`, `max_budget`, `caller_fingerprint`, `include_flexible_cancellation` |

Important notes derived from the registration logic:

- The `GET` list URL is plural: `/api/.../negotiation_offers`, without an `:id`.
- The `PUT`/`PATCH` update URL requires an `:id` segment.
- POST to the collection creates; PATCH or PUT to the collection is not part of this route matrix.
- The custom POST to `/negotiations` is scoped under the long prefix as `/api/json/negotiations`, because it is declared in the resource's own `json_api.routes` block rather than as a standard JSON:API member action.
- The short-prefix equivalent of the custom arbiter action would be `/api/negotiations`, not `/api/negotiation_offers`.
- Although the `create` action accepts the four outcome-related fields listed above, direct POST creation is also subject to the policy requiring an admin actor and to resource-level validations such as the unique offer identity. Clients should therefore prefer the higher-level arbiter action for ordinary negotiations.

**Section sources**
- [negotiation_offer.ex:95-125](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L95-L125)
- [router.ex:20-37](file://lib/ash_desk_web/router.ex#L20-L37)
- [negotiation_offer.ex:336-354](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L336-L354)

## Accept Scopes: `create` versus `update`

### `create` field list

The primary create action accepts ten fields:

| Field | Meaning for creation | Typical direction |
|---|---|---|
| `facility_id` | Target facility for pricing rule evaluation | Client-provided |
| `start_time` | Future slot being negotiated | Client-provided |
| `hours` | Slot duration in hours | Client-provided |
| `max_budget` | Upper bound used to derive price when the client cannot cover the public quote | Client-provided |
| `caller_fingerprint` | Canonicalized caller identity used for deduplication and probing budgets | Client-provided |
| `include_flexible_cancellation` | Selects flexible cancellation pricing when supported | Client-provided |
| `outcome` | Intentional override value inserted with the attempt row | Usually administrative or programmatic |
| `agreed_hourly_rate` | Recorded agreed price per hour | Usually administrative or programmatic |
| `booking_id` | Related booking record identifier | Usually administrative or programmatic |
| `counts_as_probe` | Whether this attempt consumes anti-probing budget | Usually administrative or programmatic |

Because these four post-attempt fields appear in the `create` accept list, direct POST construction of a fully populated negotiation attempt row is possible when the caller satisfies the admin authorization requirement.

### `update` field list

The primary update action accepts exactly four fields:

| Field | Role after offer submission | Why it is absent from create |
|---|---|---|
| `outcome` | Final arbiter verdict: `:agreed`, `:rejected`, or `:conflict` | Computed by settlement logic, not supplied at insertion time |
| `agreed_hourly_rate` | Hourly price recorded for the successful agreement | Derived as public quote or `max_budget / hours` rounded down to cents |
| `booking_id` | ID of the pending booking created by an agreement | Created as part of settlement |
| `counts_as_probe` | Probe-flag reset or correction flag | Set according to whether the agreed rate is below the public quote |

### Why the scopes differ

The two accept scopes reflect two distinct phases of a negotiation attempt:

1. **Invocation phase.** `create` accepts everything needed to declare an attempt and, if necessary, pre-populate its final fields. The presence of `outcome`, `agreed_hourly_rate`, `booking_id`, and `counts_as_probe` makes the row self-describing even when created outside the normal arbiter flow.
2. **Post-settlement phase.** `update` is intended for later mutation after the attempt exists. By allowing only outcome-related fields, it communicates that no other request parameters — especially `start_time`, `hours`, or `max_budget` — should be reinterpreted as new negotiation inputs.

The important operational consequence is asymmetry: updating a row does not accept negotiation-input fields such as `max_budget`. Conversely, creating a row does accept outcome-related fields, so direct POST usage must be treated as writing an entire attempt record, not as issuing a negotiation proposal.

| Concern | `create` | `update` |
|---|---|---|
| Input fields accepted | Ten fields including negotiation parameters and outcome fields | Four outcome-only fields |
| Intended caller role | Administrative or test harness | Resource owner or administrative tooling |
| Outcome fields present | Yes | Yes |
| Negotiation-input fields present | Yes | No |
| Relationship fields accepted | No, relationships are configured separately | No |
| Validation still enforced | Yes | Yes |

**Section sources**
- [negotiation_offer.ex:112-125](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L112-L125)
- [negotiation_offer.ex:127-136](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L127-L136)
- [negotiation_offer.ex:336-354](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L336-L354)

## Authentication, Authorization, and Read Exposure

### Access policy summary

All three standard routes require an administrator actor:

| Action | Policy effect |
|---|---|
| `:read` | Restricted access; requires `actor.admin == true` |
| `:create` | Restricted access; requires `admin == true` |
| `:update` | Restricted access; requires `admin == true` |

Requests without an admin actor receive an authorization failure through the JSON:API error machinery instead of performing the database operation.

### Public attribute exposure

Every stored attribute except the hidden primary key is explicitly marked `public? true`:

- `start_time`
- `hours`
- `max_budget`
- `caller_fingerprint`
- `counts_as_probe`
- `include_flexible_cancellation`
- `outcome`
- `agreed_hourly_rate`
- `booking_id`
- Timestamp columns

The `:id` primary key is always part of the resource identity and appears in resource addressing. Because these attributes are public, `read` and `update` payloads do not strip them by design. However, read responses additionally respect pagination, keyset selection, filtering, and relationship loading controls. Unless a caller explicitly includes the facility relationship, the response contains the foreign-key reference `facility_id` rather than facility pricing details.

Read results are not unfiltered by default unless the caller supplies filters, page size, or sorts. An unrestricted list read by an unauthorized caller fails before reaching the row projection, while an authorized list read returns whatever the request selects within the resource schema.

```mermaid
flowchart TD
    Request["HTTP request with JSON Accept"] --> Auth["Authorization check"]
    Auth --> Authorized{"Actor is admin?"}
    Authorized -->|No| Forbidden["Return JSON:API authorization error"]
    Authorized -->|Yes| Method{"Request method"}
    Method -->|"GET collection"| List["Execute :read"]
    Method -->|"POST collection"| Create["Validate and run :create accept list"]
    Method -->|"PUT/PATCH member"| Update["Validate and run :update accept list"]
    Create --> Row["Insert or reject attempt row"]
    Update --> UpdateRow["Update outcome metadata only"]
    List --> Response["Return public attributes filtered by request"]
    Row --> Response
    UpdateRow --> Response
```

**Diagram sources**
- [negotiation_offer.ex:201-220](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L220)
- [negotiation_offer.ex:222-263](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L222-L263)

**Section sources**
- [negotiation_offer.ex:201-220](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L220)
- [negotiation_offer.ex:222-263](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L222-L263)

## Example Requests and Responses

The following examples illustrate the documented JSON:API shapes. They describe the structural content rather than literal production wire formats.

### Listing offers

An authorized client can list negotiation attempts:

| Property | Value |
|---|---|
| Method | `GET` |
| Long prefix | `/api/json/negotiation_offers` |
| Short prefix | `/api/negotiation_offers` |
| Required header | `Accept: application/json` or `Accept: application/vnd.api+json` |
| Body | None |
| Required caller context | Admin actor in the Ash request context |

A successful response contains a collection entry for each selected offer. Each entry includes the resource `id`, stored negotiation inputs, outcome state, timestamps, and the referenced `facility_id`. A rejected or unauthorized request follows the project's JSON error rendering path and respects `redact_sensitive_values_in_errors?: true`.

Typical response entry fields returned by a normal read include:

- `id`
- `facility_id`
- `start_time`
- `hours`
- `max_budget`
- `caller_fingerprint`
- `include_flexible_cancellation`
- `outcome`
- `agreed_hourly_rate`
- `booking_id`
- `counts_as_probe`
- `inserted_at` and `updated_at`

### Creating a negotiated offer row

Direct creation writes all fields from the `create` accept list:

| Property | Value |
|---|---|
| Method | `POST` |
| Long prefix | `/api/json/negotiation_offers` |
| Short prefix | `/api/negotiation_offers` |
| Required headers | `Content-Type: application/json` and JSON `Accept` |
| Accepted top-level fields | Negotiation parameters plus outcome metadata |
| Required caller context | Admin actor |
| Validation source | Resource constraints, identities, and policies |

A typical request payload contains one or more fields from:

- `facility_id`
- `start_time`
- `hours`
- `max_budget`
- `caller_fingerprint`
- `include_flexible_cancellation`
- Optional `outcome`, `agreed_hourly_rate`, `booking_id`, and `counts_as_probe`

The unique offer identity allows at most one attempt per `(caller_fingerprint, facility_id, start_time, hours)` combination. If that exact combination already exists, the request fails during validation before inserting another identical attempt row. Note that the identity deliberately excludes `include_flexible_cancellation`; changing the flexibility option does not create a second allowed identity.

### Updating outcome state

Updating a submitted negotiation converts post-attempt results back into the persisted row:

| Property | Value |
|---|---|
| Method | `PUT` or `PATCH` |
| Long prefix | `/api/json/negotiation_offers/:id` |
| Short prefix | `/api/negotiation_offers/:id` |
| Required headers | JSON `Accept` and content type |
| Path parameter | Existing offer `id` |
| Allowed body fields | `outcome`, `agreed_hourly_rate`, `booking_id`, `counts_as_probe` |
| Required caller context | Admin actor |

A typical update request changes only the outcome-related fields while leaving negotiation-time parameters untouched. Because `update` does not accept `max_budget`, `start_time`, or `hours`, attempting to change those values through the standard update route fails field validation rather than re-running negotiation pricing.

The most common successful update is an agreement transition, where the server records:

- `outcome` as `:agreed`
- `agreed_hourly_rate` as the computed hourly amount
- `booking_id` as the created booking UUID
- `counts_as_probe` according to the comparison between the agreed rate and the applicable public quote

A rejection or conflict update similarly sets `outcome`, possibly clearing `booking_id`, adjusting `agreed_hourly_rate`, and preserving or correcting `counts_as_probe`.

**Section sources**
- [negotiation_offer.ex:112-125](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L112-L125)
- [negotiation_offer.ex:127-136](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L127-L136)
- [negotiation_offer.ex:275-280](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L275-L280)
- [negotiation_offer.ex:454-468](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L454-L468)
- [negotiation_offer_test.exs:36-46](file://test/ash_desk/negotiation_offer_test.exs#L36-L46)

## Relationship to the Higher-Level `/negotiations` Arbiter

The negotiation-offer JsonApi routes operate at the attempt-record level, while the higher-level arbiter represents the business workflow.

| Aspect | Standard JSON:API routes | Higher-level arbiter |
|---|---|---|
| Canonical endpoint | `/api/json/negotiation_offers` or `/api/negotiation_offers` | `/api/json/negotiations` |
| Short prefix arbiter path | `/api/negotiations` | `/api/negotiations` |
| Invocation form | Collection `POST` and member `PUT`/`PATCH` | Named action `submit_offer` |
| Primary responsibility | Insert, read, and mutate negotiation attempt rows | Evaluate pricing, enforce probe budgets, create bookings, record settlement |
| Pricing calculation | Not performed | Fully deterministic and policy-driven |
| Booking creation | Optional through `booking_id` in payload | Automatic on agreement |
| Probe-budget enforcement | Not inherent to the route itself | Enforced atomically inside the arbiter |
| Recommended use case | Administrative inspection, audit replay, and post-attempt state correction | Ordinary agent submissions |

The arbiter is the recommended entry point for live agents because it normalizes fingerprints, validates the future window, enforces duplicates and concurrency, limits probe consumption, calculates the correct cancellation-policy-adjusted public quote, creates the pending booking on agreement, and finally records outcome state through the same `:update` action exposed at the member route.

The resource declares the arbiter mapping as:

- `route :post, "/negotiations", :submit_offer`

This means the named action is reachable as:

- `POST /api/json/negotiations`
- `POST /api/negotiations`

Its arguments are the six logical parameters described in the module documentation: facility identifier, start time, hours, maximum budget, caller fingerprint, and optional flexible cancellation flag. The tests assert expected agreement fields such as `status`, `agreed_rate`, `total_price`, `cancellation_policy`, `expires_at`, `booking_id`, and `status_url`, confirming that the arbiter response envelope is richer and semantically oriented toward execution outcomes rather than raw resource persistence.

When investigating a failed negotiation, the operational procedure is:

1. Submit through `POST /api/negotiations`.
2. Inspect the resulting attempt row through the offer list route.
3. Confirm `outcome`, `agreed_hourly_rate`, `booking_id`, and `counts_as_probe`.
4. Use the member update route only for corrected post-settlement mutations that the arbiter did not perform.

```mermaid
sequenceDiagram
    participant Client as "Client"
    participant Arbiter as "POST /api/json/negotiations"
    participant Domain as "NegotiationOffer domain"
    participant OfferRows as "NegotiationOffer rows"
    participant Bookings as "Booking resource"

    Client->>Arbiter: "Submit facility, start_time, hours, max_budget, caller_fingerprint, flexible"
    Arbiter->>Domain: "submit_offer"
    Domain->>OfferRows: "Check duplicate attempt identity"
    Domain->>OfferRows: "Conditionally claim attempt"
    alt Successful fee evaluation
        Domain->>Bookings: "Create pending booking"
        Bookings-->>Domain: "booking_id"
        Domain->>OfferRows: "Record outcome via update"
        OfferRows-->>Domain: "Updated attempt row"
        Domain-->>Client: "Agreement result"
    else Budget below floor or limit reached
        Domain->>OfferRows: "Record rejection"
        OfferRows-->>Domain: "Updated attempt row"
        Domain-->>Client: "Generic rejection result"
    end
```

**Diagram sources**
- [negotiation_offer.ex:95-117](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L95-L117)
- [negotiation_offer.ex:336-354](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L336-L354)
- [negotiation_offer_test.exs:36-46](file://test/ash_desk/negotiation_offer_test.exs#L36-L46)

**Section sources**
- [negotiation_offer.ex:95-117](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L95-L117)
- [negotiation_offer.ex:336-354](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L336-L354)
- [negotiation_offer_test.exs:36-46](file://test/ash_desk/negotiation_offer_test.exs#L36-L46)

## Dependency Analysis

The routing dependency chain connects Phoenix plumbing to the Ash resource layer.

```mermaid
graph LR
    PhoenixRouter["Phoenix Router"] --> ApiLong["/api/json scope"]
    PhoenixRouter --> ApiShort["/api scope"]
    ApiLong --> JsonApiRouter["AshJsonApiRouter"]
    ApiShort --> JsonApiRouter
    JsonApiRouter --> Domain["BookingDomain"]
    Domain --> Resource["NegotiationOffer"]
    Resource --> Read["read action"]
    Resource --> Create["create action"]
    Resource --> Update["update action"]
    Resource --> Submit["submit_offer action"]
    Read --> Repo["Data Layer"]
    Create --> Identity["Unique offer identity"]
    Submit --> Claim["Conditional claim SQL"]
    Claim --> Settle["Settlement logic"]
    Settle --> Update
```

**Diagram sources**
- [router.ex:20-37](file://lib/ash_desk_web/router.ex#L95-L117)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:95-117](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L95-L117)

### Coupling Summary

- The Web router depends only on `AshJsonApi.Router`. It has no knowledge of negotiation business logic.
- `AshJsonApi.Router` depends on `BookingDomain`.
- `BookingDomain` contains `NegotiationOffer`.
- `NegotiationOffer` depends on `Facility`, `Booking`, and `Repo`.
- Policies restrict all three standard JsonApi actions to admin actors, while the arbiter action authorizes unconditionally.
- Settlement uses the same `:update` action internally, making the member route and the internal code path compatible.

**Section sources**
- [router.ex:20-37](file://lib/ash_desk_web/router.ex#L20-L37)
- [ash_json_api_router.ex:1-5](file://lib/ash_desk_web/ash_json_api_router.ex#L1-L5)
- [negotiation_offer.ex:95-117](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L95-L117)
- [negotiation_offer.ex:201-220](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L220)
- [negotiation_offer.ex:454-468](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L454-L468)

## Troubleshooting Guide

| Symptom | Likely cause | Resolution |
|---|---|---|
| 401 or authorization error on any offer route | Missing admin actor context | Ensure the client request establishes an Ash actor with `admin: true` |
| `Accept` rejected by routing | Pipeline expects JSON | Include `application/json` or `application/vnd.api+json` |
| `POST` accepts outcome fields unexpectedly | `create` accept list intentionally includes outcome fields | Treat POST as full-row construction; use arbiter action for ordinary negotiations |
| `PATCH` or `PUT` rejects `max_budget` | `update` accept list is outcome-only | Supply outcome fields only; resubmit the arbiter call for pricing changes |
| Duplicate POST rejection | Exact unique offer identity already exists | The route enforces one attempt per caller, facility, start time, and hours |
| Unauthorized list read | Read policy requires admin | Authorize the reader as an admin actor |
| Unexpected `outcome` value | Direct `create` can set outcome | Verify whether the row was produced by the arbiter or injected programmatically |
| Incorrect probe count after manual mutation | `counts_as_probe` affects rolling-window budget | Correct it only through the admin update route after confirming intent |
| `booking_id` remains null | Rejection or conflict outcome | Inspect `outcome`; agreements populate `booking_id`, while rejections leave it empty |
| Arbiter response differs from raw resource read | Arbiter wraps decision results | Read the JSON:API resource only after the arbiter call to confirm persisted state |

Common defensive checks when using these routes directly:

- Always authorize calls as an admin actor.
- Prefer `POST /api/json/negotiations` for genuine proposals.
- Use the member `PUT`/`PATCH` route only for outcome metadata.
- Validate `outcome` against `:agreed`, `:rejected`, or `:conflict` before persisting.
- Clear `booking_id` explicitly when setting non-agreement outcomes.
- Confirm `counts_as_probe` reflects whether the agreed rate falls below the applicable public quote.

**Section sources**
- [negotiation_offer.ex:112-136](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L112-L136)
- [negotiation_offer.ex:201-220](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L201-L220)
- [negotiation_offer_ex:275-280](file://lib/ash_desk/booking_domain/negotiation_offer.ex#L275-L280)
- [negotiation_offer_test.exs:36-46](file://test/ash_desk/negotiation_offer_test.exs#L36-L46)

## Conclusion

The `NegotiationOffer` resource publishes three standard JSON:API entry points under both `/api/json` and `/api`, but they serve different purposes:

- `GET /api/json/negotiation_offers` and `/api/negotiation_offers` expose negotiation attempt records to authorized admins.
- `POST /api/json/negotiation_offers` and `/api/negotiation_offers` can construct full attempt rows, including outcome fields, but should normally be avoided by ordinary callers in favor of the arbiter.
- `PUT` or `PATCH` to `/api/json/negotiation_offers/:id` and `/api/negotiation_offers/:id` mutates only outcome metadata.

The narrower `update` accept list exists because outcome state belongs to the post-settlement phase. Those four fields represent the finalized result of a negotiation attempt, not the input that initiated it. Meanwhile, `read` does not hide internal fields beyond standard access control, filtering, and relationship selection; its principal restriction is the admin-only authorization policy.

For robust integration, clients should treat the arbiter as the authoritative negotiation interface, reserve the standard JsonApi routes for inspection and post-attempt correction, and keep the `create`-vs-`update` field asymmetry in mind when interpreting request bodies and errors.