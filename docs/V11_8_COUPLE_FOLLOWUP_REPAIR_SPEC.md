# Couple Space Follow-up Repair Specification

The input is the independently tested R1–R11 candidate. Preserve the source worktree and Android versionCode 3183. Work on the new repair branch and run source gates without building or installing an APK.

## Acceptance

1. LAN history envelopes target the authenticated requesting peer explicitly. Losing that peer must never cause a send to a different peer. Treat rejected or oversized history batches as incomplete and retry within a bounded connection lifetime. Legacy history is eligible for resend when the relevant stored state changes.
2. Media upload state, queue entries, and retries identify the same logical repository used for cursor checkpoints. A successful upload to one repository grants no receipt in another. A transient failure can recover while the transport remains online. Waiting work revalidates album visibility and connection.
3. Pulled operations advance their cursor only after the relevant local projections are recoverable across a crash. A failed projection write remains retryable, including when the merge engine already knows the operation. Preserve offline queues and existing snapshot compatibility.
4. A stale Cloud session request cannot mutate credentials or readiness after changing the account, endpoint, or connection. Pairing verification must state the mechanism and support a peer that displays identity-only emblems.
5. Audio availability and diary metadata have separate delivery states. Android reminder channel and scheduling errors are displayed accurately. A disabled reminder channel does not record a notification as delivered.
6. Run regression tests for each changed mechanism, full Flutter tests, static analysis, Android native tests, and both merged manifests. Real device exchange and signed upgrade remain device acceptance tasks.

## Verified results

The final integrated checkout passed static analysis and all 972 Flutter tests. V11 release source gates completed Kotlin compilation, all 15 native scripts (48 couple-sync, 84 transport, and 64 core checks), and both merged manifest checks at versionCode 3183 with 17 permitted permissions. The source gate used SkipBuild.

The Android device list was empty. Signed in-place upgrade, real LAN exchange, live WebDAV and Cloud exchange, and mixed-version device verification remain device acceptance tasks.

## MuMu follow-up: persisted identity compatibility

The default member and device IDs encode eight random bytes using padded Base64URL. Both upgraded MuMu guests completed clipboard pairing but could not start a LAN listener because the Dart and Android transport guards rejected these IDs.

Accept the existing identity format in identity fields and preserve the stored strings verbatim across pairing, discovery, authenticated handshakes, and sync envelopes. Preserve the existing checks on other fields. Verify the regression in the Flutter and native transport suites, then repeat a LAN session and two-way content exchange on the upgraded guests.

The LAN session exposed a second failure: the package name in ordinary Android import paths triggered the `.withyou` archive check and only the album metadata reached the other guest. Ignore the exact app package prefix when checking local paths. Keep the denylist applied to the remainder, preserve Android's canonical public-media allowlist, and verify that ordinary imports project across devices while private and backup paths stay blocked.

The photo byte reader previously reused the outbound-text guard and rejected ordinary absolute Android paths before invoking the local native reader. Apply local path validation there and leave the outbound-text guard in place for synchronized metadata.

Hide mirrored exchange notes from the pre-pairing memory section by matching their stable note IDs against exchange entry IDs. Retain genuine pre-pairing notes and verify the received text appears once.

### MuMu verification

- Two MuMu Android 12 guests upgraded in place from the archived Debug 3182 build to Debug 3183. Each guest retained its existing synthetic album. The guests completed the app's invite and encrypted-receipt flow and retained the new pairing across subsequent installs.
- Both guests opened a LAN listener. A manual address and a temporary Windows-loopback MuMu NAT forwarding rule established the app's authenticated LAN session. The rule and the clipboard test helper were removed after testing. The guests' original NAT settings were restored.
- A imported one 1373 × 911 JPEG into a shared album. B displayed the photo and downloaded the original. The 42,489-byte original in B's cache matched the test input byte for byte and by SHA-256.
- B sent a new exchange note from that photo. The note appeared once on A. A also marked an earlier note as read, and B showed the remote read receipt.
- The final changes passed 974 Flutter tests and static analysis. The Android source gate passed compilation, all 15 native suites, and both merged manifest checks. The transport suite includes 84 checks. A local Debug build was used for this run.
- The separate MuMu NAT adapters could not establish automatic discovery. A physical hotspot, a signed release upgrade, and live WebDAV and cloud service connections require separate device or environment tests. This run discovered the time mismatch addressed below: the imported photo showed 15:57 on A and 00:00 on B.

