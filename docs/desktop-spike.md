# Desktop spike — offline Windows binary (SQLite + Burrito)

The first step of [ADR-0001](adr/0001-offline-first-on-windows.md): prove the app
runs on Windows, offline, against a local SQLite database, packaged as a single
binary — before committing to the offline-first sync work.

## What this spike proves (and what it does not)

**Proven locally (Linux, against SQLite):**

- All 20 migrations run on SQLite.
- The app boots, binds Bandit to `127.0.0.1`, and serves the login page.
- First launch creates the database file, a persisted session secret, and a
  starter admin so the operator can log in.
- The Postgres cloud build is unaffected: the full suite (1122 tests) still
  passes on Postgres, because the SQLite-only paths are guarded.

**Not yet proven (this is what the CI build settles):**

- That Burrito produces a working Windows `.exe` for **OTP 29**. Burrito
  downloads a prebuilt ERTS for the target; if none exists for this OTP on
  Windows, the build fails. That failure, or its absence, is the whole point of
  running the workflow.

## How the build is wired

The database adapter is fixed when `EstoqueOS.Repo` compiles, so a SQLite build
is a *separate compilation*, selected by an environment variable:

- `LOCAL_DB=sqlite` at compile time → `EstoqueOS.Repo` uses
  `Ecto.Adapters.SQLite3` (see `config/config.exs`). Unset → Postgres, as today.
- `config/runtime.exs` has a `:prod` branch for the desktop build: a SQLite file
  under a data directory, localhost-only HTTP, a generated-and-persisted
  `secret_key_base`, `server: true`, and auto-migrate + seed-admin on boot.
- The `desktop` release in `mix.exs` wraps the BEAM release with Burrito,
  targeting `windows/x86_64`.

## Building the Windows binary

Burrito builds the Windows target **from Linux**, so the build runs in CI
(`.github/workflows/desktop.yml`), not on a Windows machine.

- Manually: run the "Desktop build (Windows)" workflow (workflow_dispatch). The
  binary is uploaded as the `estoque-os-windows` artifact.
- By tag: push `desktop-v0.1.0`; the binary is also attached to a GitHub Release,
  which is how the operator downloads it.

To build locally on a Linux dev machine you need `zig`, `p7zip-full` (`7z`) and
`xz-utils`, then:

```bash
LOCAL_DB=sqlite MIX_ENV=prod mix release desktop
# binary in ./burrito_out/
```

## Running it on Windows

1. Download `desktop_windows.exe` from the workflow artifact or the release.
2. Double-click it. On first run it creates `%USERPROFILE%\EstoqueOS\` with
   `estoque_os.db` (+ WAL files) and `secret.key`, runs the migrations, and
   seeds the admin.
3. Open `http://localhost:4000`.
4. Log in with `admin@local` / `operacaosorriso` — you are forced to set a new
   password immediately.

Windows runtime notes from Burrito: Windows 10 build 1511 or later, and the MSVC
runtime for the shipped Erlang. The first launch unpacks into a cache dir and is
slower than later ones.

### Environment overrides (optional)

- `PORT` — HTTP port (default 4000).
- `ESTOQUE_DATA_DIR` — where the database and secret live (default
  `%USERPROFILE%\EstoqueOS`).
- `ESTOQUE_ADMIN_EMAIL` / `ESTOQUE_ADMIN_PASSWORD` — the seeded admin.
- `SECRET_KEY_BASE` — overrides the generated session secret.

## SQLite caveats to resolve in the real build

These were made to work for the spike but are **not** production-correct on
SQLite yet. None affect the Postgres cloud build.

- **`nulls_distinct: false` dropped on SQLite** (`lots`, `stock_snapshots`,
  `product_identifiers`). SQLite treats NULLs as distinct, so rows with a NULL
  in the index — loose stock with no box, an identifier with no supplier — are
  not de-duplicated by the database, and the `on_conflict` upsert will not fire
  for them. Box-level stock (box_id not null) is correct. Real fix: a sentinel
  value or a NOT NULL column on the local schema.
- **Mission overlap exclusion not enforced** on SQLite (no `EXCLUDE` /
  `btree_gist`). Must be enforced in the application for the local build.
- **Email case-insensitivity**: Postgres uses `citext`; SQLite uses a plain
  string, so email matching is case-sensitive unless normalised at query time.

## Codebase changes this spike introduced

- `mix.exs`: `ecto_sqlite3`, `burrito`, and the `desktop` release.
- `lib/estoque_os/repo.ex`: compile-time adapter from `:ecto_adapter`.
- `config/config.exs`, `config/runtime.exs`: the SQLite desktop configuration.
- Four migrations guarded for SQLite (citext, btree_gist/EXCLUDE, regex checks,
  nulls_distinct) — Postgres behaviour unchanged.
- `lib/estoque_os/release.ex`: `migrate/0` and `seed_admin/0` for a no-`mix`
  build; wired into `EstoqueOS.Application` behind the desktop flags.
- `lib/estoque_os/accounts.ex`: `count_users/0`.
