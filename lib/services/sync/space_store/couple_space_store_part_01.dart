part of '../couple_space_store.dart';

extension CoupleSpaceStorePart01 on CoupleSpaceStore {

  /// 云端会话凭据安全存储只读访问器（供传输层工厂与测试共享同一安全凭据库）。
  CloudSessionCredentialStore get cloudCredentialStore => _cloudCredentialStore;

  /// 是否检测到本机或伴侣设备存在异常系统时间超前漂移（HLC 已自动钳制保护）。
  bool get hasClockSkewWarning => _hlcClock.hasClockSkewDetected;

  /// R-02 (B-08)：当本机系统时钟曾异常调快至未来后调回真实时间，同步重锚本机 HLC 与合并引擎中被污染的未来字段时钟。
  void _rebaseLocalPoisonedClocksIfNeeded() {
    final wall = _nowMsProvider();
    final safeWall = wall < 0 ? 0 : wall;
    final maxAllowed = safeWall + _hlcClock.maxLocalRollbackRebaseMs;
    final clockRebased = _hlcClock.rebaseIfLocalClockRolledBack();
    final fieldsRebased = _mergeEngine.rebasePoisonedFutureClocks(
      maxAllowedPhysicalMs: maxAllowed,
    );
    if (clockRebased || fieldsRebased > 0) {
      if (fieldsRebased > 0) {
        _lastPullCursorsByTransport.clear();
      }
      DiagnosticLogService.instance.record(
        module: 'couple_space',
        action: 'rebase_future_clock',
        code: 'clock_rollback_rebased',
        count: fieldsRebased > 0 ? fieldsRebased : 1,
      );
      _schedulePersist();
    }
  }

  @visibleForTesting
  Future<SyncEnvelopeV1> debugSealOpsForTest(List<SyncOp> ops) =>
      _sealEnvelope(ops);

  bool get isLoaded => _isLoaded;
  bool get loadFailed => _loadFailed;
  bool get isStorageFrozen => _storageFrozen;
  RemoteUnbindSignal? get unverifiedRemoteUnbindSignal =>
      _unverifiedRemoteUnbindSignal;
  bool get hasActiveSpaceKey =>
      _hasActiveSpaceKey || _spaceKeyMaterial.isNotEmpty;

  /// R4：已被本地显式隔离的损坏远端源项 ID 只读视图。
  Set<String> get quarantinedRemoteSourceIds =>
      Set<String>.unmodifiable(_quarantinedRemoteSourceIds);

  bool get _isPersistedDeviceRevokedForCurrentSpace {
    if (!isPaired) return false;
    final currentSpaceId = _space.spaceId.trim();
    if (currentSpaceId.isEmpty) return false;
    return (_revokedDeviceSpaceId.isNotEmpty &&
            _revokedDeviceSpaceId == currentSpaceId) ||
        _revokedDeviceSpaceIds.contains(currentSpaceId);
  }

  /// 是否存在尚未成功落盘的设备撤权状态（磁盘写盘失败或存储冻结时为 `true`，并在后续任意写盘时机强制补写）。
  bool get hasPendingRevocationPersistence => _revokedPersistenceDirty;

  /// Whether a cold-start device must verify its authorization before sending.
  bool get isCloudAuthorizationUnverified {
    if (!isPaired || isCurrentDeviceRevoked) return false;
    final currentSpaceId = _space.spaceId.trim();
    return currentSpaceId.isNotEmpty &&
        _unverifiedCloudAuthSpaceId == currentSpaceId;
  }

  /// 统一同步外发门控：设备已撤权或冷启授权未获可信确认时，严禁 LAN/WebDAV/同屏/照片与队列外发。
  /// 注：生产 `onConnectLan*` / `onConnectWebDav` 与业务外发入口请查本属性；
  /// 生产 `onConnectCloud` 请查 [canVerifyCloudAuthorization]（允许冷启未确认态仅走 Cloud 只读鉴权校验恢复）。
  bool get isOutboundSyncBlocked =>
      isCurrentDeviceRevoked || isCloudAuthorizationUnverified;

  /// 当前是否允许发起 Cloud 连接以执行只读鉴权校验/会话核验（已明确撤权时为 `false`，冷启授权未确认时为 `true`）。
  bool get canVerifyCloudAuthorization =>
      isPaired && !_disposed && !isCurrentDeviceRevoked;

  /// 当前是否处于保留 Cloud 首选配置下的临时局域网直连回退态。
  bool get isTemporaryLanFallback =>
      _isTemporaryLanFallback &&
      _transport?.kind == SyncTransportKind.lan &&
      _space.transportKind == SyncTransportKind.cloud;

  String? _extractSavedCloudUrl(
    Map<String, dynamic> meta, {
    SyncTransportKind? transportKind,
  }) {
    final effectiveKind = transportKind ?? _space.transportKind;
    final raw =
        ((meta['cloudUrl'] as String?) ??
                (meta['cloudBaseUrl'] as String?) ??
                (effectiveKind == SyncTransportKind.cloud
                    ? meta['endpointUrl'] as String?
                    : null))
            ?.trim() ??
        '';
    if (raw.isEmpty) return null;
    final normalized = SyncRepositoryIdentityHelper.normalizeEndpointUrl(raw);
    return (normalized != null && normalized.isNotEmpty) ? normalized : raw;
  }

  /// 已保存的合法云端同步地址（不含旧明文 token）。
  String? get savedCloudEndpointUrl =>
      _extractSavedCloudUrl(_savedTransportMeta);

