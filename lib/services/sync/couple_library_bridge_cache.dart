part of 'couple_library_bridge.dart';

extension CoupleLibraryCache on CoupleLibraryBridge {
  ValueListenable<int> get cachePolicyRevision => _cachePolicyRevision;
  int get budgetGiB =>
      _residentSpace == coupleSpaceStore.space.spaceId ? _budgetGiB : 0;

  bool isResident(String album) =>
      _residentSpace == coupleSpaceStore.space.spaceId &&
      _residentAlbums.contains(album);

  bool canPin(String album) =>
      !_disposed &&
      coupleSpaceStore.isPaired &&
      layerForAlbum(album) == SpaceIsolationLayer.shared &&
      coupleSpaceStore.mergeEngine.albumForMedia(album)?.isSealedSurprise ==
          false;

  void setCachePolicy(String album, {bool? resident, int? budget}) {
    if (!canPin(album) || !const {null, 0, 1, 3, 5}.contains(budget)) return;
    if (_residentSpace != coupleSpaceStore.space.spaceId) {
      _restoreCachePolicy(null);
    }
    _residentSpace = coupleSpaceStore.space.spaceId;
    if (resident == true) _residentAlbums.add(album);
    if (resident == false) _residentAlbums.remove(album);
    if (budget != null) _budgetGiB = budget;
    _residentReady.clear();
    _cachePolicyRevision.value++;
    coupleSpaceStore.requestPersist();
    _scheduleCacheWork();
  }

  void _restoreCachePolicy(Object? raw) {
    _cancelTrim();
    _residentAlbums.clear();
    _residentReady.clear();
    _budgetGiB = 0;
    _residentSpace = '';
    if (raw is! Map || raw['space'] != coupleSpaceStore.space.spaceId) return;
    _residentSpace = coupleSpaceStore.space.spaceId;
    final albums = raw['albums'];
    if (albums is List) _residentAlbums.addAll(albums.whereType<String>());
    final budget = raw['budget'];
    if (budget is int && const {1, 3, 5}.contains(budget)) _budgetGiB = budget;
  }

  Future<void> _awaitNativeTrimInvalidation() async {
    _cacheDirty = true;
    try {
      await coupleSpaceStore.syncChannel.invokeMethod<void>(
        'invalidatePartnerTrim',
      );
    } catch (_) {
      // Pure-Dart tests without native channel ignore MissingPluginException.
    }
  }

  void _cancelTrim() {
    if (!_trimRunning) return;
    _cacheDirty = true;
    unawaited(_awaitNativeTrimInvalidation());
  }

