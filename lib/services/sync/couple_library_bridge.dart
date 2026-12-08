import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/album_model.dart';
import '../../models/couple_space_model.dart';
import '../../models/text_highlight_span.dart';
import '../../models/time_capsule_model.dart';
import '../../models/trash_item_model.dart';
import '../../models/voice_note_model.dart';
import '../../utils/image_providers.dart';
import '../album_library_store.dart';
import '../memory_interaction_store.dart';
import '../rituals_store.dart';
import '../voice_note_service.dart';
import 'couple_space_store.dart';
import 'couple_sync_merge_engine.dart';
import 'couple_sync_protocol.dart';
import 'lan_realtime_transport.dart';

String _computeSha256BytesHexIsolate(Uint8List bytes) =>
    SyncCryptoHelper.sha256BytesHex(bytes);

/// 双人首次存量补推与增量同步实时进度快照（供配对页/同步中心/顶栏胶囊轻量监听）。
@immutable
class CoupleSyncProgress {
  const CoupleSyncProgress({
    this.syncedCount = 0,
    this.totalCount = 0,
    this.isSyncing = false,
    this.statusText = '',
  });

  final int syncedCount;
  final int totalCount;
  final bool isSyncing;
  final String statusText;

  double get fraction => totalCount <= 0
      ? (isSyncing ? 0.0 : 1.0)
      : (syncedCount / totalCount).clamp(0.0, 1.0);

  CoupleSyncProgress copyWith({
    int? syncedCount,
    int? totalCount,
    bool? isSyncing,
    String? statusText,
  }) {
    return CoupleSyncProgress(
      syncedCount: syncedCount ?? this.syncedCount,
      totalCount: totalCount ?? this.totalCount,
      isSyncing: isSyncing ?? this.isSyncing,
      statusText: statusText ?? this.statusText,
    );
  }
}

/// 带挚爱保护锁与「仅在我这里隐藏」出口的照片删除结果。
@immutable
class BridgeDeletePhotoResult {
  const BridgeDeletePhotoResult({
    required this.deleted,
    required this.decision,
    this.hiddenForMeOnly = false,
    this.trashBatchId,
    this.message = '',
  });

  final bool deleted;
  final DeleteGuardDecision decision;
  final bool hiddenForMeOnly;
  final String? trashBatchId;
  final String message;

  bool get blockedByProtectionLock =>
      !deleted &&
      (decision == DeleteGuardDecision.blockedByMutualFavoriteLock ||
          decision == DeleteGuardDecision.blockedByPartnerLikeLock);
}

/// V11.0 核心双人数据总线：双向桥接 [AlbumLibraryStore]、[MemoryInteractionStore]、
/// [RitualsStore] 与 [CoupleSpaceStore]。
///
/// 核心保障：
/// 1. **单人未配对 0 开销、0 触发**：`!coupleSpaceStore.isPaired` 时直接短路，不生成任何同步任务；
/// 2. **三层隔离与暗室硬拦截**：`personal` 私享相册与未揭晓 `surpriseDraft` 绝不发给伴侣；
///    任何含 `vault`/`.wyvm`/`decoy_vault`/`..` 的路径或载荷 100% 硬拦截；
/// 3. **防回放死循环（Echo Suppression）**：远端回放修改本地仓库期间启用双重静默锁，
///    严禁将远端变更二次外发；
/// 4. **编年合册 `sha256` 去重**：双端并发导入相同照片时自动融合，不产生重复条目。
class CoupleLibraryBridge {
  CoupleLibraryBridge({
    required this.libraryStore,
    required this.coupleSpaceStore,
    this.interactionStore,
    this.ritualsStore,
    this.defaultNewAlbumLayer = SpaceIsolationLayer.shared,
  }) {
    libraryStore.addLocalMutationListener(_onLocalLibraryMutation);
    libraryStore.addPhotosTransferredToVaultListener(_onPhotosTransferredToVault);
    libraryStore.addListener(_onLibraryStoreChanged);
    coupleSpaceStore.addRemoteOpsAppliedListener(_onRemoteOpsApplied);
    coupleSpaceStore.addPartnerUnboundListener(_onPartnerUnbound);
    coupleSpaceStore.addListener(_onCoupleSpaceChanged);
    coupleSpaceStore.onRequestBackfill = _handleStoreRequestedBackfill;
    coupleSpaceStore.onRevealSurpriseAlbum = revealSurpriseAlbumAndSync;
    coupleSpaceStore.onAttachVoiceNoteAndSync = _handleStoreAttachVoiceNote;
    coupleSpaceStore.onEnsureSyncedVoiceNoteLocal = ensureSyncedVoiceNoteLocal;
    coupleSpaceStore.onDeliverTimeCapsuleViaBridge =
        _handleStoreDeliverTimeCapsule;
    if (interactionStore != null &&
        interactionStore!.externalReferencedVoiceFileNamesProvider == null) {
      interactionStore!.externalReferencedVoiceFileNamesProvider =
          _collectProtectedExternalVoiceFileNames;
    }
    coupleSpaceStore.registerBridgeStateHooks(
      exporter: _exportBridgeState,
      importer: _importBridgeState,
    );
    coupleSpaceStore.registerPhotoLayerResolver(_resolveLocalPhotoLayer);
    PhotoImageProviders.onMissingSyncBlobRequestedWithTier =
        _handleMissingSyncBlobWithTier;
    _onCoupleSpaceChanged();
  }

  final AlbumLibraryStore libraryStore;
  final CoupleSpaceStore coupleSpaceStore;
  final MemoryInteractionStore? interactionStore;
  final RitualsStore? ritualsStore;
  final SpaceIsolationLayer defaultNewAlbumLayer;

  final Map<String, SpaceIsolationLayer> _albumLayers =
      <String, SpaceIsolationLayer>{};
  /// 用户主动显式设为「仅自己私享」的相册集合（即使重新配对也严禁自动改为共享）。
  final Set<String> _explicitPersonalAlbumIds = <String>{};

  /// Albums retained after unbinding remain personal until explicitly shared.
  final Set<String> _unbindFrozenAlbumIds = <String>{};
  bool _legacyImportedUnbindFrozenCandidate = false;
  String _lastPairedSpaceId = '';
  String _frozenUnboundSpaceId = '';
  bool _freezeAlbumsWhenLoaded = false;
  final Set<String> _explicitAfterFreeze = <String>{};
  final Set<String> _appliedRemoteDiaryIds = <String>{};
  final Set<String> _hiddenForMePhotoIds = <String>{};
  final Set<String> _inFlightBlobDownloads = <String>{};
  final Set<String> _inFlightShaBackfillKeys = <String>{};
  final Set<String> _pendingConfirmedTrashIds = <String>{};
  final Set<String> _backfilledSpaceIds = <String>{};
  final Set<String> _uploadedThumbBlobKeys = <String>{};
  final Set<String> _pendingVoiceUploadFileNames = <String>{};
  final Set<String> _uploadedVoiceBlobKeys = <String>{};
  final Map<String, Uint8List> _pendingEncryptedVoiceBlobs =
      <String, Uint8List>{};
  final Map<String, String> _voiceCipherShaByFileName = <String, String>{};
  final Map<String, String> _voiceFileNameByBlobHash = <String, String>{};
  final ValueNotifier<CoupleSyncProgress> _syncProgressNotifier =
      ValueNotifier<CoupleSyncProgress>(const CoupleSyncProgress());
  Future<void>? _backfillInFlight;
  Future<void>? _voiceBackfillInFlight;
  StreamSubscription<InboundLanBlobPacket>? _lanBlobSub;
  CoupleSyncTransport? _attachedTransportRef;
  String _lastSyncedCoupleNamesKey = '';

  static const String _sealedCapsuleV2Prefix = 'v2_enc:';
  static const int _maxInboundBlobBytes = 64 * 1024 * 1024;
  static const int _maxBackfillHashFileBytes = 48 * 1024 * 1024;
  static const int _isolateHashThresholdBytes = 256 * 1024;
  static const int _maxPendingEncryptedVoiceCacheEntries = 32;

  /// 将合法语音留声文件名确定性映射为符合三传输层 64-hex 规范的逻辑 Blob 哈希。
  static String voiceRemoteBlobHashForFileName(String voiceFileName) =>
      SyncCryptoHelper.sha256Hex(
        'withyou:v11.2:voice_blob:${voiceFileName.trim()}',
      );

  /// 双人同步实时进度通知器（供配对页、同步中心与状态胶囊直接订阅）。
  ValueListenable<CoupleSyncProgress> get syncProgressListenable =>
      _syncProgressNotifier;

  /// 将 Dart [SyncBlobTier] 映射到 Android 原生通道契约 1 约定的 wire 值（`thumb`/`original`/`voice`）。
  static String _nativeWireTier(SyncBlobTier tier) => tier.nativeWireTier;

  Map<String, dynamic> _exportBridgeState() {
    return <String, dynamic>{
      'frozenUnboundSpaceId': _frozenUnboundSpaceId,
      'freezeAlbumsWhenLoaded': _freezeAlbumsWhenLoaded,
      'explicitAfterFreeze': _explicitAfterFreeze.toList(),
      'albumLayers': <String, String>{
        for (final entry in _albumLayers.entries)
          entry.key: entry.value.storageValue,
      },
      'explicitPersonalAlbumIds': _explicitPersonalAlbumIds.toList(
        growable: false,
      ),
      if (_unbindFrozenAlbumIds.isNotEmpty)
        'unbindFrozenAlbumIds': _unbindFrozenAlbumIds.toList(growable: false),
      'hiddenForMePhotoIds': _hiddenForMePhotoIds.toList(growable: false),
      'appliedRemoteDiaryIds': _appliedRemoteDiaryIds.toList(growable: false),
      if (_backfilledSpaceIds.isNotEmpty)
        'backfilledSpaceIds': _backfilledSpaceIds.toList(growable: false),
      if (_lastPairedSpaceId.isNotEmpty) 'lastPairedSpaceId': _lastPairedSpaceId,
      if (_voiceCipherShaByFileName.isNotEmpty)
        'voiceCipherShaByFileName': Map<String, String>.from(
          _voiceCipherShaByFileName,
        ),
      if (_pendingVoiceUploadFileNames.isNotEmpty)
        'pendingVoiceUploadFileNames': _pendingVoiceUploadFileNames.toList(
          growable: false,
        ),
    };
  }

