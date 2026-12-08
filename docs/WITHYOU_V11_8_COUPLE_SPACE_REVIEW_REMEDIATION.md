# WithYou V11.8 Couple Space Review and Remediation

Review baseline: ba57a2f on fix/v11.8-couple-3182. The branch includes the earlier privacy and LAN repair in 459f84a and declares Android versionCode 3183. This review applies to that committed baseline. The separate main checkout has pending changes and needs its own comparison before integration.

**Release decision — NO-GO for the complete Couple Space feature.** Five behavioral checks reproduced defects against this baseline. At least one affects a core local-network feature: the recipient's gallery can display a photo that the shared recycle bin marks as deleted. Cloud readiness and media delivery also give users false success signals. Complete the high-priority repairs and the two-device acceptance run before release.

## Evidence

- Fresh baseline checks passed: 928 Flutter tests, static analysis, and three native suites with 42 couple-sync, 84 transport, and 64 core checks. These are suite totals and can overlap.
- Five separate local characterization checks reproduced the current defects in R1, R2, R3, R4, and R5 below. A passing characterization test means the defect occurred as expected. The checks used synthetic records and local test doubles. The acceptance conditions below specify the assertions to reverse after each repair.
- The two running MuMu guests still had Android versionCode 3182 installed. The hypervisor reported NAT for both adapters, and both guests showed 10.0.2.15. The earlier run reached clipboard pairing. It did not establish an authenticated LAN session or confirm original-photo receipt. LAN socket tests ran in the native harness. The patched Android app still needs device installation and verification.

## Release blockers and repairs

### R1 — P1 — Deleted photos can reappear after out-of-order delivery — Reproduced

**Source**

The merge engine applies the saved delete clock when a delayed photo arrives. The gallery bridge still materializes every photo upsert as an active entry. The earlier delete replay skips a photo that has no record yet. See `lib/services/sync/couple_sync_merge_engine.dart:1974`, `lib/services/sync/couple_library_bridge.dart:3796`, and `lib/services/sync/couple_library_bridge.dart:3867`.

**Repair**

Materialize the merged state for each affected photo. A record with `isTrashed == true` belongs in the shared recycle bin when enough metadata is available. Preserve the effective delete time and keep the active gallery empty for that photo. Continue to apply the existing favorite and curator locks. An authorized restore should move the entry back once.

**Acceptance**

Deliver a valid delete before its photo upsert, in separate pulls and in one pull. The receiving device has zero active copies and one recoverable recycle-bin entry, including after restart. Deliver duplicates and then a valid restore. The result is one active copy and no stale trash entry.

### R2 — P1 — Cloud reports a connection with no usable account session — Reproduced

**Source**

`CloudSyncTransport.connect` marks the channel connected after the public health response. An authenticated pull then returns `unauthorized`. The app's cold-start reconnect constructs a new configuration without an authenticated cloud session. Room enrollment methods exist in the transport, while the app connection page only passes an optional manually entered session token. See `lib/services/sync/cloud_sync_transport.dart:1105`, `lib/services/sync/cloud_sync_transport.dart:1124`, `lib/services/sync/cloud_sync_transport.dart:1666`, `lib/services/sync/couple_space_store.dart:2356`, and `lib/pages/couple_sync_center_page.dart:1180`.

**Repair**

Represent backend reachability and authenticated sync readiness separately. Connect the supported onboarding flow to device authorization and secure session renewal, or keep the cloud feature gated until that flow is available. Store any renewable credentials via the platform's secure storage. Clear them on revocation or unlink, and keep network errors separate from sign-in failures.

**Acceptance**

Healthy endpoint with no session, expired session, revoked device, and inaccessible endpoint each show the correct state. A valid paired account can upload and pull, then restart the app and resume syncing. Real-time features require a live authenticated WebSocket.

### R3 — P1 — Failed photo uploads are skipped on retry — Cloud reproduced, original-tier failure traced

**Source**

Cloud media preparation launches uploads and immediately returns the calculated hashes. A failed upload can leave a durable hash pointing to a missing object. A later backfill skips it when the photo metadata already matches. In LAN/WebDAV full-mirror mode, the same pipeline returns thumbnail success and discards the original upload result. See `lib/services/sync/couple_library_bridge.dart:595`, `lib/services/sync/couple_library_bridge.dart:651`, `lib/services/sync/couple_library_bridge.dart:1658`, `lib/services/sync/couple_library_bridge.dart:1745`, and `lib/services/sync/couple_sync_merge_engine.dart:1934`.

