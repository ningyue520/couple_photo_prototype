part of '../couple_sync_merge_engine.dart';

extension CoupleSyncMergeEnginePart01 on CoupleSyncMergeEngine {

  Map<String, String> get memberDisplayNames =>
      Map<String, String>.unmodifiable(_memberDisplayNames);

  List<Map<String, Object?>> get anniversariesSnapshot =>
      List<Map<String, Object?>>.unmodifiable(
        _anniversariesSnapshot.map(
          (item) => Map<String, Object?>.unmodifiable(item),
        ),
      );

  String? get primaryAnniversaryDateSnapshot =>
      _primaryAnniversaryDateSnapshot;

  int get stateRevision => _stateRevision;

  void _markStateMutated() {
    _stateRevision += 1;
  }

  /// 彻底重置合并引擎全部内存态与防重放集（用于切换空间、重新配对或整库备份恢复）。
  void reset() {
    _albums.clear();
    _albumClocks.clear();
    _albumRevealClocks.clear();
    _photos.clear();
    _photoOriginClocks.clear();
    _sha256ToCanonicalId.clear();
    _photoIdAliases.clear();
    _invalidatedThumbBlobHashes.clear();
    _invalidatedOriginalBlobHashes.clear();
    _thumbBlobEpochs.clear();
    _originalBlobEpochs.clear();
    _photoFieldClocks.clear();
    _photoFieldUndo.clear();
    _heartClocks.clear();
    _hideClocks.clear();
    _trashClocks.clear();
    _trashBin.clear();
    _diaryById.clear();
    _pendingDiaryReceipts.clear();
    _diaryLayers.clear();
    _diaryHighlightClocks.clear();
    _diaryHighlightMemberSlots.clear();
    _pendingDiaryHighlights.clear();
    _pinNotes.clear();
    _pinNoteClocks.clear();
    _coTriageSessions.clear();
    _coTriageVoteClocks.clear();
    _bucketRecords.clear();
    _bucketNoteClocks.clear();
    _capsules.clear();
    _preservedUnknownOps.clear();
    _memberDevices.clear();
    _memberDeviceClocks.clear();
    _revokedDeviceClocks.clear();
    _seededMemberDeviceIds.clear();
    _recordedUnbindNotice = null;
    _unbindClock = null;
    _spaceMetaClock = null;
    _spaceMetaFieldClocks.clear();
    _memberDisplayNames.clear();
    _anniversariesSnapshot = const <Map<String, Object?>>[];
    _primaryAnniversaryDateSnapshot = null;
    _appliedOpOrder.clear();
    _appliedOpIds.clear();
    _watermarkHlc = null;
    _compactedOpCount = 0;
    _securityBlockedCount = 0;
    _markStateMutated();
  }

  // Single-record authorization must not copy the entire library for each hash.
  SyncPhotoRecord? photoForMedia(String id) => _photos[id];
  SharedAlbumMeta? albumForMedia(String id) => _albums[id];
  Iterable<SyncPhotoRecord> get mediaRecords => _photos.values;

  Map<String, SharedAlbumMeta> get albums =>
      Map<String, SharedAlbumMeta>.unmodifiable(_albums);

  Map<String, SyncPhotoRecord> get photos =>
      Map<String, SyncPhotoRecord>.unmodifiable(_photos);

  Map<String, SharedTrashEntry> get trashBin =>
      Map<String, SharedTrashEntry>.unmodifiable(_trashBin);

  Map<String, PhotoPinNote> get pinNotes =>
      Map<String, PhotoPinNote>.unmodifiable(_pinNotes);

  Map<String, CoTriageSession> get coTriageSessions =>
      Map<String, CoTriageSession>.unmodifiable(_coTriageSessions);

  Map<String, BucketDualPerspectiveRecord> get bucketRecords =>
      Map<String, BucketDualPerspectiveRecord>.unmodifiable(_bucketRecords);

  Map<String, RemoteTimeCapsuleNotice> get capsules =>
      Map<String, RemoteTimeCapsuleNotice>.unmodifiable(_capsules);

  Map<String, SyncOp> get preservedUnknownOps =>
      Map<String, SyncOp>.unmodifiable(_preservedUnknownOps);

  Map<String, List<SyncDevice>> get memberDevices =>
      Map<String, List<SyncDevice>>.unmodifiable(
        _memberDevices.map(
          (k, v) => MapEntry<String, List<SyncDevice>>(
            k,
            List<SyncDevice>.unmodifiable(v.values),
          ),
        ),
      );

  List<SyncDevice> devicesForMember(String memberId) {
    final map = _memberDevices[memberId];
    if (map == null || map.isEmpty) return const <SyncDevice>[];
    final list = map.values.toList()
      ..sort((a, b) {
        final byAdded = a.addedAtMs.compareTo(b.addedAtMs);
        if (byAdded != 0) return byAdded;
        return a.deviceId.compareTo(b.deviceId);
      });
    return List<SyncDevice>.unmodifiable(list);
  }

  /// 查询某设备是否已被永久吊销（跨成员或指定成员维度）。
  bool isDeviceRevoked(String deviceId, {String? memberId}) {
    final cleanDev = deviceId.trim();
    if (cleanDev.isEmpty) return false;
    final cleanMember = memberId?.trim();
    if (cleanMember != null && cleanMember.isNotEmpty) {
      return _revokedDeviceClocks[cleanMember]?.containsKey(cleanDev) == true;
    }
    for (final map in _revokedDeviceClocks.values) {
      if (map.containsKey(cleanDev)) return true;
    }
    return false;
  }

  /// 返回指定成员的永久吊销设备 ID 集合（用于冷启恢复与成员列表同步）。
  Set<String> revokedDeviceIdsForMember(String memberId) {
    final map = _revokedDeviceClocks[memberId.trim()];
    if (map == null || map.isEmpty) return const <String>{};
    return Set<String>.unmodifiable(map.keys);
  }

  /// 返回全空间已永久吊销的全部设备 ID 集合。
  Set<String> get allRevokedDeviceIds {
    if (_revokedDeviceClocks.isEmpty) return const <String>{};
    final all = <String>{};
    for (final map in _revokedDeviceClocks.values) {
      all.addAll(map.keys);
    }
    return Set<String>.unmodifiable(all);
  }

