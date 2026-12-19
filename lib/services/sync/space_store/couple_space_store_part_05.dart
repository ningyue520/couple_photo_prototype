part of '../couple_space_store.dart';

extension CoupleSpaceStorePart05 on CoupleSpaceStore {

  /// V11.2 异步版双向握手回执生成：支持冷启动内存零明文密钥时通过原生 Keystore HMAC 通道产出真 `ackMac`。
  Future<PartnerPairingReceipt?> buildPartnerPairingReceiptAsync({
    String challengeCode = '',
    String lanHost = '',
    int lanPort = 0,
    List<String> candidateHosts = const <String>[],
  }) async {
    if (!_space.isPaired) return null;
    final me = _space.me;
    if (me == null) return null;
    final dev = me.findDevice(_myDeviceId);
    final effectiveChallenge = challengeCode.trim().isNotEmpty
        ? challengeCode.trim()
        : _lastAcceptedChallengeCode;
    final mac = effectiveChallenge.isEmpty
        ? ''
        : await _computePairingReceiptMacSafe(
            spaceId: _space.spaceId,
            challengeCode: effectiveChallenge,
            partnerMemberId: me.memberId,
            partnerPublicKeyB64: me.identityPublicKeyB64,
          );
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

  /// V11.2 异步版回执验签与配对收口：支持真机冷启动零明文态调原生 Keystore `verifyPairingReceiptMac`
  /// 与 `sealExclusiveBindingPartner`，严防冷启恢复后跳过 MAC 验签或漏写硬件排他锁。
  Future<List<SafetySealEmblem>> completePairingWithReceiptAsync(
    PartnerPairingReceipt receipt,
  ) async {
    return _runExclusivePairingOp(() async {
      await _expireStalePendingPairingIfNeededAsync(notify: true);
      final now = _nowMsProvider();
      _gcConsumedMaps(now);
      _validatePendingReceiptPreconditions(receipt, now);

      final pendingMeta = _space.pendingInviteMeta;
      final challengeForMac = receipt.challengeCode.trim().isNotEmpty
          ? receipt.challengeCode.trim()
          : (pendingMeta?.challengeCode ?? '');
      if (challengeForMac.isNotEmpty) {
        if (receipt.ackMac.trim().isEmpty) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.challengeMismatch,
            message: '配对回执缺少完整性 MAC 签名，已拒绝疑似伪造回执',
            currentSpaceId: _space.spaceId,
          );
        }
        final macOk = await _verifyPairingReceiptMacSafe(
          spaceId: receipt.spaceId,
          challengeCode: challengeForMac,
          partnerMemberId: receipt.partnerMemberId,
          partnerPublicKeyB64: receipt.partnerPublicKeyB64,
          actualMac: receipt.ackMac,
        );
        if (!macOk) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.challengeMismatch,
            message: '配对回执完整性验签失败，已拦截疑似抢注或篡改回执',
            currentSpaceId: _space.spaceId,
          );
        }
      }

