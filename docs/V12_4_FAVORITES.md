# V12.4 favorites and protected sharing

## H5 integration

`FavoritePhotoQuery` consumes the existing library, interaction and couple-space stores. It keeps no photo cache or copied media. Create it after the stores are available, attach a listener, await `initialize()`, and read `snapshot` on every notification. Dispose the query before its stores. The consumer must discard displayed entries immediately on notification and revalidate current access before navigation, export or other actions. A retained snapshot is not an authorization token.

The status distinguishes loading, unavailable, solo and paired. Library and space loading must be completed by the caller. An interaction load failure reports unavailable and can be retried with `initialize()`. During a full interaction-store reload the caller must discard the query and create and initialize another one after the reload completes. The current interaction store exposes no public loading/failure signal for that separate operation.

Personal favorites mean a local favorite or a positive local heart count. A whisper or a voice note alone is not a heart. Mutual results require the exact current pair, a visible shared sync record in the same album, both current member IDs in its likes, and the existing partner-deliverability check. Results reject vault and unsafe paths, local trash, sync trash and hidden canonical IDs and aliases. Both lists are deduplicated by canonical ID.

This conservative implementation excludes legacy heart-only records without a shared photo record, and shared aliases attached to a different local album. It does not claim that missing partner evidence means a confirmed absence. UI, bridge-driven device tests and live notification behavior across a real two-device sync are pending.

## H6 verification

The existing V12.3 protected-copy implementation remains unchanged. The current supported JPEG/PNG limits and two authorization checks are documented in `docs/V12_3_SHARE.md`. The local JVM suite exercised genuine JPEG/PNG output, EXIF and trailing-data removal and fail-closed unsupported cases. Existing Flutter share tests exercised explicit choice and authorization revocation during queued native work.

Flutter tests: `test/v124_codex_favorites_test.dart` and `test/v123_codex_private_share_test.dart` passed. The standalone `test/v123_codex_private_jpeg_test.ps1` passed. No real receiver application, HEIC, ICC preservation or Android device revocation test was performed. The UI must not label unsupported formats as safely stripped.
