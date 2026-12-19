part of '../couple_space_store.dart';

extension CoupleSpaceStorePart03 on CoupleSpaceStore {
  /// 永不崩溃获取当前「我」成员实体：即使异常快照缺失 me 也自动兜底构造，杜绝 `_space.me!` 空指针崩溃。
  CoupleMember _ensureMeMember() {
    final existing = _space.me;
    if (existing != null) return existing;
    final now = _nowMsProvider();
    final fallbackDevice = SyncDevice(
      deviceId: _myDeviceId,
      memberId: _myMemberId,
      deviceName: '我的设备',
      formFactor: DeviceFormFactor.phone,
      publicKeyB64: _myPublicKeyB64,
      addedAtMs: now,
      lastSeenAtMs: now,
      isCurrentDevice: true,
      isOnline: true,
      appVersion: '11.2.0',
    );
    return CoupleMember(
      memberId: _myMemberId,
      role: CoupleMemberRole.me,
      displayName: '我',
      identityPublicKeyB64: _myPublicKeyB64,
      joinedAtMs: now,
      safetyVerified: false,
      devices: <SyncDevice>[fallbackDevice],
    );
  }

  bool _hasActiveUnexpiredPendingPairing() {
    if (_space.pairingState != CouplePairingState.pairingPending) return false;
    final meta = _space.pendingInviteMeta;
    if (meta == null) return false;
    return !meta.isExpiredAt(_nowMsProvider());
  }

  /// 判断当前是否属于「本地未绑定/状态不一致，但原生硬件排他锁残留拦截」异常。
  bool isOrphanHardwareLockConflict([PairingExclusiveLockException? error]) {
    if (_orphanNativeLockDetected && !isPaired) return true;
    if (!isPaired &&
        error != null &&
        error.code == PairingExclusiveLockCode.alreadyPaired) {
      return true;
    }
    if (!isPaired &&
        error != null &&
        error.code == PairingExclusiveLockCode.notPendingPairing &&
        error.message.contains('硬件排他锁')) {
      return true;
    }
    return false;
  }

  /// 一键强制清理孤儿原生硬件排他锁与本地残留锁定态，立即落盘恢复干净的单人可配对态。
  /// 优先调用原生 `forceResetOrphanExclusiveBindingLock`（避免破坏解绑墓碑密钥），清完后强制二次核验原生锁状态。
  Future<bool> forceResetOrphanBindingLock() async {
    if (_disposed) return false;
    final oldSpaceId = _space.spaceId.trim();
    if (_transport != null) {
      await disconnectTransport(disposeTransport: true);
    }
    if (oldSpaceId.isNotEmpty && !oldSpaceId.startsWith('solo_')) {
      await _tryNativeClearSpaceKey(oldSpaceId);
    }
    final cleared = await _tryNativeForceResetOrphanLock(
      reason: 'user_force_reset_orphan_lock',
    );
    var stillLocked = !cleared;
    String remainingHash = _orphanNativeLockSpaceIdHash;
    if (cleared) {
      try {
        final recheck = await _syncChannel.invokeMapMethod<Object?, Object?>(
          'getExclusiveBindingLock',
        );
        if (recheck != null) {
          stillLocked = recheck['locked'] == true;
          remainingHash = (recheck['spaceIdHash'] as String?)?.trim() ?? '';
        } else {
          stillLocked = false;
        }
      } on MissingPluginException {
        stillLocked = false;
      } on PlatformException {
        stillLocked = true;
      }
    }

    if (stillLocked) {
      _orphanNativeLockDetected = true;
      _orphanNativeLockSpaceIdHash = remainingHash;
      _attentionReason = '原生硬件排他锁暂未释放，请稍后重试清除异常残留锁';
      _notify();
      return false;
    }

    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _unverifiedRemoteUnbindSignal = null;
    _lastTransportDiagnosticError = null;
    _revokedDeviceSpaceId = '';
    _revokedDeviceReason = null;
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    _attentionReason = null;
    _loadFailed = false;
    _hasLocalPartnerAlias = false;
    _clearPendingRemoteProjections();
    _pendingPairingGeneration += 1;
    final meOnly = _ensureMeMember();
    final myDev = meOnly.findDevice(_myDeviceId);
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
    _notify();
    if (enableDiskPersistence) {
      await flushChanges();
    }
    return true;
  }

