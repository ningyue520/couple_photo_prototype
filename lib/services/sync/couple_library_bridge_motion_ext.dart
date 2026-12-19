part of 'couple_library_bridge.dart';

extension CoupleLibraryBridgeMotion on CoupleLibraryBridge {
  Future<Map<String, Object>> _motionDescriptor(
    PhotoItem photo,
    String albumId,
  ) async {
    if (!photo.isLivePhoto ||
        !_isSafePhotoForSync(photo) ||
        layerForAlbum(albumId) != SpaceIsolationLayer.shared ||
        isPhotoHiddenForMe(photo.id)) {
      return const {};
    }
    final result = <String, Object>{
      'isMotionPhoto': true,
      if (photo.motionDurationMs != null)
        'motionDurationMs': photo.motionDurationMs!,
    };
    if (!CoupleLibraryBridge.independentMotion || !photo.hasLocalMotionVideo) {
      return result;
    }
    try {
      final raw = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>('describeLocalMotion', {
            'spaceId': coupleSpaceStore.space.spaceId,
            'path': photo.motionVideoPath,
          });
      final hash = SyncPhotoRecord.validMotionHash(raw?['hash']);
      if (hash.isNotEmpty && !isPhotoHiddenForMe(photo.id)) {
        result['motionBlobHash'] = hash;
      }
    } catch (_) {
      /* Embedded playback remains available. */
    }
    return result;
  }

  bool _visibleMotionRecord(SyncPhotoRecord record) =>
      !record.isTrashed &&
      record.layer == SpaceIsolationLayer.shared &&
      layerForAlbum(record.albumId) == SpaceIsolationLayer.shared &&
      !isPhotoHiddenForMe(record.photoId) &&
      LanAddressGuard.isValidBlobHash(record.sha256);

  String? _authorizedTrack(String hash) {
    for (final record in coupleSpaceStore.mergeEngine.photos.values) {
      if (record.motionBlobHash != hash || !_visibleMotionRecord(record)) {
        continue;
      }
      final album = libraryStore.albumById(record.albumId);
      if (album == null) continue;
      for (final p in album.photos) {
        if (p.sha256 == record.sha256 &&
            _canonicalPhotoIdForMedia(p.id) == record.photoId &&
            p.isLivePhoto &&
            p.hasLocalMotionVideo &&
            _isSafePhotoForSync(p) &&
            !isPhotoHiddenForMe(p.id)) {
          return p.motionVideoPath;
        }
      }
    }
    return null;
  }

  Future<Uint8List?> _serveMotion(
    String hash,
    bool Function() authorized,
  ) async {
    if (!CoupleLibraryBridge.independentMotion || !authorized()) return null;
    final path = _authorizedTrack(hash);
    if (path == null) return null;
    try {
      final raw = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>('encryptLocalMotion', {
            'spaceId': coupleSpaceStore.space.spaceId,
            'keyVersion': coupleSpaceStore.space.spaceKeyVersion,
            'motionBlobHash': hash,
            'path': path,
          });
      if (authorized() && _authorizedTrack(hash) == path) {
        return raw?['bytes'] as Uint8List?;
      }
    } catch (_) {
      /* A rejected companion never invalidates the photo. */
    }
    return null;
  }

  void _originalReady(String hash) {
    for (final record in coupleSpaceStore.mergeEngine.mediaRecords) {
      if (record.sha256 == hash) unawaited(_hydrateMotion(record));
    }
  }

  Future<void> _hydrateMotion(SyncPhotoRecord record) {
    final key =
        '${coupleSpaceStore.space.spaceId}:${record.photoId}:${record.sha256}:${record.motionBlobHash}';
    return _pendingMotion.putIfAbsent(
      key,
      () => _resolveMotion(record).whenComplete(() {
        _pendingMotion.remove(key);
      }),
    );
  }

  Future<void> _resolveMotion(SyncPhotoRecord record) async {
    final space = coupleSpaceStore.space;
    final hash = record.sha256;
    bool valid() {
      final current = coupleSpaceStore.mergeEngine.photoForMedia(record.photoId);
      return _isCurrentSpace(space.spaceId) &&
          current != null &&
          current.sha256 == hash &&
          current.motionBlobHash == record.motionBlobHash &&
          _visibleMotionRecord(current) &&
          (libraryStore
                  .albumById(current.albumId)
                  ?.photos
                  .any(
                    (p) =>
                        p.id == record.photoId &&
                        p.assetPath == 'sync://blob/$hash',
                  ) ??
              false);
    }

    if (!valid()) {
      return;
    }
    try {
      final args = <String, Object>{
        'spaceId': space.spaceId,
        'photoHash': hash,
        'keyVersion': space.spaceKeyVersion,
        'motionBlobHash': record.motionBlobHash,
      };
      Future<Map<Object?, Object?>?> resolve() => coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>('resolveSyncedMotion', args);
      var meta = await resolve();
      if (!valid()) {
        return;
      }
      if (meta?['motionVideoPath'] == null &&
          !PhotoImageProviders.hasCachedSyncBlobOriginal(hash)) {
        final lan = coupleSpaceStore.activeTransport;
        if (!record.isMotionPhoto ||
            lan is! LanRealtimeTransport ||
            !lan.autoMirrorOriginals) {
          return;
        }
        if (await ensureSyncedPhotoBlobLocal(
              blobKey: hash,
              tier: SyncBlobTier.original,
            ) ==
            null) {
          return;
        }
        if (!valid()) {
          return;
        }
        meta = await resolve();
      }
      if (!valid()) {
        return;
      }
      if (meta?['motionVideoPath'] == null &&
          CoupleLibraryBridge.independentMotion &&
          record.motionBlobHash.isNotEmpty &&
          space.bandwidthPolicy != SyncBandwidthPolicy.metadataOnly) {
        final res = await coupleSpaceStore.downloadEncryptedBlob(
          blobHash: record.motionBlobHash,
          tier: SyncBlobTier.motion,
        );
        if (!res.ok || !valid()) return;
        if (res.localPath != null) {
          meta = await resolve();
        } else if (res.encryptedBytes != null) {
          meta = await coupleSpaceStore.syncChannel
            .invokeMapMethod<Object?, Object?>('commitSyncedMotion', {
              ...args,
              'bytes': res.encryptedBytes,
            });
        }
      }
      if (meta == null ||
          !valid() ||
          !libraryStore.attachSyncedMotion(
            record.albumId,
            record.photoId,
            hash,
            meta,
          )) {
        final leakedMotionPath = (meta?['motionVideoPath'] as String?)?.trim() ?? '';
        if (leakedMotionPath.isNotEmpty && !valid()) {
          _deleteUnauthorizedPersistedFile(leakedMotionPath);
        }
        return;
      }
      final interactions = interactionStore;
      if (interactions != null) {
        await OfflineVisionService.instance.syncSearchIndex(
          libraryStore,
          interactions,
          coupleSpaceStore: coupleSpaceStore,
          onlyPhotoId: record.photoId,
        );
      }
    } catch (_) {
      // Optional motion failures leave the original and its thumbnail intact.
    }
  }
}
