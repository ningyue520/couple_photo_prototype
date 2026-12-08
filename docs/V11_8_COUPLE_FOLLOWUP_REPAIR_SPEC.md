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
