part of '../couple_library_bridge.dart';

extension CoupleLibraryBridgePart04 on CoupleLibraryBridge {
  Future<void> _acquireBlobDownloadSlot() async {
    if (_activeBlobDownloads <
        CoupleLibraryBridge.maxConcurrentBlobDownloads) {
      _activeBlobDownloads += 1;
      if (_activeBlobDownloads > debugPeakConcurrentBlobDownloads) {
        debugPeakConcurrentBlobDownloads = _activeBlobDownloads;
      }
      return;
    }
    final waiter = Completer<void>();
    _blobDownloadWaiters.addLast(waiter);
    await waiter.future;
  }

  void _releaseBlobDownloadSlot() {
    if (_blobDownloadWaiters.isNotEmpty) {
      final next = _blobDownloadWaiters.removeFirst();
      if (!next.isCompleted) {
        next.complete();
      }
      return;
    }
    if (_activeBlobDownloads > 0) {
      _activeBlobDownloads -= 1;
    }
  }

  bool _isDownloadedPhotoStillAuthorized({
    required String sourceSpace,
    required int sourceKeyVersion,
    required String blobHash,
    required SyncBlobTier tier,
    required String? linkedPhotoId,
    bool allowExplicitPrefetchHash = false,
  }) {
    if (_disposed ||
        !_isCurrentSpace(sourceSpace) ||
        !coupleSpaceStore.isPaired ||
        coupleSpaceStore.space.spaceKeyVersion != sourceKeyVersion) {
      return false;
    }
    // A retained private album can recover its original, but must not fetch
    // a separate motion track after sharing stops.
    final myId = coupleSpaceStore.myMemberId.trim();
    if (linkedPhotoId != null && linkedPhotoId.isNotEmpty) {
      final current = coupleSpaceStore.mergeEngine.photoForMedia(linkedPhotoId);
      if (current == null ||
          current.isTrashed ||
          current.layer != SpaceIsolationLayer.shared ||
          (tier == SyncBlobTier.motion &&
              layerForAlbum(current.albumId) != SpaceIsolationLayer.shared) ||
          isPhotoHiddenForMe(current.photoId) ||
          !current.isVisibleTo(myId)) {
        return false;
      }
      final matchesHash =
          current.sha256 == blobHash ||
          CoupleSpaceStore.canonicalChunkBlobHash(current.photoId) == blobHash ||
          current.aliasPhotoIds.any(
            (alias) => CoupleSpaceStore.canonicalChunkBlobHash(alias) == blobHash,
          ) ||
          (tier == SyncBlobTier.thumbnail && current.thumbBlobHash == blobHash) ||
          (tier == SyncBlobTier.original && current.originalBlobHash == blobHash) ||
          (tier == SyncBlobTier.motion && current.motionBlobHash == blobHash);
      if (!matchesHash) return false;
      return true;
    }
    final matched = _findSyncedRecordByBlobKey(blobHash);
    if (matched != null) {
      if (matched.isTrashed ||
          matched.layer != SpaceIsolationLayer.shared ||
          (tier == SyncBlobTier.motion &&
              layerForAlbum(matched.albumId) != SpaceIsolationLayer.shared) ||
          isPhotoHiddenForMe(matched.photoId) ||
          !matched.isVisibleTo(myId)) {
        return false;
      }
      return true;
    }
    if (tier == SyncBlobTier.motion) {
      return false;
    }
    for (final album in libraryStore.albums) {
      for (final photo in album.photos) {
        if (isPhotoHiddenForMe(photo.id)) continue;
        final key = PhotoImageProviders.extractSyncBlobKey(photo.assetPath)
            ?.trim()
            .toLowerCase();
        if (key == blobHash || photo.sha256?.trim().toLowerCase() == blobHash) {
          return true;
        }
      }
    }
    final rituals = ritualsStore;
    if (rituals != null) {
      for (final c in rituals.bucketList.completions.values) {
        final key = PhotoImageProviders.extractSyncBlobKey(
          c.photoPathSnapshot ?? '',
        )?.trim().toLowerCase();
        if (key == blobHash) return true;
      }
      for (final capsule in rituals.timeCapsules) {
        for (final p in capsule.attachedPhotoPaths) {
          final key = PhotoImageProviders.extractSyncBlobKey(p)
              ?.trim()
              .toLowerCase();
          if (key == blobHash) return true;
        }
      }
    }
    return allowExplicitPrefetchHash;
  }

  void _deleteUnauthorizedPersistedFile(String path) {
    final clean = path.trim();
    if (clean.isEmpty) return;
    unawaited(
      () async {
        final f = File(clean);
        if (await f.exists()) {
          await f.delete();
        }
      }().catchError((Object _) {}),
    );
  }

  /// V11.1 / R3：确保远端同步照片的缩略图/原图 Blob 解密落盘，并注册给 `PhotoImageProviders` 即刻显示。
  /// 当下载命中明确 `not_found`/404 且本机持有可用源图时，自动标记该失效哈希并触发重传替换自愈。
  Future<String?> ensureSyncedPhotoBlobLocal({
    required String blobKey,
    SyncBlobTier tier = SyncBlobTier.thumbnail,
    bool checkDisk = false,
    bool allowExplicitPrefetchHash = false,
  }) {
    final cleanKey = blobKey.trim().toLowerCase();
    if (cleanKey.isEmpty || CoupleLibraryBridge._isUnsafeText(cleanKey)) {
      return Future<String?>.value(null);
    }
    final String safeBlobHash =
        CoupleLibraryBridge._nativeSafeSyncBlobKeyRegex.hasMatch(cleanKey)
        ? cleanKey
        : CoupleSpaceStore.canonicalChunkBlobHash(cleanKey);
    if (safeBlobHash.isEmpty) return Future<String?>.value(null);

    final spaceId = coupleSpaceStore.space.spaceId.trim();
    final keyVersion = coupleSpaceStore.space.spaceKeyVersion;
    final linkedRecord = _findSyncedRecordByBlobKey(safeBlobHash);
    if (!_isDownloadedPhotoStillAuthorized(
      sourceSpace: spaceId,
      sourceKeyVersion: keyVersion,
      blobHash: safeBlobHash,
      tier: tier,
      linkedPhotoId: linkedRecord?.photoId,
      allowExplicitPrefetchHash: allowExplicitPrefetchHash,
    )) {
      return Future<String?>.value(null);
    }

    final already = tier == SyncBlobTier.original
        ? (PhotoImageProviders.hasCachedSyncBlobOriginal(cleanKey)
              ? PhotoImageProviders.cachedSyncBlobPath(
                  cleanKey,
                  preferOriginal: true,
                )
              : null)
        : PhotoImageProviders.cachedSyncBlobPath(
            cleanKey,
            preferOriginal: false,
          );
    if (!checkDisk && already != null && already.isNotEmpty) {
      return Future<String?>.value(already);
    }

    final dedupKey =
        '$spaceId|$keyVersion|${tier.storageValue}|$safeBlobHash|${linkedRecord?.photoId ?? ''}|${linkedRecord?.sha256 ?? ''}|${linkedRecord?.motionBlobHash ?? ''}';
    final existing = _inFlightBlobLocalFutures[dedupKey];
    if (existing != null) {
      return existing;
    }

    late final Future<String?> future;
    future = _ensureSyncedPhotoBlobLocalCore(
      cleanKey: cleanKey,
      safeBlobHash: safeBlobHash,
      tier: tier,
      sourceSpace: spaceId,
      sourceKeyVersion: keyVersion,
      linkedRecord: linkedRecord,
      allowExplicitPrefetchHash: allowExplicitPrefetchHash,
    ).whenComplete(() {
      if (identical(_inFlightBlobLocalFutures[dedupKey], future)) {
        _inFlightBlobLocalFutures.remove(dedupKey);
      }
    });
    _inFlightBlobLocalFutures[dedupKey] = future;
    return future;
  }

