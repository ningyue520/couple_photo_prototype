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

  int? get latestConfirmedAtMs {
    final orig = originalAtMs;
    final motion = motionAtMs;
    if (orig == null) return motion;
    if (motion == null) return orig;
    return orig >= motion ? orig : motion;
  }
}

/// Local-only normalized display label for one authorized partner device.
@immutable
class PartnerDeviceLabel {
  const PartnerDeviceLabel({
    required this.deviceId,
    required this.displayLabel,
    required this.isOnline,
    required this.addedAtMs,
  });

  final String deviceId;
  final String displayLabel;
  final bool isOnline;
  final int addedAtMs;
}

/// Session-only latest active check outcome for a single partner device.
/// Never persisted and never used to fabricate missing-file or disk-full causes.
@immutable
class PartnerDeviceDeliveryCheck {
  const PartnerDeviceDeliveryCheck({
    required this.peerId,
    required this.checkedAtMs,
    required this.inconclusive,
    required this.checkedCount,
    required this.confirmedCount,
    this.results = const <String, PhotoDelivery>{},
    this.checkOrder = 0,
  });

  final String peerId;
  final int checkedAtMs;
  final bool inconclusive;
  final int checkedCount;
  final int confirmedCount;
  final Map<String, PhotoDelivery> results;
  final int checkOrder;
}

class _DeliveryRefreshCoordinator {
  int activeCount = 0;
  int checkOrderSeq = 0;
  final Map<String, int> peerRequestSeq = <String, int>{};
  Future<void> commitTail = Future<void>.value();

  int nextSeqForPeer(String peerId) {
    final next = (peerRequestSeq[peerId] ?? 0) + 1;
    peerRequestSeq[peerId] = next;
    return next;
  }

  bool isLatestForPeer(String peerId, int seq) => peerRequestSeq[peerId] == seq;

  int nextCheckOrder() => ++checkOrderSeq;
}

final Expando<_DeliveryRefreshCoordinator> _deliveryCoordinatorByBridge =
    Expando<_DeliveryRefreshCoordinator>('couple_library_delivery_coord');

/// Unified per-device and union delivery summary shared by Sync Center, EXIF
/// darkroom sheet, and Transfer Queue sheet.
@immutable
class PhotoDeliverySummary {
  const PhotoDeliverySummary({
    required this.perDevice,
    required this.unionFullySaved,
    required this.unionLatestConfirmedAtMs,
    required this.unionHasOriginalPendingMotion,
    required this.latestOriginalAtMs,
    required this.confirmedDeviceIds,
  });

  static const PhotoDeliverySummary empty = PhotoDeliverySummary(
    perDevice: <String, PhotoDelivery>{},
    unionFullySaved: false,
    unionLatestConfirmedAtMs: null,
    unionHasOriginalPendingMotion: false,
    latestOriginalAtMs: null,
    confirmedDeviceIds: <String>[],
  );

  final Map<String, PhotoDelivery> perDevice;
  final bool unionFullySaved;
  final int? unionLatestConfirmedAtMs;
  final bool unionHasOriginalPendingMotion;
  final int? latestOriginalAtMs;
  final List<String> confirmedDeviceIds;
}

