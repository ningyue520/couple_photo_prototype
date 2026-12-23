part of '../couple_space_store.dart';

extension CoupleSpaceStorePart10 on CoupleSpaceStore {
  Set<String> _authorizedLanReconcilePeers() {
    return <String>{
      for (final member in _space.members)
        for (final device in member.devices)
          if (device.deviceId != _myDeviceId &&
              !_blockedReplayDeviceIds.contains(device.deviceId) &&
              !_mergeEngine.isDeviceRevoked(device.deviceId))
            device.deviceId,
    };
  }

  void _handleLanInboundGapRecorded(LanRealtimeTransport transport) {
    if (_disposed || !identical(_transport, transport) || !isPaired) {
      return;
    }
    final changed = _syncPendingLanReconcileFromTransport(transport);
    if (changed && enableDiskPersistence && !_disposing) {
      // Eviction has already removed the payload. Persist the retry marker now.
      unawaited(flushChanges());
    } else {
      _schedulePersist();
    }
  }

  bool _syncPendingLanReconcileFromTransport(LanRealtimeTransport transport) {
    final nextPeers = transport.pendingGapPeers;
    final nextAll = transport.isInboundGapAllPeers;
    final changed =
        _pendingLanReconcileAll != nextAll ||
        _pendingLanReconcilePeers.length != nextPeers.length ||
        !_pendingLanReconcilePeers.containsAll(nextPeers);
    _pendingLanReconcilePeers
      ..clear()
      ..addAll(nextPeers);
    _pendingLanReconcileAll = nextAll;
    if (changed) {
      _persistMutationEpoch++;
      _persistDirty = true;
      _setSyncStatus(_deriveHealthyStatus());
    }
    return changed;
  }

  void _pruneRevokedLanReconcilePeers(
    LanRealtimeTransport? transport,
    Set<String> authorizedPeers,
  ) {
    final beforePeers = _pendingLanReconcilePeers.length;
    final beforeAll = _pendingLanReconcileAll;
    _pendingLanReconcilePeers.removeWhere(
      (peer) => !authorizedPeers.contains(peer),
    );
    if (authorizedPeers.isEmpty) {
      _pendingLanReconcileAll = false;
    }
    transport?.pruneUnauthorizedGapPeers(authorizedPeers);
    if (beforePeers != _pendingLanReconcilePeers.length ||
        beforeAll != _pendingLanReconcileAll) {
      _schedulePersist();
      _setSyncStatus(_deriveHealthyStatus());
    }
  }

  void _requestMissingHistory(LanRealtimeTransport transport) {
    final allowed = _authorizedLanReconcilePeers();
    _pruneRevokedLanReconcilePeers(transport, allowed);
    if (!transport.hasInboundGap ||
        !transport.hasConnectedPeer ||
        _nativeRevocationMarkerInFlight != null ||
        isCurrentDeviceRevoked ||
        _storageFrozen ||
        _loadFailed ||
        _unverifiedRemoteUnbindSignal != null ||
        _orphanNativeLockDetected) {
      return;
    }
    unawaited(transport.requestGapHistory(allowed));
  }