**Repair**

Track thumbnail and original upload outcomes independently by space, photo, and tier. Preserve retry work through restart and revalidate album visibility immediately before sending. Publish a cloud blob address when its object is accepted, or retain pending delivery state until it is accepted. For affected existing metadata, retry the original ciphertext where available. If replacement is needed, use a merge rule that can replace a proven missing hash. The current lexicographic hash rule can keep the failed reference after fresh encryption.

**Acceptance**

Inject a transient timeout on each tier separately. Confirm thumbnails and originals recover without reimport after network recovery and process restart. Include the legacy case where the failed hash sorts before a healthy replacement. Revoking sharing while a retry waits prevents that transfer.

### R4 — P1 — WebDAV reports success after a failed download — Reproduced

**Source**

A failed per-file download adds the sender group to `blockedGroups` and continues. An operation can also be registered in `_pulledOpPaths` before the store has accepted the envelope. The caller can receive a successful empty batch when the only download returns HTTP 503. See `lib/services/sync/webdav_sync_transport.dart:1759`, `lib/services/sync/webdav_sync_transport.dart:1781`, `lib/services/sync/webdav_sync_transport.dart:1851`, and `lib/services/sync/couple_space_store.dart:5695`.

**Repair**

Report partial or deferred work as such. Tie each source checkpoint to successful processing or a recorded quarantine decision. Preserve the ability to re-read transiently unavailable operations. Keep deduplication and acknowledgement aligned across transport and store.

**Acceptance**

With one available remote operation, force its download to return 503. The sync result must indicate pending or incomplete work. Restore the service and rerun sync. The operation is applied exactly once. In a mixed batch, later successful items must not make an earlier failed item unreachable.

### R5 — P1 — Changing server or repository reuses the previous cursor — Reproduced

**Source**

The active cursor bucket is `transport.kind.storageValue`. Reconnecting an existing paired space to a different endpoint of the same kind passes the old server's cursor to the new server. The test observed the new server receiving cursor 3200 on its first pull. See `lib/services/sync/couple_space_store.dart:5619` and `lib/services/sync/couple_space_store.dart:5626`.

**Repair**

Persist cursors by space and actual sync repository identity. Include normalized endpoint and WebDAV root where applicable. Reuse checkpoints on ordinary reconnect to the same repository. Start from a safe position when endpoint provenance is unknown, relying on idempotent operation application. Preserve the current late-result guard during channel changes.

**Acceptance**

Sync repository A to cursor 3200. Switch to repository B, which starts at cursor 1. B's initial changes are applied. Switch back or cold-start on the same endpoint and verify each repository keeps its own checkpoint.

### R6 — P1 — The verification screen overstates what its four emblems prove — Source confirmed

**Source**

The emblem seed is derived from space ID and both identity public keys. The screen claims the devices' encryption key fingerprints match. Joining an additional device also assigns `safetyVerified: true` without a separate on-device comparison in that path. See `lib/services/sync/couple_sync_protocol.dart:1308`, `lib/pages/couple_space_hub_page.dart:5769`, and `lib/services/sync/couple_space_store.dart:4235`.

**Repair**

Until the handshake proves the agreed key, describe the emblems as identity verification. Bind any future session-key confirmation to the active key and pairing context using the native key store. Version the ceremony so mixed builds either agree on the mechanism or explicitly request re-verification. Mark a new device verified only when the authorization carries that guarantee or the device completes verification.

**Acceptance**

Matching identity keys with different active space keys never produce a claim that both keys were verified. A newly joined device cannot display a completed verification that neither it nor its authorization established.

## Reliability and interaction findings

