part of '../couple_space_store.dart';

extension CoupleSpaceStorePart07 on CoupleSpaceStore {

  Future<bool> _adoptValidatedWebDavTransport(
    CoupleSyncTransport transport, {
    required SyncTransportConfig config,
    required int reauthToken,
  }) async {
    try {
      if (!isWebDavReauthActive(reauthToken)) {
        if (!identical(_transport, transport)) {
          unawaited(transport.dispose().catchError((Object _) {}));
        }
        return false;
      }
      _setWebDavReauthPhase(WebDavReauthPhase.committing);

      if (!identical(_transport, transport)) {
        await disconnectTransport(
          disposeTransport: true,
          preserveSavedTransportKind: true,
        );
      }
      if (!isWebDavReauthActive(reauthToken)) {
        if (!identical(_transport, transport)) {
          unawaited(transport.dispose().catchError((Object _) {}));
        }
        return false;
      }

      _transportSessionGeneration += 1;
      _transport = transport;
      _activeTransportConfig = _sanitizeConfigForActiveMeta(config);
      _unverifiedRemoteUnbindSignal = null;
      _outboundFlushConsecutiveFailures = 0;
      _outboundFlushBackoffUntilMs = 0;
      _lastCloudDiagnostics = null;
      _isTemporaryLanFallback = false;
      _clearWebDavFailure();
      _lastTransportDiagnosticError = null;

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
          (config.webdavBaseUrl ?? config.endpointUrl ?? prevWebdavUrl)?.trim();
      final savedWebdavRoot =
          ((config.extra['webdavRootPath'] as String?) ??
                  (config.extra['webdavRoot'] as String?) ??
                  config.webdavRootPath)
              .trim();
      final resolvedWebdavRoot = savedWebdavRoot.isNotEmpty
          ? savedWebdavRoot
          : (prevWebdavRoot ?? '');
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
        if (_savedTransportMeta['lanHost'] is String &&
            (_savedTransportMeta['lanHost'] as String).trim().isNotEmpty)
          'lanHost': (_savedTransportMeta['lanHost'] as String).trim(),
        if (_savedTransportMeta['lanPort'] is num &&
            (_savedTransportMeta['lanPort'] as num).toInt() >= 1024)
          'lanPort': (_savedTransportMeta['lanPort'] as num).toInt(),
        if (CoupleSpaceStore._extractSavedLanCandidateHosts(_savedTransportMeta).isNotEmpty)
          'lanCandidateHosts': CoupleSpaceStore._extractSavedLanCandidateHosts(
            _savedTransportMeta,
          ),
        if (savedWebdavUrl != null && savedWebdavUrl.isNotEmpty) ...<String, dynamic>{
          'endpointUrl': savedWebdavUrl,
          'webdavUrl': savedWebdavUrl,
          'webdavBaseUrl': savedWebdavUrl,
        },
        if (prevCloudUrl != null && prevCloudUrl.isNotEmpty) ...<String, dynamic>{
          'cloudUrl': prevCloudUrl,
          'cloudBaseUrl': prevCloudUrl,
        },
        if (savedWebdavUser != null && savedWebdavUser.isNotEmpty)
          'webdavUser': savedWebdavUser,
        if (resolvedWebdavRoot.isNotEmpty) ...<String, dynamic>{
          'webdavRoot': resolvedWebdavRoot,
          'webdavRootPath': resolvedWebdavRoot,
        },
        if (savedWebdavPresetId != null && savedWebdavPresetId.isNotEmpty)
          'webdavPresetId': savedWebdavPresetId,
        'allowPrivateLanHttps': ?savedAllowPrivateLanHttps,
        'preferredTransportKind': SyncTransportKind.webdav.storageValue,
        'transportPreferenceSource': 'explicit_user',
        if (_space.partner?.memberId.trim().isNotEmpty == true)
          'partnerMemberId': _space.partner!.memberId.trim(),
      });
      _space = _space.copyWith(
        transportKind: SyncTransportKind.webdav,
        syncStatus: _deriveHealthyStatus(),
      );
      _notify();

      // 原子接管凭据、元数据与活动通道完毕 -> 退出不可中断提交期，独立执行队列同步。
      if (_activeWebDavReauthToken == reauthToken) {
        _setWebDavReauthPhase(WebDavReauthPhase.syncing);
      }

