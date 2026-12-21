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
import '../../utils/scroll_aware_io_scheduler.dart';
import 'media_reference_guard.dart';
import '../album_library_store.dart';
import '../duplicate_photo_merge_verifier.dart' show defaultLocalMediaFileVerifier;
import '../backup_archive_service.dart';
import '../diagnostic_log_service.dart';
import '../memory_interaction_store.dart';
import '../rituals_store.dart';
import '../photo_warmup_service.dart';
import '../offline_vision_service.dart';
import '../voice_note_service.dart';
import 'couple_space_store.dart';
import 'couple_sync_merge_engine.dart';
import 'couple_sync_protocol.dart';
import 'lan_realtime_transport.dart';
import 'sync_transfer_queue_models.dart';

part 'couple_library_bridge_motion_ext.dart';
part 'couple_library_bridge_cache.dart';
part 'photo_delivery.dart';
part 'photo_recovery.dart';
part 'library_bridge/couple_library_bridge_part_01.dart';
part 'library_bridge/couple_library_bridge_part_02.dart';
part 'library_bridge/couple_library_bridge_part_03.dart';
part 'library_bridge/couple_library_bridge_part_04.dart';
part 'library_bridge/couple_library_bridge_part_05.dart';
part 'library_bridge/couple_library_bridge_part_06.dart';
part 'library_bridge/couple_library_bridge_part_07.dart';
part 'library_bridge/couple_library_bridge_part_08.dart';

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
  final _residentAlbums = <String>{};
  final _cachePolicyRevision = ValueNotifier<int>(0);
  int _budgetGiB = 0;
  bool _cacheRunning = false;
  bool _cacheDirty = false;
  bool _trimRunning = false;
  int _policyRequest = 0;
  VoidCallback? _releaseMigration;
  Timer? _cacheTimer;
  final _residentReady = <String>{};
  String _residentSpace = '';

  Future<MigrationPreflight> inspectMissingPartnerOriginalsForMigration(
    BackupArchiveService backup, String? history,
  ) => backup.preflightLanMigration(exchangeHistoryJson: history);

  Future<void> pinMigrationOriginals(List<String> originals) async {
    final release = originals.isNotEmpty
        ? await MediaReferenceGuard.acquireConfirmed()
        : null;
    try {
      await coupleSpaceStore.syncChannel.invokeMethod<bool>(
        'pinMigrationOriginals', {'originals': originals},
      );
      _releaseMigration?.call();
      _releaseMigration = release;
    } catch (_) {
      release?.call();
      rethrow;
    }
  }

  Future<void> prefetchMissingPartnerOriginals(
    List<String> hashes,
    void Function(int completed) progress,
    bool Function() cancelled,
  ) async {
    final space = coupleSpaceStore.space.spaceId;
    final transport = coupleSpaceStore.activeTransport;
    var done = 0;
    for (final hash in hashes.toSet()) {
      if (_disposed || cancelled() || !_isCurrentSpace(space) ||
          transport is! LanRealtimeTransport || !identical(transport, coupleSpaceStore.activeTransport) ||
          !coupleSpaceStore.hasLiveConnectedPeer || !LanAddressGuard.isValidBlobHash(hash)) {
        return;
      }
      final path = await ensureSyncedPhotoBlobLocal(
        blobKey: hash,
        tier: SyncBlobTier.original,
        checkDisk: true,
        allowExplicitPrefetchHash: true,
      );
      if (path != null && path.isNotEmpty) {
        // Migration snapshots must see the companion before the next preflight.
        final pending = _pendingMotion.entries
            .where((e) => e.key.contains(':$hash:'))
            .map((e) => e.value).toList();
        if (pending.isNotEmpty) {
          await Future.wait(pending);
        }
        progress(++done);
      }
    }
    if (done > 0 && _isCurrentSpace(space)) await libraryStore.flushChanges();
  }

  CoupleLibraryBridge({
    required this.libraryStore,
    required this.coupleSpaceStore,
    this.interactionStore,
    this.ritualsStore,
    this.defaultNewAlbumLayer = SpaceIsolationLayer.shared,
    this.pendingCoupleStateLoad,
  }) {
    coupleSpaceStore.lanNetworkRevisionListenable.addListener(_scheduleCacheWork);
    MediaReferenceGuard.activeReaders.addListener(_scheduleCacheWork);
    MediaReferenceGuard.registerTrimBarrier(_awaitNativeTrimInvalidation);
    ritualsStore?.addListener(_scheduleCacheWork);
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
    coupleSpaceStore.bindTransferQueueTracker(
      _transferQueueTracker,
      onRetryItem: retryTransferQueueItem,
      onRetryAllFailed: retryAllFailedTransferItems,
      onClearCompleted: clearCompletedTransferItems,
    );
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
  static const int maxConcurrentBlobDownloads = 4;
  final Map<String, Future<String?>> _inFlightBlobLocalFutures =
      <String, Future<String?>>{};
  int _activeBlobDownloads = 0;
  final Queue<Completer<void>> _blobDownloadWaiters = Queue<Completer<void>>();
  @visibleForTesting
  int debugPeakConcurrentBlobDownloads = 0;
  @visibleForTesting
  int debugBlobDownloadAttempts = 0;
  final Set<String> _inFlightShaBackfillKeys = <String>{};
  final Set<String> _pendingConfirmedTrashIds = <String>{};
  final _savedPhotoEvidence = <String, int>{};
  final _pendingPhotoEvidence = <String, int>{};
  final _lastDeliveryCheckByPeer = <String, PartnerDeviceDeliveryCheck>{};
  final _inFlightMotionRetries = <String, Future<SyncedMotionRetryResult>>{};
  bool _refreshingDelivery = false;
  final _heldUploads = <String, String>{};
  final _cancelledUploads = <String>{};
  final _restartingUploads = <String>{};
  final _activeUploadScopes = <String, String>{};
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
  final SyncTransferQueueTracker _transferQueueTracker =
      SyncTransferQueueTracker();
  final Map<String, String> _activeTransferKeyByBlob = <String, String>{};
  final ValueNotifier<CoupleSyncProgress> _syncProgressNotifier =
      ValueNotifier<CoupleSyncProgress>(const CoupleSyncProgress());
  Future<void>? _backfillInFlight;
  Future<void>? _photoMediaRetryInFlight;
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

  /// 将 Dart [SyncBlobTier] 映射到 Android 原生通道契约 1 约定的 wire 值（`thumb`/`original`/`voice`）。
  static String _nativeWireTier(SyncBlobTier tier) => tier.nativeWireTier;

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

  static final RegExp _nativeSafeSyncBlobKeyRegex = RegExp(
    r'^[a-z0-9_-]{8,128}$',
  );

  Future<void> _outboundTaskQueue = Future<void>.value();
  int _applyingRemoteDepth = 0;
  final _pendingMotion = <String, Future<void>>{};
  static const independentMotion = bool.fromEnvironment('WITHYOU_MOTION_SYNC', defaultValue: true);
  bool _disposed = false;

  int _outboundMutationCount = 0;
  int _inboundReplayCount = 0;
  int _blockedVaultMutationCount = 0;
  int _skippedPrivateMutationCount = 0;
  int _partnerUnbindHandledCount = 0;

  int _localWhisperSyncSeq = 0;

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

  static String _sourcePhotoTimeLabel(PhotoItem photo) => photo.isSyncedRemoteBlob
      ? ''
      : SyncPhotoRecord.normalizeTimeLabel(photo.timeLabel);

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
