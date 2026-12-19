part of '../couple_library_bridge.dart';

/// V12.0 M4 (`F-05`) 实时传输队列管理、网速跟踪与失败单张断点重传扩展。
extension CoupleLibraryBridgePart08 on CoupleLibraryBridge {
  ValueListenable<SyncTransferQueueSnapshot> get transferQueueListenable =>
      _transferQueueTracker.notifier;

  String _resolveQueueDisplayTitle(PhotoItem photo, String albumId) {
    final cap = photo.caption.trim();
    if (cap.isNotEmpty) return cap;
    final loc = photo.location.trim();
    if (loc.isNotEmpty) return loc;
    final album = libraryStore.albumById(albumId);
    if (album != null && album.title.trim().isNotEmpty) {
      return '${album.title.trim()} 照片';
    }
    return '照片回忆';
  }

  void _syncTransferQueueConnectionBanner() {
    if (_disposed) return;
    final active = coupleSpaceStore.activeTransport;
    final lanRunning =
        active is LanRealtimeTransport && active.isServerRunning;
    final lanConnected =
        active is LanRealtimeTransport && coupleSpaceStore.hasLiveConnectedPeer;
    _transferQueueTracker.setAutoConnectionState(
      autoDiscoveryActive:
          coupleSpaceStore.isPaired &&
          !coupleSpaceStore.isOutboundSyncBlocked &&
          lanRunning,
      autoConnectedViaLan: coupleSpaceStore.isPaired && lanConnected,
    );
  }

  void _registerActiveBlobUploadKey({
    required String itemKey,
    required String blobHash,
    required SyncBlobTier tier,
  }) {
    if (_disposed) return;
    final cleanHash = blobHash.trim().toLowerCase();
    if (cleanHash.isEmpty) return;
    _activeTransferKeyByBlob['$cleanHash|${tier.storageValue}'] = itemKey;
  }

  void _unregisterActiveBlobUploadKey({
    required String blobHash,
    required SyncBlobTier tier,
  }) {
    final cleanHash = blobHash.trim().toLowerCase();
    if (cleanHash.isEmpty) return;
    _activeTransferKeyByBlob.remove('$cleanHash|${tier.storageValue}');
  }

  void _handleTransportBlobDownloadProgress(
    String hash, SyncBlobTier tier, int transferred, int total, int resumed,
  ) {
    if (_disposed) return;
    _transferQueueTracker.updateByteProgress(
      itemKey: 'dl:$hash|${tier.storageValue}',
      transferredBytes: transferred, totalBytes: total, resumedFromBytes: resumed,
    );
  }

  void _handleTransportBlobUploadProgress(
    String blobHash,
    SyncBlobTier tier,
    int sentBytes,
    int totalBytes,
    int resumedFromBytes,
  ) {
    if (_disposed) return;
    final cleanHash = blobHash.trim().toLowerCase();
    final itemKey = _activeTransferKeyByBlob['$cleanHash|${tier.storageValue}'];
    if (itemKey == null || itemKey.isEmpty) return;
    _transferQueueTracker.updateByteProgress(
      itemKey: itemKey,
      transferredBytes: sentBytes,
      totalBytes: totalBytes,
      resumedFromBytes: resumedFromBytes,
    );
  }

