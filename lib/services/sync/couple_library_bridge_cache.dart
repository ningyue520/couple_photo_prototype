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

  Future<void> setCachePolicy(
    String album, {
    bool? resident,
    int? budget,
  }) async {
    if (!canPin(album) || !const {null, 0, 1, 3, 5}.contains(budget)) return;
    final request = ++_policyRequest;
    final space = coupleSpaceStore.space.spaceId;
    if (_trimRunning) {
      final release = MediaReferenceGuard.acquire();
      try {
        await _awaitNativeTrimInvalidation();
      } catch (_) {
        return;
      } finally {
        release();
      }
      if (request != _policyRequest ||
          !_isCurrentSpace(space) ||
          !canPin(album)) {
        return;
      }
    }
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
    if (!_cacheRunning) return;
    _cacheDirty = true;
    if (!_trimRunning) return;
    final revision = await coupleSpaceStore.syncChannel.invokeMethod<int>(
      'invalidatePartnerTrim',
    );
    if (revision == null || revision <= 0) {
      throw StateError('Trim revocation failed');
    }
  }

  void _cancelTrim() {
    if (!_trimRunning) return;
    _cacheDirty = true;
    // Background cancellation never grants a lease or publishes a policy change.
    unawaited(
      _awaitNativeTrimInvalidation().catchError((Object error) {
        _cacheDirty = true;
      }),
    );
  }

  /// Resolves an authenticated, currently-connected peerId belonging to the
  /// bound partner. When [targetPeerId] is specified, only that exact partner
  /// device is accepted and offline/revoked/unknown targets never fall back.
  String? _resolveBoundPartnerPeerId(
    LanRealtimeTransport transport, {
    String? targetPeerId,
  }) {
    if (_disposed ||
        !coupleSpaceStore.isPaired ||
        coupleSpaceStore.isCurrentDeviceRevoked ||
        coupleSpaceStore.isOutboundSyncBlocked) {
      return null;
    }
    final partner = coupleSpaceStore.space.partner;
    if (partner == null || partner.memberId.isEmpty) return null;
    final boundDeviceIds = partner.devices
        .map((d) => d.deviceId.trim())
        .where(
          (id) =>
              id.isNotEmpty &&
              !coupleSpaceStore.mergeEngine.isDeviceRevoked(id),
        )
        .toSet();
    if (boundDeviceIds.isEmpty) return null;
    if (targetPeerId != null) {
      final cleanTarget = targetPeerId.trim();
      if (cleanTarget.isEmpty ||
          !boundDeviceIds.contains(cleanTarget) ||
          !transport.connectedPeerIds.contains(cleanTarget)) {
        return null;
      }
      return cleanTarget;
    }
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
      result[item.key] = false;
      try {
        final motion = item.tier == SyncBlobTier.motion;
        if (!motion && item.tier != SyncBlobTier.original) continue;
        final source = motion
            ? _authorizedTrack(hash)
            : _findSharedPhotoForPeerBlob(hash)?.assetPath;
        if (source == null ||
            source.isEmpty ||
            CoupleLibraryBridge._isVaultPath(source)) {
          continue;
        }
        var path = source;
        if (motion) {
          if (!CoupleLibraryBridge.independentMotion) continue;
          final raw = await coupleSpaceStore.syncChannel
              .invokeMapMethod<Object?, Object?>('describeLocalMotion', {
                'spaceId': sourceSpaceId,
                'path': path,
              });
          if (raw?['hash'] != hash) continue;
        } else if (source.startsWith(PhotoImageProviders.syncBlobScheme)) {
          final raw = await coupleSpaceStore.syncChannel
              .invokeMapMethod<Object?, Object?>('resolveSyncBlobPath', {
                'blobHash': hash,
                'tier': 'original',
              });
          if (raw?['exists'] != true) continue;
          path = raw?['path'] as String;
        }
        if (await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file) {
          continue;
        }
        final before = await File(path).stat();
        final verified = await compute(defaultLocalMediaFileVerifier, path);
        final after = await File(path).stat();
        result[item.key] =
            verified.isHealthy &&
            verified.sha256 == hash &&
            before.size == verified.byteLength &&
            after.size == before.size &&
            after.type == FileSystemEntityType.file &&
            before.modified == after.modified &&
            before.changed == after.changed &&
            !_disposed &&
            _isCurrentSpace(sourceSpaceId) &&
            (motion
                    ? _authorizedTrack(hash)
                    : _findSharedPhotoForPeerBlob(hash)?.assetPath) ==
                source;
      } catch (_) {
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
      final ambiguous = <String>{};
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
              remoteMotions.putIfAbsent(hash, () => record.motionBlobHash);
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
        if (MediaReferenceGuard.conflictingMotion(
          remoteMotions[record.sha256],
          isMotion: record.isMotionPhoto,
          digest: record.motionBlobHash,
        )) {
          ambiguous.add(record.sha256);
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
        recoverable: remoteMotions.keys.where((h) => !ambiguous.contains(h)),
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
      final session = await transport.partnerProofSession(boundPeerId);
      if (session == null || !current() || _cacheDirty) return;
      final versions = <String, Map<String, Object?>>{};
      for (final h in allowedMotionPhotos) {
        if (!current() || _cacheDirty) return;
        final version = await coupleSpaceStore.syncChannel
            .invokeMapMethod<String, Object?>('snapshotPartnerMotion', {
              'spaceId': space,
              'photoHash': h,
              'digest': remoteMotions[h],
            });
        if (version != null && version['digest'] == remoteMotions[h]) {
          versions[h] = version;
        }
      }
      final proofQuery = <({String key, String blobHash, SyncBlobTier tier})>[
        for (final h in allowedOriginals)
          (key: 'orig:$h', blobHash: h, tier: SyncBlobTier.original),
        for (final h in allowedMotionPhotos)
          if (versions.containsKey(h))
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
        expectedSession: session,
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
            'proofSession': session,
            'recoverableOriginals': confirmedOriginals.toList(),
            'motionVersions': {
              for (final h in confirmedMotions) h: versions[h],
            },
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
