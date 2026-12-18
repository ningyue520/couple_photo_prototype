# V12.3 Codex lane verification

2026-12-18 | feat/v12.3-codex | common base dd85f75 | tested implementation eb116bc

## Scope and evidence

| Work | Local evidence | Remaining acceptance |
|---|---|---|
| O-01 / O-23 / O-61 | Four gate tests, isolated 10k N-33 median 9.38 ms on clean eb116bc, zero ADB targets | Matching real device samples, battery and heat, integrated mode only after merge |
| O-25 / O-57 | Staged archive contents and destination bytes checked, restore and corruption cases, interruption and retry cases, missing snapshot content fails closed | SAF providers, actual kill at commit boundaries, isolated restore of nonempty user-like data |
| O-26 | Low space audit below 500 MB, snapshot temporary payload preflight, LAN prefix retained on insufficient capacity, existing export estimates | Physical disk exhaustion mid-operation, additional operation-specific deficit messaging |
| O-60 | Synthetic schema 3 photo edits and reloads using shapes from four historical revisions | In-place APK upgrades, pairing, voice and vault verification |
| O-24 / O-44 | Simulated legacy resume, control authentication and tampering, active-scroll chunk and single frame pacing | Real 12.1/12.2 bidirectional links, 1k transfer performance, whole-buffer hashing remains synchronous |
| F-02 | JPEG and static PNG metadata filtering, explicit original option, revalidation after choice and after copying, individual and batch paths | Inspect received files on devices. Unsupported profiles, HEIC, animated and EXIF PNG fail closed. No recall after the chooser launches. |

## Focused checks only

- 81 Flutter tests in 13 files in one focused run. Separate entry-point regressions passed for viewer, album and both search widths. Storage warning and post-cleanup refresh passed. Final copy and hit-target changes reran the share and pacing tests successfully.
- All 19 changed Dart files analyzed with fatal infos. Two rendered previews inspected with Chinese fonts at 390x780 and 320x568 with 2x text. These are Flutter test renders, not device screenshots.
- Android Debug Kotlin compilation passed. StageOneStreamTest, StageTwoStagingTest and V123CapacityTest passed 15 tests. Native archive matrix passed 35 assertions. The standalone JPEG/PNG JVM checks passed.
- No full release, merged branch run, signing change, installation or remote push. Build outputs are local and ignored.

## Integration sequence

1. Review the Antigravity handoff and clean status. Inspect overlap in album_page.dart, viewer_more_menu_builder.dart, memory_search_sheet.dart and the search batch dock. Preserve both the selection checks and request-scoped publication callback. Keep untrusted inputs out of private caches unless authorized.
2. Merge only after both lanes are ready. Repeat focused tests and check that no permission, signing, dependency or transport changes slipped in. Prepare matching Flutter version settings and the arm64 QA artifact. Use docs/V12_3_GATES.md for the integrated runner.
3. Check device-only items before approving release. Preserve old QA installation data and use disposable sample libraries for failure injection. Record pending items explicitly.
