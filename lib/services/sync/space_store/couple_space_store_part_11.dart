part of '../couple_space_store.dart';

extension CoupleSpaceStorePart11 on CoupleSpaceStore {

  void _applyInboundCoViewSignal(
    CoViewState incoming, {
    String? authenticatedSenderMemberId,
    String? authenticatedSenderDeviceId,
  }) {
    if (!isPaired) return;
    final partner = _space.partner;
    if (partner == null) return;

    final authDeviceId = authenticatedSenderDeviceId?.trim() ?? '';
    final effectiveSender = authDeviceId.isNotEmpty
        ? authDeviceId
        : incoming.effectiveSenderDeviceId;
    if (effectiveSender.isEmpty || effectiveSender == _myDeviceId) return;

    // 吊销或重放拉黑设备的同屏信令一律硬拒。
    if (_mergeEngine.isDeviceRevoked(effectiveSender) ||
        _blockedReplayDeviceIds.contains(effectiveSender)) {
      return;
    }

    // 校验已认证成员身份属于 {me, partner} 白名单；若非认证流则反查设备归属，绝不允许伴侣伪造为 _myMemberId。
    final allowedMembers = <String>{_myMemberId, partner.memberId};
    final rawAuthMember = authenticatedSenderMemberId?.trim() ?? '';
    if (rawAuthMember.isNotEmpty && !allowedMembers.contains(rawAuthMember)) {
      return;
    }
    var resolvedAuthMemberId = rawAuthMember;
    if (resolvedAuthMemberId.isEmpty) {
      for (final m in _space.members) {
        if (m.devices.any((d) => d.deviceId == effectiveSender)) {
          resolvedAuthMemberId = m.memberId;
          break;
        }
      }
      if (resolvedAuthMemberId.isEmpty) {
        resolvedAuthMemberId = partner.memberId;
      }
    }

    // 防暗室路径/越界载荷混入入站同屏信令。
    if (LanAddressGuard.containsVaultOrTraversal(incoming.activePhotoId) ||
        LanAddressGuard.containsVaultOrTraversal(incoming.activeAlbumId)) {
      return;
    }

    final now = _nowMsProvider();
    // 入站同屏滑窗限流（单发件设备 1 秒内最多 24 帧），防御高频同屏洪泛 DoS。
    final senderTimestamps = _recentInboundCoViewBySender.putIfAbsent(
      effectiveSender,
      () => <int>[],
    );
    senderTimestamps.removeWhere(
      (ts) => ts > now || now - ts >= CoupleSpaceStore._inboundCoViewRateWindowMs,
    );
    if (senderTimestamps.length >= CoupleSpaceStore._inboundCoViewRateMaxPerSender) {
      return;
    }
    senderTimestamps.add(now);

    final current = _coViewState;
    final isFollowerFeedbackToMeAsLeader =
        current != null &&
        incoming.leaderDeviceId.trim() == _myDeviceId &&
        effectiveSender != _myDeviceId;

    // 强绑定 Leader 成员身份：非 Follower 反馈帧且发件人为伴侣时，严禁其伪造 leaderMemberId == _myMemberId。
    if (!isFollowerFeedbackToMeAsLeader &&
        resolvedAuthMemberId != _myMemberId) {
      final claimedLeaderMember = incoming.leaderMemberId.trim();
      if (claimedLeaderMember.isNotEmpty &&
          claimedLeaderMember != resolvedAuthMemberId) {
        return;
      }
    }

    final existingRipples = current?.liveRipplesAt(now) ?? <CoViewRipple>[];
    final existingRippleIds = existingRipples.map((r) => r.rippleId).toSet();
    final rippleById = <String, CoViewRipple>{
      for (final r in existingRipples) r.rippleId: r,
    };
    for (final r in incoming.activeRipples) {
      final cleanId = r.rippleId.trim();
      if (cleanId.isEmpty) continue;
      if (LanAddressGuard.containsVaultOrTraversal(r.label)) continue;
      final isFreshRipple =
          r.isActiveAt(now) ||
          (r.senderDeviceId != _myDeviceId &&
              (r.emittedAtMs - now).abs() <= 120000);
      if (!isFreshRipple) continue;
      // 对新出现的入站涟漪强制绑定发送者成员身份，防止伴侣冒充本机发射涟漪。
      if (!existingRippleIds.contains(cleanId) &&
          resolvedAuthMemberId.isNotEmpty &&
          r.senderMemberId.trim() != resolvedAuthMemberId) {
        continue;
      }
      final cleanLabel = SyncTextSanitizer.sanitizeSingleLine(
        r.label,
        maxGraphemes: 24,
      );
      rippleById[cleanId] = CoViewRipple(
        rippleId: cleanId,
        senderMemberId: r.senderMemberId,
        senderDeviceId: r.senderDeviceId,
        normalizedX: r.normalizedX,
        normalizedY: r.normalizedY,
        emittedAtMs: r.emittedAtMs,
        ttlMs: r.ttlMs,
        label: cleanLabel,
      );
    }

    final existingDanmaku = current?.activeDanmaku ?? const <CoViewDanmaku>[];
    final existingDanmakuIds = existingDanmaku
        .map((d) => d.danmakuId.trim())
        .toSet();
    final verifiedIncomingDanmaku = <CoViewDanmaku>[];
    for (final d in incoming.activeDanmaku) {
      final cleanId = d.danmakuId.trim();
      if (cleanId.isEmpty) continue;
      // 已经存在于本地历史列表中的弹幕（如 Follower 回显我方历史弹幕）放行；
      // 新出现的弹幕必须严格匹配已认证发件人成员身份，严防冒充发送者！
      if (!existingDanmakuIds.contains(cleanId) &&
          resolvedAuthMemberId.isNotEmpty &&
          d.senderMemberId.trim() != resolvedAuthMemberId) {
        continue;
      }
      verifiedIncomingDanmaku.add(d);
    }

    final mergedDanmaku = _mergeLiveDanmaku(
      existing: existingDanmaku,
      incoming: verifiedIncomingDanmaku,
      nowMs: now,
    );

    // 若本机当前是 Leader，且收到的是 Follower 发来的互动/进退帧（加入、涟漪、弹幕或主动离开），
    // 仅合并涟漪、弹幕与参与者集合，绝不覆写 Leader 本地的最新翻页、缩放与活跃状态。
    if (isFollowerFeedbackToMeAsLeader) {
      final leaderParticipants = <String>{
        ...current.participantDeviceIds,
        _myDeviceId,
      };
      if (incoming.isFollowing) {
        leaderParticipants.addAll(incoming.participantDeviceIds);
        leaderParticipants.add(effectiveSender);
      } else {
        leaderParticipants.remove(effectiveSender);
      }
      _coViewState = current.copyWith(
        updatedAtMs: now > current.updatedAtMs ? now : current.updatedAtMs,
        activeRipples: rippleById.values.toList(growable: false),
        activeDanmaku: mergedDanmaku,
        participantDeviceIds: leaderParticipants,
        signalSenderDeviceId: effectiveSender,
      );
      _notify();
      return;
    }

    // R3-P1-APP-01: 仅当本机之前已作为 Follower 加入同一活跃会话时才保留 _myDeviceId；
    // 收到伴侣 Leader 结束帧（isFollowing == false）时彻底清空参与者集合，杜绝首页横幅与药丸滞留。
    final Set<String> participants;
    if (!incoming.isFollowing) {
      participants = const <String>{};
    } else {
      final alreadyJoined =
          current != null &&
          current.isFollowing &&
          current.sessionId == incoming.sessionId &&
          current.participantDeviceIds.contains(_myDeviceId);
      participants = <String>{
        ...incoming.participantDeviceIds,
        if (incoming.leaderDeviceId.trim().isNotEmpty)
          incoming.leaderDeviceId.trim(),
        effectiveSender,
        if (alreadyJoined) _myDeviceId,
      };
    }

    _coViewState = incoming.copyWith(
      leaderMemberId: resolvedAuthMemberId.isNotEmpty
          ? resolvedAuthMemberId
          : incoming.leaderMemberId,
      activeRipples: rippleById.values.toList(growable: false),
      activeDanmaku: mergedDanmaku,
      participantDeviceIds: participants,
      signalSenderDeviceId: effectiveSender,
    );
    _notify();
  }

