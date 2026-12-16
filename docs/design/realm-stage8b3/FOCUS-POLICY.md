# Focus admission comparison

Neither policy proves genuine human attention. This is an accessible, private, noncompetitive application with no monetary rewards. Both policies were evaluated against the same synthetic source events, with separate shadow projections and identical reward budgets. Neither is activated in production.

| Synthetic scenario, one 120-second session | A: strict coins / XP | B: bounded reported coins / XP |
|---|---:|---:|
| Online start and confirmation | 16 / 8 | 16 / 8 |
| Offline start, later versioned confirmation | 0 / 0 | 16 / 8 |
| Confirmation delayed by less than 12 hours | 16 / 8 | 16 / 8 |
| Connectivity loss delays confirmation beyond the strict 12-hour window, but within seven days | 0 / 0 | 16 / 8 |
| Fabricated but internally consistent bounded interval, no server start | 0 / 0 | 16 / 8 |
| Future reported end | 0 / 0 | 0 / 0 |
| Reported interval older than seven days | 0 / 0 | 0 / 0 |
| Imported historical session | 0 / 0 | 0 / 0 |
| Unversioned old-client confirmation | 0 / 0 | 0 / 0 |

The first qualifying session includes 4 coins/2 XP for the two-minute threshold plus 12 coins/6 XP for once-weekly support. Seven separate two-minute days in the same week produced **40 coins/20 XP** under both policies when admitted; no three-day restriction was added. Repeating minimal sessions on the same day does not repeatedly claim the two-minute threshold or support bonus. Aggregate time can still reach the approved 10- and 25-minute thresholds.

Overlapping intervals are reserved by original admitted session identity, even after correction or deletion. In the overlap fixture, both policies admitted the first interval and one adjacent interval, rejected an overlapping second interval, and rejected a new UUID attempting to reclaim the corrected first interval. Exact confirmation retries, immutable session IDs and permanent capture tombstones protect against duplicate claims. A different UUID with a fabricated nonoverlapping interval remains a self-report abuse opportunity under B; budgets bound the amount, not truthfulness. Under A, a person can also wait out a server timer without attending.

## Admission choices

**A — strict start.** Uses the existing provisional Stage 8B.2 server-start record, owned task and server confirmation time. The duration must fit elapsed server time and be at most 12 hours. It depends on connectivity at start and eventual confirmation. A delayed confirmation extends the reserved interval to server acceptance, so legitimate later sessions can overlap that reservation. An ordinary offline timer would still need to run and save without guaranteeing a reward. Explaining start eligibility, pending starts, retries and server-confirmation gaps adds UI complexity.

**B — bounded reported confirmation.** Requires the new trusted versioned confirmation path, known owned task and a first immutable session identity. Client interval values remain untrusted evidence. Server rules require a positive bounded duration, an interval long enough for that duration but no longer than 12 hours, end no later than server acceptance, end no more than seven days before acceptance, and no overlap with a previously admitted original interval. All reward periods use the server acceptance timestamp, never the reported day. Old/imported records remain excluded. A missed start request is irrelevant; a lost confirmation response is handled by the same immutable request receipt. Offline confirmations can queue for later delivery without making locally displayed rewards spendable.

Both variants require server acceptance before any eventual authoritative award; neither makes cloud economic operations available offline. The existing ordinary timer must remain available offline independently of reward admission. Its production behavior is unchanged here.

## Recommendation for review

Prefer **B** for a future pilot: it supports offline starts, poor connectivity and accessible workflows without turning a timer into an attention-verification mechanism. Accept the bounded self-report risk explicitly, with immutable identities, overlap reservations, correction accounting and shared issuance limits. Avoid implying that A prevents false claims.

Keep A available as a documented comparison until this product decision is approved. The seven-day lookback, 12-hour interval ceiling, acceptance-day attribution and delayed-session UX also need explicit production review. No three-day weekly restriction, daily login reward, streak, decay or absence penalty is proposed or activated by this implementation.

The local evidence table and trigger are additional test infrastructure: they preserve the reported interval immutably alongside the original canonical capture. A production design should version and include this evidence in the canonical event contract, then test every supported client and import path. The current Stage 8B.2 server-start requirement has not been silently weakened.
