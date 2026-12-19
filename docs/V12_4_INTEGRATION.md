# V12.4 integration acceptance

Base f3490ac. Preserve the original handoff as historical evidence. No release or migration.

1. H6 must reject a revoked or changed authority at preflight and publication, without breaking solo sharing. H4 moves must use the destination layer, never broadcast a private destination, and revalidate preview identity before moving. Verify with paired stores, actual queue drain and negative tests.
2. H1 invalidates busy state on a scope change and rechecks evidence against current content. No proof of sending means no sent label. H5 intersects active filters, binds card selection and avoids inferred sync times.
3. H4 must offer real reselection, preserve older pending batches and undo, and avoid false completion. Keep retry limited to identified failed sources.
4. Keep legacy assertions while loading both stores, creating shared records and supplying valid, distinct preflight paths. Verify all reviewed suites plus independent failures, analyzer, screenshots and Android debug build. Report unsupported hardware tests separately.

## Integration result

- 9b9edcc binds photo publication to the same authorized member, device, space, partner and content. The bridge uses the destination album and checks membership after asynchronous motion lookup. No automatic original-file fallback was added.
- 0e8f350 uses current delivery evidence, resets stale refreshes, distinguishes uploads from downloads, intersects favorites with search filters and resolves postcard targets from the visible selection. Legacy tests keep the original assertions and now use real shared records, settled scrolling and distinct preflight paths.
- 798d5b6 revalidates triage scope against the live bridge, checks the actual destination and completion count, supports picker reselection and restores older pending batches and undo. A shared target without matching authority is blocked. Surprise drafts require their dedicated flow. Storage categories are read-only.
- Regression entry points include test/v124_integration_authority_test.dart, test/v124_triage_fix_test.dart and test/v12_1_stage4_c05_test.dart. The paired-store tests check the local sync record and queue drain, not receipt on a second device.

## Local checks

The first complete run lacked the release merged manifest. Generating it via the offline Gradle wrapper restored both Android checks. The rerun of flutter test --no-pub -r expanded --concurrency=6 passed 1,418 tests. The storage dialog then inherited the current body font for the screenshot rerun. No global font or device setting was changed.

After the dialog font adjustment, flutter analyze --no-pub found no issues, and the 164 focused tests passed. flutter build apk --debug --no-pub succeeded. Local APK SHA-256 154F6FB10464191A8890059D5F6E65D8B07385398DF43F617E954ABD824B75A1.

Capture the two live widget suites with --dart-define=V124_CAPTURE_LIVE_SCREENSHOTS=1. The five PNGs in AGY_V124_live_screenshots use a 390 × 844 logical viewport, synthetic data and mocked platform channels. The search and dialog boundaries include the overlay. The sync image shows 0/1. A separate A1 test uses two photos.

## Android QA 5230

feat/v12.4-codex fast-forwarded to 9a0c465 including f3490ac. The only build input changed afterward was pubspec.yaml version 12.4.0+3230. Flutter analysis passed, all 1,418 Flutter tests and 72 Android JVM tests passed. The ARM64 qaRelease APK uses version code 5230 and the same signing certificate as QA 5229. All three manifests matched 17 permissions. The APK retained all 60 required classes and the WorkDatabase_Impl constructor.

APK size 35,536,051 bytes. SHA-256 1018e597f4d6298741459f3abfb9798095bb5dc30ddaeb860382a768d5fc9865.

## Still requiring devices

No Android device was attached. Verify cold launch, paired transfers, same-ID content change during a delayed query, re-pairing during confirmation, revocation during native publication, process restart, real picker permissions and receiver output. Check TalkBack, physical performance, upgrade and restore separately. No release signing, remote push or deployment was performed.