  void _handleCloudDiagnosticsEvent(
    CloudSyncTransport transport,
    CloudConnectionDiagnostics diag,
  ) {
    if (_disposed || !identical(_transport, transport)) return;
    _lastCloudDiagnostics = diag;
    final rawMsg = diag.lastErrorMessage?.trim() ?? '';
    if (diag.readiness == CloudReadinessState.deviceRevoked) {
      final formatted = rawMsg.isNotEmpty
          ? CoupleSpaceStore.formatTransportErrorMessage(rawMsg)
          : '当前设备云端会话已被吊销，请重新配对授权';
      _markCurrentDeviceRevoked(
        reason: formatted,
        sourceTransport: transport,
        flushImmediately: true,
      );
      _lastTransportDiagnosticError = formatted;
      _attentionReason = formatted;
      final inFlightConnect = _connectTransportInFlight;
      if (inFlightConnect == null) {
        final detachFuture = _detachRevokedCloudTransport(
          transport,
          diag,
          formatted,
        );
        _revokedDetachInFlight = detachFuture;
        unawaited(
          detachFuture.whenComplete(() {
            if (identical(_revokedDetachInFlight, detachFuture)) {
              _revokedDetachInFlight = null;
            }
          }),
        );
      } else {
        unawaited(
          clearPersistedCloudSession(spaceId: _space.spaceId)
              .catchError((Object _) {})
              .then((_) {
                if (!_disposed && identical(_transport, transport)) {
                  _lastCloudDiagnostics = diag;
                }
              }),
        );
        unawaited(
          inFlightConnect
              .catchError((Object _) => false)
              .whenComplete(() {
                if (!_disposed &&
                    identical(_transport, transport) &&
                    isCurrentDeviceRevoked) {
                  unawaited(
                    _detachRevokedCloudTransport(transport, diag, formatted),
                  );
                }
              }),
        );
      }
    } else if (diag.readiness == CloudReadinessState.sessionExpired ||
        diag.readiness == CloudReadinessState.backendReachableUnauthenticated) {
      if (rawMsg.isNotEmpty) {
        _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(rawMsg);
      }
      if (_unverifiedRemoteUnbindSignal == null && !_orphanNativeLockDetected) {
        _attentionReason =
            _lastTransportDiagnosticError ??
            (diag.readiness == CloudReadinessState.sessionExpired
                ? '云端登录会话已过期，请重新配对授权'
                : '云端服务可达，但尚未完成设备登录配对授权');
      }
    } else if (diag.readiness == CloudReadinessState.endpointUnreachable) {
      if (rawMsg.isNotEmpty) {
        _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(rawMsg);
      }
    } else if (diag.authenticated) {
      if (identical(transport, _revokedCloudTransport) ||
          _mergeEngine.isDeviceRevoked(_myDeviceId) ||
          _isPersistedDeviceRevokedForCurrentSpace) {
        // 严禁来自已吊销连接实例或任何迟到健康回调洗白撤权（仅显式云端重配入口可清撤权）。
        return;
      }
      _unverifiedCloudAuthSpaceId = '';
      if (isPaired && _space.spaceId.trim().isNotEmpty) {
        _cloudSessionEstablishedSpaceId = _space.spaceId.trim();
      }
      if (_unverifiedRemoteUnbindSignal == null && !_orphanNativeLockDetected) {
        _lastTransportDiagnosticError = null;
        _attentionReason = null;
      }
    }

    if (isPaired) {
      _space = _space.copyWith(syncStatus: _deriveHealthyStatus());
    }
    _notify();
  }

