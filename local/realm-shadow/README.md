# Stage 8B.3 — disposable shadow scoring

This directory is not an application module or a Supabase migration directory. It has no scheduler, hosted connection, public endpoint, real account activation or spendable rewards. The two local projections are synthetic accounting experiments. Existing Stage 8B.1 and Stage 8B.2 files remain unchanged.

Run from the repository root with PostgreSQL 18 and a Node version supporting the existing TypeScript loader:

```sh
REALM8_NODE=/path/to/node bash local/realm-shadow/run-local.sh
```

The runner creates a private `/tmp/carpe-realm8b3.*` cluster, disables TCP, loads the approved isolated engines plus these drafts, runs synthetic tests, and removes the cluster through its cleanup trap. It never loads `202612120001_realm_account.sql`. Do not point it at a pre-existing database. No connection URI is accepted.

Files:

- `001-shadow.sql`: private projections, receipts, failures and immutable self-report evidence for the local comparison.
- `002-processor.sql`: bounded ordered mapper/worker and content-free diagnostics.
- `oracle.mjs`: independent semantic policy model using the approved independent reversal/conservation oracle.
- `fixtures.mjs`: deterministic synthetic canonical streams. No existing user's activity is read.
- `replay.mjs`: digest-checked paginated reconstruction with final owner/hash/revision manifest validation.
- `test-faults.sql`: **test instrumentation**, including outbox failure and interruptible worker injection. Not a production draft.
- `verify.mjs`: API, permissions, oracle, concurrency, failure, time and recovery tests.
- `check-isolation.mjs`: branch/base, artifact, migration, bundle, credential-pattern and cleanup guard.

The strict server-start policy remains provisional. The reported variant is a comparison, not an activated replacement policy. The current ordinary focus timer and live fictional Realm remain untouched.

Review: `docs/design/realm-stage8b3/REVIEW.md`. Stage 8B.3 must remain uncommitted/unpushed until reviewed.
