# V12.5 phase 0 – QA 5232

Baseline dc60b47, Flutter 3.50.1, Android QA 5232. Codex owns synchronization evidence and integration. Antigravity owns import characterization in its own worktree. No changes to the shipping application in this step.

## Acceptance and verification

1. Replay valid envelopes through the LAN event handler and active store. Hold the first receive while the queue fills. Compare FIFO eviction with and without queue rejection. Observe a missing unique operation after a same-session manual pull, then redeliver it to prove eligibility. A missing item or incorrect completion is a blocker, not an expected V12.5 outcome.
2. Keep volatile test doubles separate from durable delivery and physical network evidence. Check the existing projection, motion and upgrade suites. Test applicable flows on isolated MuMu guests before handing any physical QA APK to the user.
3. The user exclusively performs physical device testing. Never target a physical device with ADB. After emulator validation hand off a QA build with a manual checklist. Keep physical results pending until the user reports them. Hardware findings can block release. A confirmed baseline P0 takes priority over feature work.
4. Reject premature buffer acknowledgements, unverified remote delivery, visibility leaks, and destructive recovery. Preserve legacy tests, signing and version. Do not modify the import lane or publish.

## Baseline blocker and narrow corrective scope

The control retained the target, but after queue saturation and FIFO eviction two manual syncs both reported completedWithoutErrors while the authorized target was absent. Explicit redelivery recovered it. This is a store/transport simulation, not a physical-network result. The planned feature work stays paused.

First safeguard: track rejected deliveries by bounded, session-local wire identity. Keep completion blocked until exact authenticated reprocessing and successful local persistence. Fail closed on tracker exhaustion. A filtered snapshot with unrelated envelope IDs cannot prove this gap closed. Do not infer acknowledgement from sending a hello. Verify the control, rejection with eviction, same-session retry and normal replay. No durable delivery guarantee or APK release in this step.

## Verification on 2026-12-20

- Added test/v125_lan_baseline_test.dart. Only the saturated case failed before the safeguard. Afterward the normal control completes, two saturated pulls stay pending, and exact replay must survive a failed snapshot write before a successful save clears the gap. Synthetic repetitions pressure the queue, not 512 unique camera files.
- Integrated Antigravity b630887. Independently ran 34 import tests. The 13 new characterization tests capture current limitations, including automatic cleanup after a listing failure. They do not certify safe recovery. See V125_IMPORT_BASELINE.md.
- Analysis clean. Full Flutter suite 1,473 passed. Android Debug and both manifest tasks built with cached Gradle 9.5.0, offline. JVM 91 passed, no skips. Windows plugin symlink setup was unavailable after offline dependency resolution. Tests ran with --no-pub.
- MuMu 7 API 32, archived QA 5232: three cold launches (772/657/614 ms), background return and empty home screenshot. New isolated MuMu 2: installed local arm64 Debug 3232, cold launch, background return and empty home screenshot. These are distinct builds. Neither establishes populated upgrades or two-device delivery.
- Open: automatic peer reconciliation, durable gap tracking across process death, new-identity checkpoints, over-budget checkpoint handling, actual paired-network testing, populated upgrades and import recovery protection. More than 256 distinct rejected envelopes keep this transport pending until reset. No physical testing or release approval.
