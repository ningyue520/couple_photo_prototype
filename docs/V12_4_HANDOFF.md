# V12.4 service handoff for Antigravity

Based on aef80b2. The UI A0 snapshot f91f8ba is a sibling of this branch. Integrate the verified service commits into the UI development tree before connecting real state. Keep existing UI file ownership. No final UI merge has been performed.

## H1 · A1

Use the existing CoupleLibraryBridge available in CoupleSyncCenterPage. Import lib/services/sync/couple_library_bridge.dart for the extensions. On explicit refresh call await bridge.refreshPhotoDelivery(photoIds). Discard results after a selection, pairing or visibility change. Null is inconclusive, including legacy peers, busy refreshes and timeouts. An empty map has no eligible results. Do not infer disk-full or unsupported capability from a timeout.

The map uses canonical photo IDs. Count fullySaved once per eligible photo. An originalAtMs with requiresMotion and no motionAtMs is partial. Keep the original authorized selection as denominator. Never count a missing key as success. Timestamps are the sender's time of observing proof. Historical evidence from bridge.photoDelivery(id, peerId: deviceId) cannot authorize deletion or certify current residency. It is scoped to the partner device, space, album, photo and component digest. Recheck on access changes. Never mark thumbnail or voice delivery using an original receipt.

Actual evidence requires the authenticated session, a scoped response from a compatible peer, current shared record, verified media bytes and acknowledged persistence. The existing LAN file query alone cannot satisfy a scoped request. Voice receipts, explicit unsupported-version diagnosis, a persisted batch manifest, motion-only push and a new local-file detail panel remain open. Do not show actions for absent signals.

## H2 · A2

Listen to the existing transferQueueListenable. A failed item with bridge.isRecoveredUpload(item.itemKey) can be continued via retryTransferQueueItem or stopped via await bridge.cancelRecoveredUpload(item.itemKey). Disable both while waiting. Refresh from the notifier. Cancellation applies only to held intents and never recalls delivered content. A queue restoration does not imply a reusable offset. A fresh encrypted representation starts again.

Recovery applies to started thumbnail and original uploads with a valid source digest and paired device scope present in a saved snapshot. It rechecks live visibility, source identity and transport before restarting. Legacy unscoped records retain previous behavior. Downloads, audio and motion do not gain new persistent queue entries. A sudden process kill before snapshot persistence can still lose the most recent intent.

## H3–H6 · A3, A5, A6, A7

- H3 uses [storage categories](V12_4_STORAGE.md). Display unknown as unknown. No new delete authorization.
- H4 uses [import results and triage](V12_4_IMPORT.md). Retry only known failures. Do not derive skipped duplicates from missing results.
- H5 and H6 use [favorites and private-copy checks](V12_4_FAVORITES.md). Keep the preview separate from permission to publish.
- A4 and A8 require merged screen tests, hardware measurements and accessibility interaction checks. No speculative cache or rendering thresholds were changed.
