# Stage 8B.4 review checkpoint

Original review date: 2026-12-18. **Local implementation and validation only; not approved for production installation or application integration.** At the original review checkpoint, Stage 8B.4 was uncommitted, unpushed and undeployed on `codex/realm-production-readiness-local`, based on `cfc1c393035e45133707ba3c4a12ea4a7cc29b75`.

## Stage 8B.3 finalization

[PR #46](https://github.com/vladan-masic/carpe-acta/pull/46) was merged after review and validation. Its 19 files contain only isolated shadow implementation/tests/documentation.

- Implementation commit: `ca7c566da6e4814ba1d6fd6bf468ad4537ad611a`.
- Merge commit: `cfc1c393035e45133707ba3c4a12ea4a7cc29b75`.
- Vercel and Netlify PR preview checks passed before merging. The merge commit's Vercel status was also verified successful.
- Production source, dependencies and existing migration files did not change. The normal local production rebuild and Realm/My Tasks guards pass. No hosted database migration or reward activation accompanied this merge.
- The reserved `focus-parent:<UUID>` namespace is preserved in both the approved shadow implementation and the new draft.

## Implemented and reviewed

[Architecture and migration review](ARCHITECTURE.md) describes schema versions, source capture, permissions, installation locks, old-client compatibility, accounting/audit, worker operations and rollback. [Focus contract](FOCUS-CONTRACT.md) specifies offline submission, owner binding, history versus reward status and correction behavior. [Local README](../../../local/realm-readiness/README.md) gives reproduction instructions.

The [expanded additive SQL draft](../../../local/realm-readiness/migrations/202612160001_trusted_shadow_DRAFT.sql) is outside `supabase/migrations`. It has disabled eligibility/scoring flags, explicit disabled-by-default enrollment and activation constrained false. It includes private capture/shadow/economic infrastructure, bounded audit/checkpoints, service-only worker RPCs and an empty future V2 guard registry. It contains no fixture login roles, synthetic users, fault injection, public spending, activation or village-migration API. Source/output hashes are in [draft-sources.json](draft-sources.json).

Changes from the earlier local stages are bounded self-reported admission with a server enrollment lower bound, explicit new-RPC owner derivation, paged checkpoints replacing the 1,000-row cap, worker leases/backoff/observability, and safe auth-account erasure. The draft also rejects null delivery batch limits and changed original focus intervals under new transport UUIDs. Approved reward amounts, original grant/reversal accounting and seven-category game reduction are preserved. No production application imports or behavior changed.

## Validation

| Validation | Result |
|---|---|
| New readiness suite | 17 PostgreSQL/PostgREST groups passed; [results](results.json) |
| Existing economic suite | 20 groups, 6,031 generated accounting transitions; [results](economy-regression.json) |
| SQL / TypeScript gameplay parity | 7,642 cases: 3,401 allowed, 4,241 denied |
| Source-capture regression | 17 groups, 41 concurrent operations; [results](capture-regression.json) |
| Shadow/oracle regression | 12 groups, 4,078 independent comparisons, 40 concurrent calls; [results](shadow-regression.json) |
| Existing application suite | 676 tests / 66 files passed |
| Focus integration diagnostic rerun | 7 / 7 passed |
| TypeScript / production build | Passed; existing >500 kB chunk-size advisory remains |
| Realm / My Tasks build guards | Passed; public routes retained, development fixtures excluded |
| Isolation / credential / cleanup guard | Passed; no tracked production changes, private draft inputs verified, temporary clusters removed |

The database suites were rerun during this work; their fresh results are copied into this directory, and timing-only changes to older committed result files were restored. Application checks were completed on 2026-12-18. An earlier concurrent/interrupted application run reported a focus-integration failure; its temporary failure log was lost across the environment restart. The unchanged focused test and complete suite subsequently passed. The exact earlier failure cause is not established; no production code or test expectations were changed to obtain the passes.

The readiness suite tests real local HTTP JWT signature/audience/expiration rejection, missing/foreign identity and internal-role denial; all private table RLS/public-function grants; direct/header provenance bypass; exact transport retries and altered session retries; source/outbox rollback; committed source independence; concurrent worker claims; backend termination; lease expiry/fencing; three-failure poison pause/backoff; five-expired-lease pause; explicit resume; another account's continued processing; flags-off old-client correction; V1 save/retry denial only under a synthetic V2 marker; and account deletion without touching another account, including both orderings of a concurrent source write and deletion.

Migration rehearsal installs onto all twelve existing migration files in a **new local database**, preserving fingerprints of synthetic pre-existing public data. Changed existing RPC bodies and oversized historical identifiers stop preflight without partial installation. An old write queued behind the installation lock is captured as unverified after commit. Missing focus timestamps and retained receipt/import tombstones remain supported historical data.

## Larger history and storage

| Final local measurement | Observed |
|---|---:|
| Historical transitions | 12,000 |
| Total final audit revision | 12,070 |
| Pinned checkpoint | 12,015 rows / 376 pages |
| Complete reconstructed projection | 12,079 normalized rows |
| History creation | 26.48 s |
| Checkpoint construction | 16.67 s |
| Checkpoint plus audit-tail recovery | 11.41 s |
| Full audit replay | 1155.93 s |
| Largest observed checkpoint page | 10,456 bytes |
| Maximum sampled checkpoint JS heap | 20.50 MiB |
| Maximum sampled recovery JS heap | 42.23 MiB |
| Process peak RSS (whole harness) | 185.93 MiB |
| Disk-backed recovery store | 3.92 MiB |
| Audit headers + row payload storage | 18.61 MiB |
| Checkpoint page documents + digests | 4.04 MiB |
| Whole disposable database | 52.33 MiB |

Audit header/row storage is approximately 1,617 bytes per revision in this fixture. Linear extrapolation gives about 154.22 MiB at 100,000 revisions and 1542.24 MiB at one million, **before** source/outbox/delivery receipts, indexes, WAL, checkpoints and backups. It is not a production capacity estimate. The whole-database measurement includes indexes and other test fixtures and must not be treated as a per-account figure. Page and memory measurements include client/process overhead; they do not measure PostgreSQL backend RSS. Hardware and concurrent machine load affect timings.

This fixture uses 12,000 synthetic historical economic transitions plus real correction/partial-repayment/restoration and an authoritative supply command. It contains a rich synthetic legacy village with all first-chapter categories, not a personal village. It is **not** a benchmark of 12,000 reward-bearing completions or a production throughput claim. The unchanged shadow regression separately replays 2,500 canonical source events with per-event comparisons.

Checkpoint and complete-audit reconstruction produce the same normalized row digest and complete state, including outstanding adjustments at the checkpoint and their later restoration. Missing/modified/reordered/duplicate pages, a changed manifest, incomplete evidence and wrong owners are rejected. A killed page transaction resumes at the same cursor; six concurrent identical page requests return the same page. Commands/source writes continue after the pinned revision and are recovered through the verified audit tail.

Operational starting limits: 32 checkpoint rows/page, 600,000-byte SQL page ceiling, 4 MiB SQL work memory, 2 MiB SQLite cache, at most 16 audit headers/replay request, delivery batches ≤100 and scoring batches ≤32. Keep default scoring batches at 16 until staging latency is measured. Alert on lag >5 minutes, >1,000 pending events per account, any drift/poison pause, expired leases, three observed worker crashes, checkpoint age >15 minutes, checkpoint page latency >5 seconds or recovery process RSS >256 MiB. A 512 MiB recovery-container ceiling is a proposed starting limit, not a measured hosted guarantee. Size transaction timeouts below the 30-second lease and verify them in staging; the draft itself does not configure a hosted worker timeout.

Schedule checkpoints by measured ledger growth (initial candidate: 10,000 revisions or a daily changed-account checkpoint), not after every event. Monitor data plus index/WAL/backup growth; do not automatically delete evidence. All entitlement/cycle history continues to grow, and accounting invariant scans still depend on accumulated entitlements. A dedicated high-volume reward/correction throughput benchmark and account-erasure/installation-volume benchmark remain necessary before broad rollout.

## Remaining risks and hosting requirements

1. **Real hosted authentication remains unverified.** The local gateway verifies actual signed JWTs, including expired-token rejection. This does not test Supabase Auth login, OAuth, refresh rotation, JWKS rotation/revocation or timed application-session expiry. The local auth schema/claims adapter is a fixture. Verify exact hosted PostgreSQL/PostgREST versions, role graph, grants, RLS, managed-auth trigger privileges and API exposure before promotion.
2. **No public integration, enrollment workflow or status UI exists.** Source acknowledgements distinguish saved from shadow-pending, but a durable integrated offline queue and user-facing pending/ineligible/correction statuses require a later reviewed phase. Historical reports before enrollment remain history-only. Whole-session overlap rejection and archive-versus-correction copy need product review.
3. **The draft installs passive capture even with scoring disabled.** This adds write work and a deliberate failure surface. If mandatory event capture fails, source saving fails visibly. Unsupported historical tip identifiers block installation; oversized arbitrary future direct writes can fail. A hosted compatibility decision is required before introducing those bounds. Never silently truncate or delete records to make preflight pass.
4. **A Supabase service credential is broader than these RPCs.** Provision/review a dedicated worker principal if the platform permits it. Keep credentials server-side. Explicit resume, checkpoint operation, enrollment and kill switches remain private operator controls. No scheduler, monitor or worker was deployed.
5. **Operational controls are prototypes.** Dead workers require an independent monitor of lease deadlines/heartbeats. The monitor decision logic is tested locally, but external alert delivery is not deployed. Before enabling any enrolled owner, ensure its shadow projection/job exists and monitor enrolled owners with missing jobs as a configuration error.
6. **Checkpoint roots need a trusted backup anchor.** Digests detect corruption relative to a trusted manifest, not malicious database administration. Disaster restoration of the entire auth/source/shadow system and external immutable backup publication remain operational work; this phase reconstructs and verifies the economic projection exactly.
7. **Activation is intentionally absent.** The synthetic V2 marker proves old-write rejection, not a complete activation protocol. Future legacy migration still needs explicit consent, stale-preview/source-sequence rejection, a durable one-time opening receipt and complete recovery snapshot. No existing village was activated.
8. **Managed rollout needs separate approval.** The SQL draft preserves existing data locally, but has not been tested against the current hosted schema, hot PostgREST schema-cache/prepared-statement reload, real pooler behavior or production-sized data. No personal production records were read.

## Proposed hosted-QA sequence — not authorized or executed

1. Review this diff and the exact generated SQL digest. Resolve unsupported-identifier handling, worker principal, offline/status UX and operational ownership. Approve a separate hosted, feature-disabled QA phase explicitly.
2. In an authorized staging/disposable Supabase project, compare catalog/function hashes, RLS/grants, managed-auth privileges and aggregate compatibility counts. Verify backups and restore procedures. Use synthetic users only; do not copy personal activity.
3. Rehearse the additive migration with all flags/enrollment disabled, including old-client traffic and schema-cache reload. Confirm existing source APIs, V1 village CAS and mutation receipts remain unchanged. Do not run `202612120001_realm_account.sql` again on an existing project.
4. Verify genuine Supabase JWT issuance, expiration/refresh, sign-out/account switching, OAuth callbacks where practical, anonymous/foreign denial and worker credential restrictions through the actual HTTP boundary.
5. Create only disposable synthetic QA enrollment/projection/job records, then enable bounded shadow processing for those accounts. Test offline retries, source failure, independent worker failure, caps/corrections, leases/poison recovery, checkpoints and account erasure. Issue no spendable rewards and do not activate a village.
6. Rehearse application backout and kill switches while retaining additive schema and immutable evidence. Clean up only those disposable QA accounts. Report measurements, unresolved findings and an exact reviewed rollout plan; stop again before public integration or real activation.

Stop on any unexpected schema/RPC mismatch, unsupported historical record, excess lock duration, existing-API regression, auth-owner leak, exposed private helper, incomplete capture, silent event skip, duplicate effect, accounting drift, checkpoint mismatch, missing-job backlog, uncontrolled worker privileges or cleanup failure. Preserve evidence; disable scoring; use the last approved application; do not destructively roll back the database.

**Recommendation:** ready for architecture/migration-draft review. A separately authorized hosted, feature-disabled QA preflight is the next possible phase after its listed gates are resolved. This is not approval or a claim of readiness for real rewards, production worker deployment or existing-village activation.

Disposable database users, villages, signing material and test clusters were removed. Only isolated local code, review drafts and nonsensitive validation artifacts remained at this review checkpoint. Subsequent approved finalization is recorded in [FINALIZATION.md](FINALIZATION.md); production installation remains prohibited.
