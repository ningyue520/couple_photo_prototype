# V4 backend optimization

Base revision: `a5b8694`. Build with Flutter 3.50.1 and the existing Android Gradle configuration. The project is an offline, single-user photo library.

## 1. Preserve saved data

- Stage and validate decoded state before applying it. Storage channel `read` returns null only for an absent file and reports a platform error on I/O failure. Keep the legacy JSON shapes and the desktop/test fallback for a missing channel. A failed load must be retryable and must block automatic writes. The app's existing load error screen provides a retry action.
- A palette job merges only color fields into a still-current album and photo identified by ID and file path. Loading, renaming, moving, and deleting can overlap without stale writes.
- Schedule file deletion only after acknowledged persistence of the removal, and only for paths with no remaining references. Retain files on write failure and expose the failed operation through the caller. Deferred cleanup must tolerate a failed file deletion.
- Regression tests control the timing of palette extraction and inject read, parse, write, and deletion failures. Verify successful recovery, legacy data, and concurrent edits.

## 2. Make Android import recoverable

- Keep one serial state writer. Use a separate bounded media worker for import, inspection, and file cleanup. Copy into a temporary file, reject invalid image bounds, and rename within the private directory after validation. Clean up failed and cancelled items.
- Preserve the existing Dart convenience APIs. Add a typed result for the gallery to distinguish cancellation, complete success, partial success, and native failure. Share the result path between picker and camera. Activity recreation must retain the pending capture path and expose delivered results to the next Flutter instance for confirmation, with no implicit album assignment.
- Exercise partial failure, invalid input, capture cancellation, slow imports concurrent with state writes, and recreation. Verify APK compilation and report separately which device cases were exercised.

## 3. Bound image work

- Trust persisted derived palettes. Extract only missing values, coalesce same-path requests, release resources on failure, and bound decode dimensions and cache size.
- Bound theater warmup to a sliding window. Use the same provider parameters for preloading and rendering. Theater playback uses the hero tier and the interactive viewer keeps the higher zoom tier.
- Test cache identity, bounded preloads, palette reuse after a restart, and old widget flows. Use equivalent nine- and hundred-photo workloads for device measurements and defer cache quota tuning until measurements are available.

## Delivery

Each phase gets its own verified local commit. Run `flutter analyze`, `flutter test`, and `flutter build apk --release` on the final revision. Verify the APK signature and record device coverage separately.
