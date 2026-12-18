# Stage 8B.4 architecture and migration review

## Boundaries and versions

The approved Stage 8B.1 accounting functions, world validator and seven-category reducer are extracted without behavioral edits. Stage 8B.2 source capture and Stage 8B.3 ordered shadow processing remain separate responsibilities. No public spending, account activation, legacy import or wallet-replacement endpoint is introduced. Shadow projections are separate private identities; a shadow `wallet`/`xp` is never a spendable Stage 7B village balance.

| Component | Version / responsibility |
|---|---|
| Reward policy | `pilot-1`; unchanged 8/4/2 tasks, focus 2/10/25 minutes, limited tips, 12 weekly support, paired XP and 24/80 ordinary caps |
| Canonical event | Schema 1; immutable server sequence, acceptance time, provenance and semantic source version |
| New public source API | `realm_source_write_v2`, `realm_source_read_v2`; owner derived from verified request, no owner selector |
| Focus admission | `bounded-report-1`; server enrollment lower bound plus seven-day lookback, bounded report, immutable interval reservation |
| Shadow handler / receipts | Handler 1; original semantic identities, allocations and exact corrections preserved |
| Audit | Version 2 bounded state/header and normalized after-images; no complete entitlement projection per event |
| Checkpoint | Format 3 pinned pages and immutable manifest; no 1,000-row limit |
| Worker API | Version 1 lease/delivery/run/diagnostics; service-only |

The fully expanded draft is `local/realm-readiness/migrations/202612160001_trusted_shadow_DRAFT.sql`. `generate-draft.py` records all inputs and the output SHA-256. It explicitly excludes local login/fixture roles, fake auth bootstrap, test data/faults, activation/spending APIs and old unbounded transaction storage. Test-only primitives are kept in separate files and never included in the draft.

## Source capture and compatibility

The [Stage 8B.2 source inventory](../realm-stage8b2/SOURCE-INVENTORY.md) remains the source-write inventory: production application files have not changed since that review. Its provisional server-start requirement is superseded here by bounded reports. The local rehearsal now also installs the actual Stage 7B migration **into a new empty disposable database**, rather than using a Realm persistence double.

Old RPC signatures and direct source-table grants remain available. The draft moves the existing task/focus implementations into a private schema and supplies compatible gated wrappers. BEFORE-statement owner gates and AFTER-row semantic capture cover direct writes. New provenance comes from an inaccessible transaction-bound context table; claims, headers, timestamps and client metadata cannot set it. Old/direct saves remain unverified. Existing eligible identities can still be corrected through old writes.

Passive event capture starts when the draft is installed; **eligibility, scoring and activation are not enabled**. This is an intentional distinction: disabled feature flags do not remove capture's write latency, storage growth or failure surface. Both the global eligibility flag and explicit account enrollment must permit new API eligibility. Enrollment has a server-owned cutover; reports ending before it remain history-only. Shadow processing has a separate kill switch, and activation is constrained false. There is no automatic enrollment or projection creation RPC.

Source records, semantic identities, events, outbox entries and write receipts commit in one transaction. Delivery later records the exact event digest. Scoring consumes only the next committed sequence and never skips poison or missing evidence. A source write can fail if mandatory capture fails; a later worker failure cannot roll back a committed source record. Original awards—including zero and clipped awards—remain frozen through reversal/restoration, with the unchanged 50% adjustment settlement.

Focus evidence copies its admission decision from the canonical event produced by the same transaction, rather than re-reading mutable flags between triggers. This keeps the source decision and scoring evidence consistent during operator flag changes.

Known historical Done tasks/tips/focus sessions are backfilled as ineligible identities, never reward events. Known open tasks can later qualify through a new versioned completion. Retained import IDs and focus receipts become permanent tombstones even when the visible source is absent. Source deletion does not erase these identities. Task deletion is housekeeping; tip undo is correction; focus archive and correction are explicit different operations. A previously deleted task/tip whose ID was already lost before capture cannot be reconstructed from absent evidence; no historical reward is inferred.

## Installation preflight and cutover

The draft first verifies the existing schema and required RPC signatures, rejects namespace collisions, acquires source/V1-village table locks with a five-second lock timeout, checks unsupported identifiers, then verifies exact stored bodies/security mode of the three wrapped RPCs against the reviewed migration files. It is one transaction, with a 120-second statement timeout. A mismatch, unsupported record, lock timeout or later error rolls back the installation. It is not an idempotent rerunnable patch; migration history must control a future promotion.

