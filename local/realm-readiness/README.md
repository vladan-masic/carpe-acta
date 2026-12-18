# Stage 8B.4 local production-readiness rehearsal

This directory is not an application dependency and is not a Supabase migration directory. Nothing here has been applied to hosted Supabase. It does not expose spending, reward activation or village migration.

The review starts at [REVIEW.md](../../docs/design/realm-stage8b4/REVIEW.md). The fully expanded, versioned [SQL draft](migrations/202612160001_trusted_shadow_DRAFT.sql) is generated from approved primitives plus the changes in this directory. Its input/output digests are recorded in `docs/design/realm-stage8b4/draft-sources.json`.

## Local reproduction

Requirements: PostgreSQL 18 tools, Node 24 with `node:sqlite`, Python 3, and PostgREST 16.8. No new package dependencies were added. The harness creates a mode-0700 `/tmp/carpe-realm8b4.*` directory, disables PostgreSQL TCP, binds PostgREST to `127.0.0.1:30184`, creates synthetic users, and deletes its cluster/signing material on exit. It does not read production credentials or connection strings.

Use the official [PostgREST 16.8 release](https://github.com/PostgREST/postgrest/releases/tag/v16.8). The Linux static x86-64 archive has SHA-256 `b71a3d14938c9539d04080d14ecfb21bf2ee010feb8f20261abd38eabcaf2fac`. Extract the verified binary outside the repository and set `REALM8_POSTGREST` if it is not `/tmp/realm8b4-tools/postgrest`.

```sh
python3 local/realm-readiness/generate-draft.py
REALM8_NODE=/path/to/node REALM8_POSTGREST=/path/to/postgrest bash local/realm-readiness/run-local.sh
node local/realm-readiness/check-isolation.mjs
```

The generator writes a review artifact only. It does not execute SQL. `run-local.sh` reconstructs the twelve existing migration files in a **new disposable database**, then rehearses the draft there. This does not reapply the Realm migration to the hosted project. Do not copy the draft into `supabase/migrations` or use it with a linked hosted CLI without separate approval.

`auth-fixture.sql`, `history-fixture.sql`, fault triggers in `verify.mjs`, and locally signed tokens are test fixtures, excluded from the draft. PostgreSQL role/claim tests are distinguished from actual cryptographic JWT verification by the local PostgREST gateway. This is not a full GoTrue/Kong/Supabase stack.

## Components

- `generate-draft.py`: composes the reviewed private accounting/game functions and capture/shadow pipeline, excluding local login roles, identity adapters, fixture APIs, activation/spending endpoints, old unbounded audit storage and the 1,000-row checkpoint implementation.
- `preflight.sql`: schema/identifier checks and bounded acquisition of installation locks; `preflight-report.sql` is a separate aggregate review query, never automatically run against a hosted project.
- `ops-bootstrap.sql`, `boundary.sql`: disabled flags, explicit enrollment, owner-derived public RPCs, and an empty V2 registry guarding legacy Realm writes.
- `checkpoint.sql`, `recovery.mjs`: revision-pinned immutable pages/manifests, bounded SQL pages and disk-backed verification/reconstruction.
- `worker.sql`, `monitor.mjs`: leased processing, fencing, backoff, pauses, diagnostics and a local external-monitor decision prototype. No scheduler is installed.
- `erasure.sql`: privileged account erasure with transaction-bound context; ordinary deletes cannot erase economic evidence.
- `offline-submission.mjs`: owner-bound offline receipt/retry contract prototype. A durable browser queue and user interface are deliberately not integrated.
- `verify.mjs`: real local HTTP JWT/RPC tests, migration compatibility, concurrency, failure injection, larger audit/recovery and cleanup.

Stage 8B.4 was approved for finalization after its local review. See [FINALIZATION.md](../../docs/design/realm-stage8b4/FINALIZATION.md) for the final verification record. Stage 8B.1–3 implementations and their accounting/gameplay rules remain unchanged. The isolation guard is a pre-commit check pinned to the reviewed base and branch; it deliberately refuses a changed Git baseline.
