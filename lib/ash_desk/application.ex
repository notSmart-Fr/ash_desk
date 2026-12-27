defmodule AshDesk.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      AshDeskWeb.Telemetry,
      AshDesk.Repo,
      {Oban,
       AshOban.config(
         Application.fetch_env!(:ash_desk, :ash_domains),
         Application.fetch_env!(:ash_desk, Oban)
       )},
      # Start a worker by calling: AshDesk.Worker.start_link(arg)
      # {AshDesk.Worker, arg},
      # Start to serve requests, typically the last entry
      {DNSCluster, query: Application.get_env(:ash_desk, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: AshDesk.PubSub},
      AshDesk.NegotiationRateLimit,
      AshDeskWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: AshDesk.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    AshDeskWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
