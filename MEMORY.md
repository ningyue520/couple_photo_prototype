# Project memory

- Established December 2, 2026 for the Flutter/Dart Android prototype at `D:/Codexapp/couple_photo_prototype`. `pubspec.yaml` and `pubspec.lock` govern Flutter dependencies. Primary directories are `lib/`, `android/`, `assets/`, and `test/`.
- V3 backend and frontend work share this project directory. The desktop handoff is current. The in-project `BACKEND_SPEC_V3.md` index references an obsolete scratch location.
- The Android interaction state is private to the app and stores hearts and whispers in `memories_state.json`. Keep existing JSON compatible during upgrades.
- V3 preserves global notifications for legacy `addHeart` callers. Gesture-heavy UI should use `addHearts` and subscribe to the photo count or total count directly.
- V3 UI should use the same decode tier and viewport parameters for rendering and warmup to share a cache entry. The Android host uses the system haptic setting and requires the main manifest's `VIBRATE` permission for custom waveforms.
- V4 storage distinguishes an absent file from a failed read. Keep atomic writes and require an explicit write acknowledgment before deleting media or completing an import. Android import journals live in private storage and use per-item identities for idempotent recovery.
- A saved adaptive palette uses its three hex values plus the light/dark flag. Regenerate incomplete palettes and avoid persisting decode fallbacks. Theater warmup uses the same decode provider as playback and limits its window to the active and next photo.
- V5 persists pending photo cleanup in the same library snapshot as a batch removal. Cleanup can retry on restart and must recheck shared references; profile and import saves may wait for the snapshot independently of cleanup.
- Keep a missing anniversary unset and compute elapsed days from civil dates. Postcard export waits for a decoded image and a settled layout; private notes require opt-in. Android export uses a worker separate from the state writer.
- V5.1 flushes dirty snapshots when Flutter hides the app. Background palette hydration invalidates query caches on each replacement and still notifies listeners once per batch. Image decode tiers cap height at twice the requested width while keeping the source aspect ratio.
- In editorial albums, the viewer can swipe to a photo whose source card is outside the scroll cache. Preserve the zoom route's fallback when the source rectangle is unavailable.
- Android import progress channels stay open after an operation. Preserve cancellation through stream transforms, and record the original selection count before starting file copies so recovery can distinguish interrupted items from completed failures.
- Persist interaction cleanup with the album deletion. Acknowledge it only after saving the interaction snapshot, and defer cleanup while another photo still references the same private path.

- Keep former shared albums private after unbinding and require explicit per-album sharing in the next relationship. Queued edits are scoped to their original space, while network work must also revalidate its transport and relevant album visibility. Report local preparation separately from remote delivery.
- Select the Android versionCode using the highest installed or archived artifact in the upgrade path. A build-number override can differ from pubspec.yaml. Check the signed artifact before testing an in-place upgrade.

- LAN history replies are scoped to the requesting authenticated device. Media confirmations use the same repository identity as pull cursors. Persist remote projections before saving the merge engine's deduplication state or confirming a pulled cursor.
- For Android LAN acceptance, test with stored identities and a photo imported through the production picker. Verify an authenticated session, the receiving device's original file hash, and a reverse exchange note. Separate MuMu NAT adapters may reuse the same guest IP. A loopback-forwarded manual connection can verify content transfer, while hotspot discovery requires a physical device check.