  /// 登记成员初始主设备或已知合法设备 ID，仅用于引擎侧单成员 5 设备上限精确计数，不污染双机规范化 CRDT 摘要。
  void seedMemberDevice(SyncDevice device) {
    final memberId = device.memberId.trim();
    final deviceId = device.deviceId.trim();
    if (memberId.isEmpty || deviceId.isEmpty) return;
    if (isDeviceRevoked(deviceId)) return;
    final seeded = _seededMemberDeviceIds.putIfAbsent(
      memberId,
      () => <String>{},
    );
    if (seeded.length < CoupleMember.maxDevicesPerMember) {
      seeded.add(deviceId);
    }
  }

  PartnerUnboundNotice? get recordedUnbindNotice => _recordedUnbindNotice;
  bool get hasRecordedSpaceUnbind => _recordedUnbindNotice != null;

  Set<String> get appliedOpIds => Set<String>.unmodifiable(_appliedOpIds);
  HlcTimestamp? get watermarkHlc => _watermarkHlc;
  int get totalProcessedOpCount => _compactedOpCount + _appliedOpIds.length;
  int get compactedOpCount => _compactedOpCount;
  int get securityBlockedCount => _securityBlockedCount;

  /// 解析经 `sha256` 去重归并后的规范照片 ID。
  String resolveCanonicalPhotoId(String photoId) {
    var current = photoId.trim();
    var guard = 0;
    while (_photoIdAliases.containsKey(current) && guard < 8) {
      final next = _photoIdAliases[current]!;
      if (next == current) break;
      current = next;
      guard += 1;
    }
    return current;
  }

  /// 查询某张照片（支持传别名 ID）当前缩略图媒体哈希的确认上传世代（缺省为 0）。
  int thumbBlobEpochFor(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    if (canonical.isEmpty) return 0;
    return _thumbBlobEpochs[canonical] ?? 0;
  }

  /// 查询某张照片（支持传别名 ID）当前原图媒体哈希的确认上传世代（缺省为 0）。
  int originalBlobEpochFor(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    if (canonical.isEmpty) return 0;
    return _originalBlobEpochs[canonical] ?? 0;
  }

  /// 查询某张照片（支持传别名 ID）已证实缺失并被墓碑化的缩略图哈希集合。
  Set<String> invalidatedThumbBlobHashesFor(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    if (canonical.isEmpty) return const <String>{};
    final set = _invalidatedThumbBlobHashes[canonical];
    if (set == null || set.isEmpty) return const <String>{};
    return Set<String>.unmodifiable(set);
  }

  /// 查询某张照片（支持传别名 ID）已证实缺失并被墓碑化的原图哈希集合。
  Set<String> invalidatedOriginalBlobHashesFor(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    if (canonical.isEmpty) return const <String>{};
    final set = _invalidatedOriginalBlobHashes[canonical];
    if (set == null || set.isEmpty) return const <String>{};
    return Set<String>.unmodifiable(set);
  }

  /// 查询某张照片当前已点亮双心的成员 ID 集合。
  /// 优先读 `_photos[canonical]?.likedByMemberIds`；若照片尚未入同步表
  /// （例如配对前既有本地照片或演示图），回退聚合 `_heartClocks[canonical]` 中 `slot.value == true` 的成员 ID，
  /// 与后续 `photoUpsert` 到达时的 `_recomputePhotoDerivedFlags` 100% 交换一致。
  Set<String> likedMemberIdsFor(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    if (canonical.isEmpty) return const <String>{};
    final photo = _photos[canonical];
    if (photo != null) {
      return photo.likedByMemberIds;
    }
    final slots = _heartClocks[canonical];
    if (slots == null || slots.isEmpty) return const <String>{};
    final liked = <String>{};
    for (final entry in slots.entries) {
      if (entry.value.value) {
        liked.add(entry.key);
      }
    }
    return Set<String>.unmodifiable(liked);
  }

  /// 获取某本相册在指定成员视角下的有序可见照片列表（按 FractionalIndex 升序）。
  List<SyncPhotoRecord> visiblePhotosInAlbum(
    String albumId, {
    required String viewerMemberId,
  }) {
    final list = _photos.values
        .where(
          (p) => p.albumId == albumId && p.isVisibleTo(viewerMemberId),
        )
        .toList();
    list.sort(CoupleSyncMergeEngine._comparePhotoOrder);
    return List<SyncPhotoRecord>.unmodifiable(list);
  }

  /// 获取某张照片的不可变交换日记与语音留声连播序列（全端一致顺序）。
  List<ExchangeDiaryEntry> diaryEntriesForPhoto(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    final entries = _diaryById.values
        .where((e) => resolveCanonicalPhotoId(e.photoId) == canonical)
        .toList();
    entries.sort((a, b) {
      final byTime = a.createdAtMs.compareTo(b.createdAtMs);
      if (byTime != 0) return byTime;
      return a.entryId.compareTo(b.entryId);
    });
    return List<ExchangeDiaryEntry>.unmodifiable(entries);
  }

  /// 按 `entryId` 精确查找单条双人交换日记。
  ExchangeDiaryEntry? diaryEntryById(String entryId) {
    final clean = entryId.trim();
    if (clean.isEmpty) return null;
    return _diaryById[clean];
  }

  Iterable<ExchangeDiaryEntry> widgetDeliveries({
    required String fromMemberId,
    required String viewerMemberId,
  }) sync* {
    for (final entry in _diaryById.values) {
      if (!entry.widgetDelivery ||
          entry.authorMemberId != fromMemberId ||
          _diaryLayers[entry.entryId] != SpaceIsolationLayer.shared) {
        continue;
      }
      final photo = _photos[resolveCanonicalPhotoId(entry.photoId)];
      if (photo == null ||
          photo.layer != SpaceIsolationLayer.shared ||
          !photo.isVisibleTo(viewerMemberId)) {
        continue;
      }
      final album = _albums[photo.albumId];
      if (album == null || album.layer != SpaceIsolationLayer.shared) continue;
      yield entry;
    }
  }