  Future<void> _detachRevokedCloudTransport(
    CloudSyncTransport transport,
    CloudConnectionDiagnostics diag,
    String formattedReason,
  ) async {
    final spaceId = _space.spaceId;
    try {
      await clearPersistedCloudSession(spaceId: spaceId);
    } catch (_) {}
    if (_disposed) return;
    if (identical(_transport, transport)) {
      await disconnectTransport(
        disposeTransport: false,
        preserveSavedTransportKind: true,
      );
    }
    if (_disposed) return;
    if (_transport == null && isPaired && isCurrentDeviceRevoked) {
      _lastCloudDiagnostics = diag;
      _lastTransportDiagnosticError = formattedReason;
      _attentionReason = formattedReason;
      _space = _space.copyWith(syncStatus: _deriveHealthyStatus());
      _notify();
    }
  }

  void _handleTransportConnectionState(SyncTransportConnectionState state) {
    if (!isPaired) {
      _setSyncStatus(CoupleSyncStatus.soloOffline);
      return;
    }
    switch (state) {
      case SyncTransportConnectionState.connected:
        if (_transport is! LanRealtimeTransport ||
            (_transport as LanRealtimeTransport).hasConnectedPeer) {
          if (_transport is! CloudSyncTransport ||
              (_transport as CloudSyncTransport).isAuthenticated) {
            _lastTransportDiagnosticError = null;
            if (_unverifiedRemoteUnbindSignal == null &&
                !_orphanNativeLockDetected) {
              _attentionReason = null;
            }
          }
        }
        _setSyncStatus(_deriveHealthyStatus());
      case SyncTransportConnectionState.syncing:
        _setSyncStatus(
          _transport?.kind == SyncTransportKind.webdav
              ? CoupleSyncStatus.webdavSyncing
              : _deriveHealthyStatus(),
        );
      case SyncTransportConnectionState.disconnected:
      case SyncTransportConnectionState.connecting:
      case SyncTransportConnectionState.unconfigured:
        if (_unverifiedRemoteUnbindSignal != null) {
          _setSyncStatus(CoupleSyncStatus.attentionNeeded);
          return;
        }
        if (_transport is CloudSyncTransport) {
          _setSyncStatus(_deriveHealthyStatus());
          return;
        }
        _setSyncStatus(
          _pendingOutboundOps.isNotEmpty
              ? CoupleSyncStatus.pendingOfflineQueue
              : CoupleSyncStatus.pairedIdle,
        );
      case SyncTransportConnectionState.error:
        // R3-P1-APP-05: 保留已有未验签解绑提示或精确诊断（如 CLOCK_SKEW），绝不被通用文案覆盖冲毁。
        if (_unverifiedRemoteUnbindSignal != null) {
          _setSyncStatus(CoupleSyncStatus.attentionNeeded);
          return;
        }
        final t = _transport;
        if (t is CloudSyncTransport &&
            t.readinessState == CloudReadinessState.endpointUnreachable) {
          _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
          return;
        }
        final existingDiag = _lastTransportDiagnosticError?.trim() ?? '';
        if (existingDiag.isNotEmpty) {
          _setAttention(existingDiag);
        } else if (_attentionReason == null ||
            _attentionReason!.trim().isEmpty) {
          _setAttention('同步传输通道发生连接异常，已切入离线待发保护');
        } else {
          _setSyncStatus(CoupleSyncStatus.attentionNeeded);
        }
    }
  }

