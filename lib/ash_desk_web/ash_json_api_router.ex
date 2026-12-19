defmodule AshDeskWeb.AshJsonApiRouter do
  use AshJsonApi.Router,
    domains: [AshDesk.BookingDomain],
    open_api: "/open_api"
end