  CloudPreferenceRecoveryState _resolveCloudPreferenceRecoveryState({
    bool hasStoredCloudSession = false,
  }) {
    if (!isPaired) return CloudPreferenceRecoveryState.none;
    final savedCloudUrl = _extractSavedCloudUrl(
      _savedTransportMeta,
      transportKind: SyncTransportKind.lan,
    );
    if (savedCloudUrl == null || savedCloudUrl.isEmpty) {
      return CloudPreferenceRecoveryState.none;
    }
    if (_space.transportKind != SyncTransportKind.lan) {
      return CloudPreferenceRecoveryState.none;
    }
    final prefKind =
        (_savedTransportMeta['preferredTransportKind'] as String?)
            ?.trim()
            .toLowerCase() ??
        '';
    final prefSource =
        (_savedTransportMeta['transportPreferenceSource'] as String?)
            ?.trim()
            .toLowerCase() ??
        '';
    if (prefKind == 'lan' || prefSource == 'explicit_lan') {
      return CloudPreferenceRecoveryState.explicitLanSelected;
    }
    if (prefKind == 'cloud') {
      return CloudPreferenceRecoveryState.autoRecoverableCloud;
    }
    final endpointRaw =
        (_savedTransportMeta['endpointUrl'] as String?)?.trim() ?? '';
    final normalizedEndpoint = endpointRaw.isNotEmpty
        ? (SyncRepositoryIdentityHelper.normalizeEndpointUrl(endpointRaw) ??
              endpointRaw)
        : '';
    final savedLanHost =
        (_savedTransportMeta['lanHost'] as String?)?.trim() ?? '';
    final savedLanPort = (_savedTransportMeta['lanPort'] as num?)?.toInt() ?? 0;
    final bool hasSavedLanEndpoint =
        savedLanHost.isNotEmpty && savedLanPort >= 1024;
    if (hasStoredCloudSession ||
        (normalizedEndpoint.isNotEmpty &&
            normalizedEndpoint == savedCloudUrl) ||
        !hasSavedLanEndpoint) {
      return CloudPreferenceRecoveryState.autoRecoverableCloud;
    }
    return CloudPreferenceRecoveryState.ambiguousLegacyLanWithCloudMeta;
  }

  /// 5185 遗留快照或历史配置下的云端首选恢复判定态（严格区分自动恢复、来源不明与主动选 LAN）。
  CloudPreferenceRecoveryState get cloudPreferenceRecoveryState =>
      _resolveCloudPreferenceRecoveryState();

  /// 是否存在可恢复的历史 Cloud 首选配置（主动显式选择 LAN 的快照不触发强制恢复）。
  bool get hasRecoverableCloudPreference {
    final state = cloudPreferenceRecoveryState;
    return state == CloudPreferenceRecoveryState.autoRecoverableCloud ||
        state == CloudPreferenceRecoveryState.ambiguousLegacyLanWithCloudMeta;
  }

  /// 当前是否允许展示并执行“恢复云同步”入口（已配对、未被撤权/外发门控阻断、存在可恢复云配置且尚未连上云端）。
  bool get canRestoreSavedCloudPreference {
    if (!isPaired || _disposed || isOutboundSyncBlocked) return false;
    if (_transport is CloudSyncTransport &&
        (_transport as CloudSyncTransport).isAuthenticated) {
      return false;
    }
    return hasRecoverableCloudPreference &&
        (savedCloudEndpointUrl?.isNotEmpty ?? false);
  }

  /// 将历史 LAN 快照中的云端首选显式恢复为 `cloud`（完整保留仓库身份、其他元数据与待传队列，可选立即重连）。
  Future<bool> restoreSavedCloudPreference({
    CoupleSyncTransport Function()? cloudTransportFactory,
    bool reconnectNow = true,
  }) async {
    if (!isPaired || _disposed || isCurrentDeviceRevoked) return false;
    final cloudUrl = _extractSavedCloudUrl(
      _savedTransportMeta,
      transportKind: SyncTransportKind.lan,
    );
    if (cloudUrl == null || cloudUrl.isEmpty) return false;
    final nextMeta = Map<String, dynamic>.from(_savedTransportMeta);
    nextMeta['cloudUrl'] = cloudUrl;
    nextMeta['cloudBaseUrl'] = cloudUrl;
    nextMeta['endpointUrl'] = cloudUrl;
    nextMeta['preferredTransportKind'] = SyncTransportKind.cloud.storageValue;
    nextMeta['transportPreferenceSource'] = 'explicit_user';
    rememberTransportMeta(nextMeta);
    _isTemporaryLanFallback = false;
    _space = _space.copyWith(transportKind: SyncTransportKind.cloud);
    _notify();
    if (!reconnectNow || cloudTransportFactory == null) {
      return true;
    }
    return autoReconnectFromSavedMeta(
      <SyncTransportKind, CoupleSyncTransport Function()>{
        SyncTransportKind.cloud: cloudTransportFactory,
      },
    );
  }

  bool _hasSavedCloudPreference() {
    if (_space.transportKind != SyncTransportKind.cloud) return false;
    final cloudUrl = _extractSavedCloudUrl(_savedTransportMeta);
    return (cloudUrl != null && cloudUrl.isNotEmpty) ||
        _lastCloudDiagnostics != null;
  }

  bool _shouldPreservePreferredCloudKind(
    CoupleSyncTransport transport, {
    bool? isTemporaryFallback,
  }) {
    if (transport.kind != SyncTransportKind.lan) return false;
    if (isTemporaryFallback == true) {
      return _space.transportKind == SyncTransportKind.cloud;
    }
    if (isTemporaryFallback == false) return false;
    return _hasSavedCloudPreference();
  }

