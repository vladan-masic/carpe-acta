# Stage 8B.4 finalization verification

Date: 2026-12-18. Approved scope: isolated local infrastructure, tests, migration review draft and documentation only. Reviewed base: `cfc1c393035e45133707ba3c4a12ea4a7cc29b75`; branch: `codex/realm-production-readiness-local`.

The complete 8B.4 file set was reviewed, including generated SQL against its hashed source inputs. No production application, dependencies, existing Supabase migration, authority/capture/shadow implementation or gameplay rule changed. The offline protocol, focus-parent namespace, immutable checkpoints and parent-account-first deletion locking are preserved. The migration remains outside the production runner. No hosted project was contacted by these tests.

## Final checks

- Authority: 20 groups, 6,031 generated transitions and 7,642 SQL/TypeScript cases (3,401 allowed / 4,241 denied).
- Capture: 17 groups and 41 concurrent operations.
- Shadow: 12 groups, 4,078 oracle comparisons, 40 concurrent calls and 2,500-event reconstruction.
- Readiness: 17 groups, actual local PostgREST JWT validation, 12,000-transition history, 376 checkpoint pages, exact recovery and account-erasure races.
- Application: 676 tests / 66 files passed; TypeScript, production build and Realm/My Tasks guards passed. Existing bundle-size advisory only.
- Five fresh, serial focus-integration runs: all 35 tests passed. No database/build workload ran concurrently with those repeats. The complete suite also passed afterward. See [focus-repeat-results.json](focus-repeat-results.json).
- Isolation, credentials, draft digest, whitespace, staged-file scope and disposable-cluster cleanup are checked before commit. The original implementations' result files were restored only after verifying that new output differed solely in timings; fresh reports are retained here.

The prior focus integration failure remains unexplained because its original failure log was lost. Neither controlled repeats nor the complete-suite rerun reproduced it. No timeout, assertion, production source or test expectation was changed. These passing repetitions are evidence against reproducible instability in these conditions, not proof that no intermittent failure exists.

[Final command outcomes](finalization-results.json), [readiness measurements](results.json), [application log](application-validation.txt), and economic/capture/shadow regression JSON files provide the retained evidence. PR preview checks and the eventual merge reference are recorded in GitHub and the subsequent Stage 8B.5 checkpoint.

## Frozen draft and remaining boundary

SQL SHA-256: `5828e272e86b1cde7e140230fad8a5b58c554de71acbbb6f8c504790344a6240`.

This finalization does not fix oversized historical identifier compatibility: the reviewed draft safely refuses installation and retains the records. Stage 8B.5 must develop and verify a compatible representation; refusal alone is not completion of that requirement. Genuine managed Supabase Auth, hosted role/trigger permissions, backup/restore, source latency and worker throughput remain staging verification work.

No production SQL installation, scheduler, public integration, spendable rewards or existing-village activation is authorized. Disposable local databases, users and signing material were removed. Unrelated pre-existing untracked reports are excluded from the commit.