      if (isPaired &&
          identical(_transport, transport) &&
          isWebDavReauthActive(reauthToken)) {
        await syncNow();
      }
      return isPaired && identical(_transport, transport);
    } finally {
      _webDavCommitGenerationsByToken.remove(reauthToken);
      if (_activeWebDavReauthToken == reauthToken) {
        _activeWebDavReauthToken = null;
        _activeWebDavCommitGeneration = null;
        _setWebDavReauthPhase(WebDavReauthPhase.idle);
      }
    }
  }

  /// R7：应用退后台时递增生命周期代数并通过单活串行 Reconciler 温和暂停活跃同步传输，
  /// 保留已保存的 `transportKind` 与元配置以便切回前台自动收敛续连。
  Future<void> pauseTransportForBackground() async {
    if (_disposed) return;
    _lifecycleGeneration += 1;
    _desiredForeground = false;
    await _runLifecycleReconciler();
  }

  /// R7：应用恢复前台时递增生命周期代数并通过单活串行 Reconciler 自动重连或刷新同步通道，
  /// 彻底消灭“退后台慢断开 + 瞬切回前台”并发竞态导致的离线假死。
  Future<bool> resumeTransportForForeground(
    Map<SyncTransportKind, CoupleSyncTransport Function()> factories,
  ) async {
    if (_disposed) return false;
    _lifecycleGeneration += 1;
    _desiredForeground = true;
    _resumeTransportFactories = factories;
    await _runLifecycleReconciler();
    if (_disposed || !_desiredForeground || !isPaired) return false;
    final t = _transport;
    if (t == null) return false;
    if (t is CloudSyncTransport) {
      return t.isAuthenticated && t.connectionState.isReadyForTransfer;
    }
    if (t is LanRealtimeTransport) {
      return t.hasConnectedPeer || t.isServerRunning;
    }
    return t.connectionState.isReadyForTransfer;
  }

  Future<void> _runLifecycleReconciler() {
    final inFlight = _lifecycleReconcilerInFlight;
    if (inFlight != null) return inFlight;
    final future = _executeLifecycleReconcilerLoop();
    _lifecycleReconcilerInFlight = future;
    return future.whenComplete(() {
      if (identical(_lifecycleReconcilerInFlight, future)) {
        _lifecycleReconcilerInFlight = null;
      }
    });
  }

  Future<void> _executeLifecycleReconcilerLoop() async {
    if (_revokedPersistenceDirty && enableDiskPersistence) {
      await _persistRevocationImmediately();
    }
    var processedGen = -1;
    while (!_disposed && processedGen != _lifecycleGeneration) {
      final targetGen = _lifecycleGeneration;
      final wantForeground = _desiredForeground;
      final factories = _resumeTransportFactories;
      processedGen = targetGen;

      if (!wantForeground) {
        if (_transport != null) {
          final hook = debugBeforePauseDisconnect;
          if (hook != null) {
            try {
              await hook();
            } catch (_) {}
          }
          if (_disposed) return;
          if (_lifecycleGeneration != targetGen) {
            continue;
          }
          if (_transport != null) {
            await disconnectTransport(
              disposeTransport: true,
              preserveSavedTransportKind: true,
            );
          }
        }
      } else if (isPaired && !isCurrentDeviceRevoked) {
        if (_transport == null) {
          if (factories != null) {
            await autoReconnectFromSavedMeta(factories);
          }
        } else {
          await ensureLanListeningOrRescan();
          if (!_disposed &&
              isPaired &&
              !isCurrentDeviceRevoked &&
              _lifecycleGeneration == targetGen &&
              _desiredForeground &&
              _transport != null) {
            await syncNow();
          }
        }
      }
    }
  }

  Future<void> disconnectTransport({
    bool disposeTransport = false,
    bool preserveSavedTransportKind = false,
  }) async {
    // R7 & R5：在任何 await 之前先同步原子摘除活跃通道、去敏配置与全部 11 条流订阅句柄，
    // 并递增会话代数，彻底杜绝旧断开链路异步结束时倒灌覆写新通道状态。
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
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;

    final prev = _transport;
    if (prev is LanRealtimeTransport) {
      _lanNetworkRevision += 1;
    }
    _transport = null;
    _activeTransportConfig = null;
    _lastCloudDiagnostics = null;
    _isTemporaryLanFallback = false;
    _clearWebDavFailure();
    _discoveredPeers = const <SyncPeerPresence>[];
    if (prev is LanRealtimeTransport) {
      if (prev.onPeerSyncHelloReceived == _handleLanPeerSyncHello) {
        prev.onPeerSyncHelloReceived = null;
      }
      if (prev.onPeerSyncHelloEvent == _handleLanSyncHelloEvent) {
        prev.onPeerSyncHelloEvent = null;
      }
    }

    await Future.wait<void>(<Future<void>>[
      if (envSub != null) envSub.cancel().catchError((Object _) {}),
      if (coViewSub != null) coViewSub.cancel().catchError((Object _) {}),
      if (authCoViewSub != null) authCoViewSub.cancel().catchError((Object _) {}),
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
      if (cloudDiagSub != null) cloudDiagSub.cancel().catchError((Object _) {}),
    ]);

    if (prev != null) {
      try {
        await prev.disconnect();
      } catch (_) {}
      if (disposeTransport) {
        // 严禁在入站流监听回调链路上同步 await StreamController.close() 引发关闭死锁。
        unawaited(prev.dispose().catchError((Object _) {}));
      }
    }

    // 严格守卫：异步断开期间若已销毁或已挂接新通道，绝不覆盖新通道在线态。
    if (_disposed || _transport != null) return;

    if (isPaired) {
      _setPartnerOnlineState(false, notify: false);
      _space = _space.copyWith(
        transportKind: preserveSavedTransportKind
            ? _space.transportKind
            : SyncTransportKind.none,
        syncStatus: _attentionReason != null
            ? CoupleSyncStatus.attentionNeeded
            : (_pendingOutboundOps.isNotEmpty
                  ? CoupleSyncStatus.pendingOfflineQueue
                  : CoupleSyncStatus.pairedIdle),
      );
    } else {
      _space = _space.copyWith(
        transportKind: SyncTransportKind.none,
        syncStatus: CoupleSyncStatus.soloOffline,
      );
    }
    _notify();
  }

  SyncTransportConfig _sanitizeConfigForActiveMeta(SyncTransportConfig config) {
    final safeExtra = <String, Object?>{};
    for (final entry in config.extra.entries) {
      final lower = entry.key.toLowerCase();
      if (lower.startsWith('__') ||
          lower.contains('password') ||
          lower.contains('secret') ||
          lower.contains('token') ||
          lower.contains('keymaterial')) {
        continue;
      }
      safeExtra[entry.key] = entry.value;
    }
    return SyncTransportConfig(
      spaceId: config.spaceId,
      memberId: config.memberId,
      deviceId: config.deviceId,
      deviceName: config.deviceName,
      endpointUrl: config.endpointUrl,
      lanHost: config.lanHost,
      lanPort: config.lanPort,
      lanCandidateHosts: config.lanCandidateHosts,
      webdavBaseUrl: config.webdavBaseUrl,
      webdavUsername: config.webdavUsername,
      webdavRootPath: config.webdavRootPath,
      cloudBaseUrl: config.cloudBaseUrl,
      sessionToken: null,
      bandwidthPolicy: config.bandwidthPolicy,
      onWifi: config.onWifi,
      extra: Map<String, Object?>.unmodifiable(safeExtra),
    );
  }

  String? _deriveRepositoryIdentityFromConfig({
    required CoupleSyncTransport transport,
    required SyncTransportConfig? config,
  }) {
    return switch (transport.kind) {
      SyncTransportKind.cloud => SyncRepositoryIdentityHelper.buildCloudRepoId(
        config?.cloudBaseUrl ?? config?.endpointUrl,
      ),
      SyncTransportKind.webdav =>
        SyncRepositoryIdentityHelper.buildWebDavRepoId(
          config?.webdavBaseUrl ?? config?.endpointUrl,
          rootPath:
              ((config?.extra['webdavRootPath'] as String?) ??
                      (config?.extra['webdavRoot'] as String?) ??
                      config?.webdavRootPath)
                  ?.trim(),
          username:
              (config?.webdavUsername ??
                      (config?.extra['webdavUser'] as String?))
                  ?.trim(),
        ),
      SyncTransportKind.lan => SyncRepositoryIdentityHelper.buildLanRepoId(
        peerDeviceId: transport is LanRealtimeTransport
            ? transport.connectedPeerId
            : null,
        host: config?.lanHost,
        port: config?.lanPort,
      ),
      SyncTransportKind.mock => () {
        final norm = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
          config?.endpointUrl,
        );
        return norm != null ? 'mock|url=$norm' : null;
      }(),
      SyncTransportKind.none => null,
    };
  }

  String? _deriveProvenanceRepoIdFromMeta(
    SyncTransportKind kind,
    Map<String, dynamic> meta, {
    SyncTransportKind? incomingTransportKind,
  }) {
    if (meta.isEmpty) return null;
    switch (kind) {
      case SyncTransportKind.cloud:
        final cloudUrl =
            ((meta['cloudUrl'] as String?) ??
                    (meta['cloudBaseUrl'] as String?) ??
                    (incomingTransportKind == SyncTransportKind.cloud
                        ? meta['endpointUrl'] as String?
                        : null))
                ?.trim();
        return SyncRepositoryIdentityHelper.buildCloudRepoId(cloudUrl);
      case SyncTransportKind.webdav:
        final webdavUrl =
            ((meta['webdavUrl'] as String?) ??
                    (meta['webdavBaseUrl'] as String?) ??
                    (incomingTransportKind == SyncTransportKind.webdav
                        ? meta['endpointUrl'] as String?
                        : null))
                ?.trim();
        final webdavRoot =
            ((meta['webdavRootPath'] as String?) ??
                    (meta['webdavRoot'] as String?))
                ?.trim();
        final webdavUser =
            ((meta['webdavUsername'] as String?) ??
                    (meta['webdavUser'] as String?))
                ?.trim();
        return SyncRepositoryIdentityHelper.buildWebDavRepoId(
          webdavUrl,
          rootPath: webdavRoot,
          username: webdavUser,
        );
      case SyncTransportKind.lan:
        final host = (meta['lanHost'] as String?)?.trim();
        final port = (meta['lanPort'] as num?)?.toInt();
        return SyncRepositoryIdentityHelper.buildLanRepoId(
          host: host,
          port: port,
        );
      case SyncTransportKind.mock:
        final endpoint = (meta['endpointUrl'] as String?)?.trim();
        final norm = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
          endpoint,
        );
        return norm != null ? 'mock|url=$norm' : null;
      case SyncTransportKind.none:
        return null;
    }
  }

  /// Media receipts use the same logical repository scope as the pull cursor.
  String? get activeSyncRepositoryId {
    final transport = _transport;
    return transport == null
        ? null
        : _resolveCursorBucketKey(transport, _space.spaceId);
  }

  String _resolveCursorBucketKey(
    CoupleSyncTransport transport,
    String spaceId,
  ) {
    final cleanSpaceId = spaceId.trim();
    String? repoId;
    if (transport is CoupleSyncRepositoryIdentityProvider) {
      final provided =
          (transport as CoupleSyncRepositoryIdentityProvider)
              .activeRepositoryIdentity
              ?.trim();
      if (provided != null && provided.isNotEmpty) {
        repoId = provided;
      }
    }
    if (repoId == null || repoId.isEmpty) {
      repoId = _deriveRepositoryIdentityFromConfig(
        transport: transport,
        config: _activeTransportConfig,
      );
    }
    if (repoId != null && repoId.isNotEmpty) {
      return SyncRepositoryIdentityHelper.buildCursorBucketKey(
        spaceId: cleanSpaceId,
        kind: transport.kind,
        repositoryIdentity: repoId,
      );
    }
    // 仓库身份完全未知：使用仅当前通道实例作用域的临时键，严禁读取裸旧游标乱发给未知服务器。
    return 'ephemeral|space=$cleanSpaceId|kind=${transport.kind.storageValue}|inst=${identityHashCode(transport)}';
  }

  bool _isCurrentSyncContext(String spaceId, CoupleSyncTransport transport) =>
      !_disposed &&
      isPaired &&
      _space.spaceId == spaceId &&
      identical(_transport, transport);

  bool _isCurrentSyncSession(
    String spaceId,
    CoupleSyncTransport transport,
    int sessionGen,
  ) =>
      _isCurrentSyncContext(spaceId, transport) &&
      _transportSessionGeneration == sessionGen;

  /// 执行一次完整增量双向同步（先冲刷离线队列，再按分桶游标两阶段确认拉取对端密文并合并）。
  ///
  /// 单人未配对态直接 0 外联短路返回。
  Future<CoupleSyncRunSummary> syncNow() async {
    if (!isPaired) {
      return const CoupleSyncRunSummary(
        executed: false,
        skippedReason: 'solo_offline_zero_network',
      );
    }
    _rebaseLocalPoisonedClocksIfNeeded();
    if (isOutboundSyncBlocked) {
      return CoupleSyncRunSummary(
        executed: false,
        skippedReason: isCurrentDeviceRevoked
            ? 'device_revoked'
            : 'authorization_unverified',
      );
    }
    final transport = _transport;
    if (transport == null) {
      if (_pendingOutboundOps.isNotEmpty) {
        _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      }
      return const CoupleSyncRunSummary(
        executed: false,
        skippedReason: 'no_transport_attached',
      );
    }

    try {
      return await _syncNowCore(transport);
    } finally {
      // 若同步期间收到 DEVICE_REVOKED，返回前确保轻量独立撤权围栏与断连清凭据落完（不等大快照重试）。
      if (isCurrentDeviceRevoked ||
          _nativeRevocationMarkerInFlight != null ||
          _revokedDetachInFlight != null) {
        await _awaitPendingRevocationFastFence();
      }
    }
  }

  Future<CoupleSyncRunSummary> _syncNowCore(CoupleSyncTransport transport) async {
    final spaceId = _space.spaceId;
    final sessionGen = _transportSessionGeneration;
    final cursorBucketKey = _resolveCursorBucketKey(transport, spaceId);
    CoupleSyncRunSummary interrupted() {
      if (isCurrentDeviceRevoked) {
        return const CoupleSyncRunSummary(
          executed: false,
          skippedReason: 'device_revoked',
        );
      }
      if (_space.partnerUnboundNotice?.spaceId == spaceId) {
        return const CoupleSyncRunSummary(
          executed: true,
          skippedReason: 'partner_unbound',
        );
      }
      return const CoupleSyncRunSummary(
        executed: false,
        skippedReason: 'sync_context_changed',
      );
    }

    var pushedOps = 0;
    var pulledEnvelopes = 0;
    var appliedRemote = 0;
    var blockedSecurity = 0;

    if (transport.kind == SyncTransportKind.webdav) {
      _setSyncStatus(CoupleSyncStatus.webdavSyncing);
    }
    final int initialOutboundTotal = _pendingOutboundOps.length;
    if (initialOutboundTotal > 0) {
      updateSyncTransferProgress(
        syncing: true,
        pendingCount: initialOutboundTotal,
        completedCount: 0,
        totalCount: initialOutboundTotal,
      );
    }

    // 1. 串行防重入冲刷待发离线队列（显式 syncNow 跳过退避冷却，按分批 sentOpIds 精准清除落盘）。
    final flushSummary = await _flushOutboundSerialized(ignoreBackoff: true);
    if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
      return interrupted();
    }
    pushedOps += flushSummary.pushed;
    blockedSecurity += flushSummary.blocked;
    if (flushSummary.error != null) {
      updateSyncTransferProgress(
        syncing: false,
        pendingCount: _pendingOutboundOps.length,
        completedCount: pushedOps,
        totalCount: pushedOps + _pendingOutboundOps.length,
      );
      return CoupleSyncRunSummary(
        executed: true,
        pushedOpCount: pushedOps,
        blockedSecurityOpCount: blockedSecurity,
        hasPendingRemoteWork: _pendingOutboundOps.isNotEmpty,
        errorMessage: flushSummary.error,
      );
    }

    // 2. 按空间+通道+仓库独立分桶游标循环拉取远端密文信封并执行两阶段源项确认。
    var hasMore = true;
    var safetyRounds = 0;
    var truncatedByRoundCap = false;
    var hasPendingRemoteWork = false;
    var anyBatchAuthFailed = false;
    String? pullErrorMessage;

    while (hasMore && safetyRounds < 32 && isPaired) {
      safetyRounds += 1;
      final sinceCursor = _lastPullCursorsByTransport[cursorBucketKey];
      final pullRes = await transport.pullEnvelopes(
        sinceCursor: sinceCursor,
        limit: 100,
      );
      if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
        return interrupted();
      }
      if (!pullRes.isOk) {
        if (CoupleSpaceStore._isSpaceUnboundErrorCode(pullRes.errorCode)) {
          await _handleRemoteUnbindSignal(
            RemoteUnbindSignal(
              spaceId: spaceId,
              unboundAtMs: _nowMsProvider(),
              viaOfflineTombstone: true,
              statusCode: RemoteUnbindSignal.httpStatusGone,
              sourceTransport: transport.kind,
              reason: pullRes.errorMessage ?? 'SPACE_UNBOUND',
              verifiedCryptographically: false,
            ),
          );
          return CoupleSyncRunSummary(
            executed: true,
            pushedOpCount: pushedOps,
            pulledEnvelopeCount: pulledEnvelopes,
            appliedRemoteOpCount: appliedRemote,
            blockedSecurityOpCount: blockedSecurity,
            skippedReason:
                isPaired ? 'unverified_unbind_signal' : 'partner_unbound',
          );
        }
        if (!isPaired) {
          return CoupleSyncRunSummary(
            executed: true,
            pushedOpCount: pushedOps,
            pulledEnvelopeCount: pulledEnvelopes,
            appliedRemoteOpCount: appliedRemote,
            blockedSecurityOpCount: blockedSecurity,
            skippedReason: 'partner_unbound',
          );
        }
        hasPendingRemoteWork = true;
        final rawErr =
            pullRes.errorMessage ?? pullRes.errorCode ?? 'sync_pull_failed';
        pullErrorMessage = CoupleSpaceStore.formatTransportErrorMessage(rawErr);
        if (transport.kind == SyncTransportKind.webdav) {
          _recordWebDavFailure(
            statusCode: transport is WebDavSyncTransport
                ? (transport.lastStatusCode ??
                      (transport.lastStatusCodeWasZero ? 0 : null))
                : null,
            errorCode: pullRes.errorCode,
            errorMessage: pullRes.errorMessage ?? rawErr,
          );
          _notify();
        }
        break;
      }

      var batchAuthFailed = false;
      final acceptedEnvIds = <String>{};
      final failedEnvIds = <String>{};
      for (final env in pullRes.envelopes) {
        pulledEnvelopes += 1;
        final stats = await _handleInboundEnvelope(
          env,
          transport: transport,
          fromOfflinePull: true,
        );
        if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
          return interrupted();
        }
        appliedRemote += stats.applied;
        blockedSecurity += stats.blocked;
        if (stats.authFailed) {
          batchAuthFailed = true;
          anyBatchAuthFailed = true;
          failedEnvIds.add(env.envelopeId);
        } else {
          acceptedEnvIds.add(env.envelopeId);
        }
        if (!isPaired) break;
      }
      if (!isPaired) {
        return CoupleSyncRunSummary(
          executed: true,
          pushedOpCount: pushedOps,
          pulledEnvelopeCount: pulledEnvelopes,
          appliedRemoteOpCount: appliedRemote,
          blockedSecurityOpCount: blockedSecurity,
          skippedReason: 'partner_unbound',
        );
      }

      if (_hasPendingRemoteProjections) {
        final projectionsSaved = await _ensureRemoteProjectionsPersisted();
        if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
          return interrupted();
        }
        if (!projectionsSaved || _hasPendingRemoteProjections) {
          hasPendingRemoteWork = true;
          pullErrorMessage = '本地同步记录暂未保存，请重试';
          break;
        }
      }

      var quarantinedAdded = false;
      if (pullRes.pulledSources.isNotEmpty) {
        final acceptedSourceIds = <String>{};
        final quarantinedSourceIds = <String>{};
        final failedSourceIds = <String>{};
        for (final item in pullRes.pulledSources) {
          final srcId = item.sourceId.trim();
          if (srcId.isEmpty) continue;
          if (item.decodeCorrupted) {
            quarantinedSourceIds.add(srcId);
            if (_quarantinedRemoteSourceIds.length <
                    CoupleSpaceStore._maxQuarantinedRemoteSourceIds &&
                _quarantinedRemoteSourceIds.add(srcId)) {
              quarantinedAdded = true;
            }
          } else if (item.envelopeIds.any(failedEnvIds.contains)) {
            failedSourceIds.add(srcId);
          } else if (item.selfEchoOnly ||
              item.envelopeIds.isEmpty ||
              item.envelopeIds.every(acceptedEnvIds.contains)) {
            acceptedSourceIds.add(srcId);
          } else {
            failedSourceIds.add(srcId);
          }
        }
        if (transport is CoupleSyncPullAckTransport) {
          final ackCursor = (transport as CoupleSyncPullAckTransport)
              .acknowledgePullBatch(
                baseCursor: sinceCursor,
                acceptedSourceIds: acceptedSourceIds,
                quarantinedSourceIds: quarantinedSourceIds,
                failedSourceIds: failedSourceIds,
              );
          if (_isCurrentSyncSession(spaceId, transport, sessionGen) &&
              ackCursor != null &&
              ackCursor.isNotEmpty) {
            _lastPullCursorsByTransport[cursorBucketKey] = ackCursor;
            _lastPullCursor = ackCursor;
            _schedulePersist();
          }
        } else if (!batchAuthFailed &&
            !pullRes.partialFailure &&
            pullRes.nextCursor != null &&
            pullRes.nextCursor!.isNotEmpty) {
          _lastPullCursorsByTransport[cursorBucketKey] = pullRes.nextCursor!;
          _lastPullCursor = pullRes.nextCursor;
          _schedulePersist();
        }
      } else if (!batchAuthFailed &&
          !pullRes.partialFailure &&
          pullRes.nextCursor != null &&
          pullRes.nextCursor!.isNotEmpty) {
        _lastPullCursorsByTransport[cursorBucketKey] = pullRes.nextCursor!;
        _lastPullCursor = pullRes.nextCursor;
        _schedulePersist();
      }
      if (quarantinedAdded) {
        _schedulePersist();
      }

      if (batchAuthFailed || pullRes.partialFailure) {
        hasPendingRemoteWork = true;
        if (batchAuthFailed) {
          pullErrorMessage = 'envelope_auth_failed';
        } else {
          final rawPartial =
              pullRes.partialErrorMessage ??
              pullRes.partialErrorCode ??
              'partial_pull_failure';
          pullErrorMessage = CoupleSpaceStore.formatTransportErrorMessage(rawPartial);
          if (transport.kind == SyncTransportKind.webdav) {
            _recordWebDavFailure(
              statusCode: transport is WebDavSyncTransport
                  ? (transport.lastStatusCode ??
                        (transport.lastStatusCodeWasZero ? 0 : null))
                  : null,
              errorCode: pullRes.partialErrorCode,
              errorMessage: pullRes.partialErrorMessage ?? rawPartial,
            );
            _notify();
          }
        }
        break;
      }

      final nextActiveCursor = _lastPullCursorsByTransport[cursorBucketKey];
      final cursorAdvanced =
          nextActiveCursor != null && nextActiveCursor != sinceCursor;
      hasMore =
          isPaired &&
          pullRes.hasMore &&
          (pullRes.envelopes.isNotEmpty ||
              (pullRes.pulledSources.isNotEmpty && cursorAdvanced));
      if (hasMore && safetyRounds >= 32) {
        truncatedByRoundCap = true;
        hasPendingRemoteWork = true;
      }
    }

    if (!_isCurrentSyncSession(spaceId, transport, sessionGen)) {
      return interrupted();
    }

    if (anyBatchAuthFailed) {
      _setSyncStatus(CoupleSyncStatus.attentionNeeded);
      return CoupleSyncRunSummary(
        executed: true,
        pushedOpCount: pushedOps,
        pulledEnvelopeCount: pulledEnvelopes,
        appliedRemoteOpCount: appliedRemote,
        blockedSecurityOpCount: blockedSecurity,
        hasPendingRemoteWork: true,
        errorMessage: pullErrorMessage ?? 'envelope_auth_failed',
      );
    }

    if (hasPendingRemoteWork) {
      _setSyncStatus(CoupleSyncStatus.pendingOfflineQueue);
      return CoupleSyncRunSummary(
        executed: true,
        pushedOpCount: pushedOps,
        pulledEnvelopeCount: pulledEnvelopes,
        appliedRemoteOpCount: appliedRemote,
        blockedSecurityOpCount: blockedSecurity,
        hasPendingRemoteWork: true,
        skippedReason: (pullErrorMessage == null && truncatedByRoundCap)
            ? 'max_rounds_reached'
            : null,
        errorMessage: pullErrorMessage,
      );
    }

    if (transport.kind == SyncTransportKind.webdav) {
      _clearWebDavFailure();
    }
    if (isPaired) {
      _setSyncStatus(_deriveHealthyStatus());
    }
    if (transport.kind == SyncTransportKind.webdav) {
      _notify();
    }
    updateSyncTransferProgress(
      syncing: false,
      pendingCount: _pendingOutboundOps.length,
      completedCount: pushedOps,
      totalCount: pushedOps + _pendingOutboundOps.length,
    );
    return CoupleSyncRunSummary(
      executed: true,
      pushedOpCount: pushedOps,
      pulledEnvelopeCount: pulledEnvelopes,
      appliedRemoteOpCount: appliedRemote,
      blockedSecurityOpCount: blockedSecurity,
    );
  }

  /// 重置实时流量审计会话计数。
  void resetTrafficAudit() {
    _trafficAudit = TrafficAuditSnapshot(
      sessionStartMs: _nowMsProvider(),
      soloModeZeroByteGuaranteed: true,
    );
    _notify();
  }

  // ==================== 相册模式切换与惊喜盲盒揭晓 ====================

  /// 配置相册隔离层与协作模式（平等共管 / 策展人守护 / 惊喜盲盒）。
  Future<MergeApplyResult> configureAlbumCollab({
    required String albumId,
    String title = '',
    required AlbumCollabMode mode,
    SpaceIsolationLayer? layer,
    String? curatorMemberId,
    String surpriseTeaserTitle = '',
  }) async {
    final resolvedLayer =
        layer ??
        (mode == AlbumCollabMode.surpriseBox
            ? SpaceIsolationLayer.surpriseDraft
            : SpaceIsolationLayer.shared);
    final isRevealed =
        mode != AlbumCollabMode.surpriseBox &&
        resolvedLayer != SpaceIsolationLayer.surpriseDraft;

    final op = _buildLocalOp(
      type: SyncOpType.albumMetaUpdate,
      entityId: albumId,
      layer: resolvedLayer,
      payload: <String, Object?>{
        'albumId': albumId,
        'title': title,
        'collabMode': mode.storageValue,
        'layer': resolvedLayer.storageValue,
        'curatorMemberId': curatorMemberId ?? _myMemberId,
        'isSurpriseRevealed': isRevealed,
        'surpriseTeaserTitle': surpriseTeaserTitle,
      },
    );

    final result = await _commitLocalOp(op);
    if (result.didMutateState) {
      _syncSpaceAlbumMetaFromEngine();
      _recordActivity(
        kind: CoupleActivityKind.albumModeChanged,
        actorMemberId: _myMemberId,
        albumId: albumId,
        summaryText: '将相册切换为「${mode.label}」',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return result;
  }

  /// 一键揭晓惊喜盲盒相册：将相册及所有筹备草稿转为 `shared` 共管并推送给伴侣！
  Future<MergeApplyResult> revealSurpriseAlbum(String albumId) async {
    final now = _nowMsProvider();
    final existing = _mergeEngine.albums[albumId];
    final revealOp = _buildLocalOp(
      type: SyncOpType.albumSurpriseReveal,
      entityId: albumId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': albumId,
        'title': existing?.title ?? '',
        'revealedAtMs': now,
      },
    );

    final result = await _commitLocalOp(revealOp, skipImmediatePush: true);
    if (result.didMutateState) {
      _syncSpaceAlbumMetaFromEngine();

      // 将筹备期暂存在本地的该相册全部草稿操作升格为 shared 释放给伴侣。
      // 同时清洗草稿中携带的 `albumMetaUpdate(collabMode: 'surpriseBox')`，
      // 彻底防止升格后更高 HLC 将已揭晓盲盒重新锁回 surpriseBox。
      final draftOps = _heldSurpriseDraftOps.remove(albumId);
      if (draftOps != null && draftOps.isNotEmpty) {
        for (final draft in draftOps) {
          var promotedPayload = draft.payload;
          if (draft.type == SyncOpType.albumMetaUpdate) {
            final sanitized = Map<String, Object?>.from(draft.payload);
            sanitized['layer'] = SpaceIsolationLayer.shared.storageValue;
            sanitized['isSurpriseRevealed'] = true;
            if (sanitized['collabMode'] ==
                AlbumCollabMode.surpriseBox.storageValue) {
              sanitized['collabMode'] = AlbumCollabMode.equal.storageValue;
            }
            promotedPayload = Map<String, Object?>.unmodifiable(sanitized);
          }
          final promoted = SyncOp(
            protocolVersion: draft.protocolVersion,
            opId: '${draft.opId}_reveal',
            spaceId: draft.spaceId,
            authorMemberId: draft.authorMemberId,
            deviceId: draft.deviceId,
            hlc: _hlcClock.nextLocal(),
            type: draft.type,
            rawType: draft.rawType,
            entityId: draft.entityId,
            layer: SpaceIsolationLayer.shared,
            payload: promotedPayload,
            unknownFields: draft.unknownFields,
          );
          _mergeEngine.applyOp(promoted, throwOnSecurityViolation: false);
          _enqueueOutboundIfPaired(promoted);
        }
        _syncSpaceAlbumMetaFromEngine();
      }

      _recordActivity(
        kind: CoupleActivityKind.surpriseRevealed,
        actorMemberId: _myMemberId,
        albumId: albumId,
        summaryText: '拆开了惊喜盲盒相册「${existing?.title ?? albumId}」',
        atMs: now,
        opId: revealOp.opId,
      );
      await _tryImmediateFlush();
    }
    return result;
  }

  // ==================== 核心双人协同业务操作 ====================

  /// 向相册添加照片（支持 `sha256` 跨机编年合册去重、`FractionalIndex` 排序键与 R3 媒体哈希代次替换）。
  Future<MergeApplyResult> addPhoto({
    required String photoId,
    required String albumId,
    String sha256 = '',
    String caption = '',
    String location = '',
    String dateLabel = '',
    String timeLabel = '',
    String weatherTag = '',
    String? orderKey,
    int? takenAtMs,
    String thumbBlobHash = '',
    String originalBlobHash = '',
    int thumbBlobEpoch = 0,
    int originalBlobEpoch = 0,
    Iterable<String> replacesThumbBlobHashes = const <String>[],
    Iterable<String> replacesOriginalBlobHashes = const <String>[],
    int fileSizeBytes = 0,
    SpaceIsolationLayer? layerOverride,
  }) async {
    final albumMeta = _mergeEngine.albums[albumId];
    final effectiveLayer =
        layerOverride ?? albumMeta?.layer ?? SpaceIsolationLayer.shared;

    final canonicalExistingId = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final existingPhoto = _mergeEngine.photos[canonicalExistingId];
    var resolvedOrderKey = orderKey?.trim() ?? '';
    if (resolvedOrderKey.isEmpty &&
        existingPhoto != null &&
        existingPhoto.orderKey.trim().isNotEmpty) {
      resolvedOrderKey = existingPhoto.orderKey.trim();
    }
    if (resolvedOrderKey.isEmpty) {
      final currentPhotos = visiblePhotosInAlbum(albumId);
      final tailKey = currentPhotos.isNotEmpty
          ? currentPhotos.last.orderKey
          : null;
      resolvedOrderKey = FractionalIndex.between(
        tailKey,
        null,
        jitterSeed: '$_myDeviceId:$photoId',
      );
    }

    final cleanThumbEpoch = thumbBlobEpoch < 0 ? 0 : thumbBlobEpoch;
    final cleanOrigEpoch = originalBlobEpoch < 0 ? 0 : originalBlobEpoch;
    final cleanTimeLabel = SyncPhotoRecord.normalizeTimeLabel(timeLabel);
    final cleanReplacesThumb = replacesThumbBlobHashes
        .map((h) => h.trim())
        .where((h) => h.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final cleanReplacesOrig = replacesOriginalBlobHashes
        .map((h) => h.trim())
        .where((h) => h.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.photoUpsert,
      entityId: photoId,
      layer: effectiveLayer,
      payload: <String, Object?>{
        'albumId': albumId,
        'sha256': sha256,
        'caption': caption,
        'location': location,
        'dateLabel': dateLabel,
        if (cleanTimeLabel.isNotEmpty) 'timeLabel': cleanTimeLabel,
        'weatherTag': weatherTag,
        'orderKey': resolvedOrderKey,
        'takenAtMs': takenAtMs ?? now,
        'createdAtMs': now,
        'thumbBlobHash': thumbBlobHash,
        'originalBlobHash': originalBlobHash,
        if (cleanThumbEpoch > 0) 'thumbBlobEpoch': cleanThumbEpoch,
        if (cleanOrigEpoch > 0) 'originalBlobEpoch': cleanOrigEpoch,
        if (cleanReplacesThumb.isNotEmpty)
          'replacesThumbBlobHash': cleanReplacesThumb.length == 1
              ? cleanReplacesThumb.single
              : cleanReplacesThumb,
        if (cleanReplacesOrig.isNotEmpty)
          'replacesOriginalBlobHash': cleanReplacesOrig.length == 1
              ? cleanReplacesOrig.single
              : cleanReplacesOrig,
        'fileSizeBytes': fileSizeBytes,
      },
    );

    final result = await _commitLocalOp(op);
    if (result.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.photoAdded,
        actorMemberId: _myMemberId,
        albumId: albumId,
        photoIds: <String>[result.canonicalEntityId],
        summaryText: '添加了一张新照片',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return result;
  }
}
