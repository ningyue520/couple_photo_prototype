part of '../couple_space_store.dart';

extension CoupleSpaceStorePart04 on CoupleSpaceStore {

  /// 注册伴侣单方面解绑观察者（供 `CoupleLibraryBridge` 与 UI 响应）。
  void addPartnerUnboundListener(PartnerUnboundCallback listener) {
    if (!_partnerUnboundListeners.contains(listener)) {
      _partnerUnboundListeners.add(listener);
    }
  }

  /// 移除通过 [addPartnerUnboundListener] 注册的监听器。
  void removePartnerUnboundListener(PartnerUnboundCallback listener) {
    _partnerUnboundListeners.remove(listener);
  }

  /// 5 分钟智能折叠聚合后的动态信箱列表（最新优先，带版本号缓存防高频重建卡顿）。
  List<CoupleActivityEvent> get aggregatedActivities {
    if (_cachedActivitiesRevision != _activitiesRevision) {
      _cachedAggregatedActivities =
          CoupleActivityAggregator.aggregate(_rawActivities);
      _cachedActivitiesRevision = _activitiesRevision;
    }
    return _cachedAggregatedActivities;
  }

  int get unreadActivityCount =>
      aggregatedActivities.where((e) => !e.isRead).length;

  /// 当前成员视角下某本相册的有序可见照片列表。
  List<SyncPhotoRecord> visiblePhotosInAlbum(String albumId) =>
      _mergeEngine.visiblePhotosInAlbum(albumId, viewerMemberId: _myMemberId);

  /// 查询某张照片在当前成员视角下的三态双心状态。
  /// 优先读已同步照片表，未入表时自动回退聚合 `_heartClocks`，根除未同步旧图点心无响应死锁。
  DualHeartState dualHeartStateOf(String photoId) {
    final likedMembers = _mergeEngine.likedMemberIdsFor(photoId);
    if (likedMembers.isEmpty) return DualHeartState.none;
    final mine = likedMembers.contains(_myMemberId);
    final partnerId = _space.partner?.memberId;
    final partnerLiked = partnerId != null && partnerId.isNotEmpty
        ? likedMembers.contains(partnerId)
        : likedMembers.any((id) => id != _myMemberId);
    if (mine && partnerLiked) return DualHeartState.mutual;
    if (mine) return DualHeartState.mineOnly;
    if (partnerLiked) return DualHeartState.partnerOnly;
    return DualHeartState.none;
  }

  /// 注册远端操作合入监听器（仅在收到并合并远端 `SyncOp` 时触发，本地操作不触发）。
  void addRemoteOpsAppliedListener(RemoteOpsAppliedCallback listener) {
    if (!_remoteOpsAppliedListeners.contains(listener)) {
      _remoteOpsAppliedListeners.add(listener);
    }
  }

  /// 移除通过 [addRemoteOpsAppliedListener] 注册的监听器。
  void removeRemoteOpsAppliedListener(RemoteOpsAppliedCallback listener) {
    _remoteOpsAppliedListeners.remove(listener);
  }

  /// 计算当前双人引擎确定性状态指纹。
  String computeDeterministicDigest() =>
      _mergeEngine.computeDeterministicDigest();

  // ==================== 原生通道探测与优雅降级 ====================