  CoupleSyncStatus _deriveHealthyStatus() {
    if (!isPaired) return CoupleSyncStatus.soloOffline;
    if (_attentionReason != null) return CoupleSyncStatus.attentionNeeded;
    final t = _transport;
    if (t is CloudSyncTransport) {
      if (!t.isAuthenticated) {
        return switch (t.readinessState) {
          CloudReadinessState.sessionExpired ||
          CloudReadinessState.deviceRevoked ||
          CloudReadinessState.backendReachableUnauthenticated =>
            CoupleSyncStatus.attentionNeeded,
          CloudReadinessState.endpointUnreachable =>
            CoupleSyncStatus.pendingOfflineQueue,
          CloudReadinessState.spaceUnbound => CoupleSyncStatus.soloOffline,
          CloudReadinessState.unconfigured ||
          CloudReadinessState.authenticatedHttpOnly ||
          CloudReadinessState.authenticatedRealtime =>
            _pendingOutboundOps.isNotEmpty
                ? CoupleSyncStatus.pendingOfflineQueue
                : CoupleSyncStatus.pairedIdle,
        };
      }
      if (_pendingOutboundOps.isNotEmpty) {
        return CoupleSyncStatus.pendingOfflineQueue;
      }
      if (!t.connectionState.isReadyForTransfer) {
        return CoupleSyncStatus.pairedIdle;
      }
      return t.isRealtimeWebSocketLive
          ? CoupleSyncStatus.cloudRealtime
          : CoupleSyncStatus.pairedIdle;
    }
    if (_pendingOutboundOps.isNotEmpty) {
      return CoupleSyncStatus.pendingOfflineQueue;
    }
    if (t == null || !t.connectionState.isReadyForTransfer) {
      return CoupleSyncStatus.pairedIdle;
    }
    if (t is LanRealtimeTransport && !t.hasConnectedPeer) {
      return CoupleSyncStatus.pairedIdle;
    }
    return switch (t.kind) {
      SyncTransportKind.lan || SyncTransportKind.mock =>
        CoupleSyncStatus.lanRealtime,
      SyncTransportKind.webdav => CoupleSyncStatus.webdavSyncing,
      SyncTransportKind.cloud =>
        isCloudAuthenticated && isCloudRealtimeWebSocketLive
            ? CoupleSyncStatus.cloudRealtime
            : CoupleSyncStatus.pairedIdle,
      SyncTransportKind.none => CoupleSyncStatus.pairedIdle,
    };
  }

