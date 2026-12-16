# Stage 8B.3 local review

Stage 8B.2 is finalized. Stage 8B.3 implements synthetic, nonspendable shadow scoring only and stops at local review. No hosted Supabase connection, migration, real user activity read/write, village activation or public reward integration was performed.

## Stage 8B.2 finalization

- PR: [#45 — isolated trusted Realm source capture](https://github.com/vladan-masic/carpe-acta/pull/45).
- Implementation: `bb1bc5656c79a980b17654412bc9ea8cdca2fdd8`.
- Merge: `7fdb83e47e5ee3d30c18ebcbe352e12cfe8c2ed0`.
- Reviewed scope: 18 added files, 1,335 lines, exclusively `local/realm-capture` and `docs/design/realm-stage8b2`. No application, dependency or production migration changes.
- Before merge: 17 source-capture groups, 20 economy groups, 7,642 gameplay parity cases, 6,031 generated accounting transitions, 676 application tests, TypeScript, production build, Realm/My Tasks guards, credentials/isolation/cleanup checks passed.
- Vercel and [Netlify PR preview](https://deploy-preview-45--carpe-acta.netlify.app) succeeded. Netlify redirect check succeeded; header/pages informational checks were neutral. No PR GitHub Actions runs existed.
- After merge: Vercel status succeeded and [GitHub Pages build/deployment](https://github.com/vladan-masic/carpe-acta/actions/runs/49598550643) succeeded. Both public production `/realm` URLs returned HTTP 200 and the unchanged application entry assets `index-D2M5h-hT.js` / `index-DLnN8zqw.css`. Netlify's exact production deployment ID was not independently retrieved. These are public build/route checks, not authenticated production smoke tests.

Stage 8B.3 branch: `codex/realm-shadow-scoring-local`, based directly on that merge. It remains uncommitted, unpushed and undeployed. Pre-existing unrelated untracked files are preserved and excluded.

Final isolation and artifact checks passed. All disposable PostgreSQL clusters, synthetic accounts and test records were removed; zero harness clusters remain. Tested local source hashes are recorded in [source-digests.json](source-digests.json).

## Architecture and mapping

See [ARCHITECTURE.md](ARCHITECTURE.md) for schema, permissions, event mapping, lock order and accounting rules; [FOCUS-POLICY.md](FOCUS-POLICY.md) for measured focus outcomes and recommendation.

The new code adds two private projection variants, unique sequence receipts, versioned semantic mapping, bounded ordered processing, redacted failure diagnostics, immutable self-report comparison evidence, and streamed audit reconstruction. It calls the unchanged approved Stage 8B.1 accounting functions. It consumes the unchanged Stage 8B.2 event/outbox/delivery stream in a separate transaction. Source capture never calculates rewards.

Ordinary task deletion is housekeeping; focus archive is separate from correction; tip undo remains a correction. Historical/imported completed activity is excluded. Imported open tasks can qualify on a later genuine completion. Task completion, focus confirmation and tip practice retain separate source and entitlement identities.

## Validation

Machine-readable evidence: [results.json](results.json), [capture-regression.json](capture-regression.json), [economy-regression.json](economy-regression.json), [application-validation.json](application-validation.json).

| Validation | Result |
|---|---|
| New shadow PostgreSQL groups | 12 passed |
| Independent oracle comparisons | 4,078 passed |
| Deterministic generated multiweek source stream | 480 events, both policies compared after every event |
| New concurrent source/delivery/scoring calls | 40 passed |
| Shadow synthetic accounts | 28; two isolated projection identities per account |
| Existing source-capture regression | 17 groups; 41 concurrent operations; 19 disposable accounts |
| Existing economic regression | 20 groups; 6,031 generated accounting transitions |
| SQL/TypeScript game-command parity | 7,642 cases: 3,401 allowed, 4,241 rejected |
| Existing full application suite | 676 tests in 66 files passed |
| TypeScript, production build | Passed; existing >500 kB chunk advisory remains |
| Realm/My Tasks build guards | Passed; public Realm, bilingual labels, 49 artworks, route rewrites and development-fixture exclusion verified |
| Production source/dependency/migration isolation | Unchanged; new SQL not in migration runner or application bundle |

The 4,078 comparisons consist of exact post-event economic comparisons for both variants on deterministic/generated/API streams, plus 2,500 per-event wallet/XP/debt checks during large-history replay. Detailed comparisons include original entitlement keys, coin/XP amounts, active state, original periods, gross day/week units, task/tip slot counts, effective XP, outstanding debt, wallet, spending and cursor. The large-history final projection also receives an exact full entitlement/period comparison. Conservation assertions run inside SQL and the independent oracle.

Correction coverage includes original, clipped and zero awards; task reopen/recomplete; repeated reversal/restoration; focus aggregate corrections; tip undo/restore; multiple debts; notional spending; partial repayment/restoration; donor reversal; exhausted budgets; original-week support recalculation; and no upgrade of zero grants in later periods. Reversals never replenish gross budgets. The seven-day two-minute policy remains active in the local policy comparison.

Temporal cases include adjacent/overlapping intervals, reservations after correction, multiple sessions crossing thresholds, sessions spanning midnight, Monday boundaries, spring/fall DST in Europe/Belgrade and America/New_York, UTC, delayed processing, and original-period restoration. Same-day task/focus/tip permutations prove that source order allocates the remaining budget without last-write-wins behavior.

Reliability tests use actual PostgreSQL sessions: competing task CAS operations, identical and altered source retries, concurrent delivery/workers, simultaneous capture/scoring, source outbox rollback and same-request retry, scoring failure while source saving succeeds, transaction rollback, discarded successful worker response, real backend termination during an uncommitted grant, three-attempt pause, private resume with retained evidence, and unsupported poison event preservation. No later event is silently skipped. A healthy projection and subsequent independent accounts continue while a poison projection remains paused.

Security tests deny anonymous/authenticated access to shadow scoring, deny worker table/internal-helper/activation/command access, deny source mutation and role escalation, enforce FORCE RLS, and verify foreign-account source denial and asynchronous owner mismatch. Existing capture tests additionally cover provenance spoofing, direct-write paths, historical imports, legacy corrections, tombstones and lock ordering. This is local PostgreSQL role/JWT-claim modeling, not hosted authentication validation.

## Recovery and growth

The larger fixture contains 2,500 source events and 2,637 distinct normalized economic rows. Replay uses 157 pages of at most 16 headers. A checkpoint at revision 256 contains 274 rows. Full replay and checkpoint-plus-suffix agree exactly, including wallet, XP, bounded world and normalized facts/periods/entitlements/cycles/allocations. The correction fixture separately reconstructs repayment allocations and reversal cycles and compares them with live tables. Hash tampering, missing history, wrong owner/final manifest and modified checkpoint state are rejected.

The maximum delta in the large fixture is five rows per event; this is an observed fixture value, not a universal bound. SQL enforces 128 changed rows per transaction and fixed JSON size bounds. The inherited 1,000-row checkpoint ceiling rejects a later checkpoint without changing state, evidence or the cursor. Full paginated replay remains available. No data is discarded.

Measured logical row sizes for the large single-projection fixture:

| Evidence | Bytes |
|---|---:|
| Canonical events | 612,500 |
| Audit headers | 3,675,917 |
| Audit deltas | 1,316,872 |
| Shadow receipts | 580,000 |
| Total measured subset | 6,185,289 |

That subset averages about 2.47 kB per source event, or roughly 9.0 MB/year at 10 events/day and 45.2 MB/year at 50/day for one projection. This is **not total database capacity**: indexes, page/TOAST overhead, WAL, source tables/identities/receipts, materialized state, failures, backups and checkpoints add storage. Keeping both comparison variants nearly doubles projection evidence. Corrections and grant-heavy streams have different deltas. No automatic retention is introduced.

The harness is not a production throughput benchmark. Full conservation scans, fact overlap scans, checkpoint materialization and replay memory grow with history. Replay transport is bounded, but reconstruction memory remains proportional to distinct rows. Paged checkpoints, indexing/query plans, backpressure and workload benchmarks are prerequisites for long-running hosted operation.

## Focus recommendation and remaining decisions

Recommend bounded self-report for a future accessible private pilot, subject to explicit review. It accepts offline starts and interrupted connectivity while retaining immutable identities, overlap checks and shared budgets. It also accepts fabricated but internally consistent intervals; strict starts do not prove attention either. Both variants are local experiments. No production policy was silently selected, and the existing offline timer remains unchanged.

Still decide: final focus admission policy; seven-day lookback and 12-hour bounds; acceptance-day UX for delayed sessions; account timezone/change policy; historical cutover and import behavior in the final production API; whether and how to display shadow results; and operational handling of unsupported events. The original alternative with a three-day focus restriction remains inactive.

## Deviations and limitations

1. To preserve the approved engines unchanged, the bridge inserts an ineligible `focus-parent:<UUID>` task-reference fact for focus parents, distinct from actual task completion UUIDs. Review this adapter convention before a hosted schema is designed. Final review replaced an earlier UUID-hash reference because a deliberately chosen source UUID could collide with that namespace; a reserved non-UUID namespace eliminates that ambiguity without changing reward policy.
2. Reported interval evidence is an immutable local side table captured in the same source transaction. A hosted canonical event version should incorporate or cryptographically bind this evidence explicitly. No hosted schema draft is claimed ready to apply.
3. The worker has a three-failure pause and private explicit resume, but no deployed scheduler, retry backoff service, operator UI or credential rotation. Diagnostic attempt counts are consecutive committed handled failures, not a durable record of every process launch: a killed database transaction cannot commit its own crash record. A later worker supervisor needs external attempt/lease/crash telemetry. Unknown event types stay blocked; transient failure repair is demonstrated without deleting evidence.
4. Recovery verifies a trusted owner/hash/revision manifest; hashes alone are not signatures or proof against a compromised database operator. General authoritative database restore, signed manifests, disaster recovery and restoration of capture/delivery checkpoints require further work. The operator repair test restores one bounded corrupted field, not an arbitrary production database.
5. The 1,000-row checkpoint ceiling and history-dependent scans remain. The work proves bounded records and correct replay, not unlimited throughput or constant-memory recovery.
6. No hosted JWT signature verification, PostgREST grants, OAuth, token expiry, real UI offline queue, hosted source triggers or authenticated production smoke tests were performed. Actual users and villages were not accessed.

## Prerequisites for a later hosted, feature-disabled rollout

1. Approve this local implementation and the focus policy separately. Preserve the ordinary offline timer and source-saving UX.
2. Review an additive, versioned hosted schema and exhaustive real source-write inventory; preserve the existing Realm migration unchanged. Do not copy local test roles, test faults, auth doubles or fixture bootstrap into production.
3. Define explicit per-account source cutover and provenance, event schema/evidence versioning, pinned timezone behavior, account lifecycle/tombstone retention and old-client correction contracts.
4. Test genuine JWT/PostgREST identity derivation, RLS, function ownership/search paths, direct-write bypasses and worker least privilege in a dedicated hosted QA project with disposable accounts.
5. Add a disabled-by-default rollout gate, bounded scheduler/backpressure, lag and poison alerts, retry backoff, unsupported-event repair procedure and a shadow-only kill switch. Source capture failure must still fail the source write visibly; scoring failure must not undo saved source data.
6. Design paged consistent checkpoints, independently trusted manifests/backups, full projection/capture/delivery restoration, history-scale indexing and capacity benchmarks. Keep all evidence until a reviewed retention policy exists.
7. Perform browser/API compatibility and account-switch/offline tests before integrating any public UI. Keep shadow values inaccessible to spending and keep legacy village migration inactive.
8. Obtain separate hosted-change approval. Real reward activation, existing village migration and application release require later explicit approval and their own validation gates.

Recommendation: proceed to architecture/product review and a hosted-rollout plan after resolving these prerequisites; do not enable rewards or apply hosted changes on the strength of local parity alone.
