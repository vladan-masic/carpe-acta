# Stage 8B.2: local trusted source capture

Review-only development artifacts. Nothing here is imported by the application or installed by Supabase. No feature flag is enabled, no real activity is connected, and no account village is activated. Keep this phase uncommitted and unpushed until review.

Run from the repository root as an ordinary OS user:

```sh
REALM8_NODE=/path/to/node bash local/realm-capture/run-local.sh
node local/realm-capture/check-isolation.mjs
```

The harness requires PostgreSQL 18 (`REALM8_PG_BIN` can select its installation) and the repository's existing Node dependencies. It creates a unique mode-0700 `/tmp/carpe-realm8b2.*` cluster, disables TCP, uses a private Unix socket on port 55482, and removes the cluster on exit. It accepts no database URL or hosted credentials. Local trust authentication is confined to that private directory. Do not run these drafts against any existing database.

The runner installs the unchanged Stage 8B.1 local engine, a minimal Supabase authentication test double, six existing **source-domain** migrations, disposable historical records, and the four local drafts. It never reads or executes the Stage 7B Realm migration. Existing source migrations are used only in the newly created disposable database.

| File | Purpose |
| --- | --- |
| `000-auth-fixture.sql` | Non-superuser authenticator, authenticated/anonymous roles and `auth.uid()` claims adapter. Not a JWT verifier or PostgREST server. |
| `001-capture.sql` | Private identities, events/outbox, receipts, ingress, server focus starts, canonical transition capture, backfill and RLS. |
| `002-api.sql` | Versioned operations, exact receipts, old-RPC wrappers, identity immutability and no-reward delivery worker. |
| `003-audit.sql` | Bounded economic audit effects, checkpoints, export pages and pending-event command barrier for the isolated economic stream. |
| `004-legacy-fixture.sql` | Explicit V1 compatibility test double. No production Realm schema or migration is installed or changed. |
| `historical-fixture.sql` | Synthetic pre-capture history in the disposable database. |
| `recovery.mjs` | Deterministic, digest-checked reconstruction from bounded records and optional checkpoint. No restore/write endpoint. |
| `verify.mjs` | Real PostgreSQL security, concurrency, capture, failure, parity and recovery checks. |
| `check-isolation.mjs` | Production source/bundle and original migration isolation checks, artifact/credential scan. Run after a production build. |

See [the review report](../../docs/design/realm-stage8b2/REVIEW.md), [source inventory](../../docs/design/realm-stage8b2/SOURCE-INVENTORY.md), and [API contract](../../docs/design/realm-stage8b2/API.md). The approved Stage 8B.1 policy/reducer files remain byte-for-byte unchanged. New source events are **not** translated into economic events in this phase.
