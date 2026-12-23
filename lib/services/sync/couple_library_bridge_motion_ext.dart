part of 'couple_library_bridge.dart';

/// Outcome of a receiver-initiated retry to fetch a synced Live Photo's motion
/// video track. Senders never push motion videos unsolicited.
enum SyncedMotionRetryStatus {
  attached,
  alreadyLocal,
  notSyncMotionPhoto,
  blockedByPolicy,
  notConnected,
  unauthorizedOrUnavailable,
  downloadFailed,
}

@immutable
class SyncedMotionRetryResult {
  const SyncedMotionRetryResult({
    required this.status,
    required this.message,
  });

  final SyncedMotionRetryStatus status;
  final String message;

  bool get isReady =>
      status == SyncedMotionRetryStatus.attached ||
      status == SyncedMotionRetryStatus.alreadyLocal;
}

extension CoupleLibraryBridgeMotion on CoupleLibraryBridge {
  @visibleForTesting
  Future<void> deleteUnauthorizedMotionFile(
    String path, {
    required String albumId,
    required String photoId,
  }) => libraryStore.withMotionFileAccess(() async {
    final clean = path.trim();
    if (clean.isEmpty) return;
    try {
      final file = File(clean);
      if (!await file.exists() ||
          !libraryStore.isLoaded ||
          libraryStore.loadFailed ||
          libraryStore.isStorageFrozen) {
        return;
      }
      for (final album in libraryStore.albums) {
        for (final photo in album.photos) {
          if ((album.albumId != albumId || photo.id != photoId) &&
              photo.motionVideoPath?.trim() == clean) {
            return;
          }
        }
      }
      for (final item in libraryStore.trashItems) {
        if (item.allPhotos.any((photo) => photo.motionVideoPath?.trim() == clean)) {
          return;
        }
      }
      await file.delete();
    } catch (_) {
      // Preserve inaccessible files for later maintenance.
    }
  });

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

  String _motionKey(SyncPhotoRecord record) =>
        '${coupleSpaceStore.space.spaceId}:${record.photoId}:${record.sha256}:${record.motionBlobHash}';

  Future<void> _hydrateMotion(SyncPhotoRecord record) {
    // A manual retry owns both the original and the video until it completes.
    if (_inFlightMotionRetries.containsKey(
      '${coupleSpaceStore.space.spaceId}:${record.photoId}',
    )) {
      return Future<void>.value();
    }
    final key = _motionKey(record);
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
      if (!await AlbumLibraryStore.hasMotionFile(meta?['motionVideoPath']) &&
          valid() &&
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
      if (!await AlbumLibraryStore.hasMotionFile(meta?['motionVideoPath']) &&
          valid() &&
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
          !await libraryStore.attachSyncedMotion(
            record.albumId,
            record.photoId,
            hash,
            meta,
            authorized: valid,
          )) {
        final leakedMotionPath = (meta?['motionVideoPath'] as String?)?.trim() ?? '';
        if (leakedMotionPath.isNotEmpty && !valid()) {
          unawaited(deleteUnauthorizedMotionFile(
            leakedMotionPath,
            albumId: record.albumId,
            photoId: record.photoId,
          ));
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

  /// Receiver-side explicit retry to fetch and mount a synced Live Photo's
  /// companion motion video. Enforces pairing, revocation, visibility, storage,
  /// and bandwidth policy boundaries on every async step and deduplicates
  /// concurrent requests per photo.
  Future<SyncedMotionRetryResult> retrySyncedMotionForPhoto(
    String photoId,
  ) {
    final store = coupleSpaceStore;
    final canonicalId = _canonicalPhotoIdForMedia(photoId);
    final key = '${store.space.spaceId}:$canonicalId';
    return _inFlightMotionRetries.putIfAbsent(
      key,
      () async {
        try {
          final record = store.mergeEngine.photoForMedia(canonicalId);
          final pending = record == null ? null : _pendingMotion[_motionKey(record)];
          if (pending != null) await pending;
          return await _retrySyncedMotionForPhotoImpl(photoId);
        } finally {
          _inFlightMotionRetries.remove(key);
        }
      },
    );
  }

  Future<SyncedMotionRetryResult> _retrySyncedMotionForPhotoImpl(
    String photoId,
  ) async {
    final store = coupleSpaceStore;
    if (_disposed ||
        !store.isPaired ||
        store.loadFailed ||
        store.isCurrentDeviceRevoked ||
        store.isOutboundSyncBlocked ||
        store.isStorageFrozen ||
        !libraryStore.isLoaded ||
        libraryStore.loadFailed ||
        libraryStore.isStorageFrozen) {
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.unauthorizedOrUnavailable,
        message: '当前同步或图库状态暂不可用，请稍后再试',
      );
    }
    final canonicalId = _canonicalPhotoIdForMedia(photoId);
    final record = store.mergeEngine.photoForMedia(canonicalId);
    if (record == null ||
        !_visibleMotionRecord(record) ||
        !record.isVisibleTo(store.myMemberId) ||
        store.mergeEngine.albumForMedia(record.albumId)?.isSealedSurprise !=
            false) {
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.unauthorizedOrUnavailable,
        message: '该照片当前不在共享可见范围内',
      );
    }
    final localPhoto = _findActiveLocalPhoto(
      albumId: record.albumId,
      photoId: record.photoId,
    );
    if (localPhoto == null || isPhotoHiddenForMe(localPhoto.id)) {
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.unauthorizedOrUnavailable,
        message: '未找到可用的共享照片记录',
      );
    }
    final expectedSyncPath = 'sync://blob/${record.sha256}';
    if (!record.isMotionPhoto || localPhoto.assetPath != expectedSyncPath) {
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.notSyncMotionPhoto,
        message: '仅接收端同步实况照片支持重新获取动态视频',
      );
    }
    final space = store.space;
    if (space.bandwidthPolicy == SyncBandwidthPolicy.metadataOnly) {
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.blockedByPolicy,
        message: '当前为「仅文字互动」流量策略，切换流量策略后可重新获取实况',
      );
    }

