part of 'couple_library_bridge.dart';

/// Historical evidence for one version. Never use it to authorize eviction.
typedef PhotoDelivery = ({
  int? originalAtMs,
  int? motionAtMs,
  bool requiresMotion,
});

extension PhotoDeliveryStatus on PhotoDelivery {
  bool get fullySaved =>
      originalAtMs != null && (!requiresMotion || motionAtMs != null);
}

extension PhotoDeliveryBridge on CoupleLibraryBridge {
  SyncPhotoRecord? _deliveryRecord(String id) {
    final store = coupleSpaceStore;
    if (_disposed ||
        !store.isPaired ||
        store.loadFailed ||
        store.isOutboundSyncBlocked ||
        libraryStore.loadFailed ||
        store.isStorageFrozen ||
        !libraryStore.isLoaded ||
        libraryStore.isStorageFrozen) {
      return null;
    }
    final r = store.mergeEngine.photoForMedia(_canonicalPhotoIdForMedia(id));
    if (r == null ||
        !_visibleMotionRecord(r) ||
        store.mergeEngine.albumForMedia(r.albumId)?.isSealedSurprise != false) {
      return null;
    }
    final p = _findActiveLocalPhoto(albumId: r.albumId, photoId: r.photoId);
    if (p == null ||
        !_isSafePhotoForSync(p) ||
        isPhotoHiddenForMe(p.id) ||
        _canonicalPhotoIdForMedia(p.id) != r.photoId ||
        p.sha256 != r.sha256) {
      return null;
    }
    return r;
  }

  String _deliveryKey(SyncPhotoRecord r, SyncBlobTier tier) =>
      SyncCryptoHelper.sha256Hex(
        jsonEncode([
          coupleSpaceStore.space.spaceId,
          r.albumId,
          r.photoId,
          r.sha256,
          tier.storageValue,
          if (tier == SyncBlobTier.motion) r.motionBlobHash,
        ]),
      );

  String _deviceKey(String peer, String key) =>
      SyncCryptoHelper.sha256Hex(jsonEncode([peer, key]));

  /// Returns only evidence for this partner device and visible content.
  PhotoDelivery? photoDelivery(String id, {required String peerId}) {
    final r = _deliveryRecord(id);
    if (r == null ||
        coupleSpaceStore.space.partner?.devices.any(
              (d) => d.deviceId == peerId,
            ) !=
            true) {
      return null;
    }
    int? at(SyncBlobTier t) =>
        _savedPhotoEvidence[_deviceKey(peerId, _deliveryKey(r, t))];
    return (
      originalAtMs: at(SyncBlobTier.original),
      motionAtMs: r.isMotionPhoto ? at(SyncBlobTier.motion) : null,
      requiresMotion: r.isMotionPhoto,
    );
  }

  Future<Map<String, bool>> _checkSavedPhotos(
    String peer,
    List<({String key, String blobHash, SyncBlobTier tier, String photoId})>
    items,
  ) async {
    final store = coupleSpaceStore;
    final lan = store.activeTransport;
    if (lan is! LanRealtimeTransport) return {};
    bool current() =>
        !_disposed &&
        identical(lan, store.activeTransport) &&
        store.space.partner?.devices.any((d) => d.deviceId == peer) == true &&
        lan.connectedPeerIds.contains(peer);
    bool matches(
      ({String key, String blobHash, SyncBlobTier tier, String photoId}) item,
    ) {
      final r = _deliveryRecord(item.photoId);
      return r != null &&
          r.photoId == item.photoId &&
          _deliveryKey(r, item.tier) == item.key &&
          (item.tier == SyncBlobTier.original
              ? r.sha256 == item.blobHash
              : item.tier == SyncBlobTier.motion &&
                    r.isMotionPhoto &&
                    r.motionBlobHash == item.blobHash);
    }

    if (!current()) return {};
    final valid = items.where(matches).toList();
    if (valid.isEmpty) return {};
    final checked = await _checkLocalRecoverableBlobsForPeer([
      for (final i in valid) (key: i.key, blobHash: i.blobHash, tier: i.tier),
    ]);
    for (final i in valid) {
      if (i.tier != SyncBlobTier.motion ||
          checked[i.key] == true ||
          !current() ||
          !matches(i)) {
        continue;
      }
      final r = _deliveryRecord(i.photoId)!;
      final version = await store.syncChannel.invokeMapMethod<String, Object?>(
        'snapshotPartnerMotion',
        {
          'spaceId': store.space.spaceId,
          'photoHash': r.sha256,
          'digest': i.blobHash,
        },
      );
      checked[i.key] = version?['digest'] == i.blobHash;
    }
    if (!current() ||
        !checked.containsValue(true) ||
        !await _persistRemoteProjections() ||
        !await store.flushChanges() ||
        !current()) {
      return {};
    }
    return {for (final i in valid) i.key: checked[i.key] == true && matches(i)};
  }