## Synchronized photo time follow-up

Preserve the origin's clock time as an optional validated `HH:mm` photo field in encrypted operations and filtered checkpoints. This keeps the clock time from embedded EXIF offsets while preserving the existing operation and checkpoint formats. Revisit previously shared local images once on upgrade to fill missing labels. For older remote snapshots, recover the time offline from the existing capture timestamp or creation timestamp in the device's local time zone. Preserve explicit labels, including a true midnight that came from the origin.

Verify projection of a newly received photo and upgrade of an already synchronized photo on the two MuMu guests. Repeat original file integrity, new note delivery, and the read receipt after reconnection.

### Follow-up device results

- Both Android 12 MuMu guests retained their pairing and albums after updating in place. Before restoring the test network, B displayed the previously synchronized photo at 15:57, matching A.
- A added a photo while disconnected. B received its album and photo after restoring the manual LAN connection, and both displayed the same import time.
- A then imported a 1219 × 883 JPEG with EXIF timestamp `00:00` and UTC+02:00 offset. Both guests preserved `00:00` with their system time zone set to UTC+08:00. The 44,530-byte original on B matched the test input byte for byte.
- During offline cold startup the home cover previously attempted to load the `sync://` reference as a file. The image provider now waits for the in-flight local couple-state load, then resolves the cached thumbnail or original before decoding. Unavailable media produces a placeholder and its dimensions are excluded from clock backdrop aspect-ratio measurements. With the forwarding rule removed, B displayed the cached cover and the verified midnight label.
- On the final Debug build, B wrote a note while disconnected. It appeared once on A after manual LAN reconnection. A's read receipt reached B. The temporary forwarding rule was removed afterward.
- Final source verification passed static analysis, all 976 Flutter tests, all 15 Android native suites, and both merged manifest checks at versionCode 3183. Two earlier timing checks exceeded their thresholds while other validation was running. The complete rerun used two Flutter test workers with the original thresholds.
- This run used two independent MuMu NAT guests and a temporary loopback-only forwarding rule. It verified authenticated transport and offline cache recovery. Physical phone hotspots, automatic discovery on a shared physical network, mixed-version devices, live cloud services, and signed release upgrades remain separate acceptance checks.

## 5188 independent review follow-up

Keep the 5188 candidate baseline and its archived APK intact. Apply only the three scoped repairs to the nominated worktree.

1. A device with a stored Cloud endpoint or authenticated Cloud history must start with outbound sync blocked until Cloud confirms current authorization for the same space and device. The cold-start check must tolerate an old snapshot, a successful read of an empty revocation marker, and a still-present stored Cloud session when the prior process died before any revocation-related write took effect. Pure LAN without Cloud configuration retains its existing authorization rules. A legacy Cloud endpoint without a current credential is still gated, since credential deletion may be the only durable result of a revocation. Preserve drafts, queues, and cached media. Exercise both positive confirmation and rejected or unavailable confirmation.
2. WebDAV authorization remains locked during local credential commit. After commit and channel adoption, the dialog shows that authorization is complete and that the user can stop waiting for pending sync. Closing the dialog at that point preserves the committed connection and avoids a delivery success claim. Test the control labels during the delayed post-commit sync path.
3. Validate SAF traversal at decoded path or document-ID component boundaries, including the storage-volume separator. Allow consecutive dots inside a legitimate file name. Preserve layered decoding and the forbidden provider and vault restrictions. Exercise both ordinary paths and traversal in the native suite.

Verify the red and green regression cases, Flutter analysis and tests, the affected native suites, Kotlin compilation, and merged manifests. Report the original 5188 artifact and local fixes separately. Physical ARM64 and live service results require corresponding evidence.
