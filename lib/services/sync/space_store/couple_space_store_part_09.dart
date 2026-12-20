part of '../couple_space_store.dart';

extension CoupleSpaceStorePart09 on CoupleSpaceStore {
  /// 对同键可合并操作执行无损语义合并（older.hlc <= newer.hlc），严格对齐 `CoupleSyncMergeEngine` 代数律：
  /// - `photoUpsert`：`takenAtMs`/`createdAtMs` 取非零最小值、`fileSizeBytes` 取最大值、
  ///   `sha256`/`thumbBlobHash`/`originalBlobHash` 取非空字典序最小，文本 LWW 字段非空覆盖、空继承；
  /// - `bucketPerspectiveUpsert`（仅无 linkedPhotoId）：仅 `completed == true` 参与 `completedAtMs` 比较，
  ///   `newerNote.isNotEmpty || newerMood.isNotEmpty` 整组采纳 `newer` 的 `(note, moodTag)`，同为空才继承 `older`。
  SyncOp _mergeCoalescedOp(SyncOp older, SyncOp newer) {
    if (newer.type == SyncOpType.photoUpsert) {
      final merged = Map<String, Object?>.from(older.payload);
      final olderTaken = (older.payload['takenAtMs'] as num?)?.toInt() ?? 0;
      final newerTaken = (newer.payload['takenAtMs'] as num?)?.toInt() ?? 0;
      final olderCreated =
          (older.payload['createdAtMs'] as num?)?.toInt() ??
          older.hlc.physicalMs;
      final newerCreated =
          (newer.payload['createdAtMs'] as num?)?.toInt() ??
          newer.hlc.physicalMs;
      final olderSize = (older.payload['fileSizeBytes'] as num?)?.toInt() ?? 0;
      final newerSize = (newer.payload['fileSizeBytes'] as num?)?.toInt() ?? 0;
      final olderSha =
          (older.payload['sha256'] as String?)?.trim().toLowerCase() ?? '';
      final newerSha =
          (newer.payload['sha256'] as String?)?.trim().toLowerCase() ?? '';
      final olderThumb =
          (older.payload['thumbBlobHash'] as String?)?.trim() ?? '';
      final newerThumb =
          (newer.payload['thumbBlobHash'] as String?)?.trim() ?? '';
      final olderOrig =
          (older.payload['originalBlobHash'] as String?)?.trim() ?? '';
      final newerOrig =
          (newer.payload['originalBlobHash'] as String?)?.trim() ?? '';
      final olderThumbEpoch =
          (older.payload['thumbBlobEpoch'] as num?)?.toInt() ?? 0;
      final newerThumbEpoch =
          (newer.payload['thumbBlobEpoch'] as num?)?.toInt() ?? 0;
      final olderOrigEpoch =
          (older.payload['originalBlobEpoch'] as num?)?.toInt() ?? 0;
      final newerOrigEpoch =
          (newer.payload['originalBlobEpoch'] as num?)?.toInt() ?? 0;
      final olderInvalidThumb = CoupleSpaceStore._parsePayloadStringSet(
        older.payload['replacesThumbBlobHash'],
      );
      final newerInvalidThumb = CoupleSpaceStore._parsePayloadStringSet(
        newer.payload['replacesThumbBlobHash'],
      );
      final olderInvalidOrig = CoupleSpaceStore._parsePayloadStringSet(
        older.payload['replacesOriginalBlobHash'],
      );
      final newerInvalidOrig = CoupleSpaceStore._parsePayloadStringSet(
        newer.payload['replacesOriginalBlobHash'],
      );

      const algebraFields = <String>{
        'takenAtMs',
        'createdAtMs',
        'fileSizeBytes',
        'sha256',
        'thumbBlobHash',
        'originalBlobHash',
        'thumbBlobEpoch',
        'originalBlobEpoch',
        'replacesThumbBlobHash',
        'replacesOriginalBlobHash',
      };
      for (final entry in newer.payload.entries) {
        final key = entry.key;
        if (algebraFields.contains(key)) continue;
        final val = entry.value;
        if (val == null) continue;
        if (val is String && val.trim().isEmpty) {
          final prev = merged[key];
          if (prev is String && prev.trim().isNotEmpty) {
            continue;
          }
        }
        if (val is num && val <= 0) {
          final prev = merged[key];
          if (prev is num && prev > 0) {
            continue;
          }
        }
        merged[key] = val;
      }

      if (older.payload.containsKey('takenAtMs') ||
          newer.payload.containsKey('takenAtMs')) {
        merged['takenAtMs'] = CoupleSpaceStore._coalesceMinNonZero(
          olderTaken,
          newerTaken,
        );
      }
      merged['createdAtMs'] = CoupleSpaceStore._coalesceMinNonZero(
        olderCreated,
        newerCreated,
      );
      if (older.payload.containsKey('fileSizeBytes') ||
          newer.payload.containsKey('fileSizeBytes')) {
        merged['fileSizeBytes'] = newerSize > olderSize ? newerSize : olderSize;
      }
      final mergedSha = CoupleSpaceStore._coalesceMinNonEmptyString(
        olderSha,
        newerSha,
      );
      if (mergedSha.isNotEmpty ||
          older.payload.containsKey('sha256') ||
          newer.payload.containsKey('sha256')) {
        merged['sha256'] = mergedSha;
      }

      final mergedThumb = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
        existingHash: olderThumb,
        existingEpoch: olderThumbEpoch,
        incomingHash: newerThumb,
        incomingEpoch: newerThumbEpoch,
        existingInvalidated: olderInvalidThumb,
        incomingInvalidated: newerInvalidThumb,
      );
      if (mergedThumb.hash.isNotEmpty ||
          older.payload.containsKey('thumbBlobHash') ||
          newer.payload.containsKey('thumbBlobHash')) {
        merged['thumbBlobHash'] = mergedThumb.hash;
      }
      if (mergedThumb.epoch > 0) {
        merged['thumbBlobEpoch'] = mergedThumb.epoch;
      } else {
        merged.remove('thumbBlobEpoch');
      }
      if (mergedThumb.invalidatedHashes.isNotEmpty) {
        final sortedInvalidThumb = mergedThumb.invalidatedHashes.toList()
          ..sort();
        merged['replacesThumbBlobHash'] = sortedInvalidThumb.length == 1
            ? sortedInvalidThumb.single
            : sortedInvalidThumb;
      } else {
        merged.remove('replacesThumbBlobHash');
      }

      final mergedOrig = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
        existingHash: olderOrig,
        existingEpoch: olderOrigEpoch,
        incomingHash: newerOrig,
        incomingEpoch: newerOrigEpoch,
        existingInvalidated: olderInvalidOrig,
        incomingInvalidated: newerInvalidOrig,
      );
      if (mergedOrig.hash.isNotEmpty ||
          older.payload.containsKey('originalBlobHash') ||
          newer.payload.containsKey('originalBlobHash')) {
        merged['originalBlobHash'] = mergedOrig.hash;
      }
      if (mergedOrig.epoch > 0) {
        merged['originalBlobEpoch'] = mergedOrig.epoch;
      } else {
        merged.remove('originalBlobEpoch');
      }
      if (mergedOrig.invalidatedHashes.isNotEmpty) {
        final sortedInvalidOrig = mergedOrig.invalidatedHashes.toList()..sort();
        merged['replacesOriginalBlobHash'] = sortedInvalidOrig.length == 1
            ? sortedInvalidOrig.single
            : sortedInvalidOrig;
      } else {
        merged.remove('replacesOriginalBlobHash');
      }

