# Local source API v1

All functions live only in the disposable rehearsal database. `realm_source_api.write_v1(owner, request_uuid, kind, action, payload)` derives the authenticated owner, rejects a mismatched pinned owner, acquires the account source gate, then checks an immutable fingerprint of the complete canonical request. Reusing a request UUID with changed action, payload or expected revision is an error. An exact retry returns the original acknowledgment without repeating changes. Reading latest source state is a separate call.

| Kind / action | Exact payload keys | Behavior |
| --- | --- | --- |
| `task / save` | `expected`, `tasks`, `imports` | Existing task DTO array and collection CAS; `imports` is an array of imported task UUIDs. UUID order determines completion order in a single bulk save. |
| `focus / start` | `id`, `task` | Registers an immutable server start for a new session and currently owned task. Does not create a completion or change the task. |
| `focus / confirm` | `entry` | Existing complete focus-history DTO. Server start/end and confirmed duration determine admission; client timestamps remain descriptive history only. |
| `focus / import` | `entry` | Same source DTO, explicitly ineligible. |
| `focus / correct` | `id`, `version`, `seconds` | CAS against source identity version; 0 corrects away the session, positive value up to original duration restores/reduces it. Original interval never changes. |
| `focus / archive` | `id`, `version` | Removes visible history while preserving the current economic fact. The retained identity supports later correction without resurrecting private history. |
| `tip / practice` | `entries` | ≤200 `{id,tip,completedAt}` occurrences, sorted by occurrence identity. Known catalog is required for eligibility, not for saving history. |
| `tip / import` | `entries` | Same DTO, historical only. Cannot restore a deleted occurrence. |
| `tip / undo` | `id`, `version` | Owner/version check, DELETE with feedback cascade, durable correction. |
| `tip / restore` | `id`, `version` | Reinstates the original catalog/occurrence identity, never a fresh entitlement. |

There is no reward amount, balance, eligibility, acceptance timestamp, origin header, replacement world, reset or activation field. Extra top-level operation keys are rejected. Existing source DTOs retain their normal descriptive fields, which do not establish eligibility. Source receipts contain bounded acknowledgments, not full collections.

`read_v1(owner)` returns the latest collection plus account sequence. `identity_v1(owner,kind,key)` returns one owner-scoped identity/version for correction UI. These functions do not expose another account's events or ledger. They are prototype contracts, not new generated application types.

## Canonical event contract

Each immutable record includes `(owner,seq)`, schema version 1, source kind/key/version, semantic transition, provenance, server acceptance timestamp and bounded fact evidence. It excludes task titles/notes and tip feedback. The paired immutable outbox row shares `(owner,seq)` and a foreign key. Neither record is marked “delivered” by the producer.

Provenance is `api_v1`, `import` or `legacy_unverified`. Only a private transaction-bound context row written by the gateway establishes it; claims metadata, request headers, timestamps and custom GUCs are ignored. `eligible` means **eligible candidate source**, not issued currency. Activity identity, daily/weekly budgets, focus thresholds, tip slots and corrections must be applied by the later ordered processor.

`created`, `changed`, `completed`, `corrected`, `restored` and `archived` describe source facts. Consumers must use the source kind, frozen original identity and new active/value state, not infer a coin grant from a transition label. A correction and its restoration preserve the first entitlement's date, allocation and reversal cycle in the economic layer. A source event can legitimately yield no grant.

## Error and retry behavior

- `42501`: anonymous, foreign owner, private helper or table denial.
- `PT409`: stale collection/source/legacy preview; refresh and review before a new request UUID.
- `22023`: changed retry payload, altered semantic identity, unsupported operation or invalid operation shape.
- Source validation errors retain existing SQL constraints; the entire operation, receipt, sequence and outbox append roll back.
- Transport response loss: retry the exact original request, including expected revision. A new UUID does not create a new semantic task/session/occurrence identity.
- Downstream worker error: source save remains committed. Delivery/cursor update is atomic and retries retain the same sequence. This phase's worker only records delivery; it cannot grant rewards.
- `PT425 rewards_pending`: new economic commands in the isolated fixture stream wait for committed canonical economic events. Already-applied exact command retries remain readable. The new source stream is not connected to that engine yet.

The source account gate uses advisory namespace 812 before collection, receipt or source-row locks. The worker locks only its consumer cursor. Future migration guards take legacy namespace 714 before 812; capture never takes 714. Economic commands read the economic ingress high-water mark without taking the producer gate. Arbitrary administrator SQL or custom transactions that explicitly lock rows before calling these APIs are outside the verified PostgREST-style request contract.
