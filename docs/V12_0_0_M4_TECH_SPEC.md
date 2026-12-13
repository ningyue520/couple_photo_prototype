# WithYou V12 M4 technical specification

Use the existing Albums, Search, Couple Space, photo viewer, widget and Settings entry points defined in the overall plan. Preserve existing manual pairing, backup and restore. All new discovery and migration traffic stays on the local Wi-Fi or hotspot.

| Feature | Acceptance |
| --- | --- |
| F-03 | Recent local photos form a deterministic suggestion using time and available offline locations. Dismissal survives restart. Creating a suggestion preserves photos and only shares after opt-in. |
| F-04 | Empty queries accept interaction, motion and city facets. Text tokens and facets are intersected, including when the native index is unavailable or stale. |
| F-05 | A configured paired peer reconnects after a network change. Discovery authenticates the partner without exposing personal identifiers. The queue reports real attempts, rates and progress and offers safe single-item retry. |
| F-07 | A shared photo and at most 15 graphemes are delivered through authenticated couple sync. The widget only renders a locally available, currently visible photo and its tap opens the photo back. |
| F-08 | A single-use QR invitation authenticates both ends. The sender streams the existing backup data and vault compartments, the receiver verifies each file and the entire stream before an atomic restore, and failed or interrupted sessions leave the live library intact. No complete archive is stored on either phone. |

Review the existing code paths first, implement and test the offline features, then validate network and restore boundaries. Run the seven M3 suites, M4 regressions, full Flutter tests, analysis, six native PowerShell gates and offline Gradle unit/manifest gates. Device-specific discovery, widget launcher rendering and end-to-end transfer require a two-phone acceptance pass. This stage has no APK build.

## Implementation map

| Feature | Main files and behavior |
| --- | --- |
| F-03 | `lib/services/smart_trip_cluster_service.dart` uses capture timestamps, offline city resolution and existing vision tags. It considers captures or imports from the last 30 days, limits chained clusters to four days and excludes hidden, deleted, vault and remote-only paths. `lib/pages/home_shell_page.dart` rechecks the active suggestion before using `createAlbumAndFlush`. Optional sharing uses the existing per-album isolation workflow. `lib/widgets/smart_album_suggestion_card.dart` and `lib/services/album_library_store.dart` handle the card and its persisted dismissal. |
| F-04 | `LibrarySearchIndexDb.kt` and `SearchIndexTokenizer.kt` apply indexed, parameterized filters. `lib/services/offline_vision_service.dart` feeds searchable public local and shared interaction metadata. `lib/widgets/memory_search_sheet.dart` combines the index with current visibility and offline fallback. `lib/services/album_library_store.dart` requires every term to match and reads notes only when other fields fail to match a term. |
| F-05 | `LanSyncProtocolDiscovery.kt`, `LanSyncServerDiscoveryExt.kt` and `CoupleSyncChannelLanExt.kt` use padded AES-GCM discovery for an already paired device and suppress its identifying mDNS advertisement. Signed legacy advertisements can still be received. `lib/services/sync/lan_realtime_transport.dart` asks the same receiving peer for its contiguous partial transfer before sending a retry. `lib/services/sync/sync_transfer_queue_models.dart`, `lib/widgets/couple_presence_bouncy_pill.dart` and `lib/widgets/sync_transfer_queue_sheet.dart` connect attempts, progress and retry actions to the top bar. |
| F-07 | `lib/pages/viewer/viewer_more_menu_builder.dart` submits a photo and optional note using the encrypted exchange-diary operation. The model, store and merge engine retain a delivery marker across replay and snapshots. `lib/main.dart` and `lib/services/rituals_store.dart` project only the partner's visible shared photo into the widget snapshot. `WidgetSnapshotSupport.kt` and `WithYouWidgetRenderer.kt` display the delivery and use the existing `WithYouAppWidgetProvider.kt` deep-link route with the photo-back tab. |
| F-08 | `lib/widgets/gallery_settings_sheet.dart` exposes the old-phone and new-phone paths alongside file backups. `BackupArchiveController.kt` and `LanDeviceMigration.kt` use a short-lived, single-use QR invite authenticated before exporting. `Wye1CryptoStream.kt` encrypts on the sender and authenticates while reading on the receiver. `BackupArchiveEngine.kt` streams a pinned snapshot and stages individual files on the new device, authenticates the final chunk, checks each SHA-256 and then uses the original atomic restore and vault recovery. Cached partner originals become local photo files. A missing partner original aborts the transfer. |

## Acceptance boundaries