  void _importBridgeState(Map<String, dynamic> data) {
    _frozenUnboundSpaceId = data['frozenUnboundSpaceId'] as String? ?? '';
    _freezeAlbumsWhenLoaded = data['freezeAlbumsWhenLoaded'] == true;
    _explicitAfterFreeze
      ..clear()
      ..addAll(
        (data['explicitAfterFreeze'] as List? ?? const []).whereType<String>(),
      );
    final rawLayers = data['albumLayers'];
    if (rawLayers is Map) {
      _albumLayers.clear();
      for (final entry in rawLayers.entries) {
        final albumId = entry.key.toString().trim();
        if (albumId.isEmpty || _isUnsafeText(albumId)) continue;
        _albumLayers[albumId] = SpaceIsolationLayer.fromStorage(
          entry.value?.toString(),
        );
      }
    }
    final hasExplicitField = data.containsKey('explicitPersonalAlbumIds');
    final rawExplicitPersonal = data['explicitPersonalAlbumIds'];
    _explicitPersonalAlbumIds.clear();
    if (rawExplicitPersonal is List) {
      _explicitPersonalAlbumIds.addAll(
        rawExplicitPersonal
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty && !_isUnsafeText(s)),
      );
    }
    final rawUnbindFrozen = data['unbindFrozenAlbumIds'];
    _unbindFrozenAlbumIds.clear();
    if (rawUnbindFrozen is List) {
      _unbindFrozenAlbumIds.addAll(
        rawUnbindFrozen
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty && !_isUnsafeText(s)),
      );
    }
    // 兼容历史老版本：若旧快照缺少 explicitPersonalAlbumIds / unbindFrozenAlbumIds 字段，
    // 且全库记录都被旧解绑逻辑写死为 personal 且当前处于已解绑/未配对态，记为迁移自愈候选。
    _legacyImportedUnbindFrozenCandidate =
        !hasExplicitField &&
        _unbindFrozenAlbumIds.isEmpty &&
        _albumLayers.isNotEmpty &&
        _albumLayers.values.every((l) => l == SpaceIsolationLayer.personal) &&
        !coupleSpaceStore.isPaired;
    final rawHidden = data['hiddenForMePhotoIds'];
    if (rawHidden is List) {
      _hiddenForMePhotoIds
        ..clear()
        ..addAll(
          rawHidden
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty && !_isUnsafeText(s)),
        );
    }
    final rawAppliedDiaries = data['appliedRemoteDiaryIds'];
    if (rawAppliedDiaries is List) {
      _appliedRemoteDiaryIds
        ..clear()
        ..addAll(
          rawAppliedDiaries
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty),
        );
    }
    final rawBackfilled = data['backfilledSpaceIds'];
    if (rawBackfilled is List) {
      _backfilledSpaceIds
        ..clear()
        ..addAll(
          rawBackfilled
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty && !_isUnsafeText(s)),
        );
    }
    final rawVoiceCipherMap = data['voiceCipherShaByFileName'];
    if (rawVoiceCipherMap is Map) {
      _voiceCipherShaByFileName.clear();
      for (final entry in rawVoiceCipherMap.entries) {
        final fileName = entry.key.toString().trim();
        final cipherSha = entry.value?.toString().trim().toLowerCase() ?? '';
        if (!VoiceNoteAttachment.isValidFileName(fileName) ||
            _isUnsafeText(fileName) ||
            !LanAddressGuard.isValidBlobHash(cipherSha)) {
          continue;
        }
        _voiceCipherShaByFileName[fileName] = cipherSha;
        _voiceFileNameByBlobHash[voiceRemoteBlobHashForFileName(fileName)] =
            fileName;
        _voiceFileNameByBlobHash[cipherSha] = fileName;
      }
    }
    final rawPendingVoices = data['pendingVoiceUploadFileNames'];
    if (rawPendingVoices is List) {
      _pendingVoiceUploadFileNames
        ..clear()
        ..addAll(
          rawPendingVoices
              .whereType<String>()
              .map((s) => s.trim())
              .where(
                (s) =>
                    VoiceNoteAttachment.isValidFileName(s) && !_isUnsafeText(s),
              ),
        );
    }
    final rawLastPairedSpaceId =
        (data['lastPairedSpaceId'] as String?)?.trim() ?? '';
    if (rawLastPairedSpaceId.isNotEmpty && !_isUnsafeText(rawLastPairedSpaceId)) {
      _lastPairedSpaceId = rawLastPairedSpaceId;
    } else if (coupleSpaceStore.isPaired) {
      // R3-P1-APP-02: 兼容老快照缺失 lastPairedSpaceId 字段，直接锚定当前已配对空间，
      // 严防升级冷启或未跑完初次补推时被误判为换空间而清空待传语音队列与日记去重集。
      final curSpaceId = coupleSpaceStore.space.spaceId.trim();
      if (curSpaceId.isNotEmpty && !curSpaceId.startsWith('solo_')) {
        _lastPairedSpaceId = curSpaceId;
      }
    }
  }

  /// 离线整库备份恢复后清空桥接内存集合，防止旧空间隔离层残留污染恢复后的图库。
  void resetForBackupRestore() {
    _albumLayers.clear();
    _frozenUnboundSpaceId = '';
    _freezeAlbumsWhenLoaded = false;
    _explicitAfterFreeze.clear();
    _explicitPersonalAlbumIds.clear();
    _unbindFrozenAlbumIds.clear();
    _legacyImportedUnbindFrozenCandidate = false;
    _lastPairedSpaceId = '';
    _appliedRemoteDiaryIds.clear();
    _hiddenForMePhotoIds.clear();
    _inFlightBlobDownloads.clear();
    _inFlightShaBackfillKeys.clear();
    _pendingConfirmedTrashIds.clear();
    _backfilledSpaceIds.clear();
    _uploadedThumbBlobKeys.clear();
    _pendingVoiceUploadFileNames.clear();
    _uploadedVoiceBlobKeys.clear();
    _pendingEncryptedVoiceBlobs.clear();
    _voiceCipherShaByFileName.clear();
    _voiceFileNameByBlobHash.clear();
    _lastSyncedCoupleNamesKey = '';
    if (!_disposed) {
      _syncProgressNotifier.value = const CoupleSyncProgress();
    }
  }

  void _onLibraryStoreChanged() {
    _freezeEndedSpaceAlbums();
    if (_disposed || !coupleSpaceStore.isPaired) return;
    if (libraryStore.isLoaded &&
        !_backfilledSpaceIds.contains(coupleSpaceStore.space.spaceId)) {
      unawaited(triggerInitialBackfillIfNeeded());
    }
  }

  void _handleStoreRequestedBackfill() {
    if (_disposed || !coupleSpaceStore.isPaired) return;
    unawaited(triggerInitialBackfillIfNeeded());
  }

  Future<void> _handleStoreAttachVoiceNote({
    required String albumId,
    required String photoId,
    required String voiceFileName,
    required int durationMs,
    required List<double> waveformBars,
    required int recordedAtMs,
    String? authorLabel,
  }) {
    if (_disposed) return Future<void>.value();
    return attachVoiceNoteAndSync(
      albumId: albumId,
      photoId: photoId,
      voiceNote: VoiceNoteAttachment(
        voiceFileName: voiceFileName,
        durationMs: durationMs,
        waveformBars: VoiceNoteAttachment.normalizeWaveform(waveformBars),
        recordedAtMs: recordedAtMs,
        authorLabel: authorLabel ?? '',
      ),
    );
  }

  /// 配对生效或主动触发时，扫描公开相册（自动跳过个人私享/暗室/回收站），
  /// 为缺失 `sha256` 的本地照片补算真实哈希并写回，幂等入队 `albumMetaUpdate` + `photoUpsert`
  /// 并分批推送 256px WebP 缩略图（Wi-Fi 全量模式同步推送原图）。
  Future<void> triggerInitialBackfillIfNeeded({bool force = false}) {
    if (_disposed || !coupleSpaceStore.isPaired) {
      return Future<void>.value();
    }
    final existing = _backfillInFlight;
    if (existing != null) return existing;
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return Future<void>.value();

    final hasPendingThumbUpload =
        coupleSpaceStore.activeTransport != null &&
        coupleSpaceStore.hasLiveConnectedPeer &&
        _hasUnpushedPublicThumbs();
    if (!force &&
        _backfilledSpaceIds.contains(spaceId) &&
        !hasPendingThumbUpload) {
      return Future<void>.value();
    }
    if (libraryStore.albums.isEmpty && !libraryStore.isLoaded) {
      return Future<void>.value();
    }

    final future = _runInitialBackfill(spaceId: spaceId, force: force);
    _backfillInFlight = future;
    return future.whenComplete(() {
      if (identical(_backfillInFlight, future)) {
        _backfillInFlight = null;
      }
    });
  }

  /// P1-5: 统一缩略图上传状态追踪键（与回填及传输层 64-hex 逻辑键完全一致）。
  static String _thumbBlobTrackingKey(String rawSha, String photoId) {
    final cleanSha = rawSha.trim().toLowerCase();
    if (LanAddressGuard.isValidBlobHash(cleanSha)) {
      return cleanSha;
    }
    return CoupleSpaceStore.canonicalChunkBlobHash(photoId);
  }

  bool _hasUnpushedPublicThumbs() {
    if (coupleSpaceStore.space.bandwidthPolicy ==
        SyncBandwidthPolicy.metadataOnly) {
      return false;
    }
    for (final album in libraryStore.albums) {
      final layer = layerForAlbum(album.albumId);
      if (layer != SpaceIsolationLayer.shared) continue;
      for (final photo in album.photos) {
        if (!_isSafePhotoForSync(photo)) continue;
        final path = photo.assetPath.trim();
        if (path.isEmpty || path.startsWith(PhotoImageProviders.syncBlobScheme)) {
          continue;
        }
        final key = _thumbBlobTrackingKey(photo.sha256 ?? '', photo.id);
        if (key.isNotEmpty && !_uploadedThumbBlobKeys.contains(key)) {
          return true;
        }
      }
    }
    return false;
  }

  Future<void> _runInitialBackfill({
    required String spaceId,
    required bool force,
  }) async {
    if (_disposed || !coupleSpaceStore.isPaired) return;
    if (coupleSpaceStore.space.spaceId != spaceId) return;

    final eligibleAlbums = <AlbumModel>[];
    final workItems = <({AlbumModel album, SpaceIsolationLayer layer, PhotoItem photo})>[];

    for (final album in libraryStore.albums) {
      if (_isUnsafeText(album.albumId) || _isUnsafeText(album.title)) {
        _blockedVaultMutationCount += 1;
        continue;
      }
      final layer = layerForAlbum(album.albumId);
      if (layer == SpaceIsolationLayer.personal) continue;
      eligibleAlbums.add(album);
      for (final photo in album.photos) {
        if (!_isSafePhotoForSync(photo)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        workItems.add((album: album, layer: layer, photo: photo));
      }
    }

    if (eligibleAlbums.isEmpty) {
      _backfilledSpaceIds.add(spaceId);
      coupleSpaceStore.requestPersist();
      _emitSyncProgress(
        const CoupleSyncProgress(
          syncedCount: 0,
          totalCount: 0,
          isSyncing: false,
          statusText: '相册整理完成',
        ),
      );
      return;
    }

    final totalCount = workItems.length;
    var syncedCount = 0;
    final hasLiveTransport =
        coupleSpaceStore.activeTransport != null &&
        (coupleSpaceStore.hasLiveConnectedPeer ||
            coupleSpaceStore.activeTransport!.kind ==
                SyncTransportKind.webdav ||
            coupleSpaceStore.activeTransport!.kind == SyncTransportKind.cloud ||
            coupleSpaceStore.activeTransport!.kind == SyncTransportKind.mock);
    _emitSyncProgress(
      CoupleSyncProgress(
        syncedCount: 0,
        totalCount: totalCount,
        isSyncing: true,
        statusText: totalCount > 0 ? '正在整理 0 / $totalCount 张' : '正在整理待同步记录…',
      ),
    );

    try {
      for (final album in eligibleAlbums) {
        if (_disposed ||
            !coupleSpaceStore.isPaired ||
            coupleSpaceStore.space.spaceId != spaceId) {
          return;
        }
        final layer = layerForAlbum(album.albumId);
        final existingMeta = coupleSpaceStore.mergeEngine.albums[album.albumId];
        final expectedMode =
            existingMeta?.collabMode ??
            (layer == SpaceIsolationLayer.surpriseDraft
                ? AlbumCollabMode.surpriseBox
                : AlbumCollabMode.equal);
        final expectedCurator = existingMeta?.curatorMemberId.isNotEmpty == true
            ? existingMeta!.curatorMemberId
            : coupleSpaceStore.myMemberId;
        final needsAlbumMetaUpdate =
            existingMeta == null ||
            existingMeta.title != album.title ||
            existingMeta.layer != layer ||
            existingMeta.collabMode != expectedMode ||
            existingMeta.curatorMemberId != expectedCurator;
        if (needsAlbumMetaUpdate) {
          await coupleSpaceStore.configureAlbumCollab(
            albumId: album.albumId,
            title: album.title,
            mode: expectedMode,
            layer: layer,
            curatorMemberId: expectedCurator,
          );
        }
      }

      final blobUploadBatch = <Future<void>>[];
      for (final item in workItems) {
        if (_disposed ||
            !coupleSpaceStore.isPaired ||
            coupleSpaceStore.space.spaceId != spaceId) {
          return;
        }
        final photo = item.photo;
        final resolvedSha = await _resolveAndBackfillPhotoSha256(
          albumId: item.album.albumId,
          photo: photo,
        );
        if (!_isCurrentSpace(spaceId)) return;
        if (layerForAlbum(item.album.albumId) != item.layer) continue;
        final effectivePhoto =
            (resolvedSha.isNotEmpty &&
                resolvedSha != (photo.sha256 ?? '').trim().toLowerCase())
            ? photo.copyWith(sha256: resolvedSha)
            : photo;

        final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          effectivePhoto.id,
        );
        final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
        final effectiveSha = resolvedSha.isNotEmpty
            ? resolvedSha
            : (effectivePhoto.sha256?.trim().toLowerCase() ?? '');
        final existingSha = existingRecord?.sha256.trim().toLowerCase() ?? '';
        final needsUpsert =
            existingRecord == null ||
            existingRecord.albumId != item.album.albumId ||
            existingRecord.layer != item.layer ||
            (effectiveSha.isNotEmpty && existingSha != effectiveSha) ||
            existingRecord.caption != effectivePhoto.caption ||
            existingRecord.location != effectivePhoto.location ||
            existingRecord.dateLabel != effectivePhoto.dateLabel ||
            existingRecord.weatherTag != effectivePhoto.weatherTag;

        final blobKey = _thumbBlobTrackingKey(resolvedSha, effectivePhoto.id);

        if (needsUpsert) {
          final cloudHashes = item.layer == SpaceIsolationLayer.shared
              ? await _prepareCloudBlobsAndScheduleUpload(
                  effectivePhoto,
                  blobKey,
                  spaceId: spaceId,
                  albumId: item.album.albumId,
                )
              : (thumbBlobHash: '', originalBlobHash: '');
          if (!_isCurrentSpace(spaceId)) return;
          if (layerForAlbum(item.album.albumId) != item.layer) continue;
          await coupleSpaceStore.addPhoto(
            photoId: effectivePhoto.id,
            albumId: item.album.albumId,
            sha256: resolvedSha.isNotEmpty
                ? resolvedSha
                : (effectivePhoto.sha256 ?? ''),
            caption: effectivePhoto.caption,
            location: effectivePhoto.location,
            dateLabel: effectivePhoto.dateLabel,
            weatherTag: effectivePhoto.weatherTag,
            orderKey: existingRecord?.orderKey,
            takenAtMs: effectivePhoto.effectiveTakenAtMs,
            thumbBlobHash: cloudHashes.thumbBlobHash,
            originalBlobHash: cloudHashes.originalBlobHash,
            fileSizeBytes: effectivePhoto.fileSizeBytes ?? 0,
            layerOverride: item.layer,
          );
        }

        if (item.layer == SpaceIsolationLayer.shared &&
            coupleSpaceStore.activeTransport != null &&
            coupleSpaceStore.activeTransport!.kind != SyncTransportKind.cloud &&
            blobKey.isNotEmpty &&
            !effectivePhoto.assetPath
                .trim()
                .startsWith(PhotoImageProviders.syncBlobScheme) &&
            (force || !_uploadedThumbBlobKeys.contains(blobKey))) {
          blobUploadBatch.add(
            _uploadPhotoMediaBlobsIfEligible(
              effectivePhoto,
              blobKey,
              spaceId: spaceId,
              albumId: item.album.albumId,
            ).then((uploadedOk) {
              if (uploadedOk && _canSendPhoto(spaceId, item.album.albumId)) {
                _uploadedThumbBlobKeys.add(blobKey);
              }
            }),
          );
          if (blobUploadBatch.length >= 4) {
            await Future.wait<void>(blobUploadBatch);
            blobUploadBatch.clear();
          }
        }

        syncedCount += 1;
        _emitSyncProgress(
          CoupleSyncProgress(
            syncedCount: syncedCount,
            totalCount: totalCount,
            isSyncing: true,
            statusText: '正在整理 $syncedCount / $totalCount 张',
          ),
        );
      }

      if (blobUploadBatch.isNotEmpty) {
        await Future.wait<void>(blobUploadBatch);
        blobUploadBatch.clear();
      }

      if (!_isCurrentSpace(spaceId)) return;
      if (hasLiveTransport) {
        await _backfillPendingSharedVoiceBlobs(scanAllSharedVoices: true);
      }
      if (!_isCurrentSpace(spaceId)) return;

      _backfilledSpaceIds.add(spaceId);
      coupleSpaceStore.requestPersist();
      if (coupleSpaceStore.activeTransport != null) {
        unawaited(
          coupleSpaceStore.syncNow().catchError((Object _) {
            return const CoupleSyncRunSummary(executed: false);
          }),
        );
      }
      final pendingAtEnd = coupleSpaceStore.pendingOfflineOpCount;
      _emitSyncProgress(
        CoupleSyncProgress(
          syncedCount: totalCount,
          totalCount: totalCount,
          isSyncing: false,
          statusText: pendingAtEnd > 0 ? '已整理 $pendingAtEnd 项待同步' : '相册整理完成',
        ),
      );
    } catch (_) {
      _emitSyncProgress(
        CoupleSyncProgress(
          syncedCount: syncedCount,
          totalCount: totalCount,
          isSyncing: false,
          statusText: syncedCount > 0 ? '已整理 $syncedCount / $totalCount 张' : '',
        ),
      );
    }
  }

  void _emitSyncProgress(CoupleSyncProgress progress) {
    if (_disposed) return;
    _syncProgressNotifier.value = progress;
  }

  Future<String> _resolveAndBackfillPhotoSha256({
    required String albumId,
    required PhotoItem photo,
  }) async {
    if (_disposed) return '';
    final existing = photo.sha256?.trim().toLowerCase() ?? '';
    if (LanAddressGuard.isValidBlobHash(existing)) {
      return existing;
    }
    final cleanPath = photo.assetPath.trim();
    if (cleanPath.isEmpty ||
        cleanPath.startsWith(PhotoImageProviders.syncBlobScheme) ||
        _isVaultPath(cleanPath)) {
      return '';
    }
    try {
      Uint8List? bytes;
      if (cleanPath.startsWith('assets/')) {
        try {
          final data = await rootBundle.load(cleanPath);
          bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
        } catch (_) {
          bytes = null;
        }
      } else {
        final file = File(cleanPath);
        if (await file.exists()) {
          final len = await file.length();
          if (len > 0 && len <= _maxBackfillHashFileBytes) {
            bytes = await file.readAsBytes();
          }
        }
      }
      if (_disposed) return '';
      if (bytes != null && bytes.isNotEmpty) {
        final computed = bytes.length > _isolateHashThresholdBytes
            ? await compute(_computeSha256BytesHexIsolate, bytes)
            : SyncCryptoHelper.sha256BytesHex(bytes);
        if (_disposed) return '';
        if (LanAddressGuard.isValidBlobHash(computed)) {
          libraryStore.backfillPhotoSha256(
            albumId: albumId,
            photoId: photo.id,
            sha256: computed,
          );
          return computed;
        }
      }
    } catch (_) {
      // 无法读取本地文件时保持原状
    }
    return '';
  }

  /// 将磁盘 SHA-256 补算与加密媒体 Blob 上传完全解耦于 `_outboundTaskQueue`：
  /// 既避免真机大文件读盘阻塞删照/点红心等轻量元数据同步，也杜绝 FakeAsync 下挂死 `flushPendingBridgeTasks()`。
  void _scheduleBackgroundSha256BackfillAndUpload({
    required String albumId,
    required PhotoItem photo,
    required SpaceIsolationLayer layer,
    bool allowMediaUpload = true,
  }) {
    if (_disposed || !isSyncActive) return;
    if (!_isSafePhotoForSync(photo)) return;
    final existing = photo.sha256?.trim().toLowerCase() ?? '';
    final cleanPath = photo.assetPath.trim();
    final needsBackfill =
        !LanAddressGuard.isValidBlobHash(existing) &&
        cleanPath.isNotEmpty &&
        !cleanPath.startsWith(PhotoImageProviders.syncBlobScheme) &&
        !_isVaultPath(cleanPath);
    final needsMediaUpload =
        allowMediaUpload &&
        layer == SpaceIsolationLayer.shared &&
        coupleSpaceStore.activeTransport != null &&
        coupleSpaceStore.activeTransport!.kind != SyncTransportKind.cloud;
    if (!needsBackfill && !needsMediaUpload) return;

    final taskKey = '$albumId:${photo.id}';
    if (!_inFlightShaBackfillKeys.add(taskKey)) return;
    unawaited(
      _runBackgroundSha256BackfillAndUpload(
        albumId: albumId,
        photo: photo,
        layer: layer,
        needsBackfill: needsBackfill,
        needsMediaUpload: needsMediaUpload,
      ).whenComplete(() {
        _inFlightShaBackfillKeys.remove(taskKey);
      }),
    );
  }

  Future<void> _runBackgroundSha256BackfillAndUpload({
    required String albumId,
    required PhotoItem photo,
    required SpaceIsolationLayer layer,
    required bool needsBackfill,
    required bool needsMediaUpload,
  }) async {
    final spaceId = coupleSpaceStore.space.spaceId;
    if (_disposed || !isSyncActive) return;
    var resolvedSha = photo.sha256?.trim().toLowerCase() ?? '';
    if (needsBackfill) {
      final computed = await _resolveAndBackfillPhotoSha256(
        albumId: albumId,
        photo: photo,
      );
      if (!_isCurrentSpace(spaceId) || layerForAlbum(albumId) != layer) return;
      if (computed.isNotEmpty) {
        resolvedSha = computed;
      }
    }

    // 确认照片仍存活于目标相册且未被软删入共同回收站，防止并发删图竞态复活。
    final currentAlbum = libraryStore.albumById(albumId);
    PhotoItem? currentPhoto;
    if (currentAlbum != null) {
      for (final p in currentAlbum.photos) {
        if (p.id == photo.id) {
          currentPhoto = p;
          break;
        }
      }
    }
    if (currentPhoto == null) return;
    final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      currentPhoto.id,
    );
    final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
    if (existingRecord != null && existingRecord.isTrashed) return;

    final currentLayer = layerForAlbum(albumId);
    if (currentLayer == SpaceIsolationLayer.personal) return;

    if (needsBackfill &&
        LanAddressGuard.isValidBlobHash(resolvedSha) &&
        (existingRecord == null ||
            existingRecord.sha256.trim().toLowerCase() != resolvedSha)) {
      await coupleSpaceStore.addPhoto(
        photoId: currentPhoto.id,
        albumId: albumId,
        sha256: resolvedSha,
        caption: currentPhoto.caption,
        location: currentPhoto.location,
        dateLabel: currentPhoto.dateLabel,
        weatherTag: currentPhoto.weatherTag,
        takenAtMs: currentPhoto.effectiveTakenAtMs,
        fileSizeBytes: currentPhoto.fileSizeBytes ?? 0,
        layerOverride: currentLayer,
      );
    }

    if (needsMediaUpload &&
        !_disposed &&
        isSyncActive &&
        currentLayer == SpaceIsolationLayer.shared &&
        coupleSpaceStore.activeTransport?.kind != SyncTransportKind.cloud) {
      final blobKey = CoupleSpaceStore.canonicalChunkBlobHash(
        resolvedSha.isNotEmpty ? resolvedSha : currentPhoto.id,
      );
      if (blobKey.isNotEmpty) {
        await _uploadPhotoMediaBlobsIfEligible(
          currentPhoto,
          blobKey,
          spaceId: spaceId,
          albumId: albumId,
        );
      }
    }
  }

  void _onCoupleSpaceChanged() {
    _freezeEndedSpaceAlbums();
    if (_disposed) return;
    final active = coupleSpaceStore.activeTransport;
    if (!identical(active, _attachedTransportRef)) {
      unawaited(_lanBlobSub?.cancel());
      _lanBlobSub = null;
      _attachedTransportRef = active;
      if (active is LanRealtimeTransport) {
        active.onResolveLocalEncryptedBlob = _resolveLocalEncryptedBlobForPeer;
        _lanBlobSub = active.inboundBlobs.listen((packet) {
          unawaited(_persistInboundEncryptedBlob(packet));
        });
      }
    }
    if (coupleSpaceStore.isPaired) {
      final spaceId = coupleSpaceStore.space.spaceId.trim();
      var restoredFromUnbindFreeze = false;
      if (spaceId.isNotEmpty &&
          !spaceId.startsWith('solo_') &&
          _lastPairedSpaceId != spaceId) {
        // R3-P1-APP-02: 仅当存在明确不同的旧 _lastPairedSpaceId（真正切换新空间）
        // 或明确从解绑冻结态重配（_unbindFrozenAlbumIds / _legacyImportedUnbindFrozenCandidate）时才清缓存，
        // 杜绝同空间升级冷启/未完成首轮补推时误清待传语音队列与远端日记去重集。
        final bool switchedFromAnotherSpace =
            _lastPairedSpaceId.isNotEmpty && _lastPairedSpaceId != spaceId;
        final bool restoringFromUnbindFreeze =
            _unbindFrozenAlbumIds.isNotEmpty ||
            _legacyImportedUnbindFrozenCandidate;
        _lastPairedSpaceId = spaceId;
        if (switchedFromAnotherSpace || restoringFromUnbindFreeze) {
          // P1-APP-05: 新空间采用全新主密钥，彻底清空旧空间缩略图/语音上传队列、旧密文缓存与远端日记去重集。
          _clearSpaceScopedVoiceAndDiaryCaches();
          // Retained albums stay personal until the user explicitly shares them.
          _unbindFrozenAlbumIds.clear();
          _legacyImportedUnbindFrozenCandidate = false;
          coupleSpaceStore.requestPersist();
        }
      }
      if (spaceId.isNotEmpty &&
          (restoredFromUnbindFreeze || !_backfilledSpaceIds.contains(spaceId)) &&
          (libraryStore.isLoaded || libraryStore.albums.isNotEmpty)) {
        unawaited(
          triggerInitialBackfillIfNeeded(force: restoredFromUnbindFreeze),
        );
      } else if (_pendingVoiceUploadFileNames.isNotEmpty &&
          active != null &&
          (active is! LanRealtimeTransport ||
              coupleSpaceStore.hasLiveConnectedPeer)) {
        unawaited(_backfillPendingSharedVoiceBlobs());
      }
      if (!libraryStore.isLoaded || libraryStore.isStorageFrozen) {
        return;
      }
      final selfName = coupleSpaceStore.space.me?.displayName.trim() ?? '';
      final partner = coupleSpaceStore.space.partner;
      final partnerDeviceName =
          partner != null && partner.devices.isNotEmpty
              ? partner.devices.first.deviceName.trim()
              : '';
      var partnerName = partner?.displayName.trim() ?? '';
      if (partnerName.isEmpty ||
          (partnerName == '我' && (selfName.isEmpty || selfName == '我'))) {
        const genericDeviceNames = <String>{
          '我的手机',
          '我的平板',
          '我的设备',
          '我的折叠屏',
          '我的桌面端',
          'Ta 的设备',
          '伴侣设备',
        };
        partnerName =
            (partnerDeviceName.isNotEmpty &&
                    partnerDeviceName != selfName &&
                    !genericDeviceNames.contains(partnerDeviceName))
                ? partnerDeviceName
                : 'Ta';
      }
      final sig = '$selfName|$partnerName|$partnerDeviceName';
      if (selfName.isNotEmpty &&
          partnerName.isNotEmpty &&
          sig != _lastSyncedCoupleNamesKey) {
        _lastSyncedCoupleNamesKey = sig;
        _applyingRemoteDepth += 1;
        try {
          libraryStore.syncCoupleProfileFromSpace(
            selfName: selfName,
            partnerName: partnerName,
            partnerDeviceName: partnerDeviceName,
          );
        } finally {
          _applyingRemoteDepth -= 1;
        }
      }
    } else {
      final hadPreviousSpaceState =
          _lastPairedSpaceId.isNotEmpty ||
          _pendingVoiceUploadFileNames.isNotEmpty ||
          _pendingEncryptedVoiceBlobs.isNotEmpty ||
          _voiceCipherShaByFileName.isNotEmpty ||
          _voiceFileNameByBlobHash.isNotEmpty ||
          _appliedRemoteDiaryIds.isNotEmpty;
      _lastSyncedCoupleNamesKey = '';
      _lastPairedSpaceId = '';
      if (hadPreviousSpaceState) {
        _clearSpaceScopedVoiceAndDiaryCaches();
        coupleSpaceStore.requestPersist();
      }
    }
  }

  /// P1-APP-05: 解绑与切换新空间时统一清空跨空间不可复用的语音队列、旧密文缓存与日记应用集。
  void _clearSpaceScopedVoiceAndDiaryCaches() {
    _uploadedThumbBlobKeys.clear();
    _uploadedVoiceBlobKeys.clear();
    _pendingVoiceUploadFileNames.clear();
    _pendingEncryptedVoiceBlobs.clear();
    _voiceCipherShaByFileName.clear();
    _voiceFileNameByBlobHash.clear();
    _appliedRemoteDiaryIds.clear();
  }

  Set<String> _collectProtectedExternalVoiceFileNames() {
    final result = <String>{
      ...coupleSpaceStore.allReferencedExchangeVoiceFileNames,
    };
    final rStore = ritualsStore;
    if (rStore != null) {
      result.addAll(rStore.allCapsuleVoiceFileNames);
    }
    return result;
  }

  String? _extractDeliverableExchangeDiaryVoiceFileName(
    ExchangeDiaryEntry entry,
  ) {
    final raw = entry.voiceBlobHash.trim();
    if (raw.isEmpty) return null;
    if (!VoiceNoteAttachment.isValidFileName(raw) ||
        _isVaultPath(raw) ||
        _isUnsafeText(raw)) {
      return null;
    }
    final layer = coupleSpaceStore.mergeEngine.diaryLayerById(entry.entryId);
    if (layer == SpaceIsolationLayer.personal ||
        layer == SpaceIsolationLayer.surpriseDraft) {
      return null;
    }
    if (!coupleSpaceStore.isPhotoDeliverableToPartner(photoId: entry.photoId)) {
      return null;
    }
    return raw;
  }

  void _handleMissingSyncBlobWithTier(String blobKey, bool preferOriginal) {
    if (_disposed || !coupleSpaceStore.isPaired) return;
    final cleanKey = blobKey.trim().toLowerCase();
    if (cleanKey.isEmpty || _isUnsafeText(cleanKey)) return;
    final tier = preferOriginal ? SyncBlobTier.original : SyncBlobTier.thumbnail;
    final dedupKey = '$cleanKey:${tier.storageValue}';
    if (!_inFlightBlobDownloads.add(dedupKey)) return;
    unawaited(
      ensureSyncedPhotoBlobLocal(blobKey: cleanKey, tier: tier).whenComplete(
        () {
          _inFlightBlobDownloads.remove(dedupKey);
        },
      ),
    );
  }

  Future<void> _persistInboundEncryptedBlob(InboundLanBlobPacket packet) async {
    if (_disposed || !coupleSpaceStore.isPaired) return;
    final cleanHash = packet.blobHash.trim();
    if (cleanHash.isEmpty ||
        packet.encryptedBytes.length < 28 ||
        packet.encryptedBytes.length > _maxInboundBlobBytes) {
      return;
    }
    final bool validHash = packet.tier == SyncBlobTier.voiceNote
        ? (VoiceNoteAttachment.isValidFileName(cleanHash) ||
            LanAddressGuard.isValidBlobHash(cleanHash.toLowerCase()))
        : LanAddressGuard.isValidBlobHash(cleanHash);
    if (!validHash) return;

    final String effectiveDecryptHash = packet.tier == SyncBlobTier.voiceNote &&
            LanAddressGuard.isValidBlobHash(cleanHash.toLowerCase())
        ? cleanHash.toLowerCase()
        : cleanHash;
    var plain = await coupleSpaceStore.decryptMediaBlob(
      blobHash: effectiveDecryptHash,
      encryptedBytes: packet.encryptedBytes,
    );
    String? mappedVoiceFileName;
    if (packet.tier == SyncBlobTier.voiceNote) {
      if (VoiceNoteAttachment.isValidFileName(cleanHash)) {
        mappedVoiceFileName = cleanHash;
      } else {
        mappedVoiceFileName = _voiceFileNameByBlobHash[cleanHash.toLowerCase()];
        if (mappedVoiceFileName != null && (plain == null || plain.isEmpty)) {
          plain = await coupleSpaceStore.decryptMediaBlob(
            blobHash: mappedVoiceFileName,
            encryptedBytes: packet.encryptedBytes,
          );
        }
      }
    }
    if (plain == null || plain.isEmpty) return;

    if (packet.tier == SyncBlobTier.voiceNote) {
      if (mappedVoiceFileName != null &&
          VoiceNoteAttachment.isValidFileName(mappedVoiceFileName)) {
        await VoiceNoteService.instance.writeVoiceFileBytes(
          mappedVoiceFileName,
          plain,
        );
      }
      return;
    }

    final normalizedBlobHash = cleanHash.toLowerCase();
    final contentSha256 = SyncCryptoHelper.sha256BytesHex(plain);
    if (packet.tier == SyncBlobTier.original &&
        contentSha256 != normalizedBlobHash) {
      return;
    }
    try {
      final raw = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>(
        'writeSyncBlob',
        <String, Object?>{
          'spaceId': coupleSpaceStore.space.spaceId,
          'blobHash': normalizedBlobHash,
          'tier': _nativeWireTier(packet.tier),
          'contentSha256': contentSha256,
          'bytes': plain,
        },
      );
      final localPath = (raw?['path'] as String?)?.trim() ?? '';
      if (localPath.isNotEmpty) {
        PhotoImageProviders.registerSyncBlobFile(
          normalizedBlobHash,
          localPath,
          isOriginal: packet.tier == SyncBlobTier.original,
        );
        libraryStore.notifySyncedMediaUpdated();
      }
    } catch (_) {
      // 无插件或写盘异常静默忽略
    }
  }

  /// 校验对端请求的 `blobHash` 是否属于当前活跃公开图库中已处于 `shared` 隔离层的资源，
  /// 严格拦截任何来自 `personal` 私享相册、未揭晓 `surpriseDraft` 盲盒、回收站或暗室的拉取请求。
  PhotoItem? _findSharedPhotoForPeerBlob(String cleanHash) {
    for (final entry in libraryStore.allPhotoEntries()) {
      if (layerForAlbum(entry.album.albumId) != SpaceIsolationLayer.shared) {
        continue;
      }
      final photo = entry.photo;
      if (!_isSafePhotoForSync(photo)) continue;
      final matchSha = (photo.sha256 ?? '').trim().toLowerCase() == cleanHash;
      final matchId = photo.id.trim().toLowerCase() == cleanHash;
      if (matchSha || matchId) {
        return photo;
      }
    }
    return null;
  }

  /// R3-P2-APP-02: 对原始语音文件名做大小写不敏感匹配并返回磁盘真实大小写文件名（对齐 LAN/原生小写规范化）。
  String? _resolveAllowedPeerVoiceFileName(String voiceFileName) {
    final cleanName = voiceFileName.trim();
    if (!VoiceNoteAttachment.isValidFileName(cleanName) ||
        _isVaultPath(cleanName) ||
        _isUnsafeText(cleanName)) {
      return null;
    }
    final cleanLower = cleanName.toLowerCase();
    final store = interactionStore;
    if (store != null) {
      for (final entry in libraryStore.allPhotoEntries()) {
        if (layerForAlbum(entry.album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        final note = store.voiceNoteFor(entry.photo.id);
        if (note != null &&
            (note.voiceFileName == cleanName ||
                note.voiceFileName.toLowerCase() == cleanLower)) {
          return note.voiceFileName;
        }
      }
    }
    final rStore = ritualsStore;
    if (rStore != null) {
      for (final capsule in rStore.timeCapsules) {
        final note = capsule.voiceNote;
        if (note != null &&
            (note.voiceFileName == cleanName ||
                note.voiceFileName.toLowerCase() == cleanLower) &&
            VoiceNoteAttachment.isValidFileName(note.voiceFileName) &&
            !_isVaultPath(note.voiceFileName) &&
            !_isUnsafeText(note.voiceFileName)) {
          return note.voiceFileName;
        }
      }
    }
    // R2-P1-APP-02: 覆盖所有共享层照片的交换日记历史/伴侣语音，支持 LAN 按需拉取非单槽语音。
    for (final diary in coupleSpaceStore.mergeEngine.allDiaryEntries) {
      final voiceName = _extractDeliverableExchangeDiaryVoiceFileName(diary);
      if (voiceName != null &&
          (voiceName == cleanName || voiceName.toLowerCase() == cleanLower)) {
        return voiceName;
      }
    }
    return null;
  }

  bool _isVoiceNoteAllowedForPeer(String voiceFileName) =>
      _resolveAllowedPeerVoiceFileName(voiceFileName) != null;

  String? _findSharedVoiceFileNameForPeer(String rawHash) {
    final trimmed = rawHash.trim();
    if (trimmed.isEmpty) return null;
    if (VoiceNoteAttachment.isValidFileName(trimmed)) {
      return _resolveAllowedPeerVoiceFileName(trimmed);
    }
    final lower = trimmed.toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(lower)) return null;
    final store = interactionStore;
    if (store != null) {
      for (final entry in libraryStore.allPhotoEntries()) {
        if (layerForAlbum(entry.album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        final note = store.voiceNoteFor(entry.photo.id);
        if (note == null ||
            !VoiceNoteAttachment.isValidFileName(note.voiceFileName) ||
            _isVaultPath(note.voiceFileName) ||
            _isUnsafeText(note.voiceFileName)) {
          continue;
        }
        if (voiceRemoteBlobHashForFileName(note.voiceFileName) == lower ||
            _voiceCipherShaByFileName[note.voiceFileName] == lower) {
          return note.voiceFileName;
        }
      }
    }
    final rStore = ritualsStore;
    if (rStore != null) {
      for (final capsule in rStore.timeCapsules) {
        final note = capsule.voiceNote;
        if (note == null ||
            !VoiceNoteAttachment.isValidFileName(note.voiceFileName) ||
            _isVaultPath(note.voiceFileName) ||
            _isUnsafeText(note.voiceFileName)) {
          continue;
        }
        if (voiceRemoteBlobHashForFileName(note.voiceFileName) == lower ||
            _voiceCipherShaByFileName[note.voiceFileName] == lower) {
          return note.voiceFileName;
        }
      }
    }
    // R2-P1-APP-02: 支持按 64-hex 逻辑键或密文 SHA-256 反查任意共享交换日记历史语音。
    for (final diary in coupleSpaceStore.mergeEngine.allDiaryEntries) {
      final voiceName = _extractDeliverableExchangeDiaryVoiceFileName(diary);
      if (voiceName == null) continue;
      final diaryCipherSha = diary.voiceCipherSha256.trim().toLowerCase();
      if (voiceRemoteBlobHashForFileName(voiceName) == lower ||
          _voiceCipherShaByFileName[voiceName] == lower ||
          (diaryCipherSha.isNotEmpty && diaryCipherSha == lower)) {
        return voiceName;
      }
    }
    return null;
  }

  void _cachePendingEncryptedVoice(
    String voiceFileName,
    Uint8List encryptedBytes,
  ) {
    if (_pendingEncryptedVoiceBlobs.length >=
            _maxPendingEncryptedVoiceCacheEntries &&
        !_pendingEncryptedVoiceBlobs.containsKey(voiceFileName)) {
      _pendingEncryptedVoiceBlobs.remove(_pendingEncryptedVoiceBlobs.keys.first);
    }
    _pendingEncryptedVoiceBlobs[voiceFileName] = encryptedBytes;
  }

  Future<void> _uploadOrQueueSharedVoiceBlob({
    required String voiceFileName,
    required String logicalHash,
    required String voiceCipherSha256,
    required Uint8List encryptedVoice,
  }) async {
    final transport = coupleSpaceStore.activeTransport;
    final canUploadNow =
        transport != null &&
        (transport is! LanRealtimeTransport ||
            coupleSpaceStore.hasLiveConnectedPeer);
    if (!canUploadNow) {
      _pendingVoiceUploadFileNames.add(voiceFileName);
      _cachePendingEncryptedVoice(voiceFileName, encryptedVoice);
      coupleSpaceStore.requestPersist();
      return;
    }
    final uploadBlobHash =
        transport.kind == SyncTransportKind.cloud &&
            LanAddressGuard.isValidBlobHash(voiceCipherSha256)
        ? voiceCipherSha256
        : logicalHash;
    final res = await coupleSpaceStore.uploadEncryptedBlob(
      blobHash: uploadBlobHash,
      tier: SyncBlobTier.voiceNote,
      encryptedBytes: encryptedVoice,
    );
    if (res.ok) {
      _pendingVoiceUploadFileNames.remove(voiceFileName);
      _pendingEncryptedVoiceBlobs.remove(voiceFileName);
      _uploadedVoiceBlobKeys.add(voiceFileName);
      coupleSpaceStore.requestPersist();
    } else {
      _pendingVoiceUploadFileNames.add(voiceFileName);
      _cachePendingEncryptedVoice(voiceFileName, encryptedVoice);
      coupleSpaceStore.requestPersist();
    }
  }

  Future<void> _backfillPendingSharedVoiceBlobs({
    bool scanAllSharedVoices = false,
  }) {
    if (_disposed || !isSyncActive) return Future<void>.value();
    final existing = _voiceBackfillInFlight;
    if (existing != null) return existing;
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null ||
        (transport is LanRealtimeTransport &&
            !coupleSpaceStore.hasLiveConnectedPeer)) {
      return Future<void>.value();
    }

    final future = _runPendingSharedVoiceBackfill(
      scanAllSharedVoices: scanAllSharedVoices,
    );
    _voiceBackfillInFlight = future;
    return future.whenComplete(() {
      if (identical(_voiceBackfillInFlight, future)) {
        _voiceBackfillInFlight = null;
      }
    });
  }

  Future<void> _runPendingSharedVoiceBackfill({
    required bool scanAllSharedVoices,
  }) async {
    if (_disposed || !isSyncActive) return;
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final candidates = <String>{..._pendingVoiceUploadFileNames};
    if (scanAllSharedVoices) {
      final store = interactionStore;
      if (store != null) {
        for (final entry in libraryStore.allPhotoEntries()) {
          if (layerForAlbum(entry.album.albumId) !=
              SpaceIsolationLayer.shared) {
            continue;
          }
          final note = store.voiceNoteFor(entry.photo.id);
          if (note != null &&
              VoiceNoteAttachment.isValidFileName(note.voiceFileName) &&
              !_uploadedVoiceBlobKeys.contains(note.voiceFileName)) {
            candidates.add(note.voiceFileName);
          }
        }
      }
      final rStore = ritualsStore;
      if (rStore != null) {
        for (final capsule in rStore.timeCapsules) {
          final note = capsule.voiceNote;
          if (note != null &&
              VoiceNoteAttachment.isValidFileName(note.voiceFileName) &&
              !_isVaultPath(note.voiceFileName) &&
              !_isUnsafeText(note.voiceFileName) &&
              !_uploadedVoiceBlobKeys.contains(note.voiceFileName)) {
            candidates.add(note.voiceFileName);
          }
        }
      }
      for (final diary in coupleSpaceStore.mergeEngine.allDiaryEntries) {
        final voiceName = _extractDeliverableExchangeDiaryVoiceFileName(diary);
        if (voiceName != null && !_uploadedVoiceBlobKeys.contains(voiceName)) {
          candidates.add(voiceName);
        }
      }
    }
    if (candidates.isEmpty) return;

    var persistedDirty = false;
    for (final voiceFileName in candidates) {
      if (!_isCurrentSpace(sourceSpaceId)) break;
      final transport = coupleSpaceStore.activeTransport;
      if (transport == null ||
          (transport is LanRealtimeTransport &&
              !coupleSpaceStore.hasLiveConnectedPeer)) {
        break;
      }
      if (!_isVoiceNoteAllowedForPeer(voiceFileName)) {
        if (_pendingVoiceUploadFileNames.remove(voiceFileName)) {
          persistedDirty = true;
        }
        _pendingEncryptedVoiceBlobs.remove(voiceFileName);
        continue;
      }
      final logicalHash = voiceRemoteBlobHashForFileName(voiceFileName);
      _voiceFileNameByBlobHash[logicalHash] = voiceFileName;

      Uint8List? encryptedVoice = _pendingEncryptedVoiceBlobs[voiceFileName];
      if (encryptedVoice == null || encryptedVoice.length < 28) {
        final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
          voiceFileName,
        );
        if (!_isCurrentSpace(sourceSpaceId) ||
            !identical(transport, coupleSpaceStore.activeTransport) ||
            !_isVoiceNoteAllowedForPeer(voiceFileName)) {
          return;
        }
        if (voiceBytes == null || voiceBytes.isEmpty) {
          continue;
        }
        encryptedVoice = await coupleSpaceStore.encryptMediaBlob(
          blobHash: logicalHash,
          plainBytes: voiceBytes,
        );
      }
      if (!_isCurrentSpace(sourceSpaceId) ||
          !identical(transport, coupleSpaceStore.activeTransport) ||
          !_isVoiceNoteAllowedForPeer(voiceFileName)) {
        return;
      }
      if (encryptedVoice == null || encryptedVoice.length < 28) {
        continue;
      }
      final cipherSha = SyncCryptoHelper.sha256BytesHex(encryptedVoice);
      if (_voiceCipherShaByFileName[voiceFileName] != cipherSha) {
        _voiceCipherShaByFileName[voiceFileName] = cipherSha;
        persistedDirty = true;
      }
      _voiceFileNameByBlobHash[cipherSha] = voiceFileName;

      final uploadBlobHash =
          transport.kind == SyncTransportKind.cloud &&
              LanAddressGuard.isValidBlobHash(cipherSha)
          ? cipherSha
          : logicalHash;
      final res = await coupleSpaceStore.uploadEncryptedBlob(
        blobHash: uploadBlobHash,
        tier: SyncBlobTier.voiceNote,
        encryptedBytes: encryptedVoice,
      );
      if (res.ok) {
        if (_pendingVoiceUploadFileNames.remove(voiceFileName)) {
          persistedDirty = true;
        }
        _pendingEncryptedVoiceBlobs.remove(voiceFileName);
        _uploadedVoiceBlobKeys.add(voiceFileName);
      } else {
        if (_pendingVoiceUploadFileNames.add(voiceFileName)) {
          persistedDirty = true;
        }
        _cachePendingEncryptedVoice(voiceFileName, encryptedVoice);
      }
    }
    if (persistedDirty && !_disposed) {
      coupleSpaceStore.requestPersist();
    }
  }

  Future<Uint8List?> _resolveLocalEncryptedBlobForPeer(
    String blobHash,
    SyncBlobTier tier,
  ) async {
    if (_disposed || !coupleSpaceStore.isPaired) return null;
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final sourceTransport = coupleSpaceStore.activeTransport;
    bool authorized() =>
        _isCurrentSpace(sourceSpaceId) &&
        identical(sourceTransport, coupleSpaceStore.activeTransport);
    final rawHash = blobHash.trim();
    if (rawHash.isEmpty || _isUnsafeText(rawHash)) return null;

    if (tier == SyncBlobTier.voiceNote) {
      final voiceFileName = _findSharedVoiceFileNameForPeer(rawHash);
      if (voiceFileName == null) return null;
      final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
        voiceFileName,
      );
      if (!authorized() || !_isVoiceNoteAllowedForPeer(voiceFileName)) {
        return null;
      }
      if (voiceBytes != null && voiceBytes.isNotEmpty) {
        final effectiveKey = LanAddressGuard.isValidBlobHash(
          rawHash.toLowerCase(),
        )
            ? voiceRemoteBlobHashForFileName(voiceFileName)
            : voiceFileName;
        final encrypted = await coupleSpaceStore.encryptMediaBlob(
          blobHash: effectiveKey,
          plainBytes: voiceBytes,
        );
        if (!authorized() || !_isVoiceNoteAllowedForPeer(voiceFileName)) {
          return null;
        }
        return encrypted;
      }
      return null;
    }

    final cleanHash = rawHash.toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(cleanHash)) return null;

    // 三层隔离铁律：先确认该 Blob 属于当前活跃共管（shared）公开照片，绝不通过直读缓存泄露私享/未揭晓盲盒/暗室图！
    final sharedPhoto = _findSharedPhotoForPeerBlob(cleanHash);
    if (sharedPhoto == null) return null;

    // 1. 先查同步缓存目录
    try {
      final cached = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>(
        'readSyncBlob',
        <String, Object?>{
          'blobHash': cleanHash,
          'tier': _nativeWireTier(tier),
        },
      );
      final rawBytes = cached?['bytes'];
      final plain = rawBytes is Uint8List
          ? rawBytes
          : (rawBytes is List
                ? Uint8List.fromList(rawBytes.cast<int>())
                : null);
      if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
        return null;
      }
      if (plain != null && plain.isNotEmpty) {
        final encrypted = await coupleSpaceStore.encryptMediaBlob(
          blobHash: cleanHash,
          plainBytes: plain,
        );
        if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
          return null;
        }
        return encrypted;
      }
    } catch (_) {}

    // 2. 回查本地公开共管图库对应真实图片文件
    final mediaBytes = await _readLocalMediaBytesForSync(
      sharedPhoto.assetPath,
      tier: tier,
    );
    if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
      return null;
    }
    if (mediaBytes != null && mediaBytes.isNotEmpty) {
      final encrypted = await coupleSpaceStore.encryptMediaBlob(
        blobHash: cleanHash,
        plainBytes: mediaBytes,
      );
      if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
        return null;
      }
      return encrypted;
    }
    return null;
  }

  Future<Uint8List?> _readLocalMediaBytesForSync(
    String assetPath, {
    required SyncBlobTier tier,
  }) async {
    final cleanPath = assetPath.trim();
    if (cleanPath.isEmpty ||
        cleanPath.startsWith(PhotoImageProviders.syncBlobScheme) ||
        _isUnsafeText(cleanPath)) {
      return null;
    }
    if (cleanPath.startsWith('assets/')) {
      try {
        final data = await rootBundle.load(cleanPath);
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        if (bytes.isNotEmpty && bytes.length <= 8 * 1024 * 1024) {
          return bytes;
        }
      } catch (_) {}
      return null;
    }
    try {
      final raw = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>(
        'buildSyncMediaBytes',
        <String, Object?>{
          'path': cleanPath,
          'tier': _nativeWireTier(tier),
          'maxEdge': tier == SyncBlobTier.thumbnail ? 256 : 0,
          'quality': 78,
        },
      );
      if ((raw?['ok'] as bool?) != true) return null;
      final bytesRaw = raw?['bytes'];
      if (bytesRaw is Uint8List && bytesRaw.isNotEmpty) return bytesRaw;
      if (bytesRaw is List && bytesRaw.isNotEmpty) {
        return Uint8List.fromList(bytesRaw.cast<int>());
      }
    } catch (_) {}
    return null;
  }

  /// V11.2 为 Cloud R2 CAS 通道在发送 `photoUpsert` 前预加密缩略图/原图，产出真实密文 SHA-256
  /// 作为 `thumbBlobHash`/`originalBlobHash` 并异步上传，保证与 Cloudflare Worker CAS 验签 100% 一致；
  /// 非 Cloud 通道（LAN/WebDAV/Mock）直接返回空哈希，随后走原有异步逻辑键上传路径。
  Future<({String thumbBlobHash, String originalBlobHash})>
  _prepareCloudBlobsAndScheduleUpload(
    PhotoItem photo,
    String canonicalHashKey, {
    required String spaceId,
    required String albumId,
  }) async {
    if (!_canSendPhoto(spaceId, albumId)) {
      return (thumbBlobHash: '', originalBlobHash: '');
    }
    final transport = coupleSpaceStore.activeTransport;
    bool authorized() =>
        _canSendPhoto(spaceId, albumId) &&
        identical(transport, coupleSpaceStore.activeTransport);
    if (transport == null || transport.kind != SyncTransportKind.cloud) {
      return (thumbBlobHash: '', originalBlobHash: '');
    }
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    if (policy == SyncBandwidthPolicy.metadataOnly) {
      return (thumbBlobHash: '', originalBlobHash: '');
    }
    final blobKey = CoupleSpaceStore.canonicalChunkBlobHash(canonicalHashKey);
    if (blobKey.isEmpty) {
      return (thumbBlobHash: '', originalBlobHash: '');
    }

    var thumbCipherSha = '';
    var origCipherSha = '';

    final thumbPlain = await _readLocalMediaBytesForSync(
      photo.assetPath,
      tier: SyncBlobTier.thumbnail,
    );
    if (!authorized()) return (thumbBlobHash: '', originalBlobHash: '');
    if (thumbPlain != null && thumbPlain.isNotEmpty) {
      final encThumb = await coupleSpaceStore.encryptMediaBlob(
        blobHash: blobKey,
        plainBytes: thumbPlain,
      );
      if (!authorized()) return (thumbBlobHash: '', originalBlobHash: '');
      if (encThumb != null && encThumb.length >= 28) {
        thumbCipherSha = SyncCryptoHelper.sha256BytesHex(encThumb);
        unawaited(
          coupleSpaceStore.uploadEncryptedBlob(
            blobHash: thumbCipherSha,
            tier: SyncBlobTier.thumbnail,
            encryptedBytes: encThumb,
          ),
        );
      }
    }

    if (policy == SyncBandwidthPolicy.wifiFullMirror) {
      final origPlain = await _readLocalMediaBytesForSync(
        photo.assetPath,
        tier: SyncBlobTier.original,
      );
      if (!authorized()) return (thumbBlobHash: '', originalBlobHash: '');
      if (origPlain != null && origPlain.isNotEmpty) {
        final encOrig = await coupleSpaceStore.encryptMediaBlob(
          blobHash: blobKey,
          plainBytes: origPlain,
        );
        if (!authorized()) return (thumbBlobHash: '', originalBlobHash: '');
        if (encOrig != null && encOrig.length >= 28) {
          origCipherSha = SyncCryptoHelper.sha256BytesHex(encOrig);
          unawaited(
            coupleSpaceStore.uploadEncryptedBlob(
              blobHash: origCipherSha,
              tier: SyncBlobTier.original,
              encryptedBytes: encOrig,
            ),
          );
        }
      }
    }

    return (thumbBlobHash: thumbCipherSha, originalBlobHash: origCipherSha);
  }

  /// V11.1 按当前省流策略将本地新导入照片的加密缩略图（及全量模式原图）推向活跃同步通道。
  /// 返回 `true` 仅当缩略图（或无需上传的策略外条件不计入）真实拿到传输层 `ok == true`。
  Future<bool> _uploadPhotoMediaBlobsIfEligible(
    PhotoItem photo,
    String canonicalHashKey, {
    required String spaceId,
    required String albumId,
  }) async {
    if (!_canSendPhoto(spaceId, albumId)) return false;
    final transport = coupleSpaceStore.activeTransport;
    bool authorized() =>
        _canSendPhoto(spaceId, albumId) &&
        identical(transport, coupleSpaceStore.activeTransport);
    if (transport == null) return false;
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    if (policy == SyncBandwidthPolicy.metadataOnly) return false;

    final blobKey = CoupleSpaceStore.canonicalChunkBlobHash(canonicalHashKey);
    if (blobKey.isEmpty) return false;

    final useCipherShaAsRemoteKey = transport.kind == SyncTransportKind.cloud;
    var thumbUploadedOk = false;

    final thumbPlain = await _readLocalMediaBytesForSync(
      photo.assetPath,
      tier: SyncBlobTier.thumbnail,
    );
    if (!authorized()) return false;
    if (thumbPlain != null && thumbPlain.isNotEmpty) {
      final encThumb = await coupleSpaceStore.encryptMediaBlob(
        blobHash: blobKey,
        plainBytes: thumbPlain,
      );
      if (!authorized()) return false;
      if (encThumb != null && encThumb.length >= 28) {
        final uploadHash = useCipherShaAsRemoteKey
            ? SyncCryptoHelper.sha256BytesHex(encThumb)
            : blobKey;
        final res = await coupleSpaceStore.uploadEncryptedBlob(
          blobHash: uploadHash,
          tier: SyncBlobTier.thumbnail,
          encryptedBytes: encThumb,
        );
        thumbUploadedOk = res.ok;
      }
    }

    if (policy == SyncBandwidthPolicy.wifiFullMirror) {
      final origPlain = await _readLocalMediaBytesForSync(
        photo.assetPath,
        tier: SyncBlobTier.original,
      );
      if (!authorized()) return false;
      if (origPlain != null && origPlain.isNotEmpty) {
        final encOrig = await coupleSpaceStore.encryptMediaBlob(
          blobHash: blobKey,
          plainBytes: origPlain,
        );
        if (!authorized()) return false;
        if (encOrig != null && encOrig.length >= 28) {
          final uploadHash = useCipherShaAsRemoteKey
              ? SyncCryptoHelper.sha256BytesHex(encOrig)
              : blobKey;
          await coupleSpaceStore.uploadEncryptedBlob(
            blobHash: uploadHash,
            tier: SyncBlobTier.original,
            encryptedBytes: encOrig,
          );
        }
      }
    }
    return thumbUploadedOk;
  }

  String _resolveRemoteDownloadBlobHash(String cleanKey, SyncBlobTier tier) {
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null || transport.kind != SyncTransportKind.cloud) {
      return cleanKey;
    }
    for (final record in coupleSpaceStore.mergeEngine.photos.values) {
      final matchSha = record.sha256.trim().toLowerCase() == cleanKey;
      final matchId = record.photoId.trim().toLowerCase() == cleanKey;
      if (!matchSha && !matchId) continue;
      final candidate = tier == SyncBlobTier.original
          ? record.originalBlobHash.trim().toLowerCase()
          : record.thumbBlobHash.trim().toLowerCase();
      if (LanAddressGuard.isValidBlobHash(candidate)) {
        return candidate;
      }
    }
    return cleanKey;
  }

  /// V11.1 确保远端同步照片的缩略图/原图 Blob 解密落盘，并注册给 `PhotoImageProviders` 即刻显示。
  Future<String?> ensureSyncedPhotoBlobLocal({
    required String blobKey,
    SyncBlobTier tier = SyncBlobTier.thumbnail,
  }) async {
    final cleanKey = blobKey.trim().toLowerCase();
    if (cleanKey.isEmpty || _isUnsafeText(cleanKey)) return null;

    final already = tier == SyncBlobTier.original
        ? (PhotoImageProviders.hasCachedSyncBlobOriginal(cleanKey)
              ? PhotoImageProviders.cachedSyncBlobPath(
                  cleanKey,
                  preferOriginal: true,
                )
              : null)
        : PhotoImageProviders.cachedSyncBlobPath(
            cleanKey,
            preferOriginal: false,
          );
    if (already != null && already.isNotEmpty) return already;

    // 1. 先检查原生磁盘缓存是否已有
    try {
      final resolved = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>(
        'resolveSyncBlobPath',
        <String, Object?>{
          'blobHash': cleanKey,
          'tier': _nativeWireTier(tier),
        },
      );
      if ((resolved?['exists'] as bool?) == true) {
        final path = (resolved?['path'] as String?)?.trim() ?? '';
        if (path.isNotEmpty) {
          PhotoImageProviders.registerSyncBlobFile(
            cleanKey,
            path,
            isOriginal: tier == SyncBlobTier.original,
          );
          libraryStore.notifySyncedMediaUpdated();
          return path;
        }
      }
    } catch (_) {}

    // 2. 通过活跃同步通道拉取加密 Blob -> 解密 -> 写盘
    if (!coupleSpaceStore.isPaired || coupleSpaceStore.activeTransport == null) {
      return null;
    }
    final remoteBlobHash = _resolveRemoteDownloadBlobHash(cleanKey, tier);
    final res = await coupleSpaceStore.downloadEncryptedBlob(
      blobHash: remoteBlobHash,
      tier: tier,
    );
    if (!res.ok || res.encryptedBytes == null || res.encryptedBytes!.length < 28) {
      return null;
    }
    final plain = await coupleSpaceStore.decryptMediaBlob(
      blobHash: cleanKey,
      encryptedBytes: res.encryptedBytes!,
    );
    if (plain == null || plain.isEmpty) return null;
    final contentSha256 = SyncCryptoHelper.sha256BytesHex(plain);
    if (tier == SyncBlobTier.original && contentSha256 != cleanKey) {
      return null;
    }
    try {
      final written = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>(
        'writeSyncBlob',
        <String, Object?>{
          'spaceId': coupleSpaceStore.space.spaceId,
          'blobHash': cleanKey,
          'tier': _nativeWireTier(tier),
          'contentSha256': contentSha256,
          'bytes': plain,
        },
      );
      final path = (written?['path'] as String?)?.trim() ?? '';
      if (path.isNotEmpty) {
        PhotoImageProviders.registerSyncBlobFile(
          cleanKey,
          path,
          isOriginal: tier == SyncBlobTier.original,
        );
        libraryStore.notifySyncedMediaUpdated();
        return path;
      }
    } catch (_) {}
    return null;
  }

  /// V11.2 确保伴侣同步来的语音留声真实音频文件已通过活跃通道下载、解密并写入 `user_voice/`。
  Future<bool> ensureSyncedVoiceNoteLocal({
    required String voiceFileName,
    String? voiceCipherSha256,
  }) async {
    final cleanName = voiceFileName.trim();
    if (_disposed ||
        !coupleSpaceStore.isPaired ||
        coupleSpaceStore.activeTransport == null ||
        !VoiceNoteAttachment.isValidFileName(cleanName)) {
      return false;
    }
    final cleanCipherSha = voiceCipherSha256?.trim().toLowerCase() ?? '';
    final logicalHash = voiceRemoteBlobHashForFileName(cleanName);
    _voiceFileNameByBlobHash[logicalHash] = cleanName;
    if (LanAddressGuard.isValidBlobHash(cleanCipherSha)) {
      final changed = _voiceCipherShaByFileName[cleanName] != cleanCipherSha;
      _voiceCipherShaByFileName[cleanName] = cleanCipherSha;
      _voiceFileNameByBlobHash[cleanCipherSha] = cleanName;
      if (changed) {
        coupleSpaceStore.requestPersist();
      }
    } else if (!LanAddressGuard.isValidBlobHash(
      _voiceCipherShaByFileName[cleanName] ?? '',
    )) {
      final persistedDiarySha = coupleSpaceStore.mergeEngine
          .findVoiceCipherSha256ByFileName(cleanName);
      if (persistedDiarySha != null &&
          LanAddressGuard.isValidBlobHash(persistedDiarySha)) {
        _voiceCipherShaByFileName[cleanName] = persistedDiarySha;
        _voiceFileNameByBlobHash[persistedDiarySha] = cleanName;
      }
    }
    final dedupKey = 'voice:$cleanName';
    if (!_inFlightBlobDownloads.add(dedupKey)) return false;
    try {
      final transportKind = coupleSpaceStore.activeTransport!.kind;
      final preferredRemoteHash =
          transportKind == SyncTransportKind.cloud &&
              LanAddressGuard.isValidBlobHash(
                _voiceCipherShaByFileName[cleanName] ?? '',
              )
          ? _voiceCipherShaByFileName[cleanName]!
          : logicalHash;
      var res = await coupleSpaceStore.downloadEncryptedBlob(
        blobHash: preferredRemoteHash,
        tier: SyncBlobTier.voiceNote,
      );
      // 向后兼容旧测试或非 64-hex 模拟通道以文件名作为键的回退读取
      if ((!res.ok || res.encryptedBytes == null) &&
          transportKind == SyncTransportKind.none) {
        res = await coupleSpaceStore.downloadEncryptedBlob(
          blobHash: cleanName,
          tier: SyncBlobTier.voiceNote,
        );
      }
      if (!res.ok ||
          res.encryptedBytes == null ||
          res.encryptedBytes!.length < 28) {
        return false;
      }
      var plain = await coupleSpaceStore.decryptMediaBlob(
        blobHash: logicalHash,
        encryptedBytes: res.encryptedBytes!,
      );
      if (plain == null || plain.isEmpty) {
        plain = await coupleSpaceStore.decryptMediaBlob(
          blobHash: cleanName,
          encryptedBytes: res.encryptedBytes!,
        );
      }
      if (plain == null || plain.isEmpty) return false;
      return await VoiceNoteService.instance.writeVoiceFileBytes(
        cleanName,
        plain,
      );
    } finally {
      _inFlightBlobDownloads.remove(dedupKey);
    }
  }

  /// V11.1 从共同回收站真实救回照片：同时同步双人合并引擎并回写本地 `AlbumLibraryStore`。
  Future<bool> restoreSharedTrashedPhoto(
    String photoId, {
    bool protectAsMutualFavorite = false,
  }) async {
    if (_disposed || _isUnsafeText(photoId)) return false;
    await coupleSpaceStore.restoreTrashedPhoto(photoId);
    if (protectAsMutualFavorite) {
      await coupleSpaceStore.toggleDualHeart(photoId: photoId, liked: true);
    }
    _applyingRemoteDepth += 1;
    try {
      libraryStore.applySyncedAlbumMutation(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.restoreTrashedPhoto,
          albumId: '',
          photoId: photoId,
        ),
      );
    } finally {
      _applyingRemoteDepth -= 1;
    }
    return true;
  }

  /// V11.2 从本机彻底清除已移入共同回收站的条目：
  /// 彻底清理本地 `AlbumLibraryStore` 回收站文件，并在本机视角标记隐藏防止重复出现在本机回收站视图，
  /// 同时遵守双人防误删底线（不强行抹除伴侣端独立的 30 天回收站副本）。
  Future<bool> permanentlyDeleteSharedTrashedPhoto(String photoId) async {
    if (_disposed || _isUnsafeText(photoId)) return false;
    final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      photoId,
    );
    final matchingIds = <String>{photoId, canonical};
    final matchingTrashItemIds = libraryStore.trashItems
        .where(
          (item) =>
              item.kind == TrashItemKind.photo &&
              item.photo != null &&
              matchingIds.contains(item.photo!.id),
        )
        .map((item) => item.id)
        .toList(growable: false);
    if (matchingTrashItemIds.isNotEmpty) {
      await libraryStore.purgeTrashItems(matchingTrashItemIds);
    }
    final syncedRecord = coupleSpaceStore.mergeEngine.photos[canonical];
    if (syncedRecord != null && !syncedRecord.isTrashed) {
      await coupleSpaceStore.requestTrashPhoto(
        photoId: canonical,
        confirmedByBoth: true,
      );
    }
    _hiddenForMePhotoIds.add(photoId);
    _hiddenForMePhotoIds.add(canonical);
    coupleSpaceStore.requestPersist();
    await coupleSpaceStore.hidePhotoForMeOnly(photoId: canonical, hidden: true);
    return true;
  }

  /// V11.2 默契挑图「双方淘汰 -> 移入 30 天共同回收站」真实双向回写：
  /// 严格尊重策展人守护锁与挚爱保护锁，绝不对保护锁拒绝的照片强行删除本地图库副本！
  Future<int> trashTriageEliminatedPhotos({
    required String albumId,
    required List<String> photoIds,
  }) async {
    if (_disposed || photoIds.isEmpty) return 0;
    final safeIds = photoIds
        .where((id) => id.trim().isNotEmpty && !_isUnsafeText(id))
        .toList(growable: false);
    if (safeIds.isEmpty) return 0;
    final allowedIds = <String>[];
    _applyingRemoteDepth += 1;
    try {
      for (final pid in safeIds) {
        final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          pid,
        );
        final existsInEngine = coupleSpaceStore.mergeEngine.photos.containsKey(
          canonical,
        );
        final res = await coupleSpaceStore.requestTrashPhoto(
          photoId: pid,
          confirmedByBoth: true,
        );
        final blocked =
            res.outcome == MergeApplyOutcome.blockedByFavoriteProtectionLock ||
            res.outcome == MergeApplyOutcome.blockedByCuratorGuard ||
            res.outcome == MergeApplyOutcome.blockedBySecurityGuard;
        if (!blocked &&
            (res.didMutateState || !coupleSpaceStore.isPaired || !existsInEngine)) {
          allowedIds.add(pid);
        }
      }
      if (allowedIds.isEmpty) return 0;
      if (albumId.isNotEmpty && libraryStore.albumById(albumId) != null) {
        await libraryStore.softDeletePhotos(
          albumId: albumId,
          photoIds: allowedIds,
        );
      } else {
        for (final pid in allowedIds) {
          for (final album in libraryStore.albums) {
            if (album.photos.any((p) => p.id == pid)) {
              await libraryStore.softDeletePhotos(
                albumId: album.albumId,
                photoIds: <String>[pid],
              );
              break;
            }
          }
        }
      }
    } finally {
      _applyingRemoteDepth -= 1;
    }
    return allowedIds.length;
  }

  Future<void> _outboundTaskQueue = Future<void>.value();
  int _applyingRemoteDepth = 0;
  bool _disposed = false;

  bool get _isApplyingRemote => _applyingRemoteDepth > 0;

  int _outboundMutationCount = 0;
  int _inboundReplayCount = 0;
  int _blockedVaultMutationCount = 0;
  int _skippedPrivateMutationCount = 0;
  int _partnerUnbindHandledCount = 0;

  bool get isSyncActive => !_disposed && coupleSpaceStore.isPaired;
  bool get isApplyingRemote => _isApplyingRemote;
  int get outboundMutationCount => _outboundMutationCount;
  int get inboundReplayCount => _inboundReplayCount;
  int get blockedVaultMutationCount => _blockedVaultMutationCount;
  int get skippedPrivateMutationCount => _skippedPrivateMutationCount;
  int get partnerUnbindHandledCount => _partnerUnbindHandledCount;

  /// 当前成员选择「仅在我这里隐藏」的全部照片 ID 集合。
  Set<String> get hiddenForMePhotoIds {
    final merged = <String>{..._hiddenForMePhotoIds};
    final meId = coupleSpaceStore.myMemberId;
    for (final record in coupleSpaceStore.mergeEngine.photos.values) {
      if (record.hiddenByMemberIds.contains(meId)) {
        merged.add(record.photoId);
        merged.addAll(record.aliasPhotoIds);
      }
    }
    return Set<String>.unmodifiable(merged);
  }

  /// 查询指定照片是否在当前成员视角下已被「仅在我这里隐藏」。
  bool isPhotoHiddenForMe(String photoId) {
    final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      photoId,
    );
    if (_hiddenForMePhotoIds.contains(photoId) ||
        _hiddenForMePhotoIds.contains(canonical)) {
      return true;
    }
    final record = coupleSpaceStore.mergeEngine.photos[canonical];
    if (record == null) return false;
    return record.hiddenByMemberIds.contains(coupleSpaceStore.myMemberId);
  }

  /// 返回某本相册在当前成员视角下过滤掉「仅在我这里隐藏」后的可见照片列表。
  List<PhotoItem> visibleAlbumPhotos(String albumId) {
    final album = libraryStore.albumById(albumId);
    if (album == null) return const <PhotoItem>[];
    final hidden = hiddenForMePhotoIds;
    if (hidden.isEmpty) return album.photos;
    return List<PhotoItem>.unmodifiable(
      album.photos.where((p) => !hidden.contains(p.id)),
    );
  }

  /// 查询某本相册当前的空间隔离层。
  SpaceIsolationLayer layerForAlbum(String albumId) {
    final local = _albumLayers[albumId];
    if (local != null) return local;
    final synced = coupleSpaceStore.mergeEngine.albums[albumId]?.layer;
    if (synced != null) return synced;
    return defaultNewAlbumLayer;
  }

  /// 设定某本相册的空间隔离层（共管 / 个人私享 / 惊喜筹备草稿）与协作模式。
  Future<void> setAlbumIsolation({
    required String albumId,
    required SpaceIsolationLayer layer,
    AlbumCollabMode? collabMode,
    String surpriseTeaserTitle = '',
  }) async {
    _assertNotVaultText(albumId, 'albumId');
    _albumLayers[albumId] = layer;
    if (_freezeAlbumsWhenLoaded) _explicitAfterFreeze.add(albumId);
    _unbindFrozenAlbumIds.remove(albumId);
    if (layer == SpaceIsolationLayer.personal) {
      _explicitPersonalAlbumIds.add(albumId);
    } else {
      _explicitPersonalAlbumIds.remove(albumId);
    }
    coupleSpaceStore.requestPersist();
    if (!isSyncActive) return;

    final album = libraryStore.albumById(albumId);
    final effectiveMode =
        collabMode ??
        (layer == SpaceIsolationLayer.surpriseDraft
            ? AlbumCollabMode.surpriseBox
            : AlbumCollabMode.equal);

    await coupleSpaceStore.configureAlbumCollab(
      albumId: albumId,
      title: album?.title ?? '',
      mode: effectiveMode,
      layer: layer,
      surpriseTeaserTitle: surpriseTeaserTitle,
    );
    if (layer == SpaceIsolationLayer.shared) {
      final inFlight = _backfillInFlight;
      if (inFlight != null) await inFlight;
      await triggerInitialBackfillIfNeeded(force: true);
    }
  }

  /// 一键揭晓惊喜盲盒相册并补推该相册全部公开照片的元数据与加密缩略图/原图 Blob：
  /// 筹备期（`surpriseDraft`）严禁外发任何媒体二进制，仅在揭晓瞬间由本方法安全补推。
  Future<bool> revealSurpriseAlbumAndSync(String albumId) async {
    _assertNotVaultText(albumId, 'albumId');
    _albumLayers[albumId] = SpaceIsolationLayer.shared;
    if (_freezeAlbumsWhenLoaded) _explicitAfterFreeze.add(albumId);
    _explicitPersonalAlbumIds.remove(albumId);
    _unbindFrozenAlbumIds.remove(albumId);
    coupleSpaceStore.requestPersist();
    final res = await coupleSpaceStore.revealSurpriseAlbum(albumId);
    if (isSyncActive) {
      final album = libraryStore.albumById(albumId);
      if (album != null) {
        for (final photo in album.photos) {
          if (!_isSafePhotoForSync(photo)) continue;
          final effectiveSha = (photo.sha256 ?? '').trim();
          final canonicalId = coupleSpaceStore.mergeEngine
              .resolveCanonicalPhotoId(photo.id);
          if (!coupleSpaceStore.mergeEngine.photos.containsKey(canonicalId)) {
            await coupleSpaceStore.addPhoto(
              photoId: photo.id,
              albumId: albumId,
              sha256: effectiveSha,
              caption: photo.caption,
              location: photo.location,
              dateLabel: photo.dateLabel,
              weatherTag: photo.weatherTag,
              takenAtMs: photo.effectiveTakenAtMs,
              fileSizeBytes: photo.fileSizeBytes ?? 0,
              layerOverride: SpaceIsolationLayer.shared,
            );
          }
          _scheduleBackgroundSha256BackfillAndUpload(
            albumId: albumId,
            photo: photo,
            layer: SpaceIsolationLayer.shared,
          );
        }
      }
    }
    return res.didMutateState ||
        coupleSpaceStore.mergeEngine.albums[albumId]?.isSurpriseRevealed == true;
  }

  /// 等待全部已排队的本地变更同步编码任务完成（测试与退出前刷盘用）。
  Future<void> flushPendingBridgeTasks() => _outboundTaskQueue;

  // ==================== 业务高阶桥接方法（保护锁 / 双心 / 悄悄话 / 留声 / 百事志 / 胶囊） ====================

  /// 带挚爱保护锁与策展人守护校验的删除入口：
  /// - 命中保护锁时**绝不删除原图**；若 [hideForMeWhenBlocked] 为 true 则自动改走「仅在我这里隐藏」；
  /// - 允许删除时移入本地 30 天回收站并自动同步至双人共同回收站。
  Future<BridgeDeletePhotoResult> requestDeletePhotoWithGuard({
    required String albumId,
    required String photoId,
    bool confirmedByBoth = false,
    bool hideForMeWhenBlocked = false,
    String reason = '',
  }) async {
    final decision = coupleSpaceStore.mergeEngine.evaluateDeleteGuard(
      photoId: photoId,
      actorMemberId: coupleSpaceStore.myMemberId,
      confirmedByBoth: confirmedByBoth,
    );

    if (!decision.isAllowed) {
      var hiddenApplied = false;
      if (hideForMeWhenBlocked && decision.suggestsHideForMeOnly) {
        await hidePhotoForMeOnly(albumId: albumId, photoId: photoId);
        hiddenApplied = true;
      }
      return BridgeDeletePhotoResult(
        deleted: false,
        decision: decision,
        hiddenForMeOnly: hiddenApplied,
        message: hiddenApplied
            ? '已触发挚爱保护锁，已改为「仅在我这里隐藏」，伴侣端不受影响'
            : '触发保护锁：该照片受珍藏或策展人守护，无法直接删除',
      );
    }

    if (confirmedByBoth) {
      _pendingConfirmedTrashIds.add(photoId);
    }
    String? batchId;
    try {
      batchId = await libraryStore.softDeletePhotos(
        albumId: albumId,
        photoIds: <String>[photoId],
      );
      await flushPendingBridgeTasks();
    } finally {
      _pendingConfirmedTrashIds.remove(photoId);
    }
    return BridgeDeletePhotoResult(
      deleted: batchId != null,
      decision: DeleteGuardDecision.allowedSoftTrash,
      trashBatchId: batchId,
      message: '已移入 30 天共同回收站',
    );
  }

  /// 温情出口：「仅在我这里隐藏」照片（对伴侣端相册 100% 无感）。
  Future<void> hidePhotoForMeOnly({
    required String albumId,
    required String photoId,
    bool hidden = true,
  }) async {
    if (_isUnsafeText(albumId) || _isUnsafeText(photoId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      photoId,
    );
    if (hidden) {
      _hiddenForMePhotoIds.add(photoId);
      if (canonical.isNotEmpty) {
        _hiddenForMePhotoIds.add(canonical);
      }
    } else {
      _hiddenForMePhotoIds.remove(photoId);
      if (canonical.isNotEmpty) {
        _hiddenForMePhotoIds.remove(canonical);
      }
    }
    coupleSpaceStore.requestPersist();
    if (!isSyncActive || !_isAlbumDeliverable(albumId)) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.hidePhotoForMeOnly(
        photoId: photoId,
        hidden: hidden,
      );
    });
  }

  /// 收藏双心协同写入（同步本地 `MemoryInteractionStore` 持久化布尔收藏与双人 `CoupleSpaceStore`）。
  Future<void> toggleFavoriteHeart({
    required String albumId,
    required String photoId,
    required bool liked,
  }) async {
    if (_isUnsafeText(albumId) || _isUnsafeText(photoId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    interactionStore?.setFavorite(photoId, liked);
    if (!isSyncActive || !_isAlbumDeliverable(albumId)) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.toggleDualHeart(photoId: photoId, liked: liked);
    });
  }

  int _localWhisperSyncSeq = 0;

  /// 解析本地图库中指定照片的所属相册与隔离层（供 `CoupleSpaceStore` 出站日记/高亮/图钉/同屏 Fail-Closed 校验）。
  ({String albumId, SpaceIsolationLayer layer, bool isDeliverable})?
  _resolveLocalPhotoLayer(String photoId) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty || _isUnsafeText(cleanId)) return null;
    final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      cleanId,
    );
    for (final album in libraryStore.albums) {
      for (final photo in album.photos) {
        if (photo.id == cleanId || photo.id == canonical) {
          if (!_isSafePhotoForSync(photo)) {
            return (
              albumId: album.albumId,
              layer: SpaceIsolationLayer.personal,
              isDeliverable: false,
            );
          }
          final layer = layerForAlbum(album.albumId);
          return (
            albumId: album.albumId,
            layer: layer,
            isDeliverable: _isAlbumDeliverable(album.albumId),
          );
        }
      }
    }
    final synced = coupleSpaceStore.mergeEngine.photos[canonical];
    if (synced != null) {
      final layer = synced.albumId.isNotEmpty
          ? layerForAlbum(synced.albumId)
          : synced.layer;
      final deliverable =
          synced.layer == SpaceIsolationLayer.shared &&
          (synced.albumId.isEmpty || _isAlbumDeliverable(synced.albumId));
      return (
        albumId: synced.albumId,
        layer: layer,
        isDeliverable: deliverable,
      );
    }
    return null;
  }

  /// 供前端页面判断目标照片是否允许向伴侣同步（非私享、非未揭晓惊喜盲盒、非暗室路径）。
  bool canSyncPhotoToPartner({required String photoId, String? albumId}) {
    if (!isSyncActive) return false;
    final cleanPhotoId = photoId.trim();
    if (cleanPhotoId.isEmpty || _isUnsafeText(cleanPhotoId)) return false;
    final cleanAlbumId = albumId?.trim() ?? '';
    if (cleanAlbumId.isNotEmpty) {
      if (_isUnsafeText(cleanAlbumId)) return false;
      if (!_isAlbumDeliverable(cleanAlbumId)) return false;
      final album = libraryStore.albumById(cleanAlbumId);
      if (album != null) {
        for (final p in album.photos) {
          if (p.id == cleanPhotoId && !_isSafePhotoForSync(p)) {
            return false;
          }
        }
      }
      return true;
    }
    final resolved = _resolveLocalPhotoLayer(cleanPhotoId);
    return resolved != null &&
        resolved.isDeliverable &&
        resolved.layer == SpaceIsolationLayer.shared;
  }

  /// 照片背面写悄悄话并同步为双人不可变交换日记（共享 `entryId == noteId` 支撑后续双向高亮精准映射）。
  Future<void> addWhisperAndSync({
    required String albumId,
    required String photoId,
    required String author,
    required String text,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (_isUnsafeText(albumId) ||
        _isUnsafeText(photoId) ||
        _isUnsafeText(trimmed)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final canSync = isSyncActive && _isAlbumDeliverable(albumId);
    final sharedEntryId = canSync
        ? 'dia_${coupleSpaceStore.myDeviceId}_${coupleSpaceStore.currentNowMs()}_${++_localWhisperSyncSeq}'
        : null;
    interactionStore?.addWhisper(
      photoId: photoId,
      author: author,
      text: trimmed,
      noteId: sharedEntryId,
    );
    if (!canSync) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.appendExchangeDiary(
        photoId: photoId,
        entryId: sharedEntryId,
        albumId: albumId,
        text: trimmed,
      );
    });
  }

  /// 照片背面更新悄悄话高亮，并在公开共享层且关联交换日记时同步下发 `diaryHighlightUpdate`。
  Future<void> updateWhisperHighlightsAndSync({
    required String albumId,
    required String photoId,
    required WhisperNote note,
    required List<TextHighlightSpan> highlights,
  }) async {
    if (_isUnsafeText(albumId) || _isUnsafeText(photoId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    interactionStore?.updateWhisperHighlights(
      photoId: photoId,
      note: note,
      highlights: highlights,
    );
    if (!isSyncActive || !_isAlbumDeliverable(albumId)) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    final cleanEntryId = note.noteId.trim();
    if (cleanEntryId.isEmpty ||
        coupleSpaceStore.mergeEngine.diaryEntryById(cleanEntryId) == null) {
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.updateExchangeDiaryHighlights(
        photoId: photoId,
        entryId: cleanEntryId,
        albumId: albumId,
        highlights: highlights,
      );
    });
  }

  /// 照片背面挂载语音留声并同步至双人交换留声流。
  Future<void> attachVoiceNoteAndSync({
    required String albumId,
    required String photoId,
    required VoiceNoteAttachment voiceNote,
  }) async {
    if (!VoiceNoteAttachment.isValidFileName(voiceNote.voiceFileName) ||
        _isUnsafeText(albumId) ||
        _isUnsafeText(photoId) ||
        _isUnsafeText(voiceNote.voiceFileName)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    interactionStore?.setVoiceNote(photoId, voiceNote);
    if (!isSyncActive || !_isAlbumDeliverable(albumId)) {
      if (layerForAlbum(albumId) == SpaceIsolationLayer.personal) {
        _skippedPrivateMutationCount += 1;
      }
      return;
    }
    await _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(albumId)) return;
      final transport = coupleSpaceStore.activeTransport;
      bool authorized() =>
          _canSendPhoto(spaceId, albumId) &&
          identical(transport, coupleSpaceStore.activeTransport);
      _outboundMutationCount += 1;
      String voiceCipherSha256 = '';
      Uint8List? encryptedVoice;
      final logicalHash = voiceRemoteBlobHashForFileName(
        voiceNote.voiceFileName,
      );
      _voiceFileNameByBlobHash[logicalHash] = voiceNote.voiceFileName;
      // R2-NS-08: 对共管层（shared）离线态也执行加密计算 voiceCipherSha256 并持久化映射，
      // 确保离线发出的 diaryAppend 携带完整密文哈希，连线/回补时可精准补传到 Cloud/WebDAV/LAN。
      if (layerForAlbum(albumId) == SpaceIsolationLayer.shared) {
        final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
          voiceNote.voiceFileName,
        );
        if (!authorized()) return;
        if (voiceBytes != null && voiceBytes.isNotEmpty) {
          encryptedVoice = await coupleSpaceStore.encryptMediaBlob(
            blobHash: logicalHash,
            plainBytes: voiceBytes,
          );
          if (!authorized()) return;
          if (encryptedVoice != null && encryptedVoice.length >= 28) {
            voiceCipherSha256 = SyncCryptoHelper.sha256BytesHex(encryptedVoice);
            _voiceCipherShaByFileName[voiceNote.voiceFileName] =
                voiceCipherSha256;
            _voiceFileNameByBlobHash[voiceCipherSha256] =
                voiceNote.voiceFileName;
          }
        }
      }
      if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(albumId)) return;
      await coupleSpaceStore.appendExchangeDiary(
        photoId: photoId,
        albumId: albumId,
        voiceBlobHash: voiceNote.voiceFileName,
        voiceCipherSha256: voiceCipherSha256,
        voiceDurationMs: voiceNote.durationMs,
        waveformBars: voiceNote.waveformBars,
      );
      if (!authorized()) return;
      if (encryptedVoice != null && encryptedVoice.length >= 28) {
        await _uploadOrQueueSharedVoiceBlob(
          voiceFileName: voiceNote.voiceFileName,
          logicalHash: logicalHash,
          voiceCipherSha256: voiceCipherSha256,
          encryptedVoice: encryptedVoice,
        );
      } else if (layerForAlbum(albumId) == SpaceIsolationLayer.shared) {
        _pendingVoiceUploadFileNames.add(voiceNote.voiceFileName);
        coupleSpaceStore.requestPersist();
      }
    });
  }

  /// 100 件恋爱小事打卡并同步双视角感言。
  Future<void> completeBucketWithPerspective({
    required String itemId,
    required String note,
    String moodTag = '',
    String? linkedPhotoId,
    String? albumId,
  }) async {
    if (_isUnsafeText(itemId) ||
        _isUnsafeText(note) ||
        (linkedPhotoId != null && _isUnsafeText(linkedPhotoId))) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    await ritualsStore?.completeBucketItem(
      itemId: itemId,
      photoId: linkedPhotoId,
      albumId: albumId,
      note: note,
    );
    if (!_isCurrentSpace(sourceSpaceId)) return;
    await _enqueueOutbound((spaceId) async {
      _outboundMutationCount += 1;
      await coupleSpaceStore.upsertBucketPerspective(
        bucketItemId: itemId,
        note: note,
        moodTag: moodTag,
        completed: true,
        linkedPhotoId: linkedPhotoId ?? '',
      );
    });
  }

  /// 创建并远程投递未拆封火漆时间胶囊（正文、印章样式、纪念日、附图引用与留声均经空间主密钥端到端加密密封，严禁明文 Base64 传输）。
  Future<void> deliverTimeCapsuleAndSync({
    required String title,
    required String body,
    required DateTime unlockAt,
    String senderLabel = '',
    WaxSealStyle sealStyle = WaxSealStyle.amberHearts,
    String? linkedAnniversaryTitle,
    List<String> attachedPhotoPaths = const <String>[],
    VoiceNoteAttachment? voiceNote,
  }) async {
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final sourceTransport = coupleSpaceStore.activeTransport;
    final cleanAnniv = linkedAnniversaryTitle?.trim() ?? '';
    if (_isUnsafeText(title) ||
        _isUnsafeText(body) ||
        (cleanAnniv.isNotEmpty && _isUnsafeText(cleanAnniv))) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final safePhotos = <String>[];
    for (final raw in attachedPhotoPaths) {
      final p = raw.trim();
      if (p.isEmpty || _isVaultPath(p) || _isUnsafeText(p)) {
        if (p.isNotEmpty) _blockedVaultMutationCount += 1;
        continue;
      }
      if (!safePhotos.contains(p)) safePhotos.add(p);
    }
    VoiceNoteAttachment? safeVoice = voiceNote;
    if (safeVoice != null &&
        (!VoiceNoteAttachment.isValidFileName(safeVoice.voiceFileName) ||
            _isVaultPath(safeVoice.voiceFileName) ||
            _isUnsafeText(safeVoice.voiceFileName))) {
      _blockedVaultMutationCount += 1;
      safeVoice = null;
    }

    final created = await ritualsStore?.createTimeCapsule(
      title: title,
      body: body,
      unlockAt: unlockAt,
      sealStyle: sealStyle,
      senderLabel: senderLabel,
      attachedPhotoPaths: safePhotos,
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      voiceNote: safeVoice,
      libraryStore: libraryStore,
    );
    if (!_isCurrentSpace(sourceSpaceId) ||
        !identical(sourceTransport, coupleSpaceStore.activeTransport)) {
      return;
    }
    final capsuleId =
        created?.id ?? 'cap_${DateTime.now().millisecondsSinceEpoch}';
    await _deliverSealedTimeCapsuleToPartnerInternal(
      capsuleId: capsuleId,
      title: title,
      body: body,
      unlockAt: unlockAt,
      senderLabel: senderLabel,
      sealStyle: sealStyle,
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      safePhotos: safePhotos,
      safeVoice: safeVoice,
    );
  }

  /// R2-P1-APP-03: 将已有本地时光胶囊统一通过 Bridge 加密密封并寄给伴侣：
  /// 严守可移植附图路径过滤（绝不外泄本机绝对路径）、完整透传 `sealStyle`/`linkedAnniversaryTitle`、
  /// 语音统一加密计算 `voiceCipherSha256` 并在离线/未连线时自动入队 `_pendingVoiceUploadFileNames` 供连线补传。
  Future<bool> deliverExistingTimeCapsuleToPartner(
    TimeCapsuleEntry capsule,
  ) async {
    if (!isSyncActive) return false;
    final cleanAnniv = capsule.linkedAnniversaryTitle?.trim() ?? '';
    if (_isUnsafeText(capsule.title) ||
        _isUnsafeText(capsule.body) ||
        (cleanAnniv.isNotEmpty && _isUnsafeText(cleanAnniv))) {
      _blockedVaultMutationCount += 1;
      return false;
    }
    final safePhotos = <String>[];
    for (final raw in capsule.attachedPhotoPaths) {
      final p = raw.trim();
      if (p.isEmpty || _isVaultPath(p) || _isUnsafeText(p)) {
        if (p.isNotEmpty) _blockedVaultMutationCount += 1;
        continue;
      }
      if (!safePhotos.contains(p)) safePhotos.add(p);
    }
    VoiceNoteAttachment? safeVoice = capsule.voiceNote;
    if (safeVoice != null &&
        (!VoiceNoteAttachment.isValidFileName(safeVoice.voiceFileName) ||
            _isVaultPath(safeVoice.voiceFileName) ||
            _isUnsafeText(safeVoice.voiceFileName))) {
      _blockedVaultMutationCount += 1;
      safeVoice = null;
    }
    return _deliverSealedTimeCapsuleToPartnerInternal(
      capsuleId: capsule.id,
      title: capsule.title,
      body: capsule.body,
      unlockAt: DateTime.fromMillisecondsSinceEpoch(capsule.unlockAtMs),
      senderLabel: capsule.senderLabel,
      sealStyle: capsule.sealStyle,
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      safePhotos: safePhotos,
      safeVoice: safeVoice,
    );
  }

  Future<bool> _handleStoreDeliverTimeCapsule({
    required String capsuleId,
    required String title,
    required String body,
    required DateTime unlockAt,
    required String senderLabel,
    required String sealStyleKey,
    String? linkedAnniversaryTitle,
    required List<String> attachedPhotoPaths,
    Map<String, Object?>? voiceNoteJson,
  }) async {
    if (!isSyncActive) return false;
    final cleanAnniv = linkedAnniversaryTitle?.trim() ?? '';
    if (_isUnsafeText(title) ||
        _isUnsafeText(body) ||
        (cleanAnniv.isNotEmpty && _isUnsafeText(cleanAnniv))) {
      _blockedVaultMutationCount += 1;
      return false;
    }
    final safePhotos = <String>[];
    for (final raw in attachedPhotoPaths) {
      final p = raw.trim();
      if (p.isEmpty || _isVaultPath(p) || _isUnsafeText(p)) {
        if (p.isNotEmpty) _blockedVaultMutationCount += 1;
        continue;
      }
      if (!safePhotos.contains(p)) safePhotos.add(p);
    }
    VoiceNoteAttachment? safeVoice = voiceNoteJson == null
        ? null
        : VoiceNoteAttachment.fromJson(voiceNoteJson);
    if (safeVoice != null &&
        (!VoiceNoteAttachment.isValidFileName(safeVoice.voiceFileName) ||
            _isVaultPath(safeVoice.voiceFileName) ||
            _isUnsafeText(safeVoice.voiceFileName))) {
      _blockedVaultMutationCount += 1;
      safeVoice = null;
    }
    return _deliverSealedTimeCapsuleToPartnerInternal(
      capsuleId: capsuleId,
      title: title,
      body: body,
      unlockAt: unlockAt,
      senderLabel: senderLabel,
      sealStyle: WaxSealStyle.fromStorage(sealStyleKey),
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      safePhotos: safePhotos,
      safeVoice: safeVoice,
    );
  }

  Future<bool> _deliverSealedTimeCapsuleToPartnerInternal({
    required String capsuleId,
    required String title,
    required String body,
    required DateTime unlockAt,
    required String senderLabel,
    required WaxSealStyle sealStyle,
    required String? linkedAnniversaryTitle,
    required List<String> safePhotos,
    required VoiceNoteAttachment? safeVoice,
  }) async {
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final sourceTransport = coupleSpaceStore.activeTransport;
    bool authorized() =>
        _isCurrentSpace(sourceSpaceId) &&
        identical(sourceTransport, coupleSpaceStore.activeTransport);
    final cleanAnniv = linkedAnniversaryTitle?.trim() ?? '';
    final photoRefs = _collectSafeCapsulePhotoRefs(safePhotos);
    // 同步胶囊载荷只携带白名单安全逻辑路径（assets/ 或 sync://blob/<64-hex>），
    // 本机文件系统绝对路径不通过 attachedPhotoPaths 外泄，仅由 attachedPhotoRefs 传递公开照片 ID/SHA。
    final remoteSafePhotoPaths = safePhotos
        .where(_isAllowedPortableCapsulePhotoPath)
        .toList(growable: false);

    // R2-NS-08: 时间胶囊附带语音同步加密并计算 voiceCipherSha256 写入胶囊密文载荷，
    // 确保 LAN / WebDAV / Cloud 三端在伴侣启封后均能拉取并播放语音。
    String capsuleVoiceCipherSha256 = '';
    Uint8List? encryptedCapsuleVoice;
    String capsuleVoiceLogicalHash = '';
    if (safeVoice != null) {
      capsuleVoiceLogicalHash = voiceRemoteBlobHashForFileName(
        safeVoice.voiceFileName,
      );
      _voiceFileNameByBlobHash[capsuleVoiceLogicalHash] =
          safeVoice.voiceFileName;
      final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
        safeVoice.voiceFileName,
      );
      if (!authorized()) return false;
      if (voiceBytes != null && voiceBytes.isNotEmpty) {
        encryptedCapsuleVoice = await coupleSpaceStore.encryptMediaBlob(
          blobHash: capsuleVoiceLogicalHash,
          plainBytes: voiceBytes,
        );
        if (!authorized()) return false;
        if (encryptedCapsuleVoice != null &&
            encryptedCapsuleVoice.length >= 28) {
          capsuleVoiceCipherSha256 = SyncCryptoHelper.sha256BytesHex(
            encryptedCapsuleVoice,
          );
          _voiceCipherShaByFileName[safeVoice.voiceFileName] =
              capsuleVoiceCipherSha256;
          _voiceFileNameByBlobHash[capsuleVoiceCipherSha256] =
              safeVoice.voiceFileName;
        }
      }
    }

    final plainBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'title': title,
          'body': body,
          'senderLabel': senderLabel,
          'sealStyle': sealStyle.storageKey,
          if (cleanAnniv.isNotEmpty) 'linkedAnniversaryTitle': cleanAnniv,
          if (remoteSafePhotoPaths.isNotEmpty)
            'attachedPhotoPaths': remoteSafePhotoPaths,
          if (photoRefs.isNotEmpty) 'attachedPhotoRefs': photoRefs,
          if (safeVoice != null) 'voiceNote': safeVoice.toJson(),
          if (capsuleVoiceCipherSha256.isNotEmpty)
            'voiceCipherSha256': capsuleVoiceCipherSha256,
        }),
      ),
    );
    final encrypted = await coupleSpaceStore.encryptMediaBlob(
      blobHash: 'capsule:$capsuleId',
      plainBytes: plainBytes,
    );
    if (!authorized()) return false;
    if (encrypted == null || encrypted.length < 28) {
      // 严禁在端到端加密不可用时回退明文 Base64 外发。
      return false;
    }
    final sealedPayload =
        '$_sealedCapsuleV2Prefix${base64UrlEncode(encrypted)}';
    var queued = false;
    await _enqueueOutbound((spaceId) async {
      if (!authorized() || spaceId != sourceSpaceId) return;
      _outboundMutationCount += 1;
      final result = await coupleSpaceStore.deliverRemoteTimeCapsule(
        capsuleId: capsuleId,
        title: title,
        unlockAtMs: unlockAt.millisecondsSinceEpoch,
        sealedCiphertextB64: sealedPayload,
        sealStyle: sealStyle.storageKey,
        linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      );
      queued = result.didMutateState && _isCurrentSpace(spaceId);
      if (!queued || !authorized()) return;
      if (safeVoice != null) {
        if (encryptedCapsuleVoice != null &&
            encryptedCapsuleVoice.length >= 28) {
          await _uploadOrQueueSharedVoiceBlob(
            voiceFileName: safeVoice.voiceFileName,
            logicalHash: capsuleVoiceLogicalHash,
            voiceCipherSha256: capsuleVoiceCipherSha256,
            encryptedVoice: encryptedCapsuleVoice,
          );
        } else {
          _pendingVoiceUploadFileNames.add(safeVoice.voiceFileName);
          coupleSpaceStore.requestPersist();
        }
      }
    });
    return queued;
  }

  /// 校验可跨设备透传的胶囊附图逻辑路径白名单：仅允许 `assets/` 内置资源或合法 `sync://blob/<64-hex>`。
  static bool _isAllowedPortableCapsulePhotoPath(String rawPath) {
    final p = rawPath.trim();
    if (p.isEmpty || _isVaultPath(p) || _isUnsafeText(p)) return false;
    if (p.contains('\\')) return false;
    if (p.startsWith('assets/')) {
      return !p.contains('..') && p.length <= 256;
    }
    if (p.startsWith(PhotoImageProviders.syncBlobScheme)) {
      final hash = p
          .substring(PhotoImageProviders.syncBlobScheme.length)
          .trim()
          .toLowerCase();
      return LanAddressGuard.isValidBlobHash(hash);
    }
    return false;
  }

  List<Map<String, String>> _collectSafeCapsulePhotoRefs(
    List<String> safePhotoPaths,
  ) {
    if (safePhotoPaths.isEmpty) return const <Map<String, String>>[];
    final refs = <Map<String, String>>[];
    for (final path in safePhotoPaths) {
      PhotoItem? matched;
      for (final album in libraryStore.albums) {
        if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        for (final photo in album.photos) {
          if (photo.assetPath.trim() == path) {
            matched = photo;
            break;
          }
        }
        if (matched != null) break;
      }
      if (matched != null && _isSafePhotoForSync(matched)) {
        final sha = matched.sha256?.trim().toLowerCase() ?? '';
        refs.add(<String, String>{
          'photoId': matched.id,
          if (LanAddressGuard.isValidBlobHash(sha)) 'sha256': sha,
        });
      } else if (path.startsWith(PhotoImageProviders.syncBlobScheme)) {
        final hash = path
            .substring(PhotoImageProviders.syncBlobScheme.length)
            .trim()
            .toLowerCase();
        if (LanAddressGuard.isValidBlobHash(hash)) {
          refs.add(<String, String>{'sha256': hash});
        }
      }
    }
    return refs;
  }

  /// 启封伴侣远程投递的火漆时间胶囊：在破蜡启封瞬间才端到端解密完整载荷（正文/署名/印章/纪念日/附图/留声）
  /// 并写入本地 `RitualsStore`，同时向伴侣单次幂等同步已启封回执。
  Future<TimeCapsuleEntry?> openPartnerTimeCapsuleAndSync(
    String capsuleId, {
    bool early = false,
    DateTime? now,
  }) async {
    final store = ritualsStore;
    if (_disposed || store == null || _isUnsafeText(capsuleId)) return null;
    final target = store.timeCapsuleById(capsuleId);
    if (target == null) return null;
    if (target.isOpened) return target;

    // R2-NS-10: 在解密密文与回写 RitualsStore 之前前置校验到期时间与提前启封权限，
    // 杜绝被拒提前破封的伴侣加密胶囊提前解密并将明文署名/印章/附图/语音落盘泄密。
    final effectiveNow = now ?? DateTime.now();
    if (!target.isDueAt(effectiveNow) && (!early || !target.canEarlyOpen)) {
      return null;
    }

    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final decrypted = await _resolveAndHydratePartnerCapsuleBeforeOpen(target);
    final opened = await store.openTimeCapsule(
      target.id,
      early: early,
      now: effectiveNow,
      libraryStore: libraryStore,
      resolvedBody: decrypted?.body,
    );
    if (opened != null) {
      if (_isCurrentSpace(sourceSpaceId) && opened.voiceNote != null) {
        unawaited(
          ensureSyncedVoiceNoteLocal(
            voiceFileName: opened.voiceNote!.voiceFileName,
            voiceCipherSha256: decrypted?.voiceCipherSha256,
          ),
        );
      }
      if (_isCurrentSpace(sourceSpaceId) &&
          coupleSpaceStore.mergeEngine.capsules[target.id]?.isOpened != true) {
        await _enqueueOutbound((spaceId) async {
          _outboundMutationCount += 1;
          await coupleSpaceStore.openRemoteTimeCapsule(target.id);
        });
      }
    }
    return opened;
  }

  Future<
    ({
      String body,
      String? senderLabel,
      WaxSealStyle? sealStyle,
      String? linkedAnniversaryTitle,
      List<String> attachedPhotoPaths,
      VoiceNoteAttachment? voiceNote,
      String? voiceCipherSha256,
    })?
  >
  _resolveAndHydratePartnerCapsuleBeforeOpen(TimeCapsuleEntry target) async {
    final store = ritualsStore;
    final rawSealed = target.sealedCiphertextB64?.trim() ?? '';
    if (rawSealed.isEmpty) return null;
    final payload = await _decryptSealedCapsulePayload(
      capsuleId: target.id,
      rawSealed: rawSealed,
    );
    if (payload == null) return null;

    if (store != null && !target.isOpened) {
      final mergedSender =
          (payload.senderLabel != null &&
              payload.senderLabel!.trim().isNotEmpty)
          ? payload.senderLabel!.trim()
          : target.senderLabel;
      final mergedSeal = payload.sealStyle ?? target.sealStyle;
      final mergedAnniv =
          (payload.linkedAnniversaryTitle != null &&
              payload.linkedAnniversaryTitle!.trim().isNotEmpty)
          ? payload.linkedAnniversaryTitle!.trim()
          : target.linkedAnniversaryTitle;
      final mergedPhotos = payload.attachedPhotoPaths.isNotEmpty
          ? payload.attachedPhotoPaths
          : target.attachedPhotoPaths;
      final mergedVoice = payload.voiceNote ?? target.voiceNote;
      final needsHydrate =
          mergedSender != target.senderLabel ||
          mergedSeal != target.sealStyle ||
          mergedAnniv != target.linkedAnniversaryTitle ||
          !listEquals(mergedPhotos, target.attachedPhotoPaths) ||
          mergedVoice != target.voiceNote;
      if (needsHydrate) {
        await store.importPartnerCapsule(
          target.copyWith(
            senderLabel: mergedSender,
            sealStyle: mergedSeal,
            linkedAnniversaryTitle: mergedAnniv,
            attachedPhotoPaths: mergedPhotos,
            voiceNote: mergedVoice,
          ),
          libraryStore: libraryStore,
        );
      }
    }
    return payload;
  }

  Future<
    ({
      String body,
      String? senderLabel,
      WaxSealStyle? sealStyle,
      String? linkedAnniversaryTitle,
      List<String> attachedPhotoPaths,
      VoiceNoteAttachment? voiceNote,
      String? voiceCipherSha256,
    })?
  >
  _decryptSealedCapsulePayload({
    required String capsuleId,
    required String rawSealed,
  }) async {
    Map<String, dynamic>? decodedMap;
    try {
      // 安全铁律：伴侣同步时间胶囊严格强制 v2_enc: AEAD 密文格式，严禁对无前缀 Base64 走明文降级解析！
      if (!rawSealed.startsWith(_sealedCapsuleV2Prefix)) {
        return null;
      }
      final b64 = rawSealed.substring(_sealedCapsuleV2Prefix.length);
      final encrypted = Uint8List.fromList(base64Url.decode(b64));
      if (encrypted.length < 28) return null;
      final plain = await coupleSpaceStore.decryptMediaBlob(
        blobHash: 'capsule:$capsuleId',
        encryptedBytes: encrypted,
      );
      if (plain == null || plain.isEmpty) return null;
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is Map) {
        decodedMap = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      return null;
    }
    if (decodedMap == null) return null;

    final body = (decodedMap['body'] as String?) ?? '';
    final rawSender = (decodedMap['senderLabel'] as String?)?.trim();
    final safeSender =
        rawSender != null && rawSender.isNotEmpty && !_isUnsafeText(rawSender)
        ? rawSender
        : null;
    final rawSeal = (decodedMap['sealStyle'] as String?)?.trim();
    final sealStyle = rawSeal != null && rawSeal.isNotEmpty
        ? WaxSealStyle.fromStorage(rawSeal)
        : null;
    final rawAnniv = (decodedMap['linkedAnniversaryTitle'] as String?)?.trim();
    final safeAnniv =
        rawAnniv != null && rawAnniv.isNotEmpty && !_isUnsafeText(rawAnniv)
        ? rawAnniv
        : null;

    // 严格白名单解析远端胶囊附图：仅允许匹配本机公开共享图库已有照片、内置 assets/ 或合法 sync://blob/<64-hex>，
    // 一律丢弃远端任意外部本地文件路径（fallbackPath / 任意绝对路径）。
    final resolvedPhotos = <String>[];
    final rawRefs = decodedMap['attachedPhotoRefs'];
    if (rawRefs is List) {
      for (final item in rawRefs) {
        if (item is! Map) continue;
        final sha = (item['sha256'] as String?)?.trim().toLowerCase() ?? '';
        final photoId = (item['photoId'] as String?)?.trim() ?? '';
        String? localMatch;
        if (sha.isNotEmpty || photoId.isNotEmpty) {
          for (final album in libraryStore.albums) {
            if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
              continue;
            }
            for (final photo in album.photos) {
              if (!_isSafePhotoForSync(photo)) continue;
              final pSha = photo.sha256?.trim().toLowerCase() ?? '';
              if ((sha.isNotEmpty && pSha == sha) ||
                  (photoId.isNotEmpty && photo.id == photoId)) {
                localMatch = photo.assetPath.trim();
                break;
              }
            }
            if (localMatch != null && localMatch.isNotEmpty) break;
          }
        }
        if (localMatch != null &&
            localMatch.isNotEmpty &&
            !_isVaultPath(localMatch)) {
          if (!resolvedPhotos.contains(localMatch)) {
            resolvedPhotos.add(localMatch);
          }
        } else if (LanAddressGuard.isValidBlobHash(sha)) {
          final syncUri = '${PhotoImageProviders.syncBlobScheme}$sha';
          if (!resolvedPhotos.contains(syncUri)) {
            resolvedPhotos.add(syncUri);
          }
        }
      }
    }
    final rawPaths = decodedMap['attachedPhotoPaths'];
    if (rawPaths is List) {
      for (final item in rawPaths) {
        final p = item?.toString().trim() ?? '';
        if (p.isEmpty) continue;
        if (_isAllowedPortableCapsulePhotoPath(p)) {
          final normalized = p.startsWith(PhotoImageProviders.syncBlobScheme)
              ? '${PhotoImageProviders.syncBlobScheme}${p.substring(PhotoImageProviders.syncBlobScheme.length).trim().toLowerCase()}'
              : p;
          if (!resolvedPhotos.contains(normalized)) {
            resolvedPhotos.add(normalized);
          }
        }
      }
    }

    VoiceNoteAttachment? safeVoice;
    String? safeVoiceCipherSha256;
    final parsedVoice = VoiceNoteAttachment.fromJson(decodedMap['voiceNote']);
    if (parsedVoice != null &&
        VoiceNoteAttachment.isValidFileName(parsedVoice.voiceFileName) &&
        !_isVaultPath(parsedVoice.voiceFileName) &&
        !_isUnsafeText(parsedVoice.voiceFileName)) {
      safeVoice = parsedVoice;
      final logicalHash = voiceRemoteBlobHashForFileName(
        parsedVoice.voiceFileName,
      );
      _voiceFileNameByBlobHash[logicalHash] = parsedVoice.voiceFileName;
      final rawVoiceCipherSha =
          (decodedMap['voiceCipherSha256'] as String?)?.trim().toLowerCase() ??
          '';
      if (LanAddressGuard.isValidBlobHash(rawVoiceCipherSha)) {
        safeVoiceCipherSha256 = rawVoiceCipherSha;
        final changed =
            _voiceCipherShaByFileName[parsedVoice.voiceFileName] !=
            rawVoiceCipherSha;
        _voiceCipherShaByFileName[parsedVoice.voiceFileName] =
            rawVoiceCipherSha;
        _voiceFileNameByBlobHash[rawVoiceCipherSha] = parsedVoice.voiceFileName;
        if (changed) {
          coupleSpaceStore.requestPersist();
        }
      }
    }

    return (
      body: body,
      senderLabel: safeSender,
      sealStyle: sealStyle,
      linkedAnniversaryTitle: safeAnniv,
      attachedPhotoPaths: List<String>.unmodifiable(resolvedPhotos),
      voiceNote: safeVoice,
      voiceCipherSha256: safeVoiceCipherSha256,
    );
  }

  // ==================== 本地 AlbumLibraryStore -> CoupleSpaceStore 监听 ====================

  void _onLocalLibraryMutation(LocalLibraryMutationEvent event) {
    // 单人未配对或正在回放远端变更时绝对 0 触发、0 额外开销！
    if (_disposed || _isApplyingRemote || !coupleSpaceStore.isPaired) {
      return;
    }

    switch (event.kind) {
      case LocalLibraryMutationKind.albumCreated:
        _handleLocalAlbumCreated(event);
      case LocalLibraryMutationKind.albumUpdated:
        _handleLocalAlbumUpdated(event);
      case LocalLibraryMutationKind.photosAdded:
        _handleLocalPhotosAdded(event);
      case LocalLibraryMutationKind.photoMetaUpdated:
        _handleLocalPhotoMetaUpdated(event);
      case LocalLibraryMutationKind.photosReordered:
        _handleLocalPhotosReordered(event);
      case LocalLibraryMutationKind.photosSoftDeleted:
      case LocalLibraryMutationKind.photosDeleted:
        _handleLocalPhotosTrashed(event);
      case LocalLibraryMutationKind.trashRestored:
        _handleLocalTrashRestored(event);
      case LocalLibraryMutationKind.anniversaryUpdated:
        _handleLocalAnniversaryUpdated(event);
      case LocalLibraryMutationKind.albumDeleted:
      case LocalLibraryMutationKind.albumSoftDeleted:
        _handleLocalAlbumRemoved(event);
      case LocalLibraryMutationKind.photosMoved:
        _handleLocalPhotosMoved(event);
      case LocalLibraryMutationKind.coupleProfileUpdated:
        _handleLocalCoupleProfileUpdated(event);
    }
  }

  void _handleLocalAlbumRemoved(LocalLibraryMutationEvent event) {
    final albumId = event.albumId.trim();
    if (albumId.isEmpty || _isUnsafeText(albumId)) return;
    final layer = layerForAlbum(albumId);
    _albumLayers.remove(albumId);
    coupleSpaceStore.requestPersist();
    if (layer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final idsToTrash = event.photoIds.isNotEmpty
        ? event.photoIds
        : (event.album?.photos.map((p) => p.id).toList(growable: false) ??
              const <String>[]);
    if (idsToTrash.isEmpty) return;
    _enqueueOutbound((spaceId) async {
      for (final pid in idsToTrash) {
        if (!_isCurrentSpace(spaceId)) return;
        if (_isUnsafeText(pid)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.requestTrashPhoto(
          photoId: pid,
          confirmedByBoth: false,
        );
      }
    });
  }

  void _handleLocalPhotosMoved(LocalLibraryMutationEvent event) {
    final targetAlbumId =
        (event.payload['targetAlbumId'] as String?)?.trim() ??
        event.albumId.trim();
    if (targetAlbumId.isEmpty || _isUnsafeText(targetAlbumId)) return;
    final targetLayer = layerForAlbum(targetAlbumId);
    if (targetLayer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final targetAlbum = libraryStore.albumById(targetAlbumId);
    final movedPhotos = event.photos.isNotEmpty
        ? event.photos
        : (targetAlbum == null
              ? const <PhotoItem>[]
              : targetAlbum.photos
                    .where((p) => event.photoIds.contains(p.id))
                    .toList(growable: false));
    if (movedPhotos.isEmpty) return;
    _enqueueOutbound((spaceId) async {
      for (final photo in movedPhotos) {
        if (!_isSafePhotoForSync(photo)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        final effectiveSha = (photo.sha256 ?? '').trim();
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(targetAlbumId) != targetLayer) {
          return;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.addPhoto(
          photoId: photo.id,
          albumId: targetAlbumId,
          sha256: effectiveSha,
          caption: photo.caption,
          location: photo.location,
          dateLabel: photo.dateLabel,
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: targetLayer,
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(targetAlbumId) != targetLayer) {
          return;
        }
        _scheduleBackgroundSha256BackfillAndUpload(
          albumId: targetAlbumId,
          photo: photo,
          layer: targetLayer,
        );
      }
    });
  }

  void _handleLocalCoupleProfileUpdated(LocalLibraryMutationEvent event) {
    final selfName = (event.payload['selfName'] as String?)?.trim() ?? '';
    if (selfName.isEmpty || _isUnsafeText(selfName)) return;
    coupleSpaceStore.updateMyDisplayName(selfName);
  }

  void _handleLocalAlbumCreated(LocalLibraryMutationEvent event) {
    final album = event.album;
    if (album == null) return;
    if (_isUnsafeText(album.albumId) ||
        _isUnsafeText(album.title) ||
        _isUnsafeText(album.subtitle)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final layer = layerForAlbum(album.albumId);
    if (layer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }

    _enqueueOutbound((spaceId) async {
      if (layerForAlbum(album.albumId) != layer) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.configureAlbumCollab(
        albumId: album.albumId,
        title: album.title,
        mode: layer == SpaceIsolationLayer.surpriseDraft
            ? AlbumCollabMode.surpriseBox
            : AlbumCollabMode.equal,
        layer: layer,
      );
      for (final photo in album.photos) {
        if (!_isCurrentSpace(spaceId) || layerForAlbum(album.albumId) != layer) {
          return;
        }
        if (!_isSafePhotoForSync(photo)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        final effectiveSha = (photo.sha256 ?? '').trim();
        final blobKey = CoupleSpaceStore.canonicalChunkBlobHash(
          effectiveSha.isNotEmpty ? effectiveSha : photo.id,
        );
        final cloudHashes = layer == SpaceIsolationLayer.shared
            ? await _prepareCloudBlobsAndScheduleUpload(
                photo,
                blobKey,
                spaceId: spaceId,
                albumId: album.albumId,
              )
            : (thumbBlobHash: '', originalBlobHash: '');
        if (!_isCurrentSpace(spaceId) || layerForAlbum(album.albumId) != layer) {
          return;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.addPhoto(
          photoId: photo.id,
          albumId: album.albumId,
          sha256: effectiveSha,
          caption: photo.caption,
          location: photo.location,
          dateLabel: photo.dateLabel,
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          thumbBlobHash: cloudHashes.thumbBlobHash,
          originalBlobHash: cloudHashes.originalBlobHash,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: layer,
        );
        if (!_isCurrentSpace(spaceId) || layerForAlbum(album.albumId) != layer) {
          return;
        }
        _scheduleBackgroundSha256BackfillAndUpload(
          albumId: album.albumId,
          photo: photo,
          layer: layer,
          allowMediaUpload:
              coupleSpaceStore.activeTransport?.kind != SyncTransportKind.cloud,
        );
      }
    });
  }

  void _handleLocalAlbumUpdated(LocalLibraryMutationEvent event) {
    final album = event.album;
    if (album == null) return;
    if (_isUnsafeText(album.albumId) || _isUnsafeText(album.title)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final layer = layerForAlbum(album.albumId);
    if (layer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final existingMeta = coupleSpaceStore.mergeEngine.albums[album.albumId];
    _enqueueOutbound((spaceId) async {
      if (layerForAlbum(album.albumId) != layer) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.configureAlbumCollab(
        albumId: album.albumId,
        title: album.title,
        mode: existingMeta?.collabMode ?? AlbumCollabMode.equal,
        layer: layer,
        curatorMemberId: existingMeta?.curatorMemberId.isNotEmpty == true
            ? existingMeta!.curatorMemberId
            : coupleSpaceStore.myMemberId,
      );
    });
  }

  void _handleLocalPhotosAdded(LocalLibraryMutationEvent event) {
    if (_isUnsafeText(event.albumId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final layer = layerForAlbum(event.albumId);
    if (layer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final safePhotos = <PhotoItem>[];
    for (final p in event.photos) {
      if (!_isSafePhotoForSync(p)) {
        _blockedVaultMutationCount += 1;
        continue;
      }
      safePhotos.add(p);
    }
    if (safePhotos.isEmpty) return;

    _enqueueOutbound((spaceId) async {
      for (final photo in safePhotos) {
        final effectiveSha = (photo.sha256 ?? '').trim();
        final blobKey = CoupleSpaceStore.canonicalChunkBlobHash(
          effectiveSha.isNotEmpty ? effectiveSha : photo.id,
        );
        final cloudHashes = layer == SpaceIsolationLayer.shared
            ? await _prepareCloudBlobsAndScheduleUpload(
                photo,
                blobKey,
                spaceId: spaceId,
                albumId: event.albumId,
              )
            : (thumbBlobHash: '', originalBlobHash: '');
        if (!_isCurrentSpace(spaceId) || layerForAlbum(event.albumId) != layer) {
          return;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.addPhoto(
          photoId: photo.id,
          albumId: event.albumId,
          sha256: effectiveSha,
          caption: photo.caption,
          location: photo.location,
          dateLabel: photo.dateLabel,
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          thumbBlobHash: cloudHashes.thumbBlobHash,
          originalBlobHash: cloudHashes.originalBlobHash,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: layer,
        );
        if (!_isCurrentSpace(spaceId) || layerForAlbum(event.albumId) != layer) {
          return;
        }
        _scheduleBackgroundSha256BackfillAndUpload(
          albumId: event.albumId,
          photo: photo,
          layer: layer,
          allowMediaUpload:
              coupleSpaceStore.activeTransport?.kind != SyncTransportKind.cloud,
        );
      }
    });
  }

  void _handleLocalPhotoMetaUpdated(LocalLibraryMutationEvent event) {
    if (_isUnsafeText(event.albumId) || event.photoIds.isEmpty) return;
    if (layerForAlbum(event.albumId) == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final safePhotoIds = <String>[];
    for (final pid in event.photoIds) {
      if (_isUnsafeText(pid)) {
        _blockedVaultMutationCount += 1;
        continue;
      }
      if (pid.trim().isNotEmpty) {
        safePhotoIds.add(pid.trim());
      }
    }
    if (safePhotoIds.isEmpty) return;
    final updates = <String, String>{};
    for (final field in const <String>[
      'caption',
      'location',
      'dateLabel',
      'weatherTag',
    ]) {
      final raw = event.payload[field];
      if (raw is String) {
        if (_isUnsafeText(raw)) {
          _blockedVaultMutationCount += 1;
          return;
        }
        updates[field] = raw;
      }
    }
    if (updates.isEmpty) return;

    _enqueueOutbound((spaceId) async {
      for (final photoId in safePhotoIds) {
        for (final entry in updates.entries) {
          if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(event.albumId)) {
            return;
          }
          _outboundMutationCount += 1;
          await coupleSpaceStore.updatePhotoField(
            photoId: photoId,
            field: entry.key,
            value: entry.value,
          );
        }
      }
    });
  }

  void _handleLocalPhotosReordered(LocalLibraryMutationEvent event) {
    if (_isUnsafeText(event.albumId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    if (layerForAlbum(event.albumId) == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final rawOrdered = event.payload['orderedPhotoIds'];
    final orderedIds = rawOrdered is List
        ? rawOrdered.map((e) => e.toString()).toList(growable: false)
        : const <String>[];
    if (orderedIds.isEmpty) return;

    final movedId = event.payload['movedPhotoId'] as String?;
    final newIndex = event.payload['newIndex'] as int?;

    _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(event.albumId)) return;
      if (movedId != null &&
          newIndex != null &&
          newIndex >= 0 &&
          newIndex < orderedIds.length) {
        String? beforeKey;
        String? afterKey;
        if (newIndex > 0) {
          final prevId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
            orderedIds[newIndex - 1],
          );
          beforeKey = coupleSpaceStore.mergeEngine.photos[prevId]?.orderKey;
        }
        if (newIndex + 1 < orderedIds.length) {
          final nextId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
            orderedIds[newIndex + 1],
          );
          afterKey = coupleSpaceStore.mergeEngine.photos[nextId]?.orderKey;
        }
        // 若边界键已冲突或逆序，回退整本有序分配以确保严格单调。
        if (beforeKey != null &&
            afterKey != null &&
            FractionalIndex.compare(beforeKey, afterKey) >= 0) {
          final freshKeys = FractionalIndex.generateNBetween(
            null,
            null,
            orderedIds.length,
            jitterSeed: coupleSpaceStore.myDeviceId,
          );
          for (var i = 0; i < orderedIds.length; i++) {
            if (!_isCurrentSpace(spaceId) ||
                !_isAlbumDeliverable(event.albumId)) {
              return;
            }
            _outboundMutationCount += 1;
            await coupleSpaceStore.reorderPhoto(
              photoId: orderedIds[i],
              explicitOrderKey: freshKeys[i],
            );
          }
        } else {
          _outboundMutationCount += 1;
          await coupleSpaceStore.reorderPhoto(
            photoId: movedId,
            beforeOrderKey: beforeKey,
            afterOrderKey: afterKey,
          );
        }
      } else {
        final freshKeys = FractionalIndex.generateNBetween(
          null,
          null,
          orderedIds.length,
          jitterSeed: coupleSpaceStore.myDeviceId,
        );
        for (var i = 0; i < orderedIds.length; i++) {
          if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(event.albumId)) {
            return;
          }
          _outboundMutationCount += 1;
          await coupleSpaceStore.reorderPhoto(
            photoId: orderedIds[i],
            explicitOrderKey: freshKeys[i],
          );
        }
      }
    });
  }

  void _handleLocalPhotosTrashed(LocalLibraryMutationEvent event) {
    if (_isUnsafeText(event.albumId) || event.photoIds.isEmpty) return;
    if (layerForAlbum(event.albumId) == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final confirmedSnapshot = Set<String>.of(_pendingConfirmedTrashIds);
    _enqueueOutbound((spaceId) async {
      for (final pid in event.photoIds) {
        if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(event.albumId)) {
          return;
        }
        if (_isUnsafeText(pid)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.requestTrashPhoto(
          photoId: pid,
          confirmedByBoth: confirmedSnapshot.contains(pid),
        );
      }
    });
  }

  void _handleLocalTrashRestored(LocalLibraryMutationEvent event) {
    if (_isUnsafeText(event.albumId) || event.photoIds.isEmpty) return;
    if (layerForAlbum(event.albumId) == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    _enqueueOutbound((spaceId) async {
      for (final pid in event.photoIds) {
        if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(event.albumId)) {
          return;
        }
        if (_isUnsafeText(pid)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.restoreTrashedPhoto(pid);
      }
    });
  }

  void _handleLocalAnniversaryUpdated(LocalLibraryMutationEvent event) {
    final rawList = event.payload['anniversaries'];
    final primaryDate =
        (event.payload['primaryAnniversaryDate'] as String?) ?? '';
    if (rawList is! List) return;
    _enqueueOutbound((spaceId) async {
      final op = SyncOp(
        opId:
            'op_anniv_${coupleSpaceStore.myDeviceId}_${DateTime.now().microsecondsSinceEpoch}',
        spaceId: coupleSpaceStore.space.spaceId,
        authorMemberId: coupleSpaceStore.myMemberId,
        deviceId: coupleSpaceStore.myDeviceId,
        hlc: HlcTimestamp(
          physicalMs: DateTime.now().millisecondsSinceEpoch,
          logicalCounter: _outboundMutationCount + 1,
          deviceId: coupleSpaceStore.myDeviceId,
        ),
        type: SyncOpType.spaceMetaUpdate,
        entityId: coupleSpaceStore.space.spaceId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'anniversaries': rawList,
          'primaryAnniversaryDate': primaryDate,
        },
      );
      if (!SyncSecurityGuard.validateOp(op).isAllowed) {
        _blockedVaultMutationCount += 1;
        return;
      }
      _outboundMutationCount += 1;
      await coupleSpaceStore.submitCustomOp(op);
    });
  }

  // ==================== 远端 CoupleSpaceStore -> 本地三大 Store 确定性回放 ====================

  void _onRemoteOpsApplied(List<SyncOp> remoteOps) {
    if (_disposed || remoteOps.isEmpty) return;
    _applyingRemoteDepth += 1;
    try {
      final albumsNeedingReorder = <String>{};
      for (final op in remoteOps) {
        _replaySingleRemoteOp(op, albumsNeedingReorder);
      }
      for (final albumId in albumsNeedingReorder) {
        final orderedRecords = coupleSpaceStore.visiblePhotosInAlbum(albumId);
        if (orderedRecords.length >= 2) {
          libraryStore.applySyncedAlbumMutation(
            SyncedAlbumMutation(
              kind: SyncedAlbumMutationKind.reorderAlbumByPhotoIds,
              albumId: albumId,
              orderedPhotoIds: orderedRecords
                  .map((r) => r.photoId)
                  .toList(growable: false),
            ),
          );
        }
      }
    } finally {
      _applyingRemoteDepth -= 1;
    }
  }

  void _replaySingleRemoteOp(SyncOp op, Set<String> albumsNeedingReorder) {
    // 二次红线检查：暗室与私享绝不进入本地共管回放。
    if (!SyncSecurityGuard.validateOp(op).isAllowed) {
      _blockedVaultMutationCount += 1;
      return;
    }

    _inboundReplayCount += 1;
    switch (op.type) {
      case SyncOpType.albumMetaUpdate:
      case SyncOpType.albumSurpriseReveal:
        final meta = coupleSpaceStore.mergeEngine.albums[op.entityId];
        if (meta == null) return;
        if (meta.isSealedSurprise &&
            op.authorMemberId != coupleSpaceStore.myMemberId) {
          return;
        }
        _albumLayers[meta.albumId] = meta.layer;
        coupleSpaceStore.requestPersist();
        libraryStore.applySyncedAlbumMutation(
          SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.upsertAlbum,
            albumId: meta.albumId,
            albumTitle: meta.title,
          ),
        );

      case SyncOpType.photoUpsert:
        final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          op.entityId,
        );
        final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
        if (record == null || record.albumId.isEmpty) return;
        final albumMeta = coupleSpaceStore.mergeEngine.albums[record.albumId];
        final syncPhoto = PhotoItem(
          id: record.photoId,
          assetPath:
              'sync://blob/${record.sha256.isNotEmpty ? record.sha256 : record.photoId}',
          timeLabel: '00:00',
          dateLabel: record.dateLabel.isNotEmpty
              ? record.dateLabel
              : AlbumCrudHelper.formatDate(
                  DateTime.fromMillisecondsSinceEpoch(
                    record.takenAtMs > 0 ? record.takenAtMs : record.createdAtMs,
                  ),
                ),
          caption: record.caption,
          aspectHint: 'portrait',
          location: record.location,
          weatherTag: record.weatherTag,
          createdAtMs: record.createdAtMs,
          takenAtMs: record.takenAtMs > 0 ? record.takenAtMs : null,
          sha256: record.sha256.isNotEmpty ? record.sha256 : null,
          fileSizeBytes: record.fileSizeBytes > 0 ? record.fileSizeBytes : null,
        );
        libraryStore.applySyncedAlbumMutation(
          SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.upsertPhoto,
            albumId: record.albumId,
            albumTitle: albumMeta?.title,
            photo: syncPhoto,
          ),
        );
        final blobKey = record.sha256.isNotEmpty
            ? record.sha256
            : record.photoId;
        unawaited(ensureSyncedPhotoBlobLocal(blobKey: blobKey));
        albumsNeedingReorder.add(record.albumId);

      case SyncOpType.photoFieldUpdate:
        final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          op.entityId,
        );
        final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
        if (record == null) return;
        libraryStore.applySyncedAlbumMutation(
          SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.updatePhotoFields,
            albumId: record.albumId,
            photoId: record.photoId,
            photoFields: <String, String>{
              'caption': record.caption,
              'location': record.location,
              'dateLabel': record.dateLabel,
              'weatherTag': record.weatherTag,
            },
          ),
        );

      case SyncOpType.photoReorder:
        final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          op.entityId,
        );
        final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
        if (record != null && record.albumId.isNotEmpty) {
          albumsNeedingReorder.add(record.albumId);
        }

      case SyncOpType.photoSoftTrash:
        final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          op.entityId,
        );
        final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
        if (record != null && record.isTrashed) {
          libraryStore.applySyncedAlbumMutation(
            SyncedAlbumMutation(
              kind: SyncedAlbumMutationKind.softTrashPhoto,
              albumId: record.albumId,
              photoId: record.photoId,
              trashedAtMs: op.hlc.physicalMs,
            ),
          );
        }

      case SyncOpType.photoRestore:
        final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          op.entityId,
        );
        final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
        libraryStore.applySyncedAlbumMutation(
          SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.restoreTrashedPhoto,
            albumId: record?.albumId ?? '',
            photoId: canonicalId,
          ),
        );

      case SyncOpType.photoHideForMe:
        // 温情铁律：伴侣侧「仅在 Ta 那里隐藏」绝不改动当前设备的本地相册！
        if (op.authorMemberId == coupleSpaceStore.myMemberId) {
          final canonicalId = coupleSpaceStore.mergeEngine
              .resolveCanonicalPhotoId(op.entityId);
          final hidden = (op.payload['hidden'] as bool?) ?? true;
          if (hidden) {
            _hiddenForMePhotoIds.add(canonicalId);
          } else {
            _hiddenForMePhotoIds.remove(canonicalId);
          }
          coupleSpaceStore.requestPersist();
        }

      case SyncOpType.dualHeartToggle:
        final canonicalId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          op.entityId,
        );
        // 绝不再用 likedByMemberIds.length 暴力覆盖 extraHearts 光尘计数；
        // 仅同步本人名下多设备（同 memberId）的本地布尔收藏态，伴侣点赞由 dualHeartStateOf 独立体现，尊重本人当前收藏状态。
        if (interactionStore != null) {
          final likedMembers = coupleSpaceStore.mergeEngine.likedMemberIdsFor(
            canonicalId,
          );
          final mineLiked = likedMembers.contains(coupleSpaceStore.myMemberId);
          if (op.authorMemberId == coupleSpaceStore.myMemberId) {
            interactionStore!.setFavorite(canonicalId, mineLiked);
          }
        }

      case SyncOpType.diaryAppend:
        final entryId = op.entityId;
        if (!_appliedRemoteDiaryIds.add(entryId)) return;
        coupleSpaceStore.requestPersist();
        final rawPhotoId = (op.payload['photoId'] as String?) ?? '';
        final canonicalPhotoId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(rawPhotoId);
        final text = (op.payload['text'] as String?)?.trim() ?? '';
        final voiceHash =
            (op.payload['voiceBlobHash'] as String?)?.trim() ?? '';
        final voiceMs = (op.payload['voiceDurationMs'] as num?)?.toInt() ?? 0;
        final partnerName =
            coupleSpaceStore.space.findMember(op.authorMemberId)?.displayName ??
            'Ta';

        final mergedDiaryEntry = coupleSpaceStore.mergeEngine.diaryEntryById(
          entryId,
        );
        if (text.isNotEmpty && interactionStore != null) {
          interactionStore!.addWhisper(
            photoId: canonicalPhotoId,
            author: partnerName,
            text: text,
            noteId: entryId,
            highlights:
                mergedDiaryEntry?.highlights ?? const <TextHighlightSpan>[],
          );
        }
        if (voiceHash.isNotEmpty &&
            voiceMs > 0 &&
            VoiceNoteAttachment.isValidFileName(voiceHash) &&
            interactionStore != null) {
          final rawBars = op.payload['waveformBars'];
          final bars = rawBars is List
              ? rawBars
                    .whereType<num>()
                    .map((n) => n.toDouble())
                    .toList(growable: false)
              : const <double>[];
          interactionStore!.setVoiceNote(
            canonicalPhotoId,
            VoiceNoteAttachment(
              voiceFileName: voiceHash,
              durationMs: voiceMs,
              waveformBars: VoiceNoteAttachment.normalizeWaveform(bars),
              recordedAtMs: op.hlc.physicalMs,
              authorLabel: partnerName,
            ),
          );
          final voiceCipherSha =
              (op.payload['voiceCipherSha256'] as String?)?.trim() ?? '';
          unawaited(
            ensureSyncedVoiceNoteLocal(
              voiceFileName: voiceHash,
              voiceCipherSha256: voiceCipherSha.isNotEmpty
                  ? voiceCipherSha
                  : null,
            ),
          );
        }

      case SyncOpType.diaryHighlightUpdate:
        coupleSpaceStore.requestPersist();
        if (interactionStore == null) return;
        final entryId = op.entityId.trim();
        if (entryId.isEmpty) return;
        final entry = coupleSpaceStore.mergeEngine.diaryEntryById(entryId);
        if (entry == null || entry.text.trim().isEmpty) return;
        final canonicalPhotoId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(entry.photoId);
        if (canonicalPhotoId.isEmpty) return;
        // 优先通过稳定 noteId == entryId 精准镜像回写，老数据按正文+作者兜底回写。
        final updatedById = interactionStore!.updateWhisperHighlightsByNoteId(
          photoId: canonicalPhotoId,
          noteId: entryId,
          highlights: entry.highlights,
        );
        if (!updatedById) {
          final trimmedText = entry.text.trim();
          final authorName =
              coupleSpaceStore.space
                  .findMember(entry.authorMemberId)
                  ?.displayName ??
              '';
          for (final note in interactionStore!.userWhispersFor(
            canonicalPhotoId,
          )) {
            if (note.text.trim() == trimmedText &&
                (authorName.isEmpty || note.author == authorName)) {
              interactionStore!.updateWhisperHighlights(
                photoId: canonicalPhotoId,
                note: note,
                highlights: entry.highlights,
              );
              break;
            }
          }
        }

      case SyncOpType.bucketPerspectiveUpsert:
        if (ritualsStore != null) {
          final itemId = op.entityId;
          final note = (op.payload['note'] as String?) ?? '';
          final linkedPhoto = (op.payload['linkedPhotoId'] as String?) ?? '';
          final existing = ritualsStore!.bucketList.completions[itemId];
          // 保护双视角独立感言：若本机已记录自己的感言，绝不被伴侣感言覆盖，仅保留各自独立视角。
          final effectiveNote =
              (existing != null && existing.note.trim().isNotEmpty)
              ? existing.note
              : note;
          final effectivePhotoId =
              (existing != null && (existing.photoId?.trim().isNotEmpty ?? false))
              ? existing.photoId
              : (linkedPhoto.isEmpty ? null : linkedPhoto);
          unawaited(
            ritualsStore!.completeBucketItem(
              itemId: itemId,
              photoId: effectivePhotoId,
              albumId: existing?.albumId,
              photoPathSnapshot: existing?.photoPathSnapshot,
              note: effectiveNote,
              completedAtMs: existing?.completedAtMs ?? op.hlc.physicalMs,
            ),
          );
        }

      case SyncOpType.capsuleDeliver:
        if (ritualsStore != null) {
          final title = (op.payload['title'] as String?) ?? '来自 Ta 的火漆信';
          final unlockAtMs =
              (op.payload['unlockAtMs'] as num?)?.toInt() ??
              (op.hlc.physicalMs + 86400000);
          final senderLabel =
              coupleSpaceStore.space
                  .findMember(op.authorMemberId)
                  ?.displayName ??
              'Ta';
          final rawSealed =
              (op.payload['sealedCiphertextB64'] as String?)?.trim() ?? '';
          // 安全红线：伴侣远程火漆胶囊仅接受 v2_enc: 端到端加密封装，严禁无前缀明文胶囊。
          final validSealed = rawSealed.startsWith(_sealedCapsuleV2Prefix)
              ? rawSealed
              : '';
          final sealStyle = WaxSealStyle.fromStorage(
            op.payload['sealStyle'] as String?,
          );
          final rawLinkedAnniv =
              (op.payload['linkedAnniversaryTitle'] as String?)?.trim();
          final safeLinkedAnniv =
              rawLinkedAnniv != null &&
                  rawLinkedAnniv.isNotEmpty &&
                  !_isUnsafeText(rawLinkedAnniv)
              ? rawLinkedAnniv
              : null;
          // 安全红线：伴侣远程火漆胶囊在正式破蜡启封前严禁解密明文 `body` 落盘，
          // 仅落密文封装 `sealedCiphertextB64`，待 `openPartnerTimeCapsuleAndSync` 启封瞬间再解密。
          unawaited(
            ritualsStore!.importPartnerCapsule(
              TimeCapsuleEntry(
                id: op.entityId,
                title: title,
                body: '',
                senderLabel: senderLabel,
                sealStyle: sealStyle,
                createdAtMs: op.hlc.physicalMs,
                unlockAtMs: unlockAtMs,
                isFromPartner: true,
                linkedAnniversaryTitle: safeLinkedAnniv,
                sealedCiphertextB64:
                    validSealed.isNotEmpty ? validSealed : null,
              ),
              libraryStore: libraryStore,
            ),
          );
        }

      case SyncOpType.capsuleOpen:
        if (ritualsStore != null) {
          final targetId = op.entityId.trim();
          final existing = ritualsStore!.timeCapsuleById(targetId);
          if (existing != null && !existing.isOpened) {
            final openedAtMs =
                (op.payload['openedAtMs'] as num?)?.toInt() ??
                op.hlc.physicalMs;
            final openedAt = DateTime.fromMillisecondsSinceEpoch(
              openedAtMs > 0 ? openedAtMs : op.hlc.physicalMs,
            );
            final openedEarly =
                existing.unlockAtMs > 0 &&
                openedAt.millisecondsSinceEpoch < existing.unlockAtMs;
            unawaited(() async {
              final decrypted = await _resolveAndHydratePartnerCapsuleBeforeOpen(
                existing,
              );
              if (_disposed || ritualsStore == null) return;
              await ritualsStore!.openTimeCapsule(
                existing.id,
                early: openedEarly,
                now: openedAt,
                libraryStore: libraryStore,
                resolvedBody: decrypted?.body,
              );
            }());
          }
        }

      case SyncOpType.spaceMetaUpdate:
        final rawList = op.payload['anniversaries'];
        if (rawList is List) {
          final items = <AnniversaryItem>[];
          for (final item in rawList) {
            final parsed = AnniversaryItem.tryFromJson(
              item,
              normalizeDate: AlbumCrudHelper.normalizeAnniversaryDate,
            );
            if (parsed != null) {
              items.add(parsed);
            }
          }
          libraryStore.applySyncedAlbumMutation(
            SyncedAlbumMutation(
              kind: SyncedAlbumMutationKind.syncAnniversaries,
              anniversaries: items,
              primaryAnniversaryDate:
                  op.payload['primaryAnniversaryDate'] as String?,
            ),
          );
        }

      default:
        break;
    }
  }

  // ==================== 内部工具与安全检查 ====================

  Future<void> _enqueueOutbound(Future<void> Function(String) task) {
    final spaceId = coupleSpaceStore.space.spaceId;
    final next = _outboundTaskQueue.then((_) async {
      if (!_isCurrentSpace(spaceId)) return;
      await task(spaceId);
    });
    _outboundTaskQueue = next.catchError((Object _) {});
    return next;
  }

  bool _isCurrentSpace(String spaceId) =>
      !_disposed &&
      coupleSpaceStore.isPaired &&
      coupleSpaceStore.space.spaceId == spaceId;

  bool _canSendPhoto(String spaceId, String albumId) =>
      _isCurrentSpace(spaceId) &&
      layerForAlbum(albumId) == SpaceIsolationLayer.shared;

  bool _isAlbumDeliverable(String albumId) =>
      layerForAlbum(albumId) != SpaceIsolationLayer.personal;

  bool _isSafePhotoForSync(PhotoItem photo) {
    if (_isUnsafeText(photo.id)) return false;
    if (_isUnsafeText(photo.caption)) return false;
    if (_isUnsafeText(photo.location)) return false;
    // 对本地文件路径专门校验暗室与路径穿越（正常公开应用私有路径不以绝对路径外发，但含 vault/.wyvm/.. 必拦）。
    if (_isVaultPath(photo.assetPath)) return false;
    final motion = photo.motionVideoPath;
    if (motion != null && motion.isNotEmpty && _isVaultPath(motion)) {
      return false;
    }
    return true;
  }

  static bool _isUnsafeText(String value) =>
      !SyncSecurityGuard.validateTextValue(value, fieldPath: 'bridge').isAllowed;

  static void _assertNotVaultText(String value, String fieldPath) {
    SyncSecurityGuard.assertSafeText(value, fieldPath: fieldPath);
  }

  static bool _isVaultPath(String rawPath) {
    if (rawPath.isEmpty) return false;
    if (rawPath.contains('\u0000')) return true;
    var decoded = rawPath.replaceAll(r'\/', '/');
    for (var i = 0; i < 3; i++) {
      if (!decoded.contains('%')) break;
      String next;
      try {
        next = Uri.decodeComponent(decoded);
      } catch (_) {
        next = decoded.replaceAllMapped(RegExp(r'%([0-9a-fA-F]{2})'), (m) {
          final byte = int.tryParse(m.group(1)!, radix: 16);
          return byte == null ? m.group(0)! : String.fromCharCode(byte);
        });
      }
      if (next == decoded) break;
      decoded = next;
    }
    if (decoded.contains(r'\u')) {
      decoded = decoded.replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})'), (m) {
        final code = int.tryParse(m.group(1)!, radix: 16);
        return code == null ? m.group(0)! : String.fromCharCode(code);
      });
    }
    final lower = decoded.replaceAll('\\', '/').toLowerCase();
    return lower.contains('vault') ||
        lower.contains('.wyvm') ||
        lower.contains('.wyv') ||
        lower.contains('.withyou') ||
        lower.contains('vault_staging') ||
        lower.contains('restore_tx') ||
        lower.contains('decoy') ||
        lower.contains('../') ||
        lower.contains('/..') ||
        lower == '..';
  }

  void _onPhotosTransferredToVault(List<String> photoIds) {
    if (_disposed || photoIds.isEmpty) return;
    final cleanIds = photoIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty && !_isUnsafeText(id))
        .toList(growable: false);
    if (cleanIds.isEmpty) return;
    for (final pid in cleanIds) {
      final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
        pid,
      );
      _hiddenForMePhotoIds.add(pid);
      _hiddenForMePhotoIds.add(canonical);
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
      final curLayer = _albumLayers[album.albumId] ??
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
    unawaited(_lanBlobSub?.cancel());
    _lanBlobSub = null;
    if (_attachedTransportRef is LanRealtimeTransport) {
      (_attachedTransportRef as LanRealtimeTransport)
          .onResolveLocalEncryptedBlob = null;
    }
    _attachedTransportRef = null;
    if (PhotoImageProviders.onMissingSyncBlobRequestedWithTier ==
        _handleMissingSyncBlobWithTier) {
      PhotoImageProviders.onMissingSyncBlobRequestedWithTier = null;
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
    _syncProgressNotifier.dispose();
  }
}