  void _setSyncStatus(CoupleSyncStatus next) {
    if (_space.syncStatus == next) return;
    _space = _space.copyWith(syncStatus: next);
    _notify();
  }

  void _setAttention(String reason) {
    _attentionReason = reason;
    if (isPaired) {
      _space = _space.copyWith(syncStatus: CoupleSyncStatus.attentionNeeded);
    }
    _notify();
  }

  void _syncSpaceAlbumMetaFromEngine() {
    _space = _space.copyWith(albumMetas: _mergeEngine.albums);
  }

  /// 将合并引擎中的 `deviceAnnounce` / `deviceRevoke`（含冷启持久化历史吊销集）同步回 `_space.members`（单成员 <= 5 台）。
  void _syncMemberDevicesFromEngine(List<SyncOp> appliedOps) {
    final revokedByMember = <String, Set<String>>{};
    for (final member in _space.members) {
      final persistedRevoked = _mergeEngine.revokedDeviceIdsForMember(
        member.memberId,
      );
      if (persistedRevoked.isNotEmpty) {
        revokedByMember
            .putIfAbsent(member.memberId, () => <String>{})
            .addAll(persistedRevoked);
      }
    }
    for (final op in appliedOps) {
      if (op.type == SyncOpType.deviceRevoke) {
        final devId = op.entityId.trim().isNotEmpty
            ? op.entityId.trim()
            : ((op.payload['deviceId'] as String?)?.trim() ?? '');
        if (devId.isNotEmpty) {
          revokedByMember
              .putIfAbsent(op.authorMemberId, () => <String>{})
              .add(devId);
        }
      }
    }

    final updatedMembers = _space.members
        .map((member) {
          final engineDevices = _mergeEngine.devicesForMember(member.memberId);
          final revoked = revokedByMember[member.memberId] ?? const <String>{};
          if (engineDevices.isEmpty && revoked.isEmpty) return member;

          final byId = <String, SyncDevice>{
            for (final d in member.devices)
              if (!revoked.contains(d.deviceId)) d.deviceId: d,
          };
          final liveOnlinePeerIds = hasLiveConnectedPeer
              ? _discoveredPeers
                    .where((p) => p.isOnline)
                    .map((p) => p.deviceId)
                    .toSet()
              : const <String>{};
          for (final dev in engineDevices) {
            if (revoked.contains(dev.deviceId)) {
              continue;
            }
            final isSelfDev = dev.deviceId == _myDeviceId;
            final isLiveOnline =
                isSelfDev || liveOnlinePeerIds.contains(dev.deviceId);
            if (byId.containsKey(dev.deviceId)) {
              final existing = byId[dev.deviceId]!;
              byId[dev.deviceId] = existing.copyWith(
                deviceName: dev.deviceName,
                formFactor: dev.formFactor,
                lastSeenAtMs: dev.lastSeenAtMs > existing.lastSeenAtMs
                    ? dev.lastSeenAtMs
                    : existing.lastSeenAtMs,
                isOnline: isLiveOnline,
                appVersion: dev.appVersion,
              );
            } else if (byId.length < CoupleMember.maxDevicesPerMember) {
              byId[dev.deviceId] = dev.copyWith(
                isCurrentDevice: isSelfDev,
                isOnline: isLiveOnline,
              );
            }
          }
          return member.copyWith(devices: byId.values.toList(growable: false));
        })
        .toList(growable: false);

    _space = _space.copyWith(members: updatedMembers);
  }

