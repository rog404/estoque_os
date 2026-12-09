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
- That every native dependency (NIF) actually runs on Windows inside the `.exe`.
  Burrito cross-builds from Linux, so each NIF needs a Windows artifact.
  `bcrypt_elixir` ships none and is the blocker — the build can even succeed and
  then crash at the first login (see "Native dependencies" below). `exqlite` does
  ship one, so the database layer is fine.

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

## Native dependencies and the Windows build

The BEAM itself is portable and Windows is a first-class Erlang/OTP target, with
official `otp_win64_29.exe` installers. The risk in a single-`.exe` build is
never the VM; it is the dependencies that compile C (NIFs). Burrito cross-builds
the Windows target from Linux, so each NIF has to have a Windows artifact to go
in the binary. A NIF compiled on the Linux build host produces a Linux `.so`,
which cannot load on Windows.

This app has two NIFs that matter:

- **`exqlite` (SQLite) — fine.** Ships precompiled Windows binaries since 0.19,
  so the database layer needs no C toolchain on the build host or the operator's
  PC.
- **`bcrypt_elixir` (password hashing) — the blocker.** Compiles its NIF with a
  C compiler and ships no precompiled artifact. So the Windows cross-build either
  has no bcrypt or, worse, bundles the Linux `.so` and builds a binary that runs
  until the moment it hashes or verifies a password, then crashes. This is the
  long-standing Windows pain point for the library.

### Recommendation: move password hashing to `pbkdf2_elixir`

`pbkdf2_elixir` is the same Comeonin family with the same API shape
(`hash_pwd_salt/1`, `verify_pass/2`, `no_user_verify/0`), but it is **pure Elixir
on top of `:crypto`** — no NIF, no C compiler, nothing to cross-build. `:crypto`
is part of the ERTS Burrito already ships, so there is nothing extra to bundle.
It also drops bcrypt's 72-byte password limit, so the `max: 72 bytes` check in
`lib/estoque_os/accounts/user.ex` can relax (keeping it is harmless).

The swap in `user.ex` is nearly mechanical — three call sites
(`Bcrypt.hash_pwd_salt`, `Bcrypt.verify_pass`, `Bcrypt.no_user_verify`). The real
question is the password hashes already stored, and it splits by build:

- **Desktop (SQLite):** the database is created fresh on first launch and the
  admin is seeded by `seed_admin/0`. There are no legacy bcrypt hashes, so a
  pure-pbkdf2 build just works. This is what removes the last C-compilation risk
  from the Windows binary.
- **Cloud (Postgres):** holds real users with bcrypt (`$2b$…`) hashes.
  `Pbkdf2.verify_pass/2` returns false against a bcrypt hash, so a blind swap
  would lock every existing user out.

Two ways to handle the cloud migration, to decide with the product owner:

1. **Re-provision once (simplest, recommended).** The user base is tiny and
   accounts are already handed out with a temporary password and
   `must_reset_password`. At cutover, reset each account to a new temp password
   with the existing `mix estoque.user` task and drop `bcrypt_elixir` entirely.
   Least code, one small one-time disruption. A forced-reset flag alone is not
   enough: login still verifies the old password first, and that verification
   can no longer succeed once bcrypt is gone, so each account genuinely needs a
   new temp password.
2. **Verify-and-upgrade window (zero disruption).** Keep `bcrypt_elixir` as a
   dependency only in the non-desktop build for a transition: on login, if the
   stored hash is bcrypt, verify with bcrypt and re-hash with pbkdf2. Active
   users migrate silently; drop bcrypt once the table holds only pbkdf2 hashes.
   More moving parts, and it keeps the C NIF in the cloud build — never in the
   desktop one, which is all that matters for Windows.

Either way the desktop binary ships pbkdf2-only. Recommended: option 1, given the
handful of accounts.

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
