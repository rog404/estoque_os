defmodule EstoqueOS.Repo do
  # The adapter is fixed when this module compiles, so the offline Windows build
  # (LOCAL_DB=sqlite) compiles against SQLite while the cloud build stays on
  # Postgres. Selected in config/config.exs; defaults to Postgres.
  use Ecto.Repo,
    otp_app: :estoque_os,
    adapter: Application.compile_env(:estoque_os, :ecto_adapter, Ecto.Adapters.Postgres)
end