  Future<String?> _ensureSyncedPhotoBlobLocalCore({
    required String cleanKey,
    required String safeBlobHash,
    required SyncBlobTier tier,
    required String sourceSpace,
    required int sourceKeyVersion,
    required SyncPhotoRecord? linkedRecord,
    bool allowExplicitPrefetchHash = false,
  }) async {
    // A cached original can render a thumbnail offline without another download.
    for (final cacheTier in <SyncBlobTier>[
      tier,
      if (tier == SyncBlobTier.thumbnail) SyncBlobTier.original,
    ]) {
      try {
        final resolved = await coupleSpaceStore.syncChannel
            .invokeMapMethod<Object?, Object?>(
              'resolveSyncBlobPath',
              <String, Object?>{
                'blobHash': safeBlobHash,
                'tier': CoupleLibraryBridge._nativeWireTier(cacheTier),
              },
            );
        if ((resolved?['exists'] as bool?) == true) {
          final path = (resolved?['path'] as String?)?.trim() ?? '';
          if (path.isNotEmpty) {
            if (!_isDownloadedPhotoStillAuthorized(
              sourceSpace: sourceSpace,
              sourceKeyVersion: sourceKeyVersion,
              blobHash: safeBlobHash,
              tier: tier,
              linkedPhotoId: linkedRecord?.photoId,
              allowExplicitPrefetchHash: allowExplicitPrefetchHash,
            )) {
              return null;
            }
            PhotoImageProviders.registerSyncBlobFile(
              cleanKey,
              path,
              isOriginal: cacheTier == SyncBlobTier.original,
            );
            if (safeBlobHash != cleanKey) {
              PhotoImageProviders.registerSyncBlobFile(
                safeBlobHash,
                path,
                isOriginal: cacheTier == SyncBlobTier.original,
              );
            }
            libraryStore.notifySyncedMediaUpdated();
            if (cacheTier == SyncBlobTier.original) _originalReady(safeBlobHash);
            return path;
          }
        }
      } catch (_) {}
    }

    // 2. 通过活跃同步通道拉取加密 Blob -> 解密 -> 写盘（受全局最大并发 4 信号量保护）
    if (!coupleSpaceStore.isPaired ||
        coupleSpaceStore.activeTransport == null ||
        !_isCurrentSpace(sourceSpace)) {
      return null;
    }
    await _acquireBlobDownloadSlot();
    final remoteBlobHash = safeBlobHash;
    final dlQueueKey = 'dl:$safeBlobHash|${tier.storageValue}';
    var dlCompleted = false;
    var markedTransferring = false;
    String? dlErrCode;
    String? dlErrMessage;
    try {
      if (!_isDownloadedPhotoStillAuthorized(
            sourceSpace: sourceSpace,
            sourceKeyVersion: sourceKeyVersion,
            blobHash: remoteBlobHash,
            tier: tier,
            linkedPhotoId: linkedRecord?.photoId,
            allowExplicitPrefetchHash: allowExplicitPrefetchHash,
          ) ||
          coupleSpaceStore.activeTransport == null) {
        return null;
      }
      final dlTitle = (linkedRecord?.caption.trim().isNotEmpty == true)
          ? linkedRecord!.caption.trim()
          : (linkedRecord?.location.trim().isNotEmpty == true
                ? linkedRecord!.location.trim()
                : '伴侣传来的照片');
      markedTransferring = true;
      _transferQueueTracker.markTransferring(
        itemKey: dlQueueKey,
        photoId: linkedRecord?.photoId ?? cleanKey,
        albumId: linkedRecord?.albumId ?? '',
        displayTitle: dlTitle,
        tier: tier,
        direction: SyncTransferDirection.download,
        totalBytes: tier == SyncBlobTier.original
            ? (linkedRecord?.fileSizeBytes ?? 0)
            : 0,
      );
      debugBlobDownloadAttempts += 1;
      final res = await coupleSpaceStore.downloadEncryptedBlob(
        blobHash: remoteBlobHash,
        tier: tier,
      );
      if (res.ok && res.localPath != null) {
        if (_authorizeStagedCommit(
              sourceSpace,
              remoteBlobHash,
              tier,
              expectedKeyVersion: sourceKeyVersion,
            ) ==
            null) {
          _deleteUnauthorizedPersistedFile(res.localPath!);
          dlErrCode = 'revoked_or_space_changed';
          return null;
        }
        _registerStagedPhoto(cleanKey, tier, res.localPath!);
        dlCompleted = true;
        _transferQueueTracker.markCompleted(itemKey: dlQueueKey, bytesTransferred: res.bytesTransferred);
        return res.localPath;
      }
      if (!res.ok ||
          res.encryptedBytes == null ||
          res.encryptedBytes!.length < 28) {
        dlErrCode = res.errorCode;
        dlErrMessage = res.errorMessage;
        if (!res.ok &&
            CoupleLibraryBridge._isExplicitBlobNotFoundError(res.errorCode) &&
            (tier == SyncBlobTier.thumbnail || tier == SyncBlobTier.original) &&
            LanAddressGuard.isValidBlobHash(remoteBlobHash)) {
          final record = linkedRecord;
          if (record != null) {
            final spaceId = coupleSpaceStore.space.spaceId.trim();
            final healKey =
                '$spaceId|${record.photoId}|${tier.nativeWireTier}|$remoteBlobHash';
            if (spaceId.isNotEmpty && _autoHealRequestedHashes.add(healKey)) {
              final marked = markPublishedPhotoBlobHashFailed(
                photoId: record.photoId,
                tier: tier,
                failedHash: remoteBlobHash,
                albumId: record.albumId,
              );
              if (marked) {
                unawaited(
                  retryPendingPhotoMediaUploads(scanMissingShared: false),
                );
              }
            }
          }
        }
        return null;
      }
      if (!_isDownloadedPhotoStillAuthorized(
        sourceSpace: sourceSpace,
        sourceKeyVersion: sourceKeyVersion,
        blobHash: remoteBlobHash,
        tier: tier,
        linkedPhotoId: linkedRecord?.photoId,
        allowExplicitPrefetchHash: allowExplicitPrefetchHash,
      )) {
        dlErrCode = 'revoked_or_space_changed';
        return null;
      }
      final fastPath = await coupleSpaceStore.decryptAndPersistMediaBlob(
        blobHash: safeBlobHash,
        tier: CoupleLibraryBridge._nativeWireTier(tier),
        encryptedBytes: res.encryptedBytes!,
        verifyOriginalSha256: tier == SyncBlobTier.original,
      );
      if (fastPath != null && fastPath.isNotEmpty) {
        if (!_isDownloadedPhotoStillAuthorized(
          sourceSpace: sourceSpace,
          sourceKeyVersion: sourceKeyVersion,
          blobHash: remoteBlobHash,
          tier: tier,
          linkedPhotoId: linkedRecord?.photoId,
          allowExplicitPrefetchHash: allowExplicitPrefetchHash,
        )) {
          _deleteUnauthorizedPersistedFile(fastPath);
          dlErrCode = 'revoked_or_space_changed';
          return null;
        }
        PhotoImageProviders.registerSyncBlobFile(
          cleanKey,
          fastPath,
          isOriginal: tier == SyncBlobTier.original,
        );
        if (safeBlobHash != cleanKey) {
          PhotoImageProviders.registerSyncBlobFile(
            safeBlobHash,
            fastPath,
            isOriginal: tier == SyncBlobTier.original,
          );
        }
        libraryStore.notifySyncedMediaUpdated();
        if (tier == SyncBlobTier.original) _originalReady(safeBlobHash);
        dlCompleted = true;
        _transferQueueTracker.markCompleted(
          itemKey: dlQueueKey,
          bytesTransferred: res.encryptedBytes!.length,
        );
        return fastPath;
      }
      final plain = await coupleSpaceStore.decryptMediaBlob(
        blobHash: safeBlobHash,
        encryptedBytes: res.encryptedBytes!,
      );
      if (plain == null || plain.isEmpty) {
        dlErrCode = 'decrypt_failed';
        return null;
      }
      final contentSha256 =
          plain.length >= CoupleLibraryBridge._isolateHashThresholdBytes
          ? await compute(_computeSha256BytesHexIsolate, plain)
          : SyncCryptoHelper.sha256BytesHex(plain);
      if (tier == SyncBlobTier.original && contentSha256 != safeBlobHash) {
        dlErrCode = 'hash_mismatch';
        return null;
      }
      if (!_isDownloadedPhotoStillAuthorized(
        sourceSpace: sourceSpace,
        sourceKeyVersion: sourceKeyVersion,
        blobHash: remoteBlobHash,
        tier: tier,
        linkedPhotoId: linkedRecord?.photoId,
        allowExplicitPrefetchHash: allowExplicitPrefetchHash,
      )) {
        dlErrCode = 'revoked_or_space_changed';
        return null;
      }
      try {
        final written = await coupleSpaceStore.syncChannel
            .invokeMapMethod<Object?, Object?>(
              'writeSyncBlob',
              <String, Object?>{
                'spaceId': sourceSpace,
                'blobHash': safeBlobHash,
                'tier': CoupleLibraryBridge._nativeWireTier(tier),
                'contentSha256': contentSha256,
                'bytes': plain,
              },
            );
        final path = (written?['path'] as String?)?.trim() ?? '';
        if (path.isNotEmpty) {
          if (!_isDownloadedPhotoStillAuthorized(
            sourceSpace: sourceSpace,
            sourceKeyVersion: sourceKeyVersion,
            blobHash: remoteBlobHash,
            tier: tier,
            linkedPhotoId: linkedRecord?.photoId,
            allowExplicitPrefetchHash: allowExplicitPrefetchHash,
          )) {
            _deleteUnauthorizedPersistedFile(path);
            dlErrCode = 'revoked_or_space_changed';
            return null;
          }
          PhotoImageProviders.registerSyncBlobFile(
            cleanKey,
            path,
            isOriginal: tier == SyncBlobTier.original,
          );
          if (safeBlobHash != cleanKey) {
            PhotoImageProviders.registerSyncBlobFile(
              safeBlobHash,
              path,
              isOriginal: tier == SyncBlobTier.original,
            );
          }
          libraryStore.notifySyncedMediaUpdated();
          if (tier == SyncBlobTier.original) _originalReady(safeBlobHash);
          dlCompleted = true;
          _transferQueueTracker.markCompleted(
            itemKey: dlQueueKey,
            bytesTransferred: res.encryptedBytes!.length,
          );
          return path;
        }
      } catch (_) {
        dlErrCode = 'write_failed';
      }
      return null;
    } finally {
      _releaseBlobDownloadSlot();
      if (markedTransferring && !dlCompleted && !_disposed) {
        _transferQueueTracker.markFailed(
          itemKey: dlQueueKey,
          reason: SyncTransferQueueTracker.friendlyFailureMessage(
            dlErrCode,
            dlErrMessage,
          ),
        );
      }
    }
  }

