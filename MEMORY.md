# Project memory

- Established December 2, 2026 for the Flutter/Dart Android prototype at `D:/Codexapp/couple_photo_prototype`. `pubspec.yaml` and `pubspec.lock` govern Flutter dependencies. Primary directories are `lib/`, `android/`, `assets/`, and `test/`.
- V3 backend and frontend work share this project directory. The desktop handoff is current. The in-project `BACKEND_SPEC_V3.md` index references an obsolete scratch location.
- The Android interaction state is private to the app and stores hearts and whispers in `memories_state.json`. Keep existing JSON compatible during upgrades.
- V3 preserves global notifications for legacy `addHeart` callers. Gesture-heavy UI should use `addHearts` and subscribe to the photo count or total count directly.
- V3 UI should use the same decode tier and viewport parameters for rendering and warmup to share a cache entry. The Android host uses the system haptic setting and requires the main manifest's `VIBRATE` permission for custom waveforms.
