part of '../couple_library_bridge.dart';

extension CoupleLibraryBridgePart01 on CoupleLibraryBridge {

  /// 双人同步实时进度通知器（供配对页、同步中心与状态胶囊直接订阅）。
  ValueListenable<CoupleSyncProgress> get syncProgressListenable =>
      _syncProgressNotifier;

  bool isVoiceUploadPending(String voiceFileName) =>
      _pendingVoiceUploadFileNames.contains(voiceFileName.trim());

  Map<String, dynamic> _exportBridgeState() {
    return <String, dynamic>{
      'frozenUnboundSpaceId': _frozenUnboundSpaceId,
      'freezeAlbumsWhenLoaded': _freezeAlbumsWhenLoaded,
      'explicitAfterFreeze': _explicitAfterFreeze.toList(),
      'albumLayers': <String, String>{
        for (final entry in _albumLayers.entries)
          entry.key: entry.value.storageValue,
      },
      'explicitPersonalAlbumIds': _explicitPersonalAlbumIds.toList(
        growable: false,
      ),
      if (_unbindFrozenAlbumIds.isNotEmpty)
        'unbindFrozenAlbumIds': _unbindFrozenAlbumIds.toList(growable: false),
      'hiddenForMePhotoIds': _hiddenForMePhotoIds.toList(growable: false),
      'appliedRemoteDiaryIds': _appliedRemoteDiaryIds.toList(growable: false),
      'photoTimeLabelBackfillVersion': 1,
      if (_backfilledSpaceIds.isNotEmpty)
        'backfilledSpaceIds': _backfilledSpaceIds.toList(growable: false),
      if (_lastPairedSpaceId.isNotEmpty)
        'lastPairedSpaceId': _lastPairedSpaceId,
      if (_voiceCipherShaByFileName.isNotEmpty)
        'voiceCipherShaByFileName': Map<String, String>.from(
          _voiceCipherShaByFileName,
        ),
      if (_pendingVoiceUploadFileNames.isNotEmpty)
        'pendingVoiceUploadFileNames': _pendingVoiceUploadFileNames.toList(
          growable: false,
        ),
      if (_photoMediaUploads.isNotEmpty)
        'photoMediaUploads': <String, dynamic>{
          for (final entry in _photoMediaUploads.entries)
            entry.key: entry.value.toJson(),
        },
    };
  }