  /// V11.2 确保伴侣同步来的语音留声真实音频文件已通过活跃通道下载、解密并写入 `user_voice/`。
  Future<bool> ensureSyncedVoiceNoteLocal({
    required String voiceFileName,
    String? voiceCipherSha256,
  }) async {
    final cleanName = voiceFileName.trim();
    if (_disposed ||
        !coupleSpaceStore.isPaired ||
        coupleSpaceStore.activeTransport == null ||
        !VoiceNoteAttachment.isValidFileName(cleanName)) {
      return false;
    }
    final cleanCipherSha = voiceCipherSha256?.trim().toLowerCase() ?? '';
    final logicalHash = CoupleLibraryBridge.voiceRemoteBlobHashForFileName(
      cleanName,
    );
    _voiceFileNameByBlobHash[logicalHash] = cleanName;
    if (LanAddressGuard.isValidBlobHash(cleanCipherSha)) {
      final changed = _voiceCipherShaByFileName[cleanName] != cleanCipherSha;
      _voiceCipherShaByFileName[cleanName] = cleanCipherSha;
      _voiceFileNameByBlobHash[cleanCipherSha] = cleanName;
      if (changed) {
        coupleSpaceStore.requestPersist();
      }
    } else if (!LanAddressGuard.isValidBlobHash(
      _voiceCipherShaByFileName[cleanName] ?? '',
    )) {
      final persistedDiarySha = coupleSpaceStore.mergeEngine
          .findVoiceCipherSha256ByFileName(cleanName);
      if (persistedDiarySha != null &&
          LanAddressGuard.isValidBlobHash(persistedDiarySha)) {
        _voiceCipherShaByFileName[cleanName] = persistedDiarySha;
        _voiceFileNameByBlobHash[persistedDiarySha] = cleanName;
      }
    }
    final dedupKey = 'voice:$cleanName';
    if (!_inFlightBlobDownloads.add(dedupKey)) return false;
    final dlVoiceKey = 'dl:voice:$cleanName';
    _transferQueueTracker.markTransferring(
      itemKey: dlVoiceKey,
      photoId: cleanName,
      albumId: '',
      displayTitle: '伴侣发来的留声',
      tier: SyncBlobTier.voiceNote,
      direction: SyncTransferDirection.download,
      totalBytes: 0,
    );
    var voiceCompleted = false;
    String? voiceErrCode;
    String? voiceErrMessage;
    try {
      final transportKind = coupleSpaceStore.activeTransport!.kind;
      final preferredRemoteHash = logicalHash;
      var res = await coupleSpaceStore.downloadEncryptedBlob(
        blobHash: preferredRemoteHash,
        tier: SyncBlobTier.voiceNote,
      );
      // 向后兼容旧测试或非 64-hex 模拟通道以文件名作为键的回退读取
      if ((!res.ok || res.encryptedBytes == null) &&
          transportKind == SyncTransportKind.none) {
        res = await coupleSpaceStore.downloadEncryptedBlob(
          blobHash: cleanName,
          tier: SyncBlobTier.voiceNote,
        );
      }
      if (!res.ok ||
          res.encryptedBytes == null ||
          res.encryptedBytes!.length < 28) {
        voiceErrCode = res.errorCode;
        voiceErrMessage = res.errorMessage;
        return false;
      }
      var plain = await coupleSpaceStore.decryptMediaBlob(
        blobHash: logicalHash,
        encryptedBytes: res.encryptedBytes!,
      );
      if (plain == null || plain.isEmpty) {
        plain = await coupleSpaceStore.decryptMediaBlob(
          blobHash: cleanName,
          encryptedBytes: res.encryptedBytes!,
        );
      }
      if (plain == null || plain.isEmpty) {
        voiceErrCode = 'decrypt_failed';
        return false;
      }
      final saved = await VoiceNoteService.instance.writeVoiceFileBytes(
        cleanName,
        plain,
      );
      if (saved) {
        voiceCompleted = true;
        _transferQueueTracker.markCompleted(
          itemKey: dlVoiceKey,
          bytesTransferred: res.encryptedBytes!.length,
        );
      } else {
        voiceErrCode = 'write_failed';
      }
      return saved;
    } finally {
      _inFlightBlobDownloads.remove(dedupKey);
      if (!voiceCompleted && !_disposed) {
        _transferQueueTracker.markFailed(
          itemKey: dlVoiceKey,
          reason: SyncTransferQueueTracker.friendlyFailureMessage(
            voiceErrCode,
            voiceErrMessage,
          ),
        );
      }
    }
  }

