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
  });

  final String peerId;
  final int checkedAtMs;
  final bool inconclusive;
  final int checkedCount;
  final int confirmedCount;
}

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

  /// Call on explicit refresh. A null response means no scoped evidence.
  /// When [targetPeerId] is provided, queries ONLY that authorized online
  /// device and never falls back to another peer.
  Future<Map<String, PhotoDelivery>?> refreshPhotoDelivery(
    Iterable<String> ids, {
    String? targetPeerId,
  }) async {
    if (_refreshingDelivery) return null;
    _refreshingDelivery = true;
    try {
      return await _refreshDelivery(ids, targetPeerId: targetPeerId);
    } finally {
      _pendingPhotoEvidence.clear();
      _refreshingDelivery = false;
    }
  }

  Future<Map<String, PhotoDelivery>?> _refreshDelivery(
    Iterable<String> ids, {
    String? targetPeerId,
  }) async {
    final store = coupleSpaceStore;
    final lan = store.activeTransport;
    if (_disposed || lan is! LanRealtimeTransport) return null;
    final peer = _resolveBoundPartnerPeerId(lan, targetPeerId: targetPeerId);
    if (peer == null) return null;
    final startSpaceId = store.space.spaceId;
    final startPartnerMemberId = store.space.partner?.memberId ?? '';
    final session = await lan.partnerProofSession(peer);
    if (session == null) return null;
    bool current() =>
        !_disposed &&
        store.isPaired &&
        store.space.spaceId == startSpaceId &&
        (store.space.partner?.memberId ?? '') == startPartnerMemberId &&
        identical(lan, store.activeTransport) &&
        _resolveBoundPartnerPeerId(lan, targetPeerId: peer) == peer;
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
    final now = store.currentNowMs();
    if (reply == null ||
        session != await lan.partnerProofSession(peer) ||
        !current()) {
      if (current()) {
        _lastDeliveryCheckByPeer[peer] = PartnerDeviceDeliveryCheck(
          peerId: peer,
          checkedAtMs: now,
          inconclusive: true,
          checkedCount: targets.values.toSet().length,
          confirmedCount: 0,
        );
      }
      return null;
    }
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
          session != await lan.partnerProofSession(peer) ||
          !current() ||
          _pendingPhotoEvidence.isEmpty) {
        return null;
      }
      _savedPhotoEvidence.addAll(updates);
    }
    final queriedIds = targets.values.toSet();
    final resultMap = <String, PhotoDelivery>{
      for (final id in queriedIds) id: ?photoDelivery(id, peerId: peer),
    };
    _lastDeliveryCheckByPeer[peer] = PartnerDeviceDeliveryCheck(
      peerId: peer,
      checkedAtMs: now,
      inconclusive: false,
      checkedCount: queriedIds.length,
      confirmedCount: resultMap.values.where((d) => d.fullySaved).length,
    );
    return resultMap;
  }
}
