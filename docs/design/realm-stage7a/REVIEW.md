# Stage 7A — browser-local village persistence

Updated 2026-11-15: see the [final usability review](usability/REVIEW.md) for the compact save status, clarified recovery controls, current screenshots and validation results. The evidence below records the original implementation checkpoint.

Implemented for review on `codex/realm-local-persistence`, based on `c2af5821f75058cba88fbfb38ac651df22006f35` (PR #40). HTTPS fetch confirmed this was the current main. No commit, push, merge or deployment. Existing untracked Stage 4 design work was left untouched.

## Architecture

`src/dev/realm/persistence.ts` defines the versioned envelope, validates snapshots, and performs locked compare-and-write saves. The stable key and exclusive Web Lock name are `carpe-acta.dev.realm.v1`. Each snapshot contains `{ version: 1, revision, mutationId, state }`.

`realmStore.ts` coordinates initialization, action candidates, confirmed snapshots, conflicts, retries and recovery exports. `useRealmStore.ts` connects it to React with `useSyncExternalStore` and storage/focus/pageshow/visibility listeners. `SaveStatus.tsx` presents the small local-save panel and recovery controls in both languages.

The existing pure domain transitions remain unchanged. A complete action produces a candidate state. Under the Web Lock, persistence re-reads and validates storage, compares the entire baseline (including revision and mutation identity), validates the candidate, and writes the whole envelope with one `setItem`. The UI adopts it and announces Saved only after that write succeeds. Failed writes retain the last confirmed display and an exportable/retryable candidate; they cannot leave a resource deduction partially applied.

Revision starts at zero for a fresh saved village and advances for every state-changing action, including actions that do not advance `Realm.sequence`. Confirmed reset also advances revision and gets a new mutation ID; it never deletes the key or returns the persistence revision to zero. No-op transitions and exact reward replays do not write. A new event recording a duplicate claim does write its history row, without granting a second reward. Simulator event IDs now use UUIDs independently of the journal sequence.

Validation rejects unsupported versions, missing/extra fields, invalid types, unsafe or fractional quantities, invalid catalog IDs, repeated activity/event identities, invalid journal ordering and inconsistent reward accounting. A linear replay of reward history checks entitlements, signed awards/reversals, outcomes, lifetime counters and XP. Original IDs and values are preserved; nothing is rounded, clamped, deduplicated or truncated during loading. The full reward history survives; the journal retains the existing domain limit of eight entries.

## Exact stored fields

| Field | Contents |
| --- | --- |
| `version` | Envelope schema version, currently 1 |
| `revision` | Monotonic safe-integer persistence revision |
| `mutationId` | Unique identity of the last saved snapshot |
| `state.village.stock` | `coins`, `wood`, `stone`, `food`, `iron` |
| `state.village.levels` | `hall`, `sawmill`, `quarry`, `farm`, `mine`, `workshop`, `marketplace`, `academy`, `guild`, `tavern` |
| `state.village.explored` | Completed forest-stage count |
| `state.village.research` | Completed research IDs |
| `state.village.destinations` | Completed regional destination IDs |
| `state.village.contracts` | Completed Tavern contract IDs |
| `state.rewards.claims` | Activity ID → `{ active, coins, xp }`, including inactive entitlements |
| `state.rewards.history` | Every record, in order: `{ id, activityId, action, outcome, coins, xp }` |
| `state.rewards.grossCoins` | Lifetime coin issuance counter, cap unchanged at 900 |
| `state.rewards.grossXP` | Lifetime XP issuance counter, cap unchanged at 200 |
| `state.rewards.adjustment` | Outstanding spent-reward adjustment |
| `state.xp` | Current hero XP |
| `state.sequence` | Existing domain/journal sequence |
| `state.journal` | Ordered `{ id, kind, building }` or `{ id, kind, stage }` entries |

Construction already completes immediately in the domain. Levels and journal entries represent all existing construction progress; no timer or construction queue was added. Sprite tiers derive from restored levels through the existing artwork selector. Selected building, route, form choices, dialogs, theme, feedback and save status are not included in the Realm envelope.

## Demonstration and browser evidence

A disposable Chrome profile completed a fictional task, constructed the Quarry, and bought wood. After reload, navigation away/back, and closing/restarting Chrome with that profile, the entire stored snapshot was identical:

- Resources: **72 coins, 27 wood, 12 stone, 8 food, 0 iron**.
- Quarry level **1**, hero XP **20**.
- Original reward-event UUID and active claim retained; issuance remained **80/900 coins and 20/200 XP**.
- Construction journal entry and domain sequence **2** retained; persistence revision **3** includes the supply purchase.

[Saved state, balances and reward history after reload](saved-after-reload.png).

A separate disposable fixture restored all ten buildings across early, middle and developed artwork tiers. Browser assertions checked each rendered SVG image source. Unit tests cover every allowed level for each building.

[Browser results with restored state and sprite sources](browser-results.json) · [Reproducible browser checks](verify-browser.mjs).

## Cross-tab and failure results

| Scenario | Result |
| --- | --- |
| Simultaneous fresh initialization | One initial snapshot; no duplicate initialization write |
| Two actions queued behind a real held Web Lock | Exactly one action committed; revision advanced once; other tab reported newer state; 152 coins rather than a silent merged balance |
| Stale tab without receiving a storage event | Locked baseline comparison rejected its save |
| Older storage-event payload delivered after newer state | Handler read current storage; no regression or overwrite |
| Failed save followed by another tab's save | Retry rejected the stale candidate; both original candidate and current persisted data remained exportable |
| Same revision but replaced snapshot identity/content | Stale write rejected |
| Reset while another tab was open | Reset persisted at a higher revision; other tab paused and loaded the reset snapshot explicitly |
| Failed reset | Previous village remained on screen and in storage; retry completed reset safely |
| Key removed externally | Existing tabs refused to recreate old progress |
| Quota failure | Save failed visibly; previous snapshot stayed intact; exported candidate and retry succeeded |
| No Web Locks | No writes; existing valid village could be viewed/exported; recovery message displayed |
| Invalid JSON / unsupported version | Original raw string remained unchanged and exportable; gameplay/reset stayed paused |

Screenshots: [Saving](saving.png), [stale-tab conflict](cross-tab-conflict.png), [save failed with recovery actions](save-failed.png), [unsupported-version recovery at 390px](recovery-390.png), [missing-lock recovery](locking-unavailable.png), [reset confirmation](reset-confirmation.png).

The export includes exact raw storage, last-observed raw data, last confirmed envelope, displayed state, and any pending candidate with its baseline. [Disposable failed-save export](disposable-recovery-export.json). If downloads are unavailable, an accessible read-only text area provides a copyable recovery file. Loading saved state explicitly discards the pending candidate; the interface explains this before that action. Unsupported/damaged snapshots cannot be reset through the UI or overwritten by initialization.

## Validation

- Complete Vitest suite: **64 files, 635 tests passed**. [Test output](test-results.txt).
- New persistence tests: **44** domain/storage/controller tests and **6** localized UI integration tests.
- Existing 40 building-detail presentation tests retain all assertions and intentionally impossible visual fixtures through an isolated store mock. New persistence tests use validated stored fixtures. The original simulator integration now awaits actual saves and verifies exactly six Realm-key writes and no network requests, preserving its prior behavior checks.
- TypeScript: `tsc -b` passed.
- Production build: `vite build` passed after TypeScript. [Build output](build-results.txt). Existing warning remains for the ~711 kB main JavaScript chunk.
- `scripts/check-realm-build.mjs`: passed for Realm code, translations, persistence markers, fictional fixtures, all building tiers, supporting art and exploration assets.
- `scripts/check-task-build.mjs`: passed; production tasks remain included and development fixtures excluded.
- `git diff --check`: passed.
- Real Chrome: **9 scenario groups**, no page errors. EN/Serbian Latin × light/dark × 1440/390/320px: all **12** combinations had `documentElement.scrollWidth === innerWidth`.
- 320px: keyboard horizontal village panning, Enter activation, focus transfer to building details, and focus return to the originating plot passed.
- Accessible named live status, recovery buttons, fallback textbox, and reset dialog description tested in both languages. Real browser verified cancel/confirm behavior.

Mobile examples: [English light 320px](saved-en-light-320.png), [English dark 320px](saved-en-dark-320.png), [Serbian light 320px](saved-sr-Latn-light-320.png), [Serbian dark 320px](saved-sr-Latn-dark-320.png). [Serbian dark desktop](saved-sr-Latn-dark-1440.png).

To repeat the browser checks, run the development server on `127.0.0.1:4175`, then run `verify-browser.mjs` with a Playwright installation. Set `PLAYWRIGHT_MODULE` to its module path and `CHROME_EXECUTABLE` to an installed Chrome executable when necessary. The script always creates a disposable profile under `/tmp`; it does not use your normal browser profile. Results/screenshots in this directory are overwritten by the check.

## Limits and review boundary

- Persistence belongs to the browser profile and exact origin (including the development port). Clearing browser data, changing profile/origin, private-session expiry, or storage eviction can remove it. Export is the recovery backup; there is intentionally no automatic import.
- Failed candidates remain in memory until retry or export. Reloading/closing the page before either loses the unconfirmed action, while retaining the last successfully saved village.
- Web Locks are required for changes. Without them, the preview fails closed. Coordination protects participating Realm tabs; unrelated scripts, developer tools or extensions that bypass the lock are outside that guarantee.
- Corrupt/unsupported data requires manual recovery or a compatible build. It is never automatically repaired, deleted or replaced. Validation is not cryptographic protection against deliberate local editing.
- All reward history is retained. Eventually reaching browser quota stops saves visibly rather than discarding history.
- Only an explicit confirmed simulation reset starts a fresh reward budget; reload, navigation, restart, undo and restoration preserve lifetime issuance.
- Browser QA used Chrome; cross-browser storage behavior beyond the tested missing-lock fallback is not claimed.
- Realm remains behind the existing development-only route/import. No Supabase code, migration, production task/focus schema, account synchronization or real rewards were introduced. No hosting configuration changed. No hosted deployment was performed.