  ExchangeDiaryEntry? latestWidgetDelivery({
    required String fromMemberId,
    required String viewerMemberId,
  }) {
    ExchangeDiaryEntry? latest;
    for (final entry in widgetDeliveries(fromMemberId: fromMemberId, viewerMemberId: viewerMemberId)) {
      if (latest == null ||
          entry.createdAtMs > latest.createdAtMs ||
          (entry.createdAtMs == latest.createdAtMs &&
              entry.entryId.compareTo(latest.entryId) > 0)) {
        latest = entry;
      }
    }
    return latest;
  }

  /// 全量双人交换日记只读快照（供语音防误删白名单与按需同步扫描使用）。
  List<ExchangeDiaryEntry> get allDiaryEntries =>
      List<ExchangeDiaryEntry>.unmodifiable(_diaryById.values);

  String? findVoiceCipherSha256ByFileName(String voiceFileName) {
    final clean = voiceFileName.trim();
    if (clean.isEmpty) return null;
    for (final entry in _diaryById.values) {
      if (entry.voiceBlobHash == clean &&
          CoupleSyncMergeEngine._isValidSha256Hex64(entry.voiceCipherSha256)) {
        return entry.voiceCipherSha256;
      }
    }
    return null;
  }

  /// 查询某条交换日记记录的隔离层（不存在时返回 `null`）。
  SpaceIsolationLayer? diaryLayerById(String entryId) =>
      _diaryLayers[entryId.trim()];

  /// 查询某条交换日记当前已知的最新高亮 HLC（供出站 `updateExchangeDiaryHighlights` 携带 `baseHlc` 因果前驱）。
  HlcTimestamp? latestDiaryHighlightClock(String entryId) {
    final cleanId = entryId.trim();
    if (cleanId.isEmpty) return null;
    final fromMap = _diaryHighlightClocks[cleanId];
    if (fromMap != null) return fromMap;
    final raw = _diaryById[cleanId]?.highlightsHlcRaw ?? '';
    if (raw.isNotEmpty) {
      try {
        return HlcTimestamp.parse(raw);
      } catch (_) {
        DiagnosticLogService.instance.record(
          module: 'merge_engine',
          action: 'parse_hlc',
          code: 'malformed_hlc',
        );
      }
    }
    return null;
  }

  /// 获取某张照片的有效（未删除）角落微光批注列表。
  List<PhotoPinNote> pinNotesForPhoto(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    final notes = _pinNotes.values
        .where(
          (n) =>
              !n.isDeleted && resolveCanonicalPhotoId(n.photoId) == canonical,
        )
        .toList();
    notes.sort((a, b) {
      final byTime = a.createdAtMs.compareTo(b.createdAtMs);
      if (byTime != 0) return byTime;
      return a.noteId.compareTo(b.noteId);
    });
    return List<PhotoPinNote>.unmodifiable(notes);
  }

  /// 读取某张照片指定字段的 1 步可撤回前值快照。
  FieldUndoSnapshot? undoSnapshotFor(String photoId, String fieldName) {
    final canonical = resolveCanonicalPhotoId(photoId);
    return _photoFieldUndo[canonical]?[fieldName];
  }

  /// 预判某位成员尝试将 [photoId] 移入共同回收站时是否会被保护锁或策展人拦截。
  DeleteGuardDecision evaluateDeleteGuard({
    required String photoId,
    required String actorMemberId,
    bool confirmedByBoth = false,
    String? fallbackAlbumId,
  }) {
    final canonical = resolveCanonicalPhotoId(photoId);
    final photo = _photos[canonical];
    final effectiveAlbumId = (photo != null && photo.albumId.isNotEmpty)
        ? photo.albumId
        : (fallbackAlbumId?.trim() ?? '');
    if (effectiveAlbumId.isNotEmpty) {
      final albumMeta = _albums[effectiveAlbumId];
      if (albumMeta != null && !albumMeta.canMutateStructure(actorMemberId)) {
        return DeleteGuardDecision.blockedByCuratorGuard;
      }
    }
    if (photo == null) return DeleteGuardDecision.allowedSoftTrash;

    if (!confirmedByBoth) {
      if (protectMutualFavorites && photo.isMutualFavorite) {
        return DeleteGuardDecision.blockedByMutualFavoriteLock;
      }
      final partnerLiked = photo.likedByMemberIds.any(
        (id) => id != actorMemberId,
      );
      if (protectPartnerLiked && partnerLiked) {
        return DeleteGuardDecision.blockedByPartnerLikeLock;
      }
    }
    return DeleteGuardDecision.allowedSoftTrash;
  }

  /// 应用单条同步操作（含暗室/路径安全硬拦截、幂等去重与字段级 CRDT 合并）。
  ///
  /// 若 [throwOnSecurityViolation] 为 `true`，安全违规时直接抛 [SyncSecurityViolationException]。
  MergeApplyResult applyOp(
    SyncOp op, {
    bool throwOnSecurityViolation = true,
  }) {
    final sec = SyncSecurityGuard.validateOp(op);
    if (!sec.isAllowed) {
      _securityBlockedCount += 1;
      if (throwOnSecurityViolation) {
        throw SyncSecurityViolationException(
          code: sec.violationCode ?? 'security_violation',
          message: sec.reason ?? '同步操作未通过安全检查',
          offendingField: sec.offendingField ?? '',
        );
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        message: sec.reason ?? '安全拦截',
      );
    }

    if (op.opId.isNotEmpty && _appliedOpIds.contains(op.opId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.duplicateIgnored,
        canonicalEntityId: resolveCanonicalPhotoId(op.entityId),
      );
    }

    final result = _dispatchOp(op);

    if (op.opId.isNotEmpty) {
      _appliedOpIds.add(op.opId);
      _appliedOpOrder.add(op.opId);
    }
    if (_watermarkHlc == null || op.hlc > _watermarkHlc!) {
      _watermarkHlc = op.hlc;
    }
    if (result.didMutateState ||
        result.outcome == MergeApplyOutcome.unknownOpPreserved ||
        result.outcome == MergeApplyOutcome.blockedByFavoriteProtectionLock) {
      _markStateMutated();
    }

    return result;
  }

