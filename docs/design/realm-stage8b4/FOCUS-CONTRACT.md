# Candidate focus admission and offline recovery contract

`bounded-report-1` is the preferred private-pilot candidate. It verifies an admissible report, not subjective human attention. The ordinary timer remains usable offline; starting or continuing it never requires a server request. No three-days-per-week restriction is active.

## Submission and eligibility

1. Start a locally owned immutable session UUID. Keep the original account scope, task UUID, start/end instants, explicit-confirmation decision and duration. Do not silently move a guest session into a signed-in account. Existing guest/import history remains unverified.
2. After explicit confirmation, persist an owner-scoped pending item with one transport UUID and its exact payload. Never store an access token in that item. An eventual integrated queue must survive reloads and storage failures; the local prototype tests the protocol, not a deployed browser queue.
3. Submit the same item through `realm_source_write_v2` after connectivity returns. JWT identity determines ownership; the `user_id` inside the existing focus DTO must match. Source saving, semantic capture, outbox and receipt commit atomically. Capture failure fails the source write visibly.
4. Admission requires explicit pilot enrollment, the versioned live API, an owned task, finite report times, a positive duration no greater than 43,200 seconds, elapsed interval at least that duration and at most 12 hours, end no later than server acceptance, and end within the preceding seven days and no earlier than the server-recorded pilot enrollment cutover. Reports from before enrollment save as history without earning rewards. Once enrolled, the timer can start and continue offline. A missing start, implausible interval, old report, missing owned task or overlap is reward-ineligible; valid history still saves under existing history constraints.
5. Half-open intervals allow adjacent sessions. An overlap with an already admitted original interval rejects the new session's **entire reward contribution**, rather than prorating time. Original interval reservations survive correction/archive/deletion, preventing undo-and-reclaim. Immutable occurrence IDs and retained receipts prevent a new request UUID from claiming the same session again.
6. The server acceptance instant assigns the reward day/week in the server-owned fixed account timezone. Client start/end/created timestamps do not select a reward period. Processing delay does not move the grant into a later day. A session crossing midnight is assigned to its acceptance day as one contribution; it is not split. Seven-day lookback is seven elapsed 24-hour periods. DST/local Monday allocation remains covered by the unchanged economic/shadow regressions.
7. Aggregate accepted focus time uses 2/10/25-minute thresholds on all seven days, with the approved ordinary daily/weekly budgets and weekly support rules. Confirmation does not complete a task. Task, focus and tip identities remain distinct.

The draft computes bounded admission in source capture and rechecks the immutable original report in shadow scoring. The immutable evidence sidecar retained from Stage 8B.3 is captured in the same source transaction and included in scoring receipts/audit evidence. No browser-provided provenance header can create eligibility. `focus-parent:<UUID>` remains a reserved internal reference, separate from genuine task UUIDs.

## Failure and status semantics

| Condition | Source status | Reward status / recovery |
|---|---|---|
| Offline confirmed session | Saved on this device, awaiting submission | Not submitted; no reward promise |
| Network fails before a response | Retry required; outcome may be uncertain | Unknown; retain exact request and payload |
| Same request retried after response loss | Original source receipt returned | No second event or grant |
| Same request with changed payload | Rejected | Retain original item; explicit correction uses a new operation and source version |
| Server acknowledges source | Source saved | Shadow pending; never “coins saved” |
| Reward-ineligible report | History saved | No reward contribution; a future status API/UI must explain the reason |
| Worker unavailable/poisoned | Source remains saved | Pending/paused; no source rollback |
| JWT expires | Keep owner-scoped item | Reauthenticate the same owner and retry |
| Account changes during a request | Response belongs to captured original owner | Do not render it in the new account or resubmit it with the new owner's token |

`offline-submission.mjs` preserves payload fingerprints and owner scope across response loss. The future UI must keep “history saved” distinct from “reward pending/ineligible”; the current draft acknowledgement intentionally promises only `sourceSaved` plus `shadow-pending`. It has no public reward-status projection endpoint yet. No production UI behavior changed.

## Corrections and compatibility

`focus/archive` removes visible history without reversing an admitted contribution. `focus/correct` explicitly reduces/zeros a session or restores it up to the original maximum, using the source version. Repeated archive/import cannot recreate a claim. Existing direct/old-client DELETE cannot express archive intent; the conservative capture behavior treats it as a correction. That distinction needs clear pilot UI/copy before any rewards become spendable.

Historical missing-start records and orphaned retained receipts remain valid historical data. They do not acquire retrospective rewards. A corrected record does not gain a new acceptance period or reopen consumed issuance budgets. Paired XP, clipped/zero original awards, 50% future-grant settlement and exact restoration remain the approved Stage 8B.1 rules.

Remaining product choices: account timezone onboarding/change policy, how to explain whole-session overlap rejection, source/pending/ineligible copy, durable offline queue retention, and consent/enrollment. The server cannot distinguish an honest self-report from fabricated but plausible times. Private, noncompetitive use and issuance limits mitigate impact; they do not prove attention.
