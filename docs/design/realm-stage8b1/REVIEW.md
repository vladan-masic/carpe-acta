# Stage 8B.1 local authoritative economy — review

Date: 2026-12-14. **Implemented and validated locally; stopped for review.**

Branch: `codex/realm-authoritative-economy-local`.

Baseline: latest fetched approved main, `b2a566125ef1cf94dd208f0105194b3dde18f478` (merged PR #43). No implementation commit was created. No push, merge, deployment, hosted database connection, real activity integration or existing village activation occurred.

The production source tree, existing application tests/dependencies and hosted migration directory are unchanged from that baseline. In particular, `202612120001_realm_account.sql` was neither changed nor executed. Earlier untracked reports/design artifacts were preserved.

## Result and recommendation

The local engine passes its economic, replay, ownership, SQL concurrency and first-chapter parity checks. The existing application passes all 676 tests, TypeScript validation, production build and the Realm build guard.

**Recommend approving this local phase for progression to a separately authorized Stage 8B.2. It is not ready to activate real rewards or be deployed as a hosted migration.** The remaining integration work and deliberate local substitutions are listed below.

Implementation: [local authority README](../../../local/realm-authority/README.md). Detailed test evidence: [results.json](results.json) and [application validation](application-validation.txt). Reproduction: `bash local/realm-authority/run-local.sh` with PostgreSQL 18 and a suitable Node 24 binary, as documented in the README.

## Implemented architecture

The local implementation is separated from both the application bundle and hosted migration runner:

1. **Immutable pilot policy and catalog.** Task 8/4/2 coins paired with 4/2/1 XP; focus +4/+2 at cumulative 2/10/25 minutes; tip 2/1 under daily/weekly/catalog restrictions; support 12/6 once/week. Ordinary day 24/12; all issuance week 80/40. Original two-minute policy is active on all seven days. Alternative B remains a documented future policy, not active behavior.
2. **Trusted synthetic source queue.** A privileged fixture gateway supplies canonical events with an account sequence and accepted timestamp. An ingress lock orders commits. Source enqueue commits separately from economic processing; a failed reward batch does not erase the queued source evidence. This is a local stand-in for future capture, not a connection to real APIs.
3. **Semantic fact/entitlement registry.** Task UUID is durable across reopening; focus UUID and admitted interval are durable across corrections; tip occurrence and catalog/week slot remain reserved after undo. Zero and cap-limited grants are permanent original decisions. Ordinary task archival is housekeeping; correction is an explicit separate transition.
4. **Authoritative economic projection.** Opening coins/XP, current wallet, effective cumulative XP, spending, revision and source cursor are separate from the material/building world. The economic row lock serializes grants, corrections and game spending. Accounts cannot provide replacement values.
5. **Exact correction accounting.** Immutable original claims; numbered reversal cycles; FIFO settlement allocations; restoration refunds only recovered value and cancels remaining debt. Reversing a donor grant leaves its previous repayments intact. Half of a new grant can repay debt; its paired XP is awarded normally.
6. **SQL game command reducer.** Seven allowlisted action categories with independent server catalog/prerequisite/cost logic. Strict argument shapes reject extra balance/world fields. Owner command receipts bind request UUID to the complete canonical request, including expected revision.
7. **One-time legacy opening.** A server-installed validated fixture is reviewed by revision/digest and activated once per account. All eligible assets and progression survive. The immutable full original envelope preserves fictional claims/history/adjustment; the adjustment closes without a coin credit. Legacy value is identified separately from real entitlements.
8. **Recovery evidence.** Append-only revision transactions include inputs, the complete resulting economic/world projection and entitlement/reversal evidence. Recovery exposes only the caller's baseline and transactions. The export includes the original acceptance timestamps, fixed reward timezone and policy. A replay test uses only that export to start a second disposable account from the original baseline, replays ordered events/commands and compares every revision's wallet, XP, spending, debt, cursor and complete world.

No login reward, streak rule, inactivity penalty, decay, historical grant, new gameplay power, artwork change or first-chapter cost change was introduced.

## Database and permission review

The four SQL drafts live in `local/realm-authority/`, **outside** `supabase/migrations/`. They target a fresh standalone PostgreSQL database, not Supabase's existing schema.

| Objects | Purpose |
| --- | --- |
| `policy`, `catalog`, `tip_catalog` | Frozen policy/catalog version and valid tip identities |
| `accounts`, `legacy` | Local owner mapping, fixed reward timezone, serialized ingress, immutable source envelope |
| `state` | Single authoritative wallet/XP/world/revision and immutable legacy opening |
| `events`, `facts` | Canonical source records and durable semantic state/interval reservations |
| `periods`, `entitlements` | Nonreusable day/week capacity and frozen original awards |
| `cycles`, `allocations` | Outstanding correction debt, recovered value and immutable FIFO repayments |
| `receipts`, `transactions` | Exact command retry identity and ordered recovery audit |

All **14 tables** enable and force RLS. Private tables and helpers are inaccessible to client and fixture roles. The NOLOGIN engine role has explicit internal access; no client can assume it. Functions fix an empty search path and schema-qualify private references. PUBLIC function execution is revoked, including default privileges.

The client role can execute only owner-scoped preview, activation, read, refresh, command and recovery functions. It cannot enqueue synthetic sources, install a baseline, call `entitle`, select internal rows, or directly update balances. The fixture role can execute only the two fixture gateway functions and has no direct private table rights.

Ownership is derived from a local mapping of PostgreSQL **session_user**. It is not taken from an owner argument or writable JWT-style setting. The test suite verifies that changing such a setting cannot switch owners. An unmapped authenticated test login receives `42501`. Even a deliberately temporary accidental SELECT grant returns zero internal rows under RLS; the harness revokes that grant afterward.

Local authentication uses a private mode-0700 Unix socket directory, with TCP disabled. This proves database behavior under separate database identities, **not Supabase JWT authentication, PostgREST or hosted RLS compatibility**. That adapter must be reviewed separately in Stage 8B.2 and later hosted preflight.

## Authoritative game commands and parity

Each owner request contains only a UUID, expected revision, action and exact arguments. The engine locks the owner's state, checks an existing receipt first, rejects changed-payload retries, checks revision for new requests, validates the action, calculates the result, advances revision and writes the receipt/audit in one transaction.

An exact retry returns its original applied revision plus current state. A different payload with the same request ID fails with `22023`; a stale new request fails with `PT409`. Reset, import, arbitrary rewards, arbitrary state replacement and unknown actions are rejected.

| Category | Preserved behavior verified |
| --- | --- |
| Construction | Hall/workshop gates, maximum levels, exact coin/material costs, 5%/10% material discounts with ceiling, journal/sequence |
| Supplies | Five-coin price, mine gate, producer/workshop/hall yields, packing/caravans effects |
| Trading | Material unlocks, six-unit payment, 3/4/5 receipt by market level, no coin/XP creation |
| Research | All five costs, academy tiers, prerequisites, one-time completion |
| Forest | Hall/hero gates, three stages, exact food/iron/coin costs, both routes, rewards and journal |
| Regional expeditions | Guild/hero/forest gates, five destinations, trailcraft food reduction, one-time outcomes |
| Tavern contracts | Five levels, exact exchanges, destination prerequisites, one-time completion |

**7,642 SQL-versus-TypeScript cases passed:** 3,401 allowed outcomes match the complete world and wallet; 4,241 denied outcomes match the domain reason. Coverage includes cost boundaries, levels, discounts, material unlocks, supply bonuses, one-time items and XP thresholds through values above the old fictional cap.

Two complete chapter playthroughs also execute through real owner SQL commands, comparing the world after every command. Early research costs **763 coins**; late research costs **783 coins**, exactly matching the existing simulation.

The intentional real-economy difference remains the approved correction policy: debt is settled from future grants and does not confiscate existing structures/materials. Affordable commands are not globally blocked merely by an outstanding adjustment. Effective XP may decrease on correction, so existing hero gates still use the corrected XP; existing upgrades are retained. No new powers are attached to higher XP.

## Accounting invariants and examples

Safe integer domains protect wallet, opening value, XP, spending, revisions and inventory. World validation checks exact shapes, catalog membership, uniqueness, levels, forest range, journal bounds and sequence ordering. Overflow causes a transaction failure rather than truncation or rounding.

Deferred SQL constraint triggers verify at commit:

```text
wallet >= 0
inactive current cycle: debt + recovered = original coins
active entitlement: no open reversal cycle
wallet - total debt = legacy opening + active original grants - spending
wallet + spending <= legacy opening + all distinct original grants
XP = legacy XP + active original entitlement XP
gross period units = sum(original awarded units charged to that period)
```

SQL checks also run after economic transitions. Original entitlement fields and fact identity/admission fields are immutable. Corrections cannot delete a semantic identity or free a period slot. No external API exists for a raw spend amount; the arithmetic stress harness exercises internal primitives under the test administrator, while the separate command tests verify all owner spending boundaries.

Exact tested examples:

| Sequence | Result |
| --- | --- |
| Grant 8, spend 6, undo, grant 10, restore original | Wallet 12, debt 0, spending 6; restoration refunds only the recovered 7 |
| Grant 8, spend 8, undo, grants 8 + 8, restore twice | Wallet 16; second restore has no effect |
| Grant A 8, spend 8, undo A; grant B 8 repays A; spend B's remaining 4; undo B; restore A; spend recovered 4; restore B | Wallet 0, debt 0, spending 16; donor reversal does not erase the first repayment |
| Daily grants 12 + 10, nominal 8 clipped to 2, then zero grant; spend 24; reverse clipped/zero; new-day donor and restores | Clipped original remains 2, zero remains 0; wallet 8 after restoration |
| Spend task/support rewards, correct the only valid source, then add new work and restore | Buildings/materials unchanged; exact task and support reversal/restoration; no extra weekly bonus |

The SQL suite checks **6,031 transitions** against an independent arithmetic oracle: 31 explicit example steps plus 24 deterministic seeds × 250 generated grant/reverse/restore/spend operations. It compares wallet, XP, debt and spending after every step, not only the final result. The SQL conservation checks and deferred constraints remain enabled.

## Concurrency, security and semantic results

All of these passed using real PostgreSQL connections/transactions:

- Two devices spending at the same revision: exactly one commits; the other gets a stale revision. No silent overwrite.
- Concurrent identical request retries: one spend and one receipt, both acknowledgments identify the same applied revision.
- Lost-acknowledgment retry, altered-payload retry and semantic replay under a new UUID.
- Concurrent processing of the same queue: each canonical sequence applies once.
- Race for the last daily capacity and race for the last weekly two-coin unit: limits hold; zero awards remain zero after future restore.
- Concurrent overlapping focus confirmations: one admitted interval; the other permanently history-only. Corrections preserve interval reservations.
- Correction versus spending: the resulting serialization satisfies conservation; the spend either succeeds before correction or is rejected as stale.
- Concurrent activation with new UUIDs: exactly one opening. Repeated import/reset/reward commands cannot create a second opening.
- Anonymous/unmapped and foreign-account access, forged identity settings, direct private writes, helper calls, role escalation and client balance injection all fail.
- Immutable policy/audit/opening data reject updates; an invalid wallet write fails deferred conservation; unsafe integer inventory/reward state is rejected.
- Task ordering, repeated completion, explicit reopen/restore, original-week support, housekeeping archive and zero-grant identities hold.
- Focus splitting, adjacent intervals, duplicate sessions, overlaps, archive-versus-correction, correction/restoration, no-start, future/old/insufficient-duration sessions hold. History-only sessions do not generate money. Focus never completes a task.
- Tip occurrence replay, same catalog/week, daily/weekly limits, undo and exact restore hold. Tip practice never creates task or focus activity.
- A processing error leaves the previously committed source event pending and the economic state/recovery unchanged. Poison events are not silently skipped.
- Fixed account timezone determines day/week; local Monday near the UTC Sunday boundary is tested. UTC interval arithmetic across a DST transition is tested. Dynamic timezone migration/bridge periods are not implemented or claimed tested.

## Existing application regression validation

| Gate | Result |
| --- | --- |
| Existing full application suite | **66 files, 676 tests passed** |
| TypeScript (`tsc -b`) | **Passed** |
| Production Vite build | **Passed**, 315 modules; existing nonblocking chunk-over-500-kB warning |
| Realm production build guard | **Passed**: public lazy Realm page, persistent simulator, bilingual labels, 49 artwork files, direct-route rewrites; development previews excluded |
| Production source / tests / dependencies / hosted migration diff against baseline | **Empty** |
| Local SQL suite | **20 groups passed**; 7,642 parity cases; 6,031 accounting transitions |
| Clean-cluster reproducibility | **Passed**, all four drafts installed into a newly initialized PostgreSQL 18.7 database |

No browser or hosted smoke test was needed or performed for this local-only phase. Existing guest/account persistence is covered by the unchanged application regression suite and unchanged production adapters; this is not a claim of fresh live-host validation. No OAuth or token-expiry test was performed.

## Deliberate scope reductions from the full Stage 8B specification

These are local-phase boundaries, not hidden production integrations:

1. **Identity:** local database logins substitute for verified Supabase identity. No `auth.users` dependency or hosted role modification.
2. **Source capture:** privileged synthetic events substitute for production triggers, wrappers/outbox, imports and worker leases. Actual Tasks/Tips/Focus paths are untouched. `historical_task` represents already-completed history; open-source registration and live API classification belong to Stage 8B.2.
3. **Legacy admission:** the fixture loader reuses `parseRealm()` before SQL admission. The SQL fixture installer is trusted and does not independently replay the fictional reward ledger. It must never become an untrusted upload endpoint. Production baseline validation and V1 mutation guards require a separately reviewed adapter.
4. **Preview:** installed legacy sources are immutable, so this local digest preview has no expiry. Mutable production snapshots require expiry and a lock shared with legacy writes. No existing account is activated here.
5. **Timezones:** fixed IANA timezone per disposable account. No timezone-changing command, bridge allowances, travel policy or historical re-bucketing.
6. **Audit storage:** full after-state and entitlement/cycle projections provide straightforward local recovery evidence. A production implementation needs bounded delta records/checkpoints and paginated exports/history to avoid quadratic storage growth.
7. **Operational delivery:** bounded owner refresh processes up to 100 events. There is no external scheduler, retry backoff, poison-event repair console, live monitoring, account erasure workflow or activation UI. A failing event remains pending.
8. **Deployment compatibility:** these drafts create isolated roles/schemas from scratch. They are not an additive hosted migration and must not be copied unchanged into the production migration directory.

## Stage 8B.2 recommendations

Keep the feature dark. Add ownership-checked source wrappers, transactional canonical capture and durable source versions without placing reward calculations inside source writes. Prove that direct/old write paths cannot manufacture new eligibility, while corrections still propagate. Distinguish completed historical records, imported open work, ordinary deletion/archive and explicit correction.

Replace the local identity/fixture adapter with verified server identity and complete server-side baseline admission. Add migration guards shared with V1 persistence, stale-preview protection and old-client rejection before any QA activation. Preserve all existing receipts and recovery data.

Normalize bounded ledger effects and source indexes before long-running accounts; retain the replay test as a nonnegotiable gate. Add worker lease/restart/poison-event tests and delivery observability. Test timezone schedule/bridge periods if that feature enters scope. Verify compatibility and permissions against the real Supabase project only after separate authorization.

## Cleanup and stop boundary

The final clean run used **59 disposable local accounts**. Its fresh cluster, roles, records and socket directory were removed automatically. The earlier disposable debugging cluster was also stopped and removed; no Stage 8B.1 cluster directories remained at verification. Test results contain no credentials, user content or personal records.

All work remains uncommitted on the dedicated branch. **No hosted changes, activation, release or Stage 8B.2 implementation is authorized by this report. Stopped for review.**
