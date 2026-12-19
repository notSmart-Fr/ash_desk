# Static `.json` MIME note (Weekend 3)

`config/config.exs` previously mapped the `json` extension to
`application/vnd.api+json` globally so early hand-written static `.json` files
went out with the JSON:API vendor type. That made ordinary static JSON assets
(for example `agent-manifest.json` and `.well-known/agent-facts.json`) use the
vendor media type even though only the API is JSON:API.

The MIME configuration now is:

- `extensions: %{"json" => "application/json"}` so `Plug.Static` serves static
  `.json` files as `application/json`.
- `types: %{"application/vnd.api+json" => ["json"]}` kept, so Phoenix
  `accepts` negotiation for `application/vnd.api+json` and the `+json` suffix
  still resolve to `json`.

AshJsonApi responses and the thin `/api/facilities` controller set
`application/vnd.api+json` explicitly with `put_resp_content_type(..., nil)`,
so API content types are unchanged.