  /// 批量应用多条操作。
  List<MergeApplyResult> applyOps(
    Iterable<SyncOp> ops, {
    bool throwOnSecurityViolation = true,
  }) {
    final results = <MergeApplyResult>[];
    for (final op in ops) {
      results.add(
        applyOp(op, throwOnSecurityViolation: throwOnSecurityViolation),
      );
    }
    return List<MergeApplyResult>.unmodifiable(results);
  }

  /// 创建检查点压缩快照：折叠历史状态并仅保留最近 [keepRecentOpIdCount] 条防重放 ID。
  /// 当 [mutateInMemoryState] 为 `false` 时，仅裁剪导出快照中的去重列表，不破坏内存态热去重集合。
  SyncCheckpoint createCheckpoint({
    required String spaceId,
    required int nowMs,
    String? checkpointId,
    int keepRecentOpIdCount = 256,
    bool mutateInMemoryState = true,
  }) {
    final watermark =
        _watermarkHlc ??
        HlcTimestamp(physicalMs: nowMs, logicalCounter: 0, deviceId: 'compact');

    final keptIds = _appliedOpOrder.length <= keepRecentOpIdCount
        ? List<String>.from(_appliedOpOrder)
        : _appliedOpOrder.sublist(
            _appliedOpOrder.length - keepRecentOpIdCount,
          );

    final compactedTotal =
        _compactedOpCount + (_appliedOpOrder.length - keptIds.length);
    if (mutateInMemoryState) {
      _compactedOpCount = compactedTotal;
      _appliedOpOrder
        ..clear()
        ..addAll(keptIds);
      _appliedOpIds
        ..clear()
        ..addAll(keptIds);
    }

    return SyncCheckpoint(
      checkpointId: checkpointId ?? 'chk_${nowMs}_$compactedTotal',
      spaceId: spaceId,
      createdAtMs: nowMs,
      watermarkHlc: watermark,
      compactedOpCount: compactedTotal,
      recentAppliedOpIds: List<String>.unmodifiable(keptIds),
      stateSnapshot: exportSnapshot(),
    );
  }

  /// 从检查点压缩快照完整恢复引擎状态（零数据丢失，旧包重放仍被防重放集拦截）。
  void restoreFromCheckpoint(SyncCheckpoint checkpoint) {
    importSnapshot(checkpoint.stateSnapshot);
    _watermarkHlc = checkpoint.watermarkHlc;
    _compactedOpCount = checkpoint.compactedOpCount;
    _appliedOpOrder
      ..clear()
      ..addAll(checkpoint.recentAppliedOpIds);
    _appliedOpIds
      ..clear()
      ..addAll(checkpoint.recentAppliedOpIds);
  }

  /// 计算当前引擎全量业务状态的确定性 256-bit 规范化指纹。
  ///
  /// 任意两台设备在乱序/重投同步结束后比较本指纹相等，即证明 100% 比特级收敛。
  String computeDeterministicDigest() {
    if (_cachedDigestRevision == _stateRevision && _cachedDigest.isNotEmpty) {
      return _cachedDigest;
    }
    final canonical = _buildCanonicalStateMap(includeInternalClocks: false);
    _cachedDigest = SyncCryptoHelper.digestHex(jsonEncode(canonical));
    _cachedDigestRevision = _stateRevision;
    return _cachedDigest;
  }

  /// 导出包含内部 CRDT 时钟与防重放元信息的全量状态快照（供检查点压缩持久化）。
  Map<String, Object?> exportSnapshot() =>
      _buildCanonicalStateMap(includeInternalClocks: true);

