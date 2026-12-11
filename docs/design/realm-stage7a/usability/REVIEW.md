# Stage 7A usability follow-up — 2026-11-15

Ready for review on `codex/realm-local-persistence`. No commit, push, merge or deploy.

The successful-save panel is now a 44px row at desktop, 390px and 320px widths. A keyboard-accessible native “Save options” / “Opcije čuvanja” disclosure holds the browser-local explanation and recovery export. Opening it does not write to storage. Failures, conflicts and recovery-required states retain their prominent paper panel and accessible live status.

Recovery-required states no longer offer “Load saved village.” Unsupported-version wording explains that this preview cannot read the snapshot, that saving gameplay is blocked, and that the user should export a backup and use a compatible preview version in the same browser profile and origin. Corrupt-data wording directs the user to export for manual recovery. Both preserve the raw data and offer export without an ineffective retry. Recoverable save failures retain retry and load; conflicts retain load. No persistence, locking, revision, gameplay or reward code changed in this follow-up.

Validation:

- Focused persistence/UI tests: 56 passed.
- TypeScript: passed.
- Full suite: 64 files, 641 tests passed.
- Production build: passed, with the existing ~711 kB main-chunk warning.
- Realm production-exclusion checks and `git diff --check`: passed.
- Chrome: English/Serbian Latin × light/dark × 1440/390/320px; 12 combinations passed for saved, unsupported and corrupt states. Each verified keyboard disclosure/export, 44px collapsed height, original-data preservation, disabled gameplay and no recovery-page overflow. No browser page errors.

Screenshots:

- [Compact saved status, desktop](saved-en-light-1440.png)
- [Compact saved status, Serbian dark 320px](saved-sr-Latn-dark-320.png)
- [Unsupported snapshot, English 320px](unsupported-en-light-320.png)
- [Unsupported snapshot, Serbian dark 390px](unsupported-sr-Latn-dark-390.png)
- [Corrupt snapshot, English desktop](invalid-en-light-1440.png)

Evidence: [focused tests](focused-tests.txt), [full tests](full-tests.txt), [production build](production-build.txt), [browser results](browser-results.json), [browser verification script](verify-browser.mjs). The browser script uses disposable data; run with the server on port 4175 and set PLAYWRIGHT_MODULE / CHROME_EXECUTABLE if needed.

Original browser-local limitations remain: no automatic import, Web Locks required for writes, and exports needed for recovery outside the current browser/profile/origin. No new production routes or Supabase changes.
