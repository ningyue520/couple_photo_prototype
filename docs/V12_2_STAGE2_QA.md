# V12.2 Stage 2 remediation and verification

2026-12-16 • Baseline 8a3d974 • Code 4032ce4 • Branch feat/v12.0

## Changes and regression evidence

| Issue | Reproduction and resolution |
| --- | --- |
| B-01 | A caption save carrying the original location cleared a concurrent city correction. The editor and store now omit unchanged values. A real viewer dialog regression exercises a partner update while the editor is open. An explicit EXIF calibration still records manual provenance at the same timestamp. |
| B-02 | A pre-edited photo lost tags on first share. All six bridge paths now include the initial edits atomically. Media retries cannot replay a removed tag or advance the original edit clocks. The paired test checks initial and subsequent edits, restoration data and partner tag removal. |
| B-03 | Older grouped fields reversed newer scalar edits. Incremental updates and snapshots now reconcile both orders, retain original values for undo and clear obsolete derived data. |
| B-04 | Mixed city, label and OCR queries lost valid photos. Current metadata is rechecked per term. Native OCR identity is checked even for the legacy single-term format. Unverified hits are ignored. No OCR text enters sync. |
| Viewer | Date/city and tags now share the edit row. Original actions retain their existing assertions. Tested the shortcuts, a concurrent dialog save and small/large viewports. An isolated screenshot at 390 x 844 with a Chinese font revealed a one-character wrap, fixed by reclaiming trailing padding. Event-stream fixtures now cover isolated viewer tests. |

## Verification

Logs are local under build/verify-37f8a3f. The directory is named after the first archive. Later runs used git archive of the candidate. The Windows Flutter plugin symlink warning affected desktop setup. Android builds and Flutter tests used offline package resolution and explicit --no-pub runs.

- G-1 passed. Static analysis clean. AppMotion 95/168. No newly oversized source files. 89 split files checked. Only the shared sheet wrapper calls showModalBottomSheet.
- G-2 passed. 417/417 including the 47 existing suites and both new suites. The three previously failing viewer suites passed 58 cases. The 10k analysis median was 11.12 ms.
- G-3 passed in the isolated run. 1,276 passed, zero failures or skips, flutter test --no-pub -j 5 -r expanded (full-isolated.log). One earlier concurrent Gradle/R8 run failed the 10k limit at 25.714 ms. With the same five Flutter workers and no competing build the median was 15.81 ms. Concurrent host contention remains a risk. No threshold or assertion was relaxed.
- G-4 passed. Native scripts in sequence passed 63 + 51 + 98 + 30 + 26 + 454 assertions.
- G-5 passed. 66 Android tests in 15 classes, no failures, errors or skips. Native sources unchanged after this run. Debug, release and QA manifests use 17 permissions each, no telemetry or foreground services, no backup, no cleartext or dynamic model downloads.
- G-6 passed for the internal QA APK, 12.2.0 build 5221 (3221 + 2000), arm64-v8a only, 35,211,907 bytes. QA v2 signature, ZIP, OCR assets, alignment, 60 required classes and WorkDatabase_Impl constructor verified. SHA-256 885ee8486183f132cdc633f38e0cdea73c07adba33384b28f5ca78553f643138. Build 5220 predates the final edit-row padding adjustment and is superseded. Use a new build number greater than 5221 for any subsequent different binary. Version overrides were confined to isolated Android builds.
- G-7 remains open. StageOneStreamTest 32 MiB warm end-to-end P50 86.199 ms and P95 97.188 ms over nine rounds vs 35 ms target. Cold 94.523 ms. Heap differences 1 MiB for both samplers. Warm round 4 spent 13.420 ms on ciphertext hashing, 13.263 ms on plaintext hashing and 25.764 ms on fsync alone. Keep both integrity checks and durable publication. Host measurements cannot establish Android frame time or latency.
- No physical devices connected. No independent low-tier model verification or external cross-model sign-off. A separate read-only agent review led to the additional legacy OCR regression. QA builds stay internal pending release criteria.

## Device checks before distribution

Use two compatible test phones on the same LAN. Both peers must upgrade because the authenticated media frame protocol changed. Preserve the previous local data and pairing.

1. Check cold launch, existing albums, voice notes and vault isolation. Verify both new shortcuts and the original viewer actions at large text sizes.
2. Edit a city on one phone while a caption dialog is open on the other. Save only the caption, then check both values and restore the original. Share a previously edited private album. Add and remove tags on the other phone and retry a transfer.
3. In airplane mode search Chinese and English tickets plus location and custom tags. Replace a photo and ensure its old text no longer matches. Verify hidden, removed and private photos remain excluded.
4. Reorder and pin albums, relaunch and check local ordering. Merge duplicate photos across albums and verify hearts, voice notes and originals after reopening.
5. Receive 30 large live photos while scrolling a 5,000-photo library. Measure durable handoff latency, frame times, heap growth and temperature. Check offline pinned albums and reconnect after cache pressure.