  /// 导出面向对端的安全过滤 CRDT 状态检查点（含墓碑与时钟，绝不泄露私享/未揭晓惊喜/暗室路径）。
  ///
  /// - [isSameMemberDevice] 为 `false`（伴侣）时，彻底剥离 `_hideClocks` 与照片 `hiddenByMemberIds`；
  /// - [isSameMemberDevice] 为 `true`（同成员多设备）时，仅导出归属 [myMemberId] 的隐藏槽位。
  Map<String, Object?> exportFilteredSnapshotForPeer({
    required bool isSameMemberDevice,
    required String myMemberId,
  }) {
    final cleanMy = myMemberId.trim();

    Map<String, dynamic> sortedMap<T>(
      Map<String, T> source,
      dynamic Function(T value) encode,
    ) {
      final keys = source.keys.toList()..sort();
      return <String, dynamic>{for (final k in keys) k: encode(source[k] as T)};
    }

    // 1. 相册：仅放行 layer == shared && !isSealedSurprise 且通过安全审计的相册。
    final filteredAlbums = <String, SharedAlbumMeta>{};
    for (final entry in _albums.entries) {
      final meta = entry.value;
      if (meta.layer != SpaceIsolationLayer.shared || meta.isSealedSurprise) {
        continue;
      }
      if (!CoupleSyncMergeEngine._isSafeAlbumMeta(meta)) continue;
      filteredAlbums[entry.key] = meta;
    }
    final allowedAlbumIds = filteredAlbums.keys.toSet();

    bool isAlbumAllowed(String albumId) {
      final clean = albumId.trim();
      if (clean.isEmpty) return false;
      if (_albums.containsKey(clean)) {
        return allowedAlbumIds.contains(clean);
      }
      return CoupleSyncMergeEngine._isSafeText(clean, 'albumId');
    }

    // 2. 照片：导出归属放行相册且 layer == shared 的全部照片（含 isTrashed == true 墓碑）。
    final filteredPhotos = <String, Map<String, dynamic>>{};
    final allowedPhotoIds = <String>{};
    for (final entry in _photos.entries) {
      final photo = entry.value;
      if (photo.layer != SpaceIsolationLayer.shared) continue;
      if (!isAlbumAllowed(photo.albumId)) continue;
      if (!CoupleSyncMergeEngine._isSafePhotoRecord(photo)) continue;
      allowedPhotoIds.add(entry.key);
      final sanitizedHidden =
          (isSameMemberDevice &&
              cleanMy.isNotEmpty &&
              photo.hiddenByMemberIds.contains(cleanMy))
          ? <String>{cleanMy}
          : const <String>{};
      filteredPhotos[entry.key] = photo
          .copyWith(hiddenByMemberIds: sanitizedHidden)
          .toJson();
    }

    final filteredAlbumClocks = <String, HlcTimestamp>{
      for (final id in allowedAlbumIds)
        if (_albumClocks.containsKey(id)) id: _albumClocks[id]!,
    };
    final filteredAlbumRevealClocks = <String, HlcTimestamp>{
      for (final id in allowedAlbumIds)
        if (_albumRevealClocks.containsKey(id)) id: _albumRevealClocks[id]!,
    };

    final filteredPhotoOriginClocks = <String, HlcTimestamp>{
      for (final id in allowedPhotoIds)
        if (_photoOriginClocks.containsKey(id)) id: _photoOriginClocks[id]!,
    };
    final filteredPhotoFieldClocks = <String, Map<String, HlcTimestamp>>{
      for (final id in allowedPhotoIds)
        if (_photoFieldClocks.containsKey(id)) id: _photoFieldClocks[id]!,
    };
    final filteredThumbBlobEpochs = <String, int>{
      for (final id in allowedPhotoIds)
        if ((_thumbBlobEpochs[id] ?? 0) > 0) id: _thumbBlobEpochs[id]!,
    };
    final filteredOriginalBlobEpochs = <String, int>{
      for (final id in allowedPhotoIds)
        if ((_originalBlobEpochs[id] ?? 0) > 0) id: _originalBlobEpochs[id]!,
    };
    final filteredInvalidatedThumbBlobHashes = <String, List<String>>{};
    for (final id in allowedPhotoIds) {
      final rawSet = _invalidatedThumbBlobHashes[id];
      if (rawSet == null || rawSet.isEmpty) continue;
      final safeHashes = <String>[
        for (final h in rawSet)
          if (h.trim().isNotEmpty &&
              CoupleSyncMergeEngine._isSafeText(h.trim(), 'photo.invalidatedThumbBlobHash'))
            h.trim(),
      ]..sort();
      if (safeHashes.isNotEmpty) {
        filteredInvalidatedThumbBlobHashes[id] = safeHashes;
      }
    }
    final filteredInvalidatedOriginalBlobHashes = <String, List<String>>{};
    for (final id in allowedPhotoIds) {
      final rawSet = _invalidatedOriginalBlobHashes[id];
      if (rawSet == null || rawSet.isEmpty) continue;
      final safeHashes = <String>[
        for (final h in rawSet)
          if (h.trim().isNotEmpty &&
              CoupleSyncMergeEngine._isSafeText(h.trim(), 'photo.invalidatedOriginalBlobHash'))
            h.trim(),
      ]..sort();
      if (safeHashes.isNotEmpty) {
        filteredInvalidatedOriginalBlobHashes[id] = safeHashes;
      }
    }
    final filteredPhotoIdAliases = <String, String>{};
    for (final entry in _photoIdAliases.entries) {
      final resolved = resolveCanonicalPhotoId(entry.value);
      if (!allowedPhotoIds.contains(resolved)) continue;
      if (!CoupleSyncMergeEngine._isSafeText(entry.key, 'photoIdAlias.key') ||
          !CoupleSyncMergeEngine._isSafeText(entry.value, 'photoIdAlias.value')) {
        continue;
      }
      filteredPhotoIdAliases[entry.key] = entry.value;
    }

    // 3. 软删除时钟与回收站墓碑（含乱序先到但尚未有照片记录的安全墓碑）。
    final filteredTrashClocks = <String, _TrashClockSlot>{};
    for (final entry in _trashClocks.entries) {
      final pid = entry.key;
      final slot = entry.value;
      if (!CoupleSyncMergeEngine._isSafeText(pid, 'trash.photoId') ||
          !CoupleSyncMergeEngine._isSafeText(slot.reason, 'trash.reason')) {
        continue;
      }
      if (allowedPhotoIds.contains(pid)) {
        filteredTrashClocks[pid] = slot;
        continue;
      }
      if (_photos.containsKey(pid)) continue;
      final binEntry = _trashBin[pid];
      if (binEntry != null &&
          binEntry.albumId.isNotEmpty &&
          !isAlbumAllowed(binEntry.albumId)) {
        continue;
      }
      filteredTrashClocks[pid] = slot;
    }

    final filteredTrashBin = <String, SharedTrashEntry>{};
    for (final entry in _trashBin.entries) {
      final pid = entry.key;
      final item = entry.value;
      if (!CoupleSyncMergeEngine._isSafeText(pid, 'trash.photoId') ||
          !CoupleSyncMergeEngine._isSafeText(item.reason, 'trash.reason')) {
        continue;
      }
      if (allowedPhotoIds.contains(pid) ||
          (!_photos.containsKey(pid) &&
              (item.albumId.isEmpty || isAlbumAllowed(item.albumId)))) {
        filteredTrashBin[pid] = item;
      }
    }

    // 4. 双心点赞与仅我隐藏：_hideClocks 对伴侣彻底剥离为空。
    final filteredHeartClocks = <String, Map<String, _LwwBoolSlot>>{
      for (final id in allowedPhotoIds)
        if (_heartClocks.containsKey(id)) id: _heartClocks[id]!,
    };
    final filteredHideClocks = <String, Map<String, _LwwBoolSlot>>{};
    if (isSameMemberDevice && cleanMy.isNotEmpty) {
      for (final id in allowedPhotoIds) {
        final mySlot = _hideClocks[id]?[cleanMy];
        if (mySlot != null) {
          filteredHideClocks[id] = <String, _LwwBoolSlot>{cleanMy: mySlot};
        }
      }
    }

    // 5. 交换日记、回执与莫兰迪高亮：仅导出 shared 层且归属放行照片/相册的安全条目。
    final filteredDiaryById = <String, ExchangeDiaryEntry>{};
    final allowedDiaryIds = <String>{};
    for (final entry in _diaryById.entries) {
      final entryId = entry.key;
      final diary = entry.value;
      final layer = _diaryLayers[entryId];
      if (layer != null && layer != SpaceIsolationLayer.shared) continue;
      if (!CoupleSyncMergeEngine._isSafeDiaryEntry(diary)) continue;
      if (diary.photoId.isNotEmpty) {
        final canonicalPhotoId = resolveCanonicalPhotoId(diary.photoId);
        if (_photos.containsKey(canonicalPhotoId) &&
            !allowedPhotoIds.contains(canonicalPhotoId)) {
          continue;
        }
      }
      filteredDiaryById[entryId] = diary;
      allowedDiaryIds.add(entryId);
    }

    final filteredPendingReceipts = <String, _PendingDiaryReceipts>{};
    for (final entry in _pendingDiaryReceipts.entries) {
      final entryId = entry.key;
      if (!CoupleSyncMergeEngine._isSafeText(entryId, 'diary.entryId')) continue;
      final layer = _diaryLayers[entryId];
      if (layer != null && layer != SpaceIsolationLayer.shared) continue;
      if (_diaryById.containsKey(entryId) && !allowedDiaryIds.contains(entryId)) {
        continue;
      }
      filteredPendingReceipts[entryId] = entry.value;
    }

    final filteredPendingHighlights = <String, _PendingDiaryHighlightSlot>{};
    for (final entry in _pendingDiaryHighlights.entries) {
      final entryId = entry.key;
      if (!CoupleSyncMergeEngine._isSafeText(entryId, 'diary.entryId')) continue;
      final layer = _diaryLayers[entryId];
      if (layer != null && layer != SpaceIsolationLayer.shared) continue;
      if (_diaryById.containsKey(entryId) && !allowedDiaryIds.contains(entryId)) {
        continue;
      }
      filteredPendingHighlights[entryId] = entry.value;
    }

    final filteredDiaryLayers = <String, SpaceIsolationLayer>{
      for (final id in allowedDiaryIds) id: SpaceIsolationLayer.shared,
      for (final id in filteredPendingReceipts.keys)
        if (_diaryLayers[id] == SpaceIsolationLayer.shared)
          id: SpaceIsolationLayer.shared,
      for (final id in filteredPendingHighlights.keys)
        if (_diaryLayers[id] == SpaceIsolationLayer.shared)
          id: SpaceIsolationLayer.shared,
    };

    final filteredDiaryHighlightClocks = <String, HlcTimestamp>{
      for (final entry in _diaryHighlightClocks.entries)
        if (allowedDiaryIds.contains(entry.key) ||
            filteredPendingHighlights.containsKey(entry.key))
          entry.key: entry.value,
    };

    final filteredDiaryHighlightMemberSlots =
        <String, Map<String, _DiaryMemberHighlightSlot>>{
          for (final id in allowedDiaryIds)
            if (_diaryHighlightMemberSlots.containsKey(id))
              id: _diaryHighlightMemberSlots[id]!,
        };

    // 6. 角落图钉（保留 isDeleted == true 墓碑）。
    final filteredPinNotes = <String, PhotoPinNote>{};
    for (final entry in _pinNotes.entries) {
      final note = entry.value;
      final cp = resolveCanonicalPhotoId(note.photoId);
      if (!allowedPhotoIds.contains(cp)) continue;
      if (!CoupleSyncMergeEngine._isSafePinNote(note)) continue;
      filteredPinNotes[entry.key] = note;
    }
    final filteredPinNoteClocks = <String, HlcTimestamp>{
      for (final id in filteredPinNotes.keys)
        if (_pinNoteClocks.containsKey(id)) id: _pinNoteClocks[id]!,
    };

    // 7. 百事志双视角感言。
    final filteredBucketRecords = <String, BucketDualPerspectiveRecord>{};
    final filteredBucketNoteClocks = <String, Map<String, HlcTimestamp>>{};
    for (final entry in _bucketRecords.entries) {
      final bucketId = entry.key;
      final rec = entry.value;
      if (!CoupleSyncMergeEngine._isSafeText(bucketId, 'bucket.id')) continue;
      final safeNotes = <String, BucketMemberNote>{};
      for (final ne in rec.notesByMember.entries) {
        if (!CoupleSyncMergeEngine._isSafeText(ne.key, 'bucket.memberId') ||
            !CoupleSyncMergeEngine._isSafeText(ne.value.note, 'bucket.note') ||
            !CoupleSyncMergeEngine._isSafeText(ne.value.moodTag, 'bucket.moodTag')) {
          continue;
        }
        safeNotes[ne.key] = ne.value;
      }
      final safeLinked = <String>{};
      for (final pid in rec.linkedPhotoIds) {
        final cp = resolveCanonicalPhotoId(pid);
        if (!CoupleSyncMergeEngine._isSafeText(cp, 'bucket.linkedPhotoId')) continue;
        if (_photos.containsKey(cp) && !allowedPhotoIds.contains(cp)) continue;
        safeLinked.add(cp);
      }
      filteredBucketRecords[bucketId] = BucketDualPerspectiveRecord(
        bucketItemId: rec.bucketItemId,
        completedByMemberIds: rec.completedByMemberIds,
        completedAtMs: rec.completedAtMs,
        notesByMember: Map<String, BucketMemberNote>.unmodifiable(safeNotes),
        linkedPhotoIds: Set<String>.unmodifiable(safeLinked),
      );
      final clocks = _bucketNoteClocks[bucketId];
      if (clocks != null && clocks.isNotEmpty) {
        filteredBucketNoteClocks[bucketId] = clocks;
      }
    }

    // 8. 远程时间胶囊（保持密文与拆封态，不解密明文）。
    final filteredCapsules = <String, RemoteTimeCapsuleNotice>{};
    for (final entry in _capsules.entries) {
      if (CoupleSyncMergeEngine._isSafeCapsule(entry.value)) {
        filteredCapsules[entry.key] = entry.value;
      }
    }

    // 9. 背靠背默契挑图会话。
    final filteredCoTriageSessions = <String, CoTriageSession>{};
    final filteredCoTriageVoteClocks = <String, Map<String, HlcTimestamp>>{};
    for (final entry in _coTriageSessions.entries) {
      final sid = entry.key;
      final session = entry.value;
      if (session.albumId.isNotEmpty && !isAlbumAllowed(session.albumId)) {
        continue;
      }
      if (!CoupleSyncMergeEngine._isSafeCoTriageSession(session)) continue;
      final safePhotoIds = <String>[];
      final safePhotoSet = <String>{};
      for (final pid in session.photoIds) {
        final cp = resolveCanonicalPhotoId(pid);
        if (_photos.containsKey(cp) && !allowedPhotoIds.contains(cp)) continue;
        if (safePhotoSet.add(cp)) safePhotoIds.add(cp);
      }
      final safeVotes = <String, Map<String, CoTriageVote>>{};
      for (final ve in session.votes.entries) {
        final cp = resolveCanonicalPhotoId(ve.key);
        if (_photos.containsKey(cp) && !allowedPhotoIds.contains(cp)) continue;
        safeVotes[cp] = Map<String, CoTriageVote>.from(ve.value);
      }
      filteredCoTriageSessions[sid] = session.copyWith(
        photoIds: safePhotoIds,
        votes: safeVotes,
      );
      final rawVoteClocks = _coTriageVoteClocks[sid];
      if (rawVoteClocks != null && rawVoteClocks.isNotEmpty) {
        final keptClocks = <String, HlcTimestamp>{};
        for (final vc in rawVoteClocks.entries) {
          final sep = vc.key.indexOf('|');
          if (sep <= 0) continue;
          final cp = resolveCanonicalPhotoId(vc.key.substring(0, sep));
          if (_photos.containsKey(cp) && !allowedPhotoIds.contains(cp)) continue;
          keptClocks[vc.key] = vc.value;
        }
        if (keptClocks.isNotEmpty) {
          filteredCoTriageVoteClocks[sid] = keptClocks;
        }
      }
    }

    // 10. 成员设备与永久吊销墓碑。
    final filteredMemberDevices = <String, Map<String, SyncDevice>>{};
    for (final entry in _memberDevices.entries) {
      if (!CoupleSyncMergeEngine._isSafeText(entry.key, 'memberId')) continue;
      final inner = <String, SyncDevice>{};
      for (final de in entry.value.entries) {
        if (CoupleSyncMergeEngine._isSafeSyncDevice(de.value)) {
          inner[de.key] = de.value;
        }
      }
      if (inner.isNotEmpty) {
        filteredMemberDevices[entry.key] = inner;
      }
    }
    final filteredMemberDeviceClocks = <String, Map<String, HlcTimestamp>>{};
    for (final entry in _memberDeviceClocks.entries) {
      if (!CoupleSyncMergeEngine._isSafeText(entry.key, 'memberId')) continue;
      final inner = <String, HlcTimestamp>{};
      for (final de in entry.value.entries) {
        if (CoupleSyncMergeEngine._isSafeText(de.key, 'deviceId')) {
          inner[de.key] = de.value;
        }
      }
      if (inner.isNotEmpty) {
        filteredMemberDeviceClocks[entry.key] = inner;
      }
    }
    final filteredRevokedDeviceClocks = <String, Map<String, HlcTimestamp>>{};
    for (final entry in _revokedDeviceClocks.entries) {
      if (!CoupleSyncMergeEngine._isSafeText(entry.key, 'memberId')) continue;
      final inner = <String, HlcTimestamp>{};
      for (final de in entry.value.entries) {
        if (CoupleSyncMergeEngine._isSafeText(de.key, 'deviceId')) {
          inner[de.key] = de.value;
        }
      }
      if (inner.isNotEmpty) {
        filteredRevokedDeviceClocks[entry.key] = inner;
      }
    }

    // 11. 成员昵称、空间元信息时钟与纪念日快照。
    final filteredMemberDisplayNames = <String, String>{};
    for (final entry in _memberDisplayNames.entries) {
      if (CoupleSyncMergeEngine._isSafeText(entry.key, 'memberId') &&
          CoupleSyncMergeEngine._isSafeText(entry.value, 'memberDisplayName')) {
        filteredMemberDisplayNames[entry.key] = entry.value;
      }
    }
    final filteredAnniversaries = <Map<String, Object?>>[
      for (final item in _anniversariesSnapshot)
        if (CoupleSyncMergeEngine._isSafeJsonObject(item, 'anniversary'))
          Map<String, Object?>.from(item),
    ];
    final safePrimaryAnniv =
        _primaryAnniversaryDateSnapshot != null &&
            CoupleSyncMergeEngine._isSafeText(
              _primaryAnniversaryDateSnapshot!,
              'primaryAnniversaryDate',
            )
        ? _primaryAnniversaryDateSnapshot
        : null;

    return <String, Object?>{
      'filteredSchemaVersion': 1,
      'albums': sortedMap(filteredAlbums, (v) => v.toJson()),
      'albumClocks': sortedMap(filteredAlbumClocks, (v) => v.toJson()),
      'albumRevealClocks': sortedMap(
        filteredAlbumRevealClocks,
        (v) => v.toJson(),
      ),
      'photos': sortedMap(filteredPhotos, (v) => v),
      'photoIdAliases': sortedMap(filteredPhotoIdAliases, (v) => v),
      'photoOriginClocks': sortedMap(
        filteredPhotoOriginClocks,
        (v) => v.toJson(),
      ),
      'photoFieldClocks': sortedMap(
        filteredPhotoFieldClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      if (filteredThumbBlobEpochs.isNotEmpty)
        'thumbBlobEpochs': sortedMap(filteredThumbBlobEpochs, (v) => v),
      if (filteredOriginalBlobEpochs.isNotEmpty)
        'originalBlobEpochs': sortedMap(filteredOriginalBlobEpochs, (v) => v),
      if (filteredInvalidatedThumbBlobHashes.isNotEmpty)
        'invalidatedThumbBlobHashes': sortedMap(
          filteredInvalidatedThumbBlobHashes,
          (v) => v,
        ),
      if (filteredInvalidatedOriginalBlobHashes.isNotEmpty)
        'invalidatedOriginalBlobHashes': sortedMap(
          filteredInvalidatedOriginalBlobHashes,
          (v) => v,
        ),
      'heartClocks': sortedMap(
        filteredHeartClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      'hideClocks': sortedMap(
        filteredHideClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      'trashClocks': sortedMap(filteredTrashClocks, (v) => v.toJson()),
      'trashBin': sortedMap(filteredTrashBin, (v) => v.toJson()),
      'diaryById': sortedMap(filteredDiaryById, (v) => v.toJson()),
      'diaryLayers': sortedMap(filteredDiaryLayers, (v) => v.storageValue),
      'diaryHighlightClocks': sortedMap(
        filteredDiaryHighlightClocks,
        (v) => v.toJson(),
      ),
      'diaryHighlightMemberSlots': sortedMap(
        filteredDiaryHighlightMemberSlots,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      'pendingDiaryReceipts': sortedMap(
        filteredPendingReceipts,
        (v) => v.toJson(),
      ),
      'pendingDiaryHighlights': sortedMap(
        filteredPendingHighlights,
        (v) => v.toJson(),
      ),
      'pinNotes': sortedMap(filteredPinNotes, (v) => v.toJson()),
      'pinNoteClocks': sortedMap(filteredPinNoteClocks, (v) => v.toJson()),
      'bucketRecords': sortedMap(filteredBucketRecords, (v) => v.toJson()),
      'bucketNoteClocks': sortedMap(
        filteredBucketNoteClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      'capsules': sortedMap(filteredCapsules, (v) => v.toJson()),
      'coTriageSessions': sortedMap(
        filteredCoTriageSessions,
        (v) => v.toJson(),
      ),
      'coTriageVoteClocks': sortedMap(
        filteredCoTriageVoteClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      'memberDevices': sortedMap(
        filteredMemberDevices,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      'memberDeviceClocks': sortedMap(
        filteredMemberDeviceClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      'revokedDeviceClocks': sortedMap(
        filteredRevokedDeviceClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      ),
      'memberDisplayNames': sortedMap(filteredMemberDisplayNames, (v) => v),
      'spaceMetaFieldClocks': sortedMap(
        _spaceMetaFieldClocks,
        (v) => v.toJson(),
      ),
      if (_spaceMetaClock != null) 'spaceMetaClock': _spaceMetaClock!.toJson(),
      if (filteredAnniversaries.isNotEmpty)
        'anniversariesSnapshot': filteredAnniversaries,
      'primaryAnniversaryDateSnapshot': ?safePrimaryAnniv,
    };
  }

  /// R-02 (B-08)：当本机系统时钟曾异常调快至未来后恢复真实时间，将所有超越 [maxAllowedPhysicalMs] 的
  /// 被污染字段时钟回落重锚为低基线（`physicalMs = 1`，保留 `logicalCounter`/`deviceId` 相对序），
  /// 使正常时间端的实时编辑在重连后能够确定性覆盖并达成双端最终收敛，而漂移阈值内的正常时钟完全不受影响。
  int rebasePoisonedFutureClocks({required int maxAllowedPhysicalMs}) {
    var rebased = 0;
    HlcTimestamp maybeRebase(HlcTimestamp ts) {
      if (ts.physicalMs <= maxAllowedPhysicalMs) return ts;
      rebased += 1;
      return HlcTimestamp(
        physicalMs: 1,
        logicalCounter: ts.logicalCounter,
        deviceId: ts.deviceId,
      );
    }

    void rebaseFlatMap(Map<String, HlcTimestamp> map) {
      for (final k in map.keys.toList(growable: false)) {
        final cur = map[k]!;
        final next = maybeRebase(cur);
        if (!identical(cur, next)) map[k] = next;
      }
    }

    void rebaseNestedMap(Map<String, Map<String, HlcTimestamp>> outer) {
      for (final inner in outer.values) {
        rebaseFlatMap(inner);
      }
    }

    rebaseFlatMap(_albumClocks);
    rebaseFlatMap(_albumRevealClocks);
    rebaseFlatMap(_photoOriginClocks);
    rebaseNestedMap(_photoFieldClocks);
    for (final inner in _heartClocks.values) {
      for (final slot in inner.values) {
        slot.hlc = maybeRebase(slot.hlc);
      }
    }
    for (final inner in _hideClocks.values) {
      for (final slot in inner.values) {
        slot.hlc = maybeRebase(slot.hlc);
      }
    }
    for (final slot in _trashClocks.values) {
      slot.hlc = maybeRebase(slot.hlc);
    }
    rebaseFlatMap(_diaryHighlightClocks);
    for (final inner in _diaryHighlightMemberSlots.values) {
      for (final k in inner.keys.toList(growable: false)) {
        final slot = inner[k]!;
        final nextHlc = maybeRebase(slot.hlc);
        final nextBase = slot.baseHlc != null ? maybeRebase(slot.baseHlc!) : null;
        if (!identical(nextHlc, slot.hlc) || !identical(nextBase, slot.baseHlc)) {
          inner[k] = _DiaryMemberHighlightSlot(
            memberId: slot.memberId,
            spans: slot.spans,
            hlc: nextHlc,
            baseHlc: nextBase,
          );
        }
      }
    }
    for (final k in _pendingDiaryHighlights.keys.toList(growable: false)) {
      final pending = _pendingDiaryHighlights[k]!;
      var slotChanged = false;
      final nextSlots = <String, _DiaryMemberHighlightSlot>{};
      for (final entry in pending.memberSlots.entries) {
        final s = entry.value;
        final nextHlc = maybeRebase(s.hlc);
        final nextBase = s.baseHlc != null ? maybeRebase(s.baseHlc!) : null;
        if (!identical(nextHlc, s.hlc) || !identical(nextBase, s.baseHlc)) {
          slotChanged = true;
          nextSlots[entry.key] = _DiaryMemberHighlightSlot(
            memberId: s.memberId,
            spans: s.spans,
            hlc: nextHlc,
            baseHlc: nextBase,
          );
        } else {
          nextSlots[entry.key] = s;
        }
      }
      final nextLatest = maybeRebase(pending.latestHlc);
      if (slotChanged || !identical(nextLatest, pending.latestHlc)) {
        _pendingDiaryHighlights[k] = _PendingDiaryHighlightSlot(
          memberSlots: nextSlots,
          latestHlc: nextLatest,
        );
      }
    }
    rebaseFlatMap(_pinNoteClocks);
    rebaseNestedMap(_coTriageVoteClocks);
    rebaseNestedMap(_bucketNoteClocks);
    rebaseFlatMap(_spaceMetaFieldClocks);
    if (_spaceMetaClock != null) {
      _spaceMetaClock = maybeRebase(_spaceMetaClock!);
    }
    if (_watermarkHlc != null) {
      _watermarkHlc = maybeRebase(_watermarkHlc!);
    }
    if (rebased > 0) {
      _appliedOpIds.clear();
      _markStateMutated();
    }
    return rebased;
  }
}
