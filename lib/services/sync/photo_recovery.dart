part of 'couple_library_bridge.dart';

extension PhotoRecovery on CoupleLibraryBridge {
  String? _uploadScope(_PhotoTierUploadState state, PhotoItem photo) {
    final partner = coupleSpaceStore.space.partner;
    final hash = photo.sha256?.toLowerCase() ?? '';
    if (partner == null ||
        partner.devices.isEmpty ||
        !LanAddressGuard.isValidBlobHash(hash)) {
      return null;
    }
    return SyncCryptoHelper.sha256Hex(
      jsonEncode([
        state.spaceId,
        partner.memberId,
        partner.devices.map((d) => d.deviceId).toList()..sort(),
        state.albumId,
        state.photoId,
        state.tier.storageValue,
        hash,
      ]),
    );
  }

  Map<String, String> _exportUploadScopes() => {
    for (final e in _activeUploadScopes.entries)
      if (_photoMediaUploads[e.key]?.isPending == true) e.key: e.value,
    ..._heldUploads,
  };

  void _resetRecovery() {
    _heldUploads.clear();
    _cancelledUploads.clear();
    _activeUploadScopes.clear();
    _transferQueueTracker.reset();
  }

  void _restoreUploadScopes(Map<String, dynamic> data) {
    _resetRecovery();
    final scopes = data['uploadScopes'];
    if (scopes is! Map) return;
    for (final entry in scopes.entries) {
      final key = entry.key, scope = entry.value;
      if (key is String && _photoMediaUploads[key]?.isPending == true) {
        _heldUploads[key] =
            scope is String && LanAddressGuard.isValidBlobHash(scope)
            ? scope
            : '';
      }
    }
    final cancelled = data['cancelledUploads'];
    if (cancelled is List) {
      _cancelledUploads.addAll(
        cancelled.whereType<String>().where(_heldUploads.containsKey),
      );
    }
  }

  PhotoItem? _recoverablePhoto(String key) {
    final store = coupleSpaceStore;
    final state = _photoMediaUploads[key];
    if (_disposed ||
        !libraryStore.isLoaded ||
        libraryStore.loadFailed ||
        libraryStore.isStorageFrozen ||
        store.loadFailed ||
        store.isStorageFrozen ||
        store.isOutboundSyncBlocked ||
        state == null ||
        !state.isPending ||
        _cancelledUploads.contains(key) ||
        !_isCurrentSpace(state.spaceId) ||
        !store.isPaired ||
        !_heldUploads.containsKey(key) ||
        layerForAlbum(state.albumId) != SpaceIsolationLayer.shared ||
        isPhotoHiddenForMe(state.photoId)) {
      return null;
    }
    final record = store.mergeEngine.photoForMedia(state.photoId);
    final album = store.mergeEngine.albumForMedia(state.albumId);
    if (album?.isSealedSurprise == true ||
        album?.layer == SpaceIsolationLayer.personal ||
        (record != null &&
            (!_visibleMotionRecord(record) ||
                record.albumId != state.albumId))) {
      return null;
    }
    final photo = _findActiveLocalPhoto(
      albumId: state.albumId,
      photoId: state.photoId,
    );
    if (photo == null ||
        !_isSafePhotoForSync(photo) ||
        isPhotoHiddenForMe(photo.id) ||
        photo.assetPath.startsWith(PhotoImageProviders.syncBlobScheme) ||
        _canonicalPhotoIdForMedia(photo.id) != state.photoId ||
        _uploadScope(state, photo) != _heldUploads[key]) {
      return null;
    }
    return photo;
  }

  /// A recovered intent does not establish any reusable ciphertext offset.
  bool isRecoveredUpload(String key) => _recoverablePhoto(key) != null;

  void _syncRecoveredQueue() {
    if (_disposed || _heldUploads.isEmpty) return;
    final visible = {
      for (final i in _transferQueueTracker.notifier.value.items) i.itemKey,
    };
    for (final key in _heldUploads.keys.toList()) {
      final photo = _recoverablePhoto(key);
      if (photo == null) {
        _transferQueueTracker.removeItem(key);
        continue;
      }
      if (visible.contains(key)) continue;
      final state = _photoMediaUploads[key]!;
      _transferQueueTracker.enqueueOrUpdate(
        itemKey: key,
        photoId: photo.id,
        albumId: state.albumId,
        displayTitle: _resolveQueueDisplayTitle(photo, state.albumId),
        tier: state.tier,
        direction: SyncTransferDirection.upload,
        totalBytes: state.tier == SyncBlobTier.original
            ? photo.fileSizeBytes ?? 0
            : 0,
        status: SyncTransferItemStatus.failed,
      );
      _transferQueueTracker.markFailed(
        itemKey: key,
        reason: '上次传输未完成，继续时可能需要重新发送',
      );
    }
  }

  /// Cancel a held upload only. This cannot recall bytes already sent.
  Future<bool> cancelRecoveredUpload(String key) async {
    if (_recoverablePhoto(key) == null || !_restartingUploads.add(key)) {
      return false;
    }
    final scope = _heldUploads[key];
    try {
      _cancelledUploads.add(key);
      if (!await coupleSpaceStore.flushChanges() ||
          _disposed ||
          _heldUploads[key] != scope) {
        _cancelledUploads.remove(key);
        if (!_disposed) _syncRecoveredQueue();
        return false;
      }
      _transferQueueTracker.removeItem(key);
      return true;
    } finally {
      _restartingUploads.remove(key);
    }
  }

  Future<bool> _continueRecoveredUpload(
    String key,
    CoupleSyncTransport? transport,
  ) async {
    final photo = _recoverablePhoto(key);
    final state = _photoMediaUploads[key];
    if (photo == null ||
        state == null ||
        transport == null ||
        !_isTransportReadyForMediaUpload(transport) ||
        !_eligiblePhotoMediaTiersForPolicy(
          coupleSpaceStore.space.bandwidthPolicy,
        ).contains(state.tier) ||
        !_restartingUploads.add(key)) {
      return false;
    }
    final scope = _heldUploads[key]!;
    try {
      // A cached photo digest can outlive the bytes at its old path.
      final verified = await compute(
        defaultLocalMediaFileVerifier,
        photo.assetPath,
      );
      if (!verified.isHealthy ||
          verified.sha256 != photo.sha256?.toLowerCase() ||
          _recoverablePhoto(key)?.assetPath != photo.assetPath ||
          _heldUploads[key] != scope ||
          !identical(transport, coupleSpaceStore.activeTransport)) {
        if (!_disposed &&
            _heldUploads[key] == scope &&
            _recoverablePhoto(key) != null) {
          _transferQueueTracker.markFailed(
            itemKey: key,
            reason: '文件或连接已变化，请检查后重试',
          );
        }
        return false;
      }
      _heldUploads.remove(key);
      _activeUploadScopes[key] = scope;
      final result = await _uploadSinglePhotoTierBlob(
        spaceId: state.spaceId,
        albumId: state.albumId,
        photo: photo,
        logicalBlobKey: photo.sha256!.toLowerCase(),
        tier: state.tier,
        transport: transport,
        forceReupload: true,
      );
      return result.uploaded;
    } finally {
      _restartingUploads.remove(key);
      if (!_disposed &&
          _isCurrentSpace(state.spaceId) &&
          _photoMediaUploads[key]?.isPending == true) {
        _heldUploads[key] = scope;
        _syncRecoveredQueue();
      }
    }
  }
}