  void _trimPersonalLayerOps() {
    if (_personalLayerOps.length > CoupleSpaceStore._maxPersonalLayerOps) {
      _personalLayerOps.removeRange(
        0,
        _personalLayerOps.length - CoupleSpaceStore._maxPersonalLayerOps,
      );
    }
  }

  void _trimRawActivities() {
    if (_rawActivities.length > CoupleSpaceStore._maxRawActivities) {
      _rawActivities.removeRange(0, _rawActivities.length - CoupleSpaceStore._maxRawActivities);
    }
  }

  void _recordActivity({
    required CoupleActivityKind kind,
    required String actorMemberId,
    required String summaryText,
    required int atMs,
    String albumId = '',
    List<String> photoIds = const <String>[],
    String opId = '',
  }) {
    _rawActivities.add(
      CoupleActivityEvent(
        eventId: 'act_${atMs}_${++_localSeq}',
        kind: kind,
        actorMemberId: actorMemberId,
        albumId: albumId,
        targetPhotoIds: photoIds,
        summaryText: summaryText,
        firstAtMs: atMs,
        lastAtMs: atMs,
        mergedCount: 1,
        isRead: actorMemberId == _myMemberId,
        sourceOpIds: opId.isEmpty ? const <String>[] : <String>[opId],
      ),
    );
    _trimRawActivities();
    _activitiesRevision++;
  }

