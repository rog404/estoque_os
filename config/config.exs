import Config

config :estoque_os, :scopes,
  user: [
    default: true,
    module: EstoqueOS.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: EstoqueOS.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :estoque_os,
  namespace: EstoqueOS,
  ecto_repos: [EstoqueOS.Repo],
  generators: [timestamp_type: :utc_datetime]

# The offline Windows desktop binary runs against a local SQLite file instead of
# Postgres. An Ecto repo's adapter is fixed when the Repo module compiles, so the
# choice is made here, at compile time, from LOCAL_DB. The cloud build leaves
# LOCAL_DB unset and stays on Postgres. See docs/desktop-spike.md.
desktop_build? = System.get_env("LOCAL_DB") == "sqlite"

config :estoque_os,
  desktop_build?: desktop_build?,
  ecto_adapter: if(desktop_build?, do: Ecto.Adapters.SQLite3, else: Ecto.Adapters.Postgres)

# Letterhead printed on the donation certificates. Placeholders, deliberately:
# this repository is public, and the real registration and contact belong in the
# deployment rather than in version control. `config/runtime.exs` reads them
# from ORGANIZATION_DOCUMENT, ORGANIZATION_ADDRESS and ORGANIZATION_CONTACT.
config :estoque_os, :organization,
  name: "Operação Sorriso do Brasil",
  document: "00.000.000/0000-00",
  address: "São Paulo — SP",
  contact: "contato@exemplo.org",
  # The clause the transport declaration reads out between the address and the
  # goods. It is a statement about *this* organisation's tax situation, which
  # belongs to the deployment and not to a template: the state, the decree and
  # the article all change with where the ONG is registered.
  tax_note: "isenta de ICMS conforme o artigo 9º do decreto 45.490/00,"

# How many days ahead the dashboard warns about expiring stock. Individual
# products may override it.
config :estoque_os, :expiry_alert_days, 90

# Location the invoice import screen preselects as the receiving warehouse.
config :estoque_os, :default_location_name, "Estoque Principal"

# All user-facing content is Brazilian Portuguese; English is kept as the
# source language of the msgids only.
config :estoque_os, EstoqueOSWeb.Gettext,
  default_locale: "pt_BR",
  locales: ~w(pt_BR)

config :estoque_os, EstoqueOSWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: EstoqueOSWeb.ErrorHTML, json: EstoqueOSWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: EstoqueOS.PubSub,
  live_view: [signing_salt: "GZQOPeuC"]

config :phoenix_live_view,
  # Attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

config :estoque_os, EstoqueOS.Mailer, adapter: Swoosh.Adapters.Local

# Off by default, and prod leaves it off: accounts are handed out by an
# administrator, so no login path needs a message to arrive. `dev` and `test`
# turn it on to exercise the flows that do use email. See
# `EstoqueOS.Accounts.email_enabled?/0`.
config :estoque_os, :email_enabled, false

config :esbuild,
  version: "0.25.4",
  estoque_os: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

config :tailwind,
  version: "4.3.0",
  estoque_os: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix, :json_library, Jason

# The ledger is UTC throughout; screens render it in São Paulo time.
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
