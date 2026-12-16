# Local shadow architecture, version 1

## Isolation and ownership

Only a disposable PostgreSQL database is used. Public application files, production dependencies, source APIs in the running application, existing migration files and hosted databases are unchanged. Each synthetic source account has two separate synthetic projection UUIDs: `strict` and `reported`. Projection login names have no database login roles. Opening coins and XP are zero. This is not a legacy village migration.

`realm8_engine` owns `realm_shadow`; all its tables force RLS. The engine receives read-only RLS access to canonical events, immutable delivery records, ingress counts and comparison evidence. It cannot change source records through the worker. `realm_source_owner` cannot access the economy. `realm_shadow_worker` can execute only `run(uuid, int)` and `diagnostics(uuid)`, through a local non-inheriting test login. Authenticated/anonymous source clients cannot call these functions, read projections, choose a scoring owner, resume failures or issue commands. Old isolated client activation/spending grants are revoked inside this test database. No JWT is accepted by the scoring worker.

This remains a local auth-role adapter, not real JWT verification. A hosted implementation requires verified JWT/PostgREST tests, a reviewed worker credential boundary and project-specific permission review.

## Capture, delivery, scoring

1. The unchanged Stage 8B.2 source transaction updates the source, canonical event, permanent identity, receipt and outbox atomically. Outbox failure rolls all of them back.
2. Its existing independent `drain` function commits an immutable delivery digest and delivery cursor. It calculates no rewards.
3. The new worker locks one projection, then its economic state. It accepts only the exact next source sequence with a matching delivered digest. It processes 1–32 events per call. A missed delivery leaves the cursor in place.
4. Each event maps canonical facts to the unchanged private Stage 8B.1 economic functions. Mapping, state, bounded audit delta, unique scoring receipt and cursor form one atomic subtransaction. Previously successful events in the batch can commit if a later event fails.
5. A failure rolls back that event's effects, records only sequence/attempt/SQLSTATE/time, and returns without processing later events. Three failed attempts pause that projection. A private operator resume appends maintenance evidence; it neither deletes failures nor skips an event. Unsupported event types remain blocked until a reviewed handler is available.

Independent projections/accounts can continue. Lock order is projection → economic state; the worker never acquires the source write gate. Concurrent delivery and scoring are safe because neither stage changes the other's immutable evidence. Exact worker retries use the cursor and unique `(projection, sequence)` receipts, not a new grant request UUID. Source retries retain the original Stage 8B.2 request fingerprint semantics.

No SQL amount, wallet, replacement world, policy or acceptance timestamp is accepted from a browser. Worker batch size is the only configurable execution input beyond a private projection identifier. The stored policy is `pilot-1`; paired coin/XP grants, budgets and 50% settlement remain unchanged.

## Event mapping

| Canonical event | Economic effect |
|---|---|
| First eligible task completion | `task:<source UUID>`; first three distinct completions in its acceptance day receive 8/4/2 coins and 4/2/1 XP, subject to shared budgets |
| Task reopening/recompletion, including legacy-client correction | Toggle the original entitlement using its economic fact version; original amount/day/week remain fixed |
| Task title/rank or repeated Done upsert | Capture emits no event; no accomplishment is created |
| Imported completed/historical task | No grant; later reopen/recomplete does not change its ineligible origin |
| Imported open task, later genuine completion | Eligible at the new trusted completion, using its server acceptance period |
| Ordinary task deletion | Archive only; original earning remains active and the permanent identity cannot be reused |
| First admitted focus confirmation | Daily aggregate `focus:<day>:120`, `:600`, `:1500`, each 4 coins/2 XP; never completes a task |
| Focus correction | Reconcile original-day aggregate and original-week support; original threshold awards, including clipped/zero awards, are retained |
| Focus archive | Visibility change only; no reward reversal |
| Eligible tip occurrence | `tip:<week>:<catalog ID>`; 2 coins/1 XP, at most one occurrence per day, three per week, same catalog once per week |
| Tip undo/restoration | Toggle that occurrence's original admitted entitlement; no fresh slot or budget |
| Subtask transition | Recorded and acknowledged, no reward category |
| Active eligible task or ≥120 admitted focus seconds in a day | `support:<Monday date>`; once-weekly 12 coins/6 XP, exempt from ordinary daily cap but inside weekly 80-coin cap |
| Unknown event/schema or version gap | Stop; retain event and failed-sequence evidence |

The mapper keeps last source versions separately from economic fact versions: source operations can be noneconomic, while corrections still need the correct economic CAS version. A bridge-owned ineligible `focus-parent:<source UUID>` task-reference fact records a focus parent. Its reserved text key cannot be a completion UUID; this avoids both turning an open task into a completion and collisions with deliberately chosen task IDs. Actual completion entitlements use the real source UUID, never the reference. The bridge inserts this nongranting fact directly under the private engine role, with automatic audit capture; the approved economic functions remain unchanged. References can add one bounded fact per focus parent.

## Time, correction and ordering

Pinned account timezone + immutable **server acceptance time** determines day and Monday-based week. Reported interval timestamps are evidence only; they never select budgets or move a reward to an earlier day. Sessions spanning midnight are attributed to the acceptance day, with no retrospective splitting. Delayed worker execution does not change periods. Corrections stay attached to original periods and original award amounts.

Simultaneous events are resolved by committed account sequence. Task/focus/tip order can change which entitlement uses the last available budget. A failed or reversed grant never replenishes gross issuance. Restoring a zero grant later, even in a new week, restores zero. Support has no streak requirement; two minutes remain eligible on all seven days.

The unchanged accounting invariants are:

```
wallet - outstandingDebt = legacyOpening + activeOriginalCoins - spent
effectiveXP = legacyOpeningXP + activeOriginalXP
wallet >= 0
wallet + spent <= legacyOpening + sum(all distinct original grants)
inactiveCycle.debt + inactiveCycle.recovered = originalGrant.coins
ordinaryDayGross <= 24 coins; totalWeekGross <= 80 coins
```

Future grants settle at most half their coin amount against outstanding cycles, FIFO. Restoring an entitlement refunds only its recovered amount and cancels the unpaid remainder; the donor grant and allocation evidence stay intact. Notional spending exists only in administrator-controlled test SQL, without any application spending endpoint.

## Audit and operations

Stage 8B.2 immutable audit headers/deltas and digest-checked checkpoints are reused. Each header holds one bounded chapter world snapshot and only changed normalized projection rows, not an ever-growing complete entitlement projection. Input includes the canonical event and immutable comparison evidence; scoring receipts preserve source/evidence digests and handler version. Immutable sources, receipts and headers provide the evidence needed to rebuild mapping cursors as well as economics.

Replay transfers at most 16 headers per page, validates contiguous revision/hash chains and owner, and checks a separately trusted final owner/hash/revision manifest. Checkpoint plus suffix and full replay must reconstruct identical state and normalized rows. The private checkpoint function's 1,000-row ceiling is retained; exceeding it fails safely and keeps the full ledger. There is no destructive retention.

Diagnostics expose pending/delivered counts, lag, attempts, paused state, last failure code/sequence, cursor and drift flag. They exclude source titles, notes, payloads, auth tokens and SQL exception text. The worker checks conservation, latest audited state, cursor and unexpected unaudited economic deltas before scoring. Drift freezes scoring. A test-only operator repair demonstrates restoring a corrupted world field from verified audit evidence; this is not a general production repair endpoint.