/// Resolves deduplicated partner devices with deterministic local-only suffixes
/// (`(1)`, `(2)`) when multiple devices share the same display name.
List<PartnerDeviceLabel> resolvePartnerDeviceLabels(
  CoupleSpaceStore store, {
  LanRealtimeTransport? transport,
}) {
  final partner = store.space.partner;
  if (partner == null || !store.isPaired) {
    return const <PartnerDeviceLabel>[];
  }
  final effectiveTransport =
      transport ??
      (store.activeTransport is LanRealtimeTransport
          ? store.activeTransport as LanRealtimeTransport
          : null);
  final seen = <String>{};
  final devices = <SyncDevice>[];
  for (final device in partner.devices) {
    final id = device.deviceId.trim();
    if (id.isEmpty ||
        !seen.add(id) ||
        store.mergeEngine.isDeviceRevoked(id)) {
      continue;
    }
    devices.add(device);
  }
  if (devices.isEmpty) return const <PartnerDeviceLabel>[];

  String baseNameOf(SyncDevice d) {
    final trimmed = d.deviceName.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return switch (d.formFactor) {
      DeviceFormFactor.tablet => '伴侣平板',
      DeviceFormFactor.foldable => '伴侣折叠屏',
      DeviceFormFactor.desktop => '伴侣电脑',
      DeviceFormFactor.phone => '伴侣手机',
      DeviceFormFactor.unknown => '伴侣设备',
    };
  }

  final byBaseName = <String, List<SyncDevice>>{};
  for (final d in devices) {
    byBaseName.putIfAbsent(baseNameOf(d), () => <SyncDevice>[]).add(d);
  }
  final suffixById = <String, int>{};
  for (final group in byBaseName.values) {
    if (group.length <= 1) continue;
    final sorted = List<SyncDevice>.of(group)
      ..sort((a, b) {
        final byTime = a.addedAtMs.compareTo(b.addedAtMs);
        if (byTime != 0) return byTime;
        return a.deviceId.compareTo(b.deviceId);
      });
    for (var i = 0; i < sorted.length; i++) {
      suffixById[sorted[i].deviceId.trim()] = i + 1;
    }
  }

  final labels = <PartnerDeviceLabel>[];
  for (final d in devices) {
    final id = d.deviceId.trim();
    final base = baseNameOf(d);
    final idx = suffixById[id];
    final label = idx == null ? base : '$base ($idx)';
    final online = effectiveTransport != null
        ? effectiveTransport.connectedPeerIds.contains(id)
        : d.isOnline;
    labels.add(
      PartnerDeviceLabel(
        deviceId: id,
        displayLabel: label,
        isOnline: online,
        addedAtMs: d.addedAtMs,
      ),
    );
  }
  return List<PartnerDeviceLabel>.unmodifiable(labels);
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
    final cleanPeer = peerId.trim();
    final r = _deliveryRecord(id);
    if (r == null ||
        cleanPeer.isEmpty ||
        coupleSpaceStore.mergeEngine.isDeviceRevoked(cleanPeer) ||
        coupleSpaceStore.space.partner?.devices.any(
              (d) => d.deviceId == cleanPeer,
            ) !=
            true) {
      return null;
    }
    int? at(SyncBlobTier t) =>
        _savedPhotoEvidence[_deviceKey(cleanPeer, _deliveryKey(r, t))];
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
    final startSpaceId = store.space.spaceId;
    final startPartnerMemberId = store.space.partner?.memberId ?? '';
    bool current() =>
        !_disposed &&
        store.isPaired &&
        store.space.spaceId == startSpaceId &&
        (store.space.partner?.memberId ?? '') == startPartnerMemberId &&
        !store.mergeEngine.isDeviceRevoked(peer) &&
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

  /// Unified per-device and union evidence summary for [id].
  /// Union `fullySaved` requires at least one single authorized partner device
  /// to have confirmed every required component (never stitches components
  /// across different devices).
  PhotoDeliverySummary resolvePhotoDeliverySummary(String id) {
    final labels = resolvePartnerDeviceLabels(coupleSpaceStore);
    if (labels.isEmpty) return PhotoDeliverySummary.empty;
    final perDevice = <String, PhotoDelivery>{};
    final confirmedDevices = <String>[];
    int? unionLatestConfirmed;
    int? latestOriginal;
    var hasOrigPendingMotion = false;
    for (final device in labels) {
      final evidence = photoDelivery(id, peerId: device.deviceId);
      if (evidence == null) continue;
      perDevice[device.deviceId] = evidence;
      if (evidence.originalAtMs != null) {
        if (latestOriginal == null || evidence.originalAtMs! > latestOriginal) {
          latestOriginal = evidence.originalAtMs;
        }
      }
      if (evidence.fullySaved) {
        confirmedDevices.add(device.deviceId);
        final ts = evidence.latestConfirmedAtMs;
        if (ts != null &&
            (unionLatestConfirmed == null || ts > unionLatestConfirmed)) {
          unionLatestConfirmed = ts;
        }
      } else if (evidence.originalAtMs != null &&
          evidence.requiresMotion &&
          evidence.motionAtMs == null) {
        hasOrigPendingMotion = true;
      }
    }
    return PhotoDeliverySummary(
      perDevice: Map<String, PhotoDelivery>.unmodifiable(perDevice),
      unionFullySaved: confirmedDevices.isNotEmpty,
      unionLatestConfirmedAtMs: unionLatestConfirmed,
      unionHasOriginalPendingMotion:
          confirmedDevices.isEmpty && hasOrigPendingMotion,
      latestOriginalAtMs: latestOriginal,
      confirmedDeviceIds: List<String>.unmodifiable(confirmedDevices),
    );
  }

  /// Returns session-only latest active check metadata for [peerId], if any.
  PartnerDeviceDeliveryCheck? lastDeliveryCheckForPeer(String peerId) {
    final clean = peerId.trim();
    if (clean.isEmpty) return null;
    if (!coupleSpaceStore.isPaired ||
        coupleSpaceStore.isCurrentDeviceRevoked ||
        coupleSpaceStore.isOutboundSyncBlocked ||
        coupleSpaceStore.mergeEngine.isDeviceRevoked(clean) ||
        coupleSpaceStore.space.partner?.devices.any(
              (d) => d.deviceId == clean,
            ) !=
            true) {
      return null;
    }
    return _lastDeliveryCheckByPeer[clean];
  }

  _DeliveryRefreshCoordinator get _deliveryCoordinator {
    final existing = _deliveryCoordinatorByBridge[this];
    if (existing != null) return existing;
    final created = _DeliveryRefreshCoordinator();
    _deliveryCoordinatorByBridge[this] = created;
    return created;
  }

  Future<T> _runSerializedDeliveryCommit<T>(
    _DeliveryRefreshCoordinator coord,
    Future<T> Function() action,
  ) {
    final prev = coord.commitTail;
    final done = Completer<void>();
    coord.commitTail = done.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!done.isCompleted) done.complete();
    });
  }

  /// Call on explicit refresh. A null response means no scoped evidence.
  /// When [targetPeerId] is provided, queries ONLY that authorized online
  /// device and never falls back to another peer.
  Future<Map<String, PhotoDelivery>?> refreshPhotoDelivery(
    Iterable<String> ids, {
    String? targetPeerId,
  }) async {
    final coord = _deliveryCoordinator;
    coord.activeCount++;
    _refreshingDelivery = true;
    try {
      return await _refreshDelivery(ids, targetPeerId: targetPeerId);
    } finally {
      coord.activeCount--;
      _refreshingDelivery = coord.activeCount > 0;
    }
  }

  Future<Map<String, PhotoDelivery>?> _refreshDelivery(
    Iterable<String> ids, {
    String? targetPeerId,
  }) async {
    final store = coupleSpaceStore;
    final lan = store.activeTransport;
    if (_disposed || !_refreshingDelivery || lan is! LanRealtimeTransport) {
      return null;
    }
    final coord = _deliveryCoordinator;
    final startSpaceId = store.space.spaceId;
    final startPartnerMemberId = store.space.partner?.memberId ?? '';

    bool authorizedPeerScope(String candidatePeer) =>
        !_disposed &&
        store.isPaired &&
        !store.loadFailed &&
        !store.isStorageFrozen &&
        !store.isCurrentDeviceRevoked &&
        !store.isOutboundSyncBlocked &&
        libraryStore.isLoaded &&
        !libraryStore.loadFailed &&
        !libraryStore.isStorageFrozen &&
        store.space.spaceId == startSpaceId &&
        (store.space.partner?.memberId ?? '') == startPartnerMemberId &&
        !store.mergeEngine.isDeviceRevoked(candidatePeer) &&
        store.space.partner?.devices.any(
              (d) => d.deviceId.trim() == candidatePeer,
            ) ==
            true;

    bool currentConnected(String candidatePeer) =>
        authorizedPeerScope(candidatePeer) &&
        identical(lan, store.activeTransport) &&
        _resolveBoundPartnerPeerId(lan, targetPeerId: candidatePeer) ==
            candidatePeer;

    final queriedPhotoIds = <String>[];
    final seenPhotoIds = <String>{};
    final origKeyByPhoto = <String, String>{};
    final motionKeyByPhoto = <String, String>{};
    final targets = <String, String>{};
    final items = <({String key, String blobHash, SyncBlobTier tier})>[];
    for (final id in ids) {
      final r = _deliveryRecord(id);
      if (r == null) continue;
      if (seenPhotoIds.add(r.photoId)) {
        queriedPhotoIds.add(r.photoId);
      }
      for (final t in [
        SyncBlobTier.original,
        if (r.isMotionPhoto) SyncBlobTier.motion,
      ]) {
        final hash = t == SyncBlobTier.original ? r.sha256 : r.motionBlobHash;
        final key = _deliveryKey(r, t);
        if (!LanAddressGuard.isValidBlobHash(hash)) {
          continue;
        }
        if (t == SyncBlobTier.original) {
          origKeyByPhoto[r.photoId] = key;
        } else {
          motionKeyByPhoto[r.photoId] = key;
        }
        if (targets.containsKey(key)) {
          continue;
        }
        targets[key] = r.photoId;
        items.add((key: key, blobHash: hash, tier: t));
      }
    }

    final peer = _resolveBoundPartnerPeerId(lan, targetPeerId: targetPeerId);
    if (peer == null) {
      final cleanTarget = targetPeerId?.trim() ?? '';
      if (cleanTarget.isNotEmpty &&
          queriedPhotoIds.isNotEmpty &&
          authorizedPeerScope(cleanTarget)) {
        coord.nextSeqForPeer(cleanTarget);
        _lastDeliveryCheckByPeer[cleanTarget] = PartnerDeviceDeliveryCheck(
          peerId: cleanTarget,
          checkedAtMs: store.currentNowMs(),
          inconclusive: true,
          checkedCount: queriedPhotoIds.length,
          confirmedCount: 0,
          checkOrder: coord.nextCheckOrder(),
        );
      }
      return null;
    }

    if (items.isEmpty) return {};

    final reqSeq = coord.nextSeqForPeer(peer);
    bool isLatest() => coord.isLatestForPeer(peer, reqSeq);

    void recordInconclusive(int checkedAtMs) {
      if (!isLatest() || !authorizedPeerScope(peer)) return;
      _lastDeliveryCheckByPeer[peer] = PartnerDeviceDeliveryCheck(
        peerId: peer,
        checkedAtMs: checkedAtMs,
        inconclusive: true,
        checkedCount: queriedPhotoIds.length,
        confirmedCount: 0,
        checkOrder: coord.nextCheckOrder(),
      );
    }

    final session = await lan.partnerProofSession(peer);
    if (!isLatest()) return null;
    if (session == null || !currentConnected(peer)) {
      recordInconclusive(store.currentNowMs());
      return null;
    }

    final reply = await lan.queryPeerRecoverableBlobs(
      peerId: peer,
      items: items,
      expectedSession: session,
      receiptPhotoIds: targets,
      timeout: const Duration(seconds: 30),
    );
    final now = store.currentNowMs();
    if (!isLatest()) return null;

    final bool missingKey =
        reply == null || items.any((item) => !reply.containsKey(item.key));
    final afterReplySession = await lan.partnerProofSession(peer);
    if (!isLatest()) return null;
    if (missingKey ||
        afterReplySession != session ||
        !currentConnected(peer)) {
      recordInconclusive(now);
      return null;
    }

    return _runSerializedDeliveryCommit(coord, () async {
      if (!isLatest()) return null;
      if (!currentConnected(peer)) {
        recordInconclusive(now);
        return null;
      }

      final roundResults = <String, PhotoDelivery>{};
      final updates = <String, int>{};
      for (final photoId in queriedPhotoIds) {
        final r = _deliveryRecord(photoId);
        if (r == null || r.photoId != photoId) continue;

        final origKey = origKeyByPhoto[photoId];
        final origMatches =
            origKey != null && _deliveryKey(r, SyncBlobTier.original) == origKey;
        final origOk = origMatches && reply[origKey] == true;

        final requiresMotion = r.isMotionPhoto;
        final motionKey = motionKeyByPhoto[photoId];
        final motionMatches =
            requiresMotion &&
            motionKey != null &&
            _deliveryKey(r, SyncBlobTier.motion) == motionKey;
        final motionOk = motionMatches && reply[motionKey] == true;

        roundResults[photoId] = (
          originalAtMs: origOk ? now : null,
          motionAtMs: requiresMotion && motionOk ? now : null,
          requiresMotion: requiresMotion,
        );

        if (!requiresMotion) {
          if (origOk) {
            updates[_deviceKey(peer, origKey)] = now;
          }
        } else if (origOk && motionOk) {
          updates[_deviceKey(peer, origKey)] = now;
          updates[_deviceKey(peer, motionKey)] = now;
        } else if (origOk) {
          final existingHist = photoDelivery(photoId, peerId: peer);
          if (existingHist == null || !existingHist.fullySaved) {
            updates[_deviceKey(peer, origKey)] = now;
          }
        }
      }

      if (updates.isNotEmpty) {
        _pendingPhotoEvidence
          ..clear()
          ..addAll(updates);
        var flushed = false;
        try {
          flushed = await store.flushChanges();
        } catch (_) {
          flushed = false;
        }
        final afterFlushSession = await lan.partnerProofSession(peer);
        final stillPending = _pendingPhotoEvidence.isNotEmpty;
        _pendingPhotoEvidence.clear();
        if (!isLatest()) return null;
        if (!flushed ||
            !stillPending ||
            afterFlushSession != session ||
            !currentConnected(peer)) {
          recordInconclusive(now);
          return null;
        }
        _savedPhotoEvidence.addAll(updates);
      }

      final frozenResults = Map<String, PhotoDelivery>.unmodifiable(
        roundResults,
      );
      _lastDeliveryCheckByPeer[peer] = PartnerDeviceDeliveryCheck(
        peerId: peer,
        checkedAtMs: now,
        inconclusive: false,
        checkedCount: frozenResults.length,
        confirmedCount: frozenResults.values.where((d) => d.fullySaved).length,
        results: frozenResults,
        checkOrder: coord.nextCheckOrder(),
      );
      return frozenResults;
    });
  }
}