  /// 探测原生同步通道 `couple_photo_prototype/couple_sync` 能力；
  /// 无原生宿主（如单元测试环境）自动平滑降级为纯内存引擎，绝不抛异常。
  Future<Map<String, Object?>> queryNativeSyncCapabilities() async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'getCapabilities',
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        if (raw['nativeCrypto'] == true) {
          _nativeCryptoChannelAvailable = true;
        }
        return raw.map((k, v) => MapEntry<String, Object?>(k.toString(), v));
      }
    } on MissingPluginException {
      _nativeChannelAvailable = false;
      _nativeCryptoChannelAvailable = false;
    } on PlatformException {
      _nativeChannelAvailable = false;
      _nativeCryptoChannelAvailable = false;
    } catch (_) {
      _nativeChannelAvailable = false;
      _nativeCryptoChannelAvailable = false;
    }
    return const <String, Object?>{
      'nativeCrypto': false,
      'lanNsd': false,
      'webdav': false,
      'fallbackMode': 'pure_memory',
    };
  }

  bool get _canFallbackToPureMemoryCrypto =>
      allowPureMemoryCryptoFallback && !_nativeCryptoChannelAvailable;

  Future<String> _tryNativeIdentityPublicKey() async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'generateKeyPair',
        <String, Object?>{'deviceId': _myDeviceId},
      );
      final pub = raw?['publicKeyB64']?.toString().trim();
      if (pub != null && pub.isNotEmpty) {
        _nativeChannelAvailable = true;
        _nativeCryptoChannelAvailable = true;
        return pub;
      }
      if (raw != null) {
        throw const SyncEnvelopeAuthException('原生 generateKeyPair 返回缺少 publicKeyB64');
      }
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生加密通道不可用且已禁用纯内存降级');
      }
    } on PlatformException catch (e) {
      _setAttention('原生密钥生成失败(${e.code})：${e.message ?? ''}');
      throw SyncEnvelopeAuthException(
        '原生 generateKeyPair 失败(${e.code}): ${e.message ?? ''}',
      );
    }
    return _myPublicKeyB64;
  }

  Future<void> _tryNativeStoreSpaceKey(
    String spaceId,
    String keyMaterial, {
    String partnerMemberId = '',
  }) async {
    Future<void> invokeStore() async {
      await _syncChannel.invokeMethod<Object?>(
        'storeSpaceMasterKey',
        <String, Object?>{
          'spaceId': spaceId,
          'spaceKeyB64': keyMaterial,
          if (partnerMemberId.trim().isNotEmpty)
            'partnerMemberId': partnerMemberId.trim(),
        },
      );
      _nativeChannelAvailable = true;
      _nativeCryptoChannelAvailable = true;
      _orphanNativeLockDetected = false;
      _orphanNativeLockSpaceIdHash = '';
    }

    try {
      await invokeStore();
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生密钥托管不可用且已禁用纯内存降级');
      }
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        // P0-1: 本地明确未配对且无有效待配对时，原生锁属历史残留孤儿锁，优先通过专用接口安全自愈一次！
        if (!_space.isPaired && !_hasActiveUnexpiredPendingPairing()) {
          final cleared = await _tryNativeForceResetOrphanLock(
            reason: 'auto_heal_on_store_space_key',
          );
          if (cleared) {
            try {
              await invokeStore();
              return;
            } on PlatformException catch (retryErr) {
              if (retryErr.code != 'EXCLUSIVE_BINDING_LOCKED') {
                _setAttention(
                  '原生空间密钥保存失败(${retryErr.code})：${retryErr.message ?? ''}',
                );
                throw SyncEnvelopeAuthException(
                  '原生 storeSpaceMasterKey 失败(${retryErr.code}): ${retryErr.message ?? ''}',
                );
              }
            }
          }
          _orphanNativeLockDetected = true;
          _attentionReason = '检测到历史残留的硬件排他锁，清除异常残留锁后即可正常配对';
          _notify();
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.notPendingPairing,
            message: '检测到历史残留的硬件排他锁（当前本机处于未配对状态），请点击「清除异常残留锁」后重试',
            currentSpaceId: _space.spaceId,
            currentPartnerName: '',
          );
        }
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message:
              '硬件级排他锁处于活跃状态，解除当前绑定前不可写入新空间主密钥',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
      _setAttention('原生空间密钥保存失败(${e.code})：${e.message ?? ''}');
      throw SyncEnvelopeAuthException(
        '原生 storeSpaceMasterKey 失败(${e.code}): ${e.message ?? ''}',
      );
    }
  }

  /// 仅在用户主动添加本人第二台设备码且冷启动内存中无明文密钥时，短时从原生 Keystore 安全导出。
  /// 优先调用 V11.2 统一契约 `exportSameAccountDeviceAuthBundle`，无新方法时平滑兼容旧通道名。
  Future<String> _tryNativeExportSpaceKeyForDeviceAuth(String spaceId) async {
    Future<String> extractKey(Map<Object?, Object?>? raw) async {
      if (raw == null) return '';
      _nativeChannelAvailable = true;
      final candidates = <Object?>[
        raw['spaceKeyB64'],
        raw['sharedSpaceKeyMaterial'],
        raw['keyBase64'],
      ];
      for (final item in candidates) {
        final str = (item as String?)?.trim() ?? '';
        if (str.isNotEmpty) return str;
      }
      return '';
    }

    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'exportSameAccountDeviceAuthBundle',
        <String, Object?>{'spaceId': spaceId},
      );
      final exported = await extractKey(raw);
      if (exported.isNotEmpty) return exported;
    } on MissingPluginException {
      // 回退到旧通道名兼容
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message: '硬件排他锁校验失败，拒绝导出设备授权密钥',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
      return '';
    }

    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'exportSpaceMasterKeyForDeviceAuth',
        <String, Object?>{'spaceId': spaceId},
      );
      return await extractKey(raw);
    } on MissingPluginException {
      // 无原生宿主环境返回空
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message: '硬件排他锁校验失败，拒绝导出设备授权密钥',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
    }
    return '';
  }

  Future<bool> _tryNativeClearSpaceKey(
    String spaceId, {
    bool forceClearOrphanLock = false,
  }) async {
    try {
      // R2-P0-APP-03 / P0-NET-01：保留合法非空 spaceId，绝不盲目覆写为 '*' 误伤解绑墓碑包装密钥。
      final trimmed = spaceId.trim();
      final targetId = trimmed.isEmpty ? '*' : trimmed;
      await _syncChannel.invokeMethod<Object?>(
        'clearSpaceMasterKey',
        <String, Object?>{
          'spaceId': targetId,
          if (forceClearOrphanLock) 'forceClearOrphanLock': true,
        },
      );
      return true;
    } on MissingPluginException {
      // 无原生宿主测试环境下平滑跳过。
      return true;
    } on PlatformException {
      // 解绑清理阶段尽力释放，不阻断本地解绑回退到 soloOffline。
      return false;
    }
  }

  /// 优先调用原生专用孤儿排他锁清理通道 `forceResetOrphanExclusiveBindingLock`（不破坏离线解绑墓碑包装密钥），
  /// 在未实现该方法的旧宿主/测试环境下再降级回落 `clearSpaceMasterKey('*', forceClearOrphanLock: true)`。
  Future<bool> _tryNativeForceResetOrphanLock({
    String reason = 'orphan_lock_reset',
  }) async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'forceResetOrphanExclusiveBindingLock',
        <String, Object?>{'reason': reason},
      );
      if (raw != null && raw['ok'] == false) {
        return false;
      }
      return true;
    } on MissingPluginException {
      return _tryNativeClearSpaceKey('*', forceClearOrphanLock: true);
    } on PlatformException {
      return false;
    }
  }

  /// 冷启加载后对账原生硬件排他锁，防止磁盘快照与原生 Keystore 排他锁撕裂造成「单人态却被硬锁拦截」死砖。
  Future<void> _reconcileNativeExclusiveBindingLockOnLoad() async {
    try {
      final lockRaw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'getExclusiveBindingLock',
      );
      if (lockRaw == null) return;
      _nativeChannelAvailable = true;
      final locked = lockRaw['locked'] == true;
      final lockedHash = (lockRaw['spaceIdHash'] as String?)?.trim() ?? '';
      final isLocalUnboundOrSolo =
          !_space.isPaired && !_hasActiveUnexpiredPendingPairing();

      if (!locked || lockedHash.isEmpty) {
        _orphanNativeLockDetected = false;
        _orphanNativeLockSpaceIdHash = '';
        if (isLocalUnboundOrSolo && _space.exclusiveBindingLock != null) {
          _space = _space.copyWith(clearExclusiveBindingLock: true);
          if (enableDiskPersistence) {
            await flushChanges();
          }
        }
        return;
      }

      // P0-1 核心修复：本地已明确处于单人离线 / 已解绑态（1/2 成员，无伴侣），原生仍残留硬件锁 -> 优先调用专用孤儿锁自愈！
      if (isLocalUnboundOrSolo) {
        final cleared = await _tryNativeForceResetOrphanLock(
          reason: 'cold_start_reconcile_orphan_lock',
        );
        var stillLocked = !cleared;
        if (cleared) {
          try {
            final recheck = await _syncChannel.invokeMapMethod<Object?, Object?>(
              'getExclusiveBindingLock',
            );
            stillLocked = recheck != null && recheck['locked'] == true;
          } on MissingPluginException {
            stillLocked = false;
          } on PlatformException {
            stillLocked = false;
          }
        }
        if (!stillLocked) {
          _orphanNativeLockDetected = false;
          _orphanNativeLockSpaceIdHash = '';
          if (_space.exclusiveBindingLock != null ||
              _space.pendingInviteMeta != null) {
            _space = _space.copyWith(
              clearExclusiveBindingLock: true,
              clearPendingInviteMeta: true,
            );
            if (enableDiskPersistence) {
              await flushChanges();
            }
          }
        } else {
          _orphanNativeLockDetected = true;
          _orphanNativeLockSpaceIdHash = lockedHash;
          _attentionReason = '检测到上次配对残留的硬件排他锁，请点击「清除异常残留锁」恢复配对';
        }
        return;
      }

      if (_space.spaceId.isNotEmpty && !_space.spaceId.startsWith('solo_')) {
        final localHash = SyncCryptoHelper.lanSpaceIdHash(_space.spaceId);
        if (localHash != lockedHash) {
          _orphanNativeLockDetected = true;
          _orphanNativeLockSpaceIdHash = lockedHash;
          _attentionReason = '检测到原生硬件排他锁与本地空间记录不一致，已暂停自动同步保护数据';
          if (_space.isPaired) {
            _space = _space.copyWith(
              syncStatus: CoupleSyncStatus.attentionNeeded,
            );
          }
        } else {
          _orphanNativeLockDetected = false;
          _orphanNativeLockSpaceIdHash = '';
        }
      }
    } on MissingPluginException {
      // 无原生宿主测试环境下平滑跳过。
    } on PlatformException {
      // 探测异常不阻断启动加载。
    }
  }

  /// 冷启零明文态通过原生 Keystore 补封伴侣排他锁并获取确定性 16-hex 密钥指纹。
  Future<({bool ok, String spaceKeyFingerprint})>
  _tryNativeSealExclusiveBindingPartner(
    String spaceId,
    String partnerMemberId,
  ) async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'sealExclusiveBindingPartner',
        <String, Object?>{
          'spaceId': spaceId,
          'partnerMemberId': partnerMemberId,
        },
      );
      if (raw == null) {
        return (ok: false, spaceKeyFingerprint: '');
      }
      _nativeChannelAvailable = true;
      final ok = raw['ok'] != false;
      final fp = (raw['spaceKeyFingerprint'] as String?)?.trim() ?? '';
      return (ok: ok, spaceKeyFingerprint: fp);
    } on MissingPluginException {
      return (ok: true, spaceKeyFingerprint: '');
    } on PlatformException catch (e) {
      if (e.code == 'EXCLUSIVE_BINDING_LOCKED') {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message: '硬件排他锁已锁定其他双人空间，解除当前绑定前拒绝覆写',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
      return (ok: false, spaceKeyFingerprint: '');
    }
  }

  /// 计算配对回执 MAC（有内存密钥走纯 Dart，冷启零明文态调原生 Keystore HMAC 通道）。
  Future<String> _computePairingReceiptMacSafe({
    required String spaceId,
    required String challengeCode,
    required String partnerMemberId,
    required String partnerPublicKeyB64,
  }) async {
    if (_spaceKeyMaterial.isNotEmpty) {
      return SyncCryptoHelper.computePairingReceiptMac(
        spaceKeyMaterial: _spaceKeyMaterial,
        spaceId: spaceId,
        challengeCode: challengeCode,
        partnerMemberId: partnerMemberId,
        partnerPublicKeyB64: partnerPublicKeyB64,
      );
    }
    if (!_hasActiveSpaceKey) return '';
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'computePairingReceiptMac',
        <String, Object?>{
          'spaceId': spaceId.trim(),
          'challengeCode': challengeCode.trim(),
          'partnerMemberId': partnerMemberId.trim(),
          'partnerPublicKeyB64': partnerPublicKeyB64.trim(),
        },
      );
      return (raw?['ackMac'] as String?)?.trim() ?? '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  /// 验签配对回执 MAC（强制非空；冷启零明文态调原生 Keystore HMAC 通道，严禁静默放行）。
  Future<bool> _verifyPairingReceiptMacSafe({
    required String spaceId,
    required String challengeCode,
    required String partnerMemberId,
    required String partnerPublicKeyB64,
    required String actualMac,
  }) async {
    final cleanMac = actualMac.trim();
    if (cleanMac.isEmpty) return false;
    if (_spaceKeyMaterial.isNotEmpty) {
      return SyncCryptoHelper.verifyPairingReceiptMac(
        spaceKeyMaterial: _spaceKeyMaterial,
        spaceId: spaceId,
        challengeCode: challengeCode,
        partnerMemberId: partnerMemberId,
        partnerPublicKeyB64: partnerPublicKeyB64,
        actualMac: cleanMac,
      );
    }
    if (!_hasActiveSpaceKey) return false;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'verifyPairingReceiptMac',
        <String, Object?>{
          'spaceId': spaceId.trim(),
          'challengeCode': challengeCode.trim(),
          'partnerMemberId': partnerMemberId.trim(),
          'partnerPublicKeyB64': partnerPublicKeyB64.trim(),
          'ackMac': cleanMac,
        },
      );
      return raw?['verified'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 计算云端 410 / WS `space_unbound` 的端到端 HMAC 解绑证明（有内存密钥走纯 Dart，冷启调原生）。
  Future<String> _computeCloudUnbindProofSafe({
    required String spaceId,
    required String unboundByMemberId,
    required int unboundAtMs,
  }) async {
    if (_spaceKeyMaterial.isNotEmpty) {
      return SyncCryptoHelper.computeCloudUnbindProof(
        spaceKeyMaterial: _spaceKeyMaterial,
        spaceId: spaceId,
        unboundByMemberId: unboundByMemberId,
        unboundAtMs: unboundAtMs,
      );
    }
    if (!_hasActiveSpaceKey) return '';
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'computeCloudUnbindProof',
        <String, Object?>{
          'spaceId': spaceId.trim(),
          'unboundByMemberId': unboundByMemberId.trim(),
          'unboundAtMs': unboundAtMs,
        },
      );
      return (raw?['unbindProof'] as String?)?.trim() ?? '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  /// 通知原生局域网通道记录已解绑空间哈希墓碑（必须同步传 `spaceId` 以便原生在清主密钥前派生 `unbindKey` 签发 `X-WithYou-Unbind-Proof`）。
  Future<void> _tryNativeMarkSpaceUnboundTombstone(String spaceId) async {
    final cleanId = spaceId.trim();
    if (cleanId.isEmpty) return;
    final hash = SyncCryptoHelper.lanSpaceIdHash(cleanId);
    _localUnboundSpaceHashes.add(hash);
    try {
      await _syncChannel.invokeMethod<Object?>(
        'markSpaceUnboundTombstone',
        <String, Object?>{'spaceId': cleanId, 'spaceIdHash': hash},
      );
    } on MissingPluginException {
      // 无原生宿主测试环境下平滑跳过。
    } on PlatformException {
      // 墓碑登记失败不阻断体面解绑收口。
    }
  }

  Future<SyncEnvelopeV1> _sealEnvelope(List<SyncOp> ops) async {
    final now = _nowMsProvider();
    final envId = 'env_${_myDeviceId}_${now}_${++_localSeq}';
    try {
      final opsJson = await SyncCryptoHelper.encodeOpsListAsync(ops);
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'encryptEnvelope',
        <String, Object?>{
          'envelopeId': envId,
          'spaceId': _space.spaceId,
          'senderMemberId': _myMemberId,
          'senderDeviceId': _myDeviceId,
          'keyVersion': _space.spaceKeyVersion,
          'sentAtMs': now,
          'opsJson': opsJson,
        },
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        _nativeCryptoChannelAvailable = true;
        final ciphertext = raw['ciphertextB64'];
        if (ciphertext is! String || ciphertext.trim().isEmpty) {
          throw const SyncEnvelopeAuthException(
            '原生 encryptEnvelope 返回格式非法（缺少 ciphertextB64）',
          );
        }
        return SyncEnvelopeV1.fromJson(
          raw.map((k, v) => MapEntry<String, dynamic>(k.toString(), v)),
        );
      }
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生 encryptEnvelope 返回空信封');
      }
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生加密插件缺失且已禁止静默降级');
      }
    } on PlatformException catch (e) {
      _setAttention('原生 E2EE 加密失败(${e.code})：${e.message ?? ''}');
      throw SyncEnvelopeAuthException(
        '原生 encryptEnvelope 失败(${e.code}): ${e.message ?? ''}',
      );
    }

    return SyncCryptoHelper.sealOps(
      envelopeId: envId,
      spaceId: _space.spaceId,
      senderMemberId: _myMemberId,
      senderDeviceId: _myDeviceId,
      keyVersion: _space.spaceKeyVersion,
      spaceKeyMaterial: _spaceKeyMaterial,
      ops: ops,
      sentAtMs: now,
    );
  }

  Future<List<SyncOp>> _openEnvelope(SyncEnvelopeV1 envelope) async {
    try {
      final raw = await _syncChannel.invokeMethod<Object?>(
        'decryptEnvelope',
        <String, Object?>{
          'envelope': envelope.toJson(),
          'spaceId': _space.spaceId,
        },
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        _nativeCryptoChannelAvailable = true;
        if (raw is! String || raw.isEmpty) {
          throw const SyncEnvelopeAuthException('原生 decryptEnvelope 返回空载荷');
        }
        return await SyncCryptoHelper.decodeOpsListAsync(raw);
      }
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生 decryptEnvelope 返回 null');
      }
    } on MissingPluginException {
      if (!_canFallbackToPureMemoryCrypto) {
        throw const SyncEnvelopeAuthException('原生解密插件缺失且已禁止静默降级');
      }
    } on PlatformException catch (e) {
      // 严禁在真机 AEADBadTagException / 通道报错时静默降级为纯 Dart 解密！
      throw SyncEnvelopeAuthException(
        '原生 decryptEnvelope 验签或解密失败(${e.code}): ${e.message ?? ''}',
      );
    } on FormatException catch (e) {
      throw SyncEnvelopeAuthException('原生解密载荷 JSON 损坏: $e');
    }

    return SyncCryptoHelper.openOps(
      envelope: envelope,
      spaceKeyMaterial: _spaceKeyMaterial,
    );
  }

  // ==================== 火漆配对 / 1v1 排他绑定锁 / 安全纹章验真 / 多设备 / 体面解绑 ====================

  void _gcConsumedMaps(int nowMs) {
    final cutoff = nowMs - CoupleSpaceStore._consumedRetentionMs;
    _consumedInviteHashes.removeWhere((_, ts) => ts < cutoff);
    final expiredNonces = <String>[];
    _consumedDeviceAuthNonces.forEach((nonce, ts) {
      if (ts < cutoff) expiredNonces.add(nonce);
    });
    for (final n in expiredNonces) {
      _consumedDeviceAuthNonces.remove(n);
      _consumedDeviceAuthNonceOwners.remove(n);
    }
    _issuedDeviceAuthNonces.removeWhere((_, exp) => exp < nowMs);
  }

  /// 将当前 `_space.members` 全部已知非吊销设备种子化进合并引擎，防止引擎按 5 台上限计算时漏算主设备。
  void _seedKnownMemberDevicesToEngine() {
    for (final member in _space.members) {
      for (final dev in member.devices) {
        _mergeEngine.seedMemberDevice(dev);
      }
    }
  }

  /// 串行互斥执行配对/入房状态跃迁，严防并发双开或双扫击穿 1v1 单偶制排他锁。
  Future<T> _runExclusivePairingOp<T>(Future<T> Function() action) async {
    if (_pairingOpInFlight) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.pairingPendingLocked,
        message: '已有正在进行中的配对或设备加入操作，请稍候完成后重试',
        currentSpaceId: _space.spaceId,
        currentPartnerName: _space.partner?.displayName ?? '',
      );
    }
    _pairingOpInFlight = true;
    try {
      return await action();
    } finally {
      _pairingOpInFlight = false;
    }
  }

  /// 异步等待过期待配对空间清理原生密钥并立即落盘，消除过期清密与紧随新建配对之间的硬件锁竞态。
  Future<bool> expireStalePendingPairingIfNeededAsync({
    bool notify = true,
  }) => _expireStalePendingPairingIfNeededAsync(notify: notify);

  Future<bool> _expireStalePendingPairingIfNeededAsync({
    bool notify = true,
  }) async {
    if (_space.pairingState != CouplePairingState.pairingPending) {
      return false;
    }
    final now = _nowMsProvider();
    final meta = _space.pendingInviteMeta;
    final expired = meta == null || meta.isExpiredAt(now);
    if (!expired) {
      return false;
    }
    final staleSpaceId = _space.spaceId;
    if (staleSpaceId.isNotEmpty && !staleSpaceId.startsWith('solo_')) {
      final cleared = await _tryNativeClearSpaceKey(staleSpaceId);
      if (!cleared) {
        await _tryNativeForceResetOrphanLock(
          reason: 'expire_stale_pending_async',
        );
      }
    } else {
      await _tryNativeForceResetOrphanLock(
        reason: 'expire_stale_pending_async',
      );
    }
    final mutated = _expireStalePendingPairingLocalState(
      notify: notify,
      alreadyClearedNative: true,
    );
    if (mutated && enableDiskPersistence) {
      await flushChanges();
    }
    return mutated;
  }

  bool _isSpaceUnboundLocally(String spaceId) {
    final clean = spaceId.trim();
    if (clean.isEmpty) return false;
    final hash = SyncCryptoHelper.lanSpaceIdHash(clean);
    return _localUnboundSpaceHashes.contains(hash);
  }

  /// 检查当前 `pairingPending` 是否已超过 10 分钟有效期（或失去元信息的旧僵尸待配对），
  /// 若已过期则自动清理临时密钥锁并回落为 `solo`，彻底杜绝僵尸「火漆配对中」。
  bool expireStalePendingPairingIfNeeded({bool notify = true}) =>
      _expireStalePendingPairingIfNeeded(notify: notify);

  bool _expireStalePendingPairingIfNeeded({bool notify = true}) =>
      _expireStalePendingPairingLocalState(
        notify: notify,
        alreadyClearedNative: false,
      );

  bool _expireStalePendingPairingLocalState({
    required bool notify,
    required bool alreadyClearedNative,
  }) {
    if (_space.pairingState != CouplePairingState.pairingPending) {
      return false;
    }
    final now = _nowMsProvider();
    final meta = _space.pendingInviteMeta;
    final expired = meta == null || meta.isExpiredAt(now);
    if (!expired) {
      return false;
    }

    final staleSpaceId = _space.spaceId;
    final expiryGen = ++_pendingPairingGeneration;
    if (staleSpaceId.isNotEmpty) {
      _expiredPendingSpaceIds.add(staleSpaceId);
      if (!alreadyClearedNative) {
        unawaited(
          Future<void>(() async {
            if (_disposed ||
                expiryGen != _pendingPairingGeneration ||
                _space.pairingState != CouplePairingState.solo ||
                !_space.spaceId.startsWith('solo_')) {
              return;
            }
            final cleared = await _tryNativeClearSpaceKey(staleSpaceId);
            if (!cleared &&
                !_disposed &&
                expiryGen == _pendingPairingGeneration &&
                _space.pairingState == CouplePairingState.solo &&
                _space.spaceId.startsWith('solo_')) {
              await _tryNativeForceResetOrphanLock(
                reason: 'expire_stale_pending_deferred',
              );
            }
            if (enableDiskPersistence && !_disposed) {
              await flushChanges();
            }
          }),
        );
      }
    }
    if (meta != null && meta.challengeCode.isNotEmpty) {
      final digest = SyncCryptoHelper.computeInviteDigest(
        spaceId: meta.spaceId,
        challengeCode: meta.challengeCode,
      );
      _consumedInviteHashes[digest] = now;
    }
    _activePendingInvite = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    final meOnly = _ensureMeMember();
    _space = _space.copyWith(
      spaceId: 'solo_$_myMemberId',
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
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
    if (notify) {
      _notify();
    }
    return true;
  }

  void _assertNotPairedForNewBinding(String actionLabel) {
    _expireStalePendingPairingIfNeeded(notify: false);
    if (_space.isPaired) {
      final partnerName = _space.partner?.displayName ?? 'Ta';
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message:
            '当前已与「$partnerName」绑定在《${_space.spaceName}》，解除当前绑定前不可$actionLabel',
        currentSpaceId: _space.spaceId,
        currentPartnerName: partnerName,
      );
    }
  }

  /// 显式取消进行中的火漆待配对：立刻作废本次待配对码、释放临时锁并回落为 `solo`。
  Future<bool> cancelPendingPairing() async {
    await _expireStalePendingPairingIfNeededAsync(notify: false);
    if (_space.isPaired) {
      final partnerName = _space.partner?.displayName ?? 'Ta';
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message: '当前已完成双人绑定，请使用「体面解除绑定」而非取消待配对',
        currentSpaceId: _space.spaceId,
        currentPartnerName: partnerName,
      );
    }
    if (_space.pairingState != CouplePairingState.pairingPending) {
      return false;
    }
    final now = _nowMsProvider();
    final oldSpaceId = _space.spaceId;
    final meta = _space.pendingInviteMeta;
    if (meta != null && meta.challengeCode.isNotEmpty) {
      final digest = SyncCryptoHelper.computeInviteDigest(
        spaceId: meta.spaceId,
        challengeCode: meta.challengeCode,
      );
      _consumedInviteHashes[digest] = now;
    }
    final cleared = await _tryNativeClearSpaceKey(oldSpaceId);
    if (!cleared) {
      await _tryNativeForceResetOrphanLock(reason: 'cancel_pending_pairing');
    }
    _pendingPairingGeneration += 1;
    _loadFailed = false;
    _activePendingInvite = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    _orphanNativeLockDetected = false;
    _orphanNativeLockSpaceIdHash = '';
    final meOnly = _ensureMeMember();
    _space = _space.copyWith(
      spaceId: 'solo_$_myMemberId',
      members: <CoupleMember>[meOnly.copyWith(safetyVerified: false)],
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

  void _resetEngineAndEphemeralForNewSpaceIfNeeded(String nextSpaceId) {
    final switchingFromOldSpace =
        _space.pairingState == CouplePairingState.unboundLocalCopy ||
        (_space.spaceId.isNotEmpty &&
            !_space.spaceId.startsWith('solo_') &&
            _space.spaceId != nextSpaceId);
    if (!switchingFromOldSpace) return;
    _mergeEngine.reset();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _pendingOutboundOps.clear();
    _sharedOpArchive.clear();
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _lastCloudDiagnostics = null;
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _latestCheckpoint = null;
    _coViewState = null;
    _resetCoViewDanmakuTracking();
    _discoveredPeers = const <SyncPeerPresence>[];
    _unverifiedRemoteUnbindSignal = null;
    _rawActivities.clear();
    _activitiesRevision++;
  }

  /// 发起火漆扫码配对邀请（纯本地生成二维码载荷，0 字节外联）。
  ///
  /// V11.2 单偶制排他锁：`paired` 态严禁新建邀请；若原 `pairingPending` 未过期而显式刷新，
  /// 先作废旧邀请并清理旧原生密钥再签发新邀请。
  Future<WaxPairingInvite> createWaxPairingInvite({
    String spaceName = '我们的记忆空间',
    int ttlMs = WaxPairingInvite.defaultTtlMs,
    String? customSpaceId,
  }) async {
    return _runExclusivePairingOp(() async {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      _assertNotPairedForNewBinding('发起新的火漆配对邀请');
      final now = _nowMsProvider();
      _gcConsumedMaps(now);
      final clampedTtlMs = ttlMs <= 0
          ? WaxPairingInvite.defaultTtlMs
          : ttlMs.clamp(1, CoupleSpaceStore._maxPairingInviteTtlMs);

      final spaceId = (customSpaceId != null && customSpaceId.trim().isNotEmpty)
          ? customSpaceId.trim()
          : 'spc_${SyncCryptoHelper.randomTokenB64(12)}';
      SyncSecurityGuard.assertSafeText(spaceId, fieldPath: 'customSpaceId');
      SyncSecurityGuard.assertSafeText(spaceName, fieldPath: 'spaceName');
      if (_isSpaceUnboundLocally(spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.spaceUnboundTombstone,
          message: '该空间已解除绑定并记入墓碑，请使用全新空间标识发起配对',
          currentSpaceId: spaceId,
        );
      }

      // 先异步查询局域网信息与本机公钥，再执行清旧密与写新密，消除挂起期密钥与内存状态撕裂。
      final pubKey = await _tryNativeIdentityPublicKey();
      final lanDiag = await queryLocalLanDiagnostics();
      final candidateHosts = lanDiag.allLanIps
          .where((ip) => LanAddressGuard.isAllowedLanAddress(ip))
          .toList(growable: false);

      // await 后二次校验排他锁，防止外部同步回调在等待期跃迁至 paired 态。
      _assertNotPairedForNewBinding('发起新的火漆配对邀请');

      // 若之前处于未过期的待配对态，先作废旧邀请并释放旧原生临时锁。
      if (_space.pairingState == CouplePairingState.pairingPending) {
        final oldMeta = _space.pendingInviteMeta;
        if (oldMeta != null && oldMeta.challengeCode.isNotEmpty) {
          final oldDigest = SyncCryptoHelper.computeInviteDigest(
            spaceId: oldMeta.spaceId,
            challengeCode: oldMeta.challengeCode,
          );
          _consumedInviteHashes[oldDigest] = now;
        }
        final cleared = await _tryNativeClearSpaceKey(_space.spaceId);
        if (!cleared) {
          await _tryNativeForceResetOrphanLock(
            reason: 'replace_pending_invite',
          );
        }
      }

      _pendingPairingGeneration += 1;
      _myPublicKeyB64 = pubKey;
      final sharedKey = SyncCryptoHelper.randomTokenB64(32);
      final challenge = SyncCryptoHelper.randomTokenB64(12);

      await _tryNativeStoreSpaceKey(spaceId, sharedKey);
      _loadFailed = false;
      _resetEngineAndEphemeralForNewSpaceIfNeeded(spaceId);
      _spaceKeyMaterial = sharedKey;
      _hasActiveSpaceKey = true;

      final me = _ensureMeMember();
      final updatedMe = me.copyWith(
        identityPublicKeyB64: pubKey,
        devices: me.devices
            .map(
              (d) => d.deviceId == _myDeviceId
                  ? d.copyWith(publicKeyB64: pubKey)
                  : d,
            )
            .toList(growable: false),
      );

      final expiresAtMs = now + clampedTtlMs;
      final challengeHash = SyncCryptoHelper.sha256Hex('$spaceId|$challenge');
      // 恢复句柄绝不含明文 sharedKey（严守 CoupleSpace.toJson() 零明文密钥红线）。
      final resumeHandle =
          'resume_v1:${SyncCryptoHelper.lanSpaceIdHash('$spaceId:$challenge')}';
      final pendingMeta = PendingPairingInviteMeta(
        spaceId: spaceId,
        spaceName: spaceName,
        challengeHash: challengeHash,
        challengeCode: challenge,
        createdAtMs: now,
        expiresAtMs: expiresAtMs,
        lanHost: lanDiag.host,
        lanPort: lanDiag.port,
        candidateHosts: candidateHosts,
        sealedPayloadForResume: resumeHandle,
      );

      _expiredPendingSpaceIds.remove(spaceId);
      _space = _space.copyWith(
        spaceId: spaceId,
        spaceName: spaceName,
        members: <CoupleMember>[updatedMe],
        pairingState: CouplePairingState.pairingPending,
        spaceKeyId:
            'sk_${SyncCryptoHelper.digestHex(sharedKey).substring(0, 12)}',
        spaceKeyVersion: 1,
        spaceKeyFingerprint: SyncCryptoHelper.digestHex(
          'fp:$spaceId:$sharedKey',
        ).substring(0, 16),
        syncStatus: CoupleSyncStatus.soloOffline,
        clearExclusiveBindingLock: true,
        pendingInviteMeta: pendingMeta,
      );
      _seedKnownMemberDevicesToEngine();

      final currentDev = updatedMe.findDevice(_myDeviceId);
      final invite = WaxPairingInvite(
        spaceId: spaceId,
        spaceName: spaceName,
        inviterMemberId: updatedMe.memberId,
        inviterDisplayName: updatedMe.displayName,
        inviterDeviceId: currentDev?.deviceId ?? _myDeviceId,
        inviterDeviceName: currentDev?.deviceName ?? '我的设备',
        inviterFormFactor: currentDev?.formFactor ?? DeviceFormFactor.phone,
        inviterPublicKeyB64: pubKey,
        sharedSpaceKeyMaterial: sharedKey,
        createdAtMs: now,
        expiresAtMs: expiresAtMs,
        challengeCode: challenge,
        lanHost: lanDiag.host,
        lanPort: lanDiag.port,
        candidateHosts: candidateHosts,
      );
      _activePendingInvite = invite;
      _notify();
      // P0-1: 原生写锁后立即原子落盘，消除 350ms 防抖窗口强杀导致的「原生已锁、磁盘仍为 solo」死砖！
      if (enableDiskPersistence) {
        await flushChanges();
      }
      return invite;
    });
  }

  /// 更新当前待配对邀请中的本机局域网监听地址、候选多网卡 IP 与真实端口（供发起方启动/恢复监听或开关热点后即时同步二维码）。
  void updateActivePendingInviteLanEndpoint({
    required String lanHost,
    required int lanPort,
    List<String>? candidateHosts,
  }) {
    final cleanHost = lanHost.trim();
    final safePort = lanPort >= 1024 && lanPort <= 65535 ? lanPort : 0;
    final cleanCandidates = candidateHosts
        ?.map((s) => s.trim())
        .where((s) => s.isNotEmpty && LanAddressGuard.isAllowedLanAddress(s))
        .toSet()
        .toList(growable: false);
    var changed = false;
    final active = _activePendingInvite;
    if (active != null &&
        (active.lanHost != cleanHost ||
            active.lanPort != safePort ||
            (cleanCandidates != null &&
                !listEquals(active.candidateHosts, cleanCandidates)))) {
      _activePendingInvite = active.copyWith(
        lanHost: cleanHost,
        lanPort: safePort,
        candidateHosts: cleanCandidates,
      );
      changed = true;
    }
    final meta = _space.pendingInviteMeta;
    if (meta != null &&
        (meta.lanHost != cleanHost ||
            meta.lanPort != safePort ||
            (cleanCandidates != null &&
                !listEquals(meta.candidateHosts, cleanCandidates)))) {
      _space = _space.copyWith(
        pendingInviteMeta: meta.copyWith(
          lanHost: cleanHost,
          lanPort: safePort,
          candidateHosts: cleanCandidates,
        ),
      );
      changed = true;
    }
    if (changed) {
      _notify();
    }
  }

  /// V11.2 加入方扫码接受邀请后，生成携带本机真实成员 ID、公钥、challengeCode 与防伪造 MAC 的双向握手回执码。
  PartnerPairingReceipt? buildPartnerPairingReceipt({
    String challengeCode = '',
    String lanHost = '',
    int lanPort = 0,
    List<String> candidateHosts = const <String>[],
  }) {
    if (!_space.isPaired) return null;
    final me = _space.me;
    if (me == null) return null;
    final dev = me.findDevice(_myDeviceId);
    final effectiveChallenge = challengeCode.trim().isNotEmpty
        ? challengeCode.trim()
        : _lastAcceptedChallengeCode;
    final mac = (_spaceKeyMaterial.isNotEmpty && effectiveChallenge.isNotEmpty)
        ? SyncCryptoHelper.computePairingReceiptMac(
            spaceKeyMaterial: _spaceKeyMaterial,
            spaceId: _space.spaceId,
            challengeCode: effectiveChallenge,
            partnerMemberId: me.memberId,
            partnerPublicKeyB64: me.identityPublicKeyB64,
          )
        : '';
    return PartnerPairingReceipt(
      spaceId: _space.spaceId,
      partnerMemberId: me.memberId,
      partnerDisplayName: me.displayName,
      partnerDeviceId: dev?.deviceId ?? _myDeviceId,
      partnerDeviceName: dev?.deviceName ?? '我的设备',
      partnerFormFactor: dev?.formFactor ?? DeviceFormFactor.phone,
      partnerPublicKeyB64: me.identityPublicKeyB64,
      createdAtMs: _nowMsProvider(),
      challengeCode: effectiveChallenge,
      ackMac: mac,
      lanHost: lanHost,
      lanPort: lanPort,
      candidateHosts: candidateHosts,
    );
  }
}
