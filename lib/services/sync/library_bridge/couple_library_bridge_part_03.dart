part of '../couple_library_bridge.dart';

extension CoupleLibraryBridgePart03 on CoupleLibraryBridge {
  Future<
    ({
      bool uploaded,
      bool newlyUploaded,
      bool skippedByPolicy,
      bool abortedByVisibility,
      bool abortedByTransportChange,
      String confirmedHash,
      String failedPublishedHash,
    })
  >
  _uploadSinglePhotoTierBlobImpl({
    required String spaceId,
    required String albumId,
    required PhotoItem photo,
    required String canonicalId,
    required String logicalBlobKey,
    required SyncBlobTier tier,
    required CoupleSyncTransport transport,
    bool forceReupload = false,
  }) async {
    final repositoryId = coupleSpaceStore.activeSyncRepositoryId;
    final key = CoupleLibraryBridge._photoMediaUploadKey(spaceId, canonicalId, tier);
    bool authorized() =>
        !_heldUploads.containsKey(key) &&
        repositoryId == coupleSpaceStore.activeSyncRepositoryId &&
        _isPhotoTransferStillAuthorized(
          spaceId: spaceId,
          albumId: albumId,
          photoId: photo.id,
          transport: transport,
        );

    ({
      bool uploaded,
      bool newlyUploaded,
      bool skippedByPolicy,
      bool abortedByVisibility,
      bool abortedByTransportChange,
      String confirmedHash,
      String failedPublishedHash,
    })
    buildAbortResult() {
      final stillVisible = _isPhotoTransferStillAuthorized(
        spaceId: spaceId,
        albumId: albumId,
        photoId: photo.id,
        transport: coupleSpaceStore.activeTransport,
        purgeOnFailure: false,
      );
      if (!stillVisible) {
        _purgePendingPhotoMediaForPhoto(spaceId: spaceId, photoId: photo.id);
        _transferQueueTracker.removeForPhoto(photo.id);
        return (
          uploaded: false,
          newlyUploaded: false,
          skippedByPolicy: false,
          abortedByVisibility: true,
          abortedByTransportChange: false,
          confirmedHash: '',
          failedPublishedHash: '',
        );
      }
      return (
        uploaded: false,
        newlyUploaded: false,
        skippedByPolicy: false,
        abortedByVisibility: false,
        abortedByTransportChange: true,
        confirmedHash: '',
        failedPublishedHash: '',
      );
    }

    if (!authorized()) {
      return buildAbortResult();
    }

    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final eligibleTiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (!eligibleTiers.contains(tier)) {
      return (
        uploaded: false,
        newlyUploaded: false,
        skippedByPolicy: true,
        abortedByVisibility: false,
        abortedByTransportChange: false,
        confirmedHash: '',
        failedPublishedHash: '',
      );
    }

    final transportKind = transport.kind.storageValue;
    final existingState = _lookupPhotoTierState(
      spaceId: spaceId,
      photoId: canonicalId,
      tier: tier,
    );
    final failedPublishedHash =
        existingState?.failedPublishedHash.trim().toLowerCase() ?? '';

    if (!forceReupload &&
        failedPublishedHash.isEmpty &&
        _isTierConfirmedUploaded(
          spaceId: spaceId,
          photoId: canonicalId,
          tier: tier,
          transportKind: transportKind,
          expectedLogicalKey: logicalBlobKey,
        )) {
      return (
        uploaded: true,
        newlyUploaded: false,
        skippedByPolicy: false,
        abortedByVisibility: false,
        abortedByTransportChange: false,
        confirmedHash: existingState?.confirmedHash ?? '',
        failedPublishedHash: '',
      );
    }

    Uint8List? encryptedBytes;
    final cachedBytes = _pendingEncryptedPhotoBlobs[key];
    if (cachedBytes != null && cachedBytes.length >= 28) {
      final cachedSha =
          cachedBytes.length >= CoupleLibraryBridge._isolateHashThresholdBytes
          ? await compute(_computeSha256BytesHexIsolate, cachedBytes)
          : SyncCryptoHelper.sha256BytesHex(cachedBytes);
      final canReuseCached =
          failedPublishedHash.isEmpty || cachedSha != failedPublishedHash;
      if (canReuseCached) {
        encryptedBytes = cachedBytes;
      } else {
        _removePendingEncryptedPhotoBlob(key);
      }
    }

    if (encryptedBytes == null) {
      final activePhoto = _findActiveLocalPhoto(
        albumId: albumId,
        photoId: photo.id,
      );
      final sourcePath = (activePhoto?.assetPath ?? photo.assetPath).trim();
      if (sourcePath.isEmpty ||
          sourcePath.startsWith(PhotoImageProviders.syncBlobScheme) ||
          CoupleLibraryBridge._isVaultPath(sourcePath)) {
        return (
          uploaded: false,
          newlyUploaded: false,
          skippedByPolicy: false,
          abortedByVisibility: false,
          abortedByTransportChange: false,
          confirmedHash: '',
          failedPublishedHash: failedPublishedHash,
        );
      }
      if (!authorized()) {
        return buildAbortResult();
      }
      final plainBytes = await _readLocalMediaBytesForSync(
        sourcePath,
        tier: tier,
      );
      if (!authorized()) {
        return buildAbortResult();
      }
      if (plainBytes == null || plainBytes.isEmpty) {
        return (
          uploaded: false,
          newlyUploaded: false,
          skippedByPolicy: false,
          abortedByVisibility: false,
          abortedByTransportChange: false,
          confirmedHash: '',
          failedPublishedHash: failedPublishedHash,
        );
      }
      encryptedBytes = await coupleSpaceStore.encryptMediaBlob(
        blobHash: logicalBlobKey,
        plainBytes: plainBytes,
      );
      if (!authorized()) {
        return buildAbortResult();
      }
      if (encryptedBytes == null || encryptedBytes.length < 28) {
        _photoMediaUploads[key] = _PhotoTierUploadState(
          spaceId: spaceId,
          photoId: canonicalId,
          albumId: albumId,
          tier: tier,
          status: _PhotoTierUploadState.statusPending,
          transportKind: transportKind,
          repositoryId: repositoryId ?? '',
          confirmedHash: '',
          pendingCipherHash: '',
          failedPublishedHash: failedPublishedHash,
          updatedAtMs: coupleSpaceStore.currentNowMs(),
        );
        coupleSpaceStore.requestPersist();
        return (
          uploaded: false,
          newlyUploaded: false,
          skippedByPolicy: false,
          abortedByVisibility: false,
          abortedByTransportChange: false,
          confirmedHash: '',
          failedPublishedHash: failedPublishedHash,
        );
      }
    }

    final cipherSha = SyncCryptoHelper.sha256BytesHex(encryptedBytes);
    final uploadHash = logicalBlobKey;
    final nowMs = coupleSpaceStore.currentNowMs();

    // 上传前先登记为 pending 并缓存原密文，进程中断或上传失败可无损续传且不提前泄露未确认哈希。
    _photoMediaUploads[key] = _PhotoTierUploadState(
      spaceId: spaceId,
      photoId: canonicalId,
      albumId: albumId,
      tier: tier,
      status: _PhotoTierUploadState.statusPending,
      transportKind: transportKind,
      repositoryId: repositoryId ?? '',
      confirmedHash: '',
      pendingCipherHash: cipherSha,
      failedPublishedHash: failedPublishedHash,
      updatedAtMs: nowMs,
    );
    _cachePendingEncryptedPhotoBlob(key, encryptedBytes);
    final scope = _uploadScope(_photoMediaUploads[key]!, photo);
    if (scope != null) _activeUploadScopes[key] = scope;
    coupleSpaceStore.requestPersist();

    if (!authorized()) {
      return buildAbortResult();
    }

    final queueTitle = _resolveQueueDisplayTitle(photo, albumId);
    _transferQueueTracker.markTransferring(
      itemKey: key,
      photoId: photo.id,
      albumId: albumId,
      displayTitle: queueTitle,
      tier: tier,
      direction: SyncTransferDirection.upload,
      totalBytes: encryptedBytes.length,
    );
    _registerActiveBlobUploadKey(
      itemKey: key,
      blobHash: uploadHash,
      tier: tier,
    );
    final SyncBlobTransferResult res;
    try {
      res = await coupleSpaceStore.uploadEncryptedBlob(
        blobHash: uploadHash,
        tier: tier,
        encryptedBytes: encryptedBytes,
      );
    } finally {
      _unregisterActiveBlobUploadKey(blobHash: uploadHash, tier: tier);
    }

    if (!authorized()) {
      return buildAbortResult();
    }

    if (res.ok && !res.skippedByPolicy) {
      _photoMediaUploads[key] = _PhotoTierUploadState(
        spaceId: spaceId,
        photoId: canonicalId,
        albumId: albumId,
        tier: tier,
        status: _PhotoTierUploadState.statusUploaded,
        transportKind: transportKind,
        repositoryId: repositoryId ?? '',
        confirmedHash: uploadHash,
        pendingCipherHash: '',
        failedPublishedHash: '',
        updatedAtMs: coupleSpaceStore.currentNowMs(),
      );
      _activeUploadScopes.remove(key);
      _removePendingEncryptedPhotoBlob(key);
      _transferQueueTracker.markCompleted(
        itemKey: key,
        bytesTransferred: res.bytesTransferred > 0
            ? res.bytesTransferred
            : encryptedBytes.length,
      );
      // 若照片经历 sha256 跨机归并产生别名，顺手清理旧别名键上的残留 pending 状态与密文缓存。
      final mergedRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
      final aliasIdsToClean = <String>{
        photo.id.trim(),
        if (mergedRecord != null) ...mergedRecord.aliasPhotoIds,
      }..remove(canonicalId);
      for (final aliasId in aliasIdsToClean) {
        if (aliasId.isEmpty) continue;
        final aliasKey = CoupleLibraryBridge._photoMediaUploadKey(
          spaceId,
          aliasId,
          tier,
        );
        _photoMediaUploads.remove(aliasKey);
        _removePendingEncryptedPhotoBlob(aliasKey);
      }
      if (failedPublishedHash.isNotEmpty) {
        _autoHealRequestedHashes.remove(
          '$spaceId|$canonicalId|${tier.nativeWireTier}|$failedPublishedHash',
        );
      }
      coupleSpaceStore.requestPersist();
      return (
        uploaded: true,
        newlyUploaded: true,
        skippedByPolicy: false,
        abortedByVisibility: false,
        abortedByTransportChange: false,
        confirmedHash: uploadHash,
        failedPublishedHash: failedPublishedHash,
      );
    }

    // 失败或策略跳过（skippedByPolicy）：严格维持 pending，绝不标为 uploaded。
    _photoMediaUploads[key] = _PhotoTierUploadState(
      spaceId: spaceId,
      photoId: canonicalId,
      albumId: albumId,
      tier: tier,
      status: _PhotoTierUploadState.statusPending,
      transportKind: transportKind,
      repositoryId: repositoryId ?? '',
      confirmedHash: '',
      pendingCipherHash: cipherSha,
      failedPublishedHash: failedPublishedHash,
      updatedAtMs: coupleSpaceStore.currentNowMs(),
    );
    if (!res.skippedByPolicy) {
      _scheduleMediaRetry();
      _transferQueueTracker.markFailed(
        itemKey: key,
        reason: SyncTransferQueueTracker.friendlyFailureMessage(
          res.errorCode,
          res.errorMessage,
        ),
      );
    }
    if (res.skippedByPolicy) {
      _removePendingEncryptedPhotoBlob(key);
    } else {
      _cachePendingEncryptedPhotoBlob(key, encryptedBytes);
    }
    coupleSpaceStore.requestPersist();
    return (
      uploaded: false,
      newlyUploaded: false,
      skippedByPolicy: res.skippedByPolicy,
      abortedByVisibility: false,
      abortedByTransportChange: false,
      confirmedHash: '',
      failedPublishedHash: failedPublishedHash,
    );
  }

