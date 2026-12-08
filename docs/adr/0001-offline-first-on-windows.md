# ADR-0001: Offline-first on Windows via event sync, keeping Elixir

- **Status:** Proposed — 2026-12-08
- **Deciders:** Rogerio (product owner)

## Context

The supply coordinator needs to run Estoque OS on a Windows notebook at a
mission site, where internet is unreliable or absent, and have the data meet
the cloud copy again afterwards. Typically one or two notebooks travel. Online
access to the current cloud deployment (Render) stays too. So the requirement
is not "a Windows app" in isolation; it is **one system that works both online
and offline, with the data synchronised between the two**.

Offline work is dominated by two operations:

- **Contagem** (counting a box or a location to a number).
- **Importar NF** (importing an NF-e into stock).

Deciding to *issue* stock offline (a baixa / write-off that competes for the
same lot on two machines) is explicitly **out of scope** for now; those happen
online. This matters, because it keeps the hard conflict case off the table in
the first phase (see "Scope").

A rewrite in Rust was raised as a way to get an offline Windows binary. This
ADR records why we are not doing that, and what we do instead.

## Decision

**Keep Elixir/Phoenix. Make the system offline-first by synchronising the
append-only ledger as events. The same application runs in the cloud and,
packaged as a single Windows binary, on each notebook against a local
database. A thin sync layer exchanges ledger events between a notebook and the
cloud whenever there is a connection.**

### Why not rewrite in Rust

"Offline on Windows" is a packaging problem, not a language problem — both
Elixir (via a BEAM release) and Rust produce a binary that runs without a
network. Changing language does not buy offline.

What a rewrite *would* cost is the part that actually carries the value:

- The append-only ledger, the NF-e 4.00 parser, FEFO picking, kits, missions,
  and the invariants captured as 1100+ tests and the "five mistakes" in
  `CLAUDE.md`. A rewrite re-implements and re-discovers all of it.
- Worse, it discards our single biggest advantage for *this* requirement. An
  append-only event log is the best-behaved data model for offline sync there
  is (see below). We already have it.

The legitimate pulls toward Rust — a single binary, learning the language,
raw performance — do not apply here: the single binary comes from Burrito,
performance is nowhere near a constraint at an NGO's scale, and a production
tool that controls real stock is the wrong place to learn a language on the
critical path.

### Why the append-only ledger makes this tractable

Stock is `transactions` + `transaction_entries`, immutable, with balances
*derived*, never stored-and-mutated. Two consequences:

- **Sync is a union, not a merge-with-overwrite.** An event never conflicts
  with another event; you only ever *add* events. Synchronising two nodes is
  "take the events the other side doesn't have, append them, recompute the
  snapshot." A mutable-row design would force last-write-wins on every shared
  balance; we avoid that entirely.
- **Reconvergence is a replay.** Because balances are derived, a node that
  receives new historical events just recomputes. There is no balance to patch.

The invariant (no negative balance, a count reconciles to a number) is enforced
*on top of* the log, and that is where the only real conflict lives — handled
explicitly below.

## Scope

### Phase 1 — counting and NF import offline

Both chosen operations are additive or reconciling, which is why they go first:

- **NF import** produces inbound events (`purchase_in` / `donation_in`). Each
  NF-e carries a unique 44-digit access key (`chave de acesso`); de-duplicating
  on that key makes a double import a no-op. Two notebooks importing the same NF
  converge with no conflict.
- **Contagem** reconciles a position to a counted number, posting the difference
  as an `adjustment` (reason `count_correction`) — the reconcile-to-count logic
  the importer already uses. The only conflict is two notebooks counting the
  *same* box offline and disagreeing; physically one person counts a box at a
  time, so this is rare and, crucially, detectable (same `box_id`, overlapping
  windows, different result). Policy: keep both count events, let the later
  `occurred_at` win the derived balance, and raise a review flag rather than
  silently dropping one.

Out of scope for Phase 1: offline *baixa* / write-off / kit consumption (the
competitive-decrement case that can oversell a lot). Those stay online until a
later phase decides a reconciliation policy for them.

### Later phases (not committed here)

- Offline issue/consumption with a documented oversell-reconciliation policy
  (merge, flag, correct with an adjustment — the system must reflect physical
  reality, then reconcile).