  /// Call on explicit refresh. A null response means no scoped evidence.
  Future<Map<String, PhotoDelivery>?> refreshPhotoDelivery(
    Iterable<String> ids,
  ) async {
    if (_refreshingDelivery) return null;
    _refreshingDelivery = true;
    try {
      return await _refreshDelivery(ids);
    } finally {
      _pendingPhotoEvidence.clear();
      _refreshingDelivery = false;
    }
  }

  Future<Map<String, PhotoDelivery>?> _refreshDelivery(
    Iterable<String> ids,
  ) async {
    final store = coupleSpaceStore;
    final lan = store.activeTransport;
    if (_disposed || lan is! LanRealtimeTransport) return null;
    final peer = _resolveBoundPartnerPeerId(lan);
    if (peer == null) return null;
    final session = await lan.partnerProofSession(peer);
    if (session == null) return null;
    bool current() =>
        !_disposed &&
        identical(lan, store.activeTransport) &&
        _resolveBoundPartnerPeerId(lan) == peer;
    if (!current()) return null;
    final targets = <String, String>{};
    final items = <({String key, String blobHash, SyncBlobTier tier})>[];
    for (final id in ids) {
      final r = _deliveryRecord(id);
      if (r == null) continue;
      for (final t in [
        SyncBlobTier.original,
        if (r.isMotionPhoto) SyncBlobTier.motion,
      ]) {
        final hash = t == SyncBlobTier.original ? r.sha256 : r.motionBlobHash;
        final key = _deliveryKey(r, t);
        if (targets.containsKey(key) || !LanAddressGuard.isValidBlobHash(hash)) {
          continue;
        }
        targets[key] = r.photoId;
        items.add((key: key, blobHash: hash, tier: t));
      }
    }
    if (items.isEmpty) return {};
    final reply = await lan.queryPeerRecoverableBlobs(
      peerId: peer,
      items: items,
      expectedSession: session,
      receiptPhotoIds: targets,
      timeout: const Duration(seconds: 30),
    );
    if (reply == null ||
        session != await lan.partnerProofSession(peer) ||
        !current()) {
      return null;
    }
    final now = store.currentNowMs();
    final updates = <String, int>{};
    for (final item in items) {
      final r = _deliveryRecord(targets[item.key]!);
      if (r != null &&
          _deliveryKey(r, item.tier) == item.key &&
          reply[item.key] == true) {
        updates[_deviceKey(peer, item.key)] = now;
      }
    }
    if (updates.isNotEmpty) {
      _pendingPhotoEvidence.addAll(updates);
      if (!await store.flushChanges() ||
          !current() ||
          _pendingPhotoEvidence.isEmpty) {
        return null;
      }
      _savedPhotoEvidence.addAll(updates);
    }
    return {
      for (final id in targets.values.toSet())
        id: ?photoDelivery(id, peerId: peer),
    };
  }
}
