part of '../couple_space_store.dart';

extension CoupleSpaceStorePart06 on CoupleSpaceStore {

  /// 为当前成员添加第二台授权设备（如手机 + 平板，不占用伴侣成员名额）。
  ///
  /// V11.2 强制约束单成员 `<= 5` 台设备，并在已配对态自动发出 `deviceAnnounce` 透明公示给伴侣端。
  SyncDevice addMyAdditionalDevice({
    required String deviceName,
    required DeviceFormFactor formFactor,
    String? deviceId,
    String? publicKeyB64,
  }) {
    SyncSecurityGuard.assertSafeText(deviceName, fieldPath: 'deviceName');
    if (deviceId != null) {
      SyncSecurityGuard.assertSafeText(deviceId, fieldPath: 'deviceId');
    }
    final now = _nowMsProvider();
    final me = _ensureMeMember();
    final resolvedDeviceId = (deviceId != null && deviceId.trim().isNotEmpty)
        ? deviceId.trim()
        : 'dev_${SyncCryptoHelper.randomTokenB64(8)}';
    final alreadyExists = me.devices.any((d) => d.deviceId == resolvedDeviceId);
    if (!alreadyExists && me.devices.length >= CoupleMember.maxDevicesPerMember) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.deviceLimitReached,
        message:
            '单成员最多授权 ${CoupleMember.maxDevicesPerMember} 台设备，拒绝新增第 ${me.devices.length + 1} 台设备',
        currentSpaceId: _space.spaceId,
        currentPartnerName: _space.partner?.displayName ?? 'Ta',
      );
    }

    final newDevice = SyncDevice(
      deviceId: resolvedDeviceId,
      memberId: me.memberId,
      deviceName: deviceName,
      formFactor: formFactor,
      publicKeyB64: (publicKeyB64 != null && publicKeyB64.trim().isNotEmpty)
          ? publicKeyB64.trim()
          : SyncCryptoHelper.randomTokenB64(24),
      addedAtMs: now,
      lastSeenAtMs: now,
      isCurrentDevice: false,
      isOnline: true,
      appVersion: '11.2.0',
    );

    final updatedDevices = <SyncDevice>[
      ...me.devices.where((d) => d.deviceId != newDevice.deviceId),
      newDevice,
    ];
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == me.memberId
              ? m.copyWith(devices: updatedDevices)
              : m,
        )
        .toList(growable: false);

    _space = _space.copyWith(members: updatedMembers);
    String announceOpId = '';
    if (isPaired) {
      final announceOp = _buildLocalOp(
        type: SyncOpType.deviceAnnounce,
        entityId: newDevice.deviceId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'memberId': _myMemberId,
          'memberDisplayName': me.displayName,
          'deviceId': newDevice.deviceId,
          'deviceName': newDevice.deviceName,
          'formFactor': newDevice.formFactor.storageValue,
          'publicKeyB64': newDevice.publicKeyB64,
          'addedAtMs': now,
          'appVersion': newDevice.appVersion,
        },
      );
      announceOpId = announceOp.opId;
      _mergeEngine.applyOp(announceOp, throwOnSecurityViolation: false);
      _enqueueOutboundIfPaired(announceOp);
      unawaited(_tryImmediateFlush());
    }
    _recordActivity(
      kind: CoupleActivityKind.deviceJoined,
      actorMemberId: _myMemberId,
      summaryText: '绑定了新设备「$deviceName（${formFactor.label}）」',
      atMs: now,
      opId: announceOpId,
    );
    _notify();
    return newDevice;
  }

  /// 契约 E：单成员设备管理公开入口（供 Hub / 协作中心提供满 5 设备时的移除入口）。
  Future<bool> revokeMyDevice(String deviceId, {String reason = ''}) =>
      revokeMyAdditionalDevice(deviceId, reason: reason);

  /// 移除本成员名下一台非当前设备，并在已配对态向伴侣同步 `deviceRevoke` 审计通知与云端即刻踢断。
  Future<bool> revokeMyAdditionalDevice(
    String deviceId, {
    String reason = '',
  }) async {
    final cleanId = deviceId.trim();
    if (cleanId.isEmpty || cleanId == _myDeviceId) return false;
    final me = _space.me;
    if (me == null) return false;
    final target = me.findDevice(cleanId);
    if (target == null) return false;

    final now = _nowMsProvider();
    final updatedDevices = me.devices
        .where((d) => d.deviceId != cleanId)
        .toList(growable: false);
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == me.memberId
              ? m.copyWith(devices: updatedDevices)
              : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);

    if (isPaired) {
      final revokeOp = _buildLocalOp(
        type: SyncOpType.deviceRevoke,
        entityId: cleanId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'memberId': _myMemberId,
          'memberDisplayName': me.displayName,
          'deviceId': cleanId,
          'deviceName': target.deviceName,
          'revokedAtMs': now,
          if (reason.trim().isNotEmpty) 'reason': reason.trim(),
        },
      );
      await _commitLocalOp(revokeOp);
      final activeTransport = _transport;
      if (activeTransport != null) {
        unawaited(
          activeTransport
              .revokeRemoteDevice(
                spaceId: _space.spaceId,
                targetDeviceId: cleanId,
                reason: reason,
              )
              .catchError((Object _) => false),
        );
      }
    } else {
      _notify();
    }
    return true;
  }

  /// 体面解绑：
  /// 1. 在断开传输与销毁主密钥**之前**，用当前有效主密钥加密签发不可伪造 `spaceUnbind` 操作，
  ///    并在 [notifyTimeout]（默认 `2.5s`）内尽力推送给伴侣（LAN/Cloud 毫秒送达、WebDAV 持久化落盘）；
  /// 2. 登记旧空间哈希墓碑通知原生局域网通道（日后原伴侣重连明确回 `410 SPACE_UNBOUND`）；
  /// 3. 随后断开通道、清零密钥材料、恢复 0 外联休眠，并 100% 完整保留本地照片/交换日记/批注/百事志副本。
  Future<void> gracefulUnbind({
    bool keepCompleteLocalCopy = true,
    Duration notifyTimeout = const Duration(milliseconds: 2500),
    String reason = '',
  }) {
    final inFlight = _unbindInFlight;
    if (inFlight != null) return inFlight;
    final future = _gracefulUnbindImpl(
      keepCompleteLocalCopy: keepCompleteLocalCopy,
      notifyTimeout: notifyTimeout,
      reason: reason,
    );
    _unbindInFlight = future;
    return future.whenComplete(() {
      if (identical(_unbindInFlight, future)) {
        _unbindInFlight = null;
      }
    });
  }

  Future<void> _gracefulUnbindImpl({
    required bool keepCompleteLocalCopy,
    required Duration notifyTimeout,
    required String reason,
  }) async {
    final now = _nowMsProvider();
    final oldSpaceId = _space.spaceId;
    final oldSpaceName = _space.spaceName;
    final wasPaired = isPaired;
    final meOnly = _ensureMeMember();
    final activeTransportSnapshot = _transport;
    final bool canNotifyRemoteNow =
        !isOutboundSyncBlocked &&
        activeTransportSnapshot != null &&
        (activeTransportSnapshot is! LanRealtimeTransport ||
            activeTransportSnapshot.hasConnectedPeer);
    final bool isDisconnectedCloudOrWebDav =
        activeTransportSnapshot != null &&
        (activeTransportSnapshot.kind == SyncTransportKind.webdav ||
            activeTransportSnapshot.kind == SyncTransportKind.cloud) &&
        !activeTransportSnapshot.connectionState.isReadyForTransfer;
    final Duration effectiveNotifyTimeout = isDisconnectedCloudOrWebDav
        ? (notifyTimeout < const Duration(milliseconds: 600)
              ? notifyTimeout
              : const Duration(milliseconds: 600))
        : notifyTimeout;

    if (wasPaired && oldSpaceId.isNotEmpty) {
      // 第 1 步（先发解绑信封，再断网清密钥）：仅当传输可达时推送；离线单边解绑零等待瞬间成功！
      // V11.2 冷启动修复：使用 hasActiveSpaceKey 驱动原生 Keystore 加密发包，不再因内存明文为空静默跳过！
      // P2-APP-03：WebDAV/Cloud 处于非连接态时并发发送并缩短超时，避免主动解绑顺序卡等 2×2.5s。
      Future<void> pushUnbindEnvelopeTask() async {
        if (!canNotifyRemoteNow || !hasActiveSpaceKey) return;
        final unbindOp = _buildLocalOp(
          type: SyncOpType.spaceUnbind,
          entityId: oldSpaceId,
          layer: SpaceIsolationLayer.shared,
          payload: <String, Object?>{
            'spaceId': oldSpaceId,
            'spaceTitle': oldSpaceName,
            'initiatorMemberId': _myMemberId,
            'initiatorDisplayName': meOnly.displayName,
            'unboundAtMs': now,
            'keepCompleteLocalCopy': keepCompleteLocalCopy,
            'reason': reason,
          },
        );
        if (SyncSecurityGuard.validateOp(unbindOp).isAllowed) {
          _mergeEngine.applyOp(unbindOp, throwOnSecurityViolation: false);
          try {
            final envelope = await _sealEnvelope(<SyncOp>[unbindOp]);
            await activeTransportSnapshot
                .pushEnvelopes(<SyncEnvelopeV1>[envelope])
                .timeout(effectiveNotifyTimeout);
          } catch (_) {
            // 推送失败或超时绝不阻塞本地体面解绑；由上行解绑接口与墓碑兜底。
          }
        }
      }

      Future<void> notifyRemoteUnbindTask() async {
        if (!canNotifyRemoteNow) return;
        String unbindProof = '';
        Uint8List? encryptedTombstoneBytes;
        if (hasActiveSpaceKey) {
          try {
            unbindProof = await _computeCloudUnbindProofSafe(
              spaceId: oldSpaceId,
              unboundByMemberId: _myMemberId,
              unboundAtMs: now,
            );
          } catch (_) {}
          if (activeTransportSnapshot.kind == SyncTransportKind.webdav) {
            try {
              final plainTombstone = Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'protocolVersion': kCoupleSyncProtocolVersion,
                    'status': RemoteUnbindSignal.errorCodeSpaceUnbound,
                    'spaceId': oldSpaceId,
                    'spaceIdHash': SyncCryptoHelper.lanSpaceIdHash(oldSpaceId),
                    'initiatorMemberId': _myMemberId,
                    'initiatorDisplayName': meOnly.displayName,
                    'unboundAtMs': now,
                    'reason': reason,
                    if (unbindProof.isNotEmpty) 'unbindProof': unbindProof,
                  }),
                ),
              );
              encryptedTombstoneBytes = await encryptMediaBlob(
                blobHash: SyncCryptoHelper.sha256Hex(
                  'withyou:v11.2:webdav_unbind_tombstone|${oldSpaceId.trim()}',
                ),
                plainBytes: plainTombstone,
              );
            } catch (_) {}
          }
        }
        try {
          await activeTransportSnapshot
              .notifySpaceUnbound(
                spaceId: oldSpaceId,
                initiatorMemberId: _myMemberId,
                initiatorDisplayName: meOnly.displayName,
                unboundAtMs: now,
                reason: reason,
                unbindProof: unbindProof,
                encryptedTombstoneBytes: encryptedTombstoneBytes,
              )
              .timeout(effectiveNotifyTimeout);
        } catch (_) {
          // 网络不可达或超时绝不阻塞体面解绑收口。
        }
      }

      if (isDisconnectedCloudOrWebDav) {
        await Future.wait<void>(<Future<void>>[
          pushUnbindEnvelopeTask(),
          notifyRemoteUnbindTask(),
        ]);
      } else {
        await pushUnbindEnvelopeTask();
        await notifyRemoteUnbindTask();
        // 在线实时解绑后给底层 TCP/WS 极短优雅 flush 窗口，确保对端及时收到解绑控制帧。
        if (canNotifyRemoteNow &&
            (activeTransportSnapshot.kind == SyncTransportKind.lan ||
                activeTransportSnapshot.kind == SyncTransportKind.cloud)) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
      }

      // 第 2 步：在清除 Keystore 主密钥之前通知原生局域网通道登记已解绑空间哈希墓碑
      // （必含 spaceId 派生 unbindKey 以签发 X-WithYou-Unbind-Proof）。
      await _tryNativeMarkSpaceUnboundTombstone(oldSpaceId);
    }

    // 第 3 步：清理云端安全存储会话凭据、断开连接、销毁旧主密钥与排他锁、清理待发队列并完整保留本地回忆副本。
    if (activeTransportSnapshot is CloudSyncTransport) {
      try {
        await activeTransportSnapshot.clearPersistedSession(
          spaceId: oldSpaceId.isNotEmpty ? oldSpaceId : null,
        );
      } catch (_) {}
    }
    await clearPersistedCloudSession(spaceId: oldSpaceId);
    await disconnectTransport(disposeTransport: true);
    if (oldSpaceId.isNotEmpty && !oldSpaceId.startsWith('solo_')) {
      final clearedById = await _tryNativeClearSpaceKey(oldSpaceId);
      if (!clearedById || _orphanNativeLockDetected) {
        await _tryNativeForceResetOrphanLock(reason: 'graceful_unbind_cleanup');
      }
    } else {
      await _tryNativeForceResetOrphanLock(reason: 'graceful_unbind_cleanup');
    }
    _lastTransportDiagnosticError = null;
    _lastCloudDiagnostics = null;
    _clearWebDavFailure();
    // 解绑绝不洗白已记录的历史撤权空间集合与原生独立撤权围栏，防止旧快照复活已撤权设备。
    _revokedDeviceSpaceId = '';
    _revokedDeviceReason = null;
    _cloudSessionEstablishedSpaceId = '';
    _unverifiedCloudAuthSpaceId = '';
    _revokedCloudTransport = null;
    _hasLocalPartnerAlias = false;
    _pendingPairingGeneration += 1;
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
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    _loadFailed = false;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _coViewState = null;
    _resetCoViewDanmakuTracking();
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = null;

    if (!keepCompleteLocalCopy) {
      _mergeEngine.reset();
    }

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
      unboundAtMs: now,
      clearPartnerUnboundNotice: true,
      clearExclusiveBindingLock: true,
      clearPendingInviteMeta: true,
    );

    _recordActivity(
      kind: CoupleActivityKind.spaceUnbound,
      actorMemberId: _myMemberId,
      summaryText: keepCompleteLocalCopy
          ? '已体面解绑双人空间，完整记忆副本已安全留存在本地'
          : '已解绑双人空间',
      atMs: now,
    );
    _notify();
    if (enableDiskPersistence) {
      await flushChanges();
    }
  }

  // ==================== 传输通道连接、省流策略与流量审计 ====================

  /// 切换 3 档省流同步策略（默认 `fastSaver`）。
  void setBandwidthPolicy(SyncBandwidthPolicy policy) {
    if (_space.bandwidthPolicy == policy) return;
    _space = _space.copyWith(bandwidthPolicy: policy);
    _notify();
  }

  /// 连接可插拔传输通道。
  ///
  /// 安全红线：若当前处于单人未配对或已解绑态，严格拒绝联网并返回 `false`，保证 0 字节外联。
  Future<bool> connectTransport(
    CoupleSyncTransport transport, {
    SyncTransportConfig? configOverride,
    bool? isTemporaryFallback,
  }) {
    return _connectTransportInternal(
      transport,
      configOverride: configOverride,
      isTemporaryFallback: isTemporaryFallback,
      allowRevokedCloudReauth: false,
    );
  }

  Future<bool> _connectTransportInternal(
    CoupleSyncTransport transport, {
    SyncTransportConfig? configOverride,
    bool? isTemporaryFallback,
    required bool allowRevokedCloudReauth,
  }) async {
    if (!isPaired || _disposed) {
      // 严守单人未配对 0 外联铁律：绝不调用 transport.connect。
      return false;
    }
    _rebaseLocalPoisonedClocksIfNeeded();
    if (_mergeEngine.isDeviceRevoked(_myDeviceId)) {
      // 本设备已在合并引擎中被主设备永久吊销，严禁通过任何通道（含 Cloud/LAN/WebDAV）外联。
      return false;
    }
    final bool allowCloudReauth =
        allowRevokedCloudReauth && transport is CloudSyncTransport;
    if (isCurrentDeviceRevoked && !allowCloudReauth) {
      // 严守设备吊销撤权红线：除正式云端重新配对入口外，绝不允许已吊销设备通过任意通道（含新 Cloud 实例/LAN/WebDAV）外联或洗白撤权态。
      return false;
    }
    if (isCloudAuthorizationUnverified && transport is! CloudSyncTransport) {
      // 冷启授权尚未获云端权威确认前，严禁绕行 LAN/WebDAV 外发。
      return false;
    }
    final Object? rawReauthToken =
        configOverride?.extra[CoupleSpaceStore.webDavReauthTokenExtraKey];
    if (transport.kind == SyncTransportKind.webdav &&
        rawReauthToken is int &&
        configOverride != null) {
      return _connectStagedWebDavReauth(
        transport,
        configOverride: configOverride,
        reauthToken: rawReauthToken,
      );
    }
    final previousConnect = _connectTransportInFlight;
    if (previousConnect != null) {
      try {
        await previousConnect;
      } catch (_) {}
    }
    if (!isPaired || _disposed) return false;
    if (_mergeEngine.isDeviceRevoked(_myDeviceId)) return false;
    if (isCurrentDeviceRevoked && !allowCloudReauth) return false;

    final future = _connectTransportImpl(
      transport,
      configOverride: configOverride,
      isTemporaryFallback: isTemporaryFallback,
      allowRevokedCloudReauth: allowCloudReauth,
    );
    _connectTransportInFlight = future;
    return future.whenComplete(() {
      if (identical(_connectTransportInFlight, future)) {
        _connectTransportInFlight = null;
      }
    });
  }

  Future<bool> _connectTransportImpl(
    CoupleSyncTransport transport, {
    SyncTransportConfig? configOverride,
    bool? isTemporaryFallback,
    bool allowRevokedCloudReauth = false,
  }) async {
    if (!isPaired || _disposed) {
      return false;
    }
    if (_mergeEngine.isDeviceRevoked(_myDeviceId)) {
      return false;
    }
    final bool allowCloudReauth =
        allowRevokedCloudReauth && transport is CloudSyncTransport;
    if (isCurrentDeviceRevoked && !allowCloudReauth) {
      return false;
    }
    if (isCloudAuthorizationUnverified && transport is! CloudSyncTransport) {
      return false;
    }
    if (transport is CloudSyncTransport &&
        identical(transport, _revokedCloudTransport) &&
        isCurrentDeviceRevoked) {
      return false;
    }
    // 在断开旧通道清空 _lastCloudDiagnostics 之前，先判定本次 LAN 建连是否属于保留 Cloud 首选的临时回退。
    final bool preservePreferredCloud = _shouldPreservePreferredCloudKind(
      transport,
      isTemporaryFallback: isTemporaryFallback,
    );
    if (transport.kind == SyncTransportKind.webdav) {
      _clearWebDavFailure();
    }

    if (!identical(_transport, transport)) {
      await disconnectTransport(preserveSavedTransportKind: true);
    } else {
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
      final cloudDiagSub = _cloudDiagnosticsSub;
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
      _cloudDiagnosticsSub = null;
      await Future.wait<void>(<Future<void>>[
        if (envSub != null) envSub.cancel().catchError((Object _) {}),
        if (coViewSub != null) coViewSub.cancel().catchError((Object _) {}),
        if (authCoViewSub != null)
          authCoViewSub.cancel().catchError((Object _) {}),
        if (trafficSub != null) trafficSub.cancel().catchError((Object _) {}),
        if (connSub != null) connSub.cancel().catchError((Object _) {}),
        if (peersSub != null) peersSub.cancel().catchError((Object _) {}),
        if (remoteUnbindSub != null)
          remoteUnbindSub.cancel().catchError((Object _) {}),
        if (unverifiedUnbindSub != null)
          unverifiedUnbindSub.cancel().catchError((Object _) {}),
        if (authDiagnosticSub != null)
          authDiagnosticSub.cancel().catchError((Object _) {}),
        if (lanPeerConnSub != null)
          lanPeerConnSub.cancel().catchError((Object _) {}),
        if (lanNetworkChangedSub != null)
          lanNetworkChangedSub.cancel().catchError((Object _) {}),
        if (cloudDiagSub != null)
          cloudDiagSub.cancel().catchError((Object _) {}),
      ]);
    }
    if (!isPaired || _disposed) {
      return false;
    }

    final currentDev = _ensureMeMember().findDevice(_myDeviceId);
    final partnerMemberId = _space.partner?.memberId.trim() ?? '';
    final baseConfig =
        configOverride ??
        SyncTransportConfig(
          spaceId: _space.spaceId,
          memberId: _myMemberId,
          deviceId: _myDeviceId,
          deviceName: currentDev?.deviceName ?? '我的设备',
          bandwidthPolicy: _space.bandwidthPolicy,
        );
    final mergedExtra = <String, Object?>{
      ...baseConfig.extra,
      if (partnerMemberId.isNotEmpty &&
          (baseConfig.extra['partnerMemberId'] as String?)?.trim().isNotEmpty !=
              true)
        'partnerMemberId': partnerMemberId,
      if (transport.kind == SyncTransportKind.webdav &&
          _canFallbackToPureMemoryCrypto &&
          _spaceKeyMaterial.isNotEmpty &&
          (baseConfig.extra['spaceKeyMaterial'] as String?)?.isNotEmpty != true)
        'spaceKeyMaterial': _spaceKeyMaterial,
    };
    final config = SyncTransportConfig(
      spaceId: baseConfig.spaceId,
      memberId: baseConfig.memberId,
      deviceId: baseConfig.deviceId,
      deviceName: baseConfig.deviceName,
      endpointUrl: baseConfig.endpointUrl,
      lanHost: baseConfig.lanHost,
      lanPort: baseConfig.lanPort,
      lanCandidateHosts: baseConfig.lanCandidateHosts,
      webdavBaseUrl: baseConfig.webdavBaseUrl,
      webdavUsername: baseConfig.webdavUsername,
      webdavRootPath: baseConfig.webdavRootPath,
      cloudBaseUrl: baseConfig.cloudBaseUrl,
      sessionToken: baseConfig.sessionToken,
      bandwidthPolicy: baseConfig.bandwidthPolicy,
      onWifi: baseConfig.onWifi,
      extra: mergedExtra,
    );

    if (isCloudAuthorizationUnverified) {
      final endpoint = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
        config.cloudBaseUrl ?? config.endpointUrl,
      );
      if (transport is! CloudSyncTransport ||
          config.spaceId != _space.spaceId ||
          config.memberId != _myMemberId ||
          config.deviceId != _myDeviceId ||
          endpoint == null ||
          endpoint != savedCloudEndpointUrl) {
        return false;
      }
    }
    _transportSessionGeneration += 1;
    _transport = transport;
    _activeTransportConfig = _sanitizeConfigForActiveMeta(config);
    _unverifiedRemoteUnbindSignal = null;
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;

    _trafficSub = transport.trafficEvents.listen((event) {
      _trafficAudit = _trafficAudit.record(
        event.toAuditEntry(),
        isSoloMode: !isPaired,
      );
      _notify();
    });

    _connStateSub = transport.connectionStateStream.listen((state) {
      _handleTransportConnectionState(state);
    });

    _peersSub = transport.discoveredPeers.listen((peers) {
      _discoveredPeers = List<SyncPeerPresence>.unmodifiable(peers);
      _notify();
    });

    _envelopeSub = transport.inboundEnvelopes.listen((envelope) {
      unawaited(_handleInboundEnvelope(envelope, transport: transport));
    });

    final authCoViewStream = transport.authenticatedInboundCoViewSignalsOrNull;
    if (authCoViewStream != null) {
      _authCoViewSub = authCoViewStream.listen((authSignal) {
        _applyInboundCoViewSignal(
          authSignal.state,
          authenticatedSenderMemberId: authSignal.authenticatedSenderMemberId,
          authenticatedSenderDeviceId: authSignal.authenticatedSenderDeviceId,
        );
      });
    } else {
      _coViewSub = transport.inboundCoViewSignals.listen((signal) {
        _applyInboundCoViewSignal(signal);
      });
    }

    _remoteUnbindSub = transport.remoteUnbindSignals.listen((signal) {
      unawaited(_handleRemoteUnbindSignal(signal));
    });

    if (transport is CloudSyncTransport) {
      _cloudDiagnosticsSub = transport.diagnosticsStream.listen((diag) {
        _handleCloudDiagnosticsEvent(transport, diag);
      });
    }

    if (transport is LanRealtimeTransport) {
      transport.onPeerSyncHelloEvent = _handleLanSyncHelloEvent;
      if (transport.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        transport.onPeerSyncHelloReceived = null;
      }
      _unverifiedUnbindSub = transport.unverifiedRemoteUnbindNotices.listen((
        signal,
      ) {
        if (_disposed || !isPaired || !identical(_transport, transport)) return;
        if (signal.spaceId.trim().isNotEmpty &&
            signal.spaceId.trim() != _space.spaceId) {
          return;
        }
        // R2-P0-APP-01：严格保留防 DoS 不主动拆连契约，仅挂起未验签解绑确认横幅供用户显式核实。
        _unverifiedRemoteUnbindSignal = signal;
        _attentionReason =
            '检测到伴侣可能已离线解除绑定，但缺少密码学证明；核实后可在下方手动解除并保留全部本地回忆';
        _space = _space.copyWith(syncStatus: CoupleSyncStatus.attentionNeeded);
        _notify();
      });
      _authDiagnosticSub = transport.authDiagnosticEvents.listen((event) {
        if (_disposed || !isPaired || !identical(_transport, transport)) return;
        final rawMsg = event.message.trim().isNotEmpty
            ? event.message.trim()
            : event.code.trim();
        if (rawMsg.isEmpty) return;
        final formatted = CoupleSpaceStore.formatTransportErrorMessage(rawMsg);
        _lastTransportDiagnosticError = formatted;
        if (event.code.toUpperCase().contains('CLOCK_SKEW')) {
          _attentionReason = formatted;
        }
        _notify();
      });
      _lanPeerConnSub = transport.peerConnectionEvents.listen((event) {
        _handleLanPeerConnectionEvent(transport, event);
      });
      _lanNetworkChangedSub = transport.networkChangedEvents.listen((event) {
        if (_disposed || !identical(_transport, transport)) return;
        _lanNetworkRevision += 1;
        _emitFineGrainedSignals();
        _notifyStoreChanged();
        if (isPaired &&
            !isCurrentDeviceRevoked &&
            !isOutboundSyncBlocked &&
            !hasLiveConnectedPeer) {
          unawaited(ensureLanListeningOrRescan());
        }
      });
    }

    bool ok;
    try {
      ok = await transport.connect(config);
    } on LanClockSkewException catch (e) {
      _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(e.message);
      _attentionReason = _lastTransportDiagnosticError;
      if (identical(_transport, transport)) {
        await disconnectTransport(
          disposeTransport: false,
          preserveSavedTransportKind: true,
        );
      }
      return false;
    } catch (e) {
      final rawErr = transport is LanRealtimeTransport
          ? (transport.lastConnectError?.trim() ?? '')
          : (transport is WebDavSyncTransport
                ? (transport.lastErrorMessage?.trim() ?? '')
                : '');
      final errText = rawErr.isNotEmpty ? rawErr : e.toString();
      if (errText.trim().isNotEmpty) {
        _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(errText);
      }
      if (transport is CloudSyncTransport) {
        _lastCloudDiagnostics = transport.diagnostics;
      }
      final bool wasWebDav = transport.kind == SyncTransportKind.webdav;
      final int? failedWebDavStatus = transport is WebDavSyncTransport
          ? (transport.lastStatusCode ??
                (transport.lastStatusCodeWasZero ? 0 : null))
          : null;
      final String? failedWebDavCode = transport is WebDavSyncTransport
          ? transport.lastErrorCode
          : (e is PlatformException ? e.code : 'webdav_connect_exception');
      final String failedWebDavMsg = errText.trim().isNotEmpty
          ? errText.trim()
          : '无法连接加密网盘服务';
      if (identical(_transport, transport)) {
        await disconnectTransport(
          disposeTransport: false,
          preserveSavedTransportKind: true,
        );
      }
      if (wasWebDav && !_disposed && _transport == null) {
        _recordWebDavFailure(
          statusCode: failedWebDavStatus,
          errorCode: failedWebDavCode,
          errorMessage: failedWebDavMsg,
        );
        _notify();
      }
      return false;
    }

    // 若建连握手期间已触发 410 SPACE_UNBOUND 墓碑收口，先等待收口彻底完成且绝不覆写状态。
    if (_remoteUnbindInFlight != null) {
      await _remoteUnbindInFlight;
    }
    if (!isPaired || _disposed || !identical(_transport, transport)) {
      return false;
    }
    if (!ok) {
      CloudConnectionDiagnostics? failedCloudDiag;
      ({int? statusCode, String? errorCode, String? errorMessage})?
      failedWebDavDiag;
      if (transport is CloudSyncTransport) {
        failedCloudDiag = transport.diagnostics;
        final rawMsg = failedCloudDiag.lastErrorMessage?.trim() ?? '';
        if (rawMsg.isNotEmpty) {
          _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(rawMsg);
        }
        if (failedCloudDiag.readiness == CloudReadinessState.deviceRevoked) {
          _markCurrentDeviceRevoked(
            reason:
                _lastTransportDiagnosticError ?? '当前设备云端会话已被吊销，请重新配对授权',
            sourceTransport: transport,
            flushImmediately: false,
          );
          await clearPersistedCloudSession(spaceId: _space.spaceId);
          _attentionReason =
              _lastTransportDiagnosticError ?? '当前设备云端会话已被吊销，请重新配对授权';
          await _persistRevocationImmediately();
        } else if (failedCloudDiag.readiness ==
                CloudReadinessState.sessionExpired ||
            failedCloudDiag.readiness ==
                CloudReadinessState.backendReachableUnauthenticated) {
          _attentionReason =
              _lastTransportDiagnosticError ?? '云端服务可达，但尚未完成设备登录配对授权';
        }
      } else if (transport.kind == SyncTransportKind.webdav) {
        final dav = transport is WebDavSyncTransport ? transport : null;
        failedWebDavDiag = (
          statusCode: dav?.lastStatusCode ??
              (dav?.lastStatusCodeWasZero == true ? 0 : null),
          errorCode: dav?.lastErrorCode ?? 'webdav_connect_failed',
          errorMessage: dav?.lastErrorMessage ?? '无法连接加密网盘服务',
        );
        if (failedWebDavDiag.errorMessage != null &&
            failedWebDavDiag.errorMessage!.isNotEmpty) {
          _lastTransportDiagnosticError = failedWebDavDiag.errorMessage;
        }
      } else if (transport is LanRealtimeTransport) {
        final rawErr = transport.lastConnectError?.trim() ?? '';
        if (rawErr.isNotEmpty) {
          _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(rawErr);
          if (transport.hasClockSkewError) {
            _attentionReason = _lastTransportDiagnosticError;
          }
        }
      }
      await disconnectTransport(
        disposeTransport: false,
        preserveSavedTransportKind: true,
      );
      if (failedCloudDiag != null && !_disposed && _transport == null) {
        _lastCloudDiagnostics = failedCloudDiag;
        _notify();
      } else if (failedWebDavDiag != null && !_disposed && _transport == null) {
        _recordWebDavFailure(
          statusCode: failedWebDavDiag.statusCode,
          errorCode: failedWebDavDiag.errorCode,
          errorMessage: failedWebDavDiag.errorMessage,
        );
        _notify();
      }
      return false;
    }

    _clearWebDavFailure();
    if (transport is CloudSyncTransport) {
      _lastCloudDiagnostics = transport.diagnostics;
      if (transport.isAuthenticated) {
        if (_mergeEngine.isDeviceRevoked(_myDeviceId) ||
            identical(transport, _revokedCloudTransport) ||
            (isCurrentDeviceRevoked && !allowCloudReauth)) {
          await disconnectTransport(
            disposeTransport: false,
            preserveSavedTransportKind: true,
          );
          return false;
        }
        _clearPersistedDeviceRevoked(clearNativeMarker: allowCloudReauth);
        _cloudSessionEstablishedSpaceId = _space.spaceId.trim();
        _unverifiedCloudAuthSpaceId = '';
        if (_unverifiedRemoteUnbindSignal == null &&
            !_orphanNativeLockDetected) {
          _lastTransportDiagnosticError = null;
        }
      }
    } else {
      _lastCloudDiagnostics = null;
      if (transport is LanRealtimeTransport && !transport.hasConnectedPeer) {
        final rawErr = transport.lastConnectError?.trim() ?? '';
        if (rawErr.isNotEmpty) {
          _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(rawErr);
        }
      } else {
        _lastTransportDiagnosticError = null;
      }
    }

    final shouldPersistLanEndpoint =
        transport is! LanRealtimeTransport || transport.hasConnectedPeer;
    final prevWebdavUrl =
        ((_savedTransportMeta['webdavUrl'] as String?) ??
                (_savedTransportMeta['webdavBaseUrl'] as String?) ??
                (_space.transportKind == SyncTransportKind.webdav
                    ? _savedTransportMeta['endpointUrl'] as String?
                    : null))
            ?.trim();
    final prevCloudUrl =
        ((_savedTransportMeta['cloudUrl'] as String?) ??
                (_savedTransportMeta['cloudBaseUrl'] as String?) ??
                (_space.transportKind == SyncTransportKind.cloud
                    ? _savedTransportMeta['endpointUrl'] as String?
                    : null))
            ?.trim();
    final prevWebdavUser =
        ((_savedTransportMeta['webdavUser'] as String?) ??
                (_savedTransportMeta['webdavUsername'] as String?))
            ?.trim();
    final prevWebdavRoot =
        ((_savedTransportMeta['webdavRootPath'] as String?) ??
                (_savedTransportMeta['webdavRoot'] as String?))
            ?.trim();
    final savedWebdavUrl =
        (config.webdavBaseUrl ??
                (transport.kind == SyncTransportKind.webdav
                    ? config.endpointUrl
                    : null) ??
                prevWebdavUrl)
            ?.trim();
    final savedCloudUrl =
        (config.cloudBaseUrl ??
                (transport.kind == SyncTransportKind.cloud
                    ? config.endpointUrl
                    : null) ??
                prevCloudUrl)
            ?.trim();
    final rawWebdavRoot =
        ((config.extra['webdavRootPath'] as String?) ??
                (config.extra['webdavRoot'] as String?) ??
                (transport.kind == SyncTransportKind.webdav
                    ? config.webdavRootPath
                    : prevWebdavRoot ?? ''))
            .trim();
    final savedWebdavRoot = rawWebdavRoot;
    final savedWebdavUser =
        (config.webdavUsername ??
                (config.extra['webdavUser'] as String?) ??
                prevWebdavUser)
            ?.trim();
    final savedWebdavPresetId =
        (config.extra['webdavPresetId'] as String?) ??
        (_savedTransportMeta['webdavPresetId'] as String?);
    final savedAllowPrivateLanHttps =
        (config.extra['allowPrivateLanHttps'] as bool?) ??
        (_savedTransportMeta['allowPrivateLanHttps'] as bool?);
    rememberTransportMeta(<String, dynamic>{
      if (!shouldPersistLanEndpoint &&
          _savedTransportMeta['lanHost'] is String &&
          (_savedTransportMeta['lanHost'] as String).trim().isNotEmpty)
        'lanHost': (_savedTransportMeta['lanHost'] as String).trim(),
      if (!shouldPersistLanEndpoint &&
          _savedTransportMeta['lanPort'] is num &&
          (_savedTransportMeta['lanPort'] as num).toInt() >= 1024)
        'lanPort': (_savedTransportMeta['lanPort'] as num).toInt(),
      if (shouldPersistLanEndpoint &&
          config.lanHost != null &&
          config.lanHost!.trim().isNotEmpty)
        'lanHost': config.lanHost!.trim(),
      if (shouldPersistLanEndpoint &&
          config.lanPort != null &&
          config.lanPort! >= 1024)
        'lanPort': config.lanPort!,
      if (shouldPersistLanEndpoint && config.resolvedLanCandidateHosts.isNotEmpty)
        'lanCandidateHosts': config.resolvedLanCandidateHosts
      else if (!shouldPersistLanEndpoint &&
          CoupleSpaceStore._extractSavedLanCandidateHosts(_savedTransportMeta).isNotEmpty)
        'lanCandidateHosts': CoupleSpaceStore._extractSavedLanCandidateHosts(
          _savedTransportMeta,
        ),
      if (config.endpointUrl != null && config.endpointUrl!.trim().isNotEmpty)
        'endpointUrl': config.endpointUrl!.trim(),
      if (savedWebdavUrl != null && savedWebdavUrl.isNotEmpty) ...<String, dynamic>{
        'webdavUrl': savedWebdavUrl,
        'webdavBaseUrl': savedWebdavUrl,
        if (config.endpointUrl == null || config.endpointUrl!.trim().isEmpty)
          'endpointUrl': savedWebdavUrl,
      },
      if (savedCloudUrl != null && savedCloudUrl.isNotEmpty) ...<String, dynamic>{
        'cloudUrl': savedCloudUrl,
        'cloudBaseUrl': savedCloudUrl,
      },
      if (savedWebdavUser != null && savedWebdavUser.isNotEmpty)
        'webdavUser': savedWebdavUser,
      if (savedWebdavRoot.isNotEmpty) 'webdavRoot': savedWebdavRoot,
      if (savedWebdavRoot.isNotEmpty) 'webdavRootPath': savedWebdavRoot,
      if (savedWebdavPresetId != null && savedWebdavPresetId.isNotEmpty)
        'webdavPresetId': savedWebdavPresetId,
      'allowPrivateLanHttps': ?savedAllowPrivateLanHttps,
      if (preservePreferredCloud) ...<String, dynamic>{
        'preferredTransportKind': SyncTransportKind.cloud.storageValue,
        if (_savedTransportMeta['transportPreferenceSource'] is String)
          'transportPreferenceSource':
              _savedTransportMeta['transportPreferenceSource'],
      } else if (transport.kind == SyncTransportKind.cloud) ...<String, dynamic>{
        'preferredTransportKind': SyncTransportKind.cloud.storageValue,
        'transportPreferenceSource': 'explicit_user',
      } else if (transport.kind == SyncTransportKind.webdav) ...<String, dynamic>{
        'preferredTransportKind': SyncTransportKind.webdav.storageValue,
        'transportPreferenceSource': 'explicit_user',
      } else if (transport.kind == SyncTransportKind.lan &&
          (isTemporaryFallback == false ||
              savedCloudUrl == null ||
              savedCloudUrl.isEmpty)) ...<String, dynamic>{
        'preferredTransportKind': SyncTransportKind.lan.storageValue,
        if (isTemporaryFallback == false)
          'transportPreferenceSource': 'explicit_user',
      },
      if (_space.partner?.memberId.trim().isNotEmpty == true)
        'partnerMemberId': _space.partner!.memberId.trim(),
    });
    if (transport is LanRealtimeTransport) {
      _setPartnerOnlineState(
        transport.hasConnectedPeer,
        peerId: transport.connectedPeerId,
        notify: false,
      );
    }
    _isTemporaryLanFallback = preservePreferredCloud;
    _space = _space.copyWith(
      transportKind: preservePreferredCloud
          ? _space.transportKind
          : transport.kind,
      syncStatus: _deriveHealthyStatus(),
    );
    _notify();

    if (isPaired && identical(_transport, transport)) {
      if (transport is LanRealtimeTransport) {
        if (transport.hasConnectedPeer) {
          unawaited(
            transport.sendSyncHello(
              knownOpIds: _mergeEngine.appliedOpIds,
              targetPeerId: transport.connectedPeerId,
              stateDigest: _mergeEngine.computeDeterministicDigest(),
              supportsFilteredCheckpoint: true,
            ),
          );
          await syncNow();
        }
      } else {
        await syncNow();
      }
    }
    return isPaired && identical(_transport, transport);
  }

  /// P1-2 / P1-3 隔离暂存验证与原子接管：在探针验证通过且 [reauthToken] 仍有效前，
  /// 绝不拆卸现有活动通道、绝不改写原健康态/元数据/待传队列、绝不保存新凭据；
  /// 进入原生保存阶段后通过 `WebDavReauthPhase.committing` 与单调 `commitGeneration` 防止中断覆写与交错覆盖。
  Future<bool> _connectStagedWebDavReauth(
    CoupleSyncTransport transport, {
    required SyncTransportConfig configOverride,
    required int reauthToken,
  }) async {
    if (!isWebDavReauthActive(reauthToken)) {
      if (!identical(_transport, transport)) {
        unawaited(transport.dispose().catchError((Object _) {}));
      }
      return false;
    }
    final Object? rawCommitGen =
        configOverride.extra[WebDavSyncTransport.commitGenerationExtraKey];
    final int commitGen = (rawCommitGen is int && rawCommitGen > 0)
        ? rawCommitGen
        : (_webDavCommitGenerationsByToken[reauthToken] ??
              _activeWebDavCommitGeneration ??
              WebDavSyncTransport.allocateCommitGeneration());
    _webDavCommitGenerationsByToken[reauthToken] = commitGen;

    final partnerMemberId = _space.partner?.memberId.trim() ?? '';
    final stagedExtra = <String, Object?>{
      ...configOverride.extra,
      WebDavSyncTransport.commitGateExtraKey: () =>
          isWebDavReauthActive(reauthToken),
      WebDavSyncTransport.commitGenerationExtraKey: commitGen,
      WebDavSyncTransport.commitPhaseCallbackExtraKey: (String phase) {
        if (_disposed || _activeWebDavReauthToken != reauthToken) return;
        if (phase == 'probing') {
          _setWebDavReauthPhase(WebDavReauthPhase.probing);
        } else if (phase == 'committing') {
          _setWebDavReauthPhase(WebDavReauthPhase.committing);
        } else if (phase == 'failed') {
          _setWebDavReauthPhase(WebDavReauthPhase.idle);
        }
      },
      if (partnerMemberId.isNotEmpty &&
          (configOverride.extra['partnerMemberId'] as String?)
                  ?.trim()
                  .isNotEmpty !=
              true)
        'partnerMemberId': partnerMemberId,
      if (_canFallbackToPureMemoryCrypto &&
          _spaceKeyMaterial.isNotEmpty &&
          (configOverride.extra['spaceKeyMaterial'] as String?)?.isNotEmpty !=
              true)
        'spaceKeyMaterial': _spaceKeyMaterial,
    };
    final stagedConfig = configOverride.copyWith(extra: stagedExtra);

    _setWebDavReauthPhase(WebDavReauthPhase.probing);
    bool ok = false;
    Object? connectError;
    try {
      ok = await transport.connect(stagedConfig);
    } catch (e) {
      connectError = e;
      ok = false;
    }

    // 握手返回后立即校验重授权代次令牌：若期间取消、关闭遮罩、按返回、超时或已被新一轮取代，
    // 100% 静默丢弃并释放临时传输实例，绝不覆盖健康态/现役通道/队列。
    if (!isWebDavReauthActive(reauthToken)) {
      if (_activeWebDavReauthToken == reauthToken) {
        _setWebDavReauthPhase(WebDavReauthPhase.idle);
      }
      if (!identical(_transport, transport)) {
        unawaited(transport.dispose().catchError((Object _) {}));
      }
      return false;
    }

    if (!ok) {
      if (_activeWebDavReauthToken == reauthToken) {
        _setWebDavReauthPhase(WebDavReauthPhase.idle);
      }
      final dav = transport is WebDavSyncTransport ? transport : null;
      final String errMsg = (dav?.lastErrorMessage?.trim().isNotEmpty == true)
          ? dav!.lastErrorMessage!.trim()
          : (connectError != null
                ? connectError.toString().trim()
                : '无法连接加密网盘服务');
      final String errCode =
          dav?.lastErrorCode ??
          (connectError is PlatformException
              ? connectError.code
              : 'webdav_connect_failed');
      // 滞后提交拒绝绝不覆写现役通道健康状态
      if (errCode.toLowerCase() != 'stale_webdav_commit') {
        _recordWebDavFailure(
          statusCode: dav?.lastStatusCode ??
              (dav?.lastStatusCodeWasZero == true ? 0 : null),
          errorCode: errCode,
          errorMessage: errMsg,
        );
        _notify();
      }
      if (!identical(_transport, transport)) {
        unawaited(transport.dispose().catchError((Object _) {}));
      }
      return false;
    }

    final previousConnect = _connectTransportInFlight;
    if (previousConnect != null) {
      try {
        await previousConnect;
      } catch (_) {}
    }
    if (!isWebDavReauthActive(reauthToken)) {
      if (_activeWebDavReauthToken == reauthToken) {
        _setWebDavReauthPhase(WebDavReauthPhase.idle);
      }
      if (!identical(_transport, transport)) {
        unawaited(transport.dispose().catchError((Object _) {}));
      }
      return false;
    }

    final adoptFuture = _adoptValidatedWebDavTransport(
      transport,
      config: stagedConfig,
      reauthToken: reauthToken,
    );
    _connectTransportInFlight = adoptFuture;
    return adoptFuture.whenComplete(() {
      if (identical(_connectTransportInFlight, adoptFuture)) {
        _connectTransportInFlight = null;
      }
    });
  }
}