  void _importBridgeState(Map<String, dynamic> data) {
    _frozenUnboundSpaceId = data['frozenUnboundSpaceId'] as String? ?? '';
    _freezeAlbumsWhenLoaded = data['freezeAlbumsWhenLoaded'] == true;
    _explicitAfterFreeze
      ..clear()
      ..addAll(
        (data['explicitAfterFreeze'] as List? ?? const []).whereType<String>(),
      );
    final rawLayers = data['albumLayers'];
    if (rawLayers is Map) {
      _albumLayers.clear();
      for (final entry in rawLayers.entries) {
        final albumId = entry.key.toString().trim();
        if (albumId.isEmpty || CoupleLibraryBridge._isUnsafeText(albumId)) continue;
        _albumLayers[albumId] = SpaceIsolationLayer.fromStorage(
          entry.value?.toString(),
        );
      }
    }
    final hasExplicitField = data.containsKey('explicitPersonalAlbumIds');
    final rawExplicitPersonal = data['explicitPersonalAlbumIds'];
    _explicitPersonalAlbumIds.clear();
    if (rawExplicitPersonal is List) {
      _explicitPersonalAlbumIds.addAll(
        rawExplicitPersonal
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty && !CoupleLibraryBridge._isUnsafeText(s)),
      );
    }
    final rawUnbindFrozen = data['unbindFrozenAlbumIds'];
    _unbindFrozenAlbumIds.clear();
    if (rawUnbindFrozen is List) {
      _unbindFrozenAlbumIds.addAll(
        rawUnbindFrozen
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty && !CoupleLibraryBridge._isUnsafeText(s)),
      );
    }
    // 兼容历史老版本：若旧快照缺少 explicitPersonalAlbumIds / unbindFrozenAlbumIds 字段，
    // 且全库记录都被旧解绑逻辑写死为 personal 且当前处于已解绑/未配对态，记为迁移自愈候选。
    _legacyImportedUnbindFrozenCandidate =
        !hasExplicitField &&
        _unbindFrozenAlbumIds.isEmpty &&
        _albumLayers.isNotEmpty &&
        _albumLayers.values.every((l) => l == SpaceIsolationLayer.personal) &&
        !coupleSpaceStore.isPaired;
    final rawHidden = data['hiddenForMePhotoIds'];
    if (rawHidden is List) {
      _hiddenForMePhotoIds
        ..clear()
        ..addAll(
          rawHidden
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty && !CoupleLibraryBridge._isUnsafeText(s)),
        );
    }
    final rawAppliedDiaries = data['appliedRemoteDiaryIds'];
    if (rawAppliedDiaries is List) {
      _appliedRemoteDiaryIds
        ..clear()
        ..addAll(
          rawAppliedDiaries
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty),
        );
    }
    final rawBackfilled = data['backfilledSpaceIds'];
    _backfilledSpaceIds.clear();
    if (rawBackfilled is List && data['photoTimeLabelBackfillVersion'] == 1) {
      _backfilledSpaceIds.addAll(
        rawBackfilled
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty && !CoupleLibraryBridge._isUnsafeText(s)),
      );
    }
    final rawVoiceCipherMap = data['voiceCipherShaByFileName'];
    if (rawVoiceCipherMap is Map) {
      _voiceCipherShaByFileName.clear();
      for (final entry in rawVoiceCipherMap.entries) {
        final fileName = entry.key.toString().trim();
        final cipherSha = entry.value?.toString().trim().toLowerCase() ?? '';
        if (!VoiceNoteAttachment.isValidFileName(fileName) ||
            CoupleLibraryBridge._isUnsafeText(fileName) ||
            !LanAddressGuard.isValidBlobHash(cipherSha)) {
          continue;
        }
        _voiceCipherShaByFileName[fileName] = cipherSha;
        _voiceFileNameByBlobHash[CoupleLibraryBridge.voiceRemoteBlobHashForFileName(fileName)] =
            fileName;
        _voiceFileNameByBlobHash[cipherSha] = fileName;
      }
    }
    final rawPendingVoices = data['pendingVoiceUploadFileNames'];
    if (rawPendingVoices is List) {
      _pendingVoiceUploadFileNames
        ..clear()
        ..addAll(
          rawPendingVoices
              .whereType<String>()
              .map((s) => s.trim())
              .where(
                (s) =>
                    VoiceNoteAttachment.isValidFileName(s) && !CoupleLibraryBridge._isUnsafeText(s),
              ),
        );
    }
    _photoMediaUploads.clear();
    _clearAllPendingEncryptedPhotoBlobs();
    _autoHealRequestedHashes.clear();
    final rawPhotoMediaUploads = data['photoMediaUploads'];
    if (rawPhotoMediaUploads is Map) {
      for (final entry in rawPhotoMediaUploads.entries) {
        final parsed = _PhotoTierUploadState.tryFromJson(entry.value);
        if (parsed == null) continue;
        if (CoupleLibraryBridge._isUnsafeText(parsed.spaceId) ||
            CoupleLibraryBridge._isUnsafeText(parsed.photoId) ||
            CoupleLibraryBridge._isUnsafeText(parsed.albumId) ||
            CoupleLibraryBridge._isUnsafeText(parsed.confirmedHash) ||
            CoupleLibraryBridge._isUnsafeText(parsed.pendingCipherHash) ||
            CoupleLibraryBridge._isUnsafeText(parsed.failedPublishedHash)) {
          continue;
        }
        final normalizedKey = CoupleLibraryBridge._photoMediaUploadKey(
          parsed.spaceId,
          parsed.photoId,
          parsed.tier,
        );
        _photoMediaUploads[normalizedKey] = parsed;
      }
    }
    final rawLastPairedSpaceId =
        (data['lastPairedSpaceId'] as String?)?.trim() ?? '';
    if (rawLastPairedSpaceId.isNotEmpty &&
        !CoupleLibraryBridge._isUnsafeText(rawLastPairedSpaceId)) {
      _lastPairedSpaceId = rawLastPairedSpaceId;
    } else if (coupleSpaceStore.isPaired) {
      // R3-P1-APP-02: 兼容老快照缺失 lastPairedSpaceId 字段，直接锚定当前已配对空间，
      // 严防升级冷启或未跑完初次补推时被误判为换空间而清空待传语音队列与日记去重集。
      final curSpaceId = coupleSpaceStore.space.spaceId.trim();
      if (curSpaceId.isNotEmpty && !curSpaceId.startsWith('solo_')) {
        _lastPairedSpaceId = curSpaceId;
      }
    }
  }

  /// 离线整库备份恢复后清空桥接内存集合，防止旧空间隔离层残留污染恢复后的图库。
  void resetForBackupRestore() {
    _albumLayers.clear();
    _frozenUnboundSpaceId = '';
    _freezeAlbumsWhenLoaded = false;
    _explicitAfterFreeze.clear();
    _explicitPersonalAlbumIds.clear();
    _unbindFrozenAlbumIds.clear();
    _legacyImportedUnbindFrozenCandidate = false;
    _lastPairedSpaceId = '';
    _appliedRemoteDiaryIds.clear();
    _hiddenForMePhotoIds.clear();
    _inFlightBlobDownloads.clear();
    _inFlightPhotoBlobDownloads.clear();
    _inFlightShaBackfillKeys.clear();
    _pendingConfirmedTrashIds.clear();
    _backfilledSpaceIds.clear();
    _photoMediaUploads.clear();
    _clearAllPendingEncryptedPhotoBlobs();
    _autoHealRequestedHashes.clear();
    _pendingVoiceUploadFileNames.clear();
    _uploadedVoiceBlobKeys.clear();
    _pendingEncryptedVoiceBlobs.clear();
    _voiceCipherShaByFileName.clear();
    _voiceFileNameByBlobHash.clear();
    _lastSyncedCoupleNamesKey = '';
    if (!_disposed) {
      _syncProgressNotifier.value = const CoupleSyncProgress();
    }
  }

  void _onLibraryStoreChanged() {
    _freezeEndedSpaceAlbums();
    if (_disposed || !coupleSpaceStore.isPaired) return;
    if (libraryStore.isLoaded &&
        !_backfilledSpaceIds.contains(coupleSpaceStore.space.spaceId)) {
      unawaited(triggerInitialBackfillIfNeeded());
    }
  }

  Future<bool> _persistRemoteProjections() async {
    if (!coupleSpaceStore.enableDiskPersistence) return true;
    if (_disposed ||
        libraryStore.isStorageFrozen ||
        (interactionStore?.isStorageFrozen ?? false) ||
        (ritualsStore?.isStorageFrozen ?? false)) {
      return false;
    }
    try {
      await libraryStore.flushChanges();
      await interactionStore?.flush();
      await ritualsStore?.flushChanges();
      return !_disposed &&
          !libraryStore.isStorageFrozen &&
          !libraryStore.hasUnpersistedChanges &&
          !(interactionStore?.isStorageFrozen ?? false) &&
          !(interactionStore?.hasUnpersistedChanges ?? false) &&
          !(ritualsStore?.isStorageFrozen ?? false) &&
          !(ritualsStore?.hasUnpersistedChanges ?? false);
    } catch (_) {
      return false;
    }
  }

  void _handleStoreRequestedBackfill() {
    if (_disposed || !coupleSpaceStore.isPaired) return;
    unawaited(triggerInitialBackfillIfNeeded());
  }

  Future<void> _handleStoreAttachVoiceNote({
    required String albumId,
    required String photoId,
    required String voiceFileName,
    required int durationMs,
    required List<double> waveformBars,
    required int recordedAtMs,
    String? authorLabel,
  }) {
    if (_disposed) return Future<void>.value();
    return attachVoiceNoteAndSync(
      albumId: albumId,
      photoId: photoId,
      voiceNote: VoiceNoteAttachment(
        voiceFileName: voiceFileName,
        durationMs: durationMs,
        waveformBars: VoiceNoteAttachment.normalizeWaveform(waveformBars),
        recordedAtMs: recordedAtMs,
        authorLabel: authorLabel ?? '',
      ),
    );
  }

  /// 配对生效或主动触发时，扫描公开相册（自动跳过个人私享/暗室/回收站），
  /// 为缺失 `sha256` 的本地照片补算真实哈希并写回，幂等入队 `albumMetaUpdate` + `photoUpsert`
  /// 并分批推送 256px WebP 缩略图（Wi-Fi 全量模式同步推送原图）。
  Future<void> triggerInitialBackfillIfNeeded({bool force = false}) {
    if (_disposed || !coupleSpaceStore.isPaired) {
      return Future<void>.value();
    }
    final existing = _backfillInFlight;
    if (existing != null) return existing;
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return Future<void>.value();

    final hasPendingMediaUpload =
        _isTransportReadyForMediaUpload(coupleSpaceStore.activeTransport) &&
        _hasUnpushedPublicMedia();
    if (!force &&
        _backfilledSpaceIds.contains(spaceId) &&
        !hasPendingMediaUpload) {
      return Future<void>.value();
    }
    if (libraryStore.albums.isEmpty && !libraryStore.isLoaded) {
      return Future<void>.value();
    }

    final future = _runInitialBackfill(spaceId: spaceId, force: force);
    _backfillInFlight = future;
    return future.whenComplete(() {
      if (identical(_backfillInFlight, future)) {
        _backfillInFlight = null;
      }
    });
  }

  String _canonicalPhotoIdForMedia(String photoId) {
    final clean = photoId.trim();
    if (clean.isEmpty) return '';
    final resolved = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      clean,
    );
    return resolved.isNotEmpty ? resolved : clean;
  }

  bool _isTransportReadyForMediaUpload(CoupleSyncTransport? transport) {
    if (transport == null) return false;
    if (transport is LanRealtimeTransport) {
      return coupleSpaceStore.hasLiveConnectedPeer;
    }
    return transport.connectionState.isReadyForTransfer;
  }

  List<SyncBlobTier> _eligiblePhotoMediaTiersForPolicy(
    SyncBandwidthPolicy policy,
  ) {
    switch (policy) {
      case SyncBandwidthPolicy.metadataOnly:
        return const <SyncBlobTier>[];
      case SyncBandwidthPolicy.fastSaver:
        return const <SyncBlobTier>[SyncBlobTier.thumbnail];
      case SyncBandwidthPolicy.wifiFullMirror:
        return const <SyncBlobTier>[
          SyncBlobTier.thumbnail,
          SyncBlobTier.original,
        ];
    }
  }

  _PhotoTierUploadState? _lookupPhotoTierState({
    required String spaceId,
    required String photoId,
    required SyncBlobTier tier,
  }) {
    final canonicalId = _canonicalPhotoIdForMedia(photoId);
    if (canonicalId.isNotEmpty) {
      final hit =
          _photoMediaUploads[CoupleLibraryBridge._photoMediaUploadKey(spaceId, canonicalId, tier)];
      if (hit != null) return hit;
    }
    final clean = photoId.trim();
    if (clean.isNotEmpty && clean != canonicalId) {
      return _photoMediaUploads[CoupleLibraryBridge._photoMediaUploadKey(spaceId, clean, tier)];
    }
    return null;
  }

  bool _isTierConfirmedUploaded({
    required String spaceId,
    required String photoId,
    required SyncBlobTier tier,
    required String transportKind,
    required String expectedLogicalKey,
  }) {
    final state = _lookupPhotoTierState(
      spaceId: spaceId,
      photoId: photoId,
      tier: tier,
    );
    if (state == null || !state.isUploaded) return false;
    if (state.transportKind != transportKind) return false;
    final repositoryId = coupleSpaceStore.activeSyncRepositoryId;
    if (repositoryId == null || state.repositoryId != repositoryId) {
      return false;
    }
    if (state.failedPublishedHash.isNotEmpty) return false;
    if (state.confirmedHash.isEmpty) return false;

    final canonicalId = _canonicalPhotoIdForMedia(photoId);
    if (transportKind == SyncTransportKind.cloud.storageValue) {
      if (!LanAddressGuard.isValidBlobHash(state.confirmedHash)) return false;
      final invalidated = tier == SyncBlobTier.original
          ? coupleSpaceStore.mergeEngine.invalidatedOriginalBlobHashesFor(
              canonicalId,
            )
          : coupleSpaceStore.mergeEngine.invalidatedThumbBlobHashesFor(
              canonicalId,
            );
      if (invalidated.contains(state.confirmedHash)) return false;
      final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
      if (record != null) {
        final published = tier == SyncBlobTier.original
            ? record.originalBlobHash.trim().toLowerCase()
            : record.thumbBlobHash.trim().toLowerCase();
        if (published.isEmpty || invalidated.contains(published)) {
          return false;
        }
      }
      return true;
    }

    if (expectedLogicalKey.isNotEmpty &&
        state.confirmedHash != expectedLogicalKey) {
      return false;
    }
    return true;
  }

  bool _hasUnpushedPublicMedia() {
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final tiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (tiers.isEmpty) return false;
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null) return false;
    final transportKind = transport.kind.storageValue;

    for (final state in _photoMediaUploads.values) {
      if (state.spaceId != spaceId || !state.isPending) continue;
      if (!tiers.contains(state.tier)) continue;
      if (_isPhotoTransferStillAuthorized(
        spaceId: spaceId,
        albumId: state.albumId,
        photoId: state.photoId,
        transport: transport,
        purgeOnFailure: false,
      )) {
        return true;
      }
    }

    for (final album in libraryStore.albums) {
      final layer = layerForAlbum(album.albumId);
      if (layer != SpaceIsolationLayer.shared) continue;
      for (final photo in album.photos) {
        if (!_isSafePhotoForSync(photo)) continue;
        final path = photo.assetPath.trim();
        if (path.isEmpty ||
            path.startsWith(PhotoImageProviders.syncBlobScheme)) {
          continue;
        }
        if (!_isPhotoTransferStillAuthorized(
          spaceId: spaceId,
          albumId: album.albumId,
          photoId: photo.id,
          transport: transport,
          purgeOnFailure: false,
        )) {
          continue;
        }
        final logicalKey = CoupleLibraryBridge._thumbBlobTrackingKey(photo.sha256 ?? '', photo.id);
        for (final tier in tiers) {
          if (!_isTierConfirmedUploaded(
            spaceId: spaceId,
            photoId: photo.id,
            tier: tier,
            transportKind: transportKind,
            expectedLogicalKey: logicalKey,
          )) {
            return true;
          }
        }
      }
    }
    return false;
  }

  Future<void> _runInitialBackfill({
    required String spaceId,
    required bool force,
  }) async {
    if (_disposed || !coupleSpaceStore.isPaired) return;
    if (coupleSpaceStore.space.spaceId != spaceId) return;

    final eligibleAlbums = <AlbumModel>[];
    final workItems =
        <({AlbumModel album, SpaceIsolationLayer layer, PhotoItem photo})>[];

    for (final album in libraryStore.albums) {
      if (CoupleLibraryBridge._isUnsafeText(album.albumId) || CoupleLibraryBridge._isUnsafeText(album.title)) {
        _blockedVaultMutationCount += 1;
        continue;
      }
      final layer = layerForAlbum(album.albumId);
      if (layer == SpaceIsolationLayer.personal) continue;
      eligibleAlbums.add(album);
      for (final photo in album.photos) {
        if (!_isSafePhotoForSync(photo)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        workItems.add((album: album, layer: layer, photo: photo));
      }
    }

    if (eligibleAlbums.isEmpty) {
      _backfilledSpaceIds.add(spaceId);
      coupleSpaceStore.requestPersist();
      _emitSyncProgress(
        const CoupleSyncProgress(
          syncedCount: 0,
          totalCount: 0,
          isSyncing: false,
          statusText: '相册整理完成',
        ),
      );
      return;
    }

    final totalCount = workItems.length;
    var syncedCount = 0;
    final hasLiveTransport =
        coupleSpaceStore.activeTransport != null &&
        (coupleSpaceStore.hasLiveConnectedPeer ||
            coupleSpaceStore.activeTransport!.kind ==
                SyncTransportKind.webdav ||
            coupleSpaceStore.activeTransport!.kind == SyncTransportKind.cloud ||
            coupleSpaceStore.activeTransport!.kind == SyncTransportKind.mock);
    _emitSyncProgress(
      CoupleSyncProgress(
        syncedCount: 0,
        totalCount: totalCount,
        isSyncing: true,
        statusText: totalCount > 0 ? '正在整理 0 / $totalCount 张' : '正在整理待同步记录…',
      ),
    );

    try {
      for (final album in eligibleAlbums) {
        if (_disposed ||
            !coupleSpaceStore.isPaired ||
            coupleSpaceStore.space.spaceId != spaceId) {
          return;
        }
        final layer = layerForAlbum(album.albumId);
        final existingMeta = coupleSpaceStore.mergeEngine.albums[album.albumId];
        final expectedMode =
            existingMeta?.collabMode ??
            (layer == SpaceIsolationLayer.surpriseDraft
                ? AlbumCollabMode.surpriseBox
                : AlbumCollabMode.equal);
        final expectedCurator = existingMeta?.curatorMemberId.isNotEmpty == true
            ? existingMeta!.curatorMemberId
            : coupleSpaceStore.myMemberId;
        final needsAlbumMetaUpdate =
            existingMeta == null ||
            existingMeta.title != album.title ||
            existingMeta.layer != layer ||
            existingMeta.collabMode != expectedMode ||
            existingMeta.curatorMemberId != expectedCurator;
        if (needsAlbumMetaUpdate) {
          await coupleSpaceStore.configureAlbumCollab(
            albumId: album.albumId,
            title: album.title,
            mode: expectedMode,
            layer: layer,
            curatorMemberId: expectedCurator,
          );
        }
      }

      final blobUploadBatch = <Future<void>>[];
      for (final item in workItems) {
        if (_disposed ||
            !coupleSpaceStore.isPaired ||
            coupleSpaceStore.space.spaceId != spaceId) {
          return;
        }
        final photo = item.photo;
        final resolvedSha = await _resolveAndBackfillPhotoSha256(
          albumId: item.album.albumId,
          photo: photo,
        );
        if (!_isCurrentSpace(spaceId)) return;
        if (layerForAlbum(item.album.albumId) != item.layer) continue;
        final effectivePhoto =
            (resolvedSha.isNotEmpty &&
                resolvedSha != (photo.sha256 ?? '').trim().toLowerCase())
            ? photo.copyWith(sha256: resolvedSha)
            : photo;

        final canonicalId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(effectivePhoto.id);
        final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
        final effectiveSha = resolvedSha.isNotEmpty
            ? resolvedSha
            : (effectivePhoto.sha256?.trim().toLowerCase() ?? '');
        final existingSha = existingRecord?.sha256.trim().toLowerCase() ?? '';
        final sourceTimeLabel = CoupleLibraryBridge._sourcePhotoTimeLabel(effectivePhoto);
        final needsUpsert =
            existingRecord == null ||
            existingRecord.albumId != item.album.albumId ||
            existingRecord.layer != item.layer ||
            (effectiveSha.isNotEmpty && existingSha != effectiveSha) ||
            existingRecord.caption != effectivePhoto.caption ||
            existingRecord.location != effectivePhoto.location ||
            existingRecord.dateLabel != effectivePhoto.dateLabel ||
            (sourceTimeLabel.isNotEmpty && existingRecord.timeLabel.isEmpty) ||
            existingRecord.weatherTag != effectivePhoto.weatherTag;

        final blobKey = CoupleLibraryBridge._thumbBlobTrackingKey(resolvedSha, effectivePhoto.id);
        final activeTransport = coupleSpaceStore.activeTransport;
        final isCloudTransport =
            activeTransport != null &&
            activeTransport.kind == SyncTransportKind.cloud;
        final policy = coupleSpaceStore.space.bandwidthPolicy;
        final eligibleTiers = _eligiblePhotoMediaTiersForPolicy(policy);
        final hasLocalSource =
            effectivePhoto.assetPath.trim().isNotEmpty &&
            !effectivePhoto.assetPath.trim().startsWith(
              PhotoImageProviders.syncBlobScheme,
            );

        if (isCloudTransport && item.layer == SpaceIsolationLayer.shared) {
          final needsCloudMedia =
              hasLocalSource &&
              eligibleTiers.any(
                (tier) =>
                    force ||
                    !_isTierConfirmedUploaded(
                      spaceId: spaceId,
                      photoId: effectivePhoto.id,
                      tier: tier,
                      transportKind: SyncTransportKind.cloud.storageValue,
                      expectedLogicalKey: blobKey,
                    ),
              );
          if (needsUpsert || needsCloudMedia) {
            final cloudOutcome = needsCloudMedia
                ? await _uploadConfirmedCloudBlobsForPhoto(
                    effectivePhoto,
                    blobKey,
                    spaceId: spaceId,
                    albumId: item.album.albumId,
                    forceReupload: force,
                  )
                : _preserveExistingHealthyCloudHashes(canonicalId);
            if (!_isCurrentSpace(spaceId)) return;
            if (cloudOutcome.abortedByPolicyOrVisibility ||
                layerForAlbum(item.album.albumId) != item.layer) {
              continue;
            }
            if (needsUpsert || cloudOutcome.hasConfirmedHashUpdate) {
              await coupleSpaceStore.addPhoto(
                photoId: effectivePhoto.id,
                albumId: item.album.albumId,
                sha256: resolvedSha.isNotEmpty
                    ? resolvedSha
                    : (effectivePhoto.sha256 ?? ''),
                caption: effectivePhoto.caption,
                location: effectivePhoto.location,
                dateLabel: effectivePhoto.dateLabel,
                timeLabel: sourceTimeLabel,
                weatherTag: effectivePhoto.weatherTag,
                orderKey: existingRecord?.orderKey,
                takenAtMs: effectivePhoto.effectiveTakenAtMs,
                thumbBlobHash: cloudOutcome.thumbBlobHash,
                originalBlobHash: cloudOutcome.originalBlobHash,
                thumbBlobEpoch: cloudOutcome.thumbBlobEpoch,
                originalBlobEpoch: cloudOutcome.originalBlobEpoch,
                replacesThumbBlobHashes: cloudOutcome.replacesThumbBlobHashes,
                replacesOriginalBlobHashes:
                    cloudOutcome.replacesOriginalBlobHashes,
                fileSizeBytes: effectivePhoto.fileSizeBytes ?? 0,
                layerOverride: item.layer,
              );
            }
          }
        } else {
          if (needsUpsert) {
            final preservedCloud = _preserveExistingHealthyCloudHashes(
              canonicalId,
            );
            if (!_isCurrentSpace(spaceId)) return;
            if (layerForAlbum(item.album.albumId) != item.layer) continue;
            await coupleSpaceStore.addPhoto(
              photoId: effectivePhoto.id,
              albumId: item.album.albumId,
              sha256: resolvedSha.isNotEmpty
                  ? resolvedSha
                  : (effectivePhoto.sha256 ?? ''),
              caption: effectivePhoto.caption,
              location: effectivePhoto.location,
              dateLabel: effectivePhoto.dateLabel,
              timeLabel: sourceTimeLabel,
              weatherTag: effectivePhoto.weatherTag,
              orderKey: existingRecord?.orderKey,
              takenAtMs: effectivePhoto.effectiveTakenAtMs,
              thumbBlobHash: preservedCloud.thumbBlobHash,
              originalBlobHash: preservedCloud.originalBlobHash,
              thumbBlobEpoch: preservedCloud.thumbBlobEpoch,
              originalBlobEpoch: preservedCloud.originalBlobEpoch,
              fileSizeBytes: effectivePhoto.fileSizeBytes ?? 0,
              layerOverride: item.layer,
            );
          }

          if (item.layer == SpaceIsolationLayer.shared &&
              blobKey.isNotEmpty &&
              hasLocalSource) {
            if (activeTransport != null && eligibleTiers.isNotEmpty) {
              final transportKind = activeTransport.kind.storageValue;
              final needsUpload =
                  force ||
                  eligibleTiers.any(
                    (tier) => !_isTierConfirmedUploaded(
                      spaceId: spaceId,
                      photoId: effectivePhoto.id,
                      tier: tier,
                      transportKind: transportKind,
                      expectedLogicalKey: blobKey,
                    ),
                  );
              if (needsUpload) {
                blobUploadBatch.add(
                  _uploadPhotoMediaBlobsIfEligible(
                    effectivePhoto,
                    blobKey,
                    spaceId: spaceId,
                    albumId: item.album.albumId,
                    forceReupload: force,
                  ).then((_) {}),
                );
                if (blobUploadBatch.length >= 4) {
                  await Future.wait<void>(blobUploadBatch);
                  blobUploadBatch.clear();
                }
              }
            } else if (activeTransport == null) {
              _registerPendingPhotoMediaTiersIfEligible(
                spaceId: spaceId,
                albumId: item.album.albumId,
                photo: effectivePhoto,
              );
            }
          }
        }

        syncedCount += 1;
        _emitSyncProgress(
          CoupleSyncProgress(
            syncedCount: syncedCount,
            totalCount: totalCount,
            isSyncing: true,
            statusText: '正在整理 $syncedCount / $totalCount 张',
          ),
          touchedPhotoId: effectivePhoto.id,
        );
      }

      if (blobUploadBatch.isNotEmpty) {
        await Future.wait<void>(blobUploadBatch);
        blobUploadBatch.clear();
      }

      if (!_isCurrentSpace(spaceId)) return;
      if (hasLiveTransport) {
        await _backfillPendingSharedVoiceBlobs(scanAllSharedVoices: true);
      }
      if (!_isCurrentSpace(spaceId)) return;

      _backfilledSpaceIds.add(spaceId);
      coupleSpaceStore.requestPersist();
      if (coupleSpaceStore.activeTransport != null) {
        unawaited(
          coupleSpaceStore.syncNow().catchError((Object _) {
            return const CoupleSyncRunSummary(executed: false);
          }),
        );
      }
      final pendingAtEnd = coupleSpaceStore.pendingOfflineOpCount;
      _emitSyncProgress(
        CoupleSyncProgress(
          syncedCount: totalCount,
          totalCount: totalCount,
          isSyncing: false,
          statusText: pendingAtEnd > 0 ? '已整理 $pendingAtEnd 项待同步' : '相册整理完成',
        ),
      );
    } catch (_) {
      _emitSyncProgress(
        CoupleSyncProgress(
          syncedCount: syncedCount,
          totalCount: totalCount,
          isSyncing: false,
          statusText: syncedCount > 0 ? '已整理 $syncedCount / $totalCount 张' : '',
        ),
      );
    }
  }

  void _emitSyncProgress(
    CoupleSyncProgress progress, {
    String? touchedPhotoId,
  }) {
    if (_disposed) return;
    _syncProgressNotifier.value = progress;
    coupleSpaceStore.updateSyncTransferProgress(
      syncing: progress.isSyncing,
      pendingCount: coupleSpaceStore.pendingOfflineOpCount,
      completedCount: progress.syncedCount,
      totalCount: progress.totalCount,
      touchedPhotoId: touchedPhotoId,
    );
  }

  Future<String> _resolveAndBackfillPhotoSha256({
    required String albumId,
    required PhotoItem photo,
  }) async {
    if (_disposed) return '';
    final existing = photo.sha256?.trim().toLowerCase() ?? '';
    if (LanAddressGuard.isValidBlobHash(existing)) {
      return existing;
    }
    final cleanPath = photo.assetPath.trim();
    if (cleanPath.isEmpty ||
        cleanPath.startsWith(PhotoImageProviders.syncBlobScheme) ||
        CoupleLibraryBridge._isVaultPath(cleanPath)) {
      return '';
    }
    try {
      Uint8List? bytes;
      if (cleanPath.startsWith('assets/')) {
        try {
          final data = await rootBundle.load(cleanPath);
          bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
        } catch (_) {
          bytes = null;
        }
      } else {
        final file = File(cleanPath);
        if (await file.exists()) {
          final len = await file.length();
          if (len > 0 && len <= CoupleLibraryBridge._maxBackfillHashFileBytes) {
            bytes = await file.readAsBytes();
          }
        }
      }
      if (_disposed) return '';
      if (bytes != null && bytes.isNotEmpty) {
        final computed = bytes.length > CoupleLibraryBridge._isolateHashThresholdBytes
            ? await compute(_computeSha256BytesHexIsolate, bytes)
            : SyncCryptoHelper.sha256BytesHex(bytes);
        if (_disposed) return '';
        if (LanAddressGuard.isValidBlobHash(computed)) {
          libraryStore.backfillPhotoSha256(
            albumId: albumId,
            photoId: photo.id,
            sha256: computed,
          );
          return computed;
        }
      }
    } catch (_) {
      // 无法读取本地文件时保持原状
    }
    return '';
  }

  /// 将磁盘 SHA-256 补算与加密媒体 Blob 上传完全解耦于 `_outboundTaskQueue`：
  /// 既避免真机大文件读盘阻塞删照/点红心等轻量元数据同步，也杜绝 FakeAsync 下挂死 `flushPendingBridgeTasks()`。
  void _scheduleBackgroundSha256BackfillAndUpload({
    required String albumId,
    required PhotoItem photo,
    required SpaceIsolationLayer layer,
    bool allowMediaUpload = true,
  }) {
    if (_disposed || !isSyncActive) return;
    if (!_isSafePhotoForSync(photo)) return;
    final existing = photo.sha256?.trim().toLowerCase() ?? '';
    final cleanPath = photo.assetPath.trim();
    final needsBackfill =
        !LanAddressGuard.isValidBlobHash(existing) &&
        cleanPath.isNotEmpty &&
        !cleanPath.startsWith(PhotoImageProviders.syncBlobScheme) &&
        !CoupleLibraryBridge._isVaultPath(cleanPath);
    final needsMediaUpload =
        allowMediaUpload &&
        layer == SpaceIsolationLayer.shared &&
        coupleSpaceStore.activeTransport != null &&
        coupleSpaceStore.activeTransport!.kind != SyncTransportKind.cloud;
    if (!needsBackfill && !needsMediaUpload) return;

    final taskKey = '$albumId:${photo.id}';
    if (!_inFlightShaBackfillKeys.add(taskKey)) return;
    unawaited(
      _runBackgroundSha256BackfillAndUpload(
        albumId: albumId,
        photo: photo,
        layer: layer,
        needsBackfill: needsBackfill,
        needsMediaUpload: needsMediaUpload,
      ).whenComplete(() {
        _inFlightShaBackfillKeys.remove(taskKey);
      }),
    );
  }

  Future<void> _runBackgroundSha256BackfillAndUpload({
    required String albumId,
    required PhotoItem photo,
    required SpaceIsolationLayer layer,
    required bool needsBackfill,
    required bool needsMediaUpload,
  }) async {
    final spaceId = coupleSpaceStore.space.spaceId;
    if (_disposed || !isSyncActive) return;
    var resolvedSha = photo.sha256?.trim().toLowerCase() ?? '';
    if (needsBackfill) {
      final computed = await _resolveAndBackfillPhotoSha256(
        albumId: albumId,
        photo: photo,
      );
      if (!_isCurrentSpace(spaceId) || layerForAlbum(albumId) != layer) return;
      if (computed.isNotEmpty) {
        resolvedSha = computed;
      }
    }

    // 确认照片仍存活于目标相册且未被软删入共同回收站，防止并发删图竞态复活。
    final currentAlbum = libraryStore.albumById(albumId);
    PhotoItem? currentPhoto;
    if (currentAlbum != null) {
      for (final p in currentAlbum.photos) {
        if (p.id == photo.id) {
          currentPhoto = p;
          break;
        }
      }
    }
    if (currentPhoto == null) return;
    final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      currentPhoto.id,
    );
    final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
    if (existingRecord != null && existingRecord.isTrashed) return;

    final currentLayer = layerForAlbum(albumId);
    if (currentLayer == SpaceIsolationLayer.personal) return;

    if (needsBackfill &&
        LanAddressGuard.isValidBlobHash(resolvedSha) &&
        (existingRecord == null ||
            existingRecord.sha256.trim().toLowerCase() != resolvedSha)) {
      final preservedCloud = _preserveExistingHealthyCloudHashes(canonicalId);
      await coupleSpaceStore.addPhoto(
        photoId: currentPhoto.id,
        albumId: albumId,
        sha256: resolvedSha,
        caption: currentPhoto.caption,
        location: currentPhoto.location,
        dateLabel: currentPhoto.dateLabel,
        timeLabel: CoupleLibraryBridge._sourcePhotoTimeLabel(currentPhoto),
        weatherTag: currentPhoto.weatherTag,
        takenAtMs: currentPhoto.effectiveTakenAtMs,
        thumbBlobHash: preservedCloud.thumbBlobHash,
        originalBlobHash: preservedCloud.originalBlobHash,
        thumbBlobEpoch: preservedCloud.thumbBlobEpoch,
        originalBlobEpoch: preservedCloud.originalBlobEpoch,
        fileSizeBytes: currentPhoto.fileSizeBytes ?? 0,
        layerOverride: currentLayer,
      );
    }

    if (needsMediaUpload &&
        !_disposed &&
        isSyncActive &&
        currentLayer == SpaceIsolationLayer.shared) {
      final activeTransport = coupleSpaceStore.activeTransport;
      final blobKey = CoupleLibraryBridge._thumbBlobTrackingKey(resolvedSha, currentPhoto.id);
      if (activeTransport != null &&
          activeTransport.kind != SyncTransportKind.cloud &&
          blobKey.isNotEmpty) {
        await _uploadPhotoMediaBlobsIfEligible(
          currentPhoto,
          blobKey,
          spaceId: spaceId,
          albumId: albumId,
        );
      } else if (activeTransport != null &&
          activeTransport.kind == SyncTransportKind.cloud) {
        unawaited(retryPendingPhotoMediaUploads(scanMissingShared: false));
      }
    }
  }

  void _onCoupleSpaceChanged() {
    _freezeEndedSpaceAlbums();
    if (_disposed) return;
    final active = coupleSpaceStore.activeTransport;
    if (!identical(active, _attachedTransportRef)) {
      if (_attachedTransportRef is LanRealtimeTransport) {
        (_attachedTransportRef as LanRealtimeTransport).onBlobUploadProgress =
            null;
      }
      unawaited(_lanBlobSub?.cancel());
      _lanBlobSub = null;
      _attachedTransportRef = active;
      _mediaRetryTimer?.cancel();
      _mediaRetryTimer = null;
      _mediaRetryAttempts = 0;
      _uploadedVoiceBlobKeys.clear();
      if (active is LanRealtimeTransport) {
        active.onResolveLocalEncryptedBlob = _resolveLocalEncryptedBlobForPeer;
        active.onBlobUploadProgress = _handleTransportBlobUploadProgress;
        _lanBlobSub = active.inboundBlobs.listen((packet) {
          unawaited(_persistInboundEncryptedBlob(packet));
        });
      }
    }
    _syncTransferQueueConnectionBanner();
    if (coupleSpaceStore.isPaired) {
      final spaceId = coupleSpaceStore.space.spaceId.trim();
      var restoredFromUnbindFreeze = false;
      if (spaceId.isNotEmpty &&
          !spaceId.startsWith('solo_') &&
          _lastPairedSpaceId != spaceId) {
        // R3-P1-APP-02: 仅当存在明确不同的旧 _lastPairedSpaceId（真正切换新空间）
        // 或明确从解绑冻结态重配（_unbindFrozenAlbumIds / _legacyImportedUnbindFrozenCandidate）时才清缓存，
        // 杜绝同空间升级冷启/未完成首轮补推时误清待传语音队列与远端日记去重集。
        final bool switchedFromAnotherSpace =
            _lastPairedSpaceId.isNotEmpty && _lastPairedSpaceId != spaceId;
        final bool restoringFromUnbindFreeze =
            _unbindFrozenAlbumIds.isNotEmpty ||
            _legacyImportedUnbindFrozenCandidate;
        _lastPairedSpaceId = spaceId;
        if (switchedFromAnotherSpace || restoringFromUnbindFreeze) {
          // P1-APP-05: 新空间采用全新主密钥，彻底清空旧空间缩略图/语音上传队列、旧密文缓存与远端日记去重集。
          _clearSpaceScopedVoiceAndDiaryCaches();
          // Retained albums stay personal until the user explicitly shares them.
          _unbindFrozenAlbumIds.clear();
          _legacyImportedUnbindFrozenCandidate = false;
          coupleSpaceStore.requestPersist();
        }
      }
      if (spaceId.isNotEmpty &&
          (restoredFromUnbindFreeze ||
              !_backfilledSpaceIds.contains(spaceId)) &&
          (libraryStore.isLoaded || libraryStore.albums.isNotEmpty)) {
        unawaited(
          triggerInitialBackfillIfNeeded(force: restoredFromUnbindFreeze),
        );
      } else {
        if (active != null && _isTransportReadyForMediaUpload(active)) {
          unawaited(
            _backfillPendingSharedVoiceBlobs(scanAllSharedVoices: true),
          );
        }
        if (_pendingVoiceUploadFileNames.isNotEmpty &&
            active != null &&
            (active is! LanRealtimeTransport ||
                coupleSpaceStore.hasLiveConnectedPeer)) {
          unawaited(_backfillPendingSharedVoiceBlobs());
        }
        final mediaReady =
            _isTransportReadyForMediaUpload(active) &&
            coupleSpaceStore.space.bandwidthPolicy !=
                SyncBandwidthPolicy.metadataOnly;
        if (!mediaReady) {
          _lastAutoPhotoMediaRetryTriggerKey = '';
        } else {
          final triggerKey =
              '$spaceId|${active?.kind.storageValue ?? ''}|'
              '${identityHashCode(active)}|'
              '${coupleSpaceStore.activeSyncRepositoryId}|'
              '${coupleSpaceStore.space.bandwidthPolicy.storageValue}|'
              '${coupleSpaceStore.isCloudAuthenticated}|'
              '${coupleSpaceStore.hasLiveConnectedPeer}';
          if (triggerKey != _lastAutoPhotoMediaRetryTriggerKey &&
              _backfillInFlight == null &&
              _photoMediaRetryInFlight == null &&
              _hasUnpushedPublicMedia()) {
            _lastAutoPhotoMediaRetryTriggerKey = triggerKey;
            unawaited(retryPendingPhotoMediaUploads(scanMissingShared: true));
          }
        }
      }
      if (!libraryStore.isLoaded || libraryStore.isStorageFrozen) {
        return;
      }
      final selfName = coupleSpaceStore.space.me?.displayName.trim() ?? '';
      final partner = coupleSpaceStore.space.partner;
      final partnerDeviceName = partner != null && partner.devices.isNotEmpty
          ? partner.devices.first.deviceName.trim()
          : '';
      var partnerName = partner?.displayName.trim() ?? '';
      if (partnerName.isEmpty ||
          (partnerName == '我' && (selfName.isEmpty || selfName == '我'))) {
        const genericDeviceNames = <String>{
          '我的手机',
          '我的平板',
          '我的设备',
          '我的折叠屏',
          '我的桌面端',
          'Ta 的设备',
          '伴侣设备',
        };
        partnerName =
            (partnerDeviceName.isNotEmpty &&
                partnerDeviceName != selfName &&
                !genericDeviceNames.contains(partnerDeviceName))
            ? partnerDeviceName
            : 'Ta';
      }
      final sig = '$selfName|$partnerName|$partnerDeviceName';
      if (selfName.isNotEmpty &&
          partnerName.isNotEmpty &&
          sig != _lastSyncedCoupleNamesKey) {
        _lastSyncedCoupleNamesKey = sig;
        _applyingRemoteDepth += 1;
        try {
          libraryStore.syncCoupleProfileFromSpace(
            selfName: selfName,
            partnerName: partnerName,
            partnerDeviceName: partnerDeviceName,
          );
        } finally {
          _applyingRemoteDepth -= 1;
        }
      }
    } else {
      final hadPreviousSpaceState =
          _lastPairedSpaceId.isNotEmpty ||
          _photoMediaUploads.isNotEmpty ||
          _pendingEncryptedPhotoBlobs.isNotEmpty ||
          _pendingVoiceUploadFileNames.isNotEmpty ||
          _pendingEncryptedVoiceBlobs.isNotEmpty ||
          _voiceCipherShaByFileName.isNotEmpty ||
          _voiceFileNameByBlobHash.isNotEmpty ||
          _appliedRemoteDiaryIds.isNotEmpty;
      _lastSyncedCoupleNamesKey = '';
      _lastPairedSpaceId = '';
      if (hadPreviousSpaceState) {
        _clearSpaceScopedVoiceAndDiaryCaches();
        coupleSpaceStore.requestPersist();
      }
    }
  }

  /// P1-APP-05 / R3: 解绑与切换新空间时统一清空跨空间不可复用的媒体上传队列、旧密文缓存与日记应用集。
  void _clearSpaceScopedVoiceAndDiaryCaches() {
    _photoMediaUploads.clear();
    _clearAllPendingEncryptedPhotoBlobs();
    _autoHealRequestedHashes.clear();
    _uploadedVoiceBlobKeys.clear();
    _pendingVoiceUploadFileNames.clear();
    _pendingEncryptedVoiceBlobs.clear();
    _voiceCipherShaByFileName.clear();
    _voiceFileNameByBlobHash.clear();
    _appliedRemoteDiaryIds.clear();
  }
}