- Notebook-to-notebook sync without the cloud as intermediary, if ever needed.

## Design decisions

1. **Globally-unique IDs (foundational, do first).** Serial primary keys
   collide the moment two offline notebooks both mint transaction `#481`. Move
   the synced tables to UUIDv7 (time-ordered, so they still sort sensibly) or a
   node-prefixed id. This is the enabler for everything else and should land
   **before** any offline UI, ideally as its own change against the current
   online-only app so it is proven in production first.

2. **Conflict policy = merge, flag, reconcile.** The event union never fails;
   the invariant check after a merge can. When it does (an oversell, two
   disagreeing counts), we do not reject the incoming events — the goods are
   physically wherever they are. We apply them, surface a review item on the
   existing `needs_review` / alert machinery, and let a human post the
   reconciling adjustment.

3. **Idempotent event-import endpoint.** Sync is "send the events you have that
   I don't; ignore the ones I already have." We already think idempotently (the
   reconcile-to-count importer). The transport is small: an endpoint that takes
   a batch of events keyed by their global id, inserts the new ones, and is a
   no-op on the rest. NF de-dup by access key is the same idea at the document
   level. A custom sync over our own ledger is simpler to reason about than
   bending a generic engine (ElectricSQL / PowerSync / CouchDB) to our invariants,
   though those remain fallback options if the custom path proves heavier than
   expected.

4. **Local database + packaging.** Each notebook runs the full app against a
   local database, packaged as a single Windows binary via **Burrito** (BEAM
   release → `.exe`), built by GitHub Actions and downloaded as a release. The
   UI opens in the browser at `localhost`. Database options:
   - **SQLite per notebook** (`ecto_sqlite3`): one file, zero install, ideal for
     a single-machine local node. Cost: the cloud stays Postgres, so we support
     two dialects. Current Postgres coupling is moderate (~20 `fragment` calls,
     a handful of dialect-specific constructs, ~11 partial indexes / check
     constraints) — real work, but bounded.
   - **Postgres embedded on the notebook**: full dialect parity, heavier to
     package and run.

   Leaning SQLite-per-notebook for the local node; to be confirmed by the spike.

## Consequences

**Good**

- Keeps the tested domain logic and the 1100+ tests.
- Turns the existing architecture (append-only, derived balances) from
  incidental into the load-bearing reason sync is feasible.
- The user's intended workflow (GitHub, download releases, test on Windows,
  run Claude Code on Windows) is preserved without a rewrite.
- Phase 1 is genuinely small because the two offline operations are the two
  least conflict-prone ones.

**Bad / costs**

- Supporting two database dialects (if SQLite is chosen for the local node).
- A new sync layer and endpoint to build, test, and operate.
- BEAM/Burrito on Windows has rough edges; must be de-risked early.
- A permanent schema change (global IDs) across the synced tables.

## Alternatives considered

- **Rewrite in Rust (new repo, greenfield).** Rejected: months of cost, high
  regression risk on a live stock system, and it discards the append-only
  ledger that makes sync tractable. Rust does not improve offline, sync, or
  packaging over the Elixir path.
- **Off-the-shelf sync engine (ElectricSQL, PowerSync, CouchDB/PouchDB).**
  Not chosen as the primary path because a custom sync over our own append-only
  ledger is easier to reason about against our invariants, but kept as a
  fallback if the custom path proves too heavy.
- **Online-first with a queued-writes cache (no local DB).** Simpler, but it
  does not match "a database that is synchronised" and breaks down if offline
  stretches are long or a notebook needs the full app offline. Revisit only if
  offline turns out to be the rare exception rather than the norm.

## Open questions

- SQLite-per-notebook vs. embedded Postgres — settle with the packaging spike.
- Exact global-ID scheme (UUIDv7 vs. node-prefixed) and the migration path for
  existing serial-keyed rows.
- Whether the cloud assigns a canonical arrival sequence to events for audit,
  on top of each event's device `occurred_at`.

## Next step

A one-day **spike**: build a Burrito Windows binary of the current app against
a local SQLite database and confirm it launches and serves `localhost` on the
target Windows machine — before committing to any of the above.
