# Stage 8B.2 local review — 15 December 2026

Stage 8B.1 is merged. Stage 8B.2 is implemented and validated locally on `codex/realm-trusted-source-capture-local`, based on merge `14e1951acdc75c5c652a57c433472d22a03a7842`. The Stage 8B.2 files remain uncommitted and unpushed. No hosted database was contacted, no real source record or village was changed, and no real reward was created.

## Part A: Stage 8B.1 finalization

- PR **[#44](https://github.com/vladan-masic/carpe-acta/pull/44)**, implementation `facb1a41068ba8105c1d25022debaa7d31cc29bf`, merge `14e1951acdc75c5c652a57c433472d22a03a7842`.
- Reviewed all 13 added files / 1,475 lines: only `local/realm-authority` and `docs/design/realm-stage8b1`. No application, dependency, deployment configuration or Supabase migration changes.
- Re-ran 20 PostgreSQL groups, 7,642 parity cases (3,401 allowed / 4,241 rejected), 6,031 generated accounting transitions, 676 application tests, TypeScript, production build and Realm build guard before merging.
- Vercel and Netlify PR previews passed. Vercel's merged-main deployment status is successful. GitHub's merged-commit build/deploy/report checks also report success. A separate Netlify production deployment ID/commit association was not retrieved; do not equate those GitHub checks with a Netlify API verification.
- Both production `/realm` URLs return HTTP 200 and reference the same `index-D2M5h-hT.js` / `index-DLnN8zqw.css` assets as the unchanged application build. This verifies unchanged delivered entry assets, not a new authenticated browser smoke run.
- No hosted migration or activation. The normal application rebuild contains no local SQL/engine code. Stage 8B.1's previous application baseline is `b2a566125ef1cf94dd208f0105194b3dde18f478`; app source is unchanged by PR #44.

## Implemented architecture

See [source inventory](SOURCE-INVENTORY.md) and [API contract](API.md).

The local runner creates an empty private PostgreSQL cluster. It installs existing source schemas locally, a Supabase-style claims/roles adapter, and the capture drafts. It explicitly excludes `202612120001_realm_account.sql`. No file is placed under `supabase/migrations`, and no application import, environment flag, configuration or UI is changed.

Source transactions derive their account from `auth.uid()`. An expected owner supplied by the future client is only an account-switch guard. A private transaction-scoped context row classifies versioned live writes and imports; clients cannot manufacture this capability with metadata, custom headers or session settings. Old/direct writes remain `legacy_unverified` and cannot introduce eligibility, while corrections/restorations of already eligible identities remain visible.

A short per-account advisory gate precedes source, collection and receipt row locks. Semantic triggers write a permanent identity projection, immutable canonical event and immutable outbox row in the same transaction. Sequence increments are transactional; failed inserts roll them back. Acceptance times are obtained from the server after the account gate. Title, rank, feedback and repeated Done-state updates produce no completion event. Bulk task completions have deterministic UUID order.

Source capture has no access to the isolated economic engine. It neither calls a reward function nor accepts wallet/reward amounts. The local delivery worker has a private entry point, locks a separate consumer cursor, and atomically records ordered deliveries. Replaying or running multiple workers does not duplicate them. It demonstrates transport reliability only; there is no source-to-reward translation, shadow scoring or issuance in this phase.

## Schema and permissions

| Local objects | Purpose and access |
| --- | --- |
| `realm_source.ingress`, `context` | Account sequence and private, transaction-bound provenance capability. No client table privileges. |
| `identities` | Durable `(owner,kind,key)` identity, monotonically advancing version, original fact, eligibility candidate, active state and permanent deletion marker. No DELETE. |
| `events`, `outbox` | Immutable bounded canonical evidence and durable delivery requirement, joined by owner/sequence FK. No producer acknowledgments or deletion. |
| `receipts` | Immutable account/request fingerprint and bounded acknowledgment. Exact retries return it; altered payloads fail. |
| `starts`, `tip_catalog` | Immutable server focus starts and trusted catalog admission. Browser timestamps/catalog metadata cannot write these. |
| `consumer`, `deliveries` | Separate cursor and immutable delivery identity. Worker API only; no reward privileges. |
| `legacy_fixture`, `legacy_activation`, `legacy_receipts` | Explicit compatibility doubles, not the live Realm schema. Activation helper is private to test administration. |
| `realm8.audit_pending`, `audit_headers`, `audit_rows` | Coalesced in-transaction row changes, immutable bounded headers and immutable per-entity effects. Replaces the growing full entitlement/cycle snapshot in this rehearsal only. |
| `realm8.checkpoints`, `checkpoint_rows` | Immutable, digest-checked normalized checkpoint, capped at 1,000 entity rows. |

All new tables have ENABLE and FORCE RLS and an explicit internal NOLOGIN-role policy. No anonymous/authenticated direct access is granted to private schemas or tables. APIs use fixed empty search paths; PUBLIC execution is revoked, including global default function execution. The source gateway is a non-superuser, non-BYPASSRLS role and follows source-table owner policies; its focus correction UPDATE privilege is not granted to callers. Authenticated users cannot assume that role, disable triggers, truncate source tables or invoke delivery/internal helpers.

Tests connect as a **non-superuser authenticator**, assume only `authenticated` or `anon`, and supply request claims. This models the database half of Supabase/PostgREST after JWT verification. It does not verify JWT signatures, PostgREST routing/schema exposure, connection pooling, refresh tokens, OAuth or timed expiry. Arbitrary SQL access to a role permitted to set its own request claims is not an authentication boundary; a real deployment must keep that capability behind the trusted gateway.

## Identity and correction behavior

- Historical/known imported Done tasks never gain a first entitlement by reopening and recompleting. Imported open tasks can qualify later. A deleted open identity cannot be recreated to gain a first completion. Ordinary task deletion retains the existing active completion as housekeeping.
- Tips retain occurrence and catalog identity. Undo is a correction; explicit restore targets the original occurrence/version. New occurrences of the same tip are distinct history, while Stage 8B.3 must map them to the approved economic weekly catalog slot. Capture never awards currency per row.
- Focus confirmation is independent of parent/subtask completion. Eligibility requires an immutable **server start** for an owned task and server acceptance end, confirmed seconds within elapsed time and 43,200 seconds, and no overlap with a previously admitted interval. Missing/expired/overlapping/imported/old-client sessions remain saved as history without eligibility.
- Original admitted intervals stay reserved after deletion/correction. Corrections can reduce to zero and restore up to original seconds. Archive removes visible history without changing the economic fact; a subsequent correction still works without a visible row. Old-client DELETE conservatively corrects away an eligible session.
- Repeated and changed-payload transport retries, source-version CAS and permanent tombstones are distinct defenses. Request UUID uniqueness alone never establishes a new accomplishment.

## Audit and deterministic recovery

The approved Stage 8B.1 policy, reducer, entitlements, budgets and adjustment algorithms are unchanged. An extension replaces only its audit/export mechanism in the new rehearsal cluster and adds the specified pending-economic-event command barrier.

The former audit copied every entitlement and reversal cycle on every revision. The new audit retains a bounded full **first-chapter world** and wallet/XP/cursor summary (≤32 KiB), input (≤32 KiB), and at most 128 changed entity records (≤16 KiB each). Facts, periods, entitlements, reversal cycles and donor allocations are recorded only when they change. The world contains the fixed catalogs and eight-entry display journal; it does not grow with source history. No rows are added to the old `transactions` table in this rehearsal.

Headers chain SHA-256 digests over canonical input, state, ordered effects and previous hash. `audit_page` returns at most 16 revisions. Recovery applies normalized after-images to reconstruct all economic projections plus materials, buildings, research, forest stages, destinations and contracts. An immutable checkpoint binds its state and latest entity rows to a content digest and ledger hash. Full replay and checkpoint-plus-tail replay must agree with the actual PostgreSQL projections, including debt and donor allocations.

The tests caught and corrected a checkpoint SQL ordering error that selected an older value for a repeated identity. Both recovery paths now pass after repeated corrections and partial repayment/restoration. Missing revisions and altered record contents are rejected. Digests detect corruption against a trusted manifest; they are not signatures and do not make a user-supplied export authoritative. No raw projection restore, wallet replacement or administrative repair endpoint is exposed.

Checkpoint construction is deliberately bounded at 1,000 entity rows. Larger histories retain the immutable ledger and use paginated replay until a reviewed scalable checkpoint protocol is added. No evidence is truncated to meet a bound. Automatic checkpoint scheduling, retention, offsite backup and projection repair remain operational work.

The pending-command barrier applies to the isolated Stage 8B.1 **economic fixture stream**. It checks already-applied receipts first, then prevents fresh spending while committed economic events remain unprocessed. Connecting the new source sequence to a shadow/economic cursor is intentionally deferred.

## Validation results

| Gate | Result |
| --- | --- |
| New PostgreSQL suite | **17 groups PASS**, 19 disposable account identities; 41 concurrent operations plus 80 generated source-transition operations. |
| Capture semantics | Task edits/reorder/Done upserts, bulk ordering, imported open/Done, historical backfill, subtask separation, delete/recreate, tip undo/import/restore/catalog identity, focus admission/correction/archive/restore all PASS. |
| Security/provenance | Anonymous/foreign denial; owner-pinned request rejection; private helper/table/role denial; trigger-disable/truncate denial; headers/GUC spoofing cannot earn; no capture privilege in economic schema — PASS. |
| PostgreSQL concurrency | Same-request and altered-payload races; same-revision CAS; old/direct/bulk source lock ordering; overlapping focus admission; multiple delivery workers; migration-versus-write/source-cutover races — PASS. No observed deadlock in supported request paths. |
| Failure/retry | Injected outbox failure rolls back source + sequence + event; failed worker transaction leaves all events pending; paused delivery does not stop source saving; exact replay creates one delivery per event — PASS. |
| Compatibility guards | Stale preview, one-time activation fixture, immutable recovery, old receipt rejected after activation under legacy lock — PASS. Actual V1 migration not executed. |
| Bounded recovery | Complete first chapter plus trading, source facts, budgets, wallet, XP, adjustments, allocations, repeated correction/restoration; full and checkpoint-tail reconstruction — PASS. |
| Approved Stage 8B.1 suite | **20 groups PASS**; 7,642 SQL/TS cases (3,401 allowed / 4,241 denied); **6,031 generated accounting transitions**, 59 disposable accounts. |
| Existing app suite | **676 tests / 66 files PASS**, including guest storage, imports, authenticated ownership, async account switching, task/focus/tip separation and Realm persistence. |
| TypeScript / production build | PASS; existing >500 KiB bundle-size advisory remains non-blocking. |
| Realm / My Tasks build guards | PASS; public routes, bilingual Realm labels, 49 artwork files, persistent simulator and exclusion of development previews verified. |
| Local isolation / cleanup | Production tracked files unchanged; capture/authority identifiers absent from bundle; original Realm migration unchanged and excluded from runner. All test clusters and disposable records removed by cleanup traps. |

Machine-readable evidence: [capture results](results.json), [economic regression](economy-regression.json), [application/build summary](application-validation.txt). The Stage 8B.1 result file was restored after its harness regenerated timing measurements; its new run is recorded separately here.

## Deviations and remaining risks

1. **Server focus start is an additional local protocol.** It is the concrete way this draft satisfies the prohibition on using browser timestamps for eligibility. The prior design's historical/browser-only interval cannot prove server timing. Existing offline/old-client sessions retain source-saving behavior but receive no new eligibility. This protocol needs product review and future UI work; it does not alter the approved two-minute reward threshold or add a days-per-week restriction.
2. **Old focus DELETE is ambiguous.** It is treated as correction for safety. Archive/privacy requires the explicit new operation and future UI copy. No current UI behavior has been changed.
3. **Strict bounded new API.** Requests are limited to 4 MiB, new tip IDs/catalog IDs to 160 characters, canonical identity keys to 320 characters and fact sizes to 4/8 KiB. Existing browser DTOs fit these bounds. Existing direct SQL tip columns allow arbitrary text, so a future hosted migration must inventory oversized legacy identities and provide an explicit normalization/quarantine strategy before enabling capture; it must not silently lose source writes. No real records were inspected here.
4. **The V1 compatibility layer is a test double.** It verifies guard ordering, stale revisions, receipts and recovery preservation, not the entire hosted Stage 7B stack. Real Supabase/PostgREST, full validated-snapshot cutover and production-origin browser checks require separate approval. No actual village is eligible for activation in this phase.
5. **No processing integration.** The worker only records deliveries. Source-to-entitlement mapping, poison-event diagnostics/quarantine, operational retry/backoff/monitoring and reward-policy execution belong to shadow scoring. No event is deleted on error; an ordered worker stops at its failing transaction.
6. **No deployment migration prepared.** Drafts locally rename/wrap existing source RPCs and install triggers; they are executable rehearsals, not a vetted hosted additive rollout. Hosted role grants, API-schema exposure, compatibility with feedback and account deletion, production-scale bulk latency, lock contention, privacy retention and PostgREST transactions still require review/testing.
7. **Recovery limits are explicit.** Checkpoint bound, backup/retention, schema/catalog evolution, authenticated export pagination and revisioned projection repair need further work. Current recovery is deterministic reconstruction and comparison, not an activated repair service.
8. **Self-reported work is not externally proven.** A malicious user can invent distinct tasks/occurrences. Server provenance proves the accepted operation path and identity, not subjective effort. The approved budgets/diminishing rates remain essential. No real monetary or competitive use is supported.

## Recommendation

Proceed to **Stage 8B.3 local, nonspendable shadow scoring after review**, using only synthetic/disposable data. Translate canonical events in strict account order, pin the approved acceptance-time policy and semantic entitlement identities, and compare shadow outcomes with the existing economic oracle before considering any hosted capture rollout. Preserve source-saving independence and old-client corrections throughout.

Stage 8B.2 is ready for this local review, not for hosted deployment or account activation. Stop here: no Stage 8B.2 commit, push, merge, migration, reward activation or application integration has been performed.