  /// V11.1 从共同回收站真实救回照片：同时同步双人合并引擎并回写本地 `AlbumLibraryStore`。
  Future<bool> restoreSharedTrashedPhoto(
    String photoId, {
    bool protectAsMutualFavorite = false,
  }) async {
    if (_disposed || CoupleLibraryBridge._isUnsafeText(photoId)) return false;
    await coupleSpaceStore.restoreTrashedPhoto(photoId);
    if (protectAsMutualFavorite) {
      await coupleSpaceStore.toggleDualHeart(photoId: photoId, liked: true);
    }
    _applyingRemoteDepth += 1;
    try {
      libraryStore.applySyncedAlbumMutation(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.restoreTrashedPhoto,
          albumId: '',
          photoId: photoId,
        ),
      );
    } finally {
      _applyingRemoteDepth -= 1;
    }
    return true;
  }

  /// V11.2 从本机彻底清除已移入共同回收站的条目：
  /// 彻底清理本地 `AlbumLibraryStore` 回收站文件，并在本机视角标记隐藏防止重复出现在本机回收站视图，
  /// 同时遵守双人防误删底线（不强行抹除伴侣端独立的 30 天回收站副本）。
  Future<bool> permanentlyDeleteSharedTrashedPhoto(String photoId) async {
    if (_disposed || CoupleLibraryBridge._isUnsafeText(photoId)) return false;
    final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      photoId,
    );
    final matchingIds = <String>{photoId, canonical};
    final matchingTrashItemIds = libraryStore.trashItems
        .where(
          (item) =>
              item.kind == TrashItemKind.photo &&
              item.photo != null &&
              matchingIds.contains(item.photo!.id),
        )
        .map((item) => item.id)
        .toList(growable: false);
    if (matchingTrashItemIds.isNotEmpty) {
      await libraryStore.purgeTrashItems(matchingTrashItemIds);
    }
    final syncedRecord = coupleSpaceStore.mergeEngine.photoForMedia(canonical);
    if (syncedRecord != null && !syncedRecord.isTrashed) {
      await coupleSpaceStore.requestTrashPhoto(
        photoId: canonical,
        confirmedByBoth: true,
      );
    }
    _hiddenForMePhotoIds.add(photoId);
    _hiddenForMePhotoIds.add(canonical);
    coupleSpaceStore.requestPersist();
    await coupleSpaceStore.hidePhotoForMeOnly(photoId: canonical, hidden: true);
    return true;
  }

  /// V11.2 默契挑图「双方淘汰 -> 移入 30 天共同回收站」真实双向回写：
  /// 严格尊重策展人守护锁与挚爱保护锁，绝不对保护锁拒绝的照片强行删除本地图库副本！
  Future<int> trashTriageEliminatedPhotos({
    required String albumId,
    required List<String> photoIds,
  }) async {
    if (_disposed || photoIds.isEmpty) return 0;
    final safeIds = photoIds
        .where(
          (id) =>
              id.trim().isNotEmpty && !CoupleLibraryBridge._isUnsafeText(id),
        )
        .toList(growable: false);
    if (safeIds.isEmpty) return 0;
    final allowedIds = <String>[];
    _applyingRemoteDepth += 1;
    try {
      for (final pid in safeIds) {
        final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          pid,
        );
        final existsInEngine = coupleSpaceStore.mergeEngine.photos.containsKey(
          canonical,
        );
        final res = await coupleSpaceStore.requestTrashPhoto(
          photoId: pid,
          confirmedByBoth: true,
        );
        final blocked =
            res.outcome == MergeApplyOutcome.blockedByFavoriteProtectionLock ||
            res.outcome == MergeApplyOutcome.blockedByCuratorGuard ||
            res.outcome == MergeApplyOutcome.blockedBySecurityGuard;
        if (!blocked &&
            (res.didMutateState ||
                !coupleSpaceStore.isPaired ||
                !existsInEngine)) {
          allowedIds.add(pid);
        }
      }
      if (allowedIds.isEmpty) return 0;
      if (albumId.isNotEmpty && libraryStore.albumById(albumId) != null) {
        await libraryStore.softDeletePhotos(
          albumId: albumId,
          photoIds: allowedIds,
        );
      } else {
        for (final pid in allowedIds) {
          for (final album in libraryStore.albums) {
            if (album.photos.any((p) => p.id == pid)) {
              await libraryStore.softDeletePhotos(
                albumId: album.albumId,
                photoIds: <String>[pid],
              );
              break;
            }
          }
        }
      }
    } finally {
      _applyingRemoteDepth -= 1;
    }
    return allowedIds.length;
  }

  bool get _isApplyingRemote => _applyingRemoteDepth > 0;

  bool get isSyncActive => !_disposed && coupleSpaceStore.isPaired;
  bool get isApplyingRemote => _isApplyingRemote;
  int get outboundMutationCount => _outboundMutationCount;
  int get inboundReplayCount => _inboundReplayCount;
  int get blockedVaultMutationCount => _blockedVaultMutationCount;
  int get skippedPrivateMutationCount => _skippedPrivateMutationCount;
  int get partnerUnbindHandledCount => _partnerUnbindHandledCount;

  /// 当前成员选择「仅在我这里隐藏」的全部照片 ID 集合。
  Set<String> get hiddenForMePhotoIds {
    final merged = <String>{..._hiddenForMePhotoIds};
    final meId = coupleSpaceStore.myMemberId;
    for (final record in coupleSpaceStore.mergeEngine.photos.values) {
      if (record.hiddenByMemberIds.contains(meId)) {
        merged.add(record.photoId);
        merged.addAll(record.aliasPhotoIds);
      }
    }
    return Set<String>.unmodifiable(merged);
  }

  /// 查询指定照片是否在当前成员视角下已被「仅在我这里隐藏」。
  bool isPhotoHiddenForMe(String photoId) {
    final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      photoId,
    );
    if (_hiddenForMePhotoIds.contains(photoId) ||
        _hiddenForMePhotoIds.contains(canonical)) {
      return true;
    }
    final record = coupleSpaceStore.mergeEngine.photoForMedia(canonical);
    if (record == null) return false;
    return record.hiddenByMemberIds.contains(coupleSpaceStore.myMemberId);
  }

  /// 返回某本相册在当前成员视角下过滤掉「仅在我这里隐藏」后的可见照片列表。
  List<PhotoItem> visibleAlbumPhotos(String albumId) {
    final album = libraryStore.albumById(albumId);
    if (album == null) return const <PhotoItem>[];
    final hidden = hiddenForMePhotoIds;
    if (hidden.isEmpty) return album.photos;
    return List<PhotoItem>.unmodifiable(
      album.photos.where((p) => !hidden.contains(p.id)),
    );
  }

  /// 查询某本相册当前的空间隔离层。
  SpaceIsolationLayer layerForAlbum(String albumId) {
    final local = _albumLayers[albumId];
    if (local != null) return local;
    final synced = coupleSpaceStore.mergeEngine.albumForMedia(albumId)?.layer;
    if (synced != null) return synced;
    return defaultNewAlbumLayer;
  }

  /// 设定某本相册的空间隔离层（共管 / 个人私享 / 惊喜筹备草稿）与协作模式。
  Future<void> setAlbumIsolation({
    required String albumId,
    required SpaceIsolationLayer layer,
    AlbumCollabMode? collabMode,
    String surpriseTeaserTitle = '',
  }) async {
    CoupleLibraryBridge._assertNotVaultText(albumId, 'albumId');
    _albumLayers[albumId] = layer;
    _scheduleCacheWork();
    if (_freezeAlbumsWhenLoaded) _explicitAfterFreeze.add(albumId);
    _unbindFrozenAlbumIds.remove(albumId);
    if (layer == SpaceIsolationLayer.personal) {
      _explicitPersonalAlbumIds.add(albumId);
    } else {
      _explicitPersonalAlbumIds.remove(albumId);
    }
    if (layer != SpaceIsolationLayer.shared) {
      _purgePendingPhotoMediaForAlbum(albumId);
    }
    coupleSpaceStore.requestPersist();
    if (!isSyncActive) return;

    final album = libraryStore.albumById(albumId);
    final effectiveMode =
        collabMode ??
        (layer == SpaceIsolationLayer.surpriseDraft
            ? AlbumCollabMode.surpriseBox
            : AlbumCollabMode.equal);

    await coupleSpaceStore.configureAlbumCollab(
      albumId: albumId,
      title: album?.title ?? '',
      mode: effectiveMode,
      layer: layer,
      surpriseTeaserTitle: surpriseTeaserTitle,
    );
    if (layer == SpaceIsolationLayer.shared) {
      final inFlight = _backfillInFlight;
      if (inFlight != null) await inFlight;
      await triggerInitialBackfillIfNeeded(force: true);
    }
  }

  /// 一键揭晓惊喜盲盒相册并补推该相册全部公开照片的元数据与加密缩略图/原图 Blob：
  /// 筹备期（`surpriseDraft`）严禁外发任何媒体二进制，仅在揭晓瞬间由本方法安全补推。
  Future<bool> revealSurpriseAlbumAndSync(String albumId) async {
    CoupleLibraryBridge._assertNotVaultText(albumId, 'albumId');
    _albumLayers[albumId] = SpaceIsolationLayer.shared;
    if (_freezeAlbumsWhenLoaded) _explicitAfterFreeze.add(albumId);
    _explicitPersonalAlbumIds.remove(albumId);
    _unbindFrozenAlbumIds.remove(albumId);
    coupleSpaceStore.requestPersist();
    final res = await coupleSpaceStore.revealSurpriseAlbum(albumId);
    if (isSyncActive) {
      final spaceId = coupleSpaceStore.space.spaceId;
      final album = libraryStore.albumById(albumId);
      if (album != null) {
        for (final photo in album.photos) {
          if (!_isSafePhotoForSync(photo)) continue;
          final effectiveSha = (photo.sha256 ?? '').trim();
          final canonicalId = coupleSpaceStore.mergeEngine
              .resolveCanonicalPhotoId(photo.id);
          if (!coupleSpaceStore.mergeEngine.photos.containsKey(canonicalId)) {
            final motion = await _motionDescriptor(photo, albumId);
            if (!_isCurrentSpace(spaceId) || layerForAlbum(albumId) != SpaceIsolationLayer.shared) return false;
            await coupleSpaceStore.addPhoto(
              photoId: photo.id,
              editFields: photoEditDelta(null, photo),
              albumId: albumId,
              motion: motion,
              sha256: effectiveSha,
              caption: photo.caption,
              location: photo.location,
              dateLabel: photo.dateLabel,
              timeLabel: CoupleLibraryBridge._sourcePhotoTimeLabel(photo),
              weatherTag: photo.weatherTag,
              takenAtMs: photo.effectiveTakenAtMs,
              fileSizeBytes: photo.fileSizeBytes ?? 0,
              layerOverride: SpaceIsolationLayer.shared,
            );
          }
          if (coupleSpaceStore.activeTransport == null) {
            _registerPendingPhotoMediaTiersIfEligible(
              spaceId: spaceId,
              albumId: albumId,
              photo: photo,
            );
          }
          _scheduleBackgroundSha256BackfillAndUpload(
            albumId: albumId,
            photo: photo,
            layer: SpaceIsolationLayer.shared,
            allowMediaUpload: true,
          );
        }
      }
    }
    return res.didMutateState ||
        coupleSpaceStore.mergeEngine.albums[albumId]?.isSurpriseRevealed ==
            true;
  }

  /// 等待全部已排队的本地变更同步编码任务完成（测试与退出前刷盘用）。
  Future<void> flushPendingBridgeTasks() => _outboundTaskQueue;

  // ==================== 业务高阶桥接方法（保护锁 / 双心 / 悄悄话 / 留声 / 百事志 / 胶囊） ====================

  /// 带挚爱保护锁与策展人守护校验的删除入口：
  /// - 命中保护锁时**绝不删除原图**；若 [hideForMeWhenBlocked] 为 true 则自动改走「仅在我这里隐藏」；
  /// - 允许删除时移入本地 30 天回收站并自动同步至双人共同回收站。
  Future<BridgeDeletePhotoResult> requestDeletePhotoWithGuard({
    required String albumId,
    required String photoId,
    bool confirmedByBoth = false,
    bool hideForMeWhenBlocked = false,
    String reason = '',
  }) async {
    final decision = coupleSpaceStore.mergeEngine.evaluateDeleteGuard(
      photoId: photoId,
      actorMemberId: coupleSpaceStore.myMemberId,
      confirmedByBoth: confirmedByBoth,
    );

    if (!decision.isAllowed) {
      var hiddenApplied = false;
      if (hideForMeWhenBlocked && decision.suggestsHideForMeOnly) {
        await hidePhotoForMeOnly(albumId: albumId, photoId: photoId);
        hiddenApplied = true;
      }
      return BridgeDeletePhotoResult(
        deleted: false,
        decision: decision,
        hiddenForMeOnly: hiddenApplied,
        message: hiddenApplied
            ? '已触发挚爱保护锁，已改为「仅在我这里隐藏」，伴侣端不受影响'
            : '触发保护锁：该照片受珍藏或策展人守护，无法直接删除',
      );
    }

    if (confirmedByBoth) {
      _pendingConfirmedTrashIds.add(photoId);
    }
    String? batchId;
    try {
      batchId = await libraryStore.softDeletePhotos(
        albumId: albumId,
        photoIds: <String>[photoId],
      );
      await flushPendingBridgeTasks();
    } finally {
      _pendingConfirmedTrashIds.remove(photoId);
    }
    return BridgeDeletePhotoResult(
      deleted: batchId != null,
      decision: DeleteGuardDecision.allowedSoftTrash,
      trashBatchId: batchId,
      message: '已移入 30 天共同回收站',
    );
  }

  /// 温情出口：「仅在我这里隐藏」照片（对伴侣端相册 100% 无感）。
  Future<void> hidePhotoForMeOnly({
    required String albumId,
    required String photoId,
    bool hidden = true,
  }) async {
    if (CoupleLibraryBridge._isUnsafeText(albumId) ||
        CoupleLibraryBridge._isUnsafeText(photoId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      photoId,
    );
    if (hidden) {
      _hiddenForMePhotoIds.add(photoId);
      if (canonical.isNotEmpty) {
        _hiddenForMePhotoIds.add(canonical);
      }
    } else {
      _hiddenForMePhotoIds.remove(photoId);
      if (canonical.isNotEmpty) {
        _hiddenForMePhotoIds.remove(canonical);
      }
    }
    libraryStore.setHiddenSearchIds(hiddenForMePhotoIds);
    coupleSpaceStore.requestPersist();
    if (!isSyncActive || !_isAlbumDeliverable(albumId)) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.hidePhotoForMeOnly(
        photoId: photoId,
        hidden: hidden,
      );
    });
  }

  /// 收藏双心协同写入（同步本地 `MemoryInteractionStore` 持久化布尔收藏与双人 `CoupleSpaceStore`）。
  Future<void> toggleFavoriteHeart({
    required String albumId,
    required String photoId,
    required bool liked,
  }) async {
    if (CoupleLibraryBridge._isUnsafeText(albumId) ||
        CoupleLibraryBridge._isUnsafeText(photoId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    interactionStore?.setFavorite(photoId, liked);
    if (!isSyncActive || !_isAlbumDeliverable(albumId)) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.toggleDualHeart(photoId: photoId, liked: liked);
    });
  }

  /// 解析本地图库中指定照片的所属相册与隔离层（供 `CoupleSpaceStore` 出站日记/高亮/图钉/同屏 Fail-Closed 校验）。
  ({String albumId, SpaceIsolationLayer layer, bool isDeliverable})?
  _resolveLocalPhotoLayer(String photoId) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty || CoupleLibraryBridge._isUnsafeText(cleanId)) {
      return null;
    }
    final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      cleanId,
    );
    for (final album in libraryStore.albums) {
      for (final photo in album.photos) {
        if (photo.id == cleanId || photo.id == canonical) {
          if (!_isSafePhotoForSync(photo)) {
            return (
              albumId: album.albumId,
              layer: SpaceIsolationLayer.personal,
              isDeliverable: false,
            );
          }
          final layer = layerForAlbum(album.albumId);
          return (
            albumId: album.albumId,
            layer: layer,
            isDeliverable: _isAlbumDeliverable(album.albumId),
          );
        }
      }
    }
    final synced = coupleSpaceStore.mergeEngine.photoForMedia(canonical);
    if (synced != null) {
      final layer = synced.albumId.isNotEmpty
          ? layerForAlbum(synced.albumId)
          : synced.layer;
      final deliverable =
          synced.layer == SpaceIsolationLayer.shared &&
          (synced.albumId.isEmpty || _isAlbumDeliverable(synced.albumId));
      return (
        albumId: synced.albumId,
        layer: layer,
        isDeliverable: deliverable,
      );
    }
    return null;
  }

  /// 供前端页面判断目标照片是否允许向伴侣同步（非私享、非未揭晓惊喜盲盒、非暗室路径）。
  bool canSyncPhotoToPartner({required String photoId, String? albumId}) {
    if (!isSyncActive) return false;
    final cleanPhotoId = photoId.trim();
    if (cleanPhotoId.isEmpty ||
        CoupleLibraryBridge._isUnsafeText(cleanPhotoId)) {
      return false;
    }
    final cleanAlbumId = albumId?.trim() ?? '';
    if (cleanAlbumId.isNotEmpty) {
      if (CoupleLibraryBridge._isUnsafeText(cleanAlbumId)) return false;
      if (!_isAlbumDeliverable(cleanAlbumId)) return false;
      final album = libraryStore.albumById(cleanAlbumId);
      if (album != null) {
        for (final p in album.photos) {
          if (p.id == cleanPhotoId && !_isSafePhotoForSync(p)) {
            return false;
          }
        }
      }
      return true;
    }
    final resolved = _resolveLocalPhotoLayer(cleanPhotoId);
    return resolved != null &&
        resolved.isDeliverable &&
        resolved.layer == SpaceIsolationLayer.shared;
  }

  /// 照片背面写悄悄话并同步为双人不可变交换日记（共享 `entryId == noteId` 支撑后续双向高亮精准映射）。
  Future<void> addWhisperAndSync({
    required String albumId,
    required String photoId,
    required String author,
    required String text,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (CoupleLibraryBridge._isUnsafeText(albumId) ||
        CoupleLibraryBridge._isUnsafeText(photoId) ||
        CoupleLibraryBridge._isUnsafeText(trimmed)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final canSync = isSyncActive && _isAlbumDeliverable(albumId);
    final sharedEntryId = canSync
        ? 'dia_${coupleSpaceStore.myDeviceId}_${coupleSpaceStore.currentNowMs()}_${++_localWhisperSyncSeq}'
        : null;
    interactionStore?.addWhisper(
      photoId: photoId,
      author: author,
      text: trimmed,
      noteId: sharedEntryId,
    );
    if (!canSync) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.appendExchangeDiary(
        photoId: photoId,
        entryId: sharedEntryId,
        albumId: albumId,
        text: trimmed,
      );
    });
  }

  /// 照片背面更新悄悄话高亮，并在公开共享层且关联交换日记时同步下发 `diaryHighlightUpdate`。
  Future<void> updateWhisperHighlightsAndSync({
    required String albumId,
    required String photoId,
    required WhisperNote note,
    required List<TextHighlightSpan> highlights,
  }) async {
    if (CoupleLibraryBridge._isUnsafeText(albumId) ||
        CoupleLibraryBridge._isUnsafeText(photoId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    interactionStore?.updateWhisperHighlights(
      photoId: photoId,
      note: note,
      highlights: highlights,
    );
    if (!isSyncActive || !_isAlbumDeliverable(albumId)) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    final cleanEntryId = note.noteId.trim();
    if (cleanEntryId.isEmpty ||
        coupleSpaceStore.mergeEngine.diaryEntryById(cleanEntryId) == null) {
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.updateExchangeDiaryHighlights(
        photoId: photoId,
        entryId: cleanEntryId,
        albumId: albumId,
        highlights: highlights,
      );
    });
  }

  /// 照片背面挂载语音留声并同步至双人交换留声流。
  Future<void> attachVoiceNoteAndSync({
    required String albumId,
    required String photoId,
    required VoiceNoteAttachment voiceNote,
  }) async {
    if (!VoiceNoteAttachment.isValidFileName(voiceNote.voiceFileName) ||
        CoupleLibraryBridge._isUnsafeText(albumId) ||
        CoupleLibraryBridge._isUnsafeText(photoId) ||
        CoupleLibraryBridge._isUnsafeText(voiceNote.voiceFileName)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    interactionStore?.setVoiceNote(photoId, voiceNote);
    if (!isSyncActive || !_isAlbumDeliverable(albumId)) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      final transport = coupleSpaceStore.activeTransport;
      bool authorized() =>
          _canSendPhoto(spaceId, albumId) &&
          identical(transport, coupleSpaceStore.activeTransport);
      _outboundMutationCount += 1;
      String voiceCipherSha256 = '';
      Uint8List? encryptedVoice;
      final logicalHash = CoupleLibraryBridge.voiceRemoteBlobHashForFileName(
        voiceNote.voiceFileName,
      );
      _voiceFileNameByBlobHash[logicalHash] = voiceNote.voiceFileName;
      // R2-NS-08: 对共管层（shared）离线态也执行加密计算 voiceCipherSha256 并持久化映射，
      if (layerForAlbum(albumId) == SpaceIsolationLayer.shared) {
        final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
          voiceNote.voiceFileName,
        );
        if (!authorized()) return;
        if (voiceBytes != null && voiceBytes.isNotEmpty) {
          encryptedVoice = await coupleSpaceStore.encryptMediaBlob(
            blobHash: logicalHash,
            plainBytes: voiceBytes,
          );
          if (!authorized()) return;
          if (encryptedVoice != null && encryptedVoice.length >= 28) {
            voiceCipherSha256 = SyncCryptoHelper.sha256BytesHex(encryptedVoice);
            _voiceCipherShaByFileName[voiceNote.voiceFileName] =
                voiceCipherSha256;
            _voiceFileNameByBlobHash[voiceCipherSha256] =
                voiceNote.voiceFileName;
          }
        }
      }
      if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(albumId)) return;
      await coupleSpaceStore.appendExchangeDiary(
        photoId: photoId,
        albumId: albumId,
        voiceBlobHash: voiceNote.voiceFileName,
        voiceCipherSha256: voiceCipherSha256,
        voiceDurationMs: voiceNote.durationMs,
        waveformBars: voiceNote.waveformBars,
      );
      if (!authorized()) return;
      if (encryptedVoice != null && encryptedVoice.length >= 28) {
        await _uploadOrQueueSharedVoiceBlob(
          voiceFileName: voiceNote.voiceFileName,
          logicalHash: logicalHash,
          voiceCipherSha256: voiceCipherSha256,
          encryptedVoice: encryptedVoice,
        );
      } else if (layerForAlbum(albumId) == SpaceIsolationLayer.shared) {
        _pendingVoiceUploadFileNames.add(voiceNote.voiceFileName);
        coupleSpaceStore.requestPersist();
      }
    });
  }

  /// 100 件恋爱小事打卡并同步双视角感言。
  Future<void> completeBucketWithPerspective({
    required String itemId,
    required String note,
    String moodTag = '',
    String? linkedPhotoId,
    String? albumId,
  }) async {
    if (CoupleLibraryBridge._isUnsafeText(itemId) ||
        CoupleLibraryBridge._isUnsafeText(note) ||
        (linkedPhotoId != null &&
            CoupleLibraryBridge._isUnsafeText(linkedPhotoId))) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    await ritualsStore?.completeBucketItem(
      itemId: itemId,
      photoId: linkedPhotoId,
      albumId: albumId,
      note: note,
    );
    if (!_isCurrentSpace(sourceSpaceId)) return;
    await _enqueueOutbound((spaceId) async {
      _outboundMutationCount += 1;
      await coupleSpaceStore.upsertBucketPerspective(
        bucketItemId: itemId,
        note: note,
        moodTag: moodTag,
        completed: true,
        linkedPhotoId: linkedPhotoId ?? '',
      );
    });
  }

  /// 创建并远程投递未拆封火漆时间胶囊（正文、印章样式、纪念日、附图引用与留声均经空间主密钥端到端加密密封，严禁明文 Base64 传输）。
  Future<void> deliverTimeCapsuleAndSync({
    required String title,
    required String body,
    required DateTime unlockAt,
    String senderLabel = '',
    WaxSealStyle sealStyle = WaxSealStyle.amberHearts,
    String? linkedAnniversaryTitle,
    List<String> attachedPhotoPaths = const <String>[],
    VoiceNoteAttachment? voiceNote,
  }) async {
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final sourceTransport = coupleSpaceStore.activeTransport;
    final cleanAnniv = linkedAnniversaryTitle?.trim() ?? '';
    if (CoupleLibraryBridge._isUnsafeText(title) ||
        CoupleLibraryBridge._isUnsafeText(body) ||
        (cleanAnniv.isNotEmpty &&
            CoupleLibraryBridge._isUnsafeText(cleanAnniv))) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final safePhotos = <String>[];
    for (final raw in attachedPhotoPaths) {
      final p = raw.trim();
      if (p.isEmpty ||
          CoupleLibraryBridge._isVaultPath(p) ||
          CoupleLibraryBridge._isUnsafeText(p)) {
        if (p.isNotEmpty) _blockedVaultMutationCount += 1;
        continue;
      }
      if (!safePhotos.contains(p)) safePhotos.add(p);
    }
    VoiceNoteAttachment? safeVoice = voiceNote;
    if (safeVoice != null &&
        (!VoiceNoteAttachment.isValidFileName(safeVoice.voiceFileName) ||
            CoupleLibraryBridge._isVaultPath(safeVoice.voiceFileName) ||
            CoupleLibraryBridge._isUnsafeText(safeVoice.voiceFileName))) {
      _blockedVaultMutationCount += 1;
      safeVoice = null;
    }

    final created = await ritualsStore?.createTimeCapsule(
      title: title,
      body: body,
      unlockAt: unlockAt,
      sealStyle: sealStyle,
      senderLabel: senderLabel,
      attachedPhotoPaths: safePhotos,
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      voiceNote: safeVoice,
      libraryStore: libraryStore,
    );
    if (!_isCurrentSpace(sourceSpaceId) ||
        !identical(sourceTransport, coupleSpaceStore.activeTransport)) {
      return;
    }
    final capsuleId =
        created?.id ?? 'cap_${DateTime.now().millisecondsSinceEpoch}';
    await _deliverSealedTimeCapsuleToPartnerInternal(
      capsuleId: capsuleId,
      title: title,
      body: body,
      unlockAt: unlockAt,
      senderLabel: senderLabel,
      sealStyle: sealStyle,
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      safePhotos: safePhotos,
      safeVoice: safeVoice,
    );
  }

  /// R2-P1-APP-03: 将已有本地时光胶囊统一通过 Bridge 加密密封并寄给伴侣：
  /// 严守可移植附图路径过滤（绝不外泄本机绝对路径）、完整透传 `sealStyle`/`linkedAnniversaryTitle`、
  /// 语音统一加密计算 `voiceCipherSha256` 并在离线/未连线时自动入队 `_pendingVoiceUploadFileNames` 供连线补传。
  Future<bool> deliverExistingTimeCapsuleToPartner(
    TimeCapsuleEntry capsule,
  ) async {
    if (!isSyncActive) return false;
    final cleanAnniv = capsule.linkedAnniversaryTitle?.trim() ?? '';
    if (CoupleLibraryBridge._isUnsafeText(capsule.title) ||
        CoupleLibraryBridge._isUnsafeText(capsule.body) ||
        (cleanAnniv.isNotEmpty &&
            CoupleLibraryBridge._isUnsafeText(cleanAnniv))) {
      _blockedVaultMutationCount += 1;
      return false;
    }
    final safePhotos = <String>[];
    for (final raw in capsule.attachedPhotoPaths) {
      final p = raw.trim();
      if (p.isEmpty ||
          CoupleLibraryBridge._isVaultPath(p) ||
          CoupleLibraryBridge._isUnsafeText(p)) {
        if (p.isNotEmpty) _blockedVaultMutationCount += 1;
        continue;
      }
      if (!safePhotos.contains(p)) safePhotos.add(p);
    }
    VoiceNoteAttachment? safeVoice = capsule.voiceNote;
    if (safeVoice != null &&
        (!VoiceNoteAttachment.isValidFileName(safeVoice.voiceFileName) ||
            CoupleLibraryBridge._isVaultPath(safeVoice.voiceFileName) ||
            CoupleLibraryBridge._isUnsafeText(safeVoice.voiceFileName))) {
      _blockedVaultMutationCount += 1;
      safeVoice = null;
    }
    return _deliverSealedTimeCapsuleToPartnerInternal(
      capsuleId: capsule.id,
      title: capsule.title,
      body: capsule.body,
      unlockAt: DateTime.fromMillisecondsSinceEpoch(capsule.unlockAtMs),
      senderLabel: capsule.senderLabel,
      sealStyle: capsule.sealStyle,
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      safePhotos: safePhotos,
      safeVoice: safeVoice,
    );
  }

  Future<bool> _handleStoreDeliverTimeCapsule({
    required String capsuleId,
    required String title,
    required String body,
    required DateTime unlockAt,
    required String senderLabel,
    required String sealStyleKey,
    String? linkedAnniversaryTitle,
    required List<String> attachedPhotoPaths,
    Map<String, Object?>? voiceNoteJson,
  }) async {
    if (!isSyncActive) return false;
    final cleanAnniv = linkedAnniversaryTitle?.trim() ?? '';
    if (CoupleLibraryBridge._isUnsafeText(title) ||
        CoupleLibraryBridge._isUnsafeText(body) ||
        (cleanAnniv.isNotEmpty &&
            CoupleLibraryBridge._isUnsafeText(cleanAnniv))) {
      _blockedVaultMutationCount += 1;
      return false;
    }
    final safePhotos = <String>[];
    for (final raw in attachedPhotoPaths) {
      final p = raw.trim();
      if (p.isEmpty ||
          CoupleLibraryBridge._isVaultPath(p) ||
          CoupleLibraryBridge._isUnsafeText(p)) {
        if (p.isNotEmpty) _blockedVaultMutationCount += 1;
        continue;
      }
      if (!safePhotos.contains(p)) safePhotos.add(p);
    }
    VoiceNoteAttachment? safeVoice = voiceNoteJson == null
        ? null
        : VoiceNoteAttachment.fromJson(voiceNoteJson);
    if (safeVoice != null &&
        (!VoiceNoteAttachment.isValidFileName(safeVoice.voiceFileName) ||
            CoupleLibraryBridge._isVaultPath(safeVoice.voiceFileName) ||
            CoupleLibraryBridge._isUnsafeText(safeVoice.voiceFileName))) {
      _blockedVaultMutationCount += 1;
      safeVoice = null;
    }
    return _deliverSealedTimeCapsuleToPartnerInternal(
      capsuleId: capsuleId,
      title: title,
      body: body,
      unlockAt: unlockAt,
      senderLabel: senderLabel,
      sealStyle: WaxSealStyle.fromStorage(sealStyleKey),
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      safePhotos: safePhotos,
      safeVoice: safeVoice,
    );
  }
}