| ID | Priority and evidence | Repair and acceptance |
| --- | --- | --- |
| R7 | P1 risk, source traced. A quick background-to-foreground transition can let resume check the old channel before the deferred pause detaches it. Sources: `lib/main.dart:688`, `lib/main.dart:700`, `lib/services/sync/couple_space_store.dart:5516`. | Serialize lifecycle transitions or reconcile to the latest lifecycle generation after shutdown. Block pause mid-flight in a test, resume, release pause, and confirm the final foreground state has a usable connection. Confirm this on a device. |
| R8 | P1 risk, source traced. LAN history recovery depends on a bounded in-memory operation archive. Cold-start fallback reconstructs album and photo records. It does not reconstruct every historical interaction. Source: `lib/services/sync/couple_space_store.dart:7356`. | Verify LAN-only history on a newly authorized device after cold starts or large batches. Recover supported history from a durable checkpoint or replay source while honoring membership and visibility. Test old whispers, favorites, and tombstones alongside photos. Document the supported history scope. |
| R9 | P2, source confirmed. Match Triage callers can swallow local write errors and still mark the session as completed. Sources: `lib/pages/home_shell_page.dart:1559`, `lib/pages/album_page.dart:1898`, `lib/pages/couple_match_triage_page.dart:801`. | Require a confirmed write and actual saved count before showing success. Keep the action retryable on disk failure or when no selected photos resolve. Test a retry with a subsequent successful write. |
| R10 | P2, source confirmed. Exchange Diary says it has synced even when only queued locally, and sends the listened receipt before audio playback begins. Sources: `lib/widgets/couple_postcard_exchange_panel.dart:207` and `lib/widgets/couple_postcard_exchange_panel.dart:491`. | Show locally saved and pending when offline. Send listened only after playback reaches the documented threshold. Test offline send, missing audio, cancelled playback, and successful listening. |
| R11 | P2, source confirmed. The anniversary reminder switch ignores a denied Android notification permission. Source: `lib/widgets/couple_anniversary_sheet.dart:1965`. | Surface permission denial and distinguish a saved reminder from active notifications. Test denied permission, permission enabled in Settings, and the next scheduled reminder. |

## Test coverage by feature

| Area | Existing baseline coverage | Remaining acceptance |
| --- | --- | --- |
| Pairing, receipt, fingerprints, device authorization, unbind and re-pair | Pairing protocol, one-sided unbind, and private local copies covered by automated tests | Two-device QR and clipboard flows, same-account second device, verification, and former-space privacy after re-pair |
| LAN and hotspot | Native socket and discovery harness, lifecycle and reconnect regression tests | Authenticated connection on two reachable Android devices, including Wi-Fi switch, rapid pause/resume, sleep, and app cold start |
| WebDAV and cloud | Fake HTTP/WebSocket, local transport tests, and server blueprint contract checks | Real WebDAV and configured cloud staging with authenticated accounts, session renewal, interrupted transfer, repository change, and two-device catch-up |
| Shared photos and collaboration | Merge, hidden state, draft and Vault isolation, trash, favorite safeguards, and photo bridge tests | Original and thumbnail retry on each tier, out-of-order trash replay, simultaneous edits, and correct views on both devices after restart |
| Co-view, handoff, ripples, live messages, and Match Triage | Widget and transport tests, including narrow and tablet layouts | Both users enter and leave a real session, hand off control, and recover after a network interruption. Verify dual selection and the saved album. |
| Hearts, notes, voice, pin notes, postcards, activity, anniversaries, milestones, bucket list, and time capsules | Interaction, merge, persistence, happy-path UI, and selected privacy tests | Verify actual recipient receipt, permission and disk failures, cold-start history, and scheduled or early-open policy on two devices |

WebDAV provides asynchronous sync. Real-time co-view acceptance applies to LAN and Cloud. Treat pending sync, an authenticated connection, and visible data on the recipient as separate observations.

## Implementation order and release acceptance

1. **Make LAN reliable first.** Fix R1 and R7. Check R8 on a cold-start LAN-only join. Validate a restarted listener before interpreting unknown connection state as online.
2. **Make transfers and sync outcomes reliable.** Fix R2 through R5 with deterministic error and recovery tests. Apply R6 before claiming that the active encryption keys were verified. Address R9 through R11 with failure-state UI tests.
3. **Run the source gates.** Run `flutter analyze --no-pub` and `flutter test --no-pub`. Run `test/native_v11_r1_couple_sync_test.ps1`, `test/native_v11_transport_test.ps1`, and `test/native_v11_core_test.ps1`. Verify Debug and Release merged manifests. Keep the current privacy and upgrade checks.
4. **When packaging is authorized, test the real upgrade.** Use the signed candidate with the release signing identity and versionCode at least 3183 when upgrading from 3182. Verify the version and signing identity in the artifact. Upgrade in place and cold-start with existing albums and pairing intact.
5. **Run dual-device acceptance.** Use two mutually reachable devices with test accounts and one original photo, one voice note, and one whisper. Prove they appear on the receiving device, then drop and restore connectivity. Repeat with delete-before-upsert, restore via the recycle bin, and unbind/re-pair. Keep evidence for the sender, recipient, and active channel. Run the corresponding real WebDAV and Cloud checks before shipping those capabilities.

No production source was changed during this review. The review results and the earlier repair evidence describe different stages of the same branch.
