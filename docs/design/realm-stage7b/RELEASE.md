# Realm Stage 7B — authenticated persistence

Signed-in users have one account-owned village across devices. Guests retain the existing browser-local village at `/realm`. An empty account offers explicit guest transfer or a fresh village; existing villages are never automatically merged or overwritten.

## Architecture and recovery

The account adapter sends the complete validated version-1 Realm snapshot through `read_realm` and `write_realm`. The server owns revisions and performs atomic compare-and-swap saves. Durable operation receipts make uncertain retries idempotent, including after later saves and resets. RLS, restricted table/function permissions and explicit authenticated ownership assertions protect accounts.

The UI uses the existing authentication lifecycle. Guest/account components are separated and keyed by account identity, clearing old account state on sign-out or switching. Account gameplay shows confirmed state and pauses during loading, saving, failure, conflict or recovery. A tab-scoped sessionStorage journal retains the exact pending operation through reload; users can export recovery before closing the tab. Loading remote progress over a pending candidate requires explicit confirmation.

Model validation, reward claims/history, lifetime caps, adjustments, buildings, resources, research, expeditions, contracts and XP are preserved without projection. The fictional simulator, economy, artwork and guest Web Lock persistence are unchanged. Real tasks, tips, focus history and accomplishments remain disconnected.

## Database deployment status

`202612120001_realm_account.sql` was already applied and verified in hosted Supabase before this application release. **Do not reapply it.** The repository copy records that reviewed migration; no additional migration is required.

SHA-256: `0734f9cf88f4104ada197e1ab182a988d730f8fc0dcc02a0da9c55da4c28694c`.

Hosted verification confirmed only two added Realm tables, two functions and one owner-read policy, with all existing objects unchanged. Anonymous and cross-account access, direct writes and receipt reads were denied. Eight concurrent creates and eight concurrent updates each produced one success and seven conflicts. Identical retries applied once; altered requests using the same operation ID were rejected. Snapshot/receipt fingerprints and revisions matched.

Three disposable QA accounts were removed after hosted verification. All existing application/authentication row counts and full-row fingerprints remained unchanged, including disabled QA accounts and bans. Raw database reports, temporary harnesses, credentials and disposable recovery fixtures are intentionally excluded from the release commit.

## Validation before release

- Complete suite: 66 files / 676 tests passed.
- Focused persistence/account coverage: 4 files / 91 tests passed during hosted verification; included again in the complete suite.
- TypeScript, production build, Realm and My Tasks build guards passed. Existing main-bundle size advisory is non-blocking.
- Account/guest separation, explicit and failed transfer, stale/concurrent saves, response loss and stable retries, journal corruption, recovery, reset durability, auth initialization, Strict Mode and late responses after account switching are covered.
- Production-build browsers against real hosted Auth/PostgREST passed guest reload, account transfer, separate-device loading, conflict/export, failed-save retry, sign-out/switching and reset checks.
- Full endgame state and outstanding adjustments round-tripped through hosted storage in separate authenticated clients.
- English/Serbian Latin, light/dark, 1440/390/320px: 12 combinations, no page overflow or browser page errors.

Selected reviewed screenshots: [cloud saved](hosted/cloud-saved-en-light.png), [conflict](hosted/conflict-en.png), [failed transfer](hosted/failed-transfer-en.png), [Serbian mobile](hosted/cloud-sr-Latn-dark-390.png).

Production-origin smoke testing follows deployment and is reported separately. OAuth callbacks and timed access-token expiry are not claimed by the above pre-release results.

## Rollback

The previous application release is `4e960bb4605ccbae9e48d39c84c6ea6bfdcacbbf` (PR #42). Redeploy that application commit if necessary. Preserve the additive Realm migration and account data; do not attempt a destructive database rollback. The previous application continues using browser-local guest storage.
