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
      await clearPersistedCloudSession(spaceId: oldSpaceId);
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
    if (t.kind == SyncTransportKind.cloud) {
      if (t is CloudSyncTransport) {
        if (!t.isAuthenticated || !t.isRealtimeWebSocketLive) {
          return false;
        }
      }
      if (!t.connectionState.isReadyForTransfer) return false;
      return _discoveredPeers.any(
            (p) => p.isOnline && p.deviceId != _myDeviceId,
          ) ||
          (_space.partner?.hasAnyOnlineDevice ?? false);
    }
    return false;
  }

  /// R2：作为房主在云端注册授权房间（获取设备令牌并安全落盘，同时立即拉起已鉴权云端会话）。
  Future<CloudPairingResult?> enrollCloudHostRoom({
    required String cloudBaseUrl,
    required CoupleSyncTransport Function() transportFactory,
    int ttlSeconds = 600,
  }) async {
    if (_disposed || !isPaired || _mergeEngine.isDeviceRevoked(_myDeviceId)) {
      return null;
    }
    final cleanUrl = cloudBaseUrl.trim();
    if (cleanUrl.isEmpty) return null;

    final currentDev = _ensureMeMember().findDevice(_myDeviceId);
    final config = SyncTransportConfig(
      spaceId: _space.spaceId,
      memberId: _myMemberId,
      deviceId: _myDeviceId,
      deviceName: currentDev?.deviceName ?? '我的设备',
      endpointUrl: cleanUrl,
      cloudBaseUrl: cleanUrl,
      bandwidthPolicy: _space.bandwidthPolicy,
      extra: <String, Object?>{
        if (_space.partner?.memberId.trim().isNotEmpty == true)
          'partnerMemberId': _space.partner!.memberId.trim(),
      },
    );

    final rawTransport = transportFactory();
    if (rawTransport is! CloudSyncTransport) {
      unawaited(rawTransport.dispose().catchError((Object _) {}));
      return CloudPairingResult.failure(
        errorCode: 'invalid_transport_type',
        errorMessage: '云端授权需要 CloudSyncTransport 实例',
      );
    }
    final cloudTransport = rawTransport;

    // 第 1 步：初始化并校验云端基地址与基础配置（未鉴权时返回 false 但保留 _baseUri/_config）。
    await cloudTransport.connect(config);
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    if (!cloudTransport.isConfigured) {
      _lastCloudDiagnostics = cloudTransport.diagnostics;
      _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(
        cloudTransport.diagnostics.lastErrorMessage ?? '云端服务地址不符合安全规范',
      );
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      _notify();
      return CloudPairingResult.failure(
        errorCode:
            cloudTransport.diagnostics.lastErrorCode ?? 'invalid_endpoint',
        errorMessage: _lastTransportDiagnosticError,
      );
    }

    // 第 2 步：以零明文摘要创建 10 分钟云端授权房间（由 transport 自动持久化返回令牌）。
    final seal = await resolveActiveSafetySeal();
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    final emblemHash = _deriveCloudRoomEmblemHash(seal);
    final handshakeCipher = base64Url
        .encode(
          utf8.encode(
            SyncCryptoHelper.sha256Hex(
              'cloud_host:${_space.spaceId}:$_myMemberId:$_myDeviceId:$emblemHash',
            ),
          ),
        )
        .replaceAll('=', '');

    final res = await cloudTransport.createPairingRoom(
      identityPublicKeyB64: _myPublicKeyB64,
      handshakeCiphertextB64: handshakeCipher,
      securityEmblemHash: emblemHash,
      ttlSeconds: ttlSeconds,
    );
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    if (!res.ok) {
      _lastCloudDiagnostics = cloudTransport.diagnostics;
      _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(
        res.errorMessage ?? res.errorCode ?? '创建云端授权房间失败',
      );
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      _notify();
      return res;
    }

    final issuedTokens = res.tokens;
    if (issuedTokens != null &&
        issuedTokens.accessToken.isNotEmpty &&
        issuedTokens.refreshToken.isNotEmpty) {
      final normalizedUrl =
          SyncRepositoryIdentityHelper.normalizeEndpointUrl(cleanUrl) ??
          cleanUrl;
      await _cloudCredentialStore.save(
        CloudStoredSession(
          spaceId: _space.spaceId,
          memberId: _myMemberId,
          deviceId: _myDeviceId,
          baseUrl: normalizedUrl,
          accessToken: issuedTokens.accessToken,
          refreshToken: issuedTokens.refreshToken,
          accessTokenExpiresAtMs: issuedTokens.accessTokenExpiresAtMs,
          refreshTokenExpiresAtMs: issuedTokens.refreshTokenExpiresAtMs,
        ),
      );
    }

    final connectConfig = SyncTransportConfig(
      spaceId: config.spaceId,
      memberId: config.memberId,
      deviceId: config.deviceId,
      deviceName: config.deviceName,
      endpointUrl: config.endpointUrl,
      cloudBaseUrl: config.cloudBaseUrl,
      sessionToken: issuedTokens?.accessToken,
      bandwidthPolicy: config.bandwidthPolicy,
      extra: <String, Object?>{
        ...config.extra,
        if (issuedTokens != null && issuedTokens.refreshToken.isNotEmpty)
          'refreshToken': issuedTokens.refreshToken,
        if (issuedTokens != null && issuedTokens.accessTokenExpiresAtMs > 0)
          'accessTokenExpiresAtMs': issuedTokens.accessTokenExpiresAtMs,
        if (issuedTokens != null && issuedTokens.refreshTokenExpiresAtMs > 0)
          'refreshTokenExpiresAtMs': issuedTokens.refreshTokenExpiresAtMs,
      },
    );
    if (_unverifiedRemoteUnbindSignal == null && !_orphanNativeLockDetected) {
      _attentionReason = null;
    }
    await _connectTransportInternal(
      cloudTransport,
      configOverride: connectConfig,
      allowRevokedCloudReauth: true,
    );
    return res;
  }

  /// R2：凭短码加入云端授权房间（自动安全落盘令牌并立即建立已鉴权云端会话）。
  Future<CloudPairingResult?> joinCloudPairingRoom({
    required String cloudBaseUrl,
    required String roomCode,
    required CoupleSyncTransport Function() transportFactory,
    String joinMode = 'partner',
  }) async {
    if (_disposed || !isPaired || _mergeEngine.isDeviceRevoked(_myDeviceId)) {
      return null;
    }
    final cleanUrl = cloudBaseUrl.trim();
    final cleanCode = roomCode.trim().toUpperCase();
    if (cleanUrl.isEmpty || cleanCode.isEmpty) return null;

    final currentDev = _ensureMeMember().findDevice(_myDeviceId);
    final config = SyncTransportConfig(
      spaceId: _space.spaceId,
      memberId: _myMemberId,
      deviceId: _myDeviceId,
      deviceName: currentDev?.deviceName ?? '我的设备',
      endpointUrl: cleanUrl,
      cloudBaseUrl: cleanUrl,
      bandwidthPolicy: _space.bandwidthPolicy,
      extra: <String, Object?>{
        if (_space.partner?.memberId.trim().isNotEmpty == true)
          'partnerMemberId': _space.partner!.memberId.trim(),
      },
    );

    final rawTransport = transportFactory();
    if (rawTransport is! CloudSyncTransport) {
      unawaited(rawTransport.dispose().catchError((Object _) {}));
      return CloudPairingResult.failure(
        errorCode: 'invalid_transport_type',
        errorMessage: '云端授权需要 CloudSyncTransport 实例',
      );
    }
    final cloudTransport = rawTransport;

    await cloudTransport.connect(config);
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    if (!cloudTransport.isConfigured) {
      _lastCloudDiagnostics = cloudTransport.diagnostics;
      _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(
        cloudTransport.diagnostics.lastErrorMessage ?? '云端服务地址不符合安全规范',
      );
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      _notify();
      return CloudPairingResult.failure(
        errorCode:
            cloudTransport.diagnostics.lastErrorCode ?? 'invalid_endpoint',
        errorMessage: _lastTransportDiagnosticError,
      );
    }

    final seal = await resolveActiveSafetySeal();
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    final emblemHash = _deriveCloudRoomEmblemHash(seal);
    final handshakeCipher = base64Url
        .encode(
          utf8.encode(
            SyncCryptoHelper.sha256Hex(
              'cloud_join:${_space.spaceId}:$_myMemberId:$_myDeviceId:$cleanCode:$emblemHash',
            ),
          ),
        )
        .replaceAll('=', '');

    final res = await cloudTransport.joinPairingRoom(
      roomCode: cleanCode,
      identityPublicKeyB64: _myPublicKeyB64,
      handshakeCiphertextB64: handshakeCipher,
      securityEmblemHash: emblemHash,
      joinMode: joinMode,
    );
    if (_disposed || !isPaired) {
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      return null;
    }
    if (!res.ok) {
      _lastCloudDiagnostics = cloudTransport.diagnostics;
      _lastTransportDiagnosticError = CoupleSpaceStore.formatTransportErrorMessage(
        res.errorMessage ?? res.errorCode ?? '加入云端授权房间失败',
      );
      unawaited(cloudTransport.dispose().catchError((Object _) {}));
      _notify();
      return res;
    }

    final issuedTokens = res.tokens;
    if (issuedTokens != null &&
        issuedTokens.accessToken.isNotEmpty &&
        issuedTokens.refreshToken.isNotEmpty) {
      final normalizedUrl =
          SyncRepositoryIdentityHelper.normalizeEndpointUrl(cleanUrl) ??
          cleanUrl;
      await _cloudCredentialStore.save(
        CloudStoredSession(
          spaceId: _space.spaceId,
          memberId: _myMemberId,
          deviceId: _myDeviceId,
          baseUrl: normalizedUrl,
          accessToken: issuedTokens.accessToken,
          refreshToken: issuedTokens.refreshToken,
          accessTokenExpiresAtMs: issuedTokens.accessTokenExpiresAtMs,
          refreshTokenExpiresAtMs: issuedTokens.refreshTokenExpiresAtMs,
        ),
      );
    }

    final connectConfig = SyncTransportConfig(
      spaceId: config.spaceId,
      memberId: config.memberId,
      deviceId: config.deviceId,
      deviceName: config.deviceName,
      endpointUrl: config.endpointUrl,
      cloudBaseUrl: config.cloudBaseUrl,
      sessionToken: issuedTokens?.accessToken,
      bandwidthPolicy: config.bandwidthPolicy,
      extra: <String, Object?>{
        ...config.extra,
        if (issuedTokens != null && issuedTokens.refreshToken.isNotEmpty)
          'refreshToken': issuedTokens.refreshToken,
        if (issuedTokens != null && issuedTokens.accessTokenExpiresAtMs > 0)
          'accessTokenExpiresAtMs': issuedTokens.accessTokenExpiresAtMs,
        if (issuedTokens != null && issuedTokens.refreshTokenExpiresAtMs > 0)
          'refreshTokenExpiresAtMs': issuedTokens.refreshTokenExpiresAtMs,
      },
    );
    if (_unverifiedRemoteUnbindSignal == null && !_orphanNativeLockDetected) {
      _attentionReason = null;
    }
    await _connectTransportInternal(
      cloudTransport,
      configOverride: connectConfig,
      allowRevokedCloudReauth: true,
    );
    return res;
  }

  /// R2：清理当前活跃云端通道与安全存储中持久化的云端会话凭据。
  Future<void> clearPersistedCloudSession({String? spaceId}) async {
    final targetSpaceId = (spaceId ?? _space.spaceId).trim();
    final active = _transport;
    if (active is CloudSyncTransport) {
      try {
        await active.clearPersistedSession(
          spaceId: targetSpaceId.isNotEmpty ? targetSpaceId : null,
        );
      } catch (e) {
        DiagnosticLogService.instance.record(
          module: 'couple_space',
          action: 'clear_cloud_session',
          code: e.runtimeType.toString(),
        );
      }
    }
    if (targetSpaceId.isNotEmpty) {
      try {
        await _cloudCredentialStore.clear(spaceId: targetSpaceId);
      } catch (e) {
        DiagnosticLogService.instance.record(
          module: 'couple_space',
          action: 'clear_cloud_cred',
          code: e.runtimeType.toString(),
        );
      }
    }
    if (targetSpaceId.isEmpty || targetSpaceId == _space.spaceId) {
      _lastCloudDiagnostics = null;
    }
  }

  String _deriveCloudRoomEmblemHash(BoundSafetyEmblemSeal? seal) {
    if (seal != null && seal.commitmentHex.trim().isNotEmpty) {
      return SyncCryptoHelper.sha256Hex(seal.commitmentHex.trim());
    }
    final codes = _space.safetyEmblems.map((e) => e.code).join('|');
    if (codes.isNotEmpty) {
      return SyncCryptoHelper.sha256Hex('${_space.spaceId}|$codes');
    }
    return SyncCryptoHelper.sha256Hex('${_space.spaceId}|$_myPublicKeyB64');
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
            : (isCloudAuthorizationUnverified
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
            : (isCloudAuthorizationUnverified
                  ? 'authorization_unverified'
                  : 'transport_not_ready'),
      );
    }
    return transport.downloadBlob(blobHash: blobHash, tier: tier);
  }

  /// Verifies the saved Cloud authorization without adopting a sync transport.
  Future<bool> verifySavedCloudAuthorization(
    CoupleSyncTransport Function() createTransport,
  ) async {
    final endpoint = savedCloudEndpointUrl;
    if (!isCloudAuthorizationUnverified || _disposed || endpoint == null) {
      return false;
    }
    final spaceId = _space.spaceId.trim();
    final memberId = _myMemberId;
    final deviceId = _myDeviceId;
    final transport = createTransport();
    try {
      if (transport is! CloudSyncTransport) return false;
      final connected = await transport.connect(
        SyncTransportConfig(
          spaceId: spaceId,
          memberId: memberId,
          deviceId: deviceId,
          cloudBaseUrl: endpoint,
        ),
      );
      if (_disposed ||
          !isPaired ||
          _space.spaceId.trim() != spaceId ||
          _myMemberId != memberId ||
          _myDeviceId != deviceId ||
          savedCloudEndpointUrl != endpoint ||
          isCurrentDeviceRevoked) {
        return false;
      }
      if (transport.diagnostics.readiness == CloudReadinessState.deviceRevoked) {
        _markCurrentDeviceRevoked(reason: transport.diagnostics.lastErrorMessage);
        _attentionReason = _revokedDeviceReason;
        _space = _space.copyWith(syncStatus: CoupleSyncStatus.attentionNeeded);
        _notify();
        return false;
      }
      if (!connected || !transport.isAuthenticated) return false;
      _cloudSessionEstablishedSpaceId = spaceId;
      _unverifiedCloudAuthSpaceId = '';
      if (!_orphanNativeLockDetected && _unverifiedRemoteUnbindSignal == null) {
        _attentionReason = null;
      }
      _space = _space.copyWith(syncStatus: _deriveHealthyStatus());
      _notify();
      return true;
    } catch (_) {
      return false;
    } finally {
      await transport.dispose().catchError((Object _) {});
    }
  }

  /// V11.1 冷启动或配对恢复后按上次配置惰性挂接同步通道（单人未配对 100% 物理 0 实例化、0 外联）。
  Future<bool> autoReconnectFromSavedMeta(
    Map<SyncTransportKind, CoupleSyncTransport Function()> factories,
  ) async {
    if (!isPaired || _disposed || isCurrentDeviceRevoked) return false;
    var kind = _space.transportKind;
    final reconnectSpaceId = _space.spaceId;
    final reconnectMemberId = _myMemberId;
    final reconnectDeviceId = _myDeviceId;
    final metaBeforeRecovery = _savedTransportMeta;
    // P1-4：针对 5185 遗留污染快照（transportKind=lan 但仍保存 cloudUrl），
    // 能确定原 Cloud 首选时冷启自动恢复 Cloud；用户主动选 LAN 或来源不明时不强制改回。
    if (kind == SyncTransportKind.lan &&
        factories.containsKey(SyncTransportKind.cloud)) {
      final candidateCloudUrl = _extractSavedCloudUrl(
        metaBeforeRecovery,
        transportKind: SyncTransportKind.lan,
      );
      if (candidateCloudUrl != null && candidateCloudUrl.isNotEmpty) {
        var recoveryState = _resolveCloudPreferenceRecoveryState();
        if (recoveryState ==
            CloudPreferenceRecoveryState.ambiguousLegacyLanWithCloudMeta) {
          CloudStoredSession? storedSession;
          try {
            storedSession = await _cloudCredentialStore.load(
              spaceId: reconnectSpaceId,
              baseUrl: candidateCloudUrl,
              deviceId: reconnectDeviceId,
            );
          } catch (_) {
            storedSession = null;
          }
          if (_disposed ||
              !isPaired ||
              isCurrentDeviceRevoked ||
              _space.spaceId != reconnectSpaceId ||
              _myMemberId != reconnectMemberId ||
              _myDeviceId != reconnectDeviceId ||
              _space.transportKind != kind ||
              !identical(_savedTransportMeta, metaBeforeRecovery)) {
            return false;
          }
          if (storedSession != null) {
            recoveryState = _resolveCloudPreferenceRecoveryState(
              hasStoredCloudSession: true,
            );
          }
        }
        if (recoveryState ==
            CloudPreferenceRecoveryState.autoRecoverableCloud) {
          kind = SyncTransportKind.cloud;
          final restoredMeta = Map<String, dynamic>.from(_savedTransportMeta);
          restoredMeta['cloudUrl'] = candidateCloudUrl;
          restoredMeta['cloudBaseUrl'] = candidateCloudUrl;
          restoredMeta['endpointUrl'] = candidateCloudUrl;
          restoredMeta['preferredTransportKind'] =
              SyncTransportKind.cloud.storageValue;
          rememberTransportMeta(restoredMeta);
          _space = _space.copyWith(transportKind: SyncTransportKind.cloud);
          _notify();
        }
      }
    }
    if (isCloudAuthorizationUnverified && kind != SyncTransportKind.cloud) {
      final verifyFactory = factories[SyncTransportKind.cloud];
      if (verifyFactory == null ||
          !await verifySavedCloudAuthorization(verifyFactory) ||
          _disposed ||
          !isPaired ||
          _space.spaceId != reconnectSpaceId ||
          _myMemberId != reconnectMemberId ||
          _myDeviceId != reconnectDeviceId ||
          isOutboundSyncBlocked) {
        return false;
      }
      kind = _space.transportKind;
    }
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
    final savedWebdavUrl =
        ((meta['webdavUrl'] as String?) ??
                (meta['webdavBaseUrl'] as String?) ??
                (kind == SyncTransportKind.webdav
                    ? meta['endpointUrl'] as String?
                    : null))
            ?.trim();
    final savedCloudUrl =
        ((meta['cloudUrl'] as String?) ??
                (meta['cloudBaseUrl'] as String?) ??
                (kind == SyncTransportKind.cloud
                    ? meta['endpointUrl'] as String?
                    : null))
            ?.trim();
    final savedEndpoint = switch (kind) {
      SyncTransportKind.webdav => savedWebdavUrl,
      SyncTransportKind.cloud => savedCloudUrl,
      _ => (meta['endpointUrl'] as String?)?.trim(),
    };
    final savedWebdavUser =
        ((meta['webdavUsername'] as String?) ??
                (meta['webdavUser'] as String?))
            ?.trim();
    final savedWebdavRoot =
        ((meta['webdavRootPath'] as String?) ??
                (meta['webdavRoot'] as String?) ??
                '/withyou_sync')
            .trim();
    final partnerMemberId =
        _space.partner?.memberId.trim().takeIfNotEmpty ??
        (meta['partnerMemberId'] as String?)?.trim().takeIfNotEmpty;
    final savedCandidateHosts = CoupleSpaceStore._extractSavedLanCandidateHosts(meta);
    final config = SyncTransportConfig(
      spaceId: _space.spaceId,
      memberId: _myMemberId,
      deviceId: _myDeviceId,
      deviceName: currentDev?.deviceName ?? '我的设备',
      lanHost: (meta['lanHost'] as String?)?.trim(),
      lanPort: (meta['lanPort'] as num?)?.toInt(),
      lanCandidateHosts: savedCandidateHosts,
      endpointUrl: savedEndpoint?.isNotEmpty == true ? savedEndpoint : null,
      webdavBaseUrl: savedWebdavUrl?.isNotEmpty == true ? savedWebdavUrl : null,
      webdavUsername:
          savedWebdavUser?.isNotEmpty == true ? savedWebdavUser : null,
      webdavRootPath:
          savedWebdavRoot.isNotEmpty ? savedWebdavRoot : '/withyou_sync',
      cloudBaseUrl: savedCloudUrl?.isNotEmpty == true ? savedCloudUrl : null,
      bandwidthPolicy: _space.bandwidthPolicy,
      extra: <String, Object?>{
        'partnerMemberId': ?partnerMemberId,
        if (savedWebdavRoot.isNotEmpty) 'webdavRootPath': savedWebdavRoot,
        if (savedWebdavRoot.isNotEmpty) 'webdavRoot': savedWebdavRoot,
        if (savedWebdavUser != null && savedWebdavUser.isNotEmpty)
          'webdavUser': savedWebdavUser,
        if (meta['webdavPresetId'] is String)
          'webdavPresetId': meta['webdavPresetId'],
        if (meta['allowPrivateLanHttps'] is bool)
          'allowPrivateLanHttps': meta['allowPrivateLanHttps'],
      },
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
    final bool preservePreferredCloud = isTemporaryFallback == true
        ? _space.transportKind == SyncTransportKind.cloud
        : (isTemporaryFallback == false ? false : _hasSavedCloudPreference());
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
            isTemporaryFallback: preservePreferredCloud,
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
        isTemporaryFallback: preservePreferredCloud,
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
      if (!preservePreferredCloud &&
          _space.transportKind != SyncTransportKind.lan) {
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