      return SyncOp(
        protocolVersion: newer.protocolVersion,
        opId: newer.opId,
        spaceId: newer.spaceId,
        authorMemberId: newer.authorMemberId,
        deviceId: newer.deviceId,
        hlc: newer.hlc,
        type: newer.type,
        rawType: newer.rawType,
        entityId: newer.entityId,
        layer: newer.layer,
        payload: Map<String, Object?>.unmodifiable(merged),
        unknownFields: newer.unknownFields,
      );
    }

    if (newer.type == SyncOpType.bucketPerspectiveUpsert) {
      final merged = Map<String, Object?>.from(older.payload);
      final newerNote = (newer.payload['note'] as String?) ?? '';
      final newerMood = (newer.payload['moodTag'] as String?) ?? '';
      if (newerNote.isNotEmpty || newerMood.isNotEmpty) {
        merged['note'] = newerNote;
        merged['moodTag'] = newerMood;
        final newerNoteAt = (newer.payload['noteUpdatedAtMs'] as num?)?.toInt();
        merged['noteUpdatedAtMs'] = (newerNoteAt != null && newerNoteAt > 0)
            ? newerNoteAt
            : newer.hlc.physicalMs;
      } else {
        if (!merged.containsKey('note')) {
          merged['note'] = newer.payload['note'] ?? '';
        }
        if (!merged.containsKey('moodTag')) {
          merged['moodTag'] = newer.payload['moodTag'] ?? '';
        }
        final olderNote = (older.payload['note'] as String?) ?? '';
        final olderMood = (older.payload['moodTag'] as String?) ?? '';
        if (olderNote.isNotEmpty || olderMood.isNotEmpty) {
          final olderNoteAt = (older.payload['noteUpdatedAtMs'] as num?)
              ?.toInt();
          merged['noteUpdatedAtMs'] = (olderNoteAt != null && olderNoteAt > 0)
              ? olderNoteAt
              : older.hlc.physicalMs;
        } else {
          merged.remove('noteUpdatedAtMs');
        }
      }
      final olderCompleted = older.payload['completed'] == true;
      final newerCompleted = newer.payload['completed'] == true;
      merged['completed'] = olderCompleted || newerCompleted;
      final olderAt = olderCompleted
          ? ((older.payload['completedAtMs'] as num?)?.toInt() ??
                older.hlc.physicalMs)
          : 0;
      final newerAt = newerCompleted
          ? ((newer.payload['completedAtMs'] as num?)?.toInt() ??
                newer.hlc.physicalMs)
          : 0;
      if (olderAt > 0 && newerAt > 0) {
        merged['completedAtMs'] = olderAt < newerAt ? olderAt : newerAt;
      } else if (newerAt > 0) {
        merged['completedAtMs'] = newerAt;
      } else if (olderAt > 0) {
        merged['completedAtMs'] = olderAt;
      } else {
        merged.remove('completedAtMs');
      }
      merged['linkedPhotoId'] = '';
      return SyncOp(
        protocolVersion: newer.protocolVersion,
        opId: newer.opId,
        spaceId: newer.spaceId,
        authorMemberId: newer.authorMemberId,
        deviceId: newer.deviceId,
        hlc: newer.hlc,
        type: newer.type,
        rawType: newer.rawType,
        entityId: newer.entityId,
        layer: newer.layer,
        payload: Map<String, Object?>.unmodifiable(merged),
        unknownFields: newer.unknownFields,
      );
    }

    return newer;
  }

  /// 向指定队列按语义键执行 LWW 幂等合并入队（同键按 HLC 升序执行语义合并，杜绝离线重复膨胀与元数据丢失）。
  void _enqueueCoalescedOp(List<SyncOp> queue, SyncOp op) {
    if (queue.any((existing) => existing.opId == op.opId)) {
      return;
    }
    final key = _outboundCoalesceKey(op);
    if (key == null) {
      queue.add(op);
      return;
    }

    final matched = <SyncOp>[];
    final removeIndices = <int>[];
    for (var i = 0; i < queue.length; i++) {
      final existing = queue[i];
      if (_outboundCoalesceKey(existing) == key) {
        matched.add(existing);
        removeIndices.add(i);
      }
    }
    if (matched.isEmpty) {
      queue.add(op);
      return;
    }
    matched.add(op);
    matched.sort((a, b) => a.hlc.compareTo(b.hlc));
    var merged = matched.first;
    for (var i = 1; i < matched.length; i++) {
      merged = _mergeCoalescedOp(merged, matched[i]);
    }
    for (var i = removeIndices.length - 1; i >= 0; i--) {
      queue.removeAt(removeIndices[i]);
    }
    queue.add(merged);
  }

  /// 冷启动或恢复快照后对历史待同步队列执行一次性 LWW 语义瘦身去重。
  void _coalescePendingOutboundQueue() {
    if (_pendingOutboundOps.length <= 1) return;
    final original = List<SyncOp>.of(_pendingOutboundOps);
    _pendingOutboundOps.clear();
    for (final op in original) {
      _enqueueCoalescedOp(_pendingOutboundOps, op);
    }
  }

  void _enqueueOutboundIfPaired(SyncOp op) {
    if (!isPaired) {
      // 单人未配对态 0 外联，也不积压伴侣同步队列。
      return;
    }

    if (op.layer == SpaceIsolationLayer.personal) {
      _enqueueCoalescedOp(_personalLayerOps, op);
      _trimPersonalLayerOps();
      return;
    }

    final albumId = CoupleSpaceStore._extractAlbumIdFromOp(op);
    final albumMeta = albumId.isNotEmpty ? _mergeEngine.albums[albumId] : null;
    if (op.type != SyncOpType.albumSurpriseReveal &&
        (op.layer == SpaceIsolationLayer.surpriseDraft ||
            (albumMeta != null && albumMeta.isSealedSurprise))) {
      final bucket = _heldSurpriseDraftOps.putIfAbsent(
        albumId,
        () => <SyncOp>[],
      );
      _enqueueCoalescedOp(bucket, op);
      return;
    }

    if (SyncSecurityGuard.canDeliverToPartner(
      op,
      albumMetas: _mergeEngine.albums,
    )) {
      _enqueueCoalescedOp(_pendingOutboundOps, op);
      _recordSharedOpArchive(op);
    }
  }

  void _recordSharedOpArchive(SyncOp op) {
    _enqueueCoalescedOp(_sharedOpArchive, op);
    if (_sharedOpArchive.length > CoupleSpaceStore._maxSharedOpArchiveEntries) {
      _sharedOpArchive.removeRange(
        0,
        _sharedOpArchive.length - CoupleSpaceStore._maxSharedOpArchiveEntries,
      );
    }
  }

  void _handleLanPeerConnectionEvent(
    LanRealtimeTransport transport,
    LanPeerConnectionEvent event,
  ) {
    if (_disposed || !isPaired || !identical(_transport, transport)) return;
    if (event.connected) {
      _outboundFlushConsecutiveFailures = 0;
      _outboundFlushBackoffUntilMs = 0;
      _lastTransportDiagnosticError = null;
      if (_attentionReason != null &&
          _unverifiedRemoteUnbindSignal == null &&
          !_orphanNativeLockDetected) {
        _attentionReason = null;
      }
      _setPartnerOnlineState(true, peerId: event.peerId, notify: false);
      _space = _space.copyWith(syncStatus: _deriveHealthyStatus());
      _notify();
      unawaited(_flushOutboundSerialized(ignoreBackoff: true));
      if (hasPendingLanReconcile) {
        _requestMissingHistory(transport);
      } else {
        unawaited(
          transport.sendSyncHello(
            knownOpIds: _mergeEngine.appliedOpIds,
            targetPeerId: event.peerId,
            stateDigest: _mergeEngine.computeDeterministicDigest(),
            supportsFilteredCheckpoint: true,
          ),
        );
      }
      onRequestBackfill?.call();
    } else {
      final stillHasAny = transport.hasConnectedPeer;
      _setPartnerOnlineState(
        stillHasAny,
        peerId: stillHasAny ? event.peerId : null,
        notify: false,
      );
      _space = _space.copyWith(syncStatus: _deriveHealthyStatus());
      _notify();
    }
  }

  /// 兼容旧签名转发至 [LanSyncHelloEvent] 处理器（不重复绑定两个回调避免双发）。
  Future<void> _handleLanPeerSyncHello(
    String peerId,
    Set<String> peerKnownOpIds,
  ) {
    return _handleLanSyncHelloEvent(
      LanSyncHelloEvent(
        peerId: peerId,
        knownOpIds: peerKnownOpIds,
        supportsFilteredCheckpoint: false,
        receivedAtMs: _nowMsProvider(),
      ),
    );
  }

  /// R8：处理对端 LAN `sync_hello` 互拉与能力协商事件：
  /// - 严格校验 peerId 归属合法成员且未吊销；
  /// - `stateDigest` 与本机一致时零字节短路跳过；
  /// - 新版本对端下发安全分片的加密 `filteredCheckpointV1`（完整持久化状态）；
  /// - 老版本对端执行无 `_sharedOpArchive.isEmpty` 短路的增强全实体合成补推。
  Future<void> _handleLanSyncHelloEvent(LanSyncHelloEvent event) async {
    if (_disposed || !isPaired) return;
    final transport = _transport;
    if (transport is! LanRealtimeTransport || !transport.hasConnectedPeer) {
      return;
    }
    final cleanPeerId = event.peerId.trim();
    if (cleanPeerId == _myDeviceId ||
        !transport.connectedPeerIds.contains(cleanPeerId)) {
      return;
    }
    if (_mergeEngine.isDeviceRevoked(cleanPeerId) ||
        _blockedReplayDeviceIds.contains(cleanPeerId)) {
      return;
    }

    final partner = _space.partner;
    if (partner == null) return;

    final isSameMemberDevice =
        (_space.me?.devices.any((d) => d.deviceId == cleanPeerId) ?? false) ||
        _mergeEngine
            .devicesForMember(_myMemberId)
            .any((d) => d.deviceId == cleanPeerId);
    final localDigest = _mergeEngine.computeDeterministicDigest();
    final cleanReconcileId = event.reconcileId?.trim();
    final hasReconcileRequest =
        cleanReconcileId != null && cleanReconcileId.isNotEmpty;
    final spaceId = _space.spaceId;
    final sessionGen = _transportSessionGeneration;
    bool canSend() =>
        _isCurrentSyncSession(spaceId, transport, sessionGen) &&
        transport.connectedPeerIds.contains(cleanPeerId) &&
        !_mergeEngine.isDeviceRevoked(cleanPeerId) &&
        !_blockedReplayDeviceIds.contains(cleanPeerId);

    if (event.stateDigest != null &&
        event.stateDigest!.trim().isNotEmpty &&
        event.stateDigest!.trim() == localDigest) {
      if (!hasReconcileRequest || !event.supportsFilteredCheckpoint) {
        return;
      }
      final now = _nowMsProvider();
      final batchId = 'rcb_${_myDeviceId}_${now}_${++_localSeq}';
      final confirmOp = SyncOp(
        opId: 'cp_filtered_${_myDeviceId}_${now}_${++_localSeq}',
        spaceId: spaceId,
        authorMemberId: _myMemberId,
        deviceId: _myDeviceId,
        hlc: _hlcClock.nextLocal(),
        type: SyncOpType.checkpointCompacted,
        entityId: spaceId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'filteredCheckpointV1': const <String, Object?>{
            'filteredSchemaVersion': 1,
          },
          'chunkIndex': 0,
          'chunkTotal': 1,
          'reconcileAckId': cleanReconcileId,
          'reconcileBatchId': batchId,
        },
      );
      if (SyncSecurityGuard.validateOp(confirmOp).isAllowed && canSend()) {
        await _sendLanHistoryBatch(transport, cleanPeerId, [
          confirmOp,
        ], canSend);
      }
      return;
    }

    final filtered = _mergeEngine.exportFilteredSnapshotForPeer(
      isSameMemberDevice: isSameMemberDevice,
      myMemberId: _myMemberId,
    );
    if (event.supportsFilteredCheckpoint) {
      final chunks = CoupleSpaceStore._splitFilteredSnapshotChunks(filtered);
      // Validate the complete batch before publishing a prefix that cannot finish.
      final prepared = <SyncOp>[];
      final now = _nowMsProvider();
      final batchId = hasReconcileRequest
          ? 'rcb_${_myDeviceId}_${now}_${++_localSeq}'
          : null;
      for (var i = 0; i < chunks.length; i++) {
        if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) return;
        final chunkOp = SyncOp(
          opId: 'cp_filtered_${_myDeviceId}_${now}_${++_localSeq}',
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.checkpointCompacted,
          entityId: spaceId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'filteredCheckpointV1': chunks[i],
            'chunkIndex': i,
            'chunkTotal': chunks.length,
            if (hasReconcileRequest) 'reconcileAckId': cleanReconcileId,
            'reconcileBatchId': ?batchId,
          },
        );
        if (!CoupleSpaceStore._fitsFilteredCheckpointBudget(chunks[i]) ||
            !SyncSecurityGuard.validateOp(chunkOp).isAllowed) {
          if (canSend()) _setAttention('局域网历史补传未完成：部分历史记录超出同步限制');
          return;
        }
        prepared.add(chunkOp);
      }
      for (final chunkOp in prepared) {
        if (!canSend()) return;
        if (!await _sendLanHistoryBatch(transport, cleanPeerId, [
          chunkOp,
        ], canSend)) {
          return;
        }
      }
      return;
    }

    // 兼容老版本对端：先发 archive 差集，再无条件按合并引擎完整持久化状态合成幂等全实体补推。
    final peerKnownOpIds = event.knownOpIds;
    final filteredJson = await SyncWorkerIsolate.instance.encodeJson(filtered);
    final historyRevision = SyncCryptoHelper.digestHex(filteredJson);
    String legacyReplayId(String kind, String entityId) {
      // A changed checkpoint must be eligible for replay after the old ID
      // was acknowledged. Hash the ID to stay within legacy frame limits.
      final stamp = SyncCryptoHelper.digestHex(
        '$kind|$_myDeviceId|$entityId|$historyRevision',
      );
      return 'sync_hello_${kind}_$stamp';
    }

    final opsToSend = <SyncOp>[];
    final queuedOpIds = <String>{};

    void tryEnqueue(SyncOp op) {
      if (peerKnownOpIds.contains(op.opId) || !queuedOpIds.add(op.opId)) {
        return;
      }
      final deliverable = isSameMemberDevice
          ? SyncSecurityGuard.canDeliverToOwnDevice(op)
          : SyncSecurityGuard.canDeliverToPartner(
              op,
              albumMetas: _mergeEngine.albums,
            );
      if (deliverable) {
        opsToSend.add(op);
      }
    }

    for (final op in _sharedOpArchive) {
      tryEnqueue(op);
    }

    final allowedAlbumIds = <String>{};
    for (final meta in _mergeEngine.albums.values) {
      if (meta.layer != SpaceIsolationLayer.shared || meta.isSealedSurprise) {
        continue;
      }
      allowedAlbumIds.add(meta.albumId);
      final synthId = legacyReplayId('album', meta.albumId);
      tryEnqueue(
        SyncOp(
          opId: synthId,
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.albumMetaUpdate,
          entityId: meta.albumId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'albumId': meta.albumId,
            'title': meta.title,
            'collabMode': meta.collabMode.storageValue,
            'layer': meta.layer.storageValue,
            'curatorMemberId': meta.curatorMemberId,
            'isSurpriseRevealed': meta.isSurpriseRevealed,
            'surpriseTeaserTitle': meta.surpriseTeaserTitle,
          },
        ),
      );
    }

    final allowedPhotoIds = <String>{};
    for (final photo in _mergeEngine.photos.values) {
      if (photo.layer != SpaceIsolationLayer.shared) {
        continue;
      }
      final albumMeta = _mergeEngine.albums[photo.albumId];
      if (albumMeta != null && !allowedAlbumIds.contains(photo.albumId)) {
        continue;
      }
      allowedPhotoIds.add(photo.photoId);
      final thumbEpoch = _mergeEngine.thumbBlobEpochFor(photo.photoId);
      final origEpoch = _mergeEngine.originalBlobEpochFor(photo.photoId);
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('photo', photo.photoId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.photoUpsert,
          entityId: photo.photoId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'albumId': photo.albumId,
            'sha256': photo.sha256,
            'caption': photo.caption,
            if (photo.editFields.isNotEmpty) 'editFields': photo.editFields,
            'location': photo.location,
            'dateLabel': photo.dateLabel,
            if (photo.timeLabel.isNotEmpty) 'timeLabel': photo.timeLabel,
            'weatherTag': photo.weatherTag,
            'orderKey': photo.orderKey,
            'takenAtMs': photo.takenAtMs,
            'createdAtMs': photo.createdAtMs,
            'thumbBlobHash': photo.thumbBlobHash,
            'originalBlobHash': photo.originalBlobHash,
            if (thumbEpoch > 0) 'thumbBlobEpoch': thumbEpoch,
            if (origEpoch > 0) 'originalBlobEpoch': origEpoch,
            'fileSizeBytes': photo.fileSizeBytes,
          ...photo.motionPayload,
          },
        ),
      );
      if (photo.isTrashed) {
        final trashEntry = _mergeEngine.trashBin[photo.photoId];
        tryEnqueue(
          SyncOp(
            opId: legacyReplayId('trash', photo.photoId),
            spaceId: spaceId,
            authorMemberId: _myMemberId,
            deviceId: _myDeviceId,
            hlc: _hlcClock.nextLocal(),
            type: SyncOpType.photoSoftTrash,
            entityId: photo.photoId,
            layer: SpaceIsolationLayer.shared,
            payload: <String, Object?>{
              'albumId': photo.albumId,
              'confirmedByBoth': true,
              'reason': trashEntry?.reason ?? '',
            },
          ),
        );
      }
      if (photo.likedByMemberIds.contains(_myMemberId)) {
        tryEnqueue(
          SyncOp(
            opId: legacyReplayId('heart', photo.photoId),
            spaceId: spaceId,
            authorMemberId: _myMemberId,
            deviceId: _myDeviceId,
            hlc: _hlcClock.nextLocal(),
            type: SyncOpType.dualHeartToggle,
            entityId: photo.photoId,
            layer: SpaceIsolationLayer.shared,
            payload: <String, Object?>{
              'albumId': photo.albumId,
              'memberId': _myMemberId,
              'liked': true,
            },
          ),
        );
      }
    }

    for (final diary in _mergeEngine.allDiaryEntries) {
      if (diary.authorMemberId != _myMemberId) continue;
      final diaryLayer =
          _mergeEngine.diaryLayerById(diary.entryId) ??
          SpaceIsolationLayer.shared;
      if (diaryLayer != SpaceIsolationLayer.shared) continue;
      final canonicalPhotoId = _mergeEngine.resolveCanonicalPhotoId(
        diary.photoId,
      );
      if (_mergeEngine.photos.containsKey(canonicalPhotoId) &&
          !allowedPhotoIds.contains(canonicalPhotoId)) {
        continue;
      }
      final albumId = _mergeEngine.photos[canonicalPhotoId]?.albumId ?? '';
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('diary', diary.entryId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.diaryAppend,
          entityId: diary.entryId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'albumId': albumId,
            'photoId': canonicalPhotoId,
            'createdAtMs': diary.createdAtMs,
            'text': diary.text,
            if (diary.widgetDelivery) 'widgetDelivery': true,
            'voiceBlobHash': diary.voiceBlobHash,
            if (diary.voiceCipherSha256.isNotEmpty)
              'voiceCipherSha256': diary.voiceCipherSha256,
            'voiceDurationMs': diary.voiceDurationMs,
            'waveformBars': diary.waveformBars,
          },
        ),
      );
    }

    for (final pin in _mergeEngine.pinNotes.values) {
      if (pin.isDeleted || pin.authorMemberId != _myMemberId) continue;
      final canonicalPhotoId = _mergeEngine.resolveCanonicalPhotoId(
        pin.photoId,
      );
      if (_mergeEngine.photos.containsKey(canonicalPhotoId) &&
          !allowedPhotoIds.contains(canonicalPhotoId)) {
        continue;
      }
      final albumId = _mergeEngine.photos[canonicalPhotoId]?.albumId ?? '';
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('pin', pin.noteId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.pinNoteUpsert,
          entityId: pin.noteId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'albumId': albumId,
            'photoId': canonicalPhotoId,
            'normalizedX': pin.clampedX,
            'normalizedY': pin.clampedY,
            'text': pin.text,
            'colorTag': pin.colorTag,
            'createdAtMs': pin.createdAtMs,
          },
        ),
      );
    }

    for (final bucket in _mergeEngine.bucketRecords.values) {
      final myNote = bucket.notesByMember[_myMemberId];
      final completedByMe = bucket.completedByMemberIds.contains(_myMemberId);
      if (myNote == null && !completedByMe) continue;
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('bucket', bucket.bucketItemId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.bucketPerspectiveUpsert,
          entityId: bucket.bucketItemId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'note': myNote?.note ?? '',
            'moodTag': myNote?.moodTag ?? '',
            'completed': completedByMe,
            'completedAtMs':
                bucket.completedAtMs ?? myNote?.updatedAtMs ?? _nowMsProvider(),
            'linkedPhotoId': bucket.linkedPhotoIds.isNotEmpty
                ? bucket.linkedPhotoIds.first
                : '',
          },
        ),
      );
    }

    for (final cap in _mergeEngine.capsules.values) {
      if (cap.senderMemberId != _myMemberId) continue;
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('capsule', cap.capsuleId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.capsuleDeliver,
          entityId: cap.capsuleId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'title': cap.title,
            'unlockAtMs': cap.unlockAtMs,
            'createdAtMs': cap.createdAtMs,
            'sealedCiphertextB64': cap.sealedCiphertextB64,
          },
        ),
      );
    }

    final annivs = _mergeEngine.anniversariesSnapshot;
    final primaryAnniv = _mergeEngine.primaryAnniversaryDateSnapshot;
    if (annivs.isNotEmpty ||
        (primaryAnniv != null && primaryAnniv.isNotEmpty)) {
      tryEnqueue(
        SyncOp(
          opId: legacyReplayId('anniversaries', spaceId),
          spaceId: spaceId,
          authorMemberId: _myMemberId,
          deviceId: _myDeviceId,
          hlc: _hlcClock.nextLocal(),
          type: SyncOpType.spaceMetaUpdate,
          entityId: spaceId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            if (annivs.isNotEmpty) 'anniversaries': annivs,
            if (primaryAnniv != null && primaryAnniv.isNotEmpty)
              'primaryAnniversaryDate': primaryAnniv,
          },
        ),
      );
    }

    if (opsToSend.isEmpty) return;

    const batchSize = 50;
    for (var i = 0; i < opsToSend.length; i += batchSize) {
      if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) return;
      final end = (i + batchSize < opsToSend.length)
          ? i + batchSize
          : opsToSend.length;
      final slice = opsToSend.sublist(i, end);
      if (!await _sendLanHistoryBatch(transport, cleanPeerId, slice, canSend)) {
        return;
      }
    }
  }

  Future<bool> _sendLanHistoryBatch(
    LanRealtimeTransport transport,
    String peerId,
    List<SyncOp> batch,
    bool Function() canSend,
  ) async {
    if (!canSend()) return false;
    try {
      final envelope = await _sealEnvelope(batch);
      for (var attempt = 0; attempt < 3 && canSend(); attempt++) {
        final result = await transport.pushEnvelopes([
          envelope,
        ], targetPeerId: peerId);
        if (result.accepted && result.acceptedCount == 1) return true;
        if (attempt < 2 && canSend()) {
          await Future<void>.delayed(
            Duration(milliseconds: 200 * (attempt + 1)),
          );
        }
      }
    } catch (_) {
      // Keep the existing history available for the next exchange.
    }
    if (canSend()) _setAttention('局域网历史补传未完成，请重新连线后重试');
    return false;
  }

  void _setPartnerOnlineState(
    bool online, {
    String? peerId,
    bool notify = true,
  }) {
    final partner = _space.partner;
    if (partner == null) return;
    final cleanPeerId = peerId?.trim() ?? '';
    final now = _nowMsProvider();
    var changed = false;
    final updatedDevices = partner.devices
        .map((d) {
          final matchesTarget =
              cleanPeerId.isEmpty ||
              d.deviceId == cleanPeerId ||
              partner.devices.length == 1;
          if (!matchesTarget) return d;
          if (d.isOnline == online && (!online || d.lastSeenAtMs >= now)) {
            return d;
          }
          changed = true;
          return d.copyWith(
            isOnline: online,
            lastSeenAtMs: online ? now : d.lastSeenAtMs,
          );
        })
        .toList(growable: false);
    if (!changed) return;
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == partner.memberId
              ? m.copyWith(devices: updatedDevices)
              : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    if (notify) {
      _notify();
    }
  }

  Future<void> _tryImmediateFlush() async {
    if (!isPaired || _pendingOutboundOps.isEmpty) return;
    final transport = _transport;
    if (transport == null || !transport.connectionState.isReadyForTransfer) {
      _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      return;
    }
    await _flushOutboundSerialized();
  }

  /// 串行防重入出站队列冲刷：按分批 `sentOpIds` 精准清除已确认送达的操作，
  /// 结合指数退避冷却与错误短路，彻底杜绝并发重试雪崩与单批超大被 413 永久卡死。
  Future<({int pushed, int blocked, String? error})> _flushOutboundSerialized({
    bool ignoreBackoff = false,
    bool retriedAfterInFlight = false,
  }) {
    if (!isPaired) {
      return Future<({int pushed, int blocked, String? error})>.value((
        pushed: 0,
        blocked: 0,
        error: 'solo_offline_zero_network',
      ));
    }
    if (isOutboundSyncBlocked) {
      return Future<({int pushed, int blocked, String? error})>.value((
        pushed: 0,
        blocked: 0,
        error: isCurrentDeviceRevoked
            ? 'device_revoked'
            : 'authorization_unverified',
      ));
    }
    if (ignoreBackoff) {
      _outboundFlushConsecutiveFailures = 0;
      _outboundFlushBackoffUntilMs = 0;
    } else if (_outboundFlushBackoffUntilMs > _nowMsProvider()) {
      if (isPaired && _pendingOutboundOps.isNotEmpty) {
        _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      }
      return Future<({int pushed, int blocked, String? error})>.value((
        pushed: 0,
        blocked: 0,
        error: 'outbound_backoff_active',
      ));
    }

    final inFlight = _outboundFlushInFlight;
    if (inFlight != null) {
      final spaceId = _space.spaceId;
      final originalTransport = _transport;
      return inFlight.then((prevResult) {
        if (originalTransport == null ||
            !_isCurrentSyncContext(spaceId, originalTransport)) {
          return (pushed: 0, blocked: 0, error: 'sync_context_changed');
        }
        final transport = _transport;
        final canTransferNow =
            isPaired &&
            _pendingOutboundOps.isNotEmpty &&
            transport != null &&
            transport.connectionState.isReadyForTransfer &&
            (transport is! LanRealtimeTransport || transport.hasConnectedPeer);
        // R2-NS-09: 普通自动冲刷遇错立即短路防重试雪崩；
        // 但 ignoreBackoff == true（如 LAN 刚建连或用户显式 syncNow）汇入即将失败的飞行中批次时，
        // 若通道已就绪且队列非空，清退避并至多追加 1 轮冲刷（防无限递归）。
        if (prevResult.error != null) {
          if (!ignoreBackoff || retriedAfterInFlight || !canTransferNow) {
            return prevResult;
          }
          _outboundFlushConsecutiveFailures = 0;
          _outboundFlushBackoffUntilMs = 0;
          return _flushOutboundSerialized(
            ignoreBackoff: true,
            retriedAfterInFlight: true,
          );
        }
        if (canTransferNow &&
            !retriedAfterInFlight &&
            (ignoreBackoff ||
                _outboundFlushBackoffUntilMs <= _nowMsProvider())) {
          return _flushOutboundSerialized(
            ignoreBackoff: ignoreBackoff,
            retriedAfterInFlight: true,
          );
        }
        return (pushed: 0, blocked: 0, error: null);
      });
    }

    final future = _runOutboundFlushLoop();
    _outboundFlushInFlight = future;
    return future.whenComplete(() {
      if (identical(_outboundFlushInFlight, future)) {
        _outboundFlushInFlight = null;
      }
    });
  }

  void _recordOutboundFlushFailure() {
    _outboundFlushConsecutiveFailures = (_outboundFlushConsecutiveFailures + 1)
        .clamp(1, 10);
    final shift = (_outboundFlushConsecutiveFailures - 1).clamp(0, 5);
    final delayMs = (1000 << shift).clamp(1000, 30000);
    _outboundFlushBackoffUntilMs = _nowMsProvider() + delayMs;
  }

  Future<({int pushed, int blocked, String? error})>
  _runOutboundFlushLoop() async {
    final spaceId = _space.spaceId;
    var totalPushed = 0;
    var totalBlocked = 0;

    for (var round = 0; round < 256; round++) {
      if (!isPaired || _pendingOutboundOps.isEmpty) break;
      if (isCurrentDeviceRevoked) {
        return (
          pushed: totalPushed,
          blocked: totalBlocked,
          error: 'device_revoked',
        );
      }
      final transport = _transport;
      if (transport == null ||
          !transport.connectionState.isReadyForTransfer ||
          (transport is LanRealtimeTransport && !transport.hasConnectedPeer)) {
        _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
        break;
      }

      const maxBatchBytes = CoupleSpaceStore._maxOutboundBatchBytesLocal;
      const maxSingleOpBytes = CoupleSpaceStore._maxSingleOpBytesLocal;

      final snapshot = List<SyncOp>.of(_pendingOutboundOps);
      final batch = <SyncOp>[];
      var batchBytes = 0;
      final removeFromPendingIds = <String>{};

      for (final op in snapshot) {
        if (!SyncSecurityGuard.validateOp(op).isAllowed) {
          removeFromPendingIds.add(op.opId);
          totalBlocked += 1;
          continue;
        }
        if (!SyncSecurityGuard.canDeliverToPartner(
          op,
          albumMetas: _mergeEngine.albums,
        )) {
          // 离线队列期间被切层为 personal / surpriseDraft 的操作及时转存对应池，
          // 严防不可外发条目永久滞留毒化 pendingOfflineQueue。
          removeFromPendingIds.add(op.opId);
          final albumId = CoupleSpaceStore._extractAlbumIdFromOp(op);
          final albumMeta = albumId.isNotEmpty
              ? _mergeEngine.albums[albumId]
              : null;
          if (op.layer == SpaceIsolationLayer.surpriseDraft ||
              (albumMeta != null && albumMeta.isSealedSurprise)) {
            _heldSurpriseDraftOps
                .putIfAbsent(albumId, () => <SyncOp>[])
                .add(op);
          } else {
            _personalLayerOps.add(op);
            _trimPersonalLayerOps();
          }
          continue;
        }

        final opBytes = CoupleSpaceStore._estimateOutboundOpBytes(op);
        if (opBytes > maxSingleOpBytes) {
          // 单条超大异常 Op 隔离至死信池，严防单条异常载荷导致整条同步队列永久 413 死锁。
          removeFromPendingIds.add(op.opId);
          totalBlocked += 1;
          _deadLetterOutboundOps.add(op);
          if (_deadLetterOutboundOps.length >
              CoupleSpaceStore._maxDeadLetterOps) {
            _deadLetterOutboundOps.removeRange(
              0,
              _deadLetterOutboundOps.length -
                  CoupleSpaceStore._maxDeadLetterOps,
            );
          }
          _setAttention('已隔离单条超限同步操作(${op.type.name})，其余同步不受影响');
          continue;
        }

        if (batch.isNotEmpty &&
            (batch.length >= CoupleSpaceStore._maxOutboundBatchOps ||
                batchBytes + opBytes > maxBatchBytes)) {
          break;
        }
        batch.add(op);
        batchBytes += opBytes;
      }

      if (removeFromPendingIds.isNotEmpty) {
        _pendingOutboundOps.removeWhere(
          (op) => removeFromPendingIds.contains(op.opId),
        );
        _schedulePersist();
      }

      if (batch.isEmpty) {
        if (_pendingOutboundOps.isEmpty) break;
        continue;
      }

      SyncEnvelopeV1 envelope;
      try {
        envelope = await _sealEnvelope(batch);
      } on SyncEnvelopeAuthException catch (e) {
        if (!_isCurrentSyncContext(spaceId, transport)) {
          return (
            pushed: totalPushed,
            blocked: totalBlocked,
            error: 'sync_context_changed',
          );
        }
        _recordOutboundFlushFailure();
        _setAttention('出站加密失败：${e.message}');
        return (pushed: totalPushed, blocked: totalBlocked, error: e.message);
      }

      if (!_isCurrentSyncContext(spaceId, transport)) {
        return (
          pushed: totalPushed,
          blocked: totalBlocked,
          error: 'sync_context_changed',
        );
      }
      // A queued operation can be withdrawn while the envelope is sealing.
      if (batch.any(
        (op) => !SyncSecurityGuard.canDeliverToPartner(
          op,
          albumMetas: _mergeEngine.albums,
        ),
      )) {
        continue;
      }
      final pushRes = await transport.pushEnvelopes(<SyncEnvelopeV1>[envelope]);
      if (!_isCurrentSyncContext(spaceId, transport)) {
        return (
          pushed: totalPushed,
          blocked: totalBlocked,
          error: 'sync_context_changed',
        );
      }
      if (!pushRes.accepted) {
        if (CoupleSpaceStore._isSpaceUnboundErrorCode(pushRes.errorCode)) {
          await _handleRemoteUnbindSignal(
            RemoteUnbindSignal(
              spaceId: spaceId,
              unboundAtMs: _nowMsProvider(),
              viaOfflineTombstone: true,
              statusCode: RemoteUnbindSignal.httpStatusGone,
              sourceTransport: transport.kind,
              reason: pushRes.errorMessage ?? 'SPACE_UNBOUND',
              verifiedCryptographically: false,
            ),
          );
          return (
            pushed: totalPushed,
            blocked: totalBlocked,
            error: pushRes.errorCode,
          );
        }
        _recordOutboundFlushFailure();
        if (isPaired) {
          _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
        }
        return (
          pushed: totalPushed,
          blocked: totalBlocked,
          error: pushRes.errorMessage ?? pushRes.errorCode,
        );
      }

      _outboundFlushConsecutiveFailures = 0;
      _outboundFlushBackoffUntilMs = 0;
      final sentOpIds = batch.map((op) => op.opId).toSet();
      _pendingOutboundOps.removeWhere((op) => sentOpIds.contains(op.opId));
      totalPushed += batch.length;
      String? touchedPhotoId;
      for (final op in batch) {
        final pid =
            (op.payload['photoId'] as String?)?.trim() ??
            (op.type == SyncOpType.photoUpsert ||
                    op.type == SyncOpType.photoFieldUpdate ||
                    op.type == SyncOpType.photoSoftTrash ||
                    op.type == SyncOpType.photoRestore ||
                    op.type == SyncOpType.photoHideForMe ||
                    op.type == SyncOpType.dualHeartToggle
                ? op.entityId.trim()
                : '');
        if (pid.isNotEmpty) {
          touchedPhotoId = pid;
          break;
        }
      }
      updateSyncTransferProgress(
        syncing: _pendingOutboundOps.isNotEmpty,
        pendingCount: _pendingOutboundOps.length,
        completedCount: totalPushed,
        totalCount: totalPushed + _pendingOutboundOps.length,
        touchedPhotoId: touchedPhotoId,
      );
      _schedulePersist();
    }

    if (isPaired && _attentionReason == null) {
      _setSyncStatus(_deriveHealthyStatus());
    }
    return (pushed: totalPushed, blocked: totalBlocked, error: null);
  }
}
