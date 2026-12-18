# V12.3 parallel delivery contract

Base fe4ff10 on feat/v12.0. Both linked trees start here. No push, signing changes, dependency changes, device writes or cleanup. Keep the existing Chinese design, permissions, LAN protocol, authenticated encryption and offline boundaries. Never inspect credentials. New Dart files <=1500 lines and Kotlin <=1300. Use D:/Android/Flutter/bin. Keep changes in the assigned worktree. Commit verified increments with explicit pathspecs.

| Phase | feat/v12.3-codex | feat/v12.3-antigravity |
|---|---|---|
| 1 | O-01 device inventory and baseline, O-23 gate runner, O-61 benchmark comparison | O-03 check motion coverage and fix actual gaps |
| 2 | O-25 interruption, O-26 capacity, O-57 backup verification and receipt, O-60 upgrades | No storage edits |
| 3 | Audit memory and timing after integration | O-06/07/12 grid and viewer performance, O-29/30 return and zoom, O-32 date bubble, O-34 live first frame |
| 4 | O-24 mixed versions, O-44 foreground responsiveness, transport truth | O-42/43 existing queue and reconnect UI, receipt only for confirmed delivery |
| 5 | F-02 external privacy copies, final integration and regression | F-09 existing memories to postcard editor plus optional personal prompt |

## Boundaries and acceptance

Codex owns android, scripts, services, models, backup and external share UI, release files, MEMORY.md and docs/V12_3*. Antigravity owns gallery/viewer/home pages, their widgets, sync queue and reconnect presentation, postcard editor UI and docs/AGY_V123*. Use separate new tests named v123_codex_* or v123_agy_*. Antigravity records memory candidates in docs/AGY_V123_NOTES.md for integration. Never edit shared services from the UI branch. Keep the existing share callback intact. If a required signal is unavailable, report a contract gap, never invent delivery confirmation or infer a rendered frame from a timer. No new sync fields. Exclude hidden, withdrawn, private and trashed photos, recheck before sharing. Do not auto-send or prefill private notes.

Before UI work document existing components, current states and visual reference. Verify fixed-data interactions, large text and privacy before wiring real data. Check edge zoom, stable ID return after reorder, silent preview, rapid swipes, empty years, leap day and reconnect retries. Baseline on a fixed 120 Hz device with a 10k library, three passes <=1% late frames, five 100-photo loops <=10% settled memory growth. Record unavailable hardware separately. Never substitute synthetic results for device evidence.

Codex validates interrupted operations and actual restored content, low space, corrupted archives, bidirectional 12.1/12.2 links, upgrades from 11.8/12.0/12.1/12.2 and metadata stripping on received copies. Never weaken verification. No public release before real two-device evidence.

## Integration

Review scoped diffs and focused tests on both branches first. Only after both lanes finish, merge Antigravity into Codex with a merge commit, preserving feat/v12.0. Re-run integrated analysis, release manifests, Flutter tests, JVM, native matrices, release APK verification and device checks. Record blockers, commit IDs and any missing evidence. No branch deletion or remote publication.