  Future<bool> _uploadPhotoMediaBlobsIfEligible(
    PhotoItem photo,
    String canonicalHashKey, {
    required String spaceId,
    required String albumId,
    bool forceReupload = false,
  }) async {
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null) return false;
    if (!_isPhotoTransferStillAuthorized(
      spaceId: spaceId,
      albumId: albumId,
      photoId: photo.id,
      transport: transport,
    )) {
      return false;
    }
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final tiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (tiers.isEmpty) return false;

    final logicalBlobKey = CoupleSpaceStore.canonicalChunkBlobHash(
      canonicalHashKey,
    );
    if (logicalBlobKey.isEmpty) return false;

    var allEligibleUploaded = true;
    for (final tier in tiers) {
      final outcome = await _uploadSinglePhotoTierBlob(
        spaceId: spaceId,
        albumId: albumId,
        photo: photo,
        logicalBlobKey: logicalBlobKey,
        tier: tier,
        transport: transport,
        forceReupload: forceReupload,
      );
      if (outcome.abortedByVisibility || outcome.abortedByTransportChange) {
        return false;
      }
      if (!outcome.uploaded) {
        allEligibleUploaded = false;
      }
    }
    return allEligibleUploaded;
  }

  bool markPublishedPhotoBlobHashFailed({
    required String photoId,
    required SyncBlobTier tier,
    required String failedHash,
    String? albumId,
  }) {
    if (_disposed || !coupleSpaceStore.isPaired) return false;
    if (tier != SyncBlobTier.thumbnail && tier != SyncBlobTier.original) {
      return false;
    }
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final cleanFailed = failedHash.trim().toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(cleanFailed)) return false;

    final canonicalId = _canonicalPhotoIdForMedia(photoId);
    if (canonicalId.isEmpty || CoupleLibraryBridge._isUnsafeText(canonicalId)) {
      return false;
    }
    final record = coupleSpaceStore.mergeEngine.photos[canonicalId];

    String resolvedAlbumId = albumId?.trim() ?? '';
    if (resolvedAlbumId.isEmpty) {
      resolvedAlbumId = record?.albumId.trim() ?? '';
    }
    PhotoItem? localPhoto;
    if (resolvedAlbumId.isNotEmpty) {
      localPhoto = _findActiveLocalPhoto(
        albumId: resolvedAlbumId,
        photoId: canonicalId,
      );
    }
    if (localPhoto == null) {
      for (final album in libraryStore.albums) {
        if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        final found = _findActiveLocalPhoto(
          albumId: album.albumId,
          photoId: canonicalId,
        );
        if (found != null) {
          localPhoto = found;
          resolvedAlbumId = album.albumId;
          break;
        }
      }
    }
    if (localPhoto == null || resolvedAlbumId.isEmpty) return false;
    final sourcePath = localPhoto.assetPath.trim();
    if (sourcePath.isEmpty ||
        sourcePath.startsWith(PhotoImageProviders.syncBlobScheme) ||
        !_isSafePhotoForSync(localPhoto)) {
      return false;
    }
    if (layerForAlbum(resolvedAlbumId) != SpaceIsolationLayer.shared) {
      return false;
    }
    final albumMeta = coupleSpaceStore.mergeEngine.albums[resolvedAlbumId];
    if (albumMeta != null &&
        (albumMeta.layer == SpaceIsolationLayer.personal ||
            albumMeta.isSealedSurprise)) {
      return false;
    }
    if (record != null &&
        (record.isTrashed || record.layer != SpaceIsolationLayer.shared)) {
      return false;
    }

    final key = CoupleLibraryBridge._photoMediaUploadKey(
      spaceId,
      canonicalId,
      tier,
    );
    _removePendingEncryptedPhotoBlob(key);
    _photoMediaUploads[key] = _PhotoTierUploadState(
      spaceId: spaceId,
      photoId: canonicalId,
      albumId: resolvedAlbumId,
      tier: tier,
      status: _PhotoTierUploadState.statusPending,
      transportKind: coupleSpaceStore.activeTransport?.kind.storageValue ?? '',
      repositoryId: coupleSpaceStore.activeSyncRepositoryId ?? '',
      confirmedHash: '',
      pendingCipherHash: '',
      failedPublishedHash: cleanFailed,
      updatedAtMs: coupleSpaceStore.currentNowMs(),
    );
    coupleSpaceStore.requestPersist();
    return true;
  }

  /// R3：防重入的照片媒体断点续传与缺失 tier 补传调度器。
  ///
  /// 扫描全部 `pending` 条目及（当 [scanMissingShared] 为 `true` 时）共享相册缺失的
  /// `thumbnail` / `original`（`wifiFullMirror` 下），每条发送前均执行 [_isPhotoTransferStillAuthorized]；
  void _scheduleMediaRetry() {
    if (_disposed ||
        _mediaRetryTimer != null ||
        _mediaRetryAttempts >= CoupleLibraryBridge._maxMediaRetryAttempts ||
        !_isTransportReadyForMediaUpload(coupleSpaceStore.activeTransport)) {
      return;
    }
    final transport = coupleSpaceStore.activeTransport;
    final spaceId = coupleSpaceStore.space.spaceId;
    final delay = Duration(seconds: 1 << _mediaRetryAttempts);
    _mediaRetryAttempts++;
    _mediaRetryTimer = Timer(delay, () {
      _mediaRetryTimer = null;
      if (_disposed ||
          !_isCurrentSpace(spaceId) ||
          !identical(transport, coupleSpaceStore.activeTransport) ||
          !_isTransportReadyForMediaUpload(transport)) {
        return;
      }
      unawaited(retryPendingPhotoMediaUploads(scanMissingShared: true));
      unawaited(_backfillPendingSharedVoiceBlobs());
    });
  }

  Future<void> retryPendingPhotoMediaUploads({bool scanMissingShared = true}) {
    if (_disposed || !coupleSpaceStore.isPaired) {
      return Future<void>.value();
    }
    final existing = _photoMediaRetryInFlight;
    if (existing != null) {
      _photoMediaRetryQueued = true;
      if (scanMissingShared) {
        _photoMediaRetryQueuedScanMissing = true;
      }
      return existing;
    }

    final future = _runRetryPendingPhotoMediaUploadsLoop(
      initialScanMissingShared: scanMissingShared,
    );
    _photoMediaRetryInFlight = future;
    return future.whenComplete(() {
      if (identical(_photoMediaRetryInFlight, future)) {
        _photoMediaRetryInFlight = null;
      }
    });
  }

  Future<void> _runRetryPendingPhotoMediaUploadsLoop({
    required bool initialScanMissingShared,
  }) async {
    var scanMissing = initialScanMissingShared;
    var passCount = 0;
    const maxPasses = 4;
    while (!_disposed && passCount < maxPasses) {
      passCount += 1;
      _photoMediaRetryQueued = false;
      _photoMediaRetryQueuedScanMissing = false;
      final transport = coupleSpaceStore.activeTransport;
      final repositoryId = coupleSpaceStore.activeSyncRepositoryId;
      final madeProgress = await _runRetryPendingPhotoMediaUploadsOnce(
        scanMissingShared: scanMissing,
      );
      final repositoryChanged =
          !identical(transport, coupleSpaceStore.activeTransport) ||
          repositoryId != coupleSpaceStore.activeSyncRepositoryId;
      // A replacement repository gets its queued scan even if the old
      // session stopped without progress. Failures on the same connection
      // remain subject to the normal delayed retry.
      if ((!madeProgress && !repositoryChanged) ||
          !_photoMediaRetryQueued ||
          _disposed) {
        break;
      }
      scanMissing = _photoMediaRetryQueuedScanMissing;
    }
  }

  Future<bool> _runRetryPendingPhotoMediaUploadsOnce({
    required bool scanMissingShared,
  }) async {
    if (_disposed || !coupleSpaceStore.isPaired) return false;
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final transport = coupleSpaceStore.activeTransport;
    if (!_isTransportReadyForMediaUpload(transport)) return false;
    final activeTransport = transport!;
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final eligibleTiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (eligibleTiers.isEmpty) return false;
    final transportKind = activeTransport.kind.storageValue;
    var madeProgress = false;

    // 1. 收集待处理的 (albumId, photoId, tier) 队列，并立即清理已失权的 pending 条目。
    final workByPhoto =
        <
          String,
          ({String albumId, PhotoItem photo, Set<SyncBlobTier> tiers})
        >{};

    final pendingSnapshot = _photoMediaUploads.values
        .where((s) => s.spaceId == spaceId && s.isPending)
        .toList(growable: false);
    for (final state in pendingSnapshot) {
      if (_heldUploads.containsKey(CoupleLibraryBridge._photoMediaUploadKey(
        spaceId, state.photoId, state.tier,
      ))) {
        continue;
      }
      if (!_isPhotoTransferStillAuthorized(
        spaceId: spaceId,
        albumId: state.albumId,
        photoId: state.photoId,
        transport: activeTransport,
      )) {
        continue;
      }
      if (!eligibleTiers.contains(state.tier)) continue;
      final activePhoto = _findActiveLocalPhoto(
        albumId: state.albumId,
        photoId: state.photoId,
      );
      if (activePhoto == null) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: spaceId,
          photoId: state.photoId,
        );
        continue;
      }
      final canonicalId = _canonicalPhotoIdForMedia(activePhoto.id);
      final bucket = workByPhoto.putIfAbsent(
        canonicalId,
        () => (
          albumId: state.albumId,
          photo: activePhoto,
          tiers: <SyncBlobTier>{},
        ),
      );
      bucket.tiers.add(state.tier);
    }

    if (scanMissingShared) {
      for (final album in libraryStore.albums) {
        if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        for (final photo in album.photos) {
          if (!_isSafePhotoForSync(photo)) continue;
          final cleanPath = photo.assetPath.trim();
          if (cleanPath.isEmpty ||
              cleanPath.startsWith(PhotoImageProviders.syncBlobScheme)) {
            continue;
          }
          if (!_isPhotoTransferStillAuthorized(
            spaceId: spaceId,
            albumId: album.albumId,
            photoId: photo.id,
            transport: activeTransport,
          )) {
            continue;
          }
          final canonicalId = _canonicalPhotoIdForMedia(photo.id);
          final logicalKey = CoupleLibraryBridge._thumbBlobTrackingKey(
            photo.sha256 ?? '',
            photo.id,
          );
          for (final tier in eligibleTiers) {
            if (_heldUploads.containsKey(CoupleLibraryBridge._photoMediaUploadKey(
              spaceId, canonicalId, tier,
            ))) {
              continue;
            }
            if (_isTierConfirmedUploaded(
              spaceId: spaceId,
              photoId: canonicalId,
              tier: tier,
              transportKind: transportKind,
              expectedLogicalKey: logicalKey,
            )) {
              continue;
            }
            final bucket = workByPhoto.putIfAbsent(
              canonicalId,
              () => (
                albumId: album.albumId,
                photo: photo,
                tiers: <SyncBlobTier>{},
              ),
            );
            bucket.tiers.add(tier);
          }
        }
      }
    }

    if (workByPhoto.isEmpty) return false;

    final sortedPhotoIds = workByPhoto.keys.toList()..sort();
    for (final cid in sortedPhotoIds) {
      final w = workByPhoto[cid]!;
      final ordered = <SyncBlobTier>[
        if (w.tiers.contains(SyncBlobTier.thumbnail)) SyncBlobTier.thumbnail,
        if (w.tiers.contains(SyncBlobTier.original)) SyncBlobTier.original,
      ];
      for (final tier in ordered) {
        final qKey = CoupleLibraryBridge._photoMediaUploadKey(
          spaceId,
          cid,
          tier,
        );
        _transferQueueTracker.enqueueOrUpdate(
          itemKey: qKey,
          photoId: w.photo.id,
          albumId: w.albumId,
          displayTitle: _resolveQueueDisplayTitle(w.photo, w.albumId),
          tier: tier,
          direction: SyncTransferDirection.upload,
          totalBytes: tier == SyncBlobTier.original
              ? (w.photo.fileSizeBytes ?? 0)
              : 0,
        );
      }
    }
    for (final canonicalId in sortedPhotoIds) {
      if (!_isCurrentSpace(spaceId) ||
          !identical(activeTransport, coupleSpaceStore.activeTransport)) {
        return madeProgress;
      }
      final item = workByPhoto[canonicalId]!;
      if (!_isPhotoTransferStillAuthorized(
        spaceId: spaceId,
        albumId: item.albumId,
        photoId: item.photo.id,
        transport: activeTransport,
      )) {
        continue;
      }

      final activePhoto = _findActiveLocalPhoto(
        albumId: item.albumId,
        photoId: item.photo.id,
      );
      if (activePhoto == null) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: spaceId,
          photoId: item.photo.id,
        );
        continue;
      }

      final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
      final effectiveSha = (activePhoto.sha256?.trim().isNotEmpty == true)
          ? activePhoto.sha256!.trim()
          : (existingRecord?.sha256.trim() ?? '');
      final logicalBlobKey = CoupleLibraryBridge._thumbBlobTrackingKey(
        effectiveSha,
        activePhoto.id,
      );
      if (logicalBlobKey.isEmpty) continue;

      final orderedTiers = <SyncBlobTier>[
        if (item.tiers.contains(SyncBlobTier.thumbnail)) SyncBlobTier.thumbnail,
        if (item.tiers.contains(SyncBlobTier.original)) SyncBlobTier.original,
      ];

      for (final tier in orderedTiers) {
        if (!_isCurrentSpace(spaceId) ||
            !identical(activeTransport, coupleSpaceStore.activeTransport)) {
          return madeProgress;
        }
        final res = await _uploadSinglePhotoTierBlob(
          spaceId: spaceId,
          albumId: item.albumId,
          photo: activePhoto,
          logicalBlobKey: logicalBlobKey,
          tier: tier,
          transport: activeTransport,
        );
        if (res.abortedByVisibility) {
          break;
        }
        if (res.abortedByTransportChange) {
          return madeProgress;
        }
        if (res.uploaded && res.newlyUploaded) {
          madeProgress = true;
        }
      }
    }
    return madeProgress;
  }

  SyncPhotoRecord? _findSyncedRecordByBlobKey(String cleanKey) {
    final normalized = cleanKey.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    final myId = coupleSpaceStore.myMemberId.trim();
    SyncPhotoRecord? fallback;
    for (final record in coupleSpaceStore.mergeEngine.mediaRecords) {
      if (record.sha256.trim().toLowerCase() == normalized ||
          record.photoId.trim().toLowerCase() == normalized ||
          CoupleSpaceStore.canonicalChunkBlobHash(record.photoId) ==
              normalized ||
          record.thumbBlobHash.trim().toLowerCase() == normalized ||
          record.originalBlobHash.trim().toLowerCase() == normalized ||
          record.motionBlobHash.trim().toLowerCase() == normalized ||
          record.aliasPhotoIds.any(
            (alias) => CoupleSpaceStore.canonicalChunkBlobHash(alias) == normalized,
          ) ||
          CoupleLibraryBridge._thumbBlobTrackingKey(
                record.sha256,
                record.photoId,
              ) ==
              normalized) {
        if (!record.isTrashed &&
            record.layer == SpaceIsolationLayer.shared &&
            !isPhotoHiddenForMe(record.photoId) &&
            record.isVisibleTo(myId)) {
          return record;
        }
        fallback ??= record;
      }
    }
    return fallback;
  }
}
