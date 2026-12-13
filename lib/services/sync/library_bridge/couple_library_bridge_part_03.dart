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
    bool authorized() =>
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

    final key = CoupleLibraryBridge._photoMediaUploadKey(spaceId, canonicalId, tier);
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

    final isCloud = transport.kind == SyncTransportKind.cloud;
    Uint8List? encryptedBytes;
    final cachedBytes = _pendingEncryptedPhotoBlobs[key];
    if (cachedBytes != null && cachedBytes.length >= 28) {
      final cachedSha = SyncCryptoHelper.sha256BytesHex(cachedBytes);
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
    final uploadHash = isCloud ? cipherSha : logicalBlobKey;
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
        final aliasKey = CoupleLibraryBridge._photoMediaUploadKey(spaceId, aliasId, tier);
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

  /// R3：Cloud R2 CAS 通道的确认式上传协调器：
  /// 仅在 `await uploadEncryptedBlob` 返回 `ok == true && !skippedByPolicy` 后才返回该 tier 的已确认哈希
  /// 与递增代次（`epoch >= 1`）及需要替换的失效哈希集合，彻底杜绝提前广播未确认哈希！
  Future<
    ({
      String thumbBlobHash,
      String originalBlobHash,
      int thumbBlobEpoch,
      int originalBlobEpoch,
      List<String> replacesThumbBlobHashes,
      List<String> replacesOriginalBlobHashes,
      bool hasConfirmedHashUpdate,
      bool abortedByPolicyOrVisibility,
      bool abortedByTransportChange,
    })
  >
  _uploadConfirmedCloudBlobsForPhoto(
    PhotoItem photo,
    String canonicalHashKey, {
    required String spaceId,
    required String albumId,
    bool forceReupload = false,
  }) async {
    final canonicalId = _canonicalPhotoIdForMedia(photo.id);
    final preserved = _preserveExistingHealthyCloudHashes(canonicalId);
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null || transport.kind != SyncTransportKind.cloud) {
      return preserved;
    }
    if (!_isPhotoTransferStillAuthorized(
      spaceId: spaceId,
      albumId: albumId,
      photoId: photo.id,
      transport: transport,
    )) {
      return (
        thumbBlobHash: '',
        originalBlobHash: '',
        thumbBlobEpoch: 0,
        originalBlobEpoch: 0,
        replacesThumbBlobHashes: const <String>[],
        replacesOriginalBlobHashes: const <String>[],
        hasConfirmedHashUpdate: false,
        abortedByPolicyOrVisibility: true,
        abortedByTransportChange: false,
      );
    }
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final tiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (tiers.isEmpty) {
      return preserved;
    }
    final logicalBlobKey = CoupleSpaceStore.canonicalChunkBlobHash(
      canonicalHashKey,
    );
    if (logicalBlobKey.isEmpty) {
      return preserved;
    }

    var thumbHash = preserved.thumbBlobHash;
    var origHash = preserved.originalBlobHash;
    var thumbEpoch = preserved.thumbBlobEpoch;
    var origEpoch = preserved.originalBlobEpoch;
    final replacesThumb = <String>{
      ...coupleSpaceStore.mergeEngine.invalidatedThumbBlobHashesFor(
        canonicalId,
      ),
    };
    final replacesOrig = <String>{
      ...coupleSpaceStore.mergeEngine.invalidatedOriginalBlobHashesFor(
        canonicalId,
      ),
    };
    var hasUpdate = false;

    for (final tier in tiers) {
      final res = await _uploadSinglePhotoTierBlob(
        spaceId: spaceId,
        albumId: albumId,
        photo: photo,
        logicalBlobKey: logicalBlobKey,
        tier: tier,
        transport: transport,
        forceReupload: forceReupload,
      );
      if (res.abortedByVisibility) {
        return (
          thumbBlobHash: '',
          originalBlobHash: '',
          thumbBlobEpoch: 0,
          originalBlobEpoch: 0,
          replacesThumbBlobHashes: const <String>[],
          replacesOriginalBlobHashes: const <String>[],
          hasConfirmedHashUpdate: false,
          abortedByPolicyOrVisibility: true,
          abortedByTransportChange: false,
        );
      }
      if (res.abortedByTransportChange) {
        return (
          thumbBlobHash: thumbHash,
          originalBlobHash: origHash,
          thumbBlobEpoch: thumbEpoch,
          originalBlobEpoch: origEpoch,
          replacesThumbBlobHashes: replacesThumb.toList(growable: false),
          replacesOriginalBlobHashes: replacesOrig.toList(growable: false),
          hasConfirmedHashUpdate: hasUpdate,
          abortedByPolicyOrVisibility: false,
          abortedByTransportChange: true,
        );
      }
      if (res.uploaded && res.confirmedHash.isNotEmpty) {
        if (tier == SyncBlobTier.thumbnail) {
          final changed =
              res.newlyUploaded ||
              thumbHash != res.confirmedHash ||
              thumbEpoch == 0 ||
              res.failedPublishedHash.isNotEmpty;
          thumbHash = res.confirmedHash;
          if (changed) {
            thumbEpoch = math.max(1, thumbEpoch + 1);
            hasUpdate = true;
          }
          if (res.failedPublishedHash.isNotEmpty &&
              res.failedPublishedHash != res.confirmedHash) {
            replacesThumb.add(res.failedPublishedHash);
            hasUpdate = true;
          }
          replacesThumb.remove(res.confirmedHash);
        } else {
          final changed =
              res.newlyUploaded ||
              origHash != res.confirmedHash ||
              origEpoch == 0 ||
              res.failedPublishedHash.isNotEmpty;
          origHash = res.confirmedHash;
          if (changed) {
            origEpoch = math.max(1, origEpoch + 1);
            hasUpdate = true;
          }
          if (res.failedPublishedHash.isNotEmpty &&
              res.failedPublishedHash != res.confirmedHash) {
            replacesOrig.add(res.failedPublishedHash);
            hasUpdate = true;
          }
          replacesOrig.remove(res.confirmedHash);
        }
      }
    }

    return (
      thumbBlobHash: thumbHash,
      originalBlobHash: origHash,
      thumbBlobEpoch: thumbEpoch,
      originalBlobEpoch: origEpoch,
      replacesThumbBlobHashes: replacesThumb.toList(growable: false),
      replacesOriginalBlobHashes: replacesOrig.toList(growable: false),
      hasConfirmedHashUpdate: hasUpdate,
      abortedByPolicyOrVisibility: false,
      abortedByTransportChange: false,
    );
  }

  /// V11.1 / R3：按当前省流策略将本地共享照片的加密缩略图（及全量模式原图）推向活跃同步通道。
  /// 分 `(spaceId, canonicalPhotoId, tier)` 独立追踪 `thumbnail` 与 `original` 上传结果，严禁丢弃原图返回值！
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

    if (transport.kind == SyncTransportKind.cloud) {
      final cloudOutcome = await _uploadConfirmedCloudBlobsForPhoto(
        photo,
        logicalBlobKey,
        spaceId: spaceId,
        albumId: albumId,
        forceReupload: forceReupload,
      );
      if (cloudOutcome.abortedByPolicyOrVisibility ||
          cloudOutcome.abortedByTransportChange) {
        return false;
      }
      if (cloudOutcome.hasConfirmedHashUpdate &&
          _isPhotoTransferStillAuthorized(
            spaceId: spaceId,
            albumId: albumId,
            photoId: photo.id,
            transport: transport,
          )) {
        await _publishConfirmedCloudHashesToStore(
          spaceId: spaceId,
          albumId: albumId,
          photo: photo,
          transport: transport,
          thumbBlobHash: cloudOutcome.thumbBlobHash,
          originalBlobHash: cloudOutcome.originalBlobHash,
          thumbBlobEpoch: cloudOutcome.thumbBlobEpoch,
          originalBlobEpoch: cloudOutcome.originalBlobEpoch,
          replacesThumbBlobHashes: cloudOutcome.replacesThumbBlobHashes,
          replacesOriginalBlobHashes: cloudOutcome.replacesOriginalBlobHashes,
        );
      }
      return tiers.every(
        (tier) => _isTierConfirmedUploaded(
          spaceId: spaceId,
          photoId: photo.id,
          tier: tier,
          transportKind: transport.kind.storageValue,
          expectedLogicalKey: logicalBlobKey,
        ),
      );
    }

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

  Future<bool> _publishConfirmedCloudHashesToStore({
    required String spaceId,
    required String albumId,
    required PhotoItem photo,
    required CoupleSyncTransport transport,
    required String thumbBlobHash,
    required String originalBlobHash,
    required int thumbBlobEpoch,
    required int originalBlobEpoch,
    required List<String> replacesThumbBlobHashes,
    required List<String> replacesOriginalBlobHashes,
  }) async {
    if (!_isPhotoTransferStillAuthorized(
      spaceId: spaceId,
      albumId: albumId,
      photoId: photo.id,
      transport: transport,
    )) {
      return false;
    }
    final activePhoto = _findActiveLocalPhoto(
      albumId: albumId,
      photoId: photo.id,
    );
    if (activePhoto == null) return false;
    final canonicalId = _canonicalPhotoIdForMedia(activePhoto.id);
    final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
    final effectiveSha = (activePhoto.sha256?.trim().isNotEmpty == true)
        ? activePhoto.sha256!.trim()
        : (existingRecord?.sha256 ?? '');

    await coupleSpaceStore.addPhoto(
      photoId: existingRecord?.photoId ?? activePhoto.id,
      albumId: albumId,
      sha256: effectiveSha,
      caption: activePhoto.caption,
      location: activePhoto.location,
      dateLabel: activePhoto.dateLabel,
      timeLabel: CoupleLibraryBridge._sourcePhotoTimeLabel(activePhoto),
      weatherTag: activePhoto.weatherTag,
      orderKey: existingRecord?.orderKey,
      takenAtMs: activePhoto.effectiveTakenAtMs,
      thumbBlobHash: thumbBlobHash,
      originalBlobHash: originalBlobHash,
      thumbBlobEpoch: thumbBlobEpoch,
      originalBlobEpoch: originalBlobEpoch,
      replacesThumbBlobHashes: replacesThumbBlobHashes,
      replacesOriginalBlobHashes: replacesOriginalBlobHashes,
      fileSizeBytes: activePhoto.fileSizeBytes ?? 0,
      layerOverride: SpaceIsolationLayer.shared,
    );
    return true;
  }

  /// R3：将远端证实缺失（404 / `not_found`）的旧版盲写媒体哈希登记为失效并排入 `pending` 替换队列。
  ///
  /// 仅当本机仍持有该共享照片的可用本地源图且通过共享可见性校验时登记成功；
  /// 后续经 [retryPendingPhotoMediaUploads] 重新加密上传并附带 `epoch >= 1` 与 `replaces*BlobHashes` 广播替换。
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
    if (canonicalId.isEmpty || CoupleLibraryBridge._isUnsafeText(canonicalId)) return false;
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

    final key = CoupleLibraryBridge._photoMediaUploadKey(spaceId, canonicalId, tier);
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
  /// Cloud 通道成功上传后原子回写 `coupleSpaceStore.addPhoto`（含递增 `epoch` 与 `replaces*BlobHashes`）。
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
    final isCloud = activeTransport.kind == SyncTransportKind.cloud;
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
        if (isCloud && res.uploaded && res.confirmedHash.isNotEmpty) {
          final preserved = _preserveExistingHealthyCloudHashes(canonicalId);
          final nextThumbHash = tier == SyncBlobTier.thumbnail
              ? res.confirmedHash
              : preserved.thumbBlobHash;
          final nextOrigHash = tier == SyncBlobTier.original
              ? res.confirmedHash
              : preserved.originalBlobHash;
          final nextThumbEpoch = tier == SyncBlobTier.thumbnail
              ? math.max(1, preserved.thumbBlobEpoch + 1)
              : preserved.thumbBlobEpoch;
          final nextOrigEpoch = tier == SyncBlobTier.original
              ? math.max(1, preserved.originalBlobEpoch + 1)
              : preserved.originalBlobEpoch;
          final replacesThumb = <String>{
            ...coupleSpaceStore.mergeEngine.invalidatedThumbBlobHashesFor(
              canonicalId,
            ),
            if (tier == SyncBlobTier.thumbnail &&
                res.failedPublishedHash.isNotEmpty &&
                res.failedPublishedHash != res.confirmedHash)
              res.failedPublishedHash,
          }..remove(nextThumbHash);
          final replacesOrig = <String>{
            ...coupleSpaceStore.mergeEngine.invalidatedOriginalBlobHashesFor(
              canonicalId,
            ),
            if (tier == SyncBlobTier.original &&
                res.failedPublishedHash.isNotEmpty &&
                res.failedPublishedHash != res.confirmedHash)
              res.failedPublishedHash,
          }..remove(nextOrigHash);

          await _publishConfirmedCloudHashesToStore(
            spaceId: spaceId,
            albumId: item.albumId,
            photo: activePhoto,
            transport: activeTransport,
            thumbBlobHash: nextThumbHash,
            originalBlobHash: nextOrigHash,
            thumbBlobEpoch: nextThumbEpoch,
            originalBlobEpoch: nextOrigEpoch,
            replacesThumbBlobHashes: replacesThumb.toList(growable: false),
            replacesOriginalBlobHashes: replacesOrig.toList(growable: false),
          );
        }
      }
    }
    return madeProgress;
  }

  SyncPhotoRecord? _findSyncedRecordByBlobKey(String cleanKey) {
    final normalized = cleanKey.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final record in coupleSpaceStore.mergeEngine.photos.values) {
      if (record.sha256.trim().toLowerCase() == normalized ||
          record.photoId.trim().toLowerCase() == normalized ||
          record.thumbBlobHash.trim().toLowerCase() == normalized ||
          record.originalBlobHash.trim().toLowerCase() == normalized ||
          CoupleLibraryBridge._thumbBlobTrackingKey(record.sha256, record.photoId) == normalized) {
        return record;
      }
    }
    return null;
  }

  String _resolveRemoteDownloadBlobHash(String cleanKey, SyncBlobTier tier) {
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null || transport.kind != SyncTransportKind.cloud) {
      return cleanKey;
    }
    for (final record in coupleSpaceStore.mergeEngine.photos.values) {
      final matchSha = record.sha256.trim().toLowerCase() == cleanKey;
      final matchId = record.photoId.trim().toLowerCase() == cleanKey;
      final matchTrackingKey =
          CoupleLibraryBridge._thumbBlobTrackingKey(record.sha256, record.photoId) == cleanKey;
      if (!matchSha && !matchId && !matchTrackingKey) continue;
      final candidate = tier == SyncBlobTier.original
          ? record.originalBlobHash.trim().toLowerCase()
          : record.thumbBlobHash.trim().toLowerCase();
      if (LanAddressGuard.isValidBlobHash(candidate)) {
        return candidate;
      }
    }
    return cleanKey;
  }
}
