# V5 backend reliability

The working V5 app extends V4 backend revision `62edae4`. Preserve the current V5 appearance and existing persisted data. Keep the existing Flutter version, Android minimum SDK, app-private storage, and channel names.

## Data and migration

- Add a batch delete operation that validates all affected albums and saves a single removal snapshot before touching media. Store pending cleanup paths in that snapshot, retry after restart, and protect paths still referenced by the library. Treat already-missing files as cleaned. Never scan and delete unowned files.
- Old V4 snapshots with no anniversary remain unset. Validate civil dates and compute calendar-day counts independently of daylight saving. Save profile changes on explicit confirmation, report failed writes in the dialog, and retain inputs for retry.
- Cover multi-album deletion, failed writes, cleanup interruption/retry, shared references, old snapshots, and existing interactions with tests.

## Postcard export

- The Dart preview may animate. Export only after the selected layout has settled and the source photo decoded successfully. Private notes are off until the user opts in. Keep the existing public Dart save/share methods usable.
- Android export uses a bounded worker distinct from the state writer. Android 10 and later use MediaStore pending rows, with acknowledged publication and rollback on failure. Android 7–9 write to the shared pictures directory after the user grants the legacy write permission; confirm media scanning before reporting saved. A denial or unavailable destination is a failed save, with sharing still available.
- Share with a URI scoped to the cache, remove old share artifacts after a conservative grace period, and retain files for the active chooser. Decode and export failures must be observable without leaking file locations.

## Search and measurement

- Reuse ordered photo entries within one library revision and read user notes on demand. Keep displayed order and matching semantics. Debounce query work and render results lazily when appropriate.
- Exercise representative 100- and 1,000-photo data sets. Record repeatable search timings and Android launch/playback measurements when a suitable runtime is available. Distinguish cold app startup from first image and sampled memory from peak memory. Adjust image cache budgets only with comparable evidence.

## Delivery

Use focused commits for data and recovery, export, and search. Preserve concurrent V5 changes. Run the complete Flutter tests and analyze, build and verify an Android APK, and report covered emulator and physical-device cases separately.
