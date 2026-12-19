# V12.4 independent acceptance
Baseline 6bc92d7; review existing 407a9d8, 01f83b4, f5946d4 in order on the integrated tree.
1. Exercise public voice bounds, triage retries, search, ordered sync and persistence, batch and blob limits. Reject stale sessions and lost writes.
2. Check primary/WAL recovery, lifecycle and background IO, vault isolation. Restore failing native harnesses without weakening assertions.
3. After both gates pass, check channel routing and negative tests, cache references, removed code and R8.
Require analyze, affected Flutter and native tests per stage, debug JVM/assembly, full Flutter and signed arm64 QA release with manifest, certificate and DEX checks. Preserve existing data, legacy exclusions, product reservations and worktrees. Record hardware limitations separately.

## Verified scope
B1 (3f936f4): 200 focused Flutter tests, 85 JVM tests, debug assembly and four voice/sync native scripts passed. Projection retry was exercised with a throwing listener and two consecutive failures.
B2: 410 focused Flutter tests including B1 coverage, 86 JVM tests, debug assembly and release reference manifest passed. All 15 native harnesses passed across the two stages under PowerShell 7. Analyze reported no issues for both stages. The expanded suite caught a private-original recovery regression, corrected while retaining the separate motion restriction.
No independent B3 acceptance, full Flutter run, QA release, DEX or on-device upgrade in this pass. Device-only behavior and ownership of late native recording results need further checks.
