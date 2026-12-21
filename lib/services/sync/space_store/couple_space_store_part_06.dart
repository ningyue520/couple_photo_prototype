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
    if (!alreadyExists &&
        me.devices.length >= CoupleMember.maxDevicesPerMember) {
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

    if (wasPaired && oldSpaceId.isNotEmpty) {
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
                .timeout(notifyTimeout);
          } catch (_) {
            // 推送失败或超时绝不阻塞本地体面解绑；由上行解绑接口与墓碑兜底。
          }
        }
      }

      Future<void> notifyRemoteUnbindTask() async {
        if (!canNotifyRemoteNow) return;
        String unbindProof = '';
        if (hasActiveSpaceKey) {
          try {
            unbindProof = await _computeUnbindProofSafe(
              spaceId: oldSpaceId,
              unboundByMemberId: _myMemberId,
              unboundAtMs: now,
            );
          } catch (_) {}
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
              )
              .timeout(notifyTimeout);
        } catch (_) {
          // 网络不可达或超时绝不阻塞体面解绑收口。
        }
      }

      await pushUnbindEnvelopeTask();
      await notifyRemoteUnbindTask();
      // 在线实时解绑后给底层 TCP/WS 极短优雅 flush 窗口，确保对端及时收到解绑控制帧。
      if (canNotifyRemoteNow &&
          activeTransportSnapshot.kind == SyncTransportKind.lan) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }

      // 第 2 步：在清除 Keystore 主密钥之前通知原生局域网通道登记已解绑空间哈希墓碑
      // （必含 spaceId 派生 unbindKey 以签发 X-WithYou-Unbind-Proof）。
      await _tryNativeMarkSpaceUnboundTombstone(oldSpaceId);
    }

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
    // 解绑绝不洗白已记录的历史撤权空间集合与原生独立撤权围栏，防止旧快照复活已撤权设备。
    _revokedDeviceSpaceId = '';
    _revokedDeviceReason = null;
    _hasLocalPartnerAlias = false;
    _pendingPairingGeneration += 1;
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
    _pendingLanReconcilePeers.clear();
    _pendingLanReconcileAll = false;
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
  }) async {
    if (!isPaired || _disposed) {
      // 严守单人未配对 0 外联铁律：绝不调用 transport.connect。
      return false;
    }
    _rebaseLocalPoisonedClocksIfNeeded();
    if (isOutboundSyncBlocked) {
      return false;
    }
    final previousConnect = _connectTransportInFlight;
    if (previousConnect != null) {
      try {
        await previousConnect;
      } catch (_) {}
    }
    if (!isPaired || _disposed) return false;
    if (isOutboundSyncBlocked) return false;

    final future = _connectTransportImpl(
      transport,
      configOverride: configOverride,
      isTemporaryFallback: isTemporaryFallback,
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
  }) async {
    if (!isPaired || _disposed) {
      return false;
    }
    if (isOutboundSyncBlocked) {
      return false;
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
    };
    final config = SyncTransportConfig(
      spaceId: baseConfig.spaceId,
      memberId: baseConfig.memberId,
      deviceId: baseConfig.deviceId,
      deviceName: baseConfig.deviceName,
      lanHost: baseConfig.lanHost,
      lanPort: baseConfig.lanPort,
      lanCandidateHosts: baseConfig.lanCandidateHosts,
      bandwidthPolicy: baseConfig.bandwidthPolicy,
      onWifi: baseConfig.onWifi,
      extra: mergedExtra,
    );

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
      _notifyTransient();
    });

    _connStateSub = transport.connectionStateStream.listen((state) {
      _handleTransportConnectionState(state);
    });

    _peersSub = transport.discoveredPeers.listen((peers) {
      _discoveredPeers = List<SyncPeerPresence>.unmodifiable(peers);
      _notifyTransient();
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

    if (transport is LanRealtimeTransport) {
      transport.onPeerSyncHelloEvent = _handleLanSyncHelloEvent;
      transport.onInboundGapRecorded = _handleLanInboundGapRecorded;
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
        _attentionReason = '检测到伴侣可能已离线解除绑定，但缺少密码学证明；核实后可在下方手动解除并保留全部本地回忆';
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
            !isOutboundSyncBlocked &&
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
      _lastTransportDiagnosticError =
          CoupleSpaceStore.formatTransportErrorMessage(e.message);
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
          : '';
      final errText = rawErr.isNotEmpty ? rawErr : e.toString();
      if (errText.trim().isNotEmpty) {
        _lastTransportDiagnosticError =
            CoupleSpaceStore.formatTransportErrorMessage(errText);
      }
      if (identical(_transport, transport)) {
        await disconnectTransport(
          disposeTransport: false,
          preserveSavedTransportKind: true,
        );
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
      if (transport is LanRealtimeTransport) {
        final rawErr = transport.lastConnectError?.trim() ?? '';
        if (rawErr.isNotEmpty) {
          _lastTransportDiagnosticError =
              CoupleSpaceStore.formatTransportErrorMessage(rawErr);
          if (transport.hasClockSkewError) {
            _attentionReason = _lastTransportDiagnosticError;
          }
        }
      }
      await disconnectTransport(
        disposeTransport: false,
        preserveSavedTransportKind: true,
      );
      return false;
    }

    if (transport is LanRealtimeTransport && !transport.hasConnectedPeer) {
      final rawErr = transport.lastConnectError?.trim() ?? '';
      if (rawErr.isNotEmpty) {
        _lastTransportDiagnosticError =
            CoupleSpaceStore.formatTransportErrorMessage(rawErr);
      }
    } else {
      _lastTransportDiagnosticError = null;
    }

    final shouldPersistLanEndpoint =
        transport is! LanRealtimeTransport || transport.hasConnectedPeer;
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
      if (shouldPersistLanEndpoint &&
          config.resolvedLanCandidateHosts.isNotEmpty)
        'lanCandidateHosts': config.resolvedLanCandidateHosts
      else if (!shouldPersistLanEndpoint &&
          CoupleSpaceStore._extractSavedLanCandidateHosts(_savedTransportMeta)
              .isNotEmpty)
        'lanCandidateHosts': CoupleSpaceStore._extractSavedLanCandidateHosts(
          _savedTransportMeta,
        ),
      'preferredTransportKind': SyncTransportKind.lan.storageValue,
      if (isTemporaryFallback == false)
        'transportPreferenceSource': 'explicit_user',
      if (_space.partner?.memberId.trim().isNotEmpty == true)
        'partnerMemberId': _space.partner!.memberId.trim(),
    });
    if (transport is LanRealtimeTransport) {
      if (_pendingLanReconcileAll || _pendingLanReconcilePeers.isNotEmpty) {
        transport.seedPendingReconcile(
          peers: _pendingLanReconcilePeers,
          allPeers: _pendingLanReconcileAll,
        );
      }
      _setPartnerOnlineState(
        transport.hasConnectedPeer,
        peerId: transport.connectedPeerId,
        notify: false,
      );
    }
    _space = _space.copyWith(
      transportKind: transport.kind,
      syncStatus: _deriveHealthyStatus(),
    );
    _notify();

    if (isPaired && identical(_transport, transport)) {
      if (transport is LanRealtimeTransport) {
        if (transport.hasConnectedPeer) {
          if (hasPendingLanReconcile) {
            _requestMissingHistory(transport);
          } else {
            unawaited(
              transport.sendSyncHello(
                knownOpIds: _mergeEngine.appliedOpIds,
                targetPeerId: transport.connectedPeerId,
                stateDigest: _mergeEngine.computeDeterministicDigest(),
                supportsFilteredCheckpoint: true,
              ),
            );
          }
          await syncNow();
        }
      } else {
        await syncNow();
      }
    }
    return isPaired && identical(_transport, transport);
  }
}