- The initial M4 snapshot left pair-store history outside the migration payload. The review remediation includes exchange entries and every referenced local clip as portable per-photo history. The receiving device establishes its own pairing identity.
- Partial LAN transfer state is bounded and kept in memory. App restart or receiver-side eviction causes a complete retry. Legacy devices that do not answer the resume request also restart the affected item from zero.
- Physical Wi-Fi and hotspot discovery, Android launcher delivery and tap-through, and a full migration between two physical phones still require device acceptance. Exact latency claims require measurements on the target phones. The APK follows the review remediation and its full gate run.

## Verification

### Independent review remediation

- Gate the mutual-heart facet on an actual two-partner heart state, while keeping legacy solo highlights available. Treat native text hits as ordering hints only after validating the current matching metadata. Re-index on local interaction changes.
- Derive the manual six-digit code from the paired space and the advertised device endpoint. Resolve it only against current LAN discovery and use the authenticated connection path. Reject ambiguous and unknown codes without probing addresses.
- Carry portable diary records and all referenced voice clips in the encrypted migration snapshot. Restore entries as local history without restoring pairing credentials or re-emitting historical sync operations. Fail before restore if a referenced clip is unavailable. Verify a two-clip playlist, a repeated transfer, failure on missing clips, and an archive above the old entry limit before packaging.

| Gate | Result |
| --- | --- |
| `flutter analyze --no-pub` | 0 issues |
| Seven directed Flutter suites | 146 passed across the M3 families, 0 failed |
| Full `flutter test --no-pub -j 2 -r expanded` | 1,056 passed, 0 failed, 0 skipped |
| M4 feature and LAN transfer regression | 27 passed, including six new feature cases and an interrupted send that transmits only parts 2–4 on retry |
| Native PowerShell suites | Core 64, couple sync 54, transport 89, motion 29, backup 19, vault and transactions 454. Total 709 passed, 0 failed |
| Android Gradle unit tests | Offline `:app:testDebugUnitTest` passed 19, 0 failed, 0 skipped |
| Merged manifests | Debug and Release passed the repository's manifest audit. Both declare `12.0.0+3203`, 17 allowed permissions, disabled backup and cleartext and no foreground service, ads or telemetry |

The authenticated streaming reader and its matching security regression are committed as `1493b27`. Remaining M4 changes sit on the shared worktree with existing uncommitted M1–M3 changes. The original prototype directory was used only for a read-only status check. Project memory records the transport and migration invariants.

### Remediation self-review

- Search chips and text results check current photo visibility and interaction metadata. A stale SQLite hit cannot bring back a deleted note, and a solo note cannot satisfy the mutual-heart facet.
- A six-digit code selects a currently advertised endpoint within the paired space. Connection, authentication and automatic reconnection still use the LAN transport. A six-digit collision across multiple endpoints produces no connection attempt.
- A migration cannot issue a QR code with missing history audio or proceed while the pair store is unreadable. The receiver checks every referenced audio file before the atomic swap. Historical entries have no live receipt controls. Vault moves preserve each old recording under its own encrypted attachment ID.
- The exporter, ZIP inspector and streaming receiver enforce the same 250,000-entry bound. The native fixture opens a real 50,003-entry archive and the migration fixture restores both recordings byte-for-byte.
- Review remediation model changes are committed as `479f636`. Other changes coexist with inherited uncommitted iterations in the shared V12 worktree.

| Review-remediation gate | Result |
| --- | --- |
| `flutter analyze --no-pub` | 0 issues |
| Seven directed Flutter suites | 146 passed, 0 failed |
| Full `flutter test --no-pub -j 2 -r expanded` | 1,060 passed, 0 failed, 0 skipped |
| Six native PowerShell gates | 64, 54, 89, 29, 22 and 454 passed. Total 712 passed, 0 failed |
| Offline Android Gradle unit tests | 19 passed, 0 failed, 0 skipped |
| Debug and Release merged manifests | Both passed the 17-permission allowlist, backup and cleartext restrictions, and version checks |

### Fourth update APK

- Offline, obfuscated ARM64 Release build from Flutter version `12.0.0+3203`. The split artifact declares Android `versionCode=5203`, matching the third update. APK Signature Scheme v2 validates against the same test signing certificate as the third update.
- R8 audit passed all 58 required classes and the `WorkDatabase_Impl` constructor across 5,738 classes in one DEX. The post-build manifest also passed.
- Desktop artifact `C:/Users/momo/Desktop/12.0/与你同框_12.0版_第四次更新_智能成册快搜短码连线桌面投递与完整留声换机_版本12.0.0_构建号3203_20261212.apk` is 27,775,137 bytes (26.488 MiB). The desktop and build copy have SHA-256 `B15B37C726C8ECD82AE1E932BCE019F2B4079C8B67E32D3F5926166E64ACCB70`.
