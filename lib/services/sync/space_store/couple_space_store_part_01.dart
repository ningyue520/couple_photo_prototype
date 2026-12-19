part of '../couple_space_store.dart';

extension CoupleSpaceStorePart01 on CoupleSpaceStore {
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
  bool get isAuthorizationUnverified {
    if (!isPaired || isCurrentDeviceRevoked) return false;
    final currentSpaceId = _space.spaceId.trim();
    return currentSpaceId.isNotEmpty &&
        _unverifiedAuthSpaceId == currentSpaceId;
  }

  bool get isOutboundSyncBlocked =>
      isCurrentDeviceRevoked || isAuthorizationUnverified;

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
    await markerFuture?.catchError((Object _) => false);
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
        (_revocationPersistRetryAttempts <
                CoupleSpaceStore._revocationPersistRetryDelays.length
            ? CoupleSpaceStore
                  ._revocationPersistRetryDelays[_revocationPersistRetryAttempts]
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

  bool get isCurrentDeviceRevoked {
    if (_mergeEngine.isDeviceRevoked(_myDeviceId)) return true;
    if (_isPersistedDeviceRevokedForCurrentSpace) return true;
    return false;
  }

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
  ValueListenable<CoupleConnectionBadgeSnapshot>
  get connectionStateListenable => _connectionStateNotifier;

  @visibleForTesting
  int get debugTrackedPhotoBadgeNotifierCount =>
      _photoSyncBadgeNotifiers.length;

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
  bool isPhotoDeliverableToPartner({required String photoId, String? albumId}) {
    final resolved = _resolveDiaryOutboundContext(
      photoId: photoId,
      explicitAlbumId: albumId,
      requireExistingOrKnownWhenUnbound: false,
    );
    if (resolved.layer != SpaceIsolationLayer.shared) return false;
    if (resolved.albumId.isNotEmpty) {
      final albumMeta = _mergeEngine.albumForMedia(resolved.albumId);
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
    final photo = _mergeEngine.photoForMedia(canonical);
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
        ? _mergeEngine.albumForMedia(resolvedAlbumId)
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

  /// 备份导出/恢复前进入排他存储冻结：取消防抖写盘，并等待在途落盘完成以阻断并发竞态。
  Future<void> beginExclusiveStorageFreeze() async {
    _storageFrozen = true;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    final inFlight = _flushInFlight;
    if (inFlight != null) {
      try {
        await inFlight;
      } catch (_) {}
    }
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
