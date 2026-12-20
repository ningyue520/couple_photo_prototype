part of '../couple_library_bridge.dart';

extension CoupleLibraryBridgePart07 on CoupleLibraryBridge {

  void _onPhotosTransferredToVault(List<String> photoIds) {
    if (_disposed || photoIds.isEmpty) return;
    final cleanIds = photoIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty && !CoupleLibraryBridge._isUnsafeText(id))
        .toList(growable: false);
    if (cleanIds.isEmpty) return;
    final curSpaceId = coupleSpaceStore.space.spaceId.trim();
    for (final pid in cleanIds) {
      final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
        pid,
      );
      _hiddenForMePhotoIds.add(pid);
      _hiddenForMePhotoIds.add(canonical);
      if (curSpaceId.isNotEmpty) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: curSpaceId,
          photoId: pid,
          requestPersist: false,
        );
      }
    }
    coupleSpaceStore.requestPersist();
    if (!isSyncActive) return;
    _enqueueOutbound((spaceId) async {
      for (final pid in cleanIds) {
        if (!_isCurrentSpace(spaceId)) return;
        await coupleSpaceStore.hidePhotoForMeOnly(photoId: pid, hidden: true);
      }
    });
  }

  void _freezeEndedSpaceAlbums() {
    if (_disposed) return;
    final space = coupleSpaceStore.space;
    if (space.pairingState == CouplePairingState.unboundLocalCopy &&
        space.spaceId != _frozenUnboundSpaceId) {
      _frozenUnboundSpaceId = space.spaceId;
      _freezeAlbumsWhenLoaded = true;
      _explicitAfterFreeze.clear();
      _photoMediaUploads.clear();
      _savedPhotoEvidence.clear();
      _lastDeliveryCheckByPeer.clear();
      _pendingPhotoEvidence.clear();
      _resetRecovery();
      _clearAllPendingEncryptedPhotoBlobs();
      _autoHealRequestedHashes.clear();
    }
    if (!_freezeAlbumsWhenLoaded) return;
    for (final album in libraryStore.albums) {
      if (!_explicitAfterFreeze.contains(album.albumId)) {
        _albumLayers[album.albumId] = SpaceIsolationLayer.personal;
      }
    }
    for (final id in _albumLayers.keys.toList(growable: false)) {
      if (!_explicitAfterFreeze.contains(id)) {
        _albumLayers[id] = SpaceIsolationLayer.personal;
      }
    }
    if (libraryStore.isLoaded) {
      _freezeAlbumsWhenLoaded = false;
      _explicitAfterFreeze.clear();
    }
    coupleSpaceStore.requestPersist();
  }

  void _onPartnerUnbound(PartnerUnboundNotice notice) {
    if (_disposed) return;
    _partnerUnbindHandledCount += 1;
    _lastPairedSpaceId = '';
    _clearSpaceScopedVoiceAndDiaryCaches();
    // Retain all former shared albums as personal local copies.
    for (final album in libraryStore.albums) {
      final curLayer =
          _albumLayers[album.albumId] ??
          coupleSpaceStore.mergeEngine.albums[album.albumId]?.layer;
      if (!_explicitPersonalAlbumIds.contains(album.albumId) &&
          (curLayer == null || curLayer != SpaceIsolationLayer.personal)) {
        _unbindFrozenAlbumIds.add(album.albumId);
      }
      _albumLayers[album.albumId] = SpaceIsolationLayer.personal;
    }
    for (final key in _albumLayers.keys.toList(growable: false)) {
      if (!_explicitPersonalAlbumIds.contains(key) &&
          _albumLayers[key] != SpaceIsolationLayer.personal) {
        _unbindFrozenAlbumIds.add(key);
      }
      _albumLayers[key] = SpaceIsolationLayer.personal;
    }
    coupleSpaceStore.requestPersist();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cacheTimer?.cancel();
    _cancelTrim();
    coupleSpaceStore.lanNetworkRevisionListenable.removeListener(_scheduleCacheWork);
    MediaReferenceGuard.activeReaders.removeListener(_scheduleCacheWork);
    MediaReferenceGuard.unregisterTrimBarrier(_awaitNativeTrimInvalidation);
    ritualsStore?.removeListener(_scheduleCacheWork);
    _releaseMigration?.call();
    _cachePolicyRevision.dispose();
    _mediaRetryTimer?.cancel();
    _mediaRetryTimer = null;
    unawaited(_lanBlobSub?.cancel());
    _lanBlobSub = null;
    if (_attachedTransportRef is LanRealtimeTransport) {
      final lan = _attachedTransportRef as LanRealtimeTransport;
      lan.authorizeStagedCommit = null;
      lan.onStagedFile = null;
      lan.onResolveLocalEncryptedBlob = null;
      lan.onCheckLocalRecoverableBlobs = null;
      lan.onCheckSavedPhotos = null;
      lan.onBlobDownloadProgress = null;
      lan.onBlobUploadProgress = null;
    }
    _attachedTransportRef = null;
    if (PhotoImageProviders.onMissingSyncBlobRequestedWithTier ==
        _handleMissingSyncBlobWithTier) {
      PhotoImageProviders.onMissingSyncBlobRequestedWithTier = null;
    }
    if (coupleSpaceStore.onIsVoiceUploadPending == isVoiceUploadPending) {
      coupleSpaceStore.onIsVoiceUploadPending = null;
    }
    if (coupleSpaceStore.onPersistRemoteProjections ==
        _persistRemoteProjections) {
      coupleSpaceStore.onPersistRemoteProjections = null;
    }
    if (coupleSpaceStore.onRequestBackfill == _handleStoreRequestedBackfill) {
      coupleSpaceStore.onRequestBackfill = null;
    }
    if (coupleSpaceStore.onRevealSurpriseAlbum == revealSurpriseAlbumAndSync) {
      coupleSpaceStore.onRevealSurpriseAlbum = null;
    }
    if (coupleSpaceStore.onAttachVoiceNoteAndSync ==
        _handleStoreAttachVoiceNote) {
      coupleSpaceStore.onAttachVoiceNoteAndSync = null;
    }
    if (coupleSpaceStore.onEnsureSyncedVoiceNoteLocal ==
        ensureSyncedVoiceNoteLocal) {
      coupleSpaceStore.onEnsureSyncedVoiceNoteLocal = null;
    }
    if (coupleSpaceStore.onDeliverTimeCapsuleViaBridge ==
        _handleStoreDeliverTimeCapsule) {
      coupleSpaceStore.onDeliverTimeCapsuleViaBridge = null;
    }
    if (coupleSpaceStore.onRemoteFilteredCheckpointMerged ==
        _onRemoteFilteredCheckpointMerged) {
      coupleSpaceStore.onRemoteFilteredCheckpointMerged = null;
    }
    _clearAllPendingEncryptedPhotoBlobs();
    _autoHealRequestedHashes.clear();
    if (interactionStore?.externalReferencedVoiceFileNamesProvider ==
        _collectProtectedExternalVoiceFileNames) {
      interactionStore!.externalReferencedVoiceFileNamesProvider = null;
    }
    coupleSpaceStore.unregisterBridgeStateHooks(
      exporter: _exportBridgeState,
      importer: _importBridgeState,
    );
    coupleSpaceStore.unregisterPhotoLayerResolver(_resolveLocalPhotoLayer);
    libraryStore.removeLocalMutationListener(_onLocalLibraryMutation);
    libraryStore.removePhotosTransferredToVaultListener(
      _onPhotosTransferredToVault,
    );
    libraryStore.removeListener(_onLibraryStoreChanged);
    coupleSpaceStore.removeRemoteOpsAppliedListener(_onRemoteOpsApplied);
    coupleSpaceStore.removePartnerUnboundListener(_onPartnerUnbound);
    coupleSpaceStore.removeListener(_onCoupleSpaceChanged);
    coupleSpaceStore.unbindTransferQueueTracker(_transferQueueTracker);
    _transferQueueTracker.dispose();
    _syncProgressNotifier.dispose();
  }
}
