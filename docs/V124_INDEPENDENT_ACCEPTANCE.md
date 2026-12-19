# V12.4 independent acceptance
Baseline 6bc92d7; review existing 407a9d8, 01f83b4, f5946d4 in order on the integrated tree.
1. Exercise public voice bounds, triage retries, search, ordered sync and persistence, batch and blob limits. Reject stale sessions and lost writes.
2. Check primary/WAL recovery, lifecycle and background IO, vault isolation. Restore failing native harnesses without weakening assertions.
3. After both gates pass, check channel routing and negative tests, cache references, removed code and R8.
Require analyze, affected Flutter and native tests per stage, debug JVM/assembly, full Flutter and signed arm64 QA release with manifest, certificate and DEX checks. Preserve existing data, legacy exclusions, product reservations and worktrees. Record hardware limitations separately.