    final hash = record.sha256;
    bool valid() {
      final current = store.mergeEngine.photoForMedia(record.photoId);
      return !_disposed &&
          _isCurrentSpace(space.spaceId) &&
          !store.isCurrentDeviceRevoked &&
          !store.isOutboundSyncBlocked &&
          !store.isStorageFrozen &&
          !libraryStore.isStorageFrozen &&
          store.space.bandwidthPolicy != SyncBandwidthPolicy.metadataOnly &&
          current != null &&
          current.sha256 == hash &&
          current.motionBlobHash == record.motionBlobHash &&
          _visibleMotionRecord(current) &&
          current.isVisibleTo(store.myMemberId) &&
          store.mergeEngine.albumForMedia(current.albumId)?.isSealedSurprise ==
              false &&
          !isPhotoHiddenForMe(record.photoId) &&
          (libraryStore
                  .albumById(current.albumId)
                  ?.photos
                  .any(
                    (p) =>
                        p.id == record.photoId &&
                        p.assetPath == expectedSyncPath,
                  ) ??
              false);
    }

    if (localPhoto.hasLocalMotionVideo &&
        await AlbumLibraryStore.hasMotionFile(localPhoto.motionVideoPath) &&
        valid()) {
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.alreadyLocal,
        message: '本机已包含实况动态视频',
      );
    }
    if (!valid()) {
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.unauthorizedOrUnavailable,
        message: '共享状态已变更，无法获取实况视频',
      );
    }

    try {
      final args = <String, Object>{
        'spaceId': space.spaceId,
        'photoHash': hash,
        'keyVersion': space.spaceKeyVersion,
        'motionBlobHash': record.motionBlobHash,
      };
      Future<Map<Object?, Object?>?> resolve() => store.syncChannel
          .invokeMapMethod<Object?, Object?>('resolveSyncedMotion', args);

      var meta = await resolve();
      if (!valid()) {
        return const SyncedMotionRetryResult(
          status: SyncedMotionRetryStatus.unauthorizedOrUnavailable,
          message: '共享状态已变更，已取消实况获取',
        );
      }

      final lan = store.activeTransport;
      final bool hasLivePeer =
          lan is LanRealtimeTransport && lan.hasConnectedPeer;

      // Native motion attachment requires an on-disk original even for a separate video.
      if (!await AlbumLibraryStore.hasMotionFile(meta?['motionVideoPath']) && valid()) {
        if (!hasLivePeer) {
          return const SyncedMotionRetryResult(
            status: SyncedMotionRetryStatus.notConnected,
            message: '当前未与对方连入同一局域网，连线后可重试获取实况',
          );
        }
        if (await ensureSyncedPhotoBlobLocal(
              blobKey: hash,
              tier: SyncBlobTier.original,
              checkDisk: true,
            ) ==
            null) {
          return const SyncedMotionRetryResult(
            status: SyncedMotionRetryStatus.downloadFailed,
            message: '未能获取原图以解析实况视频，请确认对方在线后重试',
          );
        }
        if (!valid()) {
          return const SyncedMotionRetryResult(
            status: SyncedMotionRetryStatus.unauthorizedOrUnavailable,
            message: '共享状态已变更，已取消实况获取',
          );
        }
        meta = await resolve();
      }

      if (!valid()) {
        return const SyncedMotionRetryResult(
          status: SyncedMotionRetryStatus.unauthorizedOrUnavailable,
          message: '共享状态已变更，已取消实况获取',
        );
      }
      if (!await AlbumLibraryStore.hasMotionFile(meta?['motionVideoPath']) &&
          valid() &&
          CoupleLibraryBridge.independentMotion &&
          record.motionBlobHash.isNotEmpty) {
        if (!hasLivePeer) {
          return const SyncedMotionRetryResult(
            status: SyncedMotionRetryStatus.notConnected,
            message: '当前未与对方连入同一局域网，连线后可重试获取实况',
          );
        }
        // Staged LAN commits must be scoped to this exact photo and video.
        final key = _motionKey(record);
        final done = Completer<void>();
        _pendingMotion[key] = done.future;
        final res = await Future.sync(
          () => store.downloadEncryptedBlob(
            blobHash: record.motionBlobHash,
            tier: SyncBlobTier.motion,
          ),
        ).whenComplete(() {
          _pendingMotion.remove(key);
          done.complete();
        });
        if (!valid()) {
          return const SyncedMotionRetryResult(
            status: SyncedMotionRetryStatus.unauthorizedOrUnavailable,
            message: '共享状态已变更，已取消实况获取',
          );
        }
        if (!res.ok) {
          return const SyncedMotionRetryResult(
            status: SyncedMotionRetryStatus.downloadFailed,
            message: '暂未能从对方获取到实况视频，请确认对方在线并保持在前台后重试',
          );
        }
        if (res.localPath != null) {
          meta = await resolve();
        } else if (res.encryptedBytes != null) {
          meta = await store.syncChannel.invokeMapMethod<Object?, Object?>(
            'commitSyncedMotion',
            {...args, 'bytes': res.encryptedBytes},
          );
        }
      }

      final motionPath = (meta?['motionVideoPath'] as String?)?.trim() ?? '';
      if (meta == null ||
          motionPath.isEmpty ||
          !valid() ||
          !await libraryStore.attachSyncedMotion(
            record.albumId,
            record.photoId,
            hash,
            meta,
            authorized: valid,
          )) {
        if (motionPath.isNotEmpty && !valid()) {
          unawaited(deleteUnauthorizedMotionFile(
            motionPath,
            albumId: record.albumId,
            photoId: record.photoId,
          ));
        }
        return const SyncedMotionRetryResult(
          status: SyncedMotionRetryStatus.downloadFailed,
          message: '实况视频尚未挂载成功，请稍后重试',
        );
      }

      final interactions = interactionStore;
      if (interactions != null) {
        await OfflineVisionService.instance.syncSearchIndex(
          libraryStore,
          interactions,
          coupleSpaceStore: store,
          onlyPhotoId: record.photoId,
        );
      }
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.attached,
        message: '已成功获取并挂载实况动态视频',
      );
    } catch (_) {
      return const SyncedMotionRetryResult(
        status: SyncedMotionRetryStatus.downloadFailed,
        message: '获取实况视频时遇到异常，请稍后重试',
      );
    }
  }
}
