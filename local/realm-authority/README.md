# Stage 8B.1 — isolated local authority

**Not a hosted Supabase migration or application feature.** Nothing in `src/`, the production persistence adapters, or `supabase/migrations/` imports this directory. Do not deploy these drafts. The existing fictional simulator and public Realm continue unchanged.

This directory implements the approved local phase of the approved Stage 8B specification, with the user's Stage 8B.1 policy decisions taking precedence. See the [review report](../../docs/design/realm-stage8b1/REVIEW.md) and [machine-readable results](../../docs/design/realm-stage8b1/results.json).

## Reproduce

Requirements: PostgreSQL 18 binaries, `psql`, Node 24 with `registerHooks` / TypeScript transformation, installed application dependencies, and a non-root OS user. No new npm dependency is required.

```bash
REALM8_PG_BIN=/usr/lib/postgresql/18/bin \
REALM8_NODE=/path/to/node \
bash local/realm-authority/run-local.sh
```

The runner creates a fresh `mktemp` directory with mode 0700, initializes a disposable cluster, disables TCP listening, creates only `realm8_local`, installs the four local drafts in order, runs the tests, stops the server and removes that invocation's cluster on exit, including failures. It does not accept a database URL, Supabase project, remote host or credentials. The test harness only accepts the designated `/tmp/carpe-realm8b1...` Unix socket paths and fixed database name. Local `trust` authentication is restricted by the private OS directory; it is a test facility, not a production authentication configuration.

`verify.mjs` alone is a developer/debug entry point for an already prepared disposable cluster. Prefer the runner, which also guarantees cleanup. The runner replaces only the Stage 8B.1 results artifact, never old design reports or production records.

## Files and boundaries

| File | Responsibility |
| --- | --- |
| `001-core.sql` | Versioned policy; economic state, facts, periods, receipts, transactions, immutable records, RLS, deferred conservation checks |
| `002-accounting.sql` | Semantic grants; reversal/restoration; FIFO settlement; task/focus/tip/support policy; synthetic canonical queue and ordered processing |
| `003-world.sql` | Independently encoded first-chapter catalog; strict world validation; seven SQL game reducers; revisioned command API |
| `004-boundary.sql` | Trusted fixture admission, owner activation/read/recovery, one-time legacy opening and explicit function grants |
| `loader.mjs` | Test-only import bridge to the existing TypeScript model and V1 validator |
| `oracle.mjs` | Independent serial arithmetic reference; never runtime reward authority |
| `verify.mjs` | SQL accounting/security/concurrency tests and TypeScript parity comparison |
| `run-local.sh` | Disposable local cluster lifecycle |

The engine owns every price, reward rate and catalog outcome. Owner commands accept only a request UUID, expected revision, allowlisted action and exact arguments. No owner command accepts coins, XP, an owner ID or replacement state.

Source events are supplied only by the privileged fixture gateway. This simulates a future trusted capture layer; it is deliberately inaccessible to owner clients. It does not attest real productivity and does not connect to Tasks, Tips or Focus History. The accepted timestamp is supplied by this **trusted test gateway**, not a browser. Production capture must supply its own server clock and ownership-checked source facts in Stage 8B.2.

## Active policy

- First three distinct task completions of an acceptance day: 8/4/2 coins and 4/2/1 XP; later distinct tasks freeze a zero entitlement.
- Confirmed aggregate focus: increments of 4 coins/2 XP at 120, 600 and 1,500 seconds per acceptance day. **All seven days are eligible.** No three-day restriction.
- Practiced catalog tip: 2 coins/1 XP; one eligible occurrence/day, three/week, same catalog tip once/week. Undo does not release the slot.
- New-work support: 12 coins/6 XP once/week; valid new task or aggregate focus of at least 120 seconds. Outside the ordinary daily cap, inside the weekly cap.
- Ordinary day: 24 coins/12 XP. All issuance in a week: 80 coins/40 XP. Grants are allocated as paired two-coin/one-XP units. Corrections never replenish capacity.
- No login, streak, decay, absence or historical grants. Alternative B remains a future versioned policy decision; it is not active or selectable here.

Acceptance day/week use the account's fixed IANA timezone, with Monday as week start. Timezone changes, bridge periods and production scheduling are later phases. Canonical events serialize on an account ingress row; processing serializes separately on the economic row. Within an event, ordinary grants precede weekly support; focus thresholds are processed in ascending order. New task rank follows committed event sequence, never browser timestamps.

## Economic contract

For opening coins `L`, wallet `W`, cumulative spending `S`, original entitlement coins `C[i]`, and inactive reversal debt/recovered coins `D[i]`/`R[i]`:

```text
W >= 0
inactive: D[i] + R[i] = C[i]
active: no open reversal cycle
W - sum(D) = L + sum(active C) - S
W + S <= L + sum(all distinct original C)
XP = opening XP + sum(active original XP)
period gross units = sum(original awarded units allocated to that period)
```

Every original award, including a clipped or zero award, is frozen. A new grant settles at most half its coins, oldest open reversal first, and credits the rest. Reversal withdraws at most the available wallet; unpaid value becomes debt. Restoration refunds only that cycle's recovered coins, cancels its remaining debt and restores its original XP. Donor reversal never erases an earlier repayment allocation. There is no negative wallet or asset confiscation.

The database enforces safe integer bounds and deferred cross-table invariants at transaction commit. Public commands and event processing hold the owner row lock throughout changes, audit insertion and receipt/cursor advancement. Exact retries return the original applied revision plus current state before the stale-revision check. Changed payload under an existing request UUID is rejected. New UUIDs cannot bypass semantic entitlement or account activation uniqueness.

## Legacy contract

The local loader runs the **existing `parseRealm()` validator** before trusted fixture admission. SQL then checks the complete world shape, bounded integers, 900-coin/200-XP opening bounds and the conservative 10,000-material total. The privileged fixture function is not an untrusted upload API: it assumes the server-side V1 validation step. A future activation service must retain that step or provide an equivalently complete server validator.

Activation accepts only the installed source's revision and SHA-256 digest. It preserves every admitted material, building, research item, forest stage, destination, contract, journal/sequence, balance and XP. The original full envelope, including claims/history and fictional adjustments, remains immutable. The opening value is labeled legacy; fictional adjustment is closed once without a credit. No real entitlements are synthesized from its history.

An account can activate once, even with different request UUIDs. There is no reset, merge, arbitrary import or balance replacement API. Migration previews do not expire in this local phase because their fixture sources are immutable; mutable production snapshots will require expiry and current-source locking.

## Security model and deliberate limits

All 14 engine tables enable and force RLS. Only the NOLOGIN engine role has an internal all-row policy; client and fixture roles have no direct table rights or private-schema access. Functions use empty `search_path`; PUBLIC execution is revoked, including defaults. The client cannot assume the engine/fixture role or execute private helpers. Owner RPCs derive ownership from the mapped PostgreSQL `session_user`, never a caller parameter or custom GUC.

This local identity adapter tests database ownership and permissions without Supabase or JWTs. It must be replaced with verified Supabase identity at a separately reviewed integration boundary. No hosted RLS, JWT, PostgREST, OAuth or old-client compatibility claim follows from these local tests.

The audit currently stores a complete after-state and entitlement/cycle projection for each revision. This intentionally favors transparent local reconstruction over production storage efficiency. Before a pilot, replace growing audit projections with bounded immutable deltas/checkpoints, preserve exact replay evidence, and paginate recovery/history. No hosted migration should be copied from this folder unchanged.