  /// Resolves an authenticated, currently-connected peerId belonging to the
  /// bound partner. Unknown or disconnected peers are never accepted.
  String? _resolveBoundPartnerPeerId(LanRealtimeTransport transport) {
    final partner = coupleSpaceStore.space.partner;
    if (partner == null || partner.memberId.isEmpty) return null;
    final boundDeviceIds = partner.devices
        .map((d) => d.deviceId.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (boundDeviceIds.isEmpty) return null;
    for (final connectedId in transport.connectedPeerIds) {
      if (boundDeviceIds.contains(connectedId)) return connectedId;
    }
    return null;
  }

  Future<Map<String, bool>> _checkLocalRecoverableBlobsForPeer(
    List<({String key, String blobHash, SyncBlobTier tier})> items,
  ) async {
    final result = <String, bool>{};
    if (_disposed || !coupleSpaceStore.isPaired) return result;
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    for (final item in items) {
      if (_disposed || !_isCurrentSpace(sourceSpaceId)) break;
      final hash = item.blobHash.trim().toLowerCase();
      if (!LanAddressGuard.isValidBlobHash(hash)) {
        result[item.key] = false;
        continue;
      }
      if (item.tier == SyncBlobTier.original) {
        final photo = _findSharedPhotoForPeerBlob(hash);
        if (photo == null) {
          result[item.key] = false;
          continue;
        }
        final assetPath = photo.assetPath.trim();
        var exists = false;
        if (!assetPath.startsWith('assets/') &&
            !assetPath.startsWith(PhotoImageProviders.syncBlobScheme) &&
            !CoupleLibraryBridge._isVaultPath(assetPath)) {
          try {
            final f = File(assetPath);
            exists = await f.exists() && await f.length() > 0;
          } catch (_) {
            exists = false;
          }
        }
        if (!exists) {
          try {
            final resolved = await coupleSpaceStore.syncChannel
                .invokeMapMethod<Object?, Object?>('resolveSyncBlobPath', {
                  'blobHash': hash,
                  'tier': 'original',
                });
            final nativePath = (resolved?['path'] as String?)?.trim() ?? '';
            if (resolved?['exists'] == true && nativePath.isNotEmpty) {
              final f = File(nativePath);
              exists = !(await f.exists()) ? true : await f.length() > 0;
            }
          } catch (_) {
            exists = false;
          }
        }
        result[item.key] = exists;
      } else if (item.tier == SyncBlobTier.motion) {
        final motionPath = _authorizedTrack(hash);
        if (motionPath == null || motionPath.isEmpty) {
          result[item.key] = false;
          continue;
        }
        var exists = false;
        try {
          final f = File(motionPath);
          exists = await f.exists() && await f.length() > 0;
        } catch (_) {
          exists = false;
        }
        if (!exists) {
          try {
            final raw = await coupleSpaceStore.syncChannel
                .invokeMapMethod<Object?, Object?>('describeLocalMotion', {
                  'spaceId': sourceSpaceId,
                  'path': motionPath,
                });
            exists = SyncPhotoRecord.validMotionHash(raw?['hash']) == hash;
          } catch (_) {
            exists = false;
          }
        }
        result[item.key] = exists;
      } else {
        result[item.key] = false;
      }
    }
    return result;
  }

  bool get _cacheIdle =>
      MediaReferenceGuard.activeReaders.value == 0 &&
      !ScrollAwareIoScheduler.instance.isBusy &&
      !libraryStore.isStorageFrozen;

  bool get _cacheOnline =>
      !_disposed &&
      libraryStore.isLoaded &&
      _isCurrentSpace(_residentSpace) &&
      coupleSpaceStore.hasLiveConnectedPeer &&
      coupleSpaceStore.activeTransport is LanRealtimeTransport;

  void _scheduleCacheWork() {
    _cancelTrim();
    _cacheTimer?.cancel();
    if ((_residentAlbums.isEmpty && _budgetGiB == 0) ||
        !_cacheOnline ||
        MediaReferenceGuard.activeReaders.value != 0) {
      return;
    }
    if (_cacheRunning) {
      _cacheDirty = true;
      return;
    }
    _cacheTimer = Timer(const Duration(seconds: 3), () {
      if (!_cacheOnline) return;
      if (!_cacheIdle) {
        _scheduleCacheWork();
        return;
      }
      unawaited(_runCacheWork());
    });
  }

  Future<void> _runCacheWork() async {
    if (_cacheRunning) return;
    _cacheRunning = true;
    final space = _residentSpace;
    final revision = _cachePolicyRevision.value;
    bool current() =>
        _cacheOnline &&
        _residentSpace == space &&
        revision == _cachePolicyRevision.value &&
        _cacheIdle;
    try {
      final partner = coupleSpaceStore.space.partner?.memberId;
      if (partner == null ||
          partner.isEmpty ||
          coupleSpaceStore.isOutboundSyncBlocked) {
        return;
      }
      final records = coupleSpaceStore.mergeEngine.photos;
      final remoteOriginals = <String>{};
      final remoteMotions = <String, String>{};
      final blocked = <String>{};
      final ready = <SyncPhotoRecord>[];
      var count = 0;
      for (final album in libraryStore.albums) {
        final pinned = isResident(album.albumId);
        final shared = canPin(album.albumId);
        for (final photo in album.photos) {
          if (++count % 128 == 0) {
            await Future<void>.delayed(Duration.zero);
            if (!current()) return;
          }
          final hash = PhotoImageProviders.extractSyncBlobKey(photo.assetPath);
          if (hash == null) {
            final physical = RegExp(r'/original/([a-f0-9]{64})\.bin$')
                .firstMatch(photo.assetPath);
            if (physical != null) blocked.add(physical[1]!);
            blocked.add(photo.sha256 ?? '');
            continue;
          }
          final record = records[photo.id];
          if (record == null ||
              record.albumId != album.albumId ||
              record.addedByMemberId != partner ||
              record.sha256 != hash ||
              !_visibleMotionRecord(record) ||
              !shared) {
            blocked.add(hash);
            continue;
          }
          if (pinned) {
            blocked.add(hash);
            ready.add(record);
          } else {
            remoteOriginals.add(hash);
            if (record.isMotionPhoto && record.motionBlobHash.isNotEmpty) {
              remoteMotions[hash] = record.motionBlobHash;
            }
          }
        }
      }
      if (coupleSpaceStore.space.bandwidthPolicy !=
          SyncBandwidthPolicy.metadataOnly) {
        for (final record in ready) {
          if (!current()) return;
          final hash = record.sha256;
          final id = '${record.albumId}:$hash:${record.motionBlobHash}';
          if (_residentReady.contains(id)) continue;
          if (!identical(
                coupleSpaceStore.mergeEngine.photoForMedia(record.photoId),
                record,
              ) ||
              !_visibleMotionRecord(record) ||
              !canPin(record.albumId) ||
              !isResident(record.albumId) ||
              libraryStore
                      .albumById(record.albumId)
                      ?.photos
                      .any(
                        (p) =>
                            p.id == record.photoId &&
                            p.assetPath == 'sync://blob/$hash',
                      ) !=
                  true) {
            continue;
          }
          final path = await ensureSyncedPhotoBlobLocal(
            blobKey: hash,
            tier: SyncBlobTier.original,
            checkDisk: true,
          );
          if (!current()) return;
          if (path != null) {
            if (record.isMotionPhoto) await _hydrateMotion(record);
            if (!current()) return;
            if (!record.isMotionPhoto ||
                libraryStore
                        .albumById(record.albumId)
                        ?.photos
                        .any(
                          (photo) =>
                              photo.id == record.photoId &&
                              photo.hasLocalMotionVideo,
                        ) ==
                    true) {
              _residentReady.add(id);
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
      }
      if (budgetGiB == 0 ||
          coupleSpaceStore.isOutboundSyncBlocked ||
          !current() ||
          ritualsStore?.isLoaded != true ||
          _pendingMotion.isNotEmpty ||
          _inFlightPhotoBlobDownloads.isNotEmpty) {
        return;
      }
      for (final record in records.values) {
        if (++count % 128 == 0) {
          await Future<void>.delayed(Duration.zero);
          if (!current() || _cacheDirty) return;
        }
        if (record.addedByMemberId != partner ||
            !_visibleMotionRecord(record) ||
            isResident(record.albumId)) {
          blocked.add(record.sha256);
        }
      }
      for (final trash in libraryStore.trashItems) {
        for (final photo in trash.allPhotos) {
          blocked.add(photo.sha256 ?? '');
          blocked.add(
            PhotoImageProviders.extractSyncBlobKey(photo.assetPath) ?? '',
          );
        }
      }
      for (final path in {
        ...ritualsStore!.collectAllReferencedMediaPaths(),
        for (final item in ritualsStore!.bucketList.completions.values)
          if (item.photoPathSnapshot != null) item.photoPathSnapshot!,
      }) {
        blocked.add(PhotoImageProviders.extractSyncBlobKey(path) ?? '');
        blocked.addAll(
          RegExp('[a-f0-9]{64}').allMatches(path).map((m) => m[0]!),
        );
      }
      final allowedOriginals = MediaReferenceGuard.eligibleHashes(
        recoverable: remoteOriginals,
        protected: blocked,
      );
      final allowedMotionPhotos = MediaReferenceGuard.eligibleHashes(
        recoverable: remoteMotions.keys,
        protected: blocked,
      );
      if (!current() ||
          (allowedOriginals.isEmpty && allowedMotionPhotos.isEmpty) ||
          _cacheDirty) {
        return;
      }
      final transport = coupleSpaceStore.activeTransport;
      if (transport is! LanRealtimeTransport) return;
      final boundPeerId = _resolveBoundPartnerPeerId(transport);
      if (boundPeerId == null) return;
      final proofQuery =
          <({String key, String blobHash, SyncBlobTier tier})>[
            for (final h in allowedOriginals)
              (key: 'orig:$h', blobHash: h, tier: SyncBlobTier.original),
            for (final h in allowedMotionPhotos)
              if (remoteMotions[h] != null)
                (
                  key: 'motion:$h',
                  blobHash: remoteMotions[h]!,
                  tier: SyncBlobTier.motion,
                ),
          ];
      if (proofQuery.isEmpty) return;
      final proof = await transport.queryPeerRecoverableBlobs(
        peerId: boundPeerId,
        items: proofQuery,
      );
      if (proof == null || !current() || _cacheDirty) return;
      if (!identical(transport, coupleSpaceStore.activeTransport) ||
          _resolveBoundPartnerPeerId(transport) != boundPeerId) {
        return;
      }
      final confirmedOriginals = <String>{
        for (final h in allowedOriginals)
          if (proof['orig:$h'] == true) h,
      };
      final confirmedMotions = <String>{
        for (final h in allowedMotionPhotos)
          if (proof['motion:$h'] == true) h,
      };
      if (confirmedOriginals.isEmpty && confirmedMotions.isEmpty) return;
      _trimRunning = true;
      PhotoWarmupService.scrollVelocityTierListenable.addListener(_cancelTrim);
      final removed = await coupleSpaceStore.syncChannel
          .invokeListMethod<String>('trimPartnerCache', {
            'spaceId': space,
            'peerId': boundPeerId,
            'budgetGiB': budgetGiB,
            'recoverable': confirmedOriginals.toList(),
            'recoverableOriginals': confirmedOriginals.toList(),
            'recoverableMotions': confirmedMotions.toList(),
            'viewed': MediaReferenceGuard.lastViewed,
          });
      if (removed != null && removed.isNotEmpty && _isCurrentSpace(space)) {
        PhotoImageProviders.forgetEvictedOriginals(removed.toSet());
        libraryStore.notifySyncedMediaUpdated();
        _cacheDirty = _cacheDirty || removed.length >= 8;
      }
    } catch (_) {
      // A failed optional prefetch is retried on the next peer or library change.
    } finally {
      if (_trimRunning) {
        PhotoWarmupService.scrollVelocityTierListenable.removeListener(
          _cancelTrim,
        );
      }
      _trimRunning = false;
      _cacheRunning = false;
      if (!_disposed && (_cacheDirty || !_cacheIdle)) {
        _cacheDirty = false;
        _scheduleCacheWork();
      }
    }
  }
}
