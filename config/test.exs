import Config

config :ash_desk, Oban, testing: :manual

# Keep the shared test default IP well above the volume of POST requests the
# existing suite makes; rate-limit tests override this and reset buckets.
config :ash_desk, :negotiation_rate_limit,
  limit: 1_000,
  window_ms: 60_000

config :ash,
  policies: [show_policy_breakdowns?: true],
  keyset_signing_secret: "i8Y/gIvfPf3WA9YQi/Vcwq05zAe+y7I6v+AjxPT5Mbk",
  disable_async?: true

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
test_repo_config =
  if database_url = System.get_env("DATABASE_URL_TEST") do
    [url: database_url, ssl: true]
  else
    [
      username: "postgres",
      password: "postgres",
      hostname: "localhost",
      database: "ash_desk_test#{System.get_env("MIX_TEST_PARTITION")}"
    ]
  end

config :ash_desk,
       AshDesk.Repo,
       Keyword.merge(test_repo_config,
         pool: Ecto.Adapters.SQL.Sandbox,
         pool_size: max(System.schedulers_online() * 2, 10),
         queue_target: 5_000,
         queue_interval: 10_000,
         ownership_timeout: 120_000
       )

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :ash_desk, AshDeskWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "FerlTR+Hf14mhPqUWt181DjXkw1+ZnbZb5ORE5ImoqCDO9TuVHiWNCf6naMes5Yq",
  server: false

# In test we don't send emails
config :ash_desk, AshDesk.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