Normal source and V1 Realm writes first hold a key-share lock on the parent auth account, before advisory gates. Account deletion already holds that parent row lock before its trigger takes those gates. This avoids a parent-FK/advisory-lock inversion; local tests cover both write-before-delete and delete-before-write orderings.

The exclusive installation locks fence old writes while baseline identities, wrappers and triggers are established. The local test queues an authenticated old-client write during that lock, verifies it waits, and verifies its resulting event is unverified after commit. Existing synthetic tasks, tips, import IDs, missing-start focus history, orphaned focus receipts, Stage 7B village and mutation receipts retain identical public-table fingerprints.

| Existing-data case | Non-destructive handling |
|---|---|
| Task / focus IDs | Existing UUID constraints already bound identifiers; no conversion or truncation |
| Tip occurrence/catalog ID over 160 characters | Stop the whole draft transaction; leave all records unchanged. Review a compatible representation/quarantine design before retrying |
| Historical Done/imported completion | Ineligible baseline, not retrospective entitlement |
| Imported open task | May qualify only on a genuine later versioned completion |
| Missing focus start | Preserve history, ineligible; no inferred timer start |
| Receipt with deleted focus row | Permanent tombstone; no recreated claim |
| Long retained task import arrays | Preserve IDs; aggregate preflight reports counts and flags large arrays for installation-volume rehearsal |
| Existing Realm/operation rows | Unchanged; an empty V2 registry leaves old CAS and exact retries working |
| Future activated V2 account | V1 wrapper checks registry under advisory lock 714 before both new save and old receipt retry, returning upgrade-required |
| Account erasure | Auth-user lifecycle trigger removes only that owner's private evidence/projections and permits ordinary FK cascades |

The old source tables permit some text values larger than the new capture's bounds. A normal existing client remains compatible, but an arbitrary oversized direct write can now fail visibly rather than silently losing capture. This is a **hosted rollout review gate**, not permission to truncate data or silently change the old schema. `preflight-report.sql` is a review query for aggregate counts/catalog metadata; it has not been run on personal production data.

The V2 registry is deliberately empty and has no activation API. Testing an operator-created synthetic marker verifies denial of old V1 saves; it does not implement or activate real legacy migration. Future activation still needs a separately approved preview digest/revision/source-sequence CAS, one-time opening entry, immutable recovery copy and idempotent activation receipt.

## Authentication and permissions

The local gateway is the official PostgREST 16.8 binary and performs real HMAC JWT signature, audience and expiration validation. Local fixture JWTs are generated only in a private temporary directory. `auth.uid()` is a compatible claim-reading fixture, not a JWT verifier. Raw SQL role tests explicitly use simulated claims and are not counted as cryptographic authentication tests.

The public V2 functions derive `auth.uid()`, require an authenticated role, a nonexpired claim and a still-existing account. A private migration-owner boolean helper checks account existence without granting the capture owner access to personal auth fields. The function bodies set a fixed empty search path. All new private functions and public V2/worker entry points fix their database timezone to UTC, so PostgREST timezone preferences cannot change canonical timestamp hashing or the seven-day elapsed admission window. Account reward dates still use the explicitly stored account timezone. Private owner roles are NOLOGIN, NOSUPERUSER, NOBYPASSRLS; the source owner inherits the existing authenticated source privileges and gets only the additional owned focus-correction permission. Private tables use FORCE RLS and explicit internal policies. Anonymous/authenticated/service callers have no direct private-schema/table access. No internal helper is executable by PUBLIC.

Only `service_role` receives the new delivery, lease, run and diagnostic RPC grants. It cannot use these RPCs to replace a wallet, manufacture a source event, change flags/enrollment, resume a paused owner or activate a village. The existing Supabase service credential is inherently privileged elsewhere in the project: these narrow RPC grants do not turn that credential into a globally least-privileged secret. A dedicated worker principal with just these four grants is preferable before hosting a worker; platform/JWT-role provisioning must be reviewed first. Never put that credential in a browser.

Checkpoint construction and explicit repair/resume remain private operator operations. Ordinary worker credentials cannot erase evidence or repair projections. Genuine Supabase Auth issuance, refresh-token rotation/revocation, asymmetric JWKS rotation, Kong configuration, hosted role memberships, PostgREST prepared-statement/cache reload and managed `auth.users` trigger privileges are **not tested** by this local environment.

