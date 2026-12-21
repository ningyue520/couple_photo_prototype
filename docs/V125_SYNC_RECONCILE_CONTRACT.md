# V12.5 Stage B1 — Minimal LAN Reconciliation Contract

## 1. Problem Statement

Before Stage B1 (`0037ae2`), `LanRealtimeTransport` tracked rejected realtime envelopes by exact serialized wire hash (`_wireKey`) up to 256 entries (`_inboundTrackingExhausted`). That mechanism left four gaps:

1. **New-identity filtered checkpoints cannot clear gaps**: `requestGapHistory()` sends `sync_hello`, and the peer replies with newly constructed `SyncOpType.checkpointCompacted` envelopes (`opId = cp_filtered_...`, new AEAD nonce/envelopeId). Their `_wireKey` never matches the original rejected envelopes, and `_inboundTrackingExhausted` has no recovery path.
2. **No chunk-completeness or session/round binding**: `part_10.dart` ignores `chunkIndex` and `chunkTotal` on `filteredCheckpointV1` envelopes, so partial delivery before mid-stream disconnect cannot be distinguished from complete reconciliation.
3. **No durable pending-reconcile state across background pause or process restart**: `_rejectedInbound` and `_inboundTrackingExhausted` live only in `LanRealtimeTransport` memory. `pauseTransportForBackground()` or cold restart silently erases the gap.
4. **Oversized single envelope (> 32 MiB) and activity replay edge cases**: `_ingestEnvelope` silently drops envelopes larger than 32 MiB without recording a gap, and `_recordActivity` can append duplicate activity entries for the same `opId` outside the 5-minute aggregator window.

## 2. Minimal Reconciliation Protocol (Backward Compatible, Zero Native FrameKind Change)

The protocol reuses existing `LanControlFrameGuard`-approved `sync_hello` and AEAD-authenticated `envelopes` (`checkpointCompacted`), requiring no new native `frameKind`.

### 2.1 Request (`sync_hello` optional field)
- When `requestGapHistory()` initiates reconciliation for an authorized online peer, it allocates a per-round `reconcileId` bound to `(spaceId, peerId, peerSessionEpoch, rejectionRevisionAtStart)` and sends:
  - `knownOpIds: []`
  - `stateDigest: null`
  - `supportsFilteredCheckpoint: true`
  - `reconcileId: "<safe-identifier>"`
- Sending `sync_hello` **never** clears a gap.

### 2.2 Response (AEAD-protected `checkpointCompacted` `SyncOp.payload`)
- When `_handleLanSyncHelloEvent` receives a non-null `event.reconcileId` from an authorized, non-revoked online peer:
  - **No silent 0-frame digest shortcut**: If `event.stateDigest == localDigest` and `event.reconcileId != null && event.supportsFilteredCheckpoint`, the sender still emits a 1-chunk confirmation checkpoint (`filteredCheckpointV1: {filteredSchemaVersion: 1}`, `chunkIndex: 0`, `chunkTotal: 1`, `reconcileAckId`, `reconcileBatchId`).
  - **All chunks echo the round**: Every chunk includes `reconcileAckId: event.reconcileId` and a single shared `reconcileBatchId` alongside `chunkIndex` and `chunkTotal`, and all chunks must pass `_fitsFilteredCheckpointBudget` + `SyncSecurityGuard.validateOp` **before** sending chunk 0.
  - **Oversized indivisible entity**: Preflight failure emits 0 frames and no `reconcileAckId`, keeping the receiver fail-closed (`hasInboundGap == true`).
- **Legacy peers**: Legacy senders ignore `reconcileId` and omit `reconcileAckId`. Their data is still merged normally by CRDT, but **never** clears a gap (no false completion).

### 2.3 Receiver Verification & Durable Two-Step Commit
1. A chunk is accepted for round progress only if:
   - The envelope passed AEAD verification, membership/revocation checks, `SyncSecurityGuard`, `mergeFilteredSnapshot`, and synchronous projection dispatch without error (`!authFailed && blocked == 0`).
   - `senderDeviceId` matches an active connected authorized peer.
   - `reconcileAckId == activeRound.reconcileId`.
   - `activeRound.peerSessionEpoch == currentPeerSessionEpoch[senderDeviceId]` (disconnecting invalidates in-flight partial rounds).
   - `activeRound.revisionAtStart == currentRejectionRevision` (any new overflow/rejection during the round invalidates the stale round).
   - `reconcileBatchId` and `chunkTotal` match the round's locked batch, and `0 <= chunkIndex < chunkTotal <= 1024`.
2. When `receivedChunks.length == chunkTotal`, the peer round transitions to `completedAwaitingPersist = true` (gap is still **not** cleared).
3. `commitInboundReplays` clears a peer's gaps only after:
   - `_ensureRemoteProjectionsPersisted()` succeeds,
   - `flushChanges()` persists the merged snapshot to disk in the same session,
   - `_rejectionRevision` has not advanced during persistence.
4. Exhausted / all-peer gaps (`_inboundTrackingExhausted` / `pendingLanReconcileAll`) clear only after every currently authorized non-revoked peer has completed a verified round at the current revision and persisted.
5. `CoupleSpaceStore` persists compact `pendingLanReconcilePeers` and `pendingLanReconcileAll` in its snapshot. On transport reconnect / cold restart, the store seeds the new `LanRealtimeTransport` with pending gaps so gaps survive `pauseTransportForBackground()` and process termination. Revoked devices are pruned from pending peers so revocation never deadlocks convergence.
6. `_deriveHealthyStatus()` returns `CoupleSyncStatus.pendingOfflineQueue` whenever a pending LAN reconcile gap exists.
7. `_recordActivity()` deduplicates by non-empty `opId` to guarantee zero duplicate activity side effects across replays.
8. **Auto-reconcile two-step atomic commit (B-Verification)**: `_flushChangesSerialLoop()` captures ready reconcile commit tokens (`captureReadyReconcileCommit`) before snapshot write and atomically applies them (`applyCapturedReconcileCommit`) after `saveCoupleSpaceSnapshot` succeeds in the same session and revision, followed by a follow-up flush to persist cleared `pendingLanReconcilePeers`. Both automatic background reconciliation and manual `syncNow()` share this single commit path.
9. **Fail-closed FIFO eviction & projection failure gap tracking (B-Verification)**: `_ingestEnvelope()` records an inbound gap and notifies `CoupleSpaceStore` (`onInboundGapRecorded`) whenever an unprocessed buffered envelope is evicted by either the 256-envelope limit or the 32 MiB cumulative budget, or when a single envelope exceeds 32 MiB. Real-time projection exceptions also record an inbound gap instead of silently swallowing the failure. `requestGapHistory()` skips overwriting a peer round already in `completedAwaitingPersist` at the current revision and session epoch.
