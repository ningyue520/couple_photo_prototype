import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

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
    this.pendingCoupleStateLoad,
  }) {
    libraryStore.addLocalMutationListener(_onLocalLibraryMutation);
    libraryStore.addPhotosTransferredToVaultListener(
      _onPhotosTransferredToVault,
    );
    libraryStore.addListener(_onLibraryStoreChanged);
    coupleSpaceStore.addRemoteOpsAppliedListener(_onRemoteOpsApplied);
    coupleSpaceStore.addPartnerUnboundListener(_onPartnerUnbound);
    coupleSpaceStore.addListener(_onCoupleSpaceChanged);
    coupleSpaceStore.onRequestBackfill = _handleStoreRequestedBackfill;
    coupleSpaceStore.onIsVoiceUploadPending = isVoiceUploadPending;
    coupleSpaceStore.onPersistRemoteProjections = _persistRemoteProjections;
    coupleSpaceStore.onRevealSurpriseAlbum = revealSurpriseAlbumAndSync;
    coupleSpaceStore.onAttachVoiceNoteAndSync = _handleStoreAttachVoiceNote;
    coupleSpaceStore.onEnsureSyncedVoiceNoteLocal = ensureSyncedVoiceNoteLocal;
    coupleSpaceStore.onDeliverTimeCapsuleViaBridge =
        _handleStoreDeliverTimeCapsule;
    coupleSpaceStore.onRemoteFilteredCheckpointMerged =
        _onRemoteFilteredCheckpointMerged;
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
  final Future<void>? Function()? pendingCoupleStateLoad;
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
  final _inFlightPhotoBlobDownloads = <String, Future<void>>{};
  final Set<String> _inFlightShaBackfillKeys = <String>{};
  final Set<String> _pendingConfirmedTrashIds = <String>{};
  final Set<String> _backfilledSpaceIds = <String>{};
  final Map<String, _PhotoTierUploadState> _photoMediaUploads =
      <String, _PhotoTierUploadState>{};
  final LinkedHashMap<String, Uint8List> _pendingEncryptedPhotoBlobs =
      LinkedHashMap<String, Uint8List>();
  int _pendingEncryptedPhotoBlobsTotalBytes = 0;
  final Set<String> _autoHealRequestedHashes = <String>{};
  final Set<String> _pendingVoiceUploadFileNames = <String>{};
  final Set<String> _uploadedVoiceBlobKeys = <String>{};
  final Map<String, Uint8List> _pendingEncryptedVoiceBlobs =
      <String, Uint8List>{};
  final Map<String, String> _voiceCipherShaByFileName = <String, String>{};
  final Map<String, String> _voiceFileNameByBlobHash = <String, String>{};
  final ValueNotifier<CoupleSyncProgress> _syncProgressNotifier =
      ValueNotifier<CoupleSyncProgress>(const CoupleSyncProgress());
  Future<void>? _backfillInFlight;
  Future<void>? _photoMediaRetryInFlight;
  final Map<
    String,
    Future<
      ({
        bool uploaded,
        bool newlyUploaded,
        bool skippedByPolicy,
        bool abortedByVisibility,
        bool abortedByTransportChange,
        String confirmedHash,
        String failedPublishedHash,
      })
    >
  >
  _inFlightPhotoTierUploads =
      <
        String,
        Future<
          ({
            bool uploaded,
            bool newlyUploaded,
            bool skippedByPolicy,
            bool abortedByVisibility,
            bool abortedByTransportChange,
            String confirmedHash,
            String failedPublishedHash,
          })
        >
      >{};
  Timer? _mediaRetryTimer;
  int _mediaRetryAttempts = 0;
  static const int _maxMediaRetryAttempts = 5;
  bool _photoMediaRetryQueued = false;
  bool _photoMediaRetryQueuedScanMissing = false;
  String _lastAutoPhotoMediaRetryTriggerKey = '';
  Future<void>? _voiceBackfillInFlight;
  StreamSubscription<InboundLanBlobPacket>? _lanBlobSub;
  CoupleSyncTransport? _attachedTransportRef;
  String _lastSyncedCoupleNamesKey = '';

  static const String _sealedCapsuleV2Prefix = 'v2_enc:';
  static const int _maxInboundBlobBytes = 64 * 1024 * 1024;
  static const int _maxBackfillHashFileBytes = 48 * 1024 * 1024;
  static const int _isolateHashThresholdBytes = 256 * 1024;
  static const int _maxPendingEncryptedVoiceCacheEntries = 32;
  static const int _maxPendingEncryptedPhotoBlobEntries = 24;
  static const int _maxPendingEncryptedPhotoBlobBytes = 16 * 1024 * 1024;

  /// 将合法语音留声文件名确定性映射为符合三传输层 64-hex 规范的逻辑 Blob 哈希。
  static String voiceRemoteBlobHashForFileName(String voiceFileName) =>
      SyncCryptoHelper.sha256Hex(
        'withyou:v11.2:voice_blob:${voiceFileName.trim()}',
      );

  /// 双人同步实时进度通知器（供配对页、同步中心与状态胶囊直接订阅）。
  ValueListenable<CoupleSyncProgress> get syncProgressListenable =>
      _syncProgressNotifier;

  bool isVoiceUploadPending(String voiceFileName) =>
      _pendingVoiceUploadFileNames.contains(voiceFileName.trim());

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
      'photoTimeLabelBackfillVersion': 1,
      if (_backfilledSpaceIds.isNotEmpty)
        'backfilledSpaceIds': _backfilledSpaceIds.toList(growable: false),
      if (_lastPairedSpaceId.isNotEmpty)
        'lastPairedSpaceId': _lastPairedSpaceId,
      if (_voiceCipherShaByFileName.isNotEmpty)
        'voiceCipherShaByFileName': Map<String, String>.from(
          _voiceCipherShaByFileName,
        ),
      if (_pendingVoiceUploadFileNames.isNotEmpty)
        'pendingVoiceUploadFileNames': _pendingVoiceUploadFileNames.toList(
          growable: false,
        ),
      if (_photoMediaUploads.isNotEmpty)
        'photoMediaUploads': <String, dynamic>{
          for (final entry in _photoMediaUploads.entries)
            entry.key: entry.value.toJson(),
        },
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
    _backfilledSpaceIds.clear();
    if (rawBackfilled is List && data['photoTimeLabelBackfillVersion'] == 1) {
      _backfilledSpaceIds.addAll(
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
    _photoMediaUploads.clear();
    _clearAllPendingEncryptedPhotoBlobs();
    _autoHealRequestedHashes.clear();
    final rawPhotoMediaUploads = data['photoMediaUploads'];
    if (rawPhotoMediaUploads is Map) {
      for (final entry in rawPhotoMediaUploads.entries) {
        final parsed = _PhotoTierUploadState.tryFromJson(entry.value);
        if (parsed == null) continue;
        if (_isUnsafeText(parsed.spaceId) ||
            _isUnsafeText(parsed.photoId) ||
            _isUnsafeText(parsed.albumId) ||
            _isUnsafeText(parsed.confirmedHash) ||
            _isUnsafeText(parsed.pendingCipherHash) ||
            _isUnsafeText(parsed.failedPublishedHash)) {
          continue;
        }
        final normalizedKey = _photoMediaUploadKey(
          parsed.spaceId,
          parsed.photoId,
          parsed.tier,
        );
        _photoMediaUploads[normalizedKey] = parsed;
      }
    }
    final rawLastPairedSpaceId =
        (data['lastPairedSpaceId'] as String?)?.trim() ?? '';
    if (rawLastPairedSpaceId.isNotEmpty &&
        !_isUnsafeText(rawLastPairedSpaceId)) {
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
    _inFlightPhotoBlobDownloads.clear();
    _inFlightShaBackfillKeys.clear();
    _pendingConfirmedTrashIds.clear();
    _backfilledSpaceIds.clear();
    _photoMediaUploads.clear();
    _clearAllPendingEncryptedPhotoBlobs();
    _autoHealRequestedHashes.clear();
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

  Future<bool> _persistRemoteProjections() async {
    if (!coupleSpaceStore.enableDiskPersistence) return true;
    if (_disposed ||
        libraryStore.isStorageFrozen ||
        (interactionStore?.isStorageFrozen ?? false) ||
        (ritualsStore?.isStorageFrozen ?? false)) {
      return false;
    }
    try {
      await libraryStore.flushChanges();
      await interactionStore?.flush();
      await ritualsStore?.flushChanges();
      return !_disposed &&
          !libraryStore.isStorageFrozen &&
          !libraryStore.hasUnpersistedChanges &&
          !(interactionStore?.isStorageFrozen ?? false) &&
          !(interactionStore?.hasUnpersistedChanges ?? false) &&
          !(ritualsStore?.isStorageFrozen ?? false) &&
          !(ritualsStore?.hasUnpersistedChanges ?? false);
    } catch (_) {
      return false;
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

    final hasPendingMediaUpload =
        _isTransportReadyForMediaUpload(coupleSpaceStore.activeTransport) &&
        _hasUnpushedPublicMedia();
    if (!force &&
        _backfilledSpaceIds.contains(spaceId) &&
        !hasPendingMediaUpload) {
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

  /// P1-5: 统一媒体逻辑追踪键（与回填及传输层 64-hex 逻辑键完全一致）。
  static String _thumbBlobTrackingKey(String rawSha, String photoId) {
    final cleanSha = rawSha.trim().toLowerCase();
    if (LanAddressGuard.isValidBlobHash(cleanSha)) {
      return cleanSha;
    }
    return CoupleSpaceStore.canonicalChunkBlobHash(photoId);
  }

  static String _photoMediaUploadKey(
    String spaceId,
    String canonicalPhotoId,
    SyncBlobTier tier,
  ) => '$spaceId|$canonicalPhotoId|${tier.nativeWireTier}';

  String _canonicalPhotoIdForMedia(String photoId) {
    final clean = photoId.trim();
    if (clean.isEmpty) return '';
    final resolved = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      clean,
    );
    return resolved.isNotEmpty ? resolved : clean;
  }

  bool _isTransportReadyForMediaUpload(CoupleSyncTransport? transport) {
    if (transport == null) return false;
    if (transport is LanRealtimeTransport) {
      return coupleSpaceStore.hasLiveConnectedPeer;
    }
    return transport.connectionState.isReadyForTransfer;
  }

  List<SyncBlobTier> _eligiblePhotoMediaTiersForPolicy(
    SyncBandwidthPolicy policy,
  ) {
    switch (policy) {
      case SyncBandwidthPolicy.metadataOnly:
        return const <SyncBlobTier>[];
      case SyncBandwidthPolicy.fastSaver:
        return const <SyncBlobTier>[SyncBlobTier.thumbnail];
      case SyncBandwidthPolicy.wifiFullMirror:
        return const <SyncBlobTier>[
          SyncBlobTier.thumbnail,
          SyncBlobTier.original,
        ];
    }
  }

  _PhotoTierUploadState? _lookupPhotoTierState({
    required String spaceId,
    required String photoId,
    required SyncBlobTier tier,
  }) {
    final canonicalId = _canonicalPhotoIdForMedia(photoId);
    if (canonicalId.isNotEmpty) {
      final hit =
          _photoMediaUploads[_photoMediaUploadKey(spaceId, canonicalId, tier)];
      if (hit != null) return hit;
    }
    final clean = photoId.trim();
    if (clean.isNotEmpty && clean != canonicalId) {
      return _photoMediaUploads[_photoMediaUploadKey(spaceId, clean, tier)];
    }
    return null;
  }

  bool _isTierConfirmedUploaded({
    required String spaceId,
    required String photoId,
    required SyncBlobTier tier,
    required String transportKind,
    required String expectedLogicalKey,
  }) {
    final state = _lookupPhotoTierState(
      spaceId: spaceId,
      photoId: photoId,
      tier: tier,
    );
    if (state == null || !state.isUploaded) return false;
    if (state.transportKind != transportKind) return false;
    final repositoryId = coupleSpaceStore.activeSyncRepositoryId;
    if (repositoryId == null || state.repositoryId != repositoryId) {
      return false;
    }
    if (state.failedPublishedHash.isNotEmpty) return false;
    if (state.confirmedHash.isEmpty) return false;

    final canonicalId = _canonicalPhotoIdForMedia(photoId);
    if (transportKind == SyncTransportKind.cloud.storageValue) {
      if (!LanAddressGuard.isValidBlobHash(state.confirmedHash)) return false;
      final invalidated = tier == SyncBlobTier.original
          ? coupleSpaceStore.mergeEngine.invalidatedOriginalBlobHashesFor(
              canonicalId,
            )
          : coupleSpaceStore.mergeEngine.invalidatedThumbBlobHashesFor(
              canonicalId,
            );
      if (invalidated.contains(state.confirmedHash)) return false;
      final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
      if (record != null) {
        final published = tier == SyncBlobTier.original
            ? record.originalBlobHash.trim().toLowerCase()
            : record.thumbBlobHash.trim().toLowerCase();
        if (published.isEmpty || invalidated.contains(published)) {
          return false;
        }
      }
      return true;
    }

    if (expectedLogicalKey.isNotEmpty &&
        state.confirmedHash != expectedLogicalKey) {
      return false;
    }
    return true;
  }

  bool _hasUnpushedPublicMedia() {
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final tiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (tiers.isEmpty) return false;
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null) return false;
    final transportKind = transport.kind.storageValue;

    for (final state in _photoMediaUploads.values) {
      if (state.spaceId != spaceId || !state.isPending) continue;
      if (!tiers.contains(state.tier)) continue;
      if (_isPhotoTransferStillAuthorized(
        spaceId: spaceId,
        albumId: state.albumId,
        photoId: state.photoId,
        transport: transport,
        purgeOnFailure: false,
      )) {
        return true;
      }
    }

    for (final album in libraryStore.albums) {
      final layer = layerForAlbum(album.albumId);
      if (layer != SpaceIsolationLayer.shared) continue;
      for (final photo in album.photos) {
        if (!_isSafePhotoForSync(photo)) continue;
        final path = photo.assetPath.trim();
        if (path.isEmpty ||
            path.startsWith(PhotoImageProviders.syncBlobScheme)) {
          continue;
        }
        if (!_isPhotoTransferStillAuthorized(
          spaceId: spaceId,
          albumId: album.albumId,
          photoId: photo.id,
          transport: transport,
          purgeOnFailure: false,
        )) {
          continue;
        }
        final logicalKey = _thumbBlobTrackingKey(photo.sha256 ?? '', photo.id);
        for (final tier in tiers) {
          if (!_isTierConfirmedUploaded(
            spaceId: spaceId,
            photoId: photo.id,
            tier: tier,
            transportKind: transportKind,
            expectedLogicalKey: logicalKey,
          )) {
            return true;
          }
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
    final workItems =
        <({AlbumModel album, SpaceIsolationLayer layer, PhotoItem photo})>[];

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

        final canonicalId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(effectivePhoto.id);
        final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
        final effectiveSha = resolvedSha.isNotEmpty
            ? resolvedSha
            : (effectivePhoto.sha256?.trim().toLowerCase() ?? '');
        final existingSha = existingRecord?.sha256.trim().toLowerCase() ?? '';
        final sourceTimeLabel = _sourcePhotoTimeLabel(effectivePhoto);
        final needsUpsert =
            existingRecord == null ||
            existingRecord.albumId != item.album.albumId ||
            existingRecord.layer != item.layer ||
            (effectiveSha.isNotEmpty && existingSha != effectiveSha) ||
            existingRecord.caption != effectivePhoto.caption ||
            existingRecord.location != effectivePhoto.location ||
            existingRecord.dateLabel != effectivePhoto.dateLabel ||
            (sourceTimeLabel.isNotEmpty && existingRecord.timeLabel.isEmpty) ||
            existingRecord.weatherTag != effectivePhoto.weatherTag;

        final blobKey = _thumbBlobTrackingKey(resolvedSha, effectivePhoto.id);
        final activeTransport = coupleSpaceStore.activeTransport;
        final isCloudTransport =
            activeTransport != null &&
            activeTransport.kind == SyncTransportKind.cloud;
        final policy = coupleSpaceStore.space.bandwidthPolicy;
        final eligibleTiers = _eligiblePhotoMediaTiersForPolicy(policy);
        final hasLocalSource =
            effectivePhoto.assetPath.trim().isNotEmpty &&
            !effectivePhoto.assetPath.trim().startsWith(
              PhotoImageProviders.syncBlobScheme,
            );

        if (isCloudTransport && item.layer == SpaceIsolationLayer.shared) {
          final needsCloudMedia =
              hasLocalSource &&
              eligibleTiers.any(
                (tier) =>
                    force ||
                    !_isTierConfirmedUploaded(
                      spaceId: spaceId,
                      photoId: effectivePhoto.id,
                      tier: tier,
                      transportKind: SyncTransportKind.cloud.storageValue,
                      expectedLogicalKey: blobKey,
                    ),
              );
          if (needsUpsert || needsCloudMedia) {
            final cloudOutcome = needsCloudMedia
                ? await _uploadConfirmedCloudBlobsForPhoto(
                    effectivePhoto,
                    blobKey,
                    spaceId: spaceId,
                    albumId: item.album.albumId,
                    forceReupload: force,
                  )
                : _preserveExistingHealthyCloudHashes(canonicalId);
            if (!_isCurrentSpace(spaceId)) return;
            if (cloudOutcome.abortedByPolicyOrVisibility ||
                layerForAlbum(item.album.albumId) != item.layer) {
              continue;
            }
            if (needsUpsert || cloudOutcome.hasConfirmedHashUpdate) {
              await coupleSpaceStore.addPhoto(
                photoId: effectivePhoto.id,
                albumId: item.album.albumId,
                sha256: resolvedSha.isNotEmpty
                    ? resolvedSha
                    : (effectivePhoto.sha256 ?? ''),
                caption: effectivePhoto.caption,
                location: effectivePhoto.location,
                dateLabel: effectivePhoto.dateLabel,
                timeLabel: sourceTimeLabel,
                weatherTag: effectivePhoto.weatherTag,
                orderKey: existingRecord?.orderKey,
                takenAtMs: effectivePhoto.effectiveTakenAtMs,
                thumbBlobHash: cloudOutcome.thumbBlobHash,
                originalBlobHash: cloudOutcome.originalBlobHash,
                thumbBlobEpoch: cloudOutcome.thumbBlobEpoch,
                originalBlobEpoch: cloudOutcome.originalBlobEpoch,
                replacesThumbBlobHashes: cloudOutcome.replacesThumbBlobHashes,
                replacesOriginalBlobHashes:
                    cloudOutcome.replacesOriginalBlobHashes,
                fileSizeBytes: effectivePhoto.fileSizeBytes ?? 0,
                layerOverride: item.layer,
              );
            }
          }
        } else {
          if (needsUpsert) {
            final preservedCloud = _preserveExistingHealthyCloudHashes(
              canonicalId,
            );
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
              timeLabel: sourceTimeLabel,
              weatherTag: effectivePhoto.weatherTag,
              orderKey: existingRecord?.orderKey,
              takenAtMs: effectivePhoto.effectiveTakenAtMs,
              thumbBlobHash: preservedCloud.thumbBlobHash,
              originalBlobHash: preservedCloud.originalBlobHash,
              thumbBlobEpoch: preservedCloud.thumbBlobEpoch,
              originalBlobEpoch: preservedCloud.originalBlobEpoch,
              fileSizeBytes: effectivePhoto.fileSizeBytes ?? 0,
              layerOverride: item.layer,
            );
          }

          if (item.layer == SpaceIsolationLayer.shared &&
              blobKey.isNotEmpty &&
              hasLocalSource) {
            if (activeTransport != null && eligibleTiers.isNotEmpty) {
              final transportKind = activeTransport.kind.storageValue;
              final needsUpload =
                  force ||
                  eligibleTiers.any(
                    (tier) => !_isTierConfirmedUploaded(
                      spaceId: spaceId,
                      photoId: effectivePhoto.id,
                      tier: tier,
                      transportKind: transportKind,
                      expectedLogicalKey: blobKey,
                    ),
                  );
              if (needsUpload) {
                blobUploadBatch.add(
                  _uploadPhotoMediaBlobsIfEligible(
                    effectivePhoto,
                    blobKey,
                    spaceId: spaceId,
                    albumId: item.album.albumId,
                    forceReupload: force,
                  ).then((_) {}),
                );
                if (blobUploadBatch.length >= 4) {
                  await Future.wait<void>(blobUploadBatch);
                  blobUploadBatch.clear();
                }
              }
            } else if (activeTransport == null) {
              _registerPendingPhotoMediaTiersIfEligible(
                spaceId: spaceId,
                albumId: item.album.albumId,
                photo: effectivePhoto,
              );
            }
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
      final preservedCloud = _preserveExistingHealthyCloudHashes(canonicalId);
      await coupleSpaceStore.addPhoto(
        photoId: currentPhoto.id,
        albumId: albumId,
        sha256: resolvedSha,
        caption: currentPhoto.caption,
        location: currentPhoto.location,
        dateLabel: currentPhoto.dateLabel,
        timeLabel: _sourcePhotoTimeLabel(currentPhoto),
        weatherTag: currentPhoto.weatherTag,
        takenAtMs: currentPhoto.effectiveTakenAtMs,
        thumbBlobHash: preservedCloud.thumbBlobHash,
        originalBlobHash: preservedCloud.originalBlobHash,
        thumbBlobEpoch: preservedCloud.thumbBlobEpoch,
        originalBlobEpoch: preservedCloud.originalBlobEpoch,
        fileSizeBytes: currentPhoto.fileSizeBytes ?? 0,
        layerOverride: currentLayer,
      );
    }

    if (needsMediaUpload &&
        !_disposed &&
        isSyncActive &&
        currentLayer == SpaceIsolationLayer.shared) {
      final activeTransport = coupleSpaceStore.activeTransport;
      final blobKey = _thumbBlobTrackingKey(resolvedSha, currentPhoto.id);
      if (activeTransport != null &&
          activeTransport.kind != SyncTransportKind.cloud &&
          blobKey.isNotEmpty) {
        await _uploadPhotoMediaBlobsIfEligible(
          currentPhoto,
          blobKey,
          spaceId: spaceId,
          albumId: albumId,
        );
      } else if (activeTransport != null &&
          activeTransport.kind == SyncTransportKind.cloud) {
        unawaited(retryPendingPhotoMediaUploads(scanMissingShared: false));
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
      _mediaRetryTimer?.cancel();
      _mediaRetryTimer = null;
      _mediaRetryAttempts = 0;
      _uploadedVoiceBlobKeys.clear();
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
          (restoredFromUnbindFreeze ||
              !_backfilledSpaceIds.contains(spaceId)) &&
          (libraryStore.isLoaded || libraryStore.albums.isNotEmpty)) {
        unawaited(
          triggerInitialBackfillIfNeeded(force: restoredFromUnbindFreeze),
        );
      } else {
        if (active != null && _isTransportReadyForMediaUpload(active)) {
          unawaited(
            _backfillPendingSharedVoiceBlobs(scanAllSharedVoices: true),
          );
        }
        if (_pendingVoiceUploadFileNames.isNotEmpty &&
            active != null &&
            (active is! LanRealtimeTransport ||
                coupleSpaceStore.hasLiveConnectedPeer)) {
          unawaited(_backfillPendingSharedVoiceBlobs());
        }
        final mediaReady =
            _isTransportReadyForMediaUpload(active) &&
            coupleSpaceStore.space.bandwidthPolicy !=
                SyncBandwidthPolicy.metadataOnly;
        if (!mediaReady) {
          _lastAutoPhotoMediaRetryTriggerKey = '';
        } else {
          final triggerKey =
              '$spaceId|${active?.kind.storageValue ?? ''}|'
              '${identityHashCode(active)}|'
              '${coupleSpaceStore.activeSyncRepositoryId}|'
              '${coupleSpaceStore.space.bandwidthPolicy.storageValue}|'
              '${coupleSpaceStore.isCloudAuthenticated}|'
              '${coupleSpaceStore.hasLiveConnectedPeer}';
          if (triggerKey != _lastAutoPhotoMediaRetryTriggerKey &&
              _backfillInFlight == null &&
              _photoMediaRetryInFlight == null &&
              _hasUnpushedPublicMedia()) {
            _lastAutoPhotoMediaRetryTriggerKey = triggerKey;
            unawaited(retryPendingPhotoMediaUploads(scanMissingShared: true));
          }
        }
      }
      if (!libraryStore.isLoaded || libraryStore.isStorageFrozen) {
        return;
      }
      final selfName = coupleSpaceStore.space.me?.displayName.trim() ?? '';
      final partner = coupleSpaceStore.space.partner;
      final partnerDeviceName = partner != null && partner.devices.isNotEmpty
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
          _photoMediaUploads.isNotEmpty ||
          _pendingEncryptedPhotoBlobs.isNotEmpty ||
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

  /// P1-APP-05 / R3: 解绑与切换新空间时统一清空跨空间不可复用的媒体上传队列、旧密文缓存与日记应用集。
  void _clearSpaceScopedVoiceAndDiaryCaches() {
    _photoMediaUploads.clear();
    _clearAllPendingEncryptedPhotoBlobs();
    _autoHealRequestedHashes.clear();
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

  Future<void> _handleMissingSyncBlobWithTier(
    String blobKey,
    bool preferOriginal,
  ) async {
    if (_disposed) return;
    if (!coupleSpaceStore.isLoaded) await pendingCoupleStateLoad?.call();
    if (_disposed || !coupleSpaceStore.isPaired) return;
    final cleanKey = blobKey.trim().toLowerCase();
    if (cleanKey.isEmpty || _isUnsafeText(cleanKey)) return;
    final tier = preferOriginal
        ? SyncBlobTier.original
        : SyncBlobTier.thumbnail;
    final dedupKey = '$cleanKey:${tier.storageValue}';
    final pending = _inFlightPhotoBlobDownloads.putIfAbsent(
      dedupKey,
      () async {
        await ensureSyncedPhotoBlobLocal(blobKey: cleanKey, tier: tier);
      },
    );
    try {
      await pending;
    } catch (_) {
      // The image remains unavailable and can be requested again.
    } finally {
      if (identical(_inFlightPhotoBlobDownloads[dedupKey], pending)) {
        _inFlightPhotoBlobDownloads.remove(dedupKey);
      }
    }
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

    final String effectiveDecryptHash =
        packet.tier == SyncBlobTier.voiceNote &&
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
          .invokeMapMethod<Object?, Object?>('writeSyncBlob', <String, Object?>{
            'spaceId': coupleSpaceStore.space.spaceId,
            'blobHash': normalizedBlobHash,
            'tier': _nativeWireTier(packet.tier),
            'contentSha256': contentSha256,
            'bytes': plain,
          });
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
      _pendingEncryptedVoiceBlobs.remove(
        _pendingEncryptedVoiceBlobs.keys.first,
      );
    }
    _pendingEncryptedVoiceBlobs[voiceFileName] = encryptedBytes;
  }

  Future<void> _uploadOrQueueSharedVoiceBlob({
    required String voiceFileName,
    required String logicalHash,
    required String voiceCipherSha256,
    required Uint8List encryptedVoice,
  }) async {
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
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
    if (!_isCurrentSpace(sourceSpaceId)) return;
    if (res.ok && !res.skippedByPolicy && identical(transport, coupleSpaceStore.activeTransport)) {
      _pendingVoiceUploadFileNames.remove(voiceFileName);
      _pendingEncryptedVoiceBlobs.remove(voiceFileName);
      _uploadedVoiceBlobKeys.add(voiceFileName);
      coupleSpaceStore.requestPersist();
    } else {
      _pendingVoiceUploadFileNames.add(voiceFileName);
      _cachePendingEncryptedVoice(voiceFileName, encryptedVoice);
      coupleSpaceStore.requestPersist();
      if (!res.skippedByPolicy) _scheduleMediaRetry();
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
      if (res.ok &&
          !res.skippedByPolicy &&
          _isCurrentSpace(sourceSpaceId) &&
          identical(transport, coupleSpaceStore.activeTransport) &&
          _isVoiceNoteAllowedForPeer(voiceFileName)) {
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
        if (!res.skippedByPolicy) _scheduleMediaRetry();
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
        final effectiveKey =
            LanAddressGuard.isValidBlobHash(rawHash.toLowerCase())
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
          .invokeMapMethod<Object?, Object?>('readSyncBlob', <String, Object?>{
            'blobHash': cleanHash,
            'tier': _nativeWireTier(tier),
          });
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
    // Android validates the canonical file against its public-media roots.
    if (cleanPath.isEmpty ||
        cleanPath.startsWith(PhotoImageProviders.syncBlobScheme) ||
        _isVaultPath(cleanPath)) {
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

  /// R3：查询当前空间仍处于待传/待重试（`pending`）状态的照片媒体 tier 任务总数。
  int get pendingPhotoMediaUploadCount {
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return 0;
    var count = 0;
    for (final state in _photoMediaUploads.values) {
      if (state.spaceId == spaceId && state.isPending) {
        count += 1;
      }
    }
    return count;
  }

  /// R3：查询指定照片与层级在当前（或指定）传输通道下是否已获得真实上传确认（`uploaded`）。
  bool isPhotoMediaTierUploaded({
    required String photoId,
    required SyncBlobTier tier,
    SyncTransportKind? transportKind,
  }) {
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final state = _lookupPhotoTierState(
      spaceId: spaceId,
      photoId: photoId,
      tier: tier,
    );
    if (state == null || !state.isUploaded) return false;
    final repositoryId = coupleSpaceStore.activeSyncRepositoryId;
    if (repositoryId != null && state.repositoryId != repositoryId) return false;
    if (repositoryId == null && (transportKind == null || state.repositoryId.isEmpty)) {
      return false;
    }
    final expectedTransport =
        (transportKind ?? coupleSpaceStore.activeTransport?.kind)?.storageValue;
    if (expectedTransport != null &&
        expectedTransport.isNotEmpty &&
        state.transportKind != expectedTransport) {
      return false;
    }
    return state.confirmedHash.isNotEmpty && state.failedPublishedHash.isEmpty;
  }

  /// R3：查询指定照片与层级当前是否处于待重试（`pending`）状态。
  bool hasPendingPhotoMediaUpload({
    required String photoId,
    required SyncBlobTier tier,
  }) {
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final state = _lookupPhotoTierState(
      spaceId: spaceId,
      photoId: photoId,
      tier: tier,
    );
    return state != null && state.isPending;
  }

  void _cachePendingEncryptedPhotoBlob(String key, Uint8List bytes) {
    if (bytes.isEmpty) return;
    _removePendingEncryptedPhotoBlob(key);
    if (bytes.length > _maxPendingEncryptedPhotoBlobBytes) {
      return;
    }
    while (_pendingEncryptedPhotoBlobs.length >=
            _maxPendingEncryptedPhotoBlobEntries ||
        (_pendingEncryptedPhotoBlobsTotalBytes + bytes.length >
                _maxPendingEncryptedPhotoBlobBytes &&
            _pendingEncryptedPhotoBlobs.isNotEmpty)) {
      final oldestKey = _pendingEncryptedPhotoBlobs.keys.first;
      final removed = _pendingEncryptedPhotoBlobs.remove(oldestKey);
      if (removed != null) {
        _pendingEncryptedPhotoBlobsTotalBytes = math.max(
          0,
          _pendingEncryptedPhotoBlobsTotalBytes - removed.length,
        );
      }
    }
    _pendingEncryptedPhotoBlobs[key] = bytes;
    _pendingEncryptedPhotoBlobsTotalBytes += bytes.length;
  }

  void _removePendingEncryptedPhotoBlob(String key) {
    final removed = _pendingEncryptedPhotoBlobs.remove(key);
    if (removed != null) {
      _pendingEncryptedPhotoBlobsTotalBytes = math.max(
        0,
        _pendingEncryptedPhotoBlobsTotalBytes - removed.length,
      );
    }
  }

  void _clearAllPendingEncryptedPhotoBlobs() {
    _pendingEncryptedPhotoBlobs.clear();
    _pendingEncryptedPhotoBlobsTotalBytes = 0;
  }

  bool _purgePendingPhotoMediaForPhoto({
    required String spaceId,
    required String photoId,
    bool requestPersist = true,
  }) {
    final cleanSpace = spaceId.trim();
    final cleanId = photoId.trim();
    if (cleanSpace.isEmpty || cleanId.isEmpty) return false;
    final canonicalId = _canonicalPhotoIdForMedia(cleanId);
    final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
    final targetIds = <String>{
      cleanId,
      if (canonicalId.isNotEmpty) canonicalId,
      if (record != null) ...record.aliasPhotoIds,
    };

    var removedAnyState = false;
    for (final pid in targetIds) {
      for (final tier in const <SyncBlobTier>[
        SyncBlobTier.thumbnail,
        SyncBlobTier.original,
      ]) {
        final key = _photoMediaUploadKey(cleanSpace, pid, tier);
        _removePendingEncryptedPhotoBlob(key);
        final existing = _photoMediaUploads[key];
        if (existing != null && existing.isPending) {
          _photoMediaUploads.remove(key);
          removedAnyState = true;
        }
      }
    }
    if (removedAnyState && requestPersist && !_disposed) {
      coupleSpaceStore.requestPersist();
    }
    return removedAnyState;
  }

  bool _purgePendingPhotoMediaForAlbum(String albumId) {
    final cleanAlbum = albumId.trim();
    if (cleanAlbum.isEmpty) return false;
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    final keysToRemove = <String>[];
    for (final entry in _photoMediaUploads.entries) {
      final state = entry.value;
      if (state.albumId == cleanAlbum && state.isPending) {
        keysToRemove.add(entry.key);
      }
    }
    final album = libraryStore.albumById(cleanAlbum);
    if (album != null && spaceId.isNotEmpty) {
      for (final photo in album.photos) {
        final canonicalId = _canonicalPhotoIdForMedia(photo.id);
        for (final pid in <String>{photo.id, canonicalId}) {
          for (final tier in const <SyncBlobTier>[
            SyncBlobTier.thumbnail,
            SyncBlobTier.original,
          ]) {
            final key = _photoMediaUploadKey(spaceId, pid, tier);
            _removePendingEncryptedPhotoBlob(key);
            final st = _photoMediaUploads[key];
            if (st != null && st.isPending && !keysToRemove.contains(key)) {
              keysToRemove.add(key);
            }
          }
        }
      }
    }
    for (final key in keysToRemove) {
      _photoMediaUploads.remove(key);
      _removePendingEncryptedPhotoBlob(key);
    }
    if (keysToRemove.isNotEmpty && !_disposed) {
      coupleSpaceStore.requestPersist();
    }
    return keysToRemove.isNotEmpty;
  }

  PhotoItem? _findActiveLocalPhoto({
    required String albumId,
    required String photoId,
  }) {
    final cleanAlbum = albumId.trim();
    final cleanId = photoId.trim();
    if (cleanAlbum.isEmpty || cleanId.isEmpty) return null;
    final album = libraryStore.albumById(cleanAlbum);
    if (album == null) return null;
    final canonicalId = _canonicalPhotoIdForMedia(cleanId);
    final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
    final targetIds = <String>{
      cleanId,
      if (canonicalId.isNotEmpty) canonicalId,
      if (record != null) ...record.aliasPhotoIds,
    };
    for (final p in album.photos) {
      if (targetIds.contains(p.id)) {
        return p;
      }
    }
    final recSha = record?.sha256.trim().toLowerCase() ?? '';
    if (recSha.isNotEmpty) {
      for (final p in album.photos) {
        if ((p.sha256?.trim().toLowerCase() ?? '') == recSha) {
          return p;
        }
      }
    }
    return null;
  }

  /// R3：在读盘前、读盘后、加密后、上传前与回写 `addPhoto` 前严格复核共享可见性与空间归属。
  ///
  /// 一旦发现解绑、切空间、相册撤权为 `personal`/未揭晓 `surpriseDraft`、照片已删/暗室/仅我隐藏，
  /// 立即删除该 `(spaceId, photoId, *)` 全部 `pending` 任务与原密文缓存并请求持久化；
  /// 若仅因同一空间内更换传输通道（`transport` 切换），则中止本次旧通道发送但保留 `pending` 队列待新通道补传。
  bool _isPhotoTransferStillAuthorized({
    required String spaceId,
    required String albumId,
    required String photoId,
    required CoupleSyncTransport? transport,
    bool purgeOnFailure = true,
  }) {
    final cleanSpace = spaceId.trim();
    final cleanAlbum = albumId.trim();
    final cleanPhotoId = photoId.trim();

    bool checkVisibilityOnly() {
      if (_disposed || !coupleSpaceStore.isPaired) return false;
      if (cleanSpace.isEmpty || coupleSpaceStore.space.spaceId != cleanSpace) {
        return false;
      }
      if (cleanAlbum.isEmpty ||
          cleanPhotoId.isEmpty ||
          _isUnsafeText(cleanAlbum) ||
          _isUnsafeText(cleanPhotoId)) {
        return false;
      }
      if (layerForAlbum(cleanAlbum) != SpaceIsolationLayer.shared) {
        return false;
      }
      final albumMeta = coupleSpaceStore.mergeEngine.albums[cleanAlbum];
      if (albumMeta != null &&
          (albumMeta.layer == SpaceIsolationLayer.personal ||
              albumMeta.isSealedSurprise)) {
        return false;
      }
      final canonicalId = _canonicalPhotoIdForMedia(cleanPhotoId);
      final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
      if (record != null) {
        if (record.isTrashed || record.layer != SpaceIsolationLayer.shared) {
          return false;
        }
      }
      if (_hiddenForMePhotoIds.contains(cleanPhotoId) ||
          _hiddenForMePhotoIds.contains(canonicalId) ||
          isPhotoHiddenForMe(cleanPhotoId)) {
        return false;
      }
      final activePhoto = _findActiveLocalPhoto(
        albumId: cleanAlbum,
        photoId: cleanPhotoId,
      );
      if (activePhoto == null || !_isSafePhotoForSync(activePhoto)) {
        return false;
      }
      return true;
    }

    final visibilityOk = checkVisibilityOnly();
    if (!visibilityOk) {
      if (purgeOnFailure && cleanSpace.isNotEmpty && cleanPhotoId.isNotEmpty) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: cleanSpace,
          photoId: cleanPhotoId,
        );
      }
      return false;
    }

    if (transport == null ||
        !identical(transport, coupleSpaceStore.activeTransport)) {
      return false;
    }
    return true;
  }

  void _registerPendingPhotoMediaTiersIfEligible({
    required String spaceId,
    required String albumId,
    required PhotoItem photo,
  }) {
    if (_disposed ||
        !coupleSpaceStore.isPaired ||
        coupleSpaceStore.space.spaceId != spaceId) {
      return;
    }
    if (layerForAlbum(albumId) != SpaceIsolationLayer.shared) return;
    if (!_isSafePhotoForSync(photo)) return;
    final cleanPath = photo.assetPath.trim();
    if (cleanPath.isEmpty ||
        cleanPath.startsWith(PhotoImageProviders.syncBlobScheme)) {
      return;
    }
    final canonicalId = _canonicalPhotoIdForMedia(photo.id);
    if (canonicalId.isEmpty) return;
    final tiers = _eligiblePhotoMediaTiersForPolicy(
      coupleSpaceStore.space.bandwidthPolicy,
    );
    if (tiers.isEmpty) return;
    final nowMs = coupleSpaceStore.currentNowMs();
    final transportKind =
        coupleSpaceStore.activeTransport?.kind.storageValue ?? '';
    var dirty = false;
    for (final tier in tiers) {
      final key = _photoMediaUploadKey(spaceId, canonicalId, tier);
      final existing = _photoMediaUploads[key];
      if (existing != null &&
          existing.isUploaded &&
          existing.transportKind == transportKind &&
          coupleSpaceStore.activeSyncRepositoryId != null &&
          existing.repositoryId == coupleSpaceStore.activeSyncRepositoryId &&
          existing.failedPublishedHash.isEmpty) {
        continue;
      }
      if (existing == null || !existing.isPending) {
        _photoMediaUploads[key] = _PhotoTierUploadState(
          spaceId: spaceId,
          photoId: canonicalId,
          albumId: albumId,
          tier: tier,
          status: _PhotoTierUploadState.statusPending,
          transportKind: transportKind,
          repositoryId: coupleSpaceStore.activeSyncRepositoryId ?? '',
          confirmedHash: '',
          pendingCipherHash: existing?.pendingCipherHash ?? '',
          failedPublishedHash: existing?.failedPublishedHash ?? '',
          updatedAtMs: nowMs,
        );
        dirty = true;
      }
    }
    if (dirty && !_disposed) {
      coupleSpaceStore.requestPersist();
    }
  }

  ({
    String thumbBlobHash,
    String originalBlobHash,
    int thumbBlobEpoch,
    int originalBlobEpoch,
    List<String> replacesThumbBlobHashes,
    List<String> replacesOriginalBlobHashes,
    bool hasConfirmedHashUpdate,
    bool abortedByPolicyOrVisibility,
    bool abortedByTransportChange,
  })
  _preserveExistingHealthyCloudHashes(String canonicalId) {
    final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
    final invalidThumb = coupleSpaceStore.mergeEngine
        .invalidatedThumbBlobHashesFor(canonicalId);
    final invalidOrig = coupleSpaceStore.mergeEngine
        .invalidatedOriginalBlobHashesFor(canonicalId);
    final rawThumb = record?.thumbBlobHash.trim().toLowerCase() ?? '';
    final rawOrig = record?.originalBlobHash.trim().toLowerCase() ?? '';
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    final thumbState = spaceId.isEmpty
        ? null
        : _lookupPhotoTierState(
            spaceId: spaceId,
            photoId: canonicalId,
            tier: SyncBlobTier.thumbnail,
          );
    final origState = spaceId.isEmpty
        ? null
        : _lookupPhotoTierState(
            spaceId: spaceId,
            photoId: canonicalId,
            tier: SyncBlobTier.original,
          );
    final thumbFailed =
        thumbState?.failedPublishedHash.trim().toLowerCase() ?? '';
    final origFailed =
        origState?.failedPublishedHash.trim().toLowerCase() ?? '';

    final healthyThumb =
        rawThumb.isNotEmpty &&
            !invalidThumb.contains(rawThumb) &&
            rawThumb != thumbFailed
        ? rawThumb
        : '';
    final healthyOrig =
        rawOrig.isNotEmpty &&
            !invalidOrig.contains(rawOrig) &&
            rawOrig != origFailed
        ? rawOrig
        : '';

    return (
      thumbBlobHash: healthyThumb,
      originalBlobHash: healthyOrig,
      thumbBlobEpoch: coupleSpaceStore.mergeEngine.thumbBlobEpochFor(
        canonicalId,
      ),
      originalBlobEpoch: coupleSpaceStore.mergeEngine.originalBlobEpochFor(
        canonicalId,
      ),
      replacesThumbBlobHashes: const <String>[],
      replacesOriginalBlobHashes: const <String>[],
      hasConfirmedHashUpdate: false,
      abortedByPolicyOrVisibility: false,
      abortedByTransportChange: false,
    );
  }

  /// R3：执行单个 `(spaceId, canonicalPhotoId, tier)` 的安全读取、加密、上传与持久化状态更新。
  ///
  /// - 同进程重试优先重发内存缓存原密文（保持同一密文哈希）；
  /// - 仅当传输层返回 `res.ok && !res.skippedByPolicy` 时才置为 `uploaded`；
  /// - 若返回 `skippedByPolicy == true` 或失败，维持 `pending` 绝不伪标成功；
  /// - 在每个异步边界强制执行 [_isPhotoTransferStillAuthorized] 二次复核。
  Future<
    ({
      bool uploaded,
      bool newlyUploaded,
      bool skippedByPolicy,
      bool abortedByVisibility,
      bool abortedByTransportChange,
      String confirmedHash,
      String failedPublishedHash,
    })
  >
  _uploadSinglePhotoTierBlob({
    required String spaceId,
    required String albumId,
    required PhotoItem photo,
    required String logicalBlobKey,
    required SyncBlobTier tier,
    required CoupleSyncTransport transport,
    bool forceReupload = false,
  }) {
    assert(tier == SyncBlobTier.thumbnail || tier == SyncBlobTier.original);
    final canonicalId = _canonicalPhotoIdForMedia(photo.id);
    if (canonicalId.isEmpty) {
      return Future.value((
        uploaded: false,
        newlyUploaded: false,
        skippedByPolicy: false,
        abortedByVisibility: true,
        abortedByTransportChange: false,
        confirmedHash: '',
        failedPublishedHash: '',
      ));
    }
    final inFlightKey =
        '${_photoMediaUploadKey(spaceId, canonicalId, tier)}|'
        '${identityHashCode(transport)}|${coupleSpaceStore.activeSyncRepositoryId}';
    final existingFuture = _inFlightPhotoTierUploads[inFlightKey];
    if (existingFuture != null) {
      return existingFuture;
    }
    final future = _uploadSinglePhotoTierBlobImpl(
      spaceId: spaceId,
      albumId: albumId,
      photo: photo,
      canonicalId: canonicalId,
      logicalBlobKey: logicalBlobKey,
      tier: tier,
      transport: transport,
      forceReupload: forceReupload,
    );
    _inFlightPhotoTierUploads[inFlightKey] = future;
    return future.whenComplete(() {
      if (identical(_inFlightPhotoTierUploads[inFlightKey], future)) {
        _inFlightPhotoTierUploads.remove(inFlightKey);
      }
    });
  }

  Future<
    ({
      bool uploaded,
      bool newlyUploaded,
      bool skippedByPolicy,
      bool abortedByVisibility,
      bool abortedByTransportChange,
      String confirmedHash,
      String failedPublishedHash,
    })
  >
  _uploadSinglePhotoTierBlobImpl({
    required String spaceId,
    required String albumId,
    required PhotoItem photo,
    required String canonicalId,
    required String logicalBlobKey,
    required SyncBlobTier tier,
    required CoupleSyncTransport transport,
    bool forceReupload = false,
  }) async {
    final repositoryId = coupleSpaceStore.activeSyncRepositoryId;
    bool authorized() =>
        repositoryId == coupleSpaceStore.activeSyncRepositoryId &&
        _isPhotoTransferStillAuthorized(
          spaceId: spaceId,
          albumId: albumId,
          photoId: photo.id,
          transport: transport,
        );

    ({
      bool uploaded,
      bool newlyUploaded,
      bool skippedByPolicy,
      bool abortedByVisibility,
      bool abortedByTransportChange,
      String confirmedHash,
      String failedPublishedHash,
    })
    buildAbortResult() {
      final stillVisible = _isPhotoTransferStillAuthorized(
        spaceId: spaceId,
        albumId: albumId,
        photoId: photo.id,
        transport: coupleSpaceStore.activeTransport,
        purgeOnFailure: false,
      );
      if (!stillVisible) {
        _purgePendingPhotoMediaForPhoto(spaceId: spaceId, photoId: photo.id);
        return (
          uploaded: false,
          newlyUploaded: false,
          skippedByPolicy: false,
          abortedByVisibility: true,
          abortedByTransportChange: false,
          confirmedHash: '',
          failedPublishedHash: '',
        );
      }
      return (
        uploaded: false,
        newlyUploaded: false,
        skippedByPolicy: false,
        abortedByVisibility: false,
        abortedByTransportChange: true,
        confirmedHash: '',
        failedPublishedHash: '',
      );
    }

    if (!authorized()) {
      return buildAbortResult();
    }

    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final eligibleTiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (!eligibleTiers.contains(tier)) {
      return (
        uploaded: false,
        newlyUploaded: false,
        skippedByPolicy: true,
        abortedByVisibility: false,
        abortedByTransportChange: false,
        confirmedHash: '',
        failedPublishedHash: '',
      );
    }

    final key = _photoMediaUploadKey(spaceId, canonicalId, tier);
    final transportKind = transport.kind.storageValue;
    final existingState = _lookupPhotoTierState(
      spaceId: spaceId,
      photoId: canonicalId,
      tier: tier,
    );
    final failedPublishedHash =
        existingState?.failedPublishedHash.trim().toLowerCase() ?? '';

    if (!forceReupload &&
        failedPublishedHash.isEmpty &&
        _isTierConfirmedUploaded(
          spaceId: spaceId,
          photoId: canonicalId,
          tier: tier,
          transportKind: transportKind,
          expectedLogicalKey: logicalBlobKey,
        )) {
      return (
        uploaded: true,
        newlyUploaded: false,
        skippedByPolicy: false,
        abortedByVisibility: false,
        abortedByTransportChange: false,
        confirmedHash: existingState?.confirmedHash ?? '',
        failedPublishedHash: '',
      );
    }

    final isCloud = transport.kind == SyncTransportKind.cloud;
    Uint8List? encryptedBytes;
    final cachedBytes = _pendingEncryptedPhotoBlobs[key];
    if (cachedBytes != null && cachedBytes.length >= 28) {
      final cachedSha = SyncCryptoHelper.sha256BytesHex(cachedBytes);
      final canReuseCached =
          failedPublishedHash.isEmpty || cachedSha != failedPublishedHash;
      if (canReuseCached) {
        encryptedBytes = cachedBytes;
      } else {
        _removePendingEncryptedPhotoBlob(key);
      }
    }

    if (encryptedBytes == null) {
      final activePhoto = _findActiveLocalPhoto(
        albumId: albumId,
        photoId: photo.id,
      );
      final sourcePath = (activePhoto?.assetPath ?? photo.assetPath).trim();
      if (sourcePath.isEmpty ||
          sourcePath.startsWith(PhotoImageProviders.syncBlobScheme) ||
          _isVaultPath(sourcePath)) {
        return (
          uploaded: false,
          newlyUploaded: false,
          skippedByPolicy: false,
          abortedByVisibility: false,
          abortedByTransportChange: false,
          confirmedHash: '',
          failedPublishedHash: failedPublishedHash,
        );
      }
      if (!authorized()) {
        return buildAbortResult();
      }
      final plainBytes = await _readLocalMediaBytesForSync(
        sourcePath,
        tier: tier,
      );
      if (!authorized()) {
        return buildAbortResult();
      }
      if (plainBytes == null || plainBytes.isEmpty) {
        return (
          uploaded: false,
          newlyUploaded: false,
          skippedByPolicy: false,
          abortedByVisibility: false,
          abortedByTransportChange: false,
          confirmedHash: '',
          failedPublishedHash: failedPublishedHash,
        );
      }
      encryptedBytes = await coupleSpaceStore.encryptMediaBlob(
        blobHash: logicalBlobKey,
        plainBytes: plainBytes,
      );
      if (!authorized()) {
        return buildAbortResult();
      }
      if (encryptedBytes == null || encryptedBytes.length < 28) {
        _photoMediaUploads[key] = _PhotoTierUploadState(
          spaceId: spaceId,
          photoId: canonicalId,
          albumId: albumId,
          tier: tier,
          status: _PhotoTierUploadState.statusPending,
          transportKind: transportKind,
          repositoryId: repositoryId ?? '',
          confirmedHash: '',
          pendingCipherHash: '',
          failedPublishedHash: failedPublishedHash,
          updatedAtMs: coupleSpaceStore.currentNowMs(),
        );
        coupleSpaceStore.requestPersist();
        return (
          uploaded: false,
          newlyUploaded: false,
          skippedByPolicy: false,
          abortedByVisibility: false,
          abortedByTransportChange: false,
          confirmedHash: '',
          failedPublishedHash: failedPublishedHash,
        );
      }
    }

    final cipherSha = SyncCryptoHelper.sha256BytesHex(encryptedBytes);
    final uploadHash = isCloud ? cipherSha : logicalBlobKey;
    final nowMs = coupleSpaceStore.currentNowMs();

    // 上传前先登记为 pending 并缓存原密文，进程中断或上传失败可无损续传且不提前泄露未确认哈希。
    _photoMediaUploads[key] = _PhotoTierUploadState(
      spaceId: spaceId,
      photoId: canonicalId,
      albumId: albumId,
      tier: tier,
      status: _PhotoTierUploadState.statusPending,
      transportKind: transportKind,
      repositoryId: repositoryId ?? '',
      confirmedHash: '',
      pendingCipherHash: cipherSha,
      failedPublishedHash: failedPublishedHash,
      updatedAtMs: nowMs,
    );
    _cachePendingEncryptedPhotoBlob(key, encryptedBytes);
    coupleSpaceStore.requestPersist();

    if (!authorized()) {
      return buildAbortResult();
    }

    final res = await coupleSpaceStore.uploadEncryptedBlob(
      blobHash: uploadHash,
      tier: tier,
      encryptedBytes: encryptedBytes,
    );

    if (!authorized()) {
      return buildAbortResult();
    }

    if (res.ok && !res.skippedByPolicy) {
      _photoMediaUploads[key] = _PhotoTierUploadState(
        spaceId: spaceId,
        photoId: canonicalId,
        albumId: albumId,
        tier: tier,
        status: _PhotoTierUploadState.statusUploaded,
        transportKind: transportKind,
        repositoryId: repositoryId ?? '',
        confirmedHash: uploadHash,
        pendingCipherHash: '',
        failedPublishedHash: '',
        updatedAtMs: coupleSpaceStore.currentNowMs(),
      );
      _removePendingEncryptedPhotoBlob(key);
      // 若照片经历 sha256 跨机归并产生别名，顺手清理旧别名键上的残留 pending 状态与密文缓存。
      final mergedRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
      final aliasIdsToClean = <String>{
        photo.id.trim(),
        if (mergedRecord != null) ...mergedRecord.aliasPhotoIds,
      }..remove(canonicalId);
      for (final aliasId in aliasIdsToClean) {
        if (aliasId.isEmpty) continue;
        final aliasKey = _photoMediaUploadKey(spaceId, aliasId, tier);
        _photoMediaUploads.remove(aliasKey);
        _removePendingEncryptedPhotoBlob(aliasKey);
      }
      if (failedPublishedHash.isNotEmpty) {
        _autoHealRequestedHashes.remove(
          '$spaceId|$canonicalId|${tier.nativeWireTier}|$failedPublishedHash',
        );
      }
      coupleSpaceStore.requestPersist();
      return (
        uploaded: true,
        newlyUploaded: true,
        skippedByPolicy: false,
        abortedByVisibility: false,
        abortedByTransportChange: false,
        confirmedHash: uploadHash,
        failedPublishedHash: failedPublishedHash,
      );
    }

    // 失败或策略跳过（skippedByPolicy）：严格维持 pending，绝不标为 uploaded。
    _photoMediaUploads[key] = _PhotoTierUploadState(
      spaceId: spaceId,
      photoId: canonicalId,
      albumId: albumId,
      tier: tier,
      status: _PhotoTierUploadState.statusPending,
      transportKind: transportKind,
      repositoryId: repositoryId ?? '',
      confirmedHash: '',
      pendingCipherHash: cipherSha,
      failedPublishedHash: failedPublishedHash,
      updatedAtMs: coupleSpaceStore.currentNowMs(),
    );
    if (!res.skippedByPolicy) _scheduleMediaRetry();
    if (res.skippedByPolicy) {
      _removePendingEncryptedPhotoBlob(key);
    } else {
      _cachePendingEncryptedPhotoBlob(key, encryptedBytes);
    }
    coupleSpaceStore.requestPersist();
    return (
      uploaded: false,
      newlyUploaded: false,
      skippedByPolicy: res.skippedByPolicy,
      abortedByVisibility: false,
      abortedByTransportChange: false,
      confirmedHash: '',
      failedPublishedHash: failedPublishedHash,
    );
  }

  /// R3：Cloud R2 CAS 通道的确认式上传协调器：
  /// 仅在 `await uploadEncryptedBlob` 返回 `ok == true && !skippedByPolicy` 后才返回该 tier 的已确认哈希
  /// 与递增代次（`epoch >= 1`）及需要替换的失效哈希集合，彻底杜绝提前广播未确认哈希！
  Future<
    ({
      String thumbBlobHash,
      String originalBlobHash,
      int thumbBlobEpoch,
      int originalBlobEpoch,
      List<String> replacesThumbBlobHashes,
      List<String> replacesOriginalBlobHashes,
      bool hasConfirmedHashUpdate,
      bool abortedByPolicyOrVisibility,
      bool abortedByTransportChange,
    })
  >
  _uploadConfirmedCloudBlobsForPhoto(
    PhotoItem photo,
    String canonicalHashKey, {
    required String spaceId,
    required String albumId,
    bool forceReupload = false,
  }) async {
    final canonicalId = _canonicalPhotoIdForMedia(photo.id);
    final preserved = _preserveExistingHealthyCloudHashes(canonicalId);
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null || transport.kind != SyncTransportKind.cloud) {
      return preserved;
    }
    if (!_isPhotoTransferStillAuthorized(
      spaceId: spaceId,
      albumId: albumId,
      photoId: photo.id,
      transport: transport,
    )) {
      return (
        thumbBlobHash: '',
        originalBlobHash: '',
        thumbBlobEpoch: 0,
        originalBlobEpoch: 0,
        replacesThumbBlobHashes: const <String>[],
        replacesOriginalBlobHashes: const <String>[],
        hasConfirmedHashUpdate: false,
        abortedByPolicyOrVisibility: true,
        abortedByTransportChange: false,
      );
    }
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final tiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (tiers.isEmpty) {
      return preserved;
    }
    final logicalBlobKey = CoupleSpaceStore.canonicalChunkBlobHash(
      canonicalHashKey,
    );
    if (logicalBlobKey.isEmpty) {
      return preserved;
    }

    var thumbHash = preserved.thumbBlobHash;
    var origHash = preserved.originalBlobHash;
    var thumbEpoch = preserved.thumbBlobEpoch;
    var origEpoch = preserved.originalBlobEpoch;
    final replacesThumb = <String>{
      ...coupleSpaceStore.mergeEngine.invalidatedThumbBlobHashesFor(
        canonicalId,
      ),
    };
    final replacesOrig = <String>{
      ...coupleSpaceStore.mergeEngine.invalidatedOriginalBlobHashesFor(
        canonicalId,
      ),
    };
    var hasUpdate = false;

    for (final tier in tiers) {
      final res = await _uploadSinglePhotoTierBlob(
        spaceId: spaceId,
        albumId: albumId,
        photo: photo,
        logicalBlobKey: logicalBlobKey,
        tier: tier,
        transport: transport,
        forceReupload: forceReupload,
      );
      if (res.abortedByVisibility) {
        return (
          thumbBlobHash: '',
          originalBlobHash: '',
          thumbBlobEpoch: 0,
          originalBlobEpoch: 0,
          replacesThumbBlobHashes: const <String>[],
          replacesOriginalBlobHashes: const <String>[],
          hasConfirmedHashUpdate: false,
          abortedByPolicyOrVisibility: true,
          abortedByTransportChange: false,
        );
      }
      if (res.abortedByTransportChange) {
        return (
          thumbBlobHash: thumbHash,
          originalBlobHash: origHash,
          thumbBlobEpoch: thumbEpoch,
          originalBlobEpoch: origEpoch,
          replacesThumbBlobHashes: replacesThumb.toList(growable: false),
          replacesOriginalBlobHashes: replacesOrig.toList(growable: false),
          hasConfirmedHashUpdate: hasUpdate,
          abortedByPolicyOrVisibility: false,
          abortedByTransportChange: true,
        );
      }
      if (res.uploaded && res.confirmedHash.isNotEmpty) {
        if (tier == SyncBlobTier.thumbnail) {
          final changed =
              res.newlyUploaded ||
              thumbHash != res.confirmedHash ||
              thumbEpoch == 0 ||
              res.failedPublishedHash.isNotEmpty;
          thumbHash = res.confirmedHash;
          if (changed) {
            thumbEpoch = math.max(1, thumbEpoch + 1);
            hasUpdate = true;
          }
          if (res.failedPublishedHash.isNotEmpty &&
              res.failedPublishedHash != res.confirmedHash) {
            replacesThumb.add(res.failedPublishedHash);
            hasUpdate = true;
          }
          replacesThumb.remove(res.confirmedHash);
        } else {
          final changed =
              res.newlyUploaded ||
              origHash != res.confirmedHash ||
              origEpoch == 0 ||
              res.failedPublishedHash.isNotEmpty;
          origHash = res.confirmedHash;
          if (changed) {
            origEpoch = math.max(1, origEpoch + 1);
            hasUpdate = true;
          }
          if (res.failedPublishedHash.isNotEmpty &&
              res.failedPublishedHash != res.confirmedHash) {
            replacesOrig.add(res.failedPublishedHash);
            hasUpdate = true;
          }
          replacesOrig.remove(res.confirmedHash);
        }
      }
    }

    return (
      thumbBlobHash: thumbHash,
      originalBlobHash: origHash,
      thumbBlobEpoch: thumbEpoch,
      originalBlobEpoch: origEpoch,
      replacesThumbBlobHashes: replacesThumb.toList(growable: false),
      replacesOriginalBlobHashes: replacesOrig.toList(growable: false),
      hasConfirmedHashUpdate: hasUpdate,
      abortedByPolicyOrVisibility: false,
      abortedByTransportChange: false,
    );
  }

  /// V11.1 / R3：按当前省流策略将本地共享照片的加密缩略图（及全量模式原图）推向活跃同步通道。
  /// 分 `(spaceId, canonicalPhotoId, tier)` 独立追踪 `thumbnail` 与 `original` 上传结果，严禁丢弃原图返回值！
  Future<bool> _uploadPhotoMediaBlobsIfEligible(
    PhotoItem photo,
    String canonicalHashKey, {
    required String spaceId,
    required String albumId,
    bool forceReupload = false,
  }) async {
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null) return false;
    if (!_isPhotoTransferStillAuthorized(
      spaceId: spaceId,
      albumId: albumId,
      photoId: photo.id,
      transport: transport,
    )) {
      return false;
    }
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final tiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (tiers.isEmpty) return false;

    final logicalBlobKey = CoupleSpaceStore.canonicalChunkBlobHash(
      canonicalHashKey,
    );
    if (logicalBlobKey.isEmpty) return false;

    if (transport.kind == SyncTransportKind.cloud) {
      final cloudOutcome = await _uploadConfirmedCloudBlobsForPhoto(
        photo,
        logicalBlobKey,
        spaceId: spaceId,
        albumId: albumId,
        forceReupload: forceReupload,
      );
      if (cloudOutcome.abortedByPolicyOrVisibility ||
          cloudOutcome.abortedByTransportChange) {
        return false;
      }
      if (cloudOutcome.hasConfirmedHashUpdate &&
          _isPhotoTransferStillAuthorized(
            spaceId: spaceId,
            albumId: albumId,
            photoId: photo.id,
            transport: transport,
          )) {
        await _publishConfirmedCloudHashesToStore(
          spaceId: spaceId,
          albumId: albumId,
          photo: photo,
          transport: transport,
          thumbBlobHash: cloudOutcome.thumbBlobHash,
          originalBlobHash: cloudOutcome.originalBlobHash,
          thumbBlobEpoch: cloudOutcome.thumbBlobEpoch,
          originalBlobEpoch: cloudOutcome.originalBlobEpoch,
          replacesThumbBlobHashes: cloudOutcome.replacesThumbBlobHashes,
          replacesOriginalBlobHashes: cloudOutcome.replacesOriginalBlobHashes,
        );
      }
      return tiers.every(
        (tier) => _isTierConfirmedUploaded(
          spaceId: spaceId,
          photoId: photo.id,
          tier: tier,
          transportKind: transport.kind.storageValue,
          expectedLogicalKey: logicalBlobKey,
        ),
      );
    }

    var allEligibleUploaded = true;
    for (final tier in tiers) {
      final outcome = await _uploadSinglePhotoTierBlob(
        spaceId: spaceId,
        albumId: albumId,
        photo: photo,
        logicalBlobKey: logicalBlobKey,
        tier: tier,
        transport: transport,
        forceReupload: forceReupload,
      );
      if (outcome.abortedByVisibility || outcome.abortedByTransportChange) {
        return false;
      }
      if (!outcome.uploaded) {
        allEligibleUploaded = false;
      }
    }
    return allEligibleUploaded;
  }

  Future<bool> _publishConfirmedCloudHashesToStore({
    required String spaceId,
    required String albumId,
    required PhotoItem photo,
    required CoupleSyncTransport transport,
    required String thumbBlobHash,
    required String originalBlobHash,
    required int thumbBlobEpoch,
    required int originalBlobEpoch,
    required List<String> replacesThumbBlobHashes,
    required List<String> replacesOriginalBlobHashes,
  }) async {
    if (!_isPhotoTransferStillAuthorized(
      spaceId: spaceId,
      albumId: albumId,
      photoId: photo.id,
      transport: transport,
    )) {
      return false;
    }
    final activePhoto = _findActiveLocalPhoto(
      albumId: albumId,
      photoId: photo.id,
    );
    if (activePhoto == null) return false;
    final canonicalId = _canonicalPhotoIdForMedia(activePhoto.id);
    final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
    final effectiveSha = (activePhoto.sha256?.trim().isNotEmpty == true)
        ? activePhoto.sha256!.trim()
        : (existingRecord?.sha256 ?? '');

    await coupleSpaceStore.addPhoto(
      photoId: existingRecord?.photoId ?? activePhoto.id,
      albumId: albumId,
      sha256: effectiveSha,
      caption: activePhoto.caption,
      location: activePhoto.location,
      dateLabel: activePhoto.dateLabel,
      timeLabel: _sourcePhotoTimeLabel(activePhoto),
      weatherTag: activePhoto.weatherTag,
      orderKey: existingRecord?.orderKey,
      takenAtMs: activePhoto.effectiveTakenAtMs,
      thumbBlobHash: thumbBlobHash,
      originalBlobHash: originalBlobHash,
      thumbBlobEpoch: thumbBlobEpoch,
      originalBlobEpoch: originalBlobEpoch,
      replacesThumbBlobHashes: replacesThumbBlobHashes,
      replacesOriginalBlobHashes: replacesOriginalBlobHashes,
      fileSizeBytes: activePhoto.fileSizeBytes ?? 0,
      layerOverride: SpaceIsolationLayer.shared,
    );
    return true;
  }

  /// R3：将远端证实缺失（404 / `not_found`）的旧版盲写媒体哈希登记为失效并排入 `pending` 替换队列。
  ///
  /// 仅当本机仍持有该共享照片的可用本地源图且通过共享可见性校验时登记成功；
  /// 后续经 [retryPendingPhotoMediaUploads] 重新加密上传并附带 `epoch >= 1` 与 `replaces*BlobHashes` 广播替换。
  bool markPublishedPhotoBlobHashFailed({
    required String photoId,
    required SyncBlobTier tier,
    required String failedHash,
    String? albumId,
  }) {
    if (_disposed || !coupleSpaceStore.isPaired) return false;
    if (tier != SyncBlobTier.thumbnail && tier != SyncBlobTier.original) {
      return false;
    }
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final cleanFailed = failedHash.trim().toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(cleanFailed)) return false;

    final canonicalId = _canonicalPhotoIdForMedia(photoId);
    if (canonicalId.isEmpty || _isUnsafeText(canonicalId)) return false;
    final record = coupleSpaceStore.mergeEngine.photos[canonicalId];

    String resolvedAlbumId = albumId?.trim() ?? '';
    if (resolvedAlbumId.isEmpty) {
      resolvedAlbumId = record?.albumId.trim() ?? '';
    }
    PhotoItem? localPhoto;
    if (resolvedAlbumId.isNotEmpty) {
      localPhoto = _findActiveLocalPhoto(
        albumId: resolvedAlbumId,
        photoId: canonicalId,
      );
    }
    if (localPhoto == null) {
      for (final album in libraryStore.albums) {
        if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        final found = _findActiveLocalPhoto(
          albumId: album.albumId,
          photoId: canonicalId,
        );
        if (found != null) {
          localPhoto = found;
          resolvedAlbumId = album.albumId;
          break;
        }
      }
    }
    if (localPhoto == null || resolvedAlbumId.isEmpty) return false;
    final sourcePath = localPhoto.assetPath.trim();
    if (sourcePath.isEmpty ||
        sourcePath.startsWith(PhotoImageProviders.syncBlobScheme) ||
        !_isSafePhotoForSync(localPhoto)) {
      return false;
    }
    if (layerForAlbum(resolvedAlbumId) != SpaceIsolationLayer.shared) {
      return false;
    }
    final albumMeta = coupleSpaceStore.mergeEngine.albums[resolvedAlbumId];
    if (albumMeta != null &&
        (albumMeta.layer == SpaceIsolationLayer.personal ||
            albumMeta.isSealedSurprise)) {
      return false;
    }
    if (record != null &&
        (record.isTrashed || record.layer != SpaceIsolationLayer.shared)) {
      return false;
    }

    final key = _photoMediaUploadKey(spaceId, canonicalId, tier);
    _removePendingEncryptedPhotoBlob(key);
    _photoMediaUploads[key] = _PhotoTierUploadState(
      spaceId: spaceId,
      photoId: canonicalId,
      albumId: resolvedAlbumId,
      tier: tier,
      status: _PhotoTierUploadState.statusPending,
      transportKind: coupleSpaceStore.activeTransport?.kind.storageValue ?? '',
      repositoryId: coupleSpaceStore.activeSyncRepositoryId ?? '',
      confirmedHash: '',
      pendingCipherHash: '',
      failedPublishedHash: cleanFailed,
      updatedAtMs: coupleSpaceStore.currentNowMs(),
    );
    coupleSpaceStore.requestPersist();
    return true;
  }

  static bool _isExplicitBlobNotFoundError(String? errorCode) {
    final code = errorCode?.trim().toLowerCase() ?? '';
    if (code.isEmpty) return false;
    return code == 'not_found' ||
        code == 'blob_not_found' ||
        code == 'http_404' ||
        code == 'r2_get_404' ||
        code == '404' ||
        code == 'no_such_key' ||
        code.contains('not_found') ||
        code.endsWith('_404');
  }

  /// R3：防重入的照片媒体断点续传与缺失 tier 补传调度器。
  ///
  /// 扫描全部 `pending` 条目及（当 [scanMissingShared] 为 `true` 时）共享相册缺失的
  /// `thumbnail` / `original`（`wifiFullMirror` 下），每条发送前均执行 [_isPhotoTransferStillAuthorized]；
  /// Cloud 通道成功上传后原子回写 `coupleSpaceStore.addPhoto`（含递增 `epoch` 与 `replaces*BlobHashes`）。
  void _scheduleMediaRetry() {
    if (_disposed ||
        _mediaRetryTimer != null ||
        _mediaRetryAttempts >= _maxMediaRetryAttempts ||
        !_isTransportReadyForMediaUpload(coupleSpaceStore.activeTransport)) {
      return;
    }
    final transport = coupleSpaceStore.activeTransport;
    final spaceId = coupleSpaceStore.space.spaceId;
    final delay = Duration(seconds: 1 << _mediaRetryAttempts);
    _mediaRetryAttempts++;
    _mediaRetryTimer = Timer(delay, () {
      _mediaRetryTimer = null;
      if (_disposed ||
          !_isCurrentSpace(spaceId) ||
          !identical(transport, coupleSpaceStore.activeTransport) ||
          !_isTransportReadyForMediaUpload(transport)) {
        return;
      }
      unawaited(retryPendingPhotoMediaUploads(scanMissingShared: true));
      unawaited(_backfillPendingSharedVoiceBlobs());
    });
  }

  Future<void> retryPendingPhotoMediaUploads({bool scanMissingShared = true}) {
    if (_disposed || !coupleSpaceStore.isPaired) {
      return Future<void>.value();
    }
    final existing = _photoMediaRetryInFlight;
    if (existing != null) {
      _photoMediaRetryQueued = true;
      if (scanMissingShared) {
        _photoMediaRetryQueuedScanMissing = true;
      }
      return existing;
    }

    final future = _runRetryPendingPhotoMediaUploadsLoop(
      initialScanMissingShared: scanMissingShared,
    );
    _photoMediaRetryInFlight = future;
    return future.whenComplete(() {
      if (identical(_photoMediaRetryInFlight, future)) {
        _photoMediaRetryInFlight = null;
      }
    });
  }

  Future<void> _runRetryPendingPhotoMediaUploadsLoop({
    required bool initialScanMissingShared,
  }) async {
    var scanMissing = initialScanMissingShared;
    var passCount = 0;
    const maxPasses = 4;
    while (!_disposed && passCount < maxPasses) {
      passCount += 1;
      _photoMediaRetryQueued = false;
      _photoMediaRetryQueuedScanMissing = false;
      final transport = coupleSpaceStore.activeTransport;
      final repositoryId = coupleSpaceStore.activeSyncRepositoryId;
      final madeProgress = await _runRetryPendingPhotoMediaUploadsOnce(
        scanMissingShared: scanMissing,
      );
      final repositoryChanged =
          !identical(transport, coupleSpaceStore.activeTransport) ||
          repositoryId != coupleSpaceStore.activeSyncRepositoryId;
      // A replacement repository gets its queued scan even if the old
      // session stopped without progress. Failures on the same connection
      // remain subject to the normal delayed retry.
      if ((!madeProgress && !repositoryChanged) ||
          !_photoMediaRetryQueued ||
          _disposed) {
        break;
      }
      scanMissing = _photoMediaRetryQueuedScanMissing;
    }
  }

  Future<bool> _runRetryPendingPhotoMediaUploadsOnce({
    required bool scanMissingShared,
  }) async {
    if (_disposed || !coupleSpaceStore.isPaired) return false;
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final transport = coupleSpaceStore.activeTransport;
    if (!_isTransportReadyForMediaUpload(transport)) return false;
    final activeTransport = transport!;
    final policy = coupleSpaceStore.space.bandwidthPolicy;
    final eligibleTiers = _eligiblePhotoMediaTiersForPolicy(policy);
    if (eligibleTiers.isEmpty) return false;
    final transportKind = activeTransport.kind.storageValue;
    final isCloud = activeTransport.kind == SyncTransportKind.cloud;
    var madeProgress = false;

    // 1. 收集待处理的 (albumId, photoId, tier) 队列，并立即清理已失权的 pending 条目。
    final workByPhoto =
        <
          String,
          ({String albumId, PhotoItem photo, Set<SyncBlobTier> tiers})
        >{};

    final pendingSnapshot = _photoMediaUploads.values
        .where((s) => s.spaceId == spaceId && s.isPending)
        .toList(growable: false);
    for (final state in pendingSnapshot) {
      if (!_isPhotoTransferStillAuthorized(
        spaceId: spaceId,
        albumId: state.albumId,
        photoId: state.photoId,
        transport: activeTransport,
      )) {
        continue;
      }
      if (!eligibleTiers.contains(state.tier)) continue;
      final activePhoto = _findActiveLocalPhoto(
        albumId: state.albumId,
        photoId: state.photoId,
      );
      if (activePhoto == null) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: spaceId,
          photoId: state.photoId,
        );
        continue;
      }
      final canonicalId = _canonicalPhotoIdForMedia(activePhoto.id);
      final bucket = workByPhoto.putIfAbsent(
        canonicalId,
        () => (
          albumId: state.albumId,
          photo: activePhoto,
          tiers: <SyncBlobTier>{},
        ),
      );
      bucket.tiers.add(state.tier);
    }

    if (scanMissingShared) {
      for (final album in libraryStore.albums) {
        if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        for (final photo in album.photos) {
          if (!_isSafePhotoForSync(photo)) continue;
          final cleanPath = photo.assetPath.trim();
          if (cleanPath.isEmpty ||
              cleanPath.startsWith(PhotoImageProviders.syncBlobScheme)) {
            continue;
          }
          if (!_isPhotoTransferStillAuthorized(
            spaceId: spaceId,
            albumId: album.albumId,
            photoId: photo.id,
            transport: activeTransport,
          )) {
            continue;
          }
          final canonicalId = _canonicalPhotoIdForMedia(photo.id);
          final logicalKey = _thumbBlobTrackingKey(
            photo.sha256 ?? '',
            photo.id,
          );
          for (final tier in eligibleTiers) {
            if (_isTierConfirmedUploaded(
              spaceId: spaceId,
              photoId: canonicalId,
              tier: tier,
              transportKind: transportKind,
              expectedLogicalKey: logicalKey,
            )) {
              continue;
            }
            final bucket = workByPhoto.putIfAbsent(
              canonicalId,
              () => (
                albumId: album.albumId,
                photo: photo,
                tiers: <SyncBlobTier>{},
              ),
            );
            bucket.tiers.add(tier);
          }
        }
      }
    }

    if (workByPhoto.isEmpty) return false;

    final sortedPhotoIds = workByPhoto.keys.toList()..sort();
    for (final canonicalId in sortedPhotoIds) {
      if (!_isCurrentSpace(spaceId) ||
          !identical(activeTransport, coupleSpaceStore.activeTransport)) {
        return madeProgress;
      }
      final item = workByPhoto[canonicalId]!;
      if (!_isPhotoTransferStillAuthorized(
        spaceId: spaceId,
        albumId: item.albumId,
        photoId: item.photo.id,
        transport: activeTransport,
      )) {
        continue;
      }

      final activePhoto = _findActiveLocalPhoto(
        albumId: item.albumId,
        photoId: item.photo.id,
      );
      if (activePhoto == null) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: spaceId,
          photoId: item.photo.id,
        );
        continue;
      }

      final existingRecord = coupleSpaceStore.mergeEngine.photos[canonicalId];
      final effectiveSha = (activePhoto.sha256?.trim().isNotEmpty == true)
          ? activePhoto.sha256!.trim()
          : (existingRecord?.sha256.trim() ?? '');
      final logicalBlobKey = _thumbBlobTrackingKey(
        effectiveSha,
        activePhoto.id,
      );
      if (logicalBlobKey.isEmpty) continue;

      final orderedTiers = <SyncBlobTier>[
        if (item.tiers.contains(SyncBlobTier.thumbnail)) SyncBlobTier.thumbnail,
        if (item.tiers.contains(SyncBlobTier.original)) SyncBlobTier.original,
      ];

      for (final tier in orderedTiers) {
        if (!_isCurrentSpace(spaceId) ||
            !identical(activeTransport, coupleSpaceStore.activeTransport)) {
          return madeProgress;
        }
        final res = await _uploadSinglePhotoTierBlob(
          spaceId: spaceId,
          albumId: item.albumId,
          photo: activePhoto,
          logicalBlobKey: logicalBlobKey,
          tier: tier,
          transport: activeTransport,
        );
        if (res.abortedByVisibility) {
          break;
        }
        if (res.abortedByTransportChange) {
          return madeProgress;
        }
        if (res.uploaded && res.newlyUploaded) {
          madeProgress = true;
        }
        if (isCloud && res.uploaded && res.confirmedHash.isNotEmpty) {
          final preserved = _preserveExistingHealthyCloudHashes(canonicalId);
          final nextThumbHash = tier == SyncBlobTier.thumbnail
              ? res.confirmedHash
              : preserved.thumbBlobHash;
          final nextOrigHash = tier == SyncBlobTier.original
              ? res.confirmedHash
              : preserved.originalBlobHash;
          final nextThumbEpoch = tier == SyncBlobTier.thumbnail
              ? math.max(1, preserved.thumbBlobEpoch + 1)
              : preserved.thumbBlobEpoch;
          final nextOrigEpoch = tier == SyncBlobTier.original
              ? math.max(1, preserved.originalBlobEpoch + 1)
              : preserved.originalBlobEpoch;
          final replacesThumb = <String>{
            ...coupleSpaceStore.mergeEngine.invalidatedThumbBlobHashesFor(
              canonicalId,
            ),
            if (tier == SyncBlobTier.thumbnail &&
                res.failedPublishedHash.isNotEmpty &&
                res.failedPublishedHash != res.confirmedHash)
              res.failedPublishedHash,
          }..remove(nextThumbHash);
          final replacesOrig = <String>{
            ...coupleSpaceStore.mergeEngine.invalidatedOriginalBlobHashesFor(
              canonicalId,
            ),
            if (tier == SyncBlobTier.original &&
                res.failedPublishedHash.isNotEmpty &&
                res.failedPublishedHash != res.confirmedHash)
              res.failedPublishedHash,
          }..remove(nextOrigHash);

          await _publishConfirmedCloudHashesToStore(
            spaceId: spaceId,
            albumId: item.albumId,
            photo: activePhoto,
            transport: activeTransport,
            thumbBlobHash: nextThumbHash,
            originalBlobHash: nextOrigHash,
            thumbBlobEpoch: nextThumbEpoch,
            originalBlobEpoch: nextOrigEpoch,
            replacesThumbBlobHashes: replacesThumb.toList(growable: false),
            replacesOriginalBlobHashes: replacesOrig.toList(growable: false),
          );
        }
      }
    }
    return madeProgress;
  }

  SyncPhotoRecord? _findSyncedRecordByBlobKey(String cleanKey) {
    final normalized = cleanKey.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final record in coupleSpaceStore.mergeEngine.photos.values) {
      if (record.sha256.trim().toLowerCase() == normalized ||
          record.photoId.trim().toLowerCase() == normalized ||
          record.thumbBlobHash.trim().toLowerCase() == normalized ||
          record.originalBlobHash.trim().toLowerCase() == normalized) {
        return record;
      }
    }
    return null;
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

  /// V11.1 / R3：确保远端同步照片的缩略图/原图 Blob 解密落盘，并注册给 `PhotoImageProviders` 即刻显示。
  /// 当下载命中明确 `not_found`/404 且本机持有可用源图时，自动标记该失效哈希并触发重传替换自愈。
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

    // A cached original can render a thumbnail offline without another download.
    for (final cacheTier in <SyncBlobTier>[
      tier,
      if (tier == SyncBlobTier.thumbnail) SyncBlobTier.original,
    ]) {
      try {
        final resolved = await coupleSpaceStore.syncChannel
            .invokeMapMethod<Object?, Object?>(
              'resolveSyncBlobPath',
              <String, Object?>{
                'blobHash': cleanKey,
                'tier': _nativeWireTier(cacheTier),
              },
            );
        if ((resolved?['exists'] as bool?) == true) {
          final path = (resolved?['path'] as String?)?.trim() ?? '';
          if (path.isNotEmpty) {
            PhotoImageProviders.registerSyncBlobFile(
              cleanKey,
              path,
              isOriginal: cacheTier == SyncBlobTier.original,
            );
            libraryStore.notifySyncedMediaUpdated();
            return path;
          }
        }
      } catch (_) {}
    }

    // 2. 通过活跃同步通道拉取加密 Blob -> 解密 -> 写盘
    if (!coupleSpaceStore.isPaired ||
        coupleSpaceStore.activeTransport == null) {
      return null;
    }
    final remoteBlobHash = _resolveRemoteDownloadBlobHash(cleanKey, tier);
    final res = await coupleSpaceStore.downloadEncryptedBlob(
      blobHash: remoteBlobHash,
      tier: tier,
    );
    if (!res.ok ||
        res.encryptedBytes == null ||
        res.encryptedBytes!.length < 28) {
      if (!res.ok &&
          _isExplicitBlobNotFoundError(res.errorCode) &&
          (tier == SyncBlobTier.thumbnail || tier == SyncBlobTier.original) &&
          LanAddressGuard.isValidBlobHash(remoteBlobHash)) {
        final record = _findSyncedRecordByBlobKey(cleanKey);
        if (record != null) {
          final spaceId = coupleSpaceStore.space.spaceId.trim();
          final healKey =
              '$spaceId|${record.photoId}|${tier.nativeWireTier}|$remoteBlobHash';
          if (spaceId.isNotEmpty && _autoHealRequestedHashes.add(healKey)) {
            final marked = markPublishedPhotoBlobHashFailed(
              photoId: record.photoId,
              tier: tier,
              failedHash: remoteBlobHash,
              albumId: record.albumId,
            );
            if (marked) {
              unawaited(
                retryPendingPhotoMediaUploads(scanMissingShared: false),
              );
            }
          }
        }
      }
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
          .invokeMapMethod<Object?, Object?>('writeSyncBlob', <String, Object?>{
            'spaceId': coupleSpaceStore.space.spaceId,
            'blobHash': cleanKey,
            'tier': _nativeWireTier(tier),
            'contentSha256': contentSha256,
            'bytes': plain,
          });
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
            (res.didMutateState ||
                !coupleSpaceStore.isPaired ||
                !existsInEngine)) {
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
    if (layer != SpaceIsolationLayer.shared) {
      _purgePendingPhotoMediaForAlbum(albumId);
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
      final spaceId = coupleSpaceStore.space.spaceId;
      final album = libraryStore.albumById(albumId);
      if (album != null) {
        for (final photo in album.photos) {
          if (!_isSafePhotoForSync(photo)) continue;
          final effectiveSha = (photo.sha256 ?? '').trim();
          final canonicalId = coupleSpaceStore.mergeEngine
              .resolveCanonicalPhotoId(photo.id);
          final isCloud =
              coupleSpaceStore.activeTransport?.kind == SyncTransportKind.cloud;
          final blobKey = _thumbBlobTrackingKey(effectiveSha, photo.id);
          if (isCloud) {
            final cloudOutcome = await _uploadConfirmedCloudBlobsForPhoto(
              photo,
              blobKey,
              spaceId: spaceId,
              albumId: albumId,
            );
            if (!_isCurrentSpace(spaceId) ||
                cloudOutcome.abortedByPolicyOrVisibility) {
              continue;
            }
            if (!coupleSpaceStore.mergeEngine.photos.containsKey(canonicalId) ||
                cloudOutcome.hasConfirmedHashUpdate) {
              await coupleSpaceStore.addPhoto(
                photoId: photo.id,
                albumId: albumId,
                sha256: effectiveSha,
                caption: photo.caption,
                location: photo.location,
                dateLabel: photo.dateLabel,
                timeLabel: _sourcePhotoTimeLabel(photo),
                weatherTag: photo.weatherTag,
                takenAtMs: photo.effectiveTakenAtMs,
                thumbBlobHash: cloudOutcome.thumbBlobHash,
                originalBlobHash: cloudOutcome.originalBlobHash,
                thumbBlobEpoch: cloudOutcome.thumbBlobEpoch,
                originalBlobEpoch: cloudOutcome.originalBlobEpoch,
                replacesThumbBlobHashes: cloudOutcome.replacesThumbBlobHashes,
                replacesOriginalBlobHashes:
                    cloudOutcome.replacesOriginalBlobHashes,
                fileSizeBytes: photo.fileSizeBytes ?? 0,
                layerOverride: SpaceIsolationLayer.shared,
              );
            }
          } else {
            if (!coupleSpaceStore.mergeEngine.photos.containsKey(canonicalId)) {
              await coupleSpaceStore.addPhoto(
                photoId: photo.id,
                albumId: albumId,
                sha256: effectiveSha,
                caption: photo.caption,
                location: photo.location,
                dateLabel: photo.dateLabel,
                timeLabel: _sourcePhotoTimeLabel(photo),
                weatherTag: photo.weatherTag,
                takenAtMs: photo.effectiveTakenAtMs,
                fileSizeBytes: photo.fileSizeBytes ?? 0,
                layerOverride: SpaceIsolationLayer.shared,
              );
            }
            if (coupleSpaceStore.activeTransport == null) {
              _registerPendingPhotoMediaTiersIfEligible(
                spaceId: spaceId,
                albumId: albumId,
                photo: photo,
              );
            }
          }
          _scheduleBackgroundSha256BackfillAndUpload(
            albumId: albumId,
            photo: photo,
            layer: SpaceIsolationLayer.shared,
            allowMediaUpload: !isCloud,
          );
        }
      }
    }
    return res.didMutateState ||
        coupleSpaceStore.mergeEngine.albums[albumId]?.isSurpriseRevealed ==
            true;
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
    _purgePendingPhotoMediaForAlbum(albumId);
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
        final blobKey = _thumbBlobTrackingKey(effectiveSha, photo.id);
        final isCloud =
            coupleSpaceStore.activeTransport?.kind == SyncTransportKind.cloud;
        final cloudOutcome =
            (targetLayer == SpaceIsolationLayer.shared && isCloud)
            ? await _uploadConfirmedCloudBlobsForPhoto(
                photo,
                blobKey,
                spaceId: spaceId,
                albumId: targetAlbumId,
              )
            : _preserveExistingHealthyCloudHashes(
                _canonicalPhotoIdForMedia(photo.id),
              );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(targetAlbumId) != targetLayer ||
            cloudOutcome.abortedByPolicyOrVisibility) {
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
          timeLabel: _sourcePhotoTimeLabel(photo),
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          thumbBlobHash: cloudOutcome.thumbBlobHash,
          originalBlobHash: cloudOutcome.originalBlobHash,
          thumbBlobEpoch: cloudOutcome.thumbBlobEpoch,
          originalBlobEpoch: cloudOutcome.originalBlobEpoch,
          replacesThumbBlobHashes: cloudOutcome.replacesThumbBlobHashes,
          replacesOriginalBlobHashes: cloudOutcome.replacesOriginalBlobHashes,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: targetLayer,
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(targetAlbumId) != targetLayer) {
          return;
        }
        if (targetLayer == SpaceIsolationLayer.shared &&
            coupleSpaceStore.activeTransport == null) {
          _registerPendingPhotoMediaTiersIfEligible(
            spaceId: spaceId,
            albumId: targetAlbumId,
            photo: photo,
          );
        }
        _scheduleBackgroundSha256BackfillAndUpload(
          albumId: targetAlbumId,
          photo: photo,
          layer: targetLayer,
          allowMediaUpload:
              coupleSpaceStore.activeTransport?.kind != SyncTransportKind.cloud,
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
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(album.albumId) != layer) {
          return;
        }
        if (!_isSafePhotoForSync(photo)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        final effectiveSha = (photo.sha256 ?? '').trim();
        final blobKey = _thumbBlobTrackingKey(effectiveSha, photo.id);
        final isCloud =
            coupleSpaceStore.activeTransport?.kind == SyncTransportKind.cloud;
        final cloudOutcome = (layer == SpaceIsolationLayer.shared && isCloud)
            ? await _uploadConfirmedCloudBlobsForPhoto(
                photo,
                blobKey,
                spaceId: spaceId,
                albumId: album.albumId,
              )
            : _preserveExistingHealthyCloudHashes(
                _canonicalPhotoIdForMedia(photo.id),
              );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(album.albumId) != layer ||
            cloudOutcome.abortedByPolicyOrVisibility) {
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
          timeLabel: _sourcePhotoTimeLabel(photo),
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          thumbBlobHash: cloudOutcome.thumbBlobHash,
          originalBlobHash: cloudOutcome.originalBlobHash,
          thumbBlobEpoch: cloudOutcome.thumbBlobEpoch,
          originalBlobEpoch: cloudOutcome.originalBlobEpoch,
          replacesThumbBlobHashes: cloudOutcome.replacesThumbBlobHashes,
          replacesOriginalBlobHashes: cloudOutcome.replacesOriginalBlobHashes,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: layer,
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(album.albumId) != layer) {
          return;
        }
        if (layer == SpaceIsolationLayer.shared &&
            coupleSpaceStore.activeTransport == null) {
          _registerPendingPhotoMediaTiersIfEligible(
            spaceId: spaceId,
            albumId: album.albumId,
            photo: photo,
          );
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
        final blobKey = _thumbBlobTrackingKey(effectiveSha, photo.id);
        final isCloud =
            coupleSpaceStore.activeTransport?.kind == SyncTransportKind.cloud;
        final cloudOutcome = (layer == SpaceIsolationLayer.shared && isCloud)
            ? await _uploadConfirmedCloudBlobsForPhoto(
                photo,
                blobKey,
                spaceId: spaceId,
                albumId: event.albumId,
              )
            : _preserveExistingHealthyCloudHashes(
                _canonicalPhotoIdForMedia(photo.id),
              );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(event.albumId) != layer ||
            cloudOutcome.abortedByPolicyOrVisibility) {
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
          timeLabel: _sourcePhotoTimeLabel(photo),
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          thumbBlobHash: cloudOutcome.thumbBlobHash,
          originalBlobHash: cloudOutcome.originalBlobHash,
          thumbBlobEpoch: cloudOutcome.thumbBlobEpoch,
          originalBlobEpoch: cloudOutcome.originalBlobEpoch,
          replacesThumbBlobHashes: cloudOutcome.replacesThumbBlobHashes,
          replacesOriginalBlobHashes: cloudOutcome.replacesOriginalBlobHashes,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: layer,
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(event.albumId) != layer) {
          return;
        }
        if (layer == SpaceIsolationLayer.shared &&
            coupleSpaceStore.activeTransport == null) {
          _registerPendingPhotoMediaTiersIfEligible(
            spaceId: spaceId,
            albumId: event.albumId,
            photo: photo,
          );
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
      'timeLabel',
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
          if (!_isCurrentSpace(spaceId) ||
              !_isAlbumDeliverable(event.albumId)) {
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
      }
    });
  }

  void _handleLocalPhotosTrashed(LocalLibraryMutationEvent event) {
    if (_isUnsafeText(event.albumId) || event.photoIds.isEmpty) return;
    final curSpaceId = coupleSpaceStore.space.spaceId.trim();
    if (curSpaceId.isNotEmpty) {
      for (final pid in event.photoIds) {
        _purgePendingPhotoMediaForPhoto(spaceId: curSpaceId, photoId: pid);
      }
    }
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
      final affectedPhotoIds = <String>{};
      for (final op in remoteOps) {
        _replaySingleRemoteOp(op, albumsNeedingReorder, affectedPhotoIds);
      }
      final sortedPhotoIds = affectedPhotoIds.toList()..sort();
      for (final canonicalId in sortedPhotoIds) {
        _reconcileSyncedPhotoState(canonicalId, albumsNeedingReorder);
      }
      _applySyncedAlbumReorders(albumsNeedingReorder);
    } finally {
      _applyingRemoteDepth -= 1;
    }
    if (!_disposed &&
        pendingPhotoMediaUploadCount > 0 &&
        _isTransportReadyForMediaUpload(coupleSpaceStore.activeTransport)) {
      unawaited(retryPendingPhotoMediaUploads(scanMissingShared: false));
    }
  }

  /// R8：远端过滤检查点合入合并引擎后的增量物化入口。
  ///
  /// 复用 R1 确定性单源物化 [_reconcileSyncedPhotoState] 统一处理活跃照与回收站墓碑，
  /// 并幂等同步共享相册、微语/日记/语音/莫兰迪高亮、双心收藏、100 事、火漆胶囊与纪念日。
  Future<void> _onRemoteFilteredCheckpointMerged(
    FilteredSnapshotMergeResult diff,
  ) async {
    final hasAnyAffected =
        diff.didMutate ||
        diff.affectedAlbumIds.isNotEmpty ||
        diff.affectedPhotoIds.isNotEmpty ||
        diff.affectedDiaryIds.isNotEmpty ||
        diff.affectedHeartPhotoIds.isNotEmpty ||
        diff.affectedBucketIds.isNotEmpty ||
        diff.affectedCapsuleIds.isNotEmpty ||
        diff.anniversariesUpdated;
    if (_disposed || !hasAnyAffected) return;

    var bridgeStateDirty = false;
    final photoIdsToReconcile = <String>{};
    final albumsNeedingReorder = <String>{};
    final bucketIdsToMaterialize = <String>[];
    final capsuleIdsToMaterialize = <String>[];

    _applyingRemoteDepth += 1;
    try {
      // 1. 共享相册元信息（仅放行 shared 且非未揭晓惊喜）
      final sortedAlbumIds = diff.affectedAlbumIds.toList()..sort();
      for (final albumId in sortedAlbumIds) {
        if (albumId.trim().isEmpty || _isUnsafeText(albumId)) {
          if (albumId.trim().isNotEmpty) _blockedVaultMutationCount += 1;
          continue;
        }
        final meta = coupleSpaceStore.mergeEngine.albums[albumId];
        if (meta == null) continue;
        if (meta.layer != SpaceIsolationLayer.shared || meta.isSealedSurprise) {
          continue;
        }
        if (_albumLayers[meta.albumId] != meta.layer) {
          _albumLayers[meta.albumId] = meta.layer;
          bridgeStateDirty = true;
        }
        libraryStore.applySyncedAlbumMutation(
          SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.upsertAlbum,
            albumId: meta.albumId,
            albumTitle: meta.title,
          ),
        );
        for (final rec in coupleSpaceStore.mergeEngine.photos.values) {
          if (rec.albumId == meta.albumId) {
            photoIdsToReconcile.add(rec.photoId);
          }
        }
      }

      // 2. 照片与共同回收站墓碑（经 R1 合并终态统一物化，活跃照进相册、已删进回收站且绝不复活）
      for (final rawId in diff.affectedPhotoIds) {
        final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          rawId,
        );
        if (canonical.isNotEmpty) {
          photoIdsToReconcile.add(canonical);
        }
      }
      final sortedPhotoIds = photoIdsToReconcile.toList()..sort();
      final myMemberId = coupleSpaceStore.myMemberId;
      for (final canonicalId in sortedPhotoIds) {
        final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
        if (record != null && record.hiddenByMemberIds.contains(myMemberId)) {
          if (_hiddenForMePhotoIds.add(record.photoId)) {
            bridgeStateDirty = true;
          }
          for (final alias in record.aliasPhotoIds) {
            if (_hiddenForMePhotoIds.add(alias)) {
              bridgeStateDirty = true;
            }
          }
        }
        _reconcileSyncedPhotoState(canonicalId, albumsNeedingReorder);
      }
      _applySyncedAlbumReorders(albumsNeedingReorder);

      // 3. 微语 / 交换日记 / 语音留声 / 莫兰迪选字高亮
      if (interactionStore != null && diff.affectedDiaryIds.isNotEmpty) {
        final sortedDiaryIds = diff.affectedDiaryIds.toList()..sort();
        for (final entryId in sortedDiaryIds) {
          final entry = coupleSpaceStore.mergeEngine.diaryEntryById(entryId);
          if (entry == null) continue;
          if (_materializeRemoteDiaryEntry(entry)) {
            bridgeStateDirty = true;
          }
        }
      }

      // 4. 双心收藏态同步至本地 MemoryInteractionStore
      if (interactionStore != null && diff.affectedHeartPhotoIds.isNotEmpty) {
        final sortedHeartIds = diff.affectedHeartPhotoIds.toList()..sort();
        for (final rawId in sortedHeartIds) {
          final canonicalId = coupleSpaceStore.mergeEngine
              .resolveCanonicalPhotoId(rawId);
          if (canonicalId.isEmpty || _isUnsafeText(canonicalId)) continue;
          final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
          if (record != null && record.layer != SpaceIsolationLayer.shared) {
            continue;
          }
          final mineLiked = coupleSpaceStore.mergeEngine
              .likedMemberIdsFor(canonicalId)
              .contains(myMemberId);
          interactionStore!.setFavorite(canonicalId, mineLiked);
        }
      }

      // 5. 纪念日与主纪念日快照
      if (diff.anniversariesUpdated) {
        _materializeRemoteAnniversaries(
          rawAnniversaries: coupleSpaceStore.mergeEngine.anniversariesSnapshot,
          primaryAnniversaryDate:
              coupleSpaceStore.mergeEngine.primaryAnniversaryDateSnapshot,
        );
      }

      if (ritualsStore != null) {
        bucketIdsToMaterialize.addAll(diff.affectedBucketIds.toList()..sort());
        capsuleIdsToMaterialize.addAll(
          diff.affectedCapsuleIds.toList()..sort(),
        );
      }
    } finally {
      _applyingRemoteDepth -= 1;
    }

    if (bridgeStateDirty && !_disposed) {
      coupleSpaceStore.requestPersist();
    }

    // 6. 100 件恋爱小事与火漆时间胶囊（RitualsStore 异步持久化）
    if (!_disposed && ritualsStore != null) {
      for (final itemId in bucketIdsToMaterialize) {
        if (_disposed) break;
        await _materializeRemoteBucketRecord(itemId);
      }
      for (final capsuleId in capsuleIdsToMaterialize) {
        if (_disposed) break;
        await _materializeRemoteCapsuleNotice(capsuleId);
      }
    }

    // 7. 安全刷新图库持久化（非阻塞阻断，存储冻结或无盘测试环境安全降级）
    if (!_disposed && !libraryStore.isStorageFrozen) {
      try {
        await libraryStore.flushChanges();
      } catch (_) {}
    }

    if (!_disposed &&
        pendingPhotoMediaUploadCount > 0 &&
        _isTransportReadyForMediaUpload(coupleSpaceStore.activeTransport)) {
      unawaited(retryPendingPhotoMediaUploads(scanMissingShared: false));
    }
  }

  void _applySyncedAlbumReorders(Set<String> albumsNeedingReorder) {
    if (albumsNeedingReorder.isEmpty) return;
    final sortedAlbumIds = albumsNeedingReorder.toList()..sort();
    for (final albumId in sortedAlbumIds) {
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
  }

  PhotoItem? _findExistingLocalPhotoAnywhere({
    required String albumId,
    required Set<String> candidateIds,
    required String normalizedSha256,
  }) {
    PhotoItem? fallbackRemote;
    bool matchesPhoto(PhotoItem p, String photoAlbumId) {
      if (candidateIds.contains(p.id)) return true;
      if (normalizedSha256.isNotEmpty &&
          albumId.isNotEmpty &&
          photoAlbumId == albumId &&
          (p.sha256?.trim().toLowerCase() ?? '') == normalizedSha256) {
        return true;
      }
      return false;
    }

    // 优先检查目标相册活跃照片
    final targetAlbum = albumId.isNotEmpty
        ? libraryStore.albumById(albumId)
        : null;
    if (targetAlbum != null) {
      for (final p in targetAlbum.photos) {
        if (!matchesPhoto(p, targetAlbum.albumId)) continue;
        if (!p.assetPath.trim().startsWith(
              PhotoImageProviders.syncBlobScheme,
            ) &&
            !_isVaultPath(p.assetPath)) {
          return p;
        }
        fallbackRemote ??= p;
      }
    }

    // 再扫描全部相册活跃照片
    for (final album in libraryStore.albums) {
      if (album.albumId == albumId) continue;
      for (final p in album.photos) {
        if (!matchesPhoto(p, album.albumId)) continue;
        if (!p.assetPath.trim().startsWith(
              PhotoImageProviders.syncBlobScheme,
            ) &&
            !_isVaultPath(p.assetPath)) {
          return p;
        }
        fallbackRemote ??= p;
      }
    }

    // 最后检查本地回收站照片（保留已知本地原图路径）
    for (final item in libraryStore.trashItems) {
      if (item.kind != TrashItemKind.photo || item.photo == null) continue;
      final p = item.photo!;
      if (!matchesPhoto(p, item.originalAlbumId.trim())) continue;
      if (!p.assetPath.trim().startsWith(PhotoImageProviders.syncBlobScheme) &&
          !_isVaultPath(p.assetPath)) {
        return p;
      }
      fallbackRemote ??= p;
    }

    return fallbackRemote;
  }

  /// R1：确定性单源照片终态物化器。
  ///
  /// 以 `coupleSpaceStore.mergeEngine` 合并后的最终状态作为唯一权威源：
  /// - `record.isTrashed == true`：确保活跃相册 0 份、回收站恰好 1 份可恢复条目并保留权威 `deletedAtMs`，不触发下载；
  /// - `record.isTrashed == false`：回收站有旧条目时一次性 `restoreTrashedPhoto` 恢复 1 份并清旧 trash，
  ///   否则 `upsertPhoto` + 字段终态对齐并按需触发展示图下载。
  void _reconcileSyncedPhotoState(
    String canonicalId,
    Set<String> albumsNeedingReorder,
  ) {
    final resolvedId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      canonicalId,
    );
    if (resolvedId.isEmpty || _isUnsafeText(resolvedId)) {
      if (resolvedId.isNotEmpty) _blockedVaultMutationCount += 1;
      return;
    }

    final record = coupleSpaceStore.mergeEngine.photos[resolvedId];
    if (record == null) {
      // 乱序删除先于 upsert 到达时，若本地活跃相册已存在该照片，先安全移入共同回收站；
      // 若本地尚无此照片，等待后续 upsert 到达后结合引擎 isTrashed 墓碑一次性物化进回收站。
      final trashEntry = coupleSpaceStore.mergeEngine.trashBin[resolvedId];
      if (trashEntry != null && !trashEntry.isRestored) {
        final curSpaceId = coupleSpaceStore.space.spaceId.trim();
        if (curSpaceId.isNotEmpty) {
          _purgePendingPhotoMediaForPhoto(
            spaceId: curSpaceId,
            photoId: resolvedId,
          );
        }
        for (final album in libraryStore.albums) {
          if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
            continue;
          }
          final hit = album.photos.any((p) => p.id == resolvedId);
          if (!hit) continue;
          libraryStore.applySyncedAlbumMutation(
            SyncedAlbumMutation(
              kind: SyncedAlbumMutationKind.softTrashPhoto,
              albumId: album.albumId,
              albumTitle: album.title,
              photoId: resolvedId,
              trashedAtMs: trashEntry.deletedAtMs > 0
                  ? trashEntry.deletedAtMs
                  : coupleSpaceStore.currentNowMs(),
            ),
          );
          break;
        }
      }
      return;
    }

    if (record.albumId.trim().isEmpty) return;

    // 安全与三层隔离红线检查：严禁物化私享相册、未揭晓惊喜盲盒或暗室/非法路径内容。
    if (record.layer != SpaceIsolationLayer.shared) {
      final curSpaceId = coupleSpaceStore.space.spaceId.trim();
      if (curSpaceId.isNotEmpty) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: curSpaceId,
          photoId: record.photoId,
        );
      }
      return;
    }
    final albumMeta = coupleSpaceStore.mergeEngine.albums[record.albumId];
    if (albumMeta != null) {
      if (albumMeta.layer != SpaceIsolationLayer.shared ||
          albumMeta.isSealedSurprise) {
        final curSpaceId = coupleSpaceStore.space.spaceId.trim();
        if (curSpaceId.isNotEmpty) {
          _purgePendingPhotoMediaForPhoto(
            spaceId: curSpaceId,
            photoId: record.photoId,
          );
        }
        return;
      }
    } else {
      final localLayer = _albumLayers[record.albumId];
      if (localLayer == SpaceIsolationLayer.personal ||
          localLayer == SpaceIsolationLayer.surpriseDraft) {
        return;
      }
    }

    final effectiveSha = record.sha256.trim().toLowerCase();
    if (_isUnsafeText(record.photoId) ||
        _isUnsafeText(record.albumId) ||
        _isUnsafeText(record.caption) ||
        _isUnsafeText(record.location) ||
        _isUnsafeText(record.dateLabel) ||
        _isUnsafeText(record.weatherTag) ||
        _isUnsafeText(effectiveSha) ||
        _isVaultPath(record.photoId) ||
        _isVaultPath(record.albumId) ||
        _isVaultPath(effectiveSha)) {
      _blockedVaultMutationCount += 1;
      return;
    }

    final aliasIds = record.aliasPhotoIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty && !_isUnsafeText(id) && !_isVaultPath(id))
        .toList(growable: false);
    final candidateIds = <String>{record.photoId, ...aliasIds};

    final existingLocal = _findExistingLocalPhotoAnywhere(
      albumId: record.albumId,
      candidateIds: candidateIds,
      normalizedSha256: effectiveSha,
    );
    final existingPath = existingLocal?.assetPath.trim() ?? '';
    final blobKey = effectiveSha.isNotEmpty ? effectiveSha : record.photoId;
    final resolvedAssetPath =
        (existingPath.isNotEmpty &&
            !existingPath.startsWith(PhotoImageProviders.syncBlobScheme) &&
            !_isVaultPath(existingPath))
        ? existingPath
        : '${PhotoImageProviders.syncBlobScheme}$blobKey';

    final resolvedDateLabel = record.dateLabel.isNotEmpty
        ? record.dateLabel
        : AlbumCrudHelper.formatDate(
            DateTime.fromMillisecondsSinceEpoch(
              record.takenAtMs > 0 ? record.takenAtMs : record.createdAtMs,
            ),
          );
    final existingTimeLabel = existingLocal?.timeLabel ?? '';
    final isRemotePhoto =
        resolvedAssetPath.startsWith(PhotoImageProviders.syncBlobScheme);
    final sourceTimeLabel = record.timeLabel;
    final String resolvedTimeLabel;
    if (sourceTimeLabel.isNotEmpty) {
      resolvedTimeLabel = sourceTimeLabel;
    } else if (isRemotePhoto && existingLocal?.takenTimeSource == null) {
      resolvedTimeLabel = PhotoItem.resolveSyncedTimeLabel(
        storedLabel: existingTimeLabel,
        takenAtMs: record.takenAtMs,
        createdAtMs: record.createdAtMs,
      );
    } else {
      resolvedTimeLabel =
          existingTimeLabel.isNotEmpty ? existingTimeLabel : '00:00';
    }

    final syncPhoto = PhotoItem(
      id: record.photoId,
      assetPath: resolvedAssetPath,
      timeLabel: resolvedTimeLabel,
      takenTimeSource: isRemotePhoto && sourceTimeLabel.isNotEmpty
          ? PhotoItem.takenTimeSourceSynced
          : existingLocal?.takenTimeSource,
      dateLabel: resolvedDateLabel,
      caption: record.caption,
      aspectHint: (existingLocal != null && existingLocal.aspectHint.isNotEmpty)
          ? existingLocal.aspectHint
          : 'portrait',
      location: record.location,
      weatherTag: record.weatherTag,
      createdAtMs: record.createdAtMs,
      takenAtMs: record.takenAtMs > 0 ? record.takenAtMs : null,
      sha256: effectiveSha.isNotEmpty ? effectiveSha : null,
      fileSizeBytes: record.fileSizeBytes > 0
          ? record.fileSizeBytes
          : existingLocal?.fileSizeBytes,
    );
    if (!_isSafePhotoForSync(syncPhoto)) {
      _blockedVaultMutationCount += 1;
      return;
    }

    if (record.isTrashed) {
      final curSpaceId = coupleSpaceStore.space.spaceId.trim();
      if (curSpaceId.isNotEmpty) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: curSpaceId,
          photoId: record.photoId,
        );
      }
      final trashEntry = coupleSpaceStore.mergeEngine.trashBin[resolvedId];
      final effectiveDeletedAtMs =
          (trashEntry != null && trashEntry.deletedAtMs > 0)
          ? trashEntry.deletedAtMs
          : (record.createdAtMs > 0
                ? record.createdAtMs
                : (record.takenAtMs > 0
                      ? record.takenAtMs
                      : coupleSpaceStore.currentNowMs()));
      libraryStore.applySyncedAlbumMutation(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.softTrashPhoto,
          albumId: record.albumId,
          albumTitle: albumMeta?.title,
          photoId: record.photoId,
          photo: syncPhoto,
          aliasPhotoIds: aliasIds,
          trashedAtMs: effectiveDeletedAtMs,
        ),
      );
      return;
    }

    final hasMatchingTrash = libraryStore.trashItems.any((item) {
      if (item.kind != TrashItemKind.photo || item.photo == null) return false;
      final tp = item.photo!;
      if (candidateIds.contains(tp.id)) return true;
      if (effectiveSha.isNotEmpty &&
          item.originalAlbumId.trim() == record.albumId &&
          (tp.sha256?.trim().toLowerCase() ?? '') == effectiveSha) {
        return true;
      }
      return false;
    });

    if (hasMatchingTrash) {
      libraryStore.applySyncedAlbumMutation(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.restoreTrashedPhoto,
          albumId: record.albumId,
          albumTitle: albumMeta?.title,
          photoId: record.photoId,
          photo: syncPhoto,
          aliasPhotoIds: aliasIds,
        ),
      );
    } else {
      libraryStore.applySyncedAlbumMutation(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.upsertPhoto,
          albumId: record.albumId,
          albumTitle: albumMeta?.title,
          photoId: record.photoId,
          photo: syncPhoto,
          aliasPhotoIds: aliasIds,
        ),
      );
    }

    // 同步可被清空的文本字段终态，确保与合并引擎 100% 收敛一致。
    libraryStore.applySyncedAlbumMutation(
      SyncedAlbumMutation(
        kind: SyncedAlbumMutationKind.updatePhotoFields,
        albumId: record.albumId,
        photoId: record.photoId,
        photo: syncPhoto,
        aliasPhotoIds: aliasIds,
        photoFields: <String, String>{
          'caption': record.caption,
          'location': record.location,
          'dateLabel': resolvedDateLabel,
          if (isRemotePhoto || sourceTimeLabel.isNotEmpty)
            'timeLabel': resolvedTimeLabel,
          if (isRemotePhoto && sourceTimeLabel.isNotEmpty)
            'takenTimeSource': PhotoItem.takenTimeSourceSynced,
          'weatherTag': record.weatherTag,
        },
      ),
    );

    albumsNeedingReorder.add(record.albumId);

    // 仅当照片未删且本地无直接本地文件，且远端具备有效下载键时才触发展示图拉取。
    if (resolvedAssetPath.startsWith(PhotoImageProviders.syncBlobScheme) &&
        blobKey.isNotEmpty) {
      final isCloud =
          coupleSpaceStore.activeTransport?.kind == SyncTransportKind.cloud;
      final hasCloudThumbHash = LanAddressGuard.isValidBlobHash(
        record.thumbBlobHash.trim().toLowerCase(),
      );
      if (!isCloud || hasCloudThumbHash) {
        unawaited(ensureSyncedPhotoBlobLocal(blobKey: blobKey));
      }
    }
  }

  void _syncRemoteDiaryHighlights(ExchangeDiaryEntry entry) {
    final store = interactionStore;
    if (store == null || entry.text.trim().isEmpty) return;
    final canonicalPhotoId = coupleSpaceStore.mergeEngine
        .resolveCanonicalPhotoId(entry.photoId);
    if (canonicalPhotoId.isEmpty) return;
    final updatedById = store.updateWhisperHighlightsByNoteId(
      photoId: canonicalPhotoId,
      noteId: entry.entryId,
      highlights: entry.highlights,
    );
    if (!updatedById) {
      final trimmedText = entry.text.trim();
      final authorName =
          coupleSpaceStore.space
              .findMember(entry.authorMemberId)
              ?.displayName ??
          '';
      for (final note in store.userWhispersFor(canonicalPhotoId)) {
        if (note.text.trim() == trimmedText &&
            (authorName.isEmpty || note.author == authorName)) {
          store.updateWhisperHighlights(
            photoId: canonicalPhotoId,
            note: note,
            highlights: entry.highlights,
          );
          break;
        }
      }
    }
  }

  bool _materializeRemoteDiaryEntry(ExchangeDiaryEntry entry) {
    final store = interactionStore;
    if (store == null) return false;
    final entryId = entry.entryId.trim();
    if (entryId.isEmpty || _isUnsafeText(entryId)) return false;

    final diaryLayer = coupleSpaceStore.mergeEngine.diaryLayerById(entryId);
    if (diaryLayer != null && diaryLayer != SpaceIsolationLayer.shared) {
      return false;
    }
    final canonicalPhotoId = coupleSpaceStore.mergeEngine
        .resolveCanonicalPhotoId(entry.photoId);
    if (canonicalPhotoId.isEmpty || _isUnsafeText(canonicalPhotoId)) {
      return false;
    }
    final photoRec = coupleSpaceStore.mergeEngine.photos[canonicalPhotoId];
    if (photoRec != null) {
      if (photoRec.layer != SpaceIsolationLayer.shared) return false;
      final albumMeta = coupleSpaceStore.mergeEngine.albums[photoRec.albumId];
      if (albumMeta != null &&
          (albumMeta.layer != SpaceIsolationLayer.shared ||
              albumMeta.isSealedSurprise)) {
        return false;
      }
    }

    final text = entry.text.trim();
    final voiceHash = entry.voiceBlobHash.trim();
    if ((text.isNotEmpty && _isUnsafeText(text)) ||
        (voiceHash.isNotEmpty &&
            (_isUnsafeText(voiceHash) || _isVaultPath(voiceHash)))) {
      _blockedVaultMutationCount += 1;
      return false;
    }

    final partnerName =
        coupleSpaceStore.space.findMember(entry.authorMemberId)?.displayName ??
        'Ta';
    final isFirstApply = _appliedRemoteDiaryIds.add(entryId);

    if (isFirstApply) {
      if (text.isNotEmpty) {
        final alreadyPresent = store
            .userWhispersFor(canonicalPhotoId)
            .any((n) => n.noteId == entryId);
        if (alreadyPresent) {
          _syncRemoteDiaryHighlights(entry);
        } else {
          store.addWhisper(
            photoId: canonicalPhotoId,
            author: partnerName,
            text: text,
            noteId: entryId,
            highlights: entry.highlights,
          );
        }
      }
      if (voiceHash.isNotEmpty &&
          entry.voiceDurationMs > 0 &&
          VoiceNoteAttachment.isValidFileName(voiceHash)) {
        store.setVoiceNote(
          canonicalPhotoId,
          VoiceNoteAttachment(
            voiceFileName: voiceHash,
            durationMs: entry.voiceDurationMs,
            waveformBars: VoiceNoteAttachment.normalizeWaveform(
              entry.waveformBars,
            ),
            recordedAtMs: entry.createdAtMs,
            authorLabel: partnerName,
          ),
        );
        final voiceCipherSha = entry.voiceCipherSha256.trim();
        unawaited(
          ensureSyncedVoiceNoteLocal(
            voiceFileName: voiceHash,
            voiceCipherSha256: voiceCipherSha.isNotEmpty
                ? voiceCipherSha
                : null,
          ),
        );
      }
      return true;
    }

    // 已物化条目收到检查点更新时，幂等同步高亮（含清空高亮）与缺失语音。
    if (text.isNotEmpty) {
      _syncRemoteDiaryHighlights(entry);
    }
    if (voiceHash.isNotEmpty &&
        entry.voiceDurationMs > 0 &&
        VoiceNoteAttachment.isValidFileName(voiceHash) &&
        store.voiceNoteFor(canonicalPhotoId) == null) {
      store.setVoiceNote(
        canonicalPhotoId,
        VoiceNoteAttachment(
          voiceFileName: voiceHash,
          durationMs: entry.voiceDurationMs,
          waveformBars: VoiceNoteAttachment.normalizeWaveform(
            entry.waveformBars,
          ),
          recordedAtMs: entry.createdAtMs,
          authorLabel: partnerName,
        ),
      );
      final voiceCipherSha = entry.voiceCipherSha256.trim();
      unawaited(
        ensureSyncedVoiceNoteLocal(
          voiceFileName: voiceHash,
          voiceCipherSha256: voiceCipherSha.isNotEmpty ? voiceCipherSha : null,
        ),
      );
    }
    return false;
  }

  Future<void> _materializeRemoteBucketRecord(String itemId) async {
    final store = ritualsStore;
    if (_disposed || store == null || itemId.trim().isEmpty) return;
    if (_isUnsafeText(itemId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final rec = coupleSpaceStore.mergeEngine.bucketRecords[itemId];
    if (rec == null || !rec.isCompleted) return;

    final existing = store.bucketList.completions[itemId];
    var remoteNote = rec.notesByMember[coupleSpaceStore.myMemberId]?.note ?? '';
    if (remoteNote.trim().isEmpty && rec.notesByMember.isNotEmpty) {
      final sortedMembers = rec.notesByMember.keys.toList()..sort();
      for (final memberId in sortedMembers) {
        final candidate = rec.notesByMember[memberId]?.note ?? '';
        if (candidate.trim().isNotEmpty) {
          remoteNote = candidate;
          break;
        }
      }
    }
    final effectiveNote = (existing != null && existing.note.trim().isNotEmpty)
        ? existing.note
        : remoteNote;
    String? remoteLinkedPhoto;
    if (rec.linkedPhotoIds.isNotEmpty) {
      final sortedLinked = rec.linkedPhotoIds.toList()..sort();
      for (final pid in sortedLinked) {
        if (pid.trim().isNotEmpty && !_isUnsafeText(pid)) {
          remoteLinkedPhoto = pid.trim();
          break;
        }
      }
    }
    final effectivePhotoId =
        (existing != null && (existing.photoId?.trim().isNotEmpty ?? false))
        ? existing.photoId
        : remoteLinkedPhoto;
    final effectiveCompletedAtMs =
        existing?.completedAtMs ??
        rec.completedAtMs ??
        coupleSpaceStore.currentNowMs();
    if (existing != null &&
        existing.note == effectiveNote &&
        existing.photoId == effectivePhotoId) {
      return;
    }
    await store.completeBucketItem(
      itemId: itemId,
      photoId: effectivePhotoId,
      albumId: existing?.albumId,
      photoPathSnapshot: existing?.photoPathSnapshot,
      note: effectiveNote,
      completedAtMs: effectiveCompletedAtMs,
    );
  }

  Future<void> _materializeRemoteCapsuleNotice(String capsuleId) async {
    final store = ritualsStore;
    if (_disposed || store == null || capsuleId.trim().isEmpty) return;
    if (_isUnsafeText(capsuleId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final notice = coupleSpaceStore.mergeEngine.capsules[capsuleId];
    if (notice == null) return;
    if (_isUnsafeText(notice.capsuleId) || _isUnsafeText(notice.title)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final rawSealed = notice.sealedCiphertextB64.trim();
    final validSealed = rawSealed.startsWith(_sealedCapsuleV2Prefix)
        ? rawSealed
        : '';

    var existing = store.timeCapsuleById(notice.capsuleId);
    if (existing == null) {
      final senderLabel =
          coupleSpaceStore.space
              .findMember(notice.senderMemberId)
              ?.displayName ??
          'Ta';
      final isFromPartner =
          notice.senderMemberId != coupleSpaceStore.myMemberId;
      // 安全红线：未启封火漆胶囊仅落密文封装，绝不提前解密明文正文落盘。
      await store.importPartnerCapsule(
        TimeCapsuleEntry(
          id: notice.capsuleId,
          title: notice.title.isNotEmpty ? notice.title : '来自 Ta 的火漆信',
          body: '',
          senderLabel: senderLabel,
          sealStyle: WaxSealStyle.amberHearts,
          createdAtMs: notice.createdAtMs,
          unlockAtMs: notice.unlockAtMs,
          isFromPartner: isFromPartner,
          sealedCiphertextB64: validSealed.isNotEmpty ? validSealed : null,
        ),
        libraryStore: libraryStore,
      );
      if (_disposed) return;
      existing = store.timeCapsuleById(notice.capsuleId);
    }

    if (notice.isOpened && existing != null && !existing.isOpened) {
      final openedAtMs = (notice.openedAtMs != null && notice.openedAtMs! > 0)
          ? notice.openedAtMs!
          : coupleSpaceStore.currentNowMs();
      final openedAt = DateTime.fromMillisecondsSinceEpoch(openedAtMs);
      final openedEarly =
          existing.unlockAtMs > 0 &&
          openedAt.millisecondsSinceEpoch < existing.unlockAtMs;
      final sourceSpaceId = coupleSpaceStore.space.spaceId;
      final decrypted = await _resolveAndHydratePartnerCapsuleBeforeOpen(
        existing,
      );
      if (_disposed || ritualsStore == null) return;
      final opened = await ritualsStore!.openTimeCapsule(
        existing.id,
        early: openedEarly,
        now: openedAt,
        libraryStore: libraryStore,
        resolvedBody: decrypted?.body,
      );
      if (opened != null &&
          _isCurrentSpace(sourceSpaceId) &&
          opened.voiceNote != null) {
        unawaited(
          ensureSyncedVoiceNoteLocal(
            voiceFileName: opened.voiceNote!.voiceFileName,
            voiceCipherSha256: decrypted?.voiceCipherSha256,
          ),
        );
      }
    }
  }

  void _materializeRemoteAnniversaries({
    required List<Object?> rawAnniversaries,
    required String? primaryAnniversaryDate,
  }) {
    if (rawAnniversaries.isEmpty && primaryAnniversaryDate == null) return;
    final items = <AnniversaryItem>[];
    for (final item in rawAnniversaries) {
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
        anniversaries: rawAnniversaries.isNotEmpty ? items : null,
        primaryAnniversaryDate: primaryAnniversaryDate,
      ),
    );
  }

  void _replaySingleRemoteOp(
    SyncOp op,
    Set<String> albumsNeedingReorder,
    Set<String> affectedPhotoIds,
  ) {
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
        if (meta.layer == SpaceIsolationLayer.personal &&
            op.authorMemberId != coupleSpaceStore.myMemberId) {
          return;
        }
        _albumLayers[meta.albumId] = meta.layer;
        if (meta.layer != SpaceIsolationLayer.shared || meta.isSealedSurprise) {
          _purgePendingPhotoMediaForAlbum(meta.albumId);
        }
        coupleSpaceStore.requestPersist();
        if (meta.layer == SpaceIsolationLayer.shared &&
            !meta.isSealedSurprise) {
          libraryStore.applySyncedAlbumMutation(
            SyncedAlbumMutation(
              kind: SyncedAlbumMutationKind.upsertAlbum,
              albumId: meta.albumId,
              albumTitle: meta.title,
            ),
          );
          for (final rec in coupleSpaceStore.mergeEngine.photos.values) {
            if (rec.albumId == meta.albumId) {
              affectedPhotoIds.add(rec.photoId);
            }
          }
        }

      case SyncOpType.photoUpsert:
      case SyncOpType.photoFieldUpdate:
      case SyncOpType.photoReorder:
      case SyncOpType.photoSoftTrash:
      case SyncOpType.photoRestore:
        final canonicalId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(op.entityId);
        if (canonicalId.isNotEmpty) {
          affectedPhotoIds.add(canonicalId);
        }

      case SyncOpType.photoHideForMe:
        // 温情铁律：伴侣侧「仅在 Ta 那里隐藏」绝不改动当前设备的本地相册！
        if (op.authorMemberId == coupleSpaceStore.myMemberId) {
          final canonicalId = coupleSpaceStore.mergeEngine
              .resolveCanonicalPhotoId(op.entityId);
          final hidden = (op.payload['hidden'] as bool?) ?? true;
          if (hidden) {
            _hiddenForMePhotoIds.add(canonicalId);
            final curSpaceId = coupleSpaceStore.space.spaceId.trim();
            if (curSpaceId.isNotEmpty) {
              _purgePendingPhotoMediaForPhoto(
                spaceId: curSpaceId,
                photoId: canonicalId,
              );
            }
          } else {
            _hiddenForMePhotoIds.remove(canonicalId);
          }
          coupleSpaceStore.requestPersist();
        }

      case SyncOpType.dualHeartToggle:
        final canonicalId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(op.entityId);
        if (canonicalId.isNotEmpty) {
          affectedPhotoIds.add(canonicalId);
        }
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
        final mergedDiaryEntry = coupleSpaceStore.mergeEngine.diaryEntryById(
          entryId,
        );
        if (mergedDiaryEntry != null) {
          if (_materializeRemoteDiaryEntry(mergedDiaryEntry)) {
            coupleSpaceStore.requestPersist();
          }
          return;
        }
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

        if (text.isNotEmpty && interactionStore != null) {
          interactionStore!.addWhisper(
            photoId: canonicalPhotoId,
            author: partnerName,
            text: text,
            noteId: entryId,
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
        _syncRemoteDiaryHighlights(entry);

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
              (existing != null &&
                  (existing.photoId?.trim().isNotEmpty ?? false))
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
                sealedCiphertextB64: validSealed.isNotEmpty
                    ? validSealed
                    : null,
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
              final decrypted =
                  await _resolveAndHydratePartnerCapsuleBeforeOpen(existing);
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
          _materializeRemoteAnniversaries(
            rawAnniversaries: rawList,
            primaryAnniversaryDate:
                op.payload['primaryAnniversaryDate'] as String?,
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

  static String _sourcePhotoTimeLabel(PhotoItem photo) => photo.isSyncedRemoteBlob
      ? ''
      : SyncPhotoRecord.normalizeTimeLabel(photo.timeLabel);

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
      !SyncSecurityGuard.validateTextValue(
        value,
        fieldPath: 'bridge',
      ).isAllowed;

  static void _assertNotVaultText(String value, String fieldPath) {
    SyncSecurityGuard.assertSafeText(value, fieldPath: fieldPath);
  }

  // The Android package segment contains the same marker as the backup extension.
  static final RegExp _androidAppDataPrefix = RegExp(
    r'^/data/(?:data|user(?:_de)?/[0-9]+)/com\.withyou\.couple_photo_prototype(?=/)',
  );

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
        lower.replaceFirst(_androidAppDataPrefix, '').contains('.withyou') ||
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
    _mediaRetryTimer?.cancel();
    _mediaRetryTimer = null;
    unawaited(_lanBlobSub?.cancel());
    _lanBlobSub = null;
    if (_attachedTransportRef is LanRealtimeTransport) {
      (_attachedTransportRef as LanRealtimeTransport)
              .onResolveLocalEncryptedBlob =
          null;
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
    _syncProgressNotifier.dispose();
  }
}

/// R3：按 `(spaceId, canonicalPhotoId, tier)` 持久化的照片媒体独立上传追踪记录。
@immutable
class _PhotoTierUploadState {
  const _PhotoTierUploadState({
    required this.spaceId,
    required this.photoId,
    required this.albumId,
    required this.tier,
    required this.status,
    this.transportKind = '',
    this.repositoryId = '',
    this.confirmedHash = '',
    this.pendingCipherHash = '',
    this.failedPublishedHash = '',
    required this.updatedAtMs,
  });

  static const String statusPending = 'pending';
  static const String statusUploaded = 'uploaded';

  final String spaceId;
  final String photoId;
  final String albumId;
  final SyncBlobTier tier;
  final String status;
  final String transportKind;
  final String repositoryId;
  final String confirmedHash;
  final String pendingCipherHash;
  final String failedPublishedHash;
  final int updatedAtMs;

  bool get isPending => status == statusPending;
  bool get isUploaded => status == statusUploaded;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spaceId': spaceId,
    'photoId': photoId,
    'albumId': albumId,
    'tier': tier.nativeWireTier,
    'status': status,
    if (transportKind.isNotEmpty) 'transportKind': transportKind,
    if (repositoryId.isNotEmpty) 'repositoryId': repositoryId,
    if (confirmedHash.isNotEmpty) 'confirmedHash': confirmedHash,
    if (pendingCipherHash.isNotEmpty) 'pendingCipherHash': pendingCipherHash,
    if (failedPublishedHash.isNotEmpty)
      'failedPublishedHash': failedPublishedHash,
    'updatedAtMs': updatedAtMs,
  };

  static _PhotoTierUploadState? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final spaceId = (raw['spaceId'] as String?)?.trim() ?? '';
    final photoId = (raw['photoId'] as String?)?.trim() ?? '';
    final albumId = (raw['albumId'] as String?)?.trim() ?? '';
    if (spaceId.isEmpty || photoId.isEmpty || albumId.isEmpty) {
      return null;
    }
    final rawTier = (raw['tier'] as String?)?.trim().toLowerCase() ?? '';
    final SyncBlobTier tier;
    if (rawTier == 'thumb' || rawTier == 'thumbnail') {
      tier = SyncBlobTier.thumbnail;
    } else if (rawTier == 'original') {
      tier = SyncBlobTier.original;
    } else {
      return null;
    }
    final rawStatus = (raw['status'] as String?)?.trim().toLowerCase() ?? '';
    final status = rawStatus == statusUploaded ? statusUploaded : statusPending;
    final transportKind = (raw['transportKind'] as String?)?.trim() ?? '';
    final repositoryId = (raw['repositoryId'] as String?)?.trim() ?? '';
    final confirmedHash =
        (raw['confirmedHash'] as String?)?.trim().toLowerCase() ?? '';
    final pendingCipherHash =
        (raw['pendingCipherHash'] as String?)?.trim().toLowerCase() ?? '';
    final failedPublishedHash =
        (raw['failedPublishedHash'] as String?)?.trim().toLowerCase() ?? '';
    final updatedAtMs = (raw['updatedAtMs'] as num?)?.toInt() ?? 0;
    return _PhotoTierUploadState(
      spaceId: spaceId,
      photoId: photoId,
      albumId: albumId,
      tier: tier,
      status: status,
      transportKind: transportKind,
      repositoryId: repositoryId,
      confirmedHash: confirmedHash,
      pendingCipherHash: pendingCipherHash,
      failedPublishedHash: failedPublishedHash,
      updatedAtMs: updatedAtMs,
    );
  }
}
