# 5231 independent verification and corrective scope

Baseline qa/v12.4.0-5231. Review S01–S14 and B3-01–06 using actual callers, focused failure cases and the packaged APK. Preserve identity, storage formats, permissions and signing. No production rollout or broad Batch 4 refactor.

- Sync must stop after two stagnant replays, report pending while more pages remain, and recover on a terminal page. Check empty pages with an advancing cursor.
- Voice UI disposal during a delayed start must release its own microphone lease without cancelling a later session. Exercise actual widget lifetime and delayed responses.
- Import recovery must retain journal evidence on transient read failure and recover on retry. Avoid destructive cleanup and duplicate imports.

Reproduce each supported failure before changing code. Run focused regression tests, analysis, Flutter suite, JVM and package checks as applicable. Distinguish emulator evidence from physical-device acceptance. Keep changes local.

## Results on 2026-12-20

Baseline c32bef6 and the desktop 5231 APK passed the package checks. Rechecked the following areas against AGY_V124_FINAL_RETEST.md. This was a targeted independent review, not an exhaustive review of every historical change.

| Scope | Evidence and disposition |
| --- | --- |
| S01–S04 | The old assertion reported completion on a stalled replay with more work. The replacement failed before the fix. Two rounds now stop with pending work. Empty pages that advance continue. LAN now consumes a page after processing and retries pending listeners even on an empty pull. See V124_LAN_RETRY.md. |
| S05–S06, S12–S13 | Re-ran blob, motion, sharing, search and authority regression coverage. No new confirmed defect in these tests. |
| S07–S08 | Closing a widget or changing its target before native start completed could leave recording active. Both widget scenarios failed without the guard. Cancel only the stale session. Three recording entry points check the owner. |
| S09–S10 | A failed journal read used to delete the recovery record. Preserve the operation and protect temporary files while scanning other records. JVM test injects a null read and retries with real temporary files. Android filesystem fault injection remains open. Snapshot, backup and vault scripts passed. |
| S11, S14 | Lifecycle, 100-op replay and deduplication suites passed. Camera, OCR and device performance require physical hardware. |
| B3-01–06 | Re-ran regression, channel, thumbnail, manifest and release checks. No new dependencies, permissions or database changes. 17 method channels, 284 Dart calls, no unresolved calls. DEX passed 62 class and 9 signature checks. |

### V12.4.0 fix verification build 5232 (arm64 QA)

- Flutter 3.50.1, Dart 3.14.0. Static analysis clean. Flutter 1,458 passed, including the new cases. Final serial v124 subset 87 passed. Android JVM 91 passed with zero skips. Python channel tests 8 passed. All 15 native scripts exited successfully.
- An early run while integrating LAN changes missed the second record and stalled. The subsequent full run passed. After simplifying the test fixture the LAN case passed eight standalone runs and the serial subset. No physical network was involved. The buffer is still bounded to 256 envelopes or 32 MiB and can lose pending entries under pressure or process death.
- Built with assembleQaRelease, arm64 split, R8 and Dart obfuscation. Version 12.4.0+3232, Android versionCode 5232. File size 33,725,583 bytes. SHA-256 ce0de49ebd2dc7d1e7d0227a90f65344e5eb15f515ee8e802c023e49243b224a. Desktop copy verified. Preserve build/app/outputs/symbols5232 and the corresponding R8 mapping for crash diagnosis.
- MuMu 7 API 32, adb install -r from 5231 succeeded with unchanged UID and first installation timestamp. Three cold starts took 1254, 911 and 834 ms. No matching crash messages in the observed UID log or UID entries in netstats. Visually checked the empty home screen. This does not verify migration of a populated library.
- Local evidence in build/5232-suite.log, 5232-focused.log, 5232-jvm.log, 5232-native.log, 5232-verify.log and 5232-home.png. Build outputs are excluded from Git.

### Before production

Use two physical phones with non-sensitive test albums. Pair via Wi-Fi and hotspot, interrupt transfer of photos, motion companions and voice notes, resume and compare both devices. Verify revoked and hidden items remain inaccessible after reconnect. Repeat upgrade with known populated data. Test recording interruptions, camera switching, fresh offline OCR and face samples, older storage permissions, heat, battery and high refresh rate. Legacy archive compatibility needs representative historical fixtures. Plan export and restore before changing signing identity. Keep broad Batch 4 refactoring separate so recovery changes can be assessed independently.