  /// 重试传输队列中的失败单张条目前置入口（含断点续传偏移保留）。
  Future<bool> retryTransferQueueItem(String itemKey) async {
    if (_disposed || !coupleSpaceStore.isPaired) return false;
    final cleanKey = itemKey.trim();
    if (cleanKey.isEmpty) return false;

    SyncTransferQueueItem? target;
    for (final item in _transferQueueTracker.notifier.value.items) {
      if (item.itemKey == cleanKey) {
        target = item;
        break;
      }
    }
    if (target == null || target.status != SyncTransferItemStatus.failed) return false;

    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;

    // 尝试在未连线时主动拉起免扫码重扫建连
    var transport = coupleSpaceStore.activeTransport;
    if (!_isTransportReadyForMediaUpload(transport)) {
      await coupleSpaceStore.ensureLanListeningOrRescan();
      transport = coupleSpaceStore.activeTransport;
    }

    if (_disposed || !_isCurrentSpace(spaceId) || coupleSpaceStore.isOutboundSyncBlocked) {
      return false;
    }
    if (_heldUploads.containsKey(cleanKey)) {
      return _continueRecoveredUpload(cleanKey, transport);
    }

    if (target.direction == SyncTransferDirection.download) {
      if (target.tier == SyncBlobTier.voiceNote) {
        final ok = await ensureSyncedVoiceNoteLocal(
          voiceFileName: target.photoId,
        );
        return ok;
      }
      final blobHash = target.itemKey.startsWith('dl:')
          ? target.itemKey.substring(3).split('|').first
          : target.photoId;
      final path = await ensureSyncedPhotoBlobLocal(
        blobKey: blobHash,
        tier: target.tier,
      );
      return path != null && path.isNotEmpty;
    }

    if (target.tier == SyncBlobTier.voiceNote) {
      final voiceFileName = target.photoId;
      _pendingVoiceUploadFileNames.add(voiceFileName);
      _transferQueueTracker.markTransferring(
        itemKey: target.itemKey,
        photoId: voiceFileName,
        albumId: target.albumId,
        displayTitle: target.displayTitle,
        tier: SyncBlobTier.voiceNote,
        direction: SyncTransferDirection.upload,
        totalBytes: target.totalBytes,
      );
      await _backfillPendingSharedVoiceBlobs();
      final stillPending = _pendingVoiceUploadFileNames.contains(voiceFileName);
      if (stillPending) {
        _transferQueueTracker.markFailed(
          itemKey: target.itemKey,
          reason: SyncTransferQueueTracker.friendlyFailureMessage(
            transport == null ? 'not_connected' : 'retry_pending',
            null,
          ),
        );
      } else {
        _transferQueueTracker.markCompleted(
          itemKey: target.itemKey,
          bytesTransferred: target.totalBytes,
        );
      }
      return !stillPending;
    }

    if (!_isTransportReadyForMediaUpload(transport)) {
      _transferQueueTracker.markFailed(
        itemKey: target.itemKey,
        reason: SyncTransferQueueTracker.friendlyFailureMessage(
          'no_connected_peer',
          null,
        ),
      );
      return false;
    }

    final photo = _findActiveLocalPhoto(
      albumId: target.albumId,
      photoId: target.photoId,
    );
    if (photo == null) {
      _transferQueueTracker.removeForPhoto(target.photoId);
      return false;
    }
    final canonicalId = _canonicalPhotoIdForMedia(photo.id);
    final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
    final effectiveSha = (photo.sha256?.trim().isNotEmpty == true)
        ? photo.sha256!.trim()
        : (existingRecord?.sha256.trim() ?? '');
    final logicalBlobKey = CoupleLibraryBridge._thumbBlobTrackingKey(
      effectiveSha,
      photo.id,
    );
    if (logicalBlobKey.isEmpty) return false;

    final outcome = await _uploadSinglePhotoTierBlob(
      spaceId: spaceId,
      albumId: target.albumId,
      photo: photo,
      logicalBlobKey: logicalBlobKey,
      tier: target.tier,
      transport: transport!,
      forceReupload: true,
    );
    return outcome.uploaded;
  }

  /// 一键重传队列中所有失败的照片或留声，返回本次重传成功数量。
  Future<int> retryAllFailedTransferItems() async {
    if (_disposed || !coupleSpaceStore.isPaired) return 0;
    final failedKeys = _transferQueueTracker.notifier.value.items
        .where((item) => item.status == SyncTransferItemStatus.failed)
        .map((item) => item.itemKey)
        .toList(growable: false);
    if (failedKeys.isEmpty) return 0;
    var succeeded = 0;
    for (final key in failedKeys) {
      if (_disposed || !coupleSpaceStore.isPaired) break;
      if (await retryTransferQueueItem(key)) {
        succeeded++;
      }
    }
    return succeeded;
  }

  /// 清理传输队列中已完成的记录。
  void clearCompletedTransferItems() {
    _transferQueueTracker.clearCompleted();
  }
}