  Future<bool> _retryPendingRemoteProjections(
    String spaceId,
    CoupleSyncTransport transport,
    int sessionGen,
  ) {
    final previous = _inboundEnvelopeTail;
    final completer = Completer<bool>();
    Future<void> retry() async {
      _remoteProjectionBuildsInFlight++;
      try {
        while (_pendingProjections.isNotEmpty) {
          if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
            completer.complete(false);
            return;
          }
          final projection = _pendingProjections.first;
          await projection();
          if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
            completer.complete(false);
            return;
          }
          if (_pendingProjections.isNotEmpty &&
              identical(_pendingProjections.first, projection)) {
            _pendingProjections.removeAt(0);
          }
        }
        completer.complete(_isCurrentSyncSession(spaceId, transport, sessionGen));
      } catch (_) {
        completer.complete(false);
      } finally {
        _remoteProjectionBuildsInFlight--;
        _notify();
      }
    }

    late final Future<void> nextTail;
    nextTail = (previous == null
            ? retry()
            : previous.catchError((Object _, StackTrace _) {}).then((_) => retry()))
        .whenComplete(() {
          if (identical(_inboundEnvelopeTail, nextTail)) {
            _inboundEnvelopeTail = null;
          }
        });
    _inboundEnvelopeTail = nextTail;
    return completer.future;
  }

  Future<({int applied, int blocked, bool authFailed})> _handleInboundEnvelope(
    SyncEnvelopeV1 envelope, {
    required CoupleSyncTransport transport,
    bool fromOfflinePull = false,
  }) {
    if (_disposed || !_isCurrentSyncContext(envelope.spaceId, transport)) {
      return Future<({int applied, int blocked, bool authFailed})>.value((
        applied: 0,
        blocked: 0,
        authFailed: false,
      ));
    }
    if (!fromOfflinePull &&
        _inboundQueueDepth >= CoupleSpaceStore._maxInboundQueueDepth) {
      if (transport is LanRealtimeTransport) {
        transport.recordInboundRejection(envelope);
        _syncPendingLanReconcileFromTransport(transport);
        _schedulePersist();
      }
      DiagnosticLogService.instance.record(
        module: 'couple_space',
        action: 'inbound_queue_overflow',
        code: 'queue_limit_reached',
      );
      return Future<({int applied, int blocked, bool authFailed})>.value((
        applied: 0,
        blocked: 1,
        authFailed: false,
      ));
    }
    final capturedSpaceId = envelope.spaceId;
    final capturedSessionGen = _transportSessionGeneration;
    final completer =
        Completer<({int applied, int blocked, bool authFailed})>();
    _inboundQueueDepth += 1;
    final previous = _inboundEnvelopeTail;
    Future<void> runItem() async {
      try {
        if (_disposed ||
            !_isCurrentSyncSession(
              capturedSpaceId,
              transport,
              capturedSessionGen,
            )) {
          completer.complete((applied: 0, blocked: 0, authFailed: false));
          return;
        }
        final stats = await _handleInboundEnvelopeSerial(
          envelope,
          transport: transport,
          fromOfflinePull: fromOfflinePull,
          expectedSessionGen: capturedSessionGen,
        );
        if (transport is LanRealtimeTransport &&
            !stats.authFailed &&
            stats.blocked == 0 &&
            _isCurrentSyncSession(
              capturedSpaceId,
              transport,
              capturedSessionGen,
            )) {
          transport.recordInboundReplay(envelope);
        }
        completer.complete(stats);
      } catch (error) {
        if (!fromOfflinePull &&
            transport is LanRealtimeTransport &&
            _isCurrentSyncSession(
              capturedSpaceId,
              transport,
              capturedSessionGen,
            )) {
          if (transport.markInboundProcessingFailed(envelope)) {
            _syncPendingLanReconcileFromTransport(transport);
            _schedulePersist();
          }
        }
        DiagnosticLogService.instance.record(
          module: 'couple_space',
          action: 'inbound_envelope',
          code: error.runtimeType.toString(),
        );
        if (!completer.isCompleted) {
          if (fromOfflinePull) {
            completer.completeError(error);
          } else {
            completer.complete((applied: 0, blocked: 1, authFailed: false));
          }
        }
      } finally {
        _inboundQueueDepth = (_inboundQueueDepth - 1).clamp(
          0,
          CoupleSpaceStore._maxInboundQueueDepth + 64,
        );
      }
    }

    late final Future<void> nextTail;
    nextTail = (previous == null
            ? runItem()
            : previous.catchError((Object _, StackTrace _) {}).then((_) => runItem()))
        .whenComplete(() {
          if (identical(_inboundEnvelopeTail, nextTail)) {
            _inboundEnvelopeTail = null;
            if (!fromOfflinePull &&
                transport is LanRealtimeTransport &&
                _isCurrentSyncSession(
                  capturedSpaceId,
                  transport,
                  capturedSessionGen,
                )) {
              _requestMissingHistory(transport);
            }
          }
        });
    _inboundEnvelopeTail = nextTail;
    return completer.future;
  }

  Future<({int applied, int blocked, bool authFailed})>
  _handleInboundEnvelopeSerial(
    SyncEnvelopeV1 envelope, {
    required CoupleSyncTransport transport,
    bool fromOfflinePull = false,
    required int expectedSessionGen,
  }) async {
    if (!_isCurrentSyncSession(
      envelope.spaceId,
      transport,
      expectedSessionGen,
    )) {
      return (applied: 0, blocked: 0, authFailed: false);
    }
    if (envelope.senderDeviceId == _myDeviceId) {
      return (applied: 0, blocked: 0, authFailed: false);
    }

    // V11.2 全量入站成员白名单：任何不在 {me, partner} 内的第三人信封一律硬拒并告警。
    final partner = _space.partner;
    if (partner == null) {
      return (applied: 0, blocked: 1, authFailed: false);
    }
    final allowedMembers = <String>{_myMemberId, partner.memberId};
    if (allowedMembers.length != CoupleSpace.maxMembers ||
        !allowedMembers.contains(envelope.senderMemberId)) {
      _setAttention('拦截到未知成员(${envelope.senderMemberId})发送的异常同步信封，已拒绝合入');
      return (applied: 0, blocked: 1, authFailed: false);
    }
    _rebaseLocalPoisonedClocksIfNeeded();

    // V11.2 吊销与重放拉黑设备拦截：已被永久吊销或重放拉黑的设备发送的任何业务 SyncOp 一律硬拒！
    if (_mergeEngine.isDeviceRevoked(envelope.senderDeviceId) ||
        _blockedReplayDeviceIds.contains(envelope.senderDeviceId)) {
      _setAttention('已拦截来自已吊销或重放拉黑设备(${envelope.senderDeviceId})的同步信封');
      return (applied: 0, blocked: 1, authFailed: false);
    }

    // 防止跨成员 deviceId 假冒：若该设备已明确归属另一成员，直接拒收。
    final otherMemberId = envelope.senderMemberId == _myMemberId
        ? partner.memberId
        : _myMemberId;
    final otherMember = _space.findMember(otherMemberId);
    if (otherMember != null &&
        otherMember.devices.any((d) => d.deviceId == envelope.senderDeviceId)) {
      _setAttention('拦截到跨成员冒充设备(${envelope.senderDeviceId})的异常同步信封');
      return (applied: 0, blocked: 1, authFailed: false);
    }

    List<SyncOp> ops;
    try {
      ops = await _openEnvelope(envelope);
    } on SyncEnvelopeAuthException catch (e) {
      if (!_isCurrentSyncSession(
        envelope.spaceId,
        transport,
        expectedSessionGen,
      )) {
        return (applied: 0, blocked: 0, authFailed: false);
      }
      _setAttention('收到无法通过 E2EE 验签的同步包：${e.message}');
      return (applied: 0, blocked: 1, authFailed: true);
    }

    if (!_isCurrentSyncSession(
      envelope.spaceId,
      transport,
      expectedSessionGen,
    )) {
      return (applied: 0, blocked: 0, authFailed: false);
    }

    // Apply backpressure before mutating the merge engine on persistent IO failure.
    if (_pendingProjections.length >= CoupleSpaceStore._maxInboundQueueDepth &&
        !ops.any((op) => op.type == SyncOpType.deviceRevoke ||
            op.type == SyncOpType.spaceUnbind)) {
      await _pendingProjections.first();
      _pendingProjections.removeAt(0);
      if (!_isCurrentSyncSession(envelope.spaceId, transport, expectedSessionGen)) {
        return (applied: 0, blocked: 0, authFailed: false);
      }
    }

    var applied = 0;
    var blocked = 0;
    var memberDevicesChanged = false;
    var selfDeviceRevoked = false;
    String selfRevokeInitiatorDeviceId = '';
    final appliedOps = <SyncOp>[];
    final filteredCheckpointDiffs = <FilteredSnapshotMergeResult>[];
    final verifiedReconcileChunks =
        <({String ackId, String batchId, int chunkIndex, int chunkTotal})>[];
    SyncOp? verifiedPartnerUnbindOp;
    final batchAddedDevicesByMember = <String, Set<String>>{};

    for (final op in ops) {
      // 逐条强检：op 空间匹配、作者必须在白名单内且与信封已验签的 senderMemberId 及 senderDeviceId 一致。
      if (op.spaceId != _space.spaceId ||
          !allowedMembers.contains(op.authorMemberId) ||
          op.authorMemberId != envelope.senderMemberId ||
          (op.deviceId.trim().isNotEmpty &&
              op.deviceId.trim() != envelope.senderDeviceId)) {
        blocked += 1;
        _setAttention('拦截到身份或设备不匹配的异常同步操作，已拒绝合入');
        continue;
      }

      if (_mergeEngine.isDeviceRevoked(envelope.senderDeviceId) ||
          _blockedReplayDeviceIds.contains(envelope.senderDeviceId)) {
        blocked += 1;
        continue;
      }

      final sec = SyncSecurityGuard.validateOp(op);
      if (!sec.isAllowed) {
        blocked += 1;
        _mergeEngine.applyOp(op, throwOnSecurityViolation: false);
        continue;
      }

      if (op.type == SyncOpType.checkpointCompacted &&
          op.payload['filteredCheckpointV1'] is Map) {
        final rawCp = op.payload['filteredCheckpointV1'] as Map;
        final checkpointMap = <String, Object?>{
          for (final entry in rawCp.entries) entry.key.toString(): entry.value,
        };
        final safeCpOp = op.withClampedHlc(_hlcClock);
        _hlcClock.receiveRemote(safeCpOp.hlc);
        final diff = _mergeEngine.mergeFilteredSnapshot(
          checkpointMap,
          senderMemberId: envelope.senderMemberId,
          myMemberId: _myMemberId,
          allowedMemberIds: allowedMembers,
          revokedDeviceIds: _blockedReplayDeviceIds,
          clampIncomingHlc: _hlcClock.clampRemoteTimestamp,
        );
        final rawAckId = op.payload['reconcileAckId'];
        final rawBatchId = op.payload['reconcileBatchId'];
        final rawChunkIndex = op.payload['chunkIndex'];
        final rawChunkTotal = op.payload['chunkTotal'];
        if (rawAckId is String &&
            rawBatchId is String &&
            rawChunkIndex is num &&
            rawChunkTotal is num) {
          verifiedReconcileChunks.add((
            ackId: rawAckId.trim(),
            batchId: rawBatchId.trim(),
            chunkIndex: rawChunkIndex.toInt(),
            chunkTotal: rawChunkTotal.toInt(),
          ));
        }
        if (diff.didMutate) {
          applied += 1;
          filteredCheckpointDiffs.add(diff);
          if (diff.spaceMetaUpdated || diff.revokedDeviceIdsAdded.isNotEmpty) {
            memberDevicesChanged = true;
          }
          if (diff.revokedDeviceIdsAdded.contains(_myDeviceId) &&
              envelope.senderMemberId == _myMemberId &&
              envelope.senderDeviceId != _myDeviceId) {
            selfDeviceRevoked = true;
            selfRevokeInitiatorDeviceId = envelope.senderDeviceId;
          }
        }
        continue;
      }

      if (op.type == SyncOpType.spaceUnbind) {
        if (!_isAuthorizedPartnerUnbindOp(op, envelope)) {
          blocked += 1;
          continue;
        }
        final safeOp = op.withClampedHlc(_hlcClock);
        _hlcClock.receiveRemote(safeOp.hlc);
        final res = _mergeEngine.applyOp(
          safeOp,
          throwOnSecurityViolation: false,
        );
        if (res.didMutateState) {
          applied += 1;
          appliedOps.add(safeOp);
          verifiedPartnerUnbindOp = safeOp;
        }
        continue;
      }

      // V11.2 伴侣/本人多设备透明审计与一次性 authNonce 防抢注 + 单成员 <= 5 台防单批穿透校验。
      if (op.type == SyncOpType.deviceAnnounce) {
        final devId = op.entityId.trim().isNotEmpty
            ? op.entityId.trim()
            : ((op.payload['deviceId'] as String?)?.trim() ?? '');
        final authNonce = (op.payload['authNonce'] as String?)?.trim() ?? '';
        final targetMember = _space.findMember(op.authorMemberId);
        final alreadyHas =
            targetMember?.devices.any((d) => d.deviceId == devId) ?? false;
        final isSelfNewDeviceAnnounce =
            !alreadyHas && devId.isNotEmpty && devId == envelope.senderDeviceId;

        if (_mergeEngine.isDeviceRevoked(devId)) {
          blocked += 1;
          _blockedReplayDeviceIds.add(envelope.senderDeviceId);
          _setAttention('拦截到已吊销设备($devId)企图重新公告复活');
          continue;
        }

        if (isSelfNewDeviceAnnounce && authNonce.isEmpty) {
          blocked += 1;
          _blockedReplayDeviceIds.add(envelope.senderDeviceId);
          _setAttention('拦截到缺少一次性授权码(authNonce)的新设备接入请求');
          continue;
        }

        if (authNonce.isNotEmpty) {
          final existingOwner = _consumedDeviceAuthNonceOwners[authNonce];
          if (existingOwner != null && existingOwner != devId) {
            blocked += 1;
            _blockedReplayDeviceIds.add(envelope.senderDeviceId);
            _setAttention('拦截到重复使用同一多设备授权码的异常设备接入请求');
            continue;
          }
          if (op.authorMemberId == _myMemberId &&
              _issuedDeviceAuthNonces.isNotEmpty &&
              existingOwner == null) {
            final issuedExp = _issuedDeviceAuthNonces[authNonce];
            if (issuedExp != null && _nowMsProvider() >= issuedExp) {
              blocked += 1;
              _blockedReplayDeviceIds.add(envelope.senderDeviceId);
              _setAttention('拦截到使用已过期多设备授权码的新设备接入请求');
              continue;
            }
          }
        }

        final batchAdded = batchAddedDevicesByMember.putIfAbsent(
          op.authorMemberId,
          () => <String>{},
        );
        final effectiveKnownCount =
            (targetMember?.devices.length ?? 0) +
            batchAdded
                .where(
                  (id) =>
                      !(targetMember?.devices.any((d) => d.deviceId == id) ??
                          false),
                )
                .length;
        if (!alreadyHas &&
            !batchAdded.contains(devId) &&
            effectiveKnownCount >= CoupleMember.maxDevicesPerMember) {
          blocked += 1;
          _setAttention('已拦截超出单成员 5 台设备上限的设备公告');
          continue;
        }
        final safeAnnounceOp = op.withClampedHlc(_hlcClock);
        _hlcClock.receiveRemote(safeAnnounceOp.hlc);
        final res = _mergeEngine.applyOp(
          safeAnnounceOp,
          throwOnSecurityViolation: false,
        );
        if (res.didMutateState) {
          if (devId.isNotEmpty) {
            batchAdded.add(devId);
          }
          if (authNonce.isNotEmpty && devId.isNotEmpty) {
            _consumedDeviceAuthNonces[authNonce] = _nowMsProvider();
            _consumedDeviceAuthNonceOwners[authNonce] = devId;
            _issuedDeviceAuthNonces.remove(authNonce);
          }
          applied += 1;
          memberDevicesChanged = true;
          appliedOps.add(safeAnnounceOp);
          _recordRemoteActivityFromOp(safeAnnounceOp, res.canonicalEntityId);
        }
        continue;
      }

      if (op.type == SyncOpType.deviceRevoke) {
        final targetDevId = op.entityId.trim().isNotEmpty
            ? op.entityId.trim()
            : ((op.payload['deviceId'] as String?)?.trim() ?? '');
        final safeRevokeOp = op.withClampedHlc(_hlcClock);
        _hlcClock.receiveRemote(safeRevokeOp.hlc);
        final res = _mergeEngine.applyOp(
          safeRevokeOp,
          throwOnSecurityViolation: false,
        );
        if (res.didMutateState) {
          applied += 1;
          memberDevicesChanged = true;
          appliedOps.add(safeRevokeOp);
          _recordRemoteActivityFromOp(safeRevokeOp, res.canonicalEntityId);
          if (op.authorMemberId == _myMemberId &&
              targetDevId == _myDeviceId &&
              envelope.senderDeviceId != _myDeviceId) {
            selfDeviceRevoked = true;
            selfRevokeInitiatorDeviceId = envelope.senderDeviceId;
          }
        }
        continue;
      }

      // 隔离保护：非本成员的 personal 或未揭晓 surpriseDraft 绝不入本机视图。
      if (op.authorMemberId != _myMemberId &&
          op.type != SyncOpType.albumSurpriseReveal &&
          (op.layer == SpaceIsolationLayer.personal ||
              op.layer == SpaceIsolationLayer.surpriseDraft)) {
        blocked += 1;
        continue;
      }

      final safeOp = op.withClampedHlc(_hlcClock);
      _hlcClock.receiveRemote(safeOp.hlc);
      final res = _mergeEngine.applyOp(safeOp, throwOnSecurityViolation: false);
      if (res.didMutateState) {
        applied += 1;
        appliedOps.add(safeOp);
        if (op.type == SyncOpType.spaceMetaUpdate && !_hasLocalPartnerAlias) {
          final incomingName =
              (op.payload['memberDisplayName'] as String?)?.trim() ?? '';
          if (incomingName.isNotEmpty &&
              op.authorMemberId != _myMemberId &&
              SyncSecurityGuard.validateTextValue(
                incomingName,
                fieldPath: 'memberDisplayName',
              ).isAllowed) {
            final myName = _space.me?.displayName ?? '我';
            final safeName = CoupleSpaceStore._resolveSafePartnerDisplayName(
              incomingName,
              myDisplayName: myName,
            );
            final updatedMembers = _space.members
                .map(
                  (m) => m.memberId == op.authorMemberId
                      ? m.copyWith(displayName: safeName)
                      : m,
                )
                .toList(growable: false);
            _space = _space.copyWith(members: updatedMembers);
          }
        }
        _recordRemoteActivityFromOp(op, res.canonicalEntityId);
      }
    }

    if (applied > 0) {
      _syncSpaceAlbumMetaFromEngine();
      if (memberDevicesChanged) {
        _syncMemberDevicesFromEngine(appliedOps);
        if (transport is LanRealtimeTransport) {
          _pruneRevokedLanReconcilePeers(
            transport,
            _authorizedLanReconcilePeers(),
          );
        }
      }
      if (filteredCheckpointDiffs.any((d) => d.spaceMetaUpdated) &&
          !_hasLocalPartnerAlias) {
        final mergedNames = _mergeEngine.memberDisplayNames;
        if (mergedNames.isNotEmpty) {
          final myName = _space.me?.displayName ?? '我';
          final updatedMembers = _space.members
              .map((m) {
                if (m.memberId == _myMemberId) return m;
                final rawName = mergedNames[m.memberId]?.trim() ?? '';
                if (rawName.isEmpty ||
                    !SyncSecurityGuard.validateTextValue(
                      rawName,
                      fieldPath: 'memberDisplayName',
                    ).isAllowed) {
                  return m;
                }
                return m.copyWith(
                  displayName: CoupleSpaceStore._resolveSafePartnerDisplayName(
                    rawName,
                    myDisplayName: myName,
                  ),
                );
              })
              .toList(growable: false);
          _space = _space.copyWith(members: updatedMembers);
        }
      }
      if (onPersistRemoteProjections != null) _remoteProjectionRevision++;
      final spaceId = envelope.spaceId;
      final listeners = List.of(_remoteOpsAppliedListeners);
      final ops = List<SyncOp>.unmodifiable(appliedOps);
      var next = 0;
      _pendingProjections.add(() async {
        if (!isPaired || _space.spaceId != spaceId || _disposed) return;
        while (ops.isNotEmpty && next < listeners.length) {
          final listener = listeners[next];
          if (_remoteOpsAppliedListeners.contains(listener)) listener(ops);
          next++;
        }
        if (filteredCheckpointDiffs.isNotEmpty) {
          final merged = filteredCheckpointDiffs.length == 1
              ? filteredCheckpointDiffs.single
              : CoupleSpaceStore._combineFilteredMergeResults(filteredCheckpointDiffs);
          await onRemoteFilteredCheckpointMerged?.call(merged);
        }
      });
    }

    // Only the serial inbound queue may retry projections. Never reapply a
    // successful listener or acknowledge an operation before its projection.
    Object? projectionFailure;
    if (_pendingProjections.isNotEmpty) {
      _remoteProjectionBuildsInFlight++;
      try {
        while (_pendingProjections.isNotEmpty) {
          await _pendingProjections.first();
          _pendingProjections.removeAt(0);
        }
      } catch (error) {
        projectionFailure = error;
      } finally {
        _remoteProjectionBuildsInFlight--;
        _notify();
      }
    }

    // Terminal security actions take precedence over failed UI projections.
    if (selfDeviceRevoked || verifiedPartnerUnbindOp != null) {
      _clearPendingRemoteProjections();
    } else if (projectionFailure != null) {
      throw projectionFailure;
    }

    if (selfDeviceRevoked && isPaired) {
      await _handleSelfDeviceRevoked(
        initiatorDeviceId: selfRevokeInitiatorDeviceId,
      );
      return (applied: applied, blocked: blocked, authFailed: false);
    }

    if (verifiedPartnerUnbindOp != null && isPaired) {
      final op = verifiedPartnerUnbindOp;
      final partner = _space.partner;
      final initiatorName =
          (op.payload['initiatorDisplayName'] as String?)?.trim().isNotEmpty ==
              true
          ? (op.payload['initiatorDisplayName'] as String).trim()
          : (partner?.displayName ?? 'Ta');
      final spaceTitle =
          (op.payload['spaceTitle'] as String?)?.trim().isNotEmpty == true
          ? (op.payload['spaceTitle'] as String).trim()
          : _space.spaceName;
      final unboundAtMs =
          (op.payload['unboundAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
      final reason = (op.payload['reason'] as String?) ?? '';

      await _applyPartnerInitiatedUnbind(
        spaceId: op.spaceId,
        spaceTitle: spaceTitle,
        initiatorMemberId: op.authorMemberId,
        initiatorDisplayName: initiatorName,
        unboundAtMs: unboundAtMs,
        viaOfflineTombstone: fromOfflinePull,
        reason: reason,
        sourceOpId: op.opId,
      );
    }

    if (blocked == 0 &&
        verifiedReconcileChunks.isNotEmpty &&
        transport is LanRealtimeTransport &&
        _isCurrentSyncSession(
          envelope.spaceId,
          transport,
          expectedSessionGen,
        )) {
      var roundCompleted = false;
      for (final chunk in verifiedReconcileChunks) {
        if (transport.recordCheckpointReconcileChunk(
          senderDeviceId: envelope.senderDeviceId,
          reconcileAckId: chunk.ackId,
          reconcileBatchId: chunk.batchId,
          chunkIndex: chunk.chunkIndex,
          chunkTotal: chunk.chunkTotal,
        )) {
          roundCompleted = true;
        }
      }
      if (roundCompleted && !fromOfflinePull) {
        _schedulePersist();
      }
    }

    return (applied: applied, blocked: blocked, authFailed: false);
  }

  /// 严防伪造拆散攻击：远端 `spaceUnbind` 必须同时满足：
  /// 1) 已经 AEAD 密文验签；2) `op.spaceId == _space.spaceId`；
  /// 3) 发起方不是自己且严格等于本空间登记的伴侣成员 ID，且载荷与信封声称的发起方完全一致。
  bool _isAuthorizedPartnerUnbindOp(SyncOp op, SyncEnvelopeV1 envelope) {
    if (!isPaired) return false;
    final partner = _space.partner;
    if (partner == null) return false;
    if (op.spaceId != _space.spaceId || envelope.spaceId != _space.spaceId) {
      return false;
    }
    if (op.authorMemberId == _myMemberId ||
        op.authorMemberId != partner.memberId ||
        envelope.senderMemberId != partner.memberId) {
      return false;
    }
    final payloadInitiator = (op.payload['initiatorMemberId'] as String?)
        ?.trim();
    if (payloadInitiator != null &&
        payloadInitiator.isNotEmpty &&
        payloadInitiator != partner.memberId) {
      return false;
    }
    return true;
  }

  ///
  /// 安全红线（防明文 410 / MITM 恶意拆散）：
  /// 仅当 `signal.verifiedCryptographically == true`（已通过端到端密文或签名凭证验真）时，
  /// 才自动销毁主密钥并切入 `unboundLocalCopy`；对于未验签明文信号，仅暂停传输并触发安全核实提示，
  /// 严禁在未核验前销毁空间密钥。
  Future<void> _handleRemoteUnbindSignal(RemoteUnbindSignal signal) async {
    final inFlight = _remoteUnbindInFlight;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    if (!isPaired) return;
    if (signal.spaceId.trim().isEmpty || signal.spaceId != _space.spaceId) {
      return;
    }
    final partner = _space.partner;
    if (partner == null) return;

    // 若信号显式携带了发起者 ID，则严禁非本空间伴侣伪造拆散。
    final cleanInitiatorId = signal.initiatorMemberId.trim();
    if (cleanInitiatorId.isNotEmpty &&
        (cleanInitiatorId == _myMemberId ||
            cleanInitiatorId != partner.memberId)) {
      return;
    }

    if (!signal.verifiedCryptographically) {
      _unverifiedRemoteUnbindSignal = signal;
      await disconnectTransport(
        disposeTransport: false,
        preserveSavedTransportKind: true,
      );
      _setAttention(
        '收到未经端到端验签的解绑信号（${signal.reason.isNotEmpty ? signal.reason : '410 SPACE_UNBOUND'}），'
        '已暂停同步并保留主密钥，请与伴侣核实后再决定是否解除绑定',
      );
      return;
    }

    final resolvedInitiatorId = cleanInitiatorId.isNotEmpty
        ? cleanInitiatorId
        : partner.memberId;
    final resolvedInitiatorName = signal.initiatorDisplayName.trim().isNotEmpty
        ? signal.initiatorDisplayName.trim()
        : partner.displayName;
    final resolvedUnboundAt = signal.unboundAtMs > 0
        ? signal.unboundAtMs
        : _nowMsProvider();

    await _applyPartnerInitiatedUnbind(
      spaceId: _space.spaceId,
      spaceTitle: _space.spaceName,
      initiatorMemberId: resolvedInitiatorId,
      initiatorDisplayName: resolvedInitiatorName,
      unboundAtMs: resolvedUnboundAt,
      viaOfflineTombstone: signal.viaOfflineTombstone,
      reason: signal.reason,
    );
  }

  /// 用户人工核实未验签解绑告警后，确认执行伴侣单方面解绑收口（完整保留本地全部回忆副本）。
  Future<bool> confirmPendingUnverifiedUnbind() async {
    final pending = _unverifiedRemoteUnbindSignal;
    if (!isPaired || pending == null) return false;
    _unverifiedRemoteUnbindSignal = null;
    await _handleRemoteUnbindSignal(
      pending.copyWith(verifiedCryptographically: true),
    );
    return !isPaired;
  }

  /// 伴侣单方面解绑后的本机自动优雅收口：
  /// - 立即断开传输、销毁旧主密钥、退出同屏、切入 `soloOffline`（0 外联）；
  /// - 100% 完整保留本地全部照片/悄悄话/留声/批注/百事志副本；
  /// - 写入未读 [PartnerUnboundNotice] 与动态信箱记录，并通知 `CoupleLibraryBridge`。
  Future<void> _applyPartnerInitiatedUnbind({
    required String spaceId,
    required String spaceTitle,
    required String initiatorMemberId,
    required String initiatorDisplayName,
    required int unboundAtMs,
    required bool viaOfflineTombstone,
    String reason = '',
    String sourceOpId = '',
  }) {
    final inFlight = _remoteUnbindInFlight;
    if (inFlight != null) return inFlight;
    if (!isPaired) return Future<void>.value();

    final future = _applyPartnerInitiatedUnbindImpl(
      spaceId: spaceId,
      spaceTitle: spaceTitle,
      initiatorMemberId: initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName,
      unboundAtMs: unboundAtMs,
      viaOfflineTombstone: viaOfflineTombstone,
      reason: reason,
      sourceOpId: sourceOpId,
    );
    _remoteUnbindInFlight = future;
    return future.whenComplete(() {
      if (identical(_remoteUnbindInFlight, future)) {
        _remoteUnbindInFlight = null;
      }
    });
  }

  Future<void> _applyPartnerInitiatedUnbindImpl({
    required String spaceId,
    required String spaceTitle,
    required String initiatorMemberId,
    required String initiatorDisplayName,
    required int unboundAtMs,
    required bool viaOfflineTombstone,
    String reason = '',
    String sourceOpId = '',
  }) async {
    final oldSpaceId = _space.spaceId;
    if (oldSpaceId.trim().isNotEmpty) {
      _localUnboundSpaceHashes.add(SyncCryptoHelper.lanSpaceIdHash(oldSpaceId));
    }

    // 同步原子切换本地状态并切断活跃传输句柄，避免解绑信号与原生异步 I/O 之间再泄出任何包。
    _transportSessionGeneration += 1;
    final envSub = _envelopeSub;
    final coViewSub = _coViewSub;
    final authCoViewSub = _authCoViewSub;
    final trafficSub = _trafficSub;
    final connSub = _connStateSub;
    final peersSub = _peersSub;
    final remoteUnbindSub = _remoteUnbindSub;
    final unverifiedUnbindSub = _unverifiedUnbindSub;
    final authDiagnosticSub = _authDiagnosticSub;
    final lanPeerConnSub = _lanPeerConnSub;
    final lanNetworkChangedSub = _lanNetworkChangedSub;
    _envelopeSub = null;
    _coViewSub = null;
    _authCoViewSub = null;
    _trafficSub = null;
    _connStateSub = null;
    _peersSub = null;
    _remoteUnbindSub = null;
    _unverifiedUnbindSub = null;
    _authDiagnosticSub = null;
    _lanPeerConnSub = null;
    _lanNetworkChangedSub = null;
    final prevTransport = _transport;
    if (prevTransport is LanRealtimeTransport) {
      _lanNetworkRevision += 1;
    }
    _transport = null;
    _activeTransportConfig = null;
    // 远端解绑同样绝不洗白已记录的历史撤权空间集合与原生独立撤权围栏。
    _revokedDeviceSpaceId = '';
    _revokedDeviceReason = null;
    _unverifiedAuthSpaceId = '';
    if (prevTransport is LanRealtimeTransport) {
      if (prevTransport.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        prevTransport.onPeerSyncHelloReceived = null;
      }
      if (prevTransport.onPeerSyncHelloEvent == _handleLanSyncHelloEvent) {
        prevTransport.onPeerSyncHelloEvent = null;
      }
      if (prevTransport.onInboundGapRecorded == _handleLanInboundGapRecorded) {
        prevTransport.onInboundGapRecorded = null;
      }
    }

    _clearPendingRemoteProjections();
    _pendingOutboundOps.clear();
    _sharedOpArchive.clear();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _unverifiedRemoteUnbindSignal = null;
    _lastTransportDiagnosticError = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _pendingLanReconcilePeers.clear();
    _pendingLanReconcileAll = false;
    _coViewState = null;
    _resetCoViewDanmakuTracking();
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = null;

    final notice = PartnerUnboundNotice(
      spaceId: spaceId,
      spaceTitle: spaceTitle.isNotEmpty ? spaceTitle : _space.spaceName,
      initiatorMemberId: initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName.isNotEmpty
          ? initiatorDisplayName
          : 'Ta',
      unboundAtMs: unboundAtMs,
      viaOfflineTombstone: viaOfflineTombstone,
      acknowledged: false,
      keepCompleteLocalCopy: true,
      reason: reason,
    );

    final meOnly = _ensureMeMember();
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    _loadFailed = false;
    _hasLocalPartnerAlias = false;
    _space = _space.copyWith(
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
      pairingState: CouplePairingState.unboundLocalCopy,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      unboundAtMs: unboundAtMs,
      partnerUnboundNotice: notice,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );

    _recordActivity(
      kind: CoupleActivityKind.spaceUnbound,
      actorMemberId: initiatorMemberId,
      summaryText:
          '${notice.initiatorDisplayName} 已解除「${notice.spaceTitle}」的双人绑定，全部回忆副本已完整留存在本地',
      atMs: unboundAtMs,
      opId: sourceOpId,
    );

    if (_partnerUnboundListeners.isNotEmpty) {
      final listeners = List<PartnerUnboundCallback>.of(
        _partnerUnboundListeners,
      );
      for (final listener in listeners) {
        listener(notice);
      }
    }
    _notify();

    // 最后非阻塞回收旧传输句柄，严防在入站流回调链路内同步 await prevTransport.dispose() 挂起。
    await _tryNativeMarkSpaceUnboundTombstone(oldSpaceId);
    final clearedKey = await _tryNativeClearSpaceKey(oldSpaceId);
    if (!clearedKey) {
      await _tryNativeForceResetOrphanLock(
        reason: 'partner_initiated_unbind_cleanup',
      );
    }
    if (enableDiskPersistence) {
      await flushChanges();
    }
    unawaited(
      envSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      coViewSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      authCoViewSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      trafficSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      connSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      peersSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      remoteUnbindSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      unverifiedUnbindSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      authDiagnosticSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      lanPeerConnSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      lanNetworkChangedSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    if (prevTransport != null) {
      unawaited(
        prevTransport
            .disconnect()
            .catchError((Object _) {})
            .then((_) => prevTransport.dispose())
            .catchError((Object _) {}),
      );
    }
  }

  /// V11.2 当前设备收到同账号主设备发出的针对自身的 `deviceRevoke` 后，
  Future<void> _handleSelfDeviceRevoked({
    required String initiatorDeviceId,
  }) async {
    final oldSpaceId = _space.spaceId;
    final now = _nowMsProvider();
    _transportSessionGeneration += 1;
    final envSub = _envelopeSub;
    final coViewSub = _coViewSub;
    final authCoViewSub = _authCoViewSub;
    final trafficSub = _trafficSub;
    final connSub = _connStateSub;
    final peersSub = _peersSub;
    final remoteUnbindSub = _remoteUnbindSub;
    final unverifiedUnbindSub = _unverifiedUnbindSub;
    final authDiagnosticSub = _authDiagnosticSub;
    final lanPeerConnSub = _lanPeerConnSub;
    final lanNetworkChangedSub = _lanNetworkChangedSub;
    _envelopeSub = null;
    _coViewSub = null;
    _authCoViewSub = null;
    _trafficSub = null;
    _connStateSub = null;
    _peersSub = null;
    _remoteUnbindSub = null;
    _unverifiedUnbindSub = null;
    _authDiagnosticSub = null;
    _lanPeerConnSub = null;
    _lanNetworkChangedSub = null;
    final prevTransport = _transport;
    if (prevTransport is LanRealtimeTransport) {
      _lanNetworkRevision += 1;
    }
    _transport = null;
    _activeTransportConfig = null;
    if (oldSpaceId.trim().isNotEmpty) {
      _revokedDeviceSpaceIds.add(oldSpaceId.trim());
    }
    _revokedDeviceSpaceId = '';
    _revokedDeviceReason = null;
    _unverifiedAuthSpaceId = '';
    _revokedPersistenceGeneration += 1;
    final int selfRevokeGen = _revokedPersistenceGeneration;
    _revokedPersistenceDirty = true;
    if (oldSpaceId.trim().isNotEmpty && enableDiskPersistence) {
      unawaited(
        _ensureNativeRevocationMarkerPersisted(
          spaceId: oldSpaceId.trim(),
          reason: '此设备已被你的主设备移除授权，已自动断开同步并清除空间密钥',
          generation: selfRevokeGen,
        ),
      );
    }
    if (prevTransport is LanRealtimeTransport) {
      if (prevTransport.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        prevTransport.onPeerSyncHelloReceived = null;
      }
      if (prevTransport.onPeerSyncHelloEvent == _handleLanSyncHelloEvent) {
        prevTransport.onPeerSyncHelloEvent = null;
      }
      if (prevTransport.onInboundGapRecorded == _handleLanInboundGapRecorded) {
        prevTransport.onInboundGapRecorded = null;
      }
    }

    _clearPendingRemoteProjections();
    _pendingOutboundOps.clear();
    _sharedOpArchive.clear();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _unverifiedRemoteUnbindSignal = null;
    _lastTransportDiagnosticError = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _pendingLanReconcilePeers.clear();
    _pendingLanReconcileAll = false;
    _coViewState = null;
    _resetCoViewDanmakuTracking();
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = '此设备已被你的主设备移除授权，已自动断开同步并清除空间密钥';

    final meOnly = _ensureMeMember();
    final myDev = meOnly.findDevice(_myDeviceId);
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    _loadFailed = false;
    _hasLocalPartnerAlias = false;
    _space = _space.copyWith(
      spaceId: 'solo_$_myMemberId',
      members: <CoupleMember>[
        meOnly.copyWith(
          safetyVerified: false,
          devices: myDev != null ? <SyncDevice>[myDev] : meOnly.devices,
        ),
      ],
      pairingState: CouplePairingState.solo,
      spaceKeyId: '',
      spaceKeyFingerprint: '',
      safetyEmblems: const <SafetySealEmblem>[],
      safetyVerified: false,
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
      syncStatus: CoupleSyncStatus.soloOffline,
      transportKind: SyncTransportKind.none,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );
    final cleanInitiator = initiatorDeviceId.trim();
    _recordActivity(
      kind: CoupleActivityKind.deviceJoined,
      actorMemberId: _myMemberId,
      summaryText: cleanInitiator.isNotEmpty
          ? '此设备已被主设备($cleanInitiator)移除授权，已退出双人空间同步'
          : '此设备的同步授权已被移除，已安全退出双人空间同步',
      atMs: now,
    );
    _notify();

    final clearedSelf = await _tryNativeClearSpaceKey(oldSpaceId);
    if (!clearedSelf) {
      await _tryNativeForceResetOrphanLock(reason: 'self_device_revoked');
    }
    if (enableDiskPersistence) {
      await _persistRevocationImmediately();
    }
    unawaited(
      envSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      coViewSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      authCoViewSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      trafficSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      connSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      peersSub?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
    );
    unawaited(
      remoteUnbindSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      unverifiedUnbindSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      authDiagnosticSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      lanPeerConnSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    unawaited(
      lanNetworkChangedSub?.cancel().catchError((Object _) {}) ??
          Future<void>.value(),
    );
    if (prevTransport != null) {
      unawaited(
        prevTransport
            .disconnect()
            .catchError((Object _) {})
            .then((_) => prevTransport.dispose())
            .catchError((Object _) {}),
      );
    }
  }

  void _resetCoViewDanmakuTracking() {
    _danmakuLocalAnchors.clear();
    _lastLocalDanmakuEmittedAtMs = null;
    _recentLocalDanmakuTimestamps.clear();
  }

  void _recordDanmakuAnchor(String danmakuId, int anchorMs) {
    final cleanId = danmakuId.trim();
    if (cleanId.isEmpty) return;
    if (_danmakuLocalAnchors.containsKey(cleanId)) return;
    while (_danmakuLocalAnchors.length >= CoupleSpaceStore._maxDanmakuAnchors) {
      _danmakuLocalAnchors.remove(_danmakuLocalAnchors.keys.first);
    }
    _danmakuLocalAnchors[cleanId] = anchorMs;
  }

  bool _isSafeCoViewDanmakuPayload({
    required String text,
    required String photoId,
    required String albumId,
    required String styleTag,
  }) {
    if (LanAddressGuard.containsVaultOrTraversal(text) ||
        LanAddressGuard.containsVaultOrTraversal(photoId) ||
        LanAddressGuard.containsVaultOrTraversal(albumId) ||
        LanAddressGuard.containsVaultOrTraversal(styleTag)) {
      return false;
    }
    if (!SyncSecurityGuard.validateTextValue(
          text,
          fieldPath: 'danmaku.text',
        ).isAllowed ||
        !SyncSecurityGuard.validateTextValue(
          photoId,
          fieldPath: 'danmaku.photoId',
        ).isAllowed ||
        !SyncSecurityGuard.validateTextValue(
          albumId,
          fieldPath: 'danmaku.albumId',
        ).isAllowed) {
      return false;
    }
    return true;
  }

  List<CoViewDanmaku> _mergeLiveDanmaku({
    required List<CoViewDanmaku> existing,
    required List<CoViewDanmaku> incoming,
    required int nowMs,
  }) {
    final byId = <String, CoViewDanmaku>{};
    void consider(CoViewDanmaku item) {
      if (item.danmakuId.trim().isEmpty) return;
      final cleanText = CoViewDanmaku.sanitizeText(item.text);
      if (cleanText.isEmpty) return;
      if (!_isSafeCoViewDanmakuPayload(
        text: cleanText,
        photoId: item.photoId,
        albumId: '',
        styleTag: item.styleTag,
      )) {
        return;
      }
      final anchorMs = danmakuLocalAnchorMs(item.danmakuId, item.emittedAtMs);
      final ttl = item.ttlMs > 0 ? item.ttlMs : CoViewDanmaku.defaultTtlMs;
      if (nowMs >= anchorMs + ttl) return;
      byId[item.danmakuId] = item.text == cleanText
          ? item
          : item.copyWith(text: cleanText);
    }

    for (final item in existing) {
      consider(item);
    }
    for (final item in incoming) {
      consider(item);
    }

    final merged = byId.values.toList()
      ..sort((a, b) {
        final anchorA = _danmakuLocalAnchors[a.danmakuId] ?? a.emittedAtMs;
        final anchorB = _danmakuLocalAnchors[b.danmakuId] ?? b.emittedAtMs;
        final byAnchor = anchorA.compareTo(anchorB);
        if (byAnchor != 0) return byAnchor;
        return a.danmakuId.compareTo(b.danmakuId);
      });
    if (merged.length > CoViewState.maxActiveDanmaku) {
      merged.removeRange(0, merged.length - CoViewState.maxActiveDanmaku);
    }
    return List<CoViewDanmaku>.unmodifiable(merged);
  }
}