  /// 当前活跃传输通道是否已真实连上至少 1 个对端设备（绝不把 0 对端监听误报为已连通）。
  bool get hasLiveConnectedPeer {
    if (!isPaired) return false;
    final t = _transport;
    if (t == null) return false;
    if (t is LanRealtimeTransport) {
      return t.hasConnectedPeer;
    }
    if (t.kind == SyncTransportKind.mock) {
      return t.connectionState.isReadyForTransfer;
    }
    return false;
  }

  /// 真实同屏人数：本机 1 + 在线参与同屏的对端数；未真实连通对端时恒为 1（绝不硬编码假 2 端）。
  int get activeCoViewParticipantCount {
    if (!isPaired || !hasLiveConnectedPeer) return 1;
    final state = _coViewState;
    if (state == null) return 1;
    final participants = <String>{
      _myDeviceId,
      for (final id in state.participantDeviceIds)
        if (id.trim().isNotEmpty) id.trim(),
    };
    if (state.isFollowing && state.leaderDeviceId.trim().isNotEmpty) {
      participants.add(state.leaderDeviceId.trim());
    }
    return participants.length;
  }

  /// V11.2 使用空间主密钥加密媒体分片/缩略图/语音字节（优先走原生 Keystore AES-256-GCM，支持冷启动零明文驻留）。
  Future<Uint8List?> encryptMediaBlob({
    required String blobHash,
    required Uint8List plainBytes,
  }) async {
    if (!isPaired || !hasActiveSpaceKey || plainBytes.isEmpty) {
      return null;
    }
    final canonicalBlobSha = CoupleSpaceStore.canonicalChunkBlobHash(blobHash);
    if (canonicalBlobSha.isEmpty) return null;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'encryptChunk',
        <String, Object?>{
          'spaceId': _space.spaceId,
          'keyVersion': _space.spaceKeyVersion,
          'blobSha256': canonicalBlobSha,
          'blobHash': canonicalBlobSha,
          'chunkIndex': 0,
          'plainBytes': plainBytes,
        },
      );
      final enc = raw?['chunk'] ?? raw?['encryptedBytes'];
      if (enc is Uint8List && enc.length >= 28) return enc;
      if (enc is List && enc.length >= 28) {
        return Uint8List.fromList(enc.cast<int>());
      }
    } on MissingPluginException {
      // 纯 Dart 测试或无原生插件环境降级
    } on PlatformException {
      return null;
    }
    if (!_canFallbackToPureMemoryCrypto || _spaceKeyMaterial.isEmpty) {
      return null;
    }
    return SyncCryptoHelper.sealBlob(
      plaintext: plainBytes,
      spaceKeyMaterial: _spaceKeyMaterial,
      blobHash: canonicalBlobSha,
      keyVersion: _space.spaceKeyVersion,
    );
  }

  /// B-03：原生端「读同步缓存/源媒体 -> Keystore 加密」单跳零明文往返管道（消除 20MB 明文跨 MethodChannel 往返两次）。
  Future<Uint8List?> readAndEncryptMediaBlob({
    required String blobHash,
    required String tier,
    String? assetPath,
    int maxEdge = 256,
    int quality = 78,
  }) async {
    if (!isPaired || !hasActiveSpaceKey) {
      return null;
    }
    final canonicalBlobSha = CoupleSpaceStore.canonicalChunkBlobHash(blobHash);
    if (canonicalBlobSha.isEmpty) return null;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'readAndEncryptSyncBlob',
        <String, Object?>{
          'spaceId': _space.spaceId,
          'keyVersion': _space.spaceKeyVersion,
          'blobHash': blobHash.trim(),
          'blobSha256': canonicalBlobSha,
          'tier': tier,
          if (assetPath != null && assetPath.trim().isNotEmpty)
            'assetPath': assetPath.trim(),
          'maxEdge': maxEdge,
          'quality': quality,
        },
      );
      if (raw != null && raw['ok'] == true) {
        final enc = raw['encryptedBytes'] ?? raw['chunk'];
        if (enc is Uint8List && enc.length >= 28) return enc;
        if (enc is List && enc.length >= 28) {
          return Uint8List.fromList(enc.cast<int>());
        }
      }
      if (raw != null && raw['exists'] == false) {
        return null;
      }
    } on MissingPluginException {
      // 无原生插件环境由调用方回退旧测试路径
    } on PlatformException {
      return null;
    }
    return null;
  }

  /// B-03：原生端「Keystore 解密 -> 原生 SHA-256 校验 -> 原子落盘 sync_blobs」单跳零明文往返管道。
  Future<String?> decryptAndPersistMediaBlob({
    required String blobHash,
    required String tier,
    Uint8List? encryptedBytes,
    String? encryptedFilePath,
    bool verifyOriginalSha256 = true,
  }) async {
    if (!isPaired || !hasActiveSpaceKey) {
      return null;
    }
    if ((encryptedBytes == null || encryptedBytes.length < 28) &&
        (encryptedFilePath == null || encryptedFilePath.trim().isEmpty)) {
      return null;
    }
    final canonicalBlobSha = CoupleSpaceStore.canonicalChunkBlobHash(blobHash);
    if (canonicalBlobSha.isEmpty) return null;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'decryptAndWriteSyncBlob',
        <String, Object?>{
          'spaceId': _space.spaceId,
          'keyVersion': _space.spaceKeyVersion,
          'blobHash': blobHash.trim(),
          'blobSha256': canonicalBlobSha,
          'tier': tier,
          'verifyOriginalSha256': verifyOriginalSha256,
          'encryptedBytes': ?encryptedBytes,
          if (encryptedFilePath != null && encryptedFilePath.trim().isNotEmpty)
            'encryptedFilePath': encryptedFilePath.trim(),
        },
      );
      if (raw != null && raw['ok'] == true) {
        final path = (raw['path'] as String?)?.trim() ?? '';
        if (path.isNotEmpty) return path;
      }
    } on MissingPluginException {
      // 无原生插件环境由调用方回退纯 Dart 测试路径
    } on PlatformException {
      return null;
    }
    return null;
  }

  /// V11.2 使用空间主密钥解密媒体分片/缩略图/语音字节（支持冷启动零明文驻留走原生 Keystore）。
  Future<Uint8List?> decryptMediaBlob({
    required String blobHash,
    required Uint8List encryptedBytes,
  }) async {
    if (!isPaired || !hasActiveSpaceKey || encryptedBytes.length < 28) {
      return null;
    }
    final canonicalBlobSha = CoupleSpaceStore.canonicalChunkBlobHash(blobHash);
    if (canonicalBlobSha.isEmpty) return null;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'decryptChunk',
        <String, Object?>{
          'spaceId': _space.spaceId,
          'keyVersion': _space.spaceKeyVersion,
          'blobSha256': canonicalBlobSha,
          'blobHash': canonicalBlobSha,
          'chunkIndex': 0,
          'encryptedBytes': encryptedBytes,
        },
      );
      final plain = raw?['plaintext'] ?? raw?['plainBytes'];
      if (plain is Uint8List && plain.isNotEmpty) return plain;
      if (plain is List && plain.isNotEmpty) {
        return Uint8List.fromList(plain.cast<int>());
      }
    } on MissingPluginException {
      // 无原生插件环境走纯 Dart 降级验证
    } on PlatformException {
      return null;
    }
    if (!_canFallbackToPureMemoryCrypto || _spaceKeyMaterial.isEmpty) {
      return null;
    }
    try {
      return SyncCryptoHelper.openBlob(
        sealedBytes: encryptedBytes,
        spaceKeyMaterial: _spaceKeyMaterial,
        blobHash: canonicalBlobSha,
        keyVersion: _space.spaceKeyVersion,
      );
    } on SyncEnvelopeAuthException {
      // 兼容旧纯内存测试用原始逻辑键密封的密文
      if (canonicalBlobSha != blobHash.trim()) {
        try {
          return SyncCryptoHelper.openBlob(
            sealedBytes: encryptedBytes,
            spaceKeyMaterial: _spaceKeyMaterial,
            blobHash: blobHash.trim(),
            keyVersion: _space.spaceKeyVersion,
          );
        } on SyncEnvelopeAuthException {
          return null;
        }
      }
      return null;
    }
  }

  /// 通过当前活跃传输通道上传加密媒体 Blob（遵守省流策略与单人 0 外联红线）。
  Future<SyncBlobTransferResult> uploadEncryptedBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    final transport = _transport;
    if (!isPaired || isOutboundSyncBlocked || transport == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: isCurrentDeviceRevoked
            ? 'device_revoked'
            : (isAuthorizationUnverified
                  ? 'authorization_unverified'
                  : 'transport_not_ready'),
      );
    }
    return transport.uploadBlob(
      blobHash: blobHash,
      tier: tier,
      encryptedBytes: encryptedBytes,
    );
  }

  /// 通过当前活跃传输通道下载加密媒体 Blob。
  Future<SyncBlobTransferResult> downloadEncryptedBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async {
    final transport = _transport;
    if (!isPaired || isOutboundSyncBlocked || transport == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: isCurrentDeviceRevoked
            ? 'device_revoked'
            : (isAuthorizationUnverified
                  ? 'authorization_unverified'
                  : 'transport_not_ready'),
      );
    }
    return transport.downloadBlob(blobHash: blobHash, tier: tier);
  }

  /// V11.1 冷启动或配对恢复后按上次配置惰性挂接同步通道（单人未配对 100% 物理 0 实例化、0 外联）。
  Future<bool> autoReconnectFromSavedMeta(
    Map<SyncTransportKind, CoupleSyncTransport Function()> factories,
  ) async {
    if (!isPaired || _disposed || isOutboundSyncBlocked) return false;
    var kind = _space.transportKind;
    if (kind == SyncTransportKind.none) {
      if (!factories.containsKey(SyncTransportKind.lan)) {
        return false;
      }
      kind = SyncTransportKind.lan;
    }
    final factory = factories[kind];
    if (factory == null) return false;
    final meta = _savedTransportMeta;
    final currentDev = _space.me?.findDevice(_myDeviceId);
    final partnerMemberId =
        _space.partner?.memberId.trim().takeIfNotEmpty ??
        (meta['partnerMemberId'] as String?)?.trim().takeIfNotEmpty;
    final savedCandidateHosts = CoupleSpaceStore._extractSavedLanCandidateHosts(
      meta,
    );
    final config = SyncTransportConfig(
      spaceId: _space.spaceId,
      memberId: _myMemberId,
      deviceId: _myDeviceId,
      deviceName: currentDev?.deviceName ?? '我的设备',
      lanHost: (meta['lanHost'] as String?)?.trim(),
      lanPort: (meta['lanPort'] as num?)?.toInt(),
      lanCandidateHosts: savedCandidateHosts,
      bandwidthPolicy: _space.bandwidthPolicy,
      extra: <String, Object?>{'partnerMemberId': ?partnerMemberId},
    );
    final transport = factory();
    try {
      final ok = await connectTransport(transport, configOverride: config);
      if (!ok && !identical(_transport, transport)) {
        unawaited(transport.dispose().catchError((Object _) {}));
      }
      return ok;
    } catch (_) {
      if (!identical(_transport, transport)) {
        unawaited(transport.dispose().catchError((Object _) {}));
      }
      rethrow;
    }
  }

  /// 配对完成后自动复用/建立局域网同步通道、持久化 `transportKind = lan` 并触发首次存量相册补推。
  ///
  /// 支持多候选私网 IP（含手机个人热点子网与多网卡地址）顺序探测，并在配对刚完成后的切通道瞬态
  /// 进行短暂重试，消除发起方清空临时配对 token 窗口造成的连接假失败。
  Future<bool> autoConnectLanAfterPairing({
    String? peerHost,
    int? peerPort,
    List<String>? candidateHosts,
    LanRealtimeTransport? existingTransport,
    bool? isTemporaryFallback,
  }) async {
    if (!isPaired || _disposed || isOutboundSyncBlocked) return false;
    final validPort =
        (peerPort != null && peerPort >= 1024 && peerPort <= 65535)
        ? peerPort
        : null;
    final hostsToTry = <String>[];
    final primaryHost = peerHost?.trim() ?? '';
    if (primaryHost.isNotEmpty &&
        LanAddressGuard.isAllowedLanAddress(primaryHost)) {
      hostsToTry.add(primaryHost);
    }
    if (candidateHosts != null) {
      for (final raw in candidateHosts) {
        final h = raw.trim();
        if (h.isNotEmpty &&
            !hostsToTry.contains(h) &&
            LanAddressGuard.isAllowedLanAddress(h)) {
          hostsToTry.add(h);
        }
      }
    }
    final hasPeerEndpoint = hostsToTry.isNotEmpty && validPort != null;
    final currentDev = _space.me?.findDevice(_myDeviceId);
    final transport =
        existingTransport ??
        (_transport is LanRealtimeTransport
            ? _transport as LanRealtimeTransport
            : (debugLanTransportFactory?.call() ??
                  LanRealtimeTransport.live(channel: _syncChannel)));
    transport.clearExpectedPairingAckGuard();

    var ok = false;
    var connectedHost = '';
    if (hasPeerEndpoint) {
      for (var attempt = 0; attempt < 2 && isPaired && !_disposed; attempt++) {
        for (final host in hostsToTry) {
          if (!isPaired || _disposed) return false;
          final cfg = SyncTransportConfig(
            spaceId: _space.spaceId,
            memberId: _myMemberId,
            deviceId: _myDeviceId,
            deviceName: currentDev?.deviceName ?? '我的设备',
            lanHost: host,
            lanPort: validPort,
            lanCandidateHosts: hostsToTry,
            bandwidthPolicy: _space.bandwidthPolicy,
          );
          final res = await connectTransport(
            transport,
            configOverride: cfg,
            isTemporaryFallback: isTemporaryFallback,
          );
          if (res && transport.hasConnectedPeer) {
            ok = true;
            connectedHost = host;
            break;
          }
          if (res) {
            ok = true;
          }
        }
        if (transport.hasConnectedPeer) break;
        if (attempt == 0 && isPaired && !_disposed) {
          // 容忍发起方从临时配对监听切换至正式 HMAC 通道的短暂窗口。
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
      }
    }

    if (!ok && isPaired && !_disposed) {
      // 直连对端暂不可达时（如跨子网或对端正在切换监听），自动回退为本地 NSD 监听等待自动建连。
      final listenOnlyConfig = SyncTransportConfig(
        spaceId: _space.spaceId,
        memberId: _myMemberId,
        deviceId: _myDeviceId,
        deviceName: currentDev?.deviceName ?? '我的设备',
        bandwidthPolicy: _space.bandwidthPolicy,
      );
      ok = await connectTransport(
        transport,
        configOverride: listenOnlyConfig,
        isTemporaryFallback: isTemporaryFallback,
      );
    }

    if (ok && isPaired && !_disposed) {
      if (connectedHost.isNotEmpty &&
          validPort != null &&
          transport.hasConnectedPeer) {
        rememberTransportMeta(<String, dynamic>{
          ..._savedTransportMeta,
          'lanHost': connectedHost,
          'lanPort': validPort,
          if (hostsToTry.isNotEmpty) 'lanCandidateHosts': hostsToTry,
        });
      }
      if (_space.transportKind != SyncTransportKind.lan) {
        _space = _space.copyWith(transportKind: SyncTransportKind.lan);
        _notify();
      }
      onRequestBackfill?.call();
    }
    return ok;
  }

  /// 伴侣单方面解除双人绑定后的结构化通知（若有）。
  PartnerUnboundNotice? get partnerUnboundNotice => _space.partnerUnboundNotice;

  /// 是否存在尚未被用户确认阅知的伴侣解绑通知。
  bool get hasUnreadPartnerUnboundNotice {
    final notice = _space.partnerUnboundNotice;
    return notice != null && !notice.acknowledged;
  }

  /// 本机已记录的已解绑空间哈希墓碑集合（不含明文空间 ID）。
  Set<String> get localUnboundSpaceHashes =>
      Set<String>.unmodifiable(_localUnboundSpaceHashes);

  /// 标记当前伴侣解绑通知已被用户确认阅知（消隐顶部横幅/红点）。
  void acknowledgePartnerUnboundNotice() {
    final current = _space.partnerUnboundNotice;
    if (current == null || current.acknowledged) return;
    _space = _space.copyWith(
      partnerUnboundNotice: current.copyWith(acknowledged: true),
    );
    _notify();
  }

  /// 清除已阅知的伴侣解绑通知。
  void clearPartnerUnboundNotice() {
    if (_space.partnerUnboundNotice == null) return;
    _space = _space.copyWith(clearPartnerUnboundNotice: true);
    _notify();
  }
}