  Future<bool> _saveNativeDeviceRevocationMarker({
    required String spaceId,
    String? reason,
  }) async {
    final cleanSpaceId = spaceId.trim();
    if (cleanSpaceId.isEmpty) return false;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'saveDeviceRevocationMarker',
        <String, Object?>{
          'spaceId': cleanSpaceId,
          'deviceId': _myDeviceId,
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
          'revokedAtMs': _nowMsProvider(),
        },
      );
      return (raw?['ok'] as bool?) ?? true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<
    ({
      bool supported,
      bool readFailed,
      bool revoked,
      List<String> revokedSpaceIds,
      String? reason,
    })
  >
  _loadNativeDeviceRevocationMarker({String? spaceId}) async {
    try {
      final cleanSpaceId = spaceId?.trim() ?? '';
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'loadDeviceRevocationMarker',
        <String, Object?>{
          if (cleanSpaceId.isNotEmpty) 'spaceId': cleanSpaceId,
          'deviceId': _myDeviceId,
        },
      );
      if (raw == null) {
        return (
          supported: false,
          readFailed: false,
          revoked: false,
          revokedSpaceIds: const <String>[],
          reason: null,
        );
      }
      final ok = (raw['ok'] as bool?) ?? true;
      if (!ok) {
        return (
          supported: true,
          readFailed: true,
          revoked: false,
          revokedSpaceIds: const <String>[],
          reason: null,
        );
      }
      final parsedIds = <String>[];
      final rawIds = raw['revokedSpaceIds'];
      if (rawIds is List) {
        for (final item in rawIds) {
          final s = item?.toString().trim() ?? '';
          if (s.isNotEmpty && !parsedIds.contains(s)) {
            parsedIds.add(s);
          }
        }
      }
      final revoked = (raw['revoked'] as bool?) == true;
      if (revoked &&
          cleanSpaceId.isNotEmpty &&
          !parsedIds.contains(cleanSpaceId)) {
        parsedIds.add(cleanSpaceId);
      }
      final reason = (raw['reason'] as String?)?.trim();
      return (
        supported: true,
        readFailed: false,
        revoked: revoked,
        revokedSpaceIds: parsedIds,
        reason: (reason != null && reason.isNotEmpty) ? reason : null,
      );
    } on MissingPluginException {
      return (
        supported: false,
        readFailed: false,
        revoked: false,
        revokedSpaceIds: const <String>[],
        reason: null,
      );
    } on PlatformException catch (e) {
      DiagnosticLogService.instance.record(
        module: 'couple_space',
        action: 'read_revocation_marker',
        code: e.code,
      );
      return (
        supported: true,
        readFailed: true,
        revoked: false,
        revokedSpaceIds: const <String>[],
        reason: null,
      );
    } catch (e) {
      DiagnosticLogService.instance.record(
        module: 'couple_space',
        action: 'read_revocation_marker',
        code: e.runtimeType.toString(),
      );
      return (
        supported: true,
        readFailed: true,
        revoked: false,
        revokedSpaceIds: const <String>[],
        reason: null,
      );
    }
  }

  Future<void> _clearNativeDeviceRevocationMarker({String? spaceId}) async {
    try {
      final cleanSpaceId = spaceId?.trim() ?? '';
      await _syncChannel.invokeMapMethod<Object?, Object?>(
        'clearDeviceRevocationMarker',
        <String, Object?>{
          if (cleanSpaceId.isNotEmpty) 'spaceId': cleanSpaceId,
          'deviceId': _myDeviceId,
        },
      );
    } on MissingPluginException {
      // 旧原生实现或测试 mock 无此方法时静默降级
    } on PlatformException {
      // 清除失败不阻断流程
    } catch (_) {}
  }

  Future<bool> _ensureNativeRevocationMarkerPersisted({
    required String spaceId,
    String? reason,
    required int generation,
  }) async {
    final cleanSpaceId = spaceId.trim();
    if (!enableDiskPersistence || _disposed || cleanSpaceId.isEmpty) {
      return false;
    }
    if (_nativeRevocationMarkerPersistedGen >= generation) {
      return true;
    }
    final existing = _nativeRevocationMarkerInFlight;
    if (existing != null) {
      final prevOk = await existing;
      if (_disposed) return false;
      if (_nativeRevocationMarkerPersistedGen >= generation) {
        return true;
      }
      if (!prevOk && generation != _revokedPersistenceGeneration) {
        return false;
      }
      return _ensureNativeRevocationMarkerPersisted(
        spaceId: cleanSpaceId,
        reason: reason,
        generation: generation,
      );
    }
    final future = () async {
      final ok = await _saveNativeDeviceRevocationMarker(
        spaceId: cleanSpaceId,
        reason: reason,
      );
      if (ok && generation > _nativeRevocationMarkerPersistedGen) {
        _nativeRevocationMarkerPersistedGen = generation;
      }
      return ok;
    }();
    _nativeRevocationMarkerInFlight = future;
    return future.whenComplete(() {
      if (identical(_nativeRevocationMarkerInFlight, future)) {
        _nativeRevocationMarkerInFlight = null;
      }
    });
  }

  /// 等待本次撤权触发的轻量独立围栏写盘与断连清凭据完成（绝不等待大快照重试 Timer）。
  Future<void> _awaitPendingRevocationFastFence() async {
    final markerFuture = _nativeRevocationMarkerInFlight;
    final detachFuture = _revokedDetachInFlight;
    if (markerFuture == null && detachFuture == null) return;
    await Future.wait<void>(<Future<void>>[
      if (markerFuture != null)
        markerFuture.then((_) {}, onError: (Object _) {}),
      if (detachFuture != null) detachFuture.catchError((Object _) {}),
    ]);
  }

  void _markCurrentDeviceRevoked({
    String? reason,
    CloudSyncTransport? sourceTransport,
    bool flushImmediately = true,
  }) {
    final currentSpaceId = _space.spaceId.trim();
    if (!isPaired || currentSpaceId.isEmpty) return;
    final cleanReason = reason?.trim();
    final changed =
        _revokedDeviceSpaceId != currentSpaceId ||
        !_revokedDeviceSpaceIds.contains(currentSpaceId) ||
        (cleanReason != null &&
            cleanReason.isNotEmpty &&
            _revokedDeviceReason != cleanReason);
    _revokedDeviceSpaceId = currentSpaceId;
    _revokedDeviceSpaceIds.add(currentSpaceId);
    _unverifiedCloudAuthSpaceId = '';
    if (sourceTransport != null) {
      _revokedCloudTransport = sourceTransport;
    }
    if (cleanReason != null && cleanReason.isNotEmpty) {
      _revokedDeviceReason = cleanReason;
    }
    _revokedPersistenceGeneration += 1;
    final int revocationGen = _revokedPersistenceGeneration;
    _revokedPersistenceDirty = true;
    if (flushImmediately && enableDiskPersistence) {
      // 由 _persistRevocationImmediately 统一先单飞落盘独立围栏再串行落盘主快照，避免并发重发两次 IPC。
      unawaited(_persistRevocationImmediately());
    } else {
      if (enableDiskPersistence) {
        unawaited(
          _ensureNativeRevocationMarkerPersisted(
            spaceId: currentSpaceId,
            reason: _revokedDeviceReason,
            generation: revocationGen,
          ),
        );
      }
      if (changed) {
        _schedulePersist();
      }
    }
  }

  void _cancelRevocationPersistRetryTimer() {
    _revocationPersistRetryTimer?.cancel();
    _revocationPersistRetryTimer = null;
  }

  void _scheduleRevocationPersistRetry() {
    if (!enableDiskPersistence ||
        _disposed ||
        _loadFailed ||
        _storageFrozen ||
        !_revokedPersistenceDirty) {
      return;
    }
    if (_revocationPersistRetryTimer != null) return;
    final delay =
        debugRevocationPersistRetryDelayOverride ??
        (_revocationPersistRetryAttempts < CoupleSpaceStore._revocationPersistRetryDelays.length
            ? CoupleSpaceStore._revocationPersistRetryDelays[_revocationPersistRetryAttempts]
            : CoupleSpaceStore._revocationPersistSteadyRetryDelay);
    _revocationPersistRetryAttempts += 1;
    _revocationPersistRetryTimer = Timer(delay, () {
      _revocationPersistRetryTimer = null;
      if (_disposed || !_revokedPersistenceDirty || _storageFrozen) return;
      unawaited(_persistRevocationImmediately());
    });
  }

  Future<bool> _persistRevocationImmediately() async {
    if (!enableDiskPersistence || _disposed) return false;
    _cancelRevocationPersistRetryTimer();
    final targetSpaceId = _revokedDeviceSpaceId.isNotEmpty
        ? _revokedDeviceSpaceId
        : _space.spaceId.trim();
    if (targetSpaceId.isNotEmpty &&
        (_revokedDeviceSpaceId == targetSpaceId ||
            _revokedDeviceSpaceIds.contains(targetSpaceId))) {
      await _ensureNativeRevocationMarkerPersisted(
        spaceId: targetSpaceId,
        reason: _revokedDeviceReason,
        generation: _revokedPersistenceGeneration,
      );
    }
    if (_disposed) return false;
    final saved = await flushChanges();
    if (saved && !_revokedPersistenceDirty) {
      _revocationPersistRetryAttempts = 0;
      return true;
    }
    if (!saved && !_disposed) {
      _revokedPersistenceDirty = true;
      if (!_storageFrozen) {
        _scheduleRevocationPersistRetry();
      }
    }
    return saved;
  }

  void _clearPersistedDeviceRevoked({
    String? spaceId,
    bool clearNativeMarker = false,
  }) {
    final targetSpaceId = (spaceId ?? _space.spaceId).trim();
    final removedFromSet =
        targetSpaceId.isNotEmpty &&
        _revokedDeviceSpaceIds.remove(targetSpaceId);
    final clearedActive =
        _revokedDeviceSpaceId.isNotEmpty || _revokedDeviceReason != null;
    if (targetSpaceId.isEmpty || _unverifiedCloudAuthSpaceId == targetSpaceId) {
      _unverifiedCloudAuthSpaceId = '';
    }
    if (clearNativeMarker && enableDiskPersistence && targetSpaceId.isNotEmpty) {
      unawaited(_clearNativeDeviceRevocationMarker(spaceId: targetSpaceId));
    }
    if (!removedFromSet && !clearedActive) return;
    if (targetSpaceId.isEmpty || _revokedDeviceSpaceId == targetSpaceId) {
      _revokedDeviceSpaceId = '';
      _revokedDeviceReason = null;
    }
    _revokedCloudTransport = null;
    _revokedPersistenceDirty = false;
    _cancelRevocationPersistRetryTimer();
    _revocationPersistRetryAttempts = 0;
    _schedulePersist();
  }

  /// R2：当前云端分层诊断快照（明确分离后端连通性、登录鉴权态与实时 WS 态）。
  CloudConnectionDiagnostics? get cloudDiagnostics {
    final t = _transport;
    if (t is CloudSyncTransport) return t.diagnostics;
    if (t == null &&
        isPaired &&
        _space.transportKind == SyncTransportKind.cloud) {
      return _lastCloudDiagnostics;
    }
    return null;
  }

  /// R2：当前云端就绪状态分级（非云端通道或未配对时返回 `unconfigured`）。
  CloudReadinessState get cloudReadinessState {
    final diag = cloudDiagnostics;
    if (_isPersistedDeviceRevokedForCurrentSpace &&
        (diag == null || !diag.authenticated)) {
      if (_space.transportKind == SyncTransportKind.cloud || diag != null) {
        return CloudReadinessState.deviceRevoked;
      }
    }
    return diag?.readiness ?? CloudReadinessState.unconfigured;
  }

  /// R2：云端后端公开健康检查是否可达（绝不代表已完成设备鉴权）。
  bool get isCloudBackendReachable =>
      cloudDiagnostics?.backendReachable ?? false;

  /// R2：当前设备是否已完成云端会话鉴权（通过有效令牌验活）。
  bool get isCloudAuthenticated => cloudDiagnostics?.authenticated ?? false;

  /// R2：云端实时 WebSocket 链路是否已建立并在线。
  bool get isCloudRealtimeWebSocketLive =>
      cloudDiagnostics?.realtimeWebSocketLive ?? false;

  /// 当前设备是否已被吊销授权（综合本地同步引擎吊销、持久化吊销标记与云端 `deviceRevoked` 态）。
  bool get isCurrentDeviceRevoked {
    if (_mergeEngine.isDeviceRevoked(_myDeviceId)) return true;
    if (_isPersistedDeviceRevokedForCurrentSpace) return true;
    return cloudReadinessState == CloudReadinessState.deviceRevoked;
  }

  /// 当前是否处于允许临时回退至局域网直连的 Cloud 未认证 / 会话过期 / 云服务不可达态（已吊销或冷启授权未确认设备严格返回 `false`）。
  bool get canFallbackToLanFromCloud {
    if (!isPaired || _disposed || isOutboundSyncBlocked) return false;
    final readiness = cloudReadinessState;
    return readiness == CloudReadinessState.backendReachableUnauthenticated ||
        readiness == CloudReadinessState.sessionExpired ||
        readiness == CloudReadinessState.endpointUnreachable;
  }

  /// 默认 WebDAV 传输工厂（与本 Store 绑定同一原生方法通道）。
  CoupleSyncTransport Function() get defaultWebDavTransportFactory =>
      () => WebDavSyncTransport(channel: _syncChannel);

  /// 已吊销设备的安全本地退场：严格遵循既有撤权规则，仅清除本机失效云凭据、空间密钥与排他锁，
  /// 安全切回单人本机保存态并完整保留全部本地照片与回忆，绝不向远端广播解绑信号拆散伴侣空间。
  Future<bool> exitRevokedDeviceLocally() async {
    if (_disposed || !isPaired || !isCurrentDeviceRevoked) return false;
    await _handleSelfDeviceRevoked(initiatorDeviceId: '');
    return !isPaired;
  }

  int get lanNetworkRevision => _lanNetworkRevision;

  /// V12.0 M2 (`P-02`) 细粒度局部通知器：供网络弹窗、进度胶囊与在/离线徽章订阅。
  ValueListenable<int> get lanNetworkRevisionListenable =>
      _lanNetworkRevisionNotifier;
  ValueListenable<CoupleSyncProgressSnapshot> get syncProgressListenable =>
      _syncProgressNotifier;
  ValueListenable<CoupleConnectionBadgeSnapshot> get connectionStateListenable =>
      _connectionStateNotifier;

  @visibleForTesting
  int get debugTrackedPhotoBadgeNotifierCount => _photoSyncBadgeNotifiers.length;

  void _emitFineGrainedSignals() {
    if (_disposed) return;
    if (_lanNetworkRevisionNotifier.value != _lanNetworkRevision) {
      _lanNetworkRevisionNotifier.value = _lanNetworkRevision;
    }
    final partnerName = _space.partner?.displayName.trim().isNotEmpty == true
        ? _space.partner!.displayName.trim()
        : '伴侣';
    final nextConn = CoupleConnectionBadgeSnapshot(
      isPaired: isPaired,
      liveConnected: hasLiveConnectedPeer,
      transportKind: _space.transportKind,
      partnerName: partnerName,
      isRevoked: isCurrentDeviceRevoked,
      syncStatus: _space.syncStatus,
      hasUnreadPartnerUnboundNotice: hasUnreadPartnerUnboundNotice,
    );
    if (_connectionStateNotifier.value != nextConn) {
      _connectionStateNotifier.value = nextConn;
    }
    final prevProgress = _syncProgressNotifier.value;
    final nextPending = _pendingOutboundOps.length;
    final bool isSyncing =
        _transport?.connectionState == SyncTransportConnectionState.syncing;
    final nextProgress = CoupleSyncProgressSnapshot(
      syncing: isSyncing,
      pendingCount: nextPending,
      completedCount: prevProgress.completedCount,
      totalCount: nextPending > prevProgress.totalCount
          ? nextPending
          : prevProgress.totalCount,
    );
    if (prevProgress != nextProgress) {
      _syncProgressNotifier.value = nextProgress;
    }
    _syncTransferQueueConnectionState();
  }

  int? get lastWebDavStatusCode => _lastWebDavStatusCode;
  String? get lastWebDavErrorCode => _lastWebDavErrorCode;
  String? get lastWebDavErrorMessage => _lastWebDavErrorMessage;
  int? get _effectiveLastWebDavStatusCode =>
      _lastWebDavStatusCode ?? (_lastWebDavStatusCodeWasZero ? 0 : null);

  /// 当前 WebDAV 重授权生命周期相位（UI 在 `committing` 期间必须禁止取消、返回、遮罩关闭与提前报超时）。
  WebDavReauthPhase get webDavReauthPhase => _webDavReauthPhase;

  /// 当前是否处于不可中断的 WebDAV 原生保存与通道提交阶段。
  bool get isWebDavReauthCommitting =>
      _webDavReauthPhase == WebDavReauthPhase.committing;

  /// 当前活跃 WebDAV 重授权事务对应的单调提交代际序号（未开始时为 `null`）。
  int? get activeWebDavCommitGeneration => _activeWebDavCommitGeneration;

  void _setWebDavReauthPhase(WebDavReauthPhase next) {
    if (_webDavReauthPhase == next) return;
    _webDavReauthPhase = next;
    if (!_disposed) {
      _notifyStoreChanged();
    }
  }

  /// 开启一次 WebDAV 重授权生命周期事务，返回单调递增代次令牌并作废先前未提交事务（同时推进提交代际水位线）。
  int beginWebDavReauth() {
    final prevGen = _activeWebDavCommitGeneration;
    if (prevGen != null) {
      unawaited(
        WebDavSyncTransport.invalidateCommitGenerationOnChannel(
          _syncChannel,
          prevGen,
        ),
      );
    }
    _webDavReauthSeq += 1;
    final token = _webDavReauthSeq;
    final commitGen = WebDavSyncTransport.allocateCommitGeneration();
    _activeWebDavReauthToken = token;
    _activeWebDavCommitGeneration = commitGen;
    _webDavCommitGenerationsByToken[token] = commitGen;
    if (_webDavCommitGenerationsByToken.length > 16) {
      final oldestKey = _webDavCommitGenerationsByToken.keys.first;
      if (oldestKey != token) {
        _webDavCommitGenerationsByToken.remove(oldestKey);
      }
    }
    _setWebDavReauthPhase(WebDavReauthPhase.idle);
    return token;
  }

  /// 判断指定 WebDAV 重授权令牌当前是否仍然有效（未取消、未超时、未被新一次重授权覆盖且未撤权）。
  bool isWebDavReauthActive(int token) {
    return !_disposed &&
        isPaired &&
        !isOutboundSyncBlocked &&
        _activeWebDavReauthToken != null &&
        _activeWebDavReauthToken == token;
  }

  /// 作废指定（或当前全部）未提交 WebDAV 重授权令牌，并推进原生/Dart 水位线，令迟到保存无法覆盖凭据或接管通道。
  void cancelWebDavReauth([int? token]) {
    final int? targetToken = token ?? _activeWebDavReauthToken;
    final int? invalidatedGen = targetToken != null
        ? _webDavCommitGenerationsByToken.remove(targetToken)
        : _activeWebDavCommitGeneration;
    if (invalidatedGen != null) {
      unawaited(
        WebDavSyncTransport.invalidateCommitGenerationOnChannel(
          _syncChannel,
          invalidatedGen,
        ),
      );
    }
    if (token == null || _activeWebDavReauthToken == token) {
      _activeWebDavReauthToken = null;
      _activeWebDavCommitGeneration = null;
      _setWebDavReauthPhase(WebDavReauthPhase.idle);
    }
  }

  /// 统一重授权入口：通过共享代次令牌执行先探针验证后原子提交凭据与接管活动通道。
  Future<bool> reauthorizeWebDav({
    required int reauthToken,
    required CoupleSyncTransport transport,
    required SyncTransportConfig config,
  }) {
    final commitGen =
        _webDavCommitGenerationsByToken[reauthToken] ??
        _activeWebDavCommitGeneration ??
        WebDavSyncTransport.allocateCommitGeneration();
    _webDavCommitGenerationsByToken[reauthToken] = commitGen;
    final nextExtra = <String, Object?>{
      ...config.extra,
      CoupleSpaceStore.webDavReauthTokenExtraKey: reauthToken,
      WebDavSyncTransport.commitGenerationExtraKey: commitGen,
    };
    return connectTransport(
      transport,
      configOverride: config.copyWith(extra: nextExtra),
    );
  }

  /// 当前 WebDAV 五类精准故障归因（区分为 401/403、DNS、TLS、5xx/网络不可达、本地凭据缺失）。
  WebDavFailureCategory get webDavFailureCategory {
    if (!isPaired) return WebDavFailureCategory.none;
    final t = _transport;
    final bool inWebDavContext =
        t?.kind == SyncTransportKind.webdav ||
        (t == null && _space.transportKind == SyncTransportKind.webdav);
    if (!inWebDavContext) return WebDavFailureCategory.none;
    if (t is WebDavSyncTransport &&
        t.failureCategory != WebDavFailureCategory.none) {
      return t.failureCategory;
    }
    if (_lastWebDavSyncFailed ||
        _lastWebDavStatusCode != null ||
        _lastWebDavStatusCodeWasZero ||
        _lastWebDavErrorCode != null ||
        _lastWebDavErrorMessage != null) {
      return WebDavSyncTransport.classifyFailureCategory(
        statusCode: _effectiveLastWebDavStatusCode,
        errorCode: _lastWebDavErrorCode,
        errorMessage: _lastWebDavErrorMessage,
      );
    }
    if (t != null && t.connectionState == SyncTransportConnectionState.error) {
      return WebDavFailureCategory.serverOrNetworkError;
    }
    return WebDavFailureCategory.none;
  }

  /// 当前 WebDAV 五态健康诊断（非 WebDAV 模式返回 `notApplicable`）。
  WebDavConnectionHealthState get webDavHealthState {
    if (!isPaired) return WebDavConnectionHealthState.notApplicable;
    final t = _transport;
    final bool inWebDavContext =
        t?.kind == SyncTransportKind.webdav ||
        (t == null && _space.transportKind == SyncTransportKind.webdav);
    if (!inWebDavContext) return WebDavConnectionHealthState.notApplicable;
    final category = webDavFailureCategory;
    if (category == WebDavFailureCategory.credentialsMissing) {
      return WebDavConnectionHealthState.credentialsMissing;
    }
    if (category == WebDavFailureCategory.authUnauthorized) {
      return WebDavConnectionHealthState.credentialsInvalid;
    }
    if (category == WebDavFailureCategory.dnsError ||
        category == WebDavFailureCategory.tlsError ||
        category == WebDavFailureCategory.serverOrNetworkError ||
        _lastWebDavSyncFailed ||
        (t != null && t.connectionState == SyncTransportConnectionState.error)) {
      return WebDavConnectionHealthState.serviceUnreachable;
    }
    if (t == null ||
        t.kind != SyncTransportKind.webdav ||
        !t.connectionState.isReadyForTransfer) {
      return WebDavConnectionHealthState.noActiveTransport;
    }
    return WebDavConnectionHealthState.healthy;
  }

  bool get isWebDavHealthy =>
      webDavHealthState == WebDavConnectionHealthState.healthy;

  void _clearWebDavFailure() {
    _lastWebDavStatusCode = null;
    _lastWebDavStatusCodeWasZero = false;
    _lastWebDavErrorCode = null;
    _lastWebDavErrorMessage = null;
    _lastWebDavSyncFailed = false;
  }

  void _recordWebDavFailure({
    int? statusCode,
    String? errorCode,
    String? errorMessage,
  }) {
    _lastWebDavStatusCode =
        (statusCode != null && statusCode > 0) ? statusCode : null;
    _lastWebDavStatusCodeWasZero = statusCode == 0;
    _lastWebDavErrorCode = errorCode?.trim().isNotEmpty == true
        ? errorCode!.trim()
        : null;
    final cleanMsg = errorMessage?.trim() ?? '';
    _lastWebDavErrorMessage = cleanMsg.isNotEmpty
        ? WebDavPathSpec.redactSecrets(cleanMsg)
        : null;
    _lastWebDavSyncFailed = true;
    if (_lastWebDavErrorMessage != null &&
        _lastWebDavErrorMessage!.isNotEmpty) {
      _lastTransportDiagnosticError = _lastWebDavErrorMessage;
    }
  }

  /// R6：当前空间是否已完成绑定空间主密钥的 V2 安全纹章验真，且密钥版本匹配当前活跃版本。
  bool get isSpaceKeySafetyVerified =>
      _space.safetyVerified &&
      _space.safetyVerificationScope ==
          SafetyVerificationScope.identityAndSpaceKeyV2 &&
      _space.safetyVerificationKeyVersion == _space.spaceKeyVersion;

  /// 只读时钟入口，供 UI 与测试在注入自定义时钟时与 store 保持一致时间基准。
  int currentNowMs() => _nowMsProvider();

  /// 注册桥接层（CoupleLibraryBridge）隔离层与仅我隐藏状态持久化钩子。
  /// 若冷启动 `load()` 先于注册完成，会立即把已载入的快照灌给桥接层恢复隔离边界。
  void registerBridgeStateHooks({
    required Map<String, dynamic> Function() exporter,
    required void Function(Map<String, dynamic> state) importer,
  }) {
    _bridgeStateExporter = exporter;
    _bridgeStateImporter = importer;
    final pending = _pendingImportedBridgeState;
    if (pending != null) {
      _pendingImportedBridgeState = null;
      importer(pending);
    }
  }

  /// 解除已注册的桥接层持久化钩子（供 `CoupleLibraryBridge.dispose` 调用）。
  void unregisterBridgeStateHooks({
    Map<String, dynamic> Function()? exporter,
    void Function(Map<String, dynamic> state)? importer,
  }) {
    if (exporter == null || _bridgeStateExporter == exporter) {
      _bridgeStateExporter = null;
    }
    if (importer == null || _bridgeStateImporter == importer) {
      _bridgeStateImporter = null;
    }
  }

  /// 注册本地照片隔离层解析器（由 `CoupleLibraryBridge` 绑定，杜绝 `photo == null` 时误回落 `shared` 越权外发）。
  void registerPhotoLayerResolver(PhotoLayerResolver? resolver) {
    _photoLayerResolver = resolver;
  }

  /// 解除本地照片隔离层解析器（使用值相等比对，避免 Dart 实例方法 tear-off `identical` 恒假陷阱）。
  void unregisterPhotoLayerResolver(PhotoLayerResolver? resolver) {
    if (resolver == null || _photoLayerResolver == resolver) {
      _photoLayerResolver = null;
    }
  }

  /// 供前端（如看图页背面）判断指定照片当前是否处于可向伴侣同步的公开 `shared` 层。
  ///
  /// - 若所属相册为 `personal` 私享或未揭晓 `surpriseDraft` 惊喜盲盒，严格返回 `false`；
  /// - 若已挂载 `CoupleLibraryBridge` 但无法在本地图库或同步引擎定位到该公开照片，按 Fail-Closed 返回 `false`。
  bool isPhotoDeliverableToPartner({
    required String photoId,
    String? albumId,
  }) {
    final resolved = _resolveDiaryOutboundContext(
      photoId: photoId,
      explicitAlbumId: albumId,
      requireExistingOrKnownWhenUnbound: false,
    );
    if (resolved.layer != SpaceIsolationLayer.shared) return false;
    if (resolved.albumId.isNotEmpty) {
      final albumMeta = _mergeEngine.albums[resolved.albumId];
      if (albumMeta != null &&
          (albumMeta.layer == SpaceIsolationLayer.personal ||
              albumMeta.isSealedSurprise)) {
        return false;
      }
    }
    return true;
  }

  ({String albumId, SpaceIsolationLayer layer}) _resolveDiaryOutboundContext({
    required String photoId,
    String? explicitAlbumId,
    SpaceIsolationLayer? layerOverride,
    String? entryId,
    required bool requireExistingOrKnownWhenUnbound,
  }) {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final localMeta =
        _photoLayerResolver?.call(canonical) ??
        (photoId.trim() != canonical
            ? _photoLayerResolver?.call(photoId.trim())
            : null);

    final cleanExplicitAlbum = explicitAlbumId?.trim() ?? '';
    final resolvedAlbumId = cleanExplicitAlbum.isNotEmpty
        ? cleanExplicitAlbum
        : (localMeta != null && localMeta.albumId.isNotEmpty
              ? localMeta.albumId
              : (photo?.albumId ?? ''));
    final albumMeta = resolvedAlbumId.isNotEmpty
        ? _mergeEngine.albums[resolvedAlbumId]
        : null;
    final cleanEntryId = entryId?.trim() ?? '';
    final existingDiary = cleanEntryId.isNotEmpty
        ? _mergeEngine.diaryEntryById(cleanEntryId)
        : null;
    final recordedDiaryLayer = cleanEntryId.isNotEmpty
        ? _mergeEngine.diaryLayerById(cleanEntryId)
        : null;

    if (layerOverride == SpaceIsolationLayer.personal ||
        localMeta?.layer == SpaceIsolationLayer.personal ||
        photo?.layer == SpaceIsolationLayer.personal ||
        albumMeta?.layer == SpaceIsolationLayer.personal ||
        recordedDiaryLayer == SpaceIsolationLayer.personal) {
      return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.personal);
    }
    if (layerOverride == SpaceIsolationLayer.surpriseDraft ||
        localMeta?.layer == SpaceIsolationLayer.surpriseDraft ||
        photo?.layer == SpaceIsolationLayer.surpriseDraft ||
        (albumMeta != null && albumMeta.isSealedSurprise) ||
        recordedDiaryLayer == SpaceIsolationLayer.surpriseDraft) {
      return (
        albumId: resolvedAlbumId,
        layer: SpaceIsolationLayer.surpriseDraft,
      );
    }
    if (localMeta != null && !localMeta.isDeliverable) {
      return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.personal);
    }

    if (photo == null && localMeta == null) {
      // 真机已绑定桥接层却无法定位该公开照片时，严格 Fail-Closed 为 personal，绝不默认回落 shared 外发！
      if (_photoLayerResolver != null) {
        return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.personal);
      }
      // 纯 Store 无桥接环境：高亮更新若目标日记与照片均不存在，同样 Fail-Closed 防盲发
      if (requireExistingOrKnownWhenUnbound && existingDiary == null) {
        return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.personal);
      }
    }

    return (albumId: resolvedAlbumId, layer: SpaceIsolationLayer.shared);
  }

  /// 校验目标相册/照片是否允许经由同屏状态或实时弹幕向外广播给伴侣（Fail-Closed 防暗室/私享/隐藏照泄露）。
  bool _isPhotoSafeForCoViewBroadcast({
    required String photoId,
    String albumId = '',
  }) {
    final cleanPhotoId = photoId.trim();
    final cleanAlbumId = albumId.trim();
    if (LanAddressGuard.containsVaultOrTraversal(cleanPhotoId) ||
        LanAddressGuard.containsVaultOrTraversal(cleanAlbumId)) {
      return false;
    }
    if (cleanPhotoId.isNotEmpty &&
        !SyncSecurityGuard.validateTextValue(
          cleanPhotoId,
          fieldPath: 'coView.activePhotoId',
        ).isAllowed) {
      return false;
    }
    if (cleanAlbumId.isNotEmpty &&
        !SyncSecurityGuard.validateTextValue(
          cleanAlbumId,
          fieldPath: 'coView.activeAlbumId',
        ).isAllowed) {
      return false;
    }
    if (cleanAlbumId.isNotEmpty) {
      final albumMeta = _mergeEngine.albums[cleanAlbumId];
      if (albumMeta != null &&
          (albumMeta.layer == SpaceIsolationLayer.personal ||
              albumMeta.isSealedSurprise)) {
        return false;
      }
    }
    if (cleanPhotoId.isEmpty) {
      return true;
    }
    final canonical = _mergeEngine.resolveCanonicalPhotoId(cleanPhotoId);
    final photo = _mergeEngine.photos[canonical];
    if (photo != null && photo.hiddenByMemberIds.contains(_myMemberId)) {
      return false;
    }
    return isPhotoDeliverableToPartner(
      photoId: canonical,
      albumId: cleanAlbumId.isEmpty ? null : cleanAlbumId,
    );
  }

  /// 主动请求触发一次防抖持久化（供桥接层更新隔离层/隐藏集合后使用）。
  void requestPersist() {
    _schedulePersist();
  }

  /// 备份导出/恢复前进入排他存储冻结：取消防抖写盘，阻断冻结期间落盘竞态。
  Future<void> beginExclusiveStorageFreeze() async {
    _storageFrozen = true;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
  }

  /// 解除存储冻结；若冻结期间发生撤权立即无防抖落盘，否则按需补排常规写盘。
  void endExclusiveStorageFreeze() {
    if (!_storageFrozen) return;
    _storageFrozen = false;
    if (_disposed || _loadFailed) return;
    if (_revokedPersistenceDirty && enableDiskPersistence) {
      _pendingPersistWhileFrozen = false;
      _revocationPersistRetryAttempts = 0;
      unawaited(_persistRevocationImmediately());
      return;
    }
    if (_pendingPersistWhileFrozen) {
      _pendingPersistWhileFrozen = false;
      _schedulePersist();
    }
  }
}