      // 先落盘原生硬件排他锁再提交内存状态，确保失败零撕裂。
      String nativeFp = '';
      if (_spaceKeyMaterial.isNotEmpty) {
        await _tryNativeStoreSpaceKey(
          _space.spaceId,
          _spaceKeyMaterial,
          partnerMemberId: receipt.partnerMemberId,
        );
      } else if (_hasActiveSpaceKey) {
        final sealed = await _tryNativeSealExclusiveBindingPartner(
          _space.spaceId,
          receipt.partnerMemberId,
        );
        if (!sealed.ok) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.alreadyPaired,
            message: '原生硬件排他锁更新失败，已阻断本次配对写入',
            currentSpaceId: _space.spaceId,
          );
        }
        nativeFp = sealed.spaceKeyFingerprint;
      }

      _pendingPairingGeneration += 1;
      _loadFailed = false;
      _hasLocalPartnerAlias = false;
      final emblems = _commitPairingWithPartnerInternal(
        partnerMemberId: receipt.partnerMemberId,
        partnerDisplayName: receipt.partnerDisplayName,
        partnerDeviceId: receipt.partnerDeviceId,
        partnerPublicKeyB64: receipt.partnerPublicKeyB64,
        partnerDeviceName: receipt.partnerDeviceName,
        partnerFormFactor: receipt.partnerFormFactor,
        nativeHardwareAlreadySealed: true,
        nativeFingerprintOverride: nativeFp,
      );
      if (enableDiskPersistence) {
        await flushChanges();
      }
      return emblems;
    });
  }

  void _validatePendingReceiptPreconditions(
    PartnerPairingReceipt receipt,
    int now,
  ) {
    if (_space.isPaired) {
      final partnerName = _space.partner?.displayName ?? 'Ta';
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message:
            '当前已与「$partnerName」绑定在《${_space.spaceName}》，解除当前绑定前不可接受新的配对回执',
        currentSpaceId: _space.spaceId,
        currentPartnerName: partnerName,
      );
    }
    if (_space.pairingState != CouplePairingState.pairingPending) {
      if (_expiredPendingSpaceIds.contains(receipt.spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '本次火漆配对邀请已过期，请重新生成邀请二维码',
          currentSpaceId: receipt.spaceId,
        );
      }
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.notPendingPairing,
        message: '当前没有进行中的火漆配对邀请，请先生成配对码',
        currentSpaceId: _space.spaceId,
      );
    }
    if (receipt.spaceId != _space.spaceId) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.challengeMismatch,
        message: '回执码对应的空间与当前邀请不匹配，请核对后重试',
        currentSpaceId: _space.spaceId,
      );
    }
    final pendingMeta = _space.pendingInviteMeta;
    if (pendingMeta != null) {
      if (pendingMeta.isExpiredAt(now)) {
        _expireStalePendingPairingIfNeeded(notify: true);
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '火漆配对邀请已超过有效期，请重新生成邀请二维码',
          currentSpaceId: receipt.spaceId,
        );
      }
      if (pendingMeta.challengeCode.isNotEmpty) {
        final expectedChallenge = pendingMeta.challengeCode;
        final actualChallenge = receipt.challengeCode.trim();
        if (actualChallenge.isEmpty || actualChallenge != expectedChallenge) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.challengeMismatch,
            message: '配对回执校验码不匹配，疑似伪造或已失效的旧回执',
            currentSpaceId: _space.spaceId,
          );
        }
        final inviteDigest = SyncCryptoHelper.computeInviteDigest(
          spaceId: _space.spaceId,
          challengeCode: expectedChallenge,
        );
        if (_consumedInviteHashes.containsKey(inviteDigest)) {
          throw PairingExclusiveLockException(
            code: PairingExclusiveLockCode.inviteAlreadyConsumed,
            message: '该火漆配对邀请已被消费作废，不可重复核验',
            currentSpaceId: _space.spaceId,
          );
        }
      }
    }
  }

  /// V11.2 发起方通过伴侣真实回执码（LAN 自动回传或扫码/粘贴回执）完成配对，
  /// 强验 `pairingPending`、`spaceId`、10 分钟 TTL、`challengeCode` 与非空 `ackMac`（Fail-Closed）。
  List<SafetySealEmblem> completePairingWithReceipt(
    PartnerPairingReceipt receipt,
  ) {
    final now = _nowMsProvider();
    _gcConsumedMaps(now);
    _expireStalePendingPairingIfNeeded(notify: true);
    _validatePendingReceiptPreconditions(receipt, now);

    final pendingMeta = _space.pendingInviteMeta;
    final challengeForMac = receipt.challengeCode.trim().isNotEmpty
        ? receipt.challengeCode.trim()
        : (pendingMeta?.challengeCode ?? '');
    if (challengeForMac.isNotEmpty) {
      final cleanMac = receipt.ackMac.trim();
      if (cleanMac.isEmpty) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.challengeMismatch,
          message: '配对回执缺少完整性 MAC 签名，已拒绝疑似抢注或伪造回执',
          currentSpaceId: _space.spaceId,
        );
      }
      if (_spaceKeyMaterial.isEmpty) {
        // 冷启动零明文态下同步接口无法调用异步原生 Keystore HMAC 校验，必须 Fail-Closed 拒绝放行。
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.challengeMismatch,
          message: '当前处于冷启密钥保护态，请通过异步安全回执通道完成 MAC 验签',
          currentSpaceId: _space.spaceId,
        );
      }
      final validMac = SyncCryptoHelper.verifyPairingReceiptMac(
        spaceKeyMaterial: _spaceKeyMaterial,
        spaceId: receipt.spaceId,
        challengeCode: challengeForMac,
        partnerMemberId: receipt.partnerMemberId,
        partnerPublicKeyB64: receipt.partnerPublicKeyB64,
        actualMac: cleanMac,
      );
      if (!validMac) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.challengeMismatch,
          message: '配对回执完整性验签失败，已拦截疑似抢注或篡改回执',
          currentSpaceId: _space.spaceId,
        );
      }
    }

    return completePairingWithPartner(
      partnerMemberId: receipt.partnerMemberId,
      partnerDisplayName: receipt.partnerDisplayName,
      partnerDeviceId: receipt.partnerDeviceId,
      partnerPublicKeyB64: receipt.partnerPublicKeyB64,
      partnerDeviceName: receipt.partnerDeviceName,
      partnerFormFactor: receipt.partnerFormFactor,
    );
  }

  /// V11.2 生成同一成员名下第二台设备（如本人手机→横屏平板）的真实扫码授权载荷：
  /// 默认 5 分钟 TTL、携带一次性 `authNonce` 与主成员身份公钥，并支持冷启动无明文密钥时短时安全从 Keystore 导出。
  Future<SameAccountDeviceAuthPayload?> createSameAccountDeviceAuthPayload({
    int ttlMs = SameAccountDeviceAuthPayload.defaultTtlMs,
  }) async {
    if (!_space.isPaired || !hasActiveSpaceKey) return null;
    final me = _space.me;
    if (me == null) return null;
    if (me.devices.length >= CoupleMember.maxDevicesPerMember) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.deviceLimitReached,
        message:
            '当前账号已达单成员最多 ${CoupleMember.maxDevicesPerMember} 台设备上限，请先移除闲置设备',
        currentSpaceId: _space.spaceId,
        currentPartnerName: _space.partner?.displayName ?? 'Ta',
      );
    }

    var keyForExport = _spaceKeyMaterial;
    if (keyForExport.isEmpty && _hasActiveSpaceKey) {
      keyForExport = await _tryNativeExportSpaceKeyForDeviceAuth(
        _space.spaceId,
      );
    }
    if (keyForExport.isEmpty) return null;

    final partner = _space.partner;
    if (partner == null || partner.memberId.trim().isEmpty) return null;
    final now = _nowMsProvider();
    final clampedTtlMs = ttlMs <= 0
        ? SameAccountDeviceAuthPayload.defaultTtlMs
        : ttlMs.clamp(1, CoupleSpaceStore._maxDeviceAuthTtlMs);
    final lanInfo = await queryLocalLanAddress();
    final authNonce = SyncCryptoHelper.randomTokenB64(16);
    final expiresAtMs = now + clampedTtlMs;
    _issuedDeviceAuthNonces[authNonce] = expiresAtMs;
    _schedulePersist();
    final carrySafetyAttestation =
        _space.safetyVerified &&
        _space.safetyVerificationScope != SafetyVerificationScope.unverified;
    return SameAccountDeviceAuthPayload(
      spaceId: _space.spaceId,
      spaceName: _space.spaceName,
      memberId: me.memberId,
      displayName: me.displayName,
      sharedSpaceKeyMaterial: keyForExport,
      createdAtMs: now,
      expiresAtMs: expiresAtMs,
      authNonce: authNonce,
      maxUses: 1,
      memberPrimaryPublicKeyB64: me.identityPublicKeyB64,
      partnerMemberId: partner.memberId,
      partnerDisplayName: partner.displayName,
      partnerPublicKeyB64: partner.identityPublicKeyB64,
      lanHost: lanInfo.host,
      lanPort: lanInfo.port,
      safetyVerified: carrySafetyAttestation,
      safetyVerificationScope: carrySafetyAttestation
          ? _space.safetyVerificationScope
          : SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: carrySafetyAttestation
          ? _space.safetyVerificationKeyVersion
          : 0,
      safetyVerificationCommitmentHex: carrySafetyAttestation
          ? _space.safetyVerificationCommitmentHex
          : null,
    );
  }

  /// V11.2 第二台设备扫描同账号授权码后，无缝加入同一成员名下（不占伴侣名额）：
  /// - 已配对/待配对态严格拒绝覆写；
  /// - 校验 TTL、解绑墓碑、一次性 `authNonce`；
  /// - 使用空间级主成员公钥保持 4 枚安全纹章与主设备 100% 一致；
  /// - 自动发出 `deviceAnnounce` 操作，使伴侣端与主设备透明感知新增设备。
  Future<void> joinAsMyAdditionalDevice(
    SameAccountDeviceAuthPayload payload, {
    required String deviceName,
    required DeviceFormFactor formFactor,
  }) async {
    return _runExclusivePairingOp(() async {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      _assertNotPairedForNewBinding('加入其他空间的多设备授权');
      if (_space.pairingState == CouplePairingState.pairingPending) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.pairingPendingLocked,
          message: '你有一份待完成的火漆配对邀请，请先取消当前待配对后再接入本人第二台设备',
          currentSpaceId: _space.spaceId,
        );
      }

      final now = _nowMsProvider();
      _gcConsumedMaps(now);
      if (payload.isExpiredAt(now) ||
          payload.createdAtMs <= 0 ||
          payload.createdAtMs > now + CoupleSpaceStore._maxFutureClockSkewMs ||
          payload.expiresAtMs - payload.createdAtMs > CoupleSpaceStore._maxDeviceAuthTtlMs) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '设备授权二维码已过期或时间戳异常，请在主设备重新生成',
          currentSpaceId: payload.spaceId,
        );
      }
      if (_isSpaceUnboundLocally(payload.spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.spaceUnboundTombstone,
          message: '该空间已解除绑定并记入解绑墓碑，授权码已永久失效',
          currentSpaceId: payload.spaceId,
        );
      }
      final cleanNonce = payload.authNonce.trim();
      if (cleanNonce.isEmpty) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.deviceAuthAlreadyUsed,
          message: '设备授权码缺少一次性防重放凭证，已拒绝接入',
          currentSpaceId: payload.spaceId,
        );
      }
      if (_consumedDeviceAuthNonces.containsKey(cleanNonce)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.deviceAuthAlreadyUsed,
          message: '该设备授权码已使用并作废，请在主设备重新生成',
          currentSpaceId: payload.spaceId,
        );
      }

      if (payload.spaceId.trim().isEmpty ||
          payload.memberId.trim().isEmpty ||
          payload.sharedSpaceKeyMaterial.trim().isEmpty ||
          payload.partnerMemberId.trim().isEmpty) {
        throw ArgumentError('多设备授权载荷缺少空间标识、成员标识、伴侣标识或密钥材料');
      }
      if (payload.partnerMemberId.trim() == payload.memberId.trim()) {
        throw StateError('伴侣成员 ID 不能与本人相同');
      }

      SyncSecurityGuard.assertSafeText(payload.spaceId, fieldPath: 'spaceId');
      SyncSecurityGuard.assertSafeText(
        payload.spaceName,
        fieldPath: 'spaceName',
      );
      SyncSecurityGuard.assertSafeText(payload.memberId, fieldPath: 'memberId');
      SyncSecurityGuard.assertSafeText(
        payload.displayName,
        fieldPath: 'displayName',
      );
      SyncSecurityGuard.assertSafeText(
        payload.partnerMemberId,
        fieldPath: 'partnerMemberId',
      );
      if (payload.partnerDisplayName.trim().isNotEmpty) {
        SyncSecurityGuard.assertSafeText(
          payload.partnerDisplayName,
          fieldPath: 'partnerDisplayName',
        );
      }
      SyncSecurityGuard.assertSafeText(deviceName, fieldPath: 'deviceName');

      final devicePubKey = await _tryNativeIdentityPublicKey();
      final primaryMemberPubKey =
          payload.memberPrimaryPublicKeyB64.trim().isNotEmpty
          ? payload.memberPrimaryPublicKeyB64.trim()
          : devicePubKey;

      // await 后二次校验排他锁
      _assertNotPairedForNewBinding('加入其他空间的多设备授权');
      if (_space.pairingState == CouplePairingState.pairingPending) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.pairingPendingLocked,
          message: '你有一份待完成的火漆配对邀请，请先取消当前待配对后再接入本人第二台设备',
          currentSpaceId: _space.spaceId,
        );
      }

      await _tryNativeStoreSpaceKey(
        payload.spaceId,
        payload.sharedSpaceKeyMaterial,
        partnerMemberId: payload.partnerMemberId,
      );

      _resetEngineAndEphemeralForNewSpaceIfNeeded(payload.spaceId);
      _myMemberId = payload.memberId;
      _myPublicKeyB64 = primaryMemberPubKey;
      _spaceKeyMaterial = payload.sharedSpaceKeyMaterial;
      _hasActiveSpaceKey = true;

      _consumedDeviceAuthNonces[cleanNonce] = now;
      _consumedDeviceAuthNonceOwners[cleanNonce] = _myDeviceId;

      final resolvedDeviceName = deviceName.trim().isEmpty
          ? '我的${formFactor.label}'
          : deviceName.trim();
      final thisDevice = SyncDevice(
        deviceId: _myDeviceId,
        memberId: _myMemberId,
        deviceName: resolvedDeviceName,
        formFactor: formFactor,
        publicKeyB64: devicePubKey,
        addedAtMs: now,
        lastSeenAtMs: now,
        isCurrentDevice: true,
        isOnline: true,
        appVersion: '11.2.0',
      );
      const targetSpaceKeyVersion = 1;
      var inheritedSafetyVerified = false;
      var inheritedScope = SafetyVerificationScope.unverified;
      var inheritedKeyVersion = 0;
      String? inheritedCommitmentHex;

      if (payload.safetyVerified &&
          payload.safetyVerificationScope !=
              SafetyVerificationScope.unverified) {
        if (payload.safetyVerificationScope ==
            SafetyVerificationScope.identityAndSpaceKeyV2) {
          final expectedCommitment =
              payload.safetyVerificationCommitmentHex?.trim().toLowerCase() ??
              '';
          if (payload.partnerPublicKeyB64.trim().isNotEmpty &&
              payload.safetyVerificationKeyVersion == targetSpaceKeyVersion &&
              expectedCommitment.isNotEmpty) {
            try {
              final localSeal = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
                spaceId: payload.spaceId,
                publicKeyA: primaryMemberPubKey,
                publicKeyB: payload.partnerPublicKeyB64.trim(),
                spaceKeyMaterialB64: payload.sharedSpaceKeyMaterial,
                keyVersion: targetSpaceKeyVersion,
              );
              if (localSeal.commitmentHex == expectedCommitment &&
                  localSeal.keyVersion == targetSpaceKeyVersion) {
                inheritedSafetyVerified = true;
                inheritedScope = SafetyVerificationScope.identityAndSpaceKeyV2;
                inheritedKeyVersion = localSeal.keyVersion;
                inheritedCommitmentHex = localSeal.commitmentHex;
              }
            } catch (_) {
              // V2 承诺派生或校验异常时保守降为未验证
            }
          }
        } else if (payload.safetyVerificationScope ==
            SafetyVerificationScope.identityOnlyV1) {
          inheritedSafetyVerified = true;
          inheritedScope = SafetyVerificationScope.identityOnlyV1;
        }
      }

      final me = CoupleMember(
        memberId: _myMemberId,
        role: CoupleMemberRole.me,
        displayName: payload.displayName,
        identityPublicKeyB64: primaryMemberPubKey,
        joinedAtMs: now,
        safetyVerified: inheritedSafetyVerified,
        devices: <SyncDevice>[thisDevice],
      );
      final partner = CoupleMember(
        memberId: payload.partnerMemberId.trim(),
        role: CoupleMemberRole.partner,
        displayName: payload.partnerDisplayName.isEmpty
            ? 'Ta'
            : payload.partnerDisplayName,
        identityPublicKeyB64: payload.partnerPublicKeyB64,
        joinedAtMs: now,
        safetyVerified: inheritedSafetyVerified,
      );
      final members = <CoupleMember>[me, partner];
      var emblems = const <SafetySealEmblem>[];
      if (payload.partnerPublicKeyB64.isNotEmpty) {
        emblems = SyncCryptoHelper.deriveSafetyEmblems(
          spaceId: payload.spaceId,
          publicKeyA: primaryMemberPubKey,
          publicKeyB: payload.partnerPublicKeyB64,
        );
      }

      final bindingLock = ExclusiveBindingLock(
        lockedSpaceId: payload.spaceId,
        lockedPartnerMemberId: partner.memberId,
        lockedPartnerName: partner.displayName,
        lockedAtMs: now,
      );

      _clearPendingRemoteProjections();
      _space = _space.copyWith(
        spaceId: payload.spaceId,
        spaceName: payload.spaceName,
        members: members,
        pairingState: CouplePairingState.paired,
        spaceKeyId:
            'sk_${SyncCryptoHelper.digestHex(_spaceKeyMaterial).substring(0, 12)}',
        spaceKeyVersion: targetSpaceKeyVersion,
        spaceKeyFingerprint: SyncCryptoHelper.digestHex(
          'fp:${payload.spaceId}:$_spaceKeyMaterial',
        ).substring(0, 16),
        safetyEmblems: emblems,
        safetyVerified: inheritedSafetyVerified,
        safetyVerificationScope: inheritedScope,
        safetyVerificationKeyVersion: inheritedKeyVersion,
        safetyVerificationCommitmentHex: inheritedCommitmentHex,
        clearSafetyVerificationCommitmentHex: inheritedCommitmentHex == null,
        syncStatus: CoupleSyncStatus.pairedIdle,
        clearUnboundAtMs: true,
        clearPartnerUnboundNotice: true,
        exclusiveBindingLock: bindingLock,
        clearPendingInviteMeta: true,
      );
      _seedKnownMemberDevicesToEngine();
      _attentionReason = null;

      // 透明同步公示给伴侣与主设备：广播 deviceAnnounce 操作并写入动态审计流。
      final announceOp = _buildLocalOp(
        type: SyncOpType.deviceAnnounce,
        entityId: thisDevice.deviceId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'memberId': _myMemberId,
          'memberDisplayName': me.displayName,
          'deviceId': thisDevice.deviceId,
          'deviceName': thisDevice.deviceName,
          'formFactor': thisDevice.formFactor.storageValue,
          'publicKeyB64': thisDevice.publicKeyB64,
          'addedAtMs': now,
          'appVersion': thisDevice.appVersion,
          'authNonce': cleanNonce,
        },
      );
      _recordActivity(
        kind: CoupleActivityKind.deviceJoined,
        actorMemberId: _myMemberId,
        summaryText: '接入了本人设备「${thisDevice.deviceName}（${formFactor.label}）」',
        atMs: now,
        opId: announceOp.opId,
      );
      await _commitLocalOp(announceOp);
    });
  }

  /// 伴侣侧扫码接受火漆邀请，完成双人配对并派生 4 枚确定性安全纹章。
  ///
  /// V11.2 排他铁锁：`paired` / 未过期 `pairingPending` / 解绑墓碑 / 已消费作废邀请一律拒绝。
  Future<List<SafetySealEmblem>> acceptWaxPairingInvite(
    WaxPairingInvite invite, {
    String? myDisplayName,
  }) async {
    return _runExclusivePairingOp(() async {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      _assertNotPairedForNewBinding('接受新的火漆配对邀请');
      if (_space.pairingState == CouplePairingState.pairingPending) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.pairingPendingLocked,
          message: '你有一份待完成的火漆配对邀请，若要改为接受他人邀请，请先取消当前待配对',
          currentSpaceId: _space.spaceId,
        );
      }

      final now = _nowMsProvider();
      _gcConsumedMaps(now);
      if (invite.isExpiredAt(now) ||
          invite.createdAtMs <= 0 ||
          invite.createdAtMs > now + CoupleSpaceStore._maxFutureClockSkewMs ||
          invite.expiresAtMs - invite.createdAtMs > CoupleSpaceStore._maxPairingInviteTtlMs) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '火漆配对邀请已超过有效期或时间戳异常，请伴侣重新生成',
          currentSpaceId: invite.spaceId,
        );
      }
      if (_isSpaceUnboundLocally(invite.spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.spaceUnboundTombstone,
          message: '该空间已解除绑定并记入墓碑，旧火漆邀请码不可复活重连',
          currentSpaceId: invite.spaceId,
        );
      }
      if (invite.inviterMemberId == _myMemberId) {
        throw StateError('不能与自己建立伴侣配对；如需添加第二台设备，请使用「添加我的设备」');
      }
      if (invite.spaceId.trim().isEmpty ||
          invite.sharedSpaceKeyMaterial.trim().isEmpty ||
          invite.inviterPublicKeyB64.trim().isEmpty ||
          invite.challengeCode.trim().isEmpty) {
        throw ArgumentError('火漆配对载荷缺少空间标识、挑战码、邀请方公钥或密钥材料');
      }
      final inviteDigest = SyncCryptoHelper.computeInviteDigest(
        spaceId: invite.spaceId,
        challengeCode: invite.challengeCode,
      );
      if (_consumedInviteHashes.containsKey(inviteDigest)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteAlreadyConsumed,
          message: '该火漆配对邀请码已被消费作废，不可重复扫码使用',
          currentSpaceId: invite.spaceId,
        );
      }

      SyncSecurityGuard.assertSafeText(
        invite.spaceId,
        fieldPath: 'invite.spaceId',
      );
      SyncSecurityGuard.assertSafeText(
        invite.spaceName,
        fieldPath: 'invite.spaceName',
      );
      SyncSecurityGuard.assertSafeText(
        invite.inviterMemberId,
        fieldPath: 'invite.inviterMemberId',
      );
      SyncSecurityGuard.assertSafeText(
        invite.inviterDeviceId,
        fieldPath: 'invite.inviterDeviceId',
      );
      SyncSecurityGuard.assertSafeText(
        invite.inviterDisplayName,
        fieldPath: 'invite.inviterDisplayName',
      );
      SyncSecurityGuard.assertSafeText(
        invite.inviterDeviceName,
        fieldPath: 'invite.inviterDeviceName',
      );
      if (myDisplayName != null) {
        SyncSecurityGuard.assertSafeText(
          myDisplayName,
          fieldPath: 'myDisplayName',
        );
      }

      final pubKey = await _tryNativeIdentityPublicKey();
      // await 后二次校验排他锁
      _assertNotPairedForNewBinding('接受新的火漆配对邀请');
      if (_space.pairingState == CouplePairingState.pairingPending) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.pairingPendingLocked,
          message: '你有一份待完成的火漆配对邀请，若要改为接受他人邀请，请先取消当前待配对',
          currentSpaceId: _space.spaceId,
        );
      }

      await _tryNativeStoreSpaceKey(
        invite.spaceId,
        invite.sharedSpaceKeyMaterial,
        partnerMemberId: invite.inviterMemberId,
      );
      _resetEngineAndEphemeralForNewSpaceIfNeeded(invite.spaceId);
      _myPublicKeyB64 = pubKey;
      _spaceKeyMaterial = invite.sharedSpaceKeyMaterial;
      _hasActiveSpaceKey = true;
      _consumedInviteHashes[inviteDigest] = now;
      _lastAcceptedChallengeCode = invite.challengeCode.trim();
      _activePendingInvite = null;

      final baseMe = _ensureMeMember();
      final me = baseMe.copyWith(
        displayName: myDisplayName?.trim().isNotEmpty == true
            ? myDisplayName!.trim()
            : baseMe.displayName,
        identityPublicKeyB64: pubKey,
        devices: baseMe.devices
            .map(
              (d) => d.deviceId == _myDeviceId
                  ? d.copyWith(publicKeyB64: pubKey)
                  : d,
            )
            .toList(growable: false),
      );

      final safePartnerName = CoupleSpaceStore._resolveSafePartnerDisplayName(
        invite.inviterDisplayName,
        myDisplayName: me.displayName,
        partnerDeviceName: invite.inviterDeviceName,
      );
      final partnerDevice = SyncDevice(
        deviceId: invite.inviterDeviceId,
        memberId: invite.inviterMemberId,
        deviceName: invite.inviterDeviceName,
        formFactor: invite.inviterFormFactor,
        publicKeyB64: invite.inviterPublicKeyB64,
        addedAtMs: now,
        lastSeenAtMs: now,
        isCurrentDevice: false,
        isOnline: false,
      );
      final partner = CoupleMember(
        memberId: invite.inviterMemberId,
        role: CoupleMemberRole.partner,
        displayName: safePartnerName,
        identityPublicKeyB64: invite.inviterPublicKeyB64,
        joinedAtMs: now,
        devices: <SyncDevice>[partnerDevice],
      );

      final emblems = SyncCryptoHelper.deriveSafetyEmblems(
        spaceId: invite.spaceId,
        publicKeyA: me.identityPublicKeyB64,
        publicKeyB: partner.identityPublicKeyB64,
      );

      final bindingLock = ExclusiveBindingLock(
        lockedSpaceId: invite.spaceId,
        lockedPartnerMemberId: partner.memberId,
        lockedPartnerName: partner.displayName,
        lockedAtMs: now,
      );

      _clearPendingRemoteProjections();
      _space = _space.copyWith(
        spaceId: invite.spaceId,
        spaceName: invite.spaceName,
        members: <CoupleMember>[me, partner],
        pairingState: CouplePairingState.paired,
        spaceKeyId:
            'sk_${SyncCryptoHelper.digestHex(_spaceKeyMaterial).substring(0, 12)}',
        spaceKeyVersion: 1,
        spaceKeyFingerprint: SyncCryptoHelper.digestHex(
          'fp:${invite.spaceId}:$_spaceKeyMaterial',
        ).substring(0, 16),
        safetyEmblems: emblems,
        safetyVerified: false,
        safetyVerificationScope: SafetyVerificationScope.unverified,
        safetyVerificationKeyVersion: 0,
        clearSafetyVerificationCommitmentHex: true,
        syncStatus: CoupleSyncStatus.pairedIdle,
        clearUnboundAtMs: true,
        clearPartnerUnboundNotice: true,
        exclusiveBindingLock: bindingLock,
        clearPendingInviteMeta: true,
      );
      _seedKnownMemberDevicesToEngine();
      _pendingPairingGeneration += 1;
      _loadFailed = false;
      _hasLocalPartnerAlias = false;
      _attentionReason = null;
      _orphanNativeLockDetected = false;
      _orphanNativeLockSpaceIdHash = '';
      _notify();
      if (enableDiskPersistence) {
        await flushChanges();
      }
      return emblems;
    });
  }

  /// 发起方确认伴侣加入，完成双人配对闭环并强制校验单偶制排他锁与最多 2 位成员上限。
  ///
  /// 仅允许在未过期的 `pairingPending` 态调用；`paired` 态（即使传入相同 `partnerMemberId`）、
  /// `solo` / `unboundLocalCopy` 态或待配对已过期时均严格拒绝。
  List<SafetySealEmblem> completePairingWithPartner({
    required String partnerMemberId,
    required String partnerDisplayName,
    required String partnerDeviceId,
    required String partnerPublicKeyB64,
    String partnerDeviceName = 'Ta 的设备',
    DeviceFormFactor partnerFormFactor = DeviceFormFactor.phone,
    String? sharedSpaceKeyMaterial,
  }) {
    return _commitPairingWithPartnerInternal(
      partnerMemberId: partnerMemberId,
      partnerDisplayName: partnerDisplayName,
      partnerDeviceId: partnerDeviceId,
      partnerPublicKeyB64: partnerPublicKeyB64,
      partnerDeviceName: partnerDeviceName,
      partnerFormFactor: partnerFormFactor,
      sharedSpaceKeyMaterial: sharedSpaceKeyMaterial,
      nativeHardwareAlreadySealed: false,
      nativeFingerprintOverride: '',
    );
  }

  List<SafetySealEmblem> _commitPairingWithPartnerInternal({
    required String partnerMemberId,
    required String partnerDisplayName,
    required String partnerDeviceId,
    required String partnerPublicKeyB64,
    String partnerDeviceName = 'Ta 的设备',
    DeviceFormFactor partnerFormFactor = DeviceFormFactor.phone,
    String? sharedSpaceKeyMaterial,
    required bool nativeHardwareAlreadySealed,
    required String nativeFingerprintOverride,
  }) {
    final now = _nowMsProvider();
    _gcConsumedMaps(now);
    _expireStalePendingPairingIfNeeded(notify: true);

    if (_space.isPaired) {
      final partnerName = _space.partner?.displayName ?? 'Ta';
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message:
            '当前已与「$partnerName」绑定在《${_space.spaceName}》，解除当前绑定前拒绝覆写伴侣或加入第 3 位成员',
        currentSpaceId: _space.spaceId,
        currentPartnerName: partnerName,
      );
    }
    if (_space.pairingState != CouplePairingState.pairingPending) {
      if (_expiredPendingSpaceIds.contains(_space.spaceId)) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.inviteExpired,
          message: '火漆配对邀请已超过有效期，请重新发起配对',
          currentSpaceId: _space.spaceId,
        );
      }
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.notPendingPairing,
        message: '未发起火漆配对邀请，禁止直接写入伴侣绑定状态',
        currentSpaceId: _space.spaceId,
      );
    }
    final pendingMeta = _space.pendingInviteMeta;
    if (pendingMeta != null && pendingMeta.isExpiredAt(now)) {
      _expireStalePendingPairingIfNeeded(notify: true);
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.inviteExpired,
        message: '火漆配对邀请已过期，请重新生成二维码',
        currentSpaceId: _space.spaceId,
      );
    }
    if (_isSpaceUnboundLocally(_space.spaceId)) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.spaceUnboundTombstone,
        message: '该空间已记入解绑墓碑，无法完成配对',
        currentSpaceId: _space.spaceId,
      );
    }
    if (_space.members.length >= CoupleSpace.maxMembers) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.alreadyPaired,
        message: '双人空间最多仅允许 2 位成员，拒绝加入第 3 位成员',
        currentSpaceId: _space.spaceId,
        currentPartnerName: _space.partner?.displayName ?? 'Ta',
      );
    }
    if (partnerMemberId == _myMemberId) {
      throw StateError('伴侣成员 ID 不能与本人相同');
    }
    SyncSecurityGuard.assertSafeText(
      partnerMemberId,
      fieldPath: 'partnerMemberId',
    );
    SyncSecurityGuard.assertSafeText(
      partnerDisplayName,
      fieldPath: 'partnerDisplayName',
    );
    SyncSecurityGuard.assertSafeText(
      partnerDeviceId,
      fieldPath: 'partnerDeviceId',
    );
    SyncSecurityGuard.assertSafeText(
      partnerDeviceName,
      fieldPath: 'partnerDeviceName',
    );

    final prevSpaceSnapshot = _space;
    final prevPendingInvite = _activePendingInvite;

    if (sharedSpaceKeyMaterial != null && sharedSpaceKeyMaterial.isNotEmpty) {
      _spaceKeyMaterial = sharedSpaceKeyMaterial;
      _hasActiveSpaceKey = true;
    }

    if (pendingMeta != null && pendingMeta.challengeCode.isNotEmpty) {
      final inviteDigest = SyncCryptoHelper.computeInviteDigest(
        spaceId: _space.spaceId,
        challengeCode: pendingMeta.challengeCode,
      );
      _consumedInviteHashes[inviteDigest] = now;
    }
    _activePendingInvite = null;

    final spaceIdForSeal = _space.spaceId;
    if (!nativeHardwareAlreadySealed) {
      if (_spaceKeyMaterial.isNotEmpty) {
        unawaited(
          _tryNativeStoreSpaceKey(
            spaceIdForSeal,
            _spaceKeyMaterial,
            partnerMemberId: partnerMemberId,
          ).catchError((Object err) {
            if (_disposed) return;
            if (_space.spaceId == spaceIdForSeal && _space.isPaired) {
              _space = prevSpaceSnapshot;
              _activePendingInvite = prevPendingInvite;
              _setAttention('原生硬件排他锁写入失败，已自动回滚本次配对：$err');
            }
          }),
        );
      } else if (_hasActiveSpaceKey) {
        unawaited(
          _tryNativeSealExclusiveBindingPartner(
            spaceIdForSeal,
            partnerMemberId,
          ).then((sealed) {
            if (_disposed || _space.spaceId != spaceIdForSeal) return;
            if (!sealed.ok) {
              _space = prevSpaceSnapshot;
              _activePendingInvite = prevPendingInvite;
              _setAttention('原生硬件排他锁封存伴侣失败，已自动回滚本次配对');
              return;
            }
            if (sealed.spaceKeyFingerprint.isNotEmpty &&
                _space.spaceKeyFingerprint != sealed.spaceKeyFingerprint) {
              _space = _space.copyWith(
                spaceKeyFingerprint: sealed.spaceKeyFingerprint,
              );
              _notify();
            }
          }).catchError((Object err) {
            if (_disposed || _space.spaceId != spaceIdForSeal) return;
            _space = prevSpaceSnapshot;
            _activePendingInvite = prevPendingInvite;
            _setAttention('原生硬件排他锁封存伴侣异常，已自动回滚本次配对：$err');
          }),
        );
      }
    }

    final me = _ensureMeMember();
    final safePartnerName = CoupleSpaceStore._resolveSafePartnerDisplayName(
      partnerDisplayName,
      myDisplayName: me.displayName,
      partnerDeviceName: partnerDeviceName,
    );
    final partnerDevice = SyncDevice(
      deviceId: partnerDeviceId,
      memberId: partnerMemberId,
      deviceName: partnerDeviceName,
      formFactor: partnerFormFactor,
      publicKeyB64: partnerPublicKeyB64,
      addedAtMs: now,
      lastSeenAtMs: now,
      isCurrentDevice: false,
      isOnline: false,
    );
    final partner = CoupleMember(
      memberId: partnerMemberId,
      role: CoupleMemberRole.partner,
      displayName: safePartnerName,
      identityPublicKeyB64: partnerPublicKeyB64,
      joinedAtMs: now,
      devices: <SyncDevice>[partnerDevice],
    );

    final emblems = SyncCryptoHelper.deriveSafetyEmblems(
      spaceId: _space.spaceId,
      publicKeyA: me.identityPublicKeyB64,
      publicKeyB: partner.identityPublicKeyB64,
    );

    final bindingLock = ExclusiveBindingLock(
      lockedSpaceId: _space.spaceId,
      lockedPartnerMemberId: partner.memberId,
      lockedPartnerName: partner.displayName,
      lockedAtMs: now,
    );

    // 冷启零明文态绝不以空 _spaceKeyMaterial 覆写已持久化的真实 16-hex 指纹。
    final resolvedFingerprint = nativeFingerprintOverride.isNotEmpty
        ? nativeFingerprintOverride
        : (_spaceKeyMaterial.isNotEmpty
              ? SyncCryptoHelper.digestHex(
                  'fp:${_space.spaceId}:$_spaceKeyMaterial',
                ).substring(0, 16)
              : _space.spaceKeyFingerprint);

    _clearPendingRemoteProjections();
    _space = _space.copyWith(
      members: <CoupleMember>[me, partner],
      pairingState: CouplePairingState.paired,
      spaceKeyFingerprint: resolvedFingerprint,
      safetyEmblems: emblems,
      safetyVerified: false,
      safetyVerificationScope: SafetyVerificationScope.unverified,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
      syncStatus: CoupleSyncStatus.pairedIdle,
      clearUnboundAtMs: true,
      clearPartnerUnboundNotice: true,
      exclusiveBindingLock: bindingLock,
      clearPendingInviteMeta: true,
    );
    _seedKnownMemberDevicesToEngine();
    _attentionReason = null;
    _notify();
    return emblems;
  }

  /// R6：解析当前活跃空间的 V2 密钥强绑定安全纹章印记（优先原生 Keystore 零明文派生，测试环境安全回退纯 Dart HKDF）。
  /// 若原生不可用且内存无明文空间主密钥，诚实返回 `null`（由上层退回 V1 身份公钥核验）。
  Future<BoundSafetyEmblemSeal?> resolveActiveSafetySeal() async {
    if (_disposed || !isPaired) return null;
    final spaceId = _space.spaceId.trim();
    final pubA = _space.me?.identityPublicKeyB64.trim() ?? '';
    final pubB = _space.partner?.identityPublicKeyB64.trim() ?? '';
    if (spaceId.isEmpty || pubA.isEmpty || pubB.isEmpty) {
      return null;
    }
    final keyVersion = _space.spaceKeyVersion < 1 ? 1 : _space.spaceKeyVersion;

    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'deriveSafetyEmblems',
        <String, Object?>{
          'spaceId': spaceId,
          'publicKeyA': pubA,
          'publicKeyB': pubB,
          'keyVersion': keyVersion,
        },
      );
      if (raw != null && raw['ok'] != false) {
        final map = <String, dynamic>{
          for (final entry in raw.entries) entry.key.toString(): entry.value,
        };
        final parsed = BoundSafetyEmblemSeal.fromJson(map);
        if (parsed.scope == SafetyVerificationScope.identityAndSpaceKeyV2 &&
            parsed.emblemIds.length == 4 &&
            parsed.commitmentHex.length == 32 &&
            parsed.checkCode.isNotEmpty) {
          return parsed;
        }
      }
    } on MissingPluginException {
      // 无原生插件环境（如纯 Dart 单元测试）平滑回退纯内存派生
    } on PlatformException {
      // 原生 Keystore 未命中或调用异常，尝试内存兜底或退回 V1
    } catch (_) {}

    if (_spaceKeyMaterial.trim().isNotEmpty) {
      try {
        return SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
          spaceId: spaceId,
          publicKeyA: pubA,
          publicKeyB: pubB,
          spaceKeyMaterialB64: _spaceKeyMaterial,
          keyVersion: keyVersion,
        );
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// 面对面核对 4 枚安全纹章验真（防中间人攻击；支持 V1 仅身份公钥与 V2 身份公钥+空间主密钥强绑定分级落盘）。
  bool verifySafetyEmblems(
    List<String> enteredEmblemCodes, {
    SafetyVerificationScope? verifiedScope,
    int? verifiedKeyVersion,
    String? verifiedCommitmentHex,
  }) {
    if (enteredEmblemCodes.length != 4) {
      _setAttention('安全纹章数量不完整，请核对全部 4 枚纹章');
      return false;
    }
    final cleanedCodes = enteredEmblemCodes.map((e) => e.trim()).toList();
    if (cleanedCodes.any((c) => c.isEmpty)) {
      _setAttention('安全纹章数量不完整，请核对全部 4 枚纹章');
      return false;
    }

    if (verifiedScope == SafetyVerificationScope.unverified) {
      _setAttention('无效的安全验真范围，已拒绝信任升级');
      return false;
    }

    if (verifiedScope == SafetyVerificationScope.identityAndSpaceKeyV2) {
      final expectedVersion = _space.spaceKeyVersion < 1
          ? 1
          : _space.spaceKeyVersion;
      final resolvedVersion = verifiedKeyVersion ?? expectedVersion;
      final cleanCommitment =
          verifiedCommitmentHex?.trim().toLowerCase() ?? '';
      final isValidHex32 = RegExp(r'^[0-9a-f]{32}$').hasMatch(cleanCommitment);
      if (resolvedVersion != expectedVersion ||
          !isValidHex32 ||
          !hasActiveSpaceKey) {
        _setAttention('空间密钥安全纹章承诺或密钥版本不匹配，已暂停自动信任');
        return false;
      }

      final mePub = _space.me?.identityPublicKeyB64.trim() ?? '';
      final partnerPub = _space.partner?.identityPublicKeyB64.trim() ?? '';
      if (_spaceKeyMaterial.trim().isNotEmpty &&
          mePub.isNotEmpty &&
          partnerPub.isNotEmpty) {
        final expectedSeal = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
          spaceId: _space.spaceId,
          publicKeyA: mePub,
          publicKeyB: partnerPub,
          spaceKeyMaterialB64: _spaceKeyMaterial,
          keyVersion: resolvedVersion,
        );
        if (expectedSeal.commitmentHex != cleanCommitment) {
          _setAttention('安全纹章承诺校验失配，疑似密钥异常或中间人干扰，已暂停自动信任');
          return false;
        }
        for (var i = 0; i < 4; i++) {
          if (expectedSeal.emblemIds[i] != cleanedCodes[i]) {
            _setAttention('安全纹章比对失配，疑似密钥异常或中间人干扰，已暂停自动信任');
            return false;
          }
        }
      } else {
        final validCatalog = SyncCryptoHelper.emblemCatalog
            .map((e) => e.code)
            .toSet();
        if (cleanedCodes.toSet().length != 4 ||
            !cleanedCodes.every(validCatalog.contains)) {
          _setAttention('安全纹章比对失配，疑似密钥异常或中间人干扰，已暂停自动信任');
          return false;
        }
      }

      final updatedMembers = _space.members
          .map((m) => m.copyWith(safetyVerified: true))
          .toList(growable: false);
      _attentionReason = null;
      _space = _space.copyWith(
        members: updatedMembers,
        safetyVerified: true,
        safetyVerificationScope: SafetyVerificationScope.identityAndSpaceKeyV2,
        safetyVerificationKeyVersion: resolvedVersion,
        safetyVerificationCommitmentHex: cleanCommitment,
        syncStatus: _deriveHealthyStatus(),
      );
      _notify();
      return true;
    }

    if (_space.safetyEmblems.length != 4) {
      _setAttention('安全纹章数量不完整，请核对全部 4 枚纹章');
      return false;
    }
    for (var i = 0; i < 4; i++) {
      if (_space.safetyEmblems[i].code != cleanedCodes[i]) {
        _setAttention('安全纹章比对失配，疑似密钥异常或中间人干扰，已暂停自动信任');
        return false;
      }
    }

    final updatedMembers = _space.members
        .map((m) => m.copyWith(safetyVerified: true))
        .toList(growable: false);
    _attentionReason = null;
    _space = _space.copyWith(
      members: updatedMembers,
      safetyVerified: true,
      safetyVerificationScope: SafetyVerificationScope.identityOnlyV1,
      safetyVerificationKeyVersion: 0,
      clearSafetyVerificationCommitmentHex: true,
      syncStatus: _deriveHealthyStatus(),
    );
    _notify();
    return true;
  }
}
