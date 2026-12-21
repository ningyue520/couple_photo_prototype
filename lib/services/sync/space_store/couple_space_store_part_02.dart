part of '../couple_space_store.dart';

extension CoupleSpaceStorePart02 on CoupleSpaceStore {
  /// 离线整库恢复后重置双人同步仓库内存状态并重新从磁盘装载（单人/已配对均安全）。
  Future<bool> resetForBackupRestore() async {
    _storageFrozen = false;
    _pendingPersistWhileFrozen = false;
    _loadFailed = false;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    _cancelRevocationPersistRetryTimer();
    _revocationPersistRetryAttempts = 0;
    await disconnectTransport(disposeTransport: true);
    _mergeEngine.reset();
    _clearPendingRemoteProjections();
    _heldSurpriseDraftOps.clear();
    _personalLayerOps.clear();
    _pendingOutboundOps.clear();
    _sharedOpArchive.clear();
    _rawActivities.clear();
    _activitiesRevision++;
    _localUnboundSpaceHashes.clear();
    _consumedInviteHashes.clear();
    _consumedDeviceAuthNonces.clear();
    _consumedDeviceAuthNonceOwners.clear();
    _issuedDeviceAuthNonces.clear();
    _blockedReplayDeviceIds.clear();
    _pendingLanReconcilePeers.clear();
    _pendingLanReconcileAll = false;
    _deadLetterOutboundOps.clear();
    _outboundFlushConsecutiveFailures = 0;
    _outboundFlushBackoffUntilMs = 0;
    _recentPinTimestampsByPhoto.clear();
    _recentInboundCoViewBySender.clear();
    _expiredPendingSpaceIds.clear();
    _savedTransportMeta = const <String, dynamic>{};
    _pendingImportedBridgeState = null;
    _unverifiedRemoteUnbindSignal = null;
    _activePendingInvite = null;
    _lastAcceptedChallengeCode = '';
    _lastPullCursorsByTransport.clear();
    _lastPullCursor = null;
    _quarantinedRemoteSourceIds.clear();
    _revokedDeviceSpaceId = '';
    _revokedDeviceReason = null;
    _revokedDeviceSpaceIds.clear();
    _unverifiedAuthSpaceId = '';
    _revokedPersistenceDirty = false;
    _nativeRevocationMarkerPersistedGen = 0;
    if (enableDiskPersistence) {
      await _clearNativeDeviceRevocationMarker();
    }
    _latestCheckpoint = null;
    _coViewState = null;
    _resetCoViewDanmakuTracking();
    _discoveredPeers = const <SyncPeerPresence>[];
    _attentionReason = null;
    _spaceKeyMaterial = '';
    _hasActiveSpaceKey = false;
    final meOnly = _space.me;
    if (meOnly != null) {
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
        clearUnboundAtMs: true,
        clearPartnerUnboundNotice: true,
        clearExclusiveBindingLock: true,
        clearPendingInviteMeta: true,
      );
    }
    return load();
  }

  WaxPairingInvite? get activePendingInvite {
    _expireStalePendingPairingIfNeeded(notify: false);
    final inv = _activePendingInvite;
    if (inv == null) return null;
    if (inv.isExpiredAt(_nowMsProvider())) {
      _activePendingInvite = null;
      return null;
    }
    return inv;
  }

  PendingPairingInviteMeta? get pendingInviteMeta {
    _expireStalePendingPairingIfNeeded(notify: false);
    return _space.pendingInviteMeta;
  }

  ExclusiveBindingLock? get exclusiveBindingLock => _space.exclusiveBindingLock;
  Map<String, int> get consumedInviteHashes =>
      Map<String, int>.unmodifiable(_consumedInviteHashes);
  Map<String, int> get consumedDeviceAuthNonces =>
      Map<String, int>.unmodifiable(_consumedDeviceAuthNonces);
  Map<String, dynamic> get savedTransportMeta =>
      Map<String, dynamic>.unmodifiable(_savedTransportMeta);

  /// 平板/折叠屏出厂默认设备名自愈迁移：
  /// 若本机设备名仍为默认 `'我的手机'` / `'我的设备'` 等且与当前真实运行形态不符，自动修正并升级至 v11.2.0；
  /// 绝不覆盖用户手动自定义过的设备名。
  Future<bool> normalizeLocalDeviceFormFactor({
    required DeviceFormFactor actualFormFactor,
  }) async {
    final me = _space.me;
    if (me == null) return false;
    final current = me.findDevice(_myDeviceId);
    if (current == null) return false;
    const factoryDefaultNames = <String>{
      '我的手机',
      '我的设备',
      '我的平板',
      '我的折叠屏',
      '我的桌面端',
    };
    final trimmedName = current.deviceName.trim();
    final isFactoryDefault =
        trimmedName.isEmpty || factoryDefaultNames.contains(trimmedName);
    final nextName = isFactoryDefault
        ? switch (actualFormFactor) {
            DeviceFormFactor.tablet => '我的平板',
            DeviceFormFactor.foldable => '我的折叠屏',
            DeviceFormFactor.desktop => '我的桌面端',
            _ => '我的手机',
          }
        : current.deviceName;
    final changed =
        current.formFactor != actualFormFactor ||
        current.deviceName != nextName ||
        current.appVersion != '11.2.0';
    if (!changed) return false;
    final updatedDevice = current.copyWith(
      formFactor: actualFormFactor,
      deviceName: nextName,
      appVersion: '11.2.0',
    );
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == me.memberId
              ? m.copyWith(
                  devices: m.devices
                      .map((d) => d.deviceId == _myDeviceId ? updatedDevice : d)
                      .toList(growable: false),
                )
              : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    _notify();
    return true;
  }

  Map<String, dynamic> _lanMeta(Map<Object?, Object?> meta) {
    // Early LAN snapshots used host/port. Validate both spellings before reconnect.
    final host = meta['lanHost'] ?? meta['host'];
    final port = meta['lanPort'] ?? meta['port'];
    final candidates = CoupleSpaceStore._extractSavedLanCandidateHosts({
      'lanCandidateHosts': meta['lanCandidateHosts'],
    });
    return Map.unmodifiable({
      if (host is String && LanAddressGuard.isAllowedLanAddress(host.trim())) ...{
        'lanHost': host.trim(),
        if (meta.containsKey('host')) 'host': host.trim(),
      },
      if (port is int && port >= 1024 && port <= 65535) ...{
        'lanPort': port,
        if (meta.containsKey('port')) 'port': port,
      },
      if (candidates.isNotEmpty) 'lanCandidateHosts': candidates,
      if (meta['kind'] == 'lan') 'kind': 'lan',
      if (meta['partnerMemberId'] is String) 'partnerMemberId': meta['partnerMemberId'],
      if (meta['transportPreferenceSource'] == 'explicit_user')
        'transportPreferenceSource': 'explicit_user',
      if (meta.containsKey('preferredTransportKind')) 'preferredTransportKind': 'lan',
    });
  }

  void rememberTransportMeta(Map<String, dynamic> meta) {
    _savedTransportMeta = _lanMeta(meta);
    _schedulePersist();
  }

  /// 更新本机成员显示昵称（供单/双人档案与配对仪式双向同步）。
  void updateMyDisplayName(String displayName) {
    final clean = displayName.trim();
    if (clean.isEmpty) return;
    SyncSecurityGuard.assertSafeText(clean, fieldPath: 'displayName');
    final me = _ensureMeMember();
    if (me.displayName == clean) return;
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == me.memberId ? m.copyWith(displayName: clean) : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    _notify();
    if (isPaired && hasActiveSpaceKey) {
      final now = _nowMsProvider();
      final op = _buildLocalOp(
        type: SyncOpType.spaceMetaUpdate,
        entityId: _myMemberId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'field': 'memberDisplayName',
          'memberId': _myMemberId,
          'memberDisplayName': clean,
          'updatedAtMs': now,
        },
      );
      unawaited(
        _commitLocalOp(op).catchError(
          (Object _) => MergeApplyResult(
            opId: op.opId,
            outcome: MergeApplyOutcome.staleIgnored,
            canonicalEntityId: op.entityId,
          ),
        ),
      );
    }
  }

  /// 更新伴侣在本地展示的昵称备注（仅在已配对态生效，记录本地备注标记防止冷启被远端昵称覆盖）。
  void updatePartnerDisplayNameLocal(String displayName) {
    final clean = displayName.trim();
    if (clean.isEmpty || !_space.isPaired) return;
    SyncSecurityGuard.assertSafeText(clean, fieldPath: 'partnerDisplayName');
    final partner = _space.partner;
    if (partner == null) return;
    final changed = partner.displayName != clean || !_hasLocalPartnerAlias;
    if (!changed) return;
    _hasLocalPartnerAlias = true;
    final updatedMembers = _space.members
        .map(
          (m) => m.memberId == partner.memberId
              ? m.copyWith(displayName: clean)
              : m,
        )
        .toList(growable: false);
    _space = _space.copyWith(members: updatedMembers);
    _notify();
  }

  /// 查询本机真实局域网私网 IP 与当前监听端口（绝不唤醒网络监听）。
  Future<({String host, int port, bool serverRunning})>
  queryLocalLanAddress() async {
    final diag = await queryLocalLanDiagnostics();
    return (
      host: diag.host,
      port: diag.port,
      serverRunning: diag.serverRunning,
    );
  }

  /// 查询本机局域网完整诊断信息（含默认网关、全部候选私网 IP 与模拟器 NAT 识别，绝不唤醒网络监听）。
  Future<
    ({
      String host,
      int port,
      bool serverRunning,
      String gateway,
      List<String> allLanIps,
      bool isLikelyEmulatorNat,
    })
  >
  queryLocalLanDiagnostics() async {
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'getLocalLanAddress',
      );
      if (raw != null) {
        _nativeChannelAvailable = true;
        final bool explicitUnreachable =
            raw['hasReachableLanIp'] is bool &&
            raw['hasReachableLanIp'] == false;
        final host = explicitUnreachable
            ? ''
            : ((raw['host'] as String?)?.trim() ?? '');
        final port = (raw['port'] as num?)?.toInt() ?? 0;
        final running = (raw['serverRunning'] as bool?) ?? false;
        final gateway = explicitUnreachable
            ? ''
            : (((raw['gateway'] as String?) ??
                      (raw['gatewayIp'] as String?) ??
                      '')
                  .trim());
        final allIps = <String>[];
        void addRawIpList(Object? rawList) {
          if (explicitUnreachable || rawList is! List) return;
          for (final item in rawList) {
            final s = item?.toString().trim() ?? '';
            if (s.isNotEmpty && !allIps.contains(s)) {
              allIps.add(s);
            }
          }
        }

        addRawIpList(raw['candidateHosts']);
        addRawIpList(raw['allLanIps']);
        if (host.isNotEmpty && !allIps.contains(host)) {
          allIps.insert(0, host);
        }
        final isLikelyEmulatorNat =
            (raw['isLikelyEmulatorNat'] as bool?) ??
            ((host == '10.0.2.15' || host == '10.0.2.16') &&
                (gateway == '10.0.2.2' || gateway.isEmpty));
        return (
          host: host,
          port: port,
          serverRunning: running,
          gateway: gateway,
          allLanIps: List<String>.unmodifiable(allIps),
          isLikelyEmulatorNat: isLikelyEmulatorNat,
        );
      }
    } on MissingPluginException {
      // 无原生插件环境静默降级
    } on PlatformException {
      // 静默降级
    }
    return (
      host: '',
      port: 0,
      serverRunning: false,
      gateway: '',
      allLanIps: const <String>[],
      isLikelyEmulatorNat: false,
    );
  }

  /// 序列化非敏感双人空间状态快照（严禁包含任何空间主密钥明文或暗室路径）。
  Map<String, dynamic> exportPersistenceSnapshot() {
    final now = _nowMsProvider();
    _gcConsumedMaps(now);
    final checkpoint = _mergeEngine.createCheckpoint(
      spaceId: _space.spaceId,
      nowMs: now,
      keepRecentOpIdCount: CoupleSpaceStore._maxSharedOpArchiveEntries,
      mutateInMemoryState: false,
    );
    return <String, dynamic>{
      'schemaVersion': 2,
      'myMemberId': _myMemberId,
      'myDeviceId': _myDeviceId,
      'myPublicKeyB64': _myPublicKeyB64,
      'localSeq': _localSeq,
      'lastPullCursor': _lastPullCursor,
      'lastPullCursorsByTransport': <String, String>{
        for (final entry in _lastPullCursorsByTransport.entries)
          if (!entry.key.startsWith('ephemeral|')) entry.key: entry.value,
      },
      if (_quarantinedRemoteSourceIds.isNotEmpty)
        'quarantinedRemoteSourceIds': (_quarantinedRemoteSourceIds.toList()
          ..sort()),
      'lastAcceptedChallengeCode': _lastAcceptedChallengeCode,
      'space': _space.toJson(),
      'activities': _rawActivities
          .map((e) => e.toJson())
          .toList(growable: false),
      'pendingOutboundOps': _pendingOutboundOps
          .map((e) => e.toJson())
          .toList(growable: false),
      'heldSurpriseDraftOps': <String, dynamic>{
        for (final entry in _heldSurpriseDraftOps.entries)
          entry.key: entry.value
              .map((op) => op.toJson())
              .toList(growable: false),
      },
      'personalLayerOps': _personalLayerOps
          .map((e) => e.toJson())
          .toList(growable: false),
      if (_bridgeStateExporter != null)
        'bridgeState': _bridgeStateExporter!()
      else if (_pendingImportedBridgeState != null)
        'bridgeState': _pendingImportedBridgeState,
      'localUnboundSpaceHashes': _localUnboundSpaceHashes.toList(
        growable: false,
      ),
      'consumedInviteHashes': Map<String, int>.from(_consumedInviteHashes),
      'consumedDeviceAuthNonces': Map<String, int>.from(
        _consumedDeviceAuthNonces,
      ),
      'consumedDeviceAuthNonceOwners': Map<String, String>.from(
        _consumedDeviceAuthNonceOwners,
      ),
      'issuedDeviceAuthNonces': Map<String, int>.from(_issuedDeviceAuthNonces),
      'blockedReplayDeviceIds': _blockedReplayDeviceIds.toList(growable: false),
      if (_pendingLanReconcilePeers.isNotEmpty)
        'pendingLanReconcilePeers': (_pendingLanReconcilePeers.toList()..sort()),
      if (_pendingLanReconcileAll) 'pendingLanReconcileAll': true,
      if (_hasLocalPartnerAlias) 'hasLocalPartnerAlias': true,
      if (_revokedDeviceSpaceId.isNotEmpty)
        'revokedDeviceSpaceId': _revokedDeviceSpaceId,
      if (_revokedDeviceSpaceIds.isNotEmpty)
        'revokedDeviceSpaceIds': (_revokedDeviceSpaceIds.toList()..sort()),
      if (_revokedDeviceReason != null && _revokedDeviceReason!.isNotEmpty)
        'revokedDeviceReason': _revokedDeviceReason,
      'checkpoint': checkpoint.toJson(),
      'transportMeta': _savedTransportMeta,
    };
  }

  /// 从持久化快照恢复内存状态（若已配对将随后从原生 Keystore 恢复主密钥）。
  ///
  /// V11.2 排他锁红线：当前处于 `paired` 态时严禁导入其他 `spaceId` 的快照覆盖现役绑定；
  /// 亦严禁通过旧快照复活已记入本地墓碑的解绑空间。
  void importPersistenceSnapshot(Map<String, dynamic> data) {
    final now = _nowMsProvider();
    _expireStalePendingPairingIfNeeded(notify: false);
    final rawSpacePreview = data['space'];
    final incomingSpace = rawSpacePreview is Map
        ? CoupleSpace.fromJson(Map<String, dynamic>.from(rawSpacePreview))
        : null;

    // 先聚合快照自带墓碑，防止自相矛盾的快照将已解绑空间重新复活。
    final incomingUnboundHashes = <String>{..._localUnboundSpaceHashes};
    final previewHashes = data['localUnboundSpaceHashes'];
    if (previewHashes is List) {
      incomingUnboundHashes.addAll(
        previewHashes
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty),
      );
    }

    if (_space.isPaired && incomingSpace != null) {
      final incomingSpaceId = incomingSpace.spaceId.trim();
      final currentPartner = _space.partner;
      final incomingPartner = incomingSpace.partner;
      final spaceChanged =
          incomingSpaceId.isNotEmpty && incomingSpaceId != _space.spaceId;
      final downgradedFromPaired = !incomingSpace.isPaired;
      final partnerTampered =
          currentPartner != null &&
          (incomingPartner == null ||
              incomingPartner.memberId != currentPartner.memberId ||
              (currentPartner.identityPublicKeyB64.isNotEmpty &&
                  incomingPartner.identityPublicKeyB64.isNotEmpty &&
                  incomingPartner.identityPublicKeyB64 !=
                      currentPartner.identityPublicKeyB64));
      if (spaceChanged || downgradedFromPaired || partnerTampered) {
        throw PairingExclusiveLockException(
          code: PairingExclusiveLockCode.alreadyPaired,
          message:
              '当前已与「${_space.partner?.displayName ?? 'Ta'}」绑定在《${_space.spaceName}》，解除当前绑定前不可通过快照覆写、替换伴侣或降级状态',
          currentSpaceId: _space.spaceId,
          currentPartnerName: _space.partner?.displayName ?? 'Ta',
        );
      }
    }

    if (_space.pairingState == CouplePairingState.pairingPending &&
        incomingSpace != null &&
        incomingSpace.spaceId.trim().isNotEmpty &&
        incomingSpace.spaceId.trim() != _space.spaceId) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.pairingPendingLocked,
        message: '当前存在未过期的火漆待配对邀请，取消待配对前不可通过快照覆写其他空间',
        currentSpaceId: _space.spaceId,
      );
    }

    if (incomingSpace != null &&
        incomingSpace.isPaired &&
        incomingSpace.spaceId.isNotEmpty &&
        incomingUnboundHashes.contains(
          SyncCryptoHelper.lanSpaceIdHash(incomingSpace.spaceId),
        )) {
      throw PairingExclusiveLockException(
        code: PairingExclusiveLockCode.spaceUnboundTombstone,
        message: '该空间已解除绑定并记入解绑墓碑，禁止通过历史快照复活',
        currentSpaceId: incomingSpace.spaceId,
        currentPartnerName: incomingSpace.partner?.displayName ?? '',
      );
    }

    final savedMemberId = (data['myMemberId'] as String?)?.trim() ?? '';
    final savedDeviceId = (data['myDeviceId'] as String?)?.trim() ?? '';
    final savedPubKey = (data['myPublicKeyB64'] as String?)?.trim() ?? '';
    if (savedMemberId.isNotEmpty) {
      _myMemberId = savedMemberId;
    }
    if (savedDeviceId.isNotEmpty) {
      _myDeviceId = savedDeviceId;
      _hlcClock = HlcClock(
        deviceId: _myDeviceId,
        nowMsProvider: _nowMsProvider,
      );
    }
    if (savedPubKey.isNotEmpty) {
      _myPublicKeyB64 = savedPubKey;
    }
    _localSeq = (data['localSeq'] as num?)?.toInt() ?? _localSeq;
    // R5：先解析 transportMeta，便于下方对历史裸游标做严格来源校验与确定性迁移。
    final rawTransportMeta = data['transportMeta'];
    if (rawTransportMeta is Map) {
      _savedTransportMeta = _lanMeta(rawTransportMeta);
    } else {
      _savedTransportMeta = const <String, dynamic>{};
    }

    _lastPullCursor = data['lastPullCursor'] as String?;
    _lastPullCursorsByTransport.clear();
    final importedRevokedSpaceId =
        (data['revokedDeviceSpaceId'] as String?)?.trim() ?? '';
    final rawRevokedSpaceIds = data['revokedDeviceSpaceIds'];
    if (rawRevokedSpaceIds is List) {
      for (final item in rawRevokedSpaceIds) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) {
          _revokedDeviceSpaceIds.add(s);
        }
      }
    }
    if (importedRevokedSpaceId.isNotEmpty) {
      _revokedDeviceSpaceIds.add(importedRevokedSpaceId);
    }
    final importedRevokedReason = (data['revokedDeviceReason'] as String?)
        ?.trim();
    final effectiveSpaceId =
        (incomingSpace != null && incomingSpace.spaceId.trim().isNotEmpty)
        ? incomingSpace.spaceId.trim()
        : _space.spaceId.trim();
    // 严格防止未含撤权标记的旧快照洗白本机已记录的撤权状态。
    final bool preservedRevokedForSpace =
        effectiveSpaceId.isNotEmpty &&
        (_revokedDeviceSpaceIds.contains(effectiveSpaceId) ||
            importedRevokedSpaceId == effectiveSpaceId ||
            _revokedDeviceSpaceId == effectiveSpaceId);
    if (preservedRevokedForSpace) {
      _revokedDeviceSpaceId = effectiveSpaceId;
      _revokedDeviceSpaceIds.add(effectiveSpaceId);
      _unverifiedAuthSpaceId = '';
      _revokedDeviceReason =
          (importedRevokedReason != null && importedRevokedReason.isNotEmpty)
          ? importedRevokedReason
          : (_revokedDeviceReason?.trim().isNotEmpty == true
                ? _revokedDeviceReason
                : '当前设备同步授权已被移除，请重新配对授权');
    } else {
      _revokedDeviceSpaceId = '';
      _revokedDeviceReason = null;
    }
    final scopedPrefix = 'v2|space=$effectiveSpaceId|';

    final rawCursorsByTransport = data['lastPullCursorsByTransport'];
    if (rawCursorsByTransport is Map && rawCursorsByTransport.isNotEmpty) {
      // 第一遍先载入所有合法且属于当前 spaceId 的 V2 作用域游标，确保不被旧裸键覆盖。
      final legacyBareEntries = <MapEntry<String, String>>[];
      for (final entry in rawCursorsByTransport.entries) {
        final k = entry.key.toString().trim();
        final v = entry.value?.toString().trim() ?? '';
        if (k.isEmpty || v.isEmpty) continue;
        if (SyncRepositoryIdentityHelper.isScopedCursorBucketKey(k)) {
          if (effectiveSpaceId.isNotEmpty &&
              (k.startsWith('${scopedPrefix}kind=lan|') ||
                  k.startsWith('${scopedPrefix}kind=mock|'))) {
            _lastPullCursorsByTransport[k] = v;
          }
        } else {
          legacyBareEntries.add(MapEntry<String, String>(k, v));
        }
      }
      // 第二遍对旧版裸 kind 游标严格按 transportMeta 来源校验：来源已知才迁移，来源未知直接丢弃归零。
      for (final entry in legacyBareEntries) {
        final parsedKind = SyncTransportKind.fromStorage(entry.key);
        if (parsedKind == SyncTransportKind.none ||
            parsedKind.storageValue != entry.key ||
            effectiveSpaceId.isEmpty) {
          continue;
        }
        final provenanceRepoId = _deriveProvenanceRepoIdFromMeta(
          parsedKind,
          _savedTransportMeta,
          incomingTransportKind: incomingSpace?.transportKind,
        );
        if (provenanceRepoId == null || provenanceRepoId.isEmpty) {
          continue;
        }
        final migratedKey = SyncRepositoryIdentityHelper.buildCursorBucketKey(
          spaceId: effectiveSpaceId,
          kind: parsedKind,
          repositoryIdentity: provenanceRepoId,
        );
        _lastPullCursorsByTransport.putIfAbsent(migratedKey, () => entry.value);
      }
    } else if (_lastPullCursor != null &&
        _lastPullCursor!.trim().isNotEmpty &&
        incomingSpace != null &&
        rawSpacePreview is Map &&
        rawSpacePreview['transportKind'] ==
            incomingSpace.transportKind.storageValue &&
        incomingSpace.transportKind != SyncTransportKind.none &&
        effectiveSpaceId.isNotEmpty) {
      final legacyVal = _lastPullCursor!.trim();
      final provenanceRepoId = _deriveProvenanceRepoIdFromMeta(
        incomingSpace.transportKind,
        _savedTransportMeta,
        incomingTransportKind: incomingSpace.transportKind,
      );
      if (provenanceRepoId != null && provenanceRepoId.isNotEmpty) {
        final migratedKey = SyncRepositoryIdentityHelper.buildCursorBucketKey(
          spaceId: effectiveSpaceId,
          kind: incomingSpace.transportKind,
          repositoryIdentity: provenanceRepoId,
        );
        _lastPullCursorsByTransport[migratedKey] = legacyVal;
      }
    }
    if (_lastPullCursorsByTransport.isEmpty) {
      _lastPullCursor = null;
    }

    _quarantinedRemoteSourceIds.clear();
    final rawQuarantined = data['quarantinedRemoteSourceIds'];
    if (rawQuarantined is List) {
      for (final item in rawQuarantined) {
        final cleaned = item?.toString().trim() ?? '';
        if (cleaned.isNotEmpty) {
          _quarantinedRemoteSourceIds.add(cleaned);
          if (_quarantinedRemoteSourceIds.length >=
              CoupleSpaceStore._maxQuarantinedRemoteSourceIds) {
            break;
          }
        }
      }
    }
    _lastAcceptedChallengeCode =
        (data['lastAcceptedChallengeCode'] as String?)?.trim() ?? '';

    if (incomingSpace != null) {
      // P2-1: 冷启恢复快照绝不继承陈旧伴侣设备在线态，仅本机当前设备默认在线。
      final normalizedMembers = incomingSpace.members
          .map(
            (m) => m.copyWith(
              devices: m.devices
                  .map(
                    (d) => d.copyWith(
                      isCurrentDevice: d.deviceId == _myDeviceId,
                      isOnline: d.deviceId == _myDeviceId,
                    ),
                  )
                  .toList(growable: false),
            ),
          )
          .toList(growable: false);
      _space = incomingSpace.copyWith(members: normalizedMembers);
    }
    final rawActivities = data['activities'];
    if (rawActivities is List) {
      _rawActivities
        ..clear()
        ..addAll(
          rawActivities.whereType<Map>().map(
            (e) => CoupleActivityEvent.fromJson(Map<String, dynamic>.from(e)),
          ),
        );
      _trimRawActivities();
      _activitiesRevision++;
    }
    final rawPending = data['pendingOutboundOps'];
    if (rawPending is List) {
      _pendingOutboundOps
        ..clear()
        ..addAll(
          rawPending.whereType<Map>().map(
            (e) => SyncOp.fromJson(Map<String, dynamic>.from(e)),
          ),
        );
    }
    final rawHeldDrafts = data['heldSurpriseDraftOps'];
    if (rawHeldDrafts is Map) {
      _heldSurpriseDraftOps.clear();
      for (final entry in rawHeldDrafts.entries) {
        final albumId = entry.key.toString();
        final list = entry.value;
        if (list is List) {
          final parsed = list
              .whereType<Map>()
              .map((e) => SyncOp.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          if (parsed.isNotEmpty) {
            _heldSurpriseDraftOps[albumId] = parsed;
          }
        }
      }
    }
    final rawPersonalOps = data['personalLayerOps'];
    if (rawPersonalOps is List) {
      _personalLayerOps
        ..clear()
        ..addAll(
          rawPersonalOps.whereType<Map>().map(
            (e) => SyncOp.fromJson(Map<String, dynamic>.from(e)),
          ),
        );
      _trimPersonalLayerOps();
    }
    final rawBridgeState = data['bridgeState'];
    if (rawBridgeState is Map) {
      final normalizedBridge = Map<String, dynamic>.from(rawBridgeState);
      final importer = _bridgeStateImporter;
      if (importer != null) {
        _pendingImportedBridgeState = null;
        importer(normalizedBridge);
      } else {
        _pendingImportedBridgeState = normalizedBridge;
      }
    }
    _localUnboundSpaceHashes.addAll(incomingUnboundHashes);
    final rawIssuedNonces = data['issuedDeviceAuthNonces'];
    if (rawIssuedNonces is Map) {
      _issuedDeviceAuthNonces.clear();
      for (final entry in rawIssuedNonces.entries) {
        final exp = entry.value is num ? (entry.value as num).toInt() : 0;
        if (entry.key.toString().trim().isNotEmpty && exp > now) {
          _issuedDeviceAuthNonces[entry.key.toString().trim()] = exp;
        }
      }
    }
    final rawBlockedDevices = data['blockedReplayDeviceIds'];
    if (rawBlockedDevices is List) {
      _blockedReplayDeviceIds
        ..clear()
        ..addAll(
          rawBlockedDevices
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty),
        );
    }
    _pendingLanReconcilePeers.clear();
    final rawPendingReconcilePeers = data['pendingLanReconcilePeers'];
    if (rawPendingReconcilePeers is List) {
      for (final rawPeer in rawPendingReconcilePeers) {
        if (_pendingLanReconcilePeers.length >= 32) break;
        if (rawPeer is String) {
          final clean = rawPeer.trim();
          if (clean.isNotEmpty) {
            _pendingLanReconcilePeers.add(clean);
          }
        }
      }
    }
    _pendingLanReconcileAll = data['pendingLanReconcileAll'] == true;
    final rawConsumedInvites = data['consumedInviteHashes'];
    if (rawConsumedInvites is Map) {
      for (final entry in rawConsumedInvites.entries) {
        final ts = (entry.value as num?)?.toInt() ?? 0;
        if (entry.key.toString().isNotEmpty && ts > 0) {
          _consumedInviteHashes[entry.key.toString()] = ts;
        }
      }
    }
    final rawConsumedNonces = data['consumedDeviceAuthNonces'];
    if (rawConsumedNonces is Map) {
      for (final entry in rawConsumedNonces.entries) {
        final ts = (entry.value as num?)?.toInt() ?? 0;
        if (entry.key.toString().isNotEmpty && ts > 0) {
          _consumedDeviceAuthNonces[entry.key.toString()] = ts;
        }
      }
    }
    final rawNonceOwners = data['consumedDeviceAuthNonceOwners'];
    if (rawNonceOwners is Map) {
      for (final entry in rawNonceOwners.entries) {
        final k = entry.key.toString().trim();
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) {
          _consumedDeviceAuthNonceOwners[k] = v;
        }
      }
    }
    _hasLocalPartnerAlias = data['hasLocalPartnerAlias'] == true;
    final rawCheckpoint = data['checkpoint'];
    if (rawCheckpoint is Map) {
      final cp = SyncCheckpoint.fromJson(
        Map<String, dynamic>.from(rawCheckpoint),
      );
      _mergeEngine.restoreFromCheckpoint(cp);
      _latestCheckpoint = cp;
      _rebaseLocalPoisonedClocksIfNeeded();
      final restoredNames = _mergeEngine.memberDisplayNames;
      if (restoredNames.isNotEmpty && !_hasLocalPartnerAlias) {
        final myName = _space.me?.displayName ?? '我';
        final updatedMembers = _space.members
            .map((m) {
              if (m.memberId == _myMemberId) return m;
              final rawName = restoredNames[m.memberId]?.trim() ?? '';
              if (rawName.isEmpty ||
                  !SyncSecurityGuard.validateTextValue(
                    rawName,
                    fieldPath: 'memberDisplayName',
                  ).isAllowed) {
                return m;
              }
              return m.copyWith(
                displayName: CoupleSpaceStore._resolveSafePartnerDisplayName(
                  rawName,
                  myDisplayName: myName,
                ),
              );
            })
            .toList(growable: false);
        _space = _space.copyWith(members: updatedMembers);
      }
    }
    final beforeCoalesceCount = _pendingOutboundOps.length;
    _coalescePendingOutboundQueue();
    if (_pendingOutboundOps.length < beforeCoalesceCount) {
      _schedulePersist();
    }
    _gcConsumedMaps(_nowMsProvider());
    _expireStalePendingPairingIfNeeded(notify: false);
    _seedKnownMemberDevicesToEngine();
    _syncMemberDevicesFromEngine(const <SyncOp>[]);
  }

  /// 冷启动从原生私有磁盘恢复双人空间状态与 Keystore 主密钥（单人态零网络唤醒）。
  Future<bool> load() async {
    if (_disposed) return false;
    var exists = false;
    var recoveredFromCorruptOrTombstone = false;
    try {
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'loadCoupleSpaceSnapshot',
      );
      _nativeChannelAvailable = true;
      _nativeCryptoChannelAvailable = true;
      exists = (raw?['exists'] as bool?) ?? false;
      final jsonStr = (raw?['json'] as String?)?.trim() ?? '';
      if (exists && jsonStr.isNotEmpty) {
        try {
          final decoded = await SyncWorkerIsolate.instance.decodeJson(jsonStr);
          if (decoded is Map) {
            importPersistenceSnapshot(Map<String, dynamic>.from(decoded));
            await _expireStalePendingPairingIfNeededAsync(notify: false);
            if ((_space.isPaired ||
                    _space.pairingState == CouplePairingState.pairingPending) &&
                _space.spaceId.isNotEmpty) {
              final keyRaw = await _syncChannel
                  .invokeMapMethod<Object?, Object?>(
                    'loadSpaceMasterKey',
                    <String, Object?>{'spaceId': _space.spaceId},
                  );
              final hasKey =
                  (keyRaw?['hasKey'] as bool?) == true ||
                  (keyRaw?['found'] as bool?) == true;
              if (hasKey) {
                _hasActiveSpaceKey = true;
              }
              final keyB64 = (keyRaw?['keyBase64'] as String?)?.trim() ?? '';
              if (keyB64.isNotEmpty) {
                _spaceKeyMaterial = keyB64;
                _hasActiveSpaceKey = true;
              }
              if (_space.isPaired && !hasKey && keyB64.isEmpty) {
                _attentionReason = '空间主密钥未在安全存储中就绪，当前无法完成端到端同步，请核验或解绑后重配';
                _space = _space.copyWith(
                  syncStatus: CoupleSyncStatus.attentionNeeded,
                );
              }
            }
            if (_space.isPaired && _space.spaceId.trim().isNotEmpty) {
              final currentSpaceId = _space.spaceId.trim();
              final nativeRevocation = await _loadNativeDeviceRevocationMarker(
                spaceId: currentSpaceId,
              );
              if (nativeRevocation.revokedSpaceIds.isNotEmpty) {
                _revokedDeviceSpaceIds.addAll(nativeRevocation.revokedSpaceIds);
              }
              if (nativeRevocation.revoked ||
                  _revokedDeviceSpaceIds.contains(currentSpaceId)) {
                _revokedDeviceSpaceId = currentSpaceId;
                _revokedDeviceSpaceIds.add(currentSpaceId);
                _unverifiedAuthSpaceId = '';
                _revokedDeviceReason =
                    nativeRevocation.reason ??
                    (_revokedDeviceReason?.trim().isNotEmpty == true
                        ? _revokedDeviceReason
                        : '当前设备同步授权已被移除，请重新配对授权');
                _attentionReason = _revokedDeviceReason;
                _space = _space.copyWith(
                  syncStatus: CoupleSyncStatus.attentionNeeded,
                );
              } else if (!isCurrentDeviceRevoked &&
                  nativeRevocation.readFailed) {
                _unverifiedAuthSpaceId = currentSpaceId;
                _attentionReason = '无法确认本机授权，已暂停同步，请重启后重试';
                _space = _space.copyWith(
                  syncStatus: CoupleSyncStatus.attentionNeeded,
                );
              }
            }
          }
        } on PairingExclusiveLockException {
          // 磁盘快照落入墓碑或冲突态时安全回落单人离线并清理孤儿锁，绝不永久置 _loadFailed=true 死锁落盘。
          recoveredFromCorruptOrTombstone = true;
          final meOnly = _ensureMeMember();
          _spaceKeyMaterial = '';
          _hasActiveSpaceKey = false;
          _activePendingInvite = null;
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
          await _tryNativeForceResetOrphanLock(
            reason: 'tombstone_snapshot_load',
          );
        } on FormatException {
          // 损坏 JSON 快照同样降级为单人离线且保持可落盘自愈。
          recoveredFromCorruptOrTombstone = true;
        }
      }
      await _reconcileNativeExclusiveBindingLockOnLoad();
      _loadFailed = false;
      _isLoaded = true;
      if (recoveredFromCorruptOrTombstone && enableDiskPersistence) {
        await flushChanges();
      }
      if (!_disposed) {
        _emitFineGrainedSignals();
        _notifyStoreChanged();
      }
      return exists;
    } on MissingPluginException {
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      _loadFailed = false;
      _isLoaded = true;
      return false;
    } on PlatformException catch (e) {
      DiagnosticLogService.instance.record(
        module: 'couple_space',
        action: 'load_snapshot',
        code: e.code,
      );
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      await _reconcileNativeExclusiveBindingLockOnLoad();
      _loadFailed = true;
      _isLoaded = true;
      return false;
    } catch (e) {
      // B-09 Fail-Closed：任何非预期的加载异常严禁将 _loadFailed 置为 false，防止后续 flushChanges 覆写磁盘已配对快照。
      DiagnosticLogService.instance.record(
        module: 'couple_space',
        action: 'load_snapshot',
        code: e.runtimeType.toString(),
      );
      await _expireStalePendingPairingIfNeededAsync(notify: false);
      await _reconcileNativeExclusiveBindingLockOnLoad();
      _loadFailed = true;
      _isLoaded = true;
      return false;
    }
  }

  bool get _hasPendingRemoteProjections =>
      _pendingProjections.isNotEmpty ||
      _remoteProjectionBuildsInFlight > 0 ||
      _remoteProjectionRevision != _persistedRemoteProjectionRevision;

  Future<bool> _ensureRemoteProjectionsPersisted() {
    if (_pendingProjections.isNotEmpty || _remoteProjectionBuildsInFlight > 0) {
      return Future.value(false);
    }
    final persist = onPersistRemoteProjections;
    final revision = _remoteProjectionRevision;
    if (revision == _persistedRemoteProjectionRevision) {
      return Future.value(true);
    }
    if (persist == null) return Future.value(false);
    final existing = _remoteProjectionWriteInFlight;
    if (existing != null) return existing;
    return _remoteProjectionWriteInFlight = Future<bool>.sync(persist)
        .then((saved) {
          if (!saved ||
              _disposed ||
              !identical(persist, onPersistRemoteProjections) ||
              revision != _remoteProjectionRevision ||
              _remoteProjectionBuildsInFlight > 0) {
            return false;
          }
          _persistedRemoteProjectionRevision = revision;
          return true;
        }, onError: (Object _, StackTrace _) => false)
        .whenComplete(() {
          _remoteProjectionWriteInFlight = null;
        });
  }

  /// 立即将当前非敏感双人空间快照串行原子落盘（杜绝进行中旧写盘晚到覆盖后续撤权快照）。
  Future<bool> flushChanges() async {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    if (_disposed || _loadFailed) return false;
    if (_storageFrozen) {
      _pendingPersistWhileFrozen = true;
      return false;
    }
    final existing = _flushInFlight;
    if (existing != null) {
      _flushFollowUpNeeded = true;
      if (_revokedPersistenceDirty) {
        _flushFollowUpUrgent = true;
      }
      await existing;
      if (_disposed || _loadFailed) return false;
      if (_storageFrozen) {
        _pendingPersistWhileFrozen = true;
        return false;
      }
      if (!_flushFollowUpNeeded && !_flushFollowUpUrgent) {
        return !_revokedPersistenceDirty;
      }
      return flushChanges();
    }

    final future = _flushChangesSerialLoop();
    _flushInFlight = future;
    return future.whenComplete(() {
      if (identical(_flushInFlight, future)) {
        _flushInFlight = null;
      }
    });
  }

  Future<bool> _flushChangesSerialLoop() async {
    var lastSaved = false;
    while (true) {
      _flushFollowUpNeeded = false;
      _flushFollowUpUrgent = false;
      if (_disposed || _loadFailed) return false;
      if (_storageFrozen) {
        _pendingPersistWhileFrozen = true;
        return false;
      }
      if (_hasPendingRemoteProjections) {
        if (!await _ensureRemoteProjectionsPersisted() ||
            _disposed ||
            _loadFailed ||
            _storageFrozen ||
            _hasPendingRemoteProjections) {
          return false;
        }
      }
      final int revocationGenBeforeWrite = _revokedPersistenceGeneration;
      final int mutationEpochBeforeWrite = _persistMutationEpoch;
      final transport = _transport;
      final generation = _transportSessionGeneration;
      final spaceId = _space.spaceId;
      final processed = transport is LanRealtimeTransport
          ? transport.processedBeforeSnapshot()
          : const <SyncEnvelopeV1>[];
      final reconcileCommitToken = transport is LanRealtimeTransport &&
              transport.hasInboundGap &&
              !_hasPendingRemoteProjections
          ? transport.captureReadyReconcileCommit(
              authorizedPeers: _authorizedLanReconcilePeers(),
            )
          : null;
      try {
        final snapshot = exportPersistenceSnapshot();
        final payloadJson = await SyncWorkerIsolate.instance.encodeJson(
          snapshot,
        );
        if (_disposed || _loadFailed || _storageFrozen) {
          return false;
        }
        final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
          'saveCoupleSpaceSnapshot',
          <String, Object?>{'json': payloadJson},
        );
        _nativeChannelAvailable = true;
        _nativeCryptoChannelAvailable = true;
        lastSaved = raw?['ok'] == true;
        if (lastSaved) {
          if (processed.isNotEmpty &&
              transport is LanRealtimeTransport &&
              _isCurrentSyncSession(spaceId, transport, generation)) {
            transport.acknowledgeProcessedEnvelopes(processed);
          }
          if (reconcileCommitToken != null &&
              transport is LanRealtimeTransport &&
              _isCurrentSyncSession(spaceId, transport, generation)) {
            final committed = transport.applyCapturedReconcileCommit(
              reconcileCommitToken,
              authorizedPeers: _authorizedLanReconcilePeers(),
            );
            if (committed) {
              _syncPendingLanReconcileFromTransport(transport);
              _flushFollowUpNeeded = true;
            }
          }
          if (mutationEpochBeforeWrite == _persistMutationEpoch) {
            _persistDirty = false;
          }
          if (revocationGenBeforeWrite == _revokedPersistenceGeneration) {
            _revokedPersistenceDirty = false;
            _cancelRevocationPersistRetryTimer();
            _revocationPersistRetryAttempts = 0;
          }
        }
      } on MissingPluginException {
        lastSaved = false;
      } on PlatformException catch (e) {
        DiagnosticLogService.instance.record(
          module: 'couple_space',
          action: 'save_snapshot',
          code: e.code,
        );
        lastSaved = false;
      } catch (e) {
        DiagnosticLogService.instance.record(
          module: 'couple_space',
          action: 'save_snapshot',
          code: e.runtimeType.toString(),
        );
        lastSaved = false;
      }
      // 若写盘期间又产生新撤权或新快照更新且非冻结态，立即在同串行队列内补写最新快照。
      final bool hasNewerRevocation =
          _revokedPersistenceDirty &&
          _revokedPersistenceGeneration != revocationGenBeforeWrite;
      if (!_disposed &&
          !_loadFailed &&
          !_storageFrozen &&
          (_flushFollowUpUrgent ||
              hasNewerRevocation ||
              (_flushFollowUpNeeded && lastSaved))) {
        continue;
      }
      break;
    }
    return lastSaved;
  }

  /// `dispose()` 期间的串行最终兜底保存：
  /// 严守现有 `_flushInFlight` 单飞顺序（等待在途旧写盘结束，避免旧快照覆盖新快照），
  /// 且在 `_loadFailed` / `_storageFrozen` / `_hasPendingRemoteProjections` 时绝不违规写盘。
  Future<void> _flushFinalSnapshotOnDispose({
    required Map<String, dynamic> snapshot,
    required int mutationEpoch,
    required int revocationGenBeforeWrite,
  }) async {
    final inFlight = _flushInFlight;
    if (inFlight != null) {
      try {
        await inFlight;
      } catch (_) {}
    }
    if (!enableDiskPersistence ||
        _loadFailed ||
        _storageFrozen ||
        _hasPendingRemoteProjections) {
      return;
    }
    try {
      final payloadJson = await SyncWorkerIsolate.instance.encodeJson(snapshot);
      if (_loadFailed || _storageFrozen || _hasPendingRemoteProjections) {
        return;
      }
      final raw = await _syncChannel.invokeMapMethod<Object?, Object?>(
        'saveCoupleSpaceSnapshot',
        <String, Object?>{'json': payloadJson},
      );
      if (raw?['ok'] == true) {
        if (mutationEpoch == _persistMutationEpoch) {
          _persistDirty = false;
        }
        if (revocationGenBeforeWrite == _revokedPersistenceGeneration) {
          _revokedPersistenceDirty = false;
        }
      }
    } on MissingPluginException {
      // 无原生插件测试环境安全忽略
    } on PlatformException catch (e) {
      DiagnosticLogService.instance.record(
        module: 'couple_space',
        action: 'save_snapshot_dispose',
        code: e.code,
      );
    } catch (e) {
      DiagnosticLogService.instance.record(
        module: 'couple_space',
        action: 'save_snapshot_dispose',
        code: e.runtimeType.toString(),
      );
    }
  }

  void _schedulePersist() {
    if (!enableDiskPersistence || _disposed || _disposing || _loadFailed) {
      return;
    }
    _persistDirty = true;
    _persistMutationEpoch += 1;
    if (_storageFrozen) {
      _pendingPersistWhileFrozen = true;
      return;
    }
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      _persistDebounceTimer = null;
      unawaited(flushChanges());
    });
  }

  // ==================== 只读状态 Getter ====================

  String get myMemberId => _myMemberId;
  String get myDeviceId => _myDeviceId;
  String get myPublicKeyB64 => _myPublicKeyB64;
  CoupleSpace get space => _space;
  CoupleSyncMergeEngine get mergeEngine => _mergeEngine;
  CoupleSyncStatus get syncStatus => _space.syncStatus;
  CouplePairingState get pairingState => _space.pairingState;
  bool get isPaired => _space.isPaired;
  bool get isSoloOffline => _space.isSoloOffline;
  bool get hasPendingOfflineQueue => _pendingOutboundOps.isNotEmpty;
  int get pendingOfflineOpCount => _pendingOutboundOps.length;
  List<SyncOp> get pendingOutboundOps =>
      List<SyncOp>.unmodifiable(_pendingOutboundOps);
  bool isOpPendingOutbound(String opId) {
    final cleanId = opId.trim();
    if (cleanId.isEmpty) return false;
    return _pendingOutboundOps.any((op) => op.opId == cleanId);
  }

  bool get lastRemoteCapsuleDeliveredLive => _lastRemoteCapsuleDeliveredLive;
  TrafficAuditSnapshot get trafficAudit => _trafficAudit;
  CoViewState? get coViewState => _coViewState;
  SyncCheckpoint? get latestCheckpoint => _latestCheckpoint;
  String? get attentionReason => _attentionReason;
  bool get nativeChannelAvailable => _nativeChannelAvailable;
  bool get hasOrphanNativeBindingLock => _orphanNativeLockDetected;
  String get orphanNativeLockSpaceIdHash => _orphanNativeLockSpaceIdHash;
  List<SyncPeerPresence> get discoveredPeers => _discoveredPeers;
  CoupleSyncTransport? get activeTransport => _transport;
  MethodChannel get syncChannel => _syncChannel;

  /// 全量双人交换日记引用的有效本地语音文件名集合（供冷启 3 秒孤儿语音 GC 与单槽覆写防误删白名单使用）。
  Set<String> get allReferencedExchangeVoiceFileNames {
    final result = <String>{};
    for (final entry in _mergeEngine.allDiaryEntries) {
      final raw = entry.voiceBlobHash.trim();
      if (raw.isEmpty) continue;
      final normalized = raw.replaceAll('\\', '/').split('/').last.trim();
      if (normalized.isNotEmpty &&
          !LanAddressGuard.containsVaultOrTraversal(normalized)) {
        result.add(normalized);
        result.add(normalized.toLowerCase());
      }
    }
    return Set<String>.unmodifiable(result);
  }
}
