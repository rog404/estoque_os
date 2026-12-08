defmodule EstoqueOS.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # Offline desktop build only: create/upgrade the schema before anything
    # queries it. The cloud deploy migrates in its own step.
    if Application.get_env(:estoque_os, :auto_migrate, false), do: EstoqueOS.Release.migrate()

    children = [
      EstoqueOSWeb.Telemetry,
      EstoqueOS.Repo,
      EstoqueOS.Accounts.LoginThrottle,
      {DNSCluster, query: Application.get_env(:estoque_os, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: EstoqueOS.PubSub},
      EstoqueOSWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: EstoqueOS.Supervisor]

    with {:ok, pid} <- Supervisor.start_link(children, opts) do
      # Repo is up now, so a first admin can be inserted on an empty base.
      if Application.get_env(:estoque_os, :seed_admin, false), do: EstoqueOS.Release.seed_admin()
      {:ok, pid}
    end
  end

  @impl true
  def config_change(changed, _new, removed) do
    EstoqueOSWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