  void _recordRemoteActivityFromOp(SyncOp op, String canonicalId) {
    final albumId = CoupleSpaceStore._extractAlbumIdFromOp(op);
    final atMs = op.hlc.physicalMs;
    switch (op.type) {
      case SyncOpType.photoUpsert:
        _recordActivity(
          kind: CoupleActivityKind.photoAdded,
          actorMemberId: op.authorMemberId,
          albumId: albumId,
          photoIds: <String>[canonicalId],
          summaryText: 'Ta 添加了一张新照片',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.dualHeartToggle:
        if (op.payload['liked'] == true) {
          _recordActivity(
            kind: CoupleActivityKind.dualHeartUpdated,
            actorMemberId: op.authorMemberId,
            albumId: albumId,
            photoIds: <String>[canonicalId],
            summaryText: 'Ta 点亮了一颗心',
            atMs: atMs,
            opId: op.opId,
          );
        }
      case SyncOpType.diaryAppend:
        final hasVoice =
            (op.payload['voiceBlobHash'] as String?)?.isNotEmpty == true;
        _recordActivity(
          kind: hasVoice
              ? CoupleActivityKind.voiceNoteAdded
              : CoupleActivityKind.diaryEntryAdded,
          actorMemberId: op.authorMemberId,
          albumId: albumId,
          photoIds: <String>[
            (op.payload['photoId'] as String?) ?? canonicalId,
          ],
          summaryText: hasVoice ? 'Ta 留下了一段语音留声' : 'Ta 写下了一条交换日记',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.diaryHighlightUpdate:
        final rawHighlights = op.payload['highlights'];
        if (rawHighlights is List && rawHighlights.isNotEmpty) {
          _recordActivity(
            kind: CoupleActivityKind.diaryEntryAdded,
            actorMemberId: op.authorMemberId,
            albumId: albumId,
            photoIds: <String>[
              (op.payload['photoId'] as String?) ?? canonicalId,
            ],
            summaryText: 'Ta 标亮了交换日记里的重点句子',
            atMs: atMs,
            opId: op.opId,
          );
        }
      case SyncOpType.pinNoteUpsert:
        _recordActivity(
          kind: CoupleActivityKind.pinNoteAdded,
          actorMemberId: op.authorMemberId,
          albumId: albumId,
          photoIds: <String>[
            (op.payload['photoId'] as String?) ?? canonicalId,
          ],
          summaryText: 'Ta 贴上了一条照片角落微光批注',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.albumSurpriseReveal:
        _recordActivity(
          kind: CoupleActivityKind.surpriseRevealed,
          actorMemberId: op.authorMemberId,
          albumId: albumId,
          summaryText: 'Ta 揭晓了一本惊喜盲盒相册！',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.bucketPerspectiveUpsert:
        _recordActivity(
          kind: CoupleActivityKind.bucketNoteAdded,
          actorMemberId: op.authorMemberId,
          summaryText: 'Ta 点亮并记录了一件恋爱小事',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.capsuleDeliver:
        _recordActivity(
          kind: CoupleActivityKind.capsuleDelivered,
          actorMemberId: op.authorMemberId,
          summaryText: 'Ta 远程投递了一封火漆时间胶囊',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.deviceAnnounce:
        final actorName =
            _space.findMember(op.authorMemberId)?.displayName ??
            (op.payload['memberDisplayName'] as String?)?.trim() ??
            'Ta';
        final devName =
            (op.payload['deviceName'] as String?)?.trim().isNotEmpty == true
            ? (op.payload['deviceName'] as String).trim()
            : '新设备';
        final ff = DeviceFormFactor.fromStorage(
          op.payload['formFactor'] as String?,
        );
        _recordActivity(
          kind: CoupleActivityKind.deviceJoined,
          actorMemberId: op.authorMemberId,
          summaryText:
              '$actorName 新增了授权设备「$devName（${ff.label}）」· 可在成员与设备中随时核查',
          atMs: atMs,
          opId: op.opId,
        );
      case SyncOpType.deviceRevoke:
        final actorName =
            _space.findMember(op.authorMemberId)?.displayName ??
            (op.payload['memberDisplayName'] as String?)?.trim() ??
            'Ta';
        final devName =
            (op.payload['deviceName'] as String?)?.trim().isNotEmpty == true
            ? (op.payload['deviceName'] as String).trim()
            : '旧设备';
        _recordActivity(
          kind: CoupleActivityKind.deviceJoined,
          actorMemberId: op.authorMemberId,
          summaryText: '$actorName 移除了授权设备「$devName」',
          atMs: atMs,
          opId: op.opId,
        );
      default:
        break;
    }
  }

  void _notify() {
    if (!_disposed) {
      _emitFineGrainedSignals();
      _notifyStoreChanged();
      _schedulePersist();
    }
  }
}