This separation follows the [PostgREST authentication model](https://docs.postgrest.org/en/stable/references/auth.html), [Supabase API grants/RLS guidance](https://supabase.com/docs/guides/api/securing-your-api), and [fixed-search-path function guidance](https://supabase.com/docs/guides/database/functions). No hosted project was contacted to verify its current settings.

## Checkpoints and reconstruction

`begin_build(owner, request)` briefly locks the economic state and pins the latest committed revision, audit hash, complete bounded world/wallet/XP state and policy/timezone configuration. An identical request returns the same build; a different owner cannot reuse it. New source events and commands can then continue.

Each `next_page(request, expected)` transaction locks only its build, selects the latest normalized after-image at or before the pinned revision, ordered by bytewise `(entity,key)`, and writes at most 32 rows. A supporting owner/key/revision index and 4 MiB SQL `work_mem` bound page working memory; sorts can spill to disk. Page insertion and the build cursor advance atomically. Exact page retries return identical content. A process killed mid-page leaves the cursor/page unchanged; the same build resumes without discarding previous evidence.

The terminal page seals a manifest with owner/build, target revision, audit root, bounded state/configuration, page count, row count and chained page root. Pages/manifests are immutable. Empty terminal pages are explicit when the row count is a multiple of 32. There is no silent row cap, truncation, automatic retention or evidence deletion. Incomplete builds are not complete checkpoints.

`Recovery` verifies the separately trusted manifest hash, then verifies each page's owner, target, sequence, previous hash, digest, terminal position and ordered unique keys. It streams cells into SQLite with a 2 MiB cache. Tail audit replay is limited to 16 headers per request and verifies revision/hash continuity. Missing, altered, reordered, duplicate and incomplete evidence fails closed. A fresh reconstruction database is required; interrupted reconstruction can restart from the retained checkpoint. An interrupted **checkpoint construction** resumes from its committed build cursor.

The reconstructed state includes wallet, cumulative XP, spent value, legacy digest, complete materials/buildings/research/forest/regions/contracts, entitlements, periods, facts, reversal cycles and donor allocations. Shadow mapper/cursor evidence remains in the canonical stream, audit inputs and immutable scoring receipts; this prototype reconstructs and verifies the economic projection, not a general automated disaster restore of every auth/source table.

A digest is integrity evidence, not an administrator-proof signature. Preserve trusted manifest roots separately in access-controlled immutable backup storage before relying on them for disaster recovery. Audit and source evidence remain authoritative and retained. Checkpoint storage itself is one full normalized projection per checkpoint; scheduling every event would recreate quadratic growth and is explicitly not proposed.

## Worker operations and rollback

Delivery is bounded to 100 events and scoring to 1–32 events. A lease commits before processing, carries a random fencing token and expires after 30 seconds. Job → projection → economic state is the processing lock order. Concurrent claims use SKIP LOCKED. Wrong/old tokens fail; committed scoring receipts prevent duplicate effects after response loss. Handled failures use 2/4/8-second backoff and pause the projection on the third failure. Lease expiry records separate crash evidence; five consecutive expired leases pause the job. A successful run resets the crash count.

The external-monitor prototype evaluates lag, backlog, drift, pause and expired-lease counters without source titles, notes or tokens. A completely dead worker cannot log its own death; an independently scheduled monitor must inspect lease deadlines/heartbeats. The local tests terminate an actual PostgreSQL backend mid-processing and separately simulate deadline expiry for bounded, fast repeat-crash tests. They do not claim five real 30-second waits or a deployed external monitor.

Recovery is explicit: inspect the failed sequence and SQLSTATE, retain all evidence, repair the dependency or reconstruct the projection, verify conservation/digests, then call the private resume operation with the expected next sequence and bounded reason. Resume appends maintenance evidence and never advances past the failed event. A normal worker cannot invoke it. Poison pauses only the affected projection; another owner continues.

The global shadow switch stops new leases/runs, leaving source capture and evidence intact. A run already inside its transaction may finish; the switch is not retroactive transaction cancellation. Roll application code back to the previously approved application while leaving additive tables, triggers, identities and receipts in place. Disable new eligibility and shadow processing; old APIs continue saving sources and capturing corrections. Do not drop evidence, reopen budgets, reapply the Stage 7B migration or attempt a destructive SQL rollback.
