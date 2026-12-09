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
- The separate MuMu NAT adapters could not establish automatic discovery. A physical hotspot, a signed release upgrade, and live WebDAV and cloud service connections require separate device or environment tests. The imported photo's visible time was 15:57 on A and 00:00 on B. The synchronized photo projection still falls back to 00:00 for a remote photo without an existing local time label.
