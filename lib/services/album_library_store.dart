import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show FileStat, FileSystemEntityType, FileSystemException, Platform;
import 'dart:isolate';

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb, listEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../models/anniversary_item.dart';
import '../models/trash_item_model.dart';
import '../models/vision_cluster_model.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import '../utils/offline_pinyin_helper.dart';
import '../utils/scroll_aware_io_scheduler.dart';
import 'album_order_helper.dart';
import 'offline_vision_service.dart';
import '../utils/photo_edit_fields.dart';
import '../utils/photo_metadata_override_helper.dart';
import 'album_crud_helper.dart';
import 'diagnostic_log_service.dart';
import 'duplicate_photo_merge_service.dart';
import 'library_query_selector.dart';
import 'library_theme_preferences.dart';
import 'media_import_service.dart';
import 'memory_interaction_store.dart';
import 'photo_palette_extractor.dart';
import 'rituals_store.dart';
import 'startup_digest_service.dart';
import 'sync/couple_space_store.dart';
import 'sync/media_reference_guard.dart';

export '../models/anniversary_item.dart';
export 'album_crud_helper.dart'
    show
        AlbumCrudHelper,
        AlbumSoftDeleteDiff,
        LocalLibraryMutationEvent,
        LocalLibraryMutationKind,
        LocalLibraryMutationListener,
        MemoriesCapsuleKind,
        MemoriesCapsulePayload,
        PhotoDedupeResult,
        PhotoMovePlan,
        SoftDeletePhotoBatchPlan,
        SyncedAlbumMutation,
        SyncedAlbumMutationKind;
export 'library_maintenance_helper.dart'
    show
        LibraryMaintenanceHelper,
        StorageBreakdownSegment,
        StorageDashboardSnapshot,
        StorageSegmentKind;
export 'library_query_selector.dart'
    show
        LibraryHealthSnapshot,
        LibraryPhotoEntry,
        LibraryQuerySelector,
        PhotoColorTone,
        PhotoSearchFilter;
export 'library_theme_preferences.dart' show LibraryThemePreferences;
part 'library_photo_edits.dart';

/// 原生 `readDetailed` 状态读取异常（向下兼容 [FormatException] 拦截契约，同时精确暴露
/// `io_error` / `restore_in_progress` 等瞬时读取错误与真实 `corrupt_state` 数据损坏）。
class StorageReadException extends FormatException {
  const StorageReadException({
    required this.errorCode,
    String? message,
  }) : super(message ?? 'Native readDetailed failed: $errorCode');

  final String errorCode;

  bool get isCorruptState =>
      errorCode == 'corrupt_state' ||
      errorCode == 'corrupted_archive' ||
      errorCode == 'corrupt_archive' ||
      errorCode == 'invalid_manifest';

  bool get isTransientIoOrBusy => !isCorruptState;
}

/// 暗室批量原子移出至公开图库的单条恢复描述（含目标相册与可选专属 BGM）。
class VaultRestorePhotoEntry {
  const VaultRestorePhotoEntry({
    required this.photo,
    this.targetAlbumId,
    this.fallbackAlbumTitle = '从暗室移出',
    this.fallbackCategory,
    this.bgmPath,
    this.bgmTitle,
  });

  final PhotoItem photo;
  final String? targetAlbumId;
  final String fallbackAlbumTitle;
  final String? fallbackCategory;
  final String? bgmPath;
  final String? bgmTitle;
}

/// 原生存储排他冻结未能成功建立时抛出的结构化异常（如原生返回 false/null 或通道异常）。
class StorageFreezeException implements Exception {
  const StorageFreezeException(
    this.message, {
    this.errorCode,
    this.cause,
  });

  final String message;
  final String? errorCode;
  final Object? cause;

  @override
  String toString() => errorCode == null
      ? 'StorageFreezeException($message)'
      : 'StorageFreezeException($errorCode: $message)';
}

/// 多相册、自定义分类、导入照片元数据及应用设置的本地离线仓库。
class AlbumDeletionException implements Exception {
  const AlbumDeletionException({
    required this.committed,
    this.cause = 'persistence_failed',
    this.message,
  });

  final bool committed;
  final Object cause;
  final String? message;

  String get displayMessage =>
      (message != null && message!.trim().isNotEmpty)
      ? message!.trim()
      : (committed
            ? '记录已移除，残留文件或互动清理将在稍后或重启后自动继续'
            : '操作未能保存，原内容已保留，请稍后重试');

  @override
  String toString() => message != null
      ? 'AlbumDeletionException(committed: $committed, message: $message, cause: $cause)'
      : 'AlbumDeletionException(committed: $committed, cause: $cause)';
}

class AlbumLibraryStore extends ChangeNotifier {
  AlbumLibraryStore({
    Future<ExtractedPhotoPalette> Function(String)? extractPalette,
    this.onPhotosDeletedCommitted,
    bool? useDetailedStorage,
  }) : _extractPalette =
           extractPalette ?? PhotoPaletteExtractor.extractFromPath,
       _useDetailedStorage =
           useDetailedStorage ?? _resolveDefaultDetailedStorage();

  static const int currentSchemaVersion = 3;
  static const int isolateDecodeByteThreshold = 200 * 1024;
  static const int isolateEncodePhotoThreshold = 150;
  static const int _maxTrackedVaultTransferOpIds = 64;

  /// 回收站恢复单张/多张照片时，若原相册已缺失则统一归入此稳定 ID 的「恢复的回忆」相册。
  static const String recoveredMemoriesAlbumId = 'recovered_memories_album';
  static const String recoveredMemoriesAlbumTitle = '恢复的回忆';

  static final bool _isFlutterTestEnvironment = () {
    if (kIsWeb) return false;
    try {
      return Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }();

  static bool _resolveDefaultDetailedStorage() {
    if (kIsWeb) return false;
    return !_isFlutterTestEnvironment;
  }

  /// 在生产环境与真实异步测试中启用 Isolate 编解码；
  /// 仅在 `testWidgets` 的 FakeAsync Zone 下退化为同步编解码，避免 `Isolate.run` 无法被 FakeAsync 唤醒而死锁。
  static bool _canUseBackgroundIsolate() {
    if (kIsWeb) return false;
    if (!_isFlutterTestEnvironment) return true;
    final probe = Timer(Duration.zero, () {});
    final isFakeTimer = probe.runtimeType.toString().contains('Fake');
    probe.cancel();
    return !isFakeTimer;
  }

  final Future<ExtractedPhotoPalette> Function(String) _extractPalette;
  final bool _useDetailedStorage;
  bool get usesDetailedStorage => _useDetailedStorage;
  void Function(Set<String> removedPhotoIds)? onPhotosDeletedCommitted;
  final ValueNotifier<String?> lastPersistenceErrorNotifier =
      ValueNotifier<String?>(null);
  final ValueNotifier<List<String>> pendingImportFilesNotifier =
      ValueNotifier<List<String>>(const <String>[]);
  final ValueNotifier<PendingImportBannerState> pendingImportBannerNotifier =
      ValueNotifier<PendingImportBannerState>(PendingImportBannerState.empty);
  final ValueNotifier<int> _themeSelectionNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> _libraryRevisionNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> _preferencesRevisionNotifier = ValueNotifier<int>(0);
  final ValueNotifier<int> _albumListStructureRevisionNotifier =
      ValueNotifier<int>(0);
  int _lastAlbumListStructureSignature = 0;
  final Map<String, ValueNotifier<int>> _albumRevisionNotifiers =
      <String, ValueNotifier<int>>{};
  final Map<String, int> _albumTrackedSignatures = <String, int>{};
  final Map<String, int> _pendingFileDeletions = <String, int>{};
  final Map<String, ({String path, bool isLocal, int version})>
  _pendingInteractionCleanups =
      <String, ({String path, bool isLocal, int version})>{};
  final Set<String> _deletedLocalPhotoPaths = <String>{};
  Future<void>? _cleanupFuture;
  Future<void>? _interactionCleanupFuture;
  Future<void> Function(Set<String>)? _durableInteractionCleanup;
  final Set<String> _interactionCleanupIds = <String>{};
  final Set<String> _interactionCleanupPaths = <String>{};

  void attachInteractionCleanup(
    void Function(Set<String> removedPhotoIds)? callback,
  ) {
    onPhotosDeletedCommitted = callback;
  }

  void attachDurableInteractionCleanup(
    Future<void> Function(Set<String>) callback,
  ) {
    _durableInteractionCleanup = callback;
  }

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/storage',
  );
  static const String _storageFileName = 'library_state.json';

  static const List<String> defaultCategories = <String>[
    '旅行',
    '日常',
    '纪念日',
    '美食',
  ];

  final List<String> _categories = List<String>.from(defaultCategories);
  ({String oldName, String newName})? _lastRenamedCategory;

  /// 仅在 `renameCategory` 同步派发 `notifyListeners()` 期间携带 `oldName -> newName`，
  /// 供 UI 监听器无缝迁移当前选中的分类而不误退回「全部」。
  ({String oldName, String newName})? get lastRenamedCategory =>
      _lastRenamedCategory;
  final List<AlbumModel> _albums = <AlbumModel>[];
  final List<TrashItemModel> _trashItems = <TrashItemModel>[];
  final List<String> _committedVaultTransferOpIds = <String>[];
  final List<String> _dismissedSmartClusterIds = <String>[];
  static const int _maxTrackedSmartClusterIds = 200;
  final Map<String, List<String>> _heldVaultDeletions =
      <String, List<String>>{};
  final Map<String, DuplicateMergePendingLease> _pendingDuplicateMergeLeases =
      <String, DuplicateMergePendingLease>{};

  Map<String, DuplicateMergePendingLease> get pendingDuplicateMergeLeases =>
      Map<String, DuplicateMergePendingLease>.unmodifiable(
        _pendingDuplicateMergeLeases,
      );
  List<LibraryPhotoEntry>? _orderedPhotoEntries;
  List<LibraryPhotoEntry>? _motionPhotoEntriesCache;
  List<LibraryPhotoEntry>? _publicCouplePhotosCache;
  int _publicCouplePhotosCacheRev = -1;
  List<AlbumModel>? _sortedAlbumsCache;
  List<TrashItemModel>? _sortedTrashCache;
  final Map<String, List<AlbumModel>> _categoryAlbumsCache =
      <String, List<AlbumModel>>{};
  Map<String, AlbumModel>? _albumByIdCache;
  Set<String>? _photoPathCache;
  Set<String>? _mediaPathCache;
  String? _capsuleCacheDateKey;
  int _capsuleCacheLibraryRevision = -1;
  String _capsuleCacheAnniversaryDate = '';
  bool _hasCapsuleCache = false;
  MemoriesCapsulePayload? _capsuleCache;
  String? _capsuleInteractiveDateKey;
  int _capsuleInteractiveLibRev = -1;
  int _capsuleInteractiveIntRev = -1;
  String _capsuleInteractiveAnniversaryDate = '';
  bool _hasCapsuleInteractiveCache = false;
  MemoriesCapsulePayload? _capsuleInteractiveCache;
  String? _nearestAnniversaryCacheDateKey;
  bool _hasNearestAnniversaryCache = false;
  ResolvedAnniversary? _nearestAnniversaryCache;
  final Set<String> _recentlyAddedPhotoIds = <String>{};
  String? _recentlyAddedAlbumId;
  final List<VoidCallback> _snapshotSyncListeners = <VoidCallback>[];
  LocalLibraryMutationListener? onLocalLibraryMutation;
  final List<LocalLibraryMutationListener> _localMutationListeners =
      <LocalLibraryMutationListener>[];

  /// 暗室迁入落盘提交后回调，通知同步桥接层将已入暗室照片与双人同步隔离（不破坏 `LocalLibraryMutationKind` 枚举）。
  void Function(List<String> photoIds)? onPhotosTransferredToVault;
  final List<void Function(List<String> photoIds)> _vaultTransferListeners =
      <void Function(List<String> photoIds)>[];
  bool _suppressLocalMutationNotifications = false;
  int _syncedBatchDepth = 0;
  bool _syncedBatchMutated = false;
  bool _syncedBatchNeedsPaletteHydration = false;

  bool get _hasLocalMutationListeners =>
      !_disposed &&
      !_storageFrozen &&
      !_suppressLocalMutationNotifications &&
      (onLocalLibraryMutation != null || _localMutationListeners.isNotEmpty);

  /// 注册本地图库变更观察者（供 `CoupleLibraryBridge` 按需桥接，单人未注册态零开销）。
  void addLocalMutationListener(LocalLibraryMutationListener listener) {
    if (!_localMutationListeners.contains(listener)) {
      _localMutationListeners.add(listener);
    }
  }

  /// 移除通过 [addLocalMutationListener] 注册的监听器。
  void removeLocalMutationListener(LocalLibraryMutationListener listener) {
    _localMutationListeners.remove(listener);
  }

  /// 注册暗室迁入隔离观察者（支持多观察者安全挂接，互不覆盖）。
  void addPhotosTransferredToVaultListener(
    void Function(List<String> photoIds) listener,
  ) {
    if (!_vaultTransferListeners.contains(listener)) {
      _vaultTransferListeners.add(listener);
    }
  }

  /// 移除通过 [addPhotosTransferredToVaultListener] 注册的监听器。
  void removePhotosTransferredToVaultListener(
    void Function(List<String> photoIds) listener,
  ) {
    _vaultTransferListeners.remove(listener);
  }

  void _emitLocalMutation(LocalLibraryMutationEvent event) {
    if (!_hasLocalMutationListeners) return;
    final direct = onLocalLibraryMutation;
    if (direct != null) {
      try {
        direct(event);
      } catch (_) {
        DiagnosticLogService.instance.record(
          module: 'library_store',
          action: 'emit_local_mutation',
          code: 'listener_error',
        );
      }
    }
    if (_localMutationListeners.isNotEmpty) {
      final listeners = List<LocalLibraryMutationListener>.of(
        _localMutationListeners,
      );
      for (final listener in listeners) {
        try {
          listener(event);
        } catch (_) {
          DiagnosticLogService.instance.record(
            module: 'library_store',
            action: 'emit_local_mutation',
            code: 'listener_error',
          );
        }
      }
    }
  }

  void _emitPhotosTransferredToVault(List<String> photoIds) {
    if (_disposed || _storageFrozen || photoIds.isEmpty) return;
    final direct = onPhotosTransferredToVault;
    if (direct == null && _vaultTransferListeners.isEmpty) return;
    final safeIds = List<String>.unmodifiable(photoIds);
    if (direct != null) {
      try {
        direct(safeIds);
      } catch (_) {
        DiagnosticLogService.instance.record(
          module: 'library_store',
          action: 'vault_transfer_listener',
          code: 'listener_error',
        );
      }
    }
    if (_vaultTransferListeners.isNotEmpty) {
      final listeners = List<void Function(List<String>)>.of(
        _vaultTransferListeners,
      );
      for (final listener in listeners) {
        try {
          listener(safeIds);
        } catch (_) {
          DiagnosticLogService.instance.record(
            module: 'library_store',
            action: 'vault_transfer_listener',
            code: 'listener_error',
          );
        }
      }
    }
  }

  /// 注册图库/外观变动监听器（用于同步脱敏桌面小组件快照与离线提醒调度）。
  void addSnapshotSyncListener(VoidCallback listener) {
    if (!_snapshotSyncListeners.contains(listener)) {
      _snapshotSyncListeners.add(listener);
    }
  }

  /// 移除通过 [addSnapshotSyncListener] 注册的监听器。
  void removeSnapshotSyncListener(VoidCallback listener) {
    _snapshotSyncListeners.remove(listener);
  }

  void _notifySnapshotSyncListeners() {
    if (_disposed || _snapshotSyncListeners.isEmpty) return;
    final snapshot = List<VoidCallback>.of(_snapshotSyncListeners);
    for (final listener in snapshot) {
      listener();
    }
  }

  void _invalidateCapsuleCache() {
    _capsuleCacheDateKey = null;
    _capsuleCacheLibraryRevision = -1;
    _capsuleCacheAnniversaryDate = '';
    _hasCapsuleCache = false;
    _capsuleCache = null;
    _capsuleInteractiveDateKey = null;
    _capsuleInteractiveLibRev = -1;
    _capsuleInteractiveIntRev = -1;
    _capsuleInteractiveAnniversaryDate = '';
    _hasCapsuleInteractiveCache = false;
    _capsuleInteractiveCache = null;
    _nearestAnniversaryCacheDateKey = null;
    _hasNearestAnniversaryCache = false;
    _nearestAnniversaryCache = null;
  }

  void _invalidateQueryCaches() {
    _orderedPhotoEntries = null;
    _motionPhotoEntriesCache = null;
    _publicCouplePhotosCache = null;
    _publicCouplePhotosCacheRev = -1;
    _sortedAlbumsCache = null;
    _sortedTrashCache = null;
    _categoryAlbumsCache.clear();
    _albumByIdCache = null;
    _photoPathCache = null;
    _mediaPathCache = null;
    _invalidateCapsuleCache();
  }

  void _invalidateDerivedCaches() => _invalidateQueryCaches();

  String _coupleLabel = '我 & 你';
  String _anniversaryDate = '';
  final List<AnniversaryItem> _anniversaries = <AnniversaryItem>[];
  String _coupleSignature = '把并肩看过的光影，都收进私人画册';
  LibraryThemePreferences _prefs = const LibraryThemePreferences();
  bool _lastPlatformIsDark = false;
  bool _loaded = false;
  bool _loadFailed = false;
  bool _storageFrozen = false;
  bool _nativeFreezeHeld = false;
  String? _nativeFreezeLeaseId;
  bool _pendingWriteWhileFrozen = false;
  bool _disposed = false;

  Future<void>? _loadFuture;
  Future<bool>? _writeFuture;
  Future<void>? _enterFreezeFuture;
  Future<void> _trashMutationQueue = Future<void>.value();
  Timer? _debounce;
  int _version = 0;
  int _persistedVersion = 0;
  int _reloadEpoch = 0;
  int _freezeEpoch = 0;
  int _preferencesRevision = 0;
  int _libraryRevision = 0;
  int _idSeq = 0;
  bool _hydratingPalettes = false;
  bool _pendingHydration = false;
  String? _priorityAlbumId;

  bool get isLoaded => _loaded;
  bool get loadFailed => _loadFailed;
  bool get isStorageFrozen => _storageFrozen;

  /// A dependent checkpoint can commit only after this snapshot is durable.
  bool get hasUnpersistedChanges =>
      _disposed ||
      _loadFailed ||
      _storageFrozen ||
      _persistedVersion < _version;
  bool get hasPendingFileDeletions => _pendingFileDeletions.isNotEmpty;
  int get pendingFileDeletionCount => _pendingFileDeletions.length;
  bool get hasUnheldPendingFileDeletions => _hasUnheldPendingFileDeletions;
  int get preferencesRevision => _preferencesRevision;
  int get libraryRevision => _libraryRevision;
  ValueListenable<int> get themeSelectionNotifier => _themeSelectionNotifier;
  ValueListenable<int> get libraryRevisionListenable => _libraryRevisionNotifier;
  ValueListenable<int> get preferencesRevisionListenable =>
      _preferencesRevisionNotifier;
  ValueListenable<int> get albumListStructureRevisionListenable =>
      _albumListStructureRevisionNotifier;

  @visibleForTesting
  int get debugTrackedAlbumNotifierCount => _albumRevisionNotifiers.length;

  /// 按相册 ID 订阅局部变更（V12.0 M2 `P-02`）：修改 A 相册时绝不唤醒 B 相册监听者；
  /// 采用按需挂载代理，查询或无效 ID 不建项，监听者全部卸载后自动回收，防止长生命周期泄漏。
  ValueListenable<int> albumRevisionListenable(String albumId) {
    final normalized = albumId.trim();
    return _ScopedLibraryIntValueListenable(
      () => _disposed,
      () {
        final existing = _albumRevisionNotifiers[normalized];
        if (existing != null) {
          return existing;
        }
        final notifier = ValueNotifier<int>(0);
        _albumRevisionNotifiers[normalized] = notifier;
        _albumTrackedSignatures[normalized] = _computeAlbumRevisionSignature(
          normalized,
        );
        return notifier;
      },
      () => _releaseAlbumNotifierIfIdle(normalized),
      () => _albumRevisionNotifiers[normalized]?.value ?? 0,
    );
  }

  int _computeAlbumRevisionSignature(String albumId) {
    final album = albumById(albumId);
    if (album == null) return -1;
    final firstPhotoId = album.photos.isEmpty ? '' : album.photos.first.id;
    final lastPhotoId = album.photos.isEmpty ? '' : album.photos.last.id;
    var photoTouchHash = 0;
    for (var i = 0; i < album.photos.length; i++) {
      final p = album.photos[i];
      photoTouchHash = Object.hash(
        photoTouchHash,
        p.id,
        p.assetPath,
        p.primaryAuraHex,
        p.paletteVersion, p.dateLabel, p.timeLabel, p.resolvedCity, p.location, Object.hashAll(p.customTags),
      );
    }
    return Object.hash(
      album.albumId,
      album.title,
      album.category,
      album.date,
      album.coverPhotoId,
      album.coverAlignmentX,
      album.coverAlignmentY,
      album.coverScale,
      album.photos.length,
      firstPhotoId,
      lastPhotoId,
      photoTouchHash,
    );
  }

  void _syncAlbumListStructureNotifier() {
    if (_disposed) return;
    final sig = Object.hashAll(albums.map((a) => Object.hash(a.albumId, a.isPinned)));
    if (sig != _lastAlbumListStructureSignature) {
      _lastAlbumListStructureSignature = sig;
      _albumListStructureRevisionNotifier.value =
          _albumListStructureRevisionNotifier.value + 1;
    }
  }

  void _releaseAlbumNotifierIfIdle(String albumId) {
    final normalized = albumId.trim();
    if (normalized.isEmpty) return;
    final notifier = _albumRevisionNotifiers[normalized];
    if (notifier != null && !notifier.hasListeners) {
      _albumRevisionNotifiers.remove(normalized);
      _albumTrackedSignatures.remove(normalized);
      notifier.dispose();
    }
  }

  void _syncAlbumRevisionNotifiers({String? onlyAlbumId}) {
    if (_disposed) return;
    _syncAlbumListStructureNotifier();
    if (_albumRevisionNotifiers.isEmpty) return;
    if (onlyAlbumId != null) {
      final normalized = onlyAlbumId.trim();
      final notifier = _albumRevisionNotifiers[normalized];
      if (notifier == null) return;
      if (!notifier.hasListeners) {
        _releaseAlbumNotifierIfIdle(normalized);
        return;
      }
      final nextSig = _computeAlbumRevisionSignature(normalized);
      final prevSig = _albumTrackedSignatures[normalized];
      if (prevSig != nextSig) {
        _albumTrackedSignatures[normalized] = nextSig;
        notifier.value = notifier.value + 1;
        _releaseAlbumNotifierIfIdle(normalized);
      }
      return;
    }
    final keys = _albumRevisionNotifiers.keys.toList(growable: false);
    for (final albumId in keys) {
      final notifier = _albumRevisionNotifiers[albumId];
      if (notifier == null) continue;
      if (!notifier.hasListeners) {
        _releaseAlbumNotifierIfIdle(albumId);
        continue;
      }
      final nextSig = _computeAlbumRevisionSignature(albumId);
      final prevSig = _albumTrackedSignatures[albumId];
      if (prevSig != nextSig) {
        _albumTrackedSignatures[albumId] = nextSig;
        notifier.value = notifier.value + 1;
        _releaseAlbumNotifierIfIdle(albumId);
      }
    }
  }

  Set<String> _collectHeldVaultDeletionPaths() {
    if (_heldVaultDeletions.isEmpty) return const <String>{};
    final held = <String>{};
    for (final paths in _heldVaultDeletions.values) {
      held.addAll(paths);
    }
    return held;
  }

  bool get _hasUnheldPendingFileDeletions {
    if (_pendingFileDeletions.isEmpty) return false;
    final held = _collectHeldVaultDeletionPaths();
    if (held.isEmpty) return true;
    return _pendingFileDeletions.keys.any((path) => !held.contains(path));
  }

  bool hasCommittedVaultTransferOp(String opId) {
    final trimmed = opId.trim();
    if (trimmed.isEmpty) return false;
    return _committedVaultTransferOpIds.contains(trimmed);
  }

  void _recordCommittedVaultTransferOpId(String opId) {
    final trimmed = opId.trim();
    if (trimmed.isEmpty) return;
    _committedVaultTransferOpIds.remove(trimmed);
    _committedVaultTransferOpIds.add(trimmed);
    while (_committedVaultTransferOpIds.length > _maxTrackedVaultTransferOpIds) {
      _committedVaultTransferOpIds.removeAt(0);
    }
  }

  Future<void> clearCommittedVaultTransferOp(String opId) async {
    final trimmed = opId.trim();
    if (trimmed.isEmpty || !_committedVaultTransferOpIds.remove(trimmed)) {
      return;
    }
    _scheduleWrite();
    if (!_storageFrozen) {
      await flushChanges();
    }
  }

  /// F-03 已划走或已一键建册的智能聚类 ID 集合（只读不可变视图）。
  Set<String> get dismissedSmartClusterIds =>
      Set<String>.unmodifiable(_dismissedSmartClusterIds);

  void _recordDismissedSmartClusterId(String clusterId) {
    final trimmed = clusterId.trim();
    if (trimmed.isEmpty) return;
    _dismissedSmartClusterIds.remove(trimmed);
    _dismissedSmartClusterIds.add(trimmed);
    while (_dismissedSmartClusterIds.length > _maxTrackedSmartClusterIds) {
      _dismissedSmartClusterIds.removeAt(0);
    }
  }

  /// F-03 持久化记录已被用户划走或采纳建册的智能成册建议，防止再次弹出。
  void dismissSmartCluster(String clusterId) {
    if (_disposed || _storageFrozen) return;
    final trimmed = clusterId.trim();
    if (trimmed.isEmpty || _dismissedSmartClusterIds.contains(trimmed)) {
      return;
    }
    _recordDismissedSmartClusterId(trimmed);
    _notifyLibraryDataChanged();
    _scheduleWrite();
  }
  String? get lastPersistenceError => lastPersistenceErrorNotifier.value;
  String get coupleLabel => _coupleLabel;
  String get anniversaryDate => _anniversaryDate;
  List<AnniversaryItem> get anniversaries =>
      List<AnniversaryItem>.unmodifiable(_anniversaries);
  List<ResolvedAnniversary> get resolvedAnniversaries =>
      resolveAnniversariesOn(DateTime.now());
  ResolvedAnniversary? get nearestAnniversary {
    final now = DateTime.now();
    final key = _formatDate(now);
    if (_hasNearestAnniversaryCache &&
        _nearestAnniversaryCacheDateKey == key) {
      return _nearestAnniversaryCache;
    }
    final resolved = resolveNearestAnniversaryOn(now);
    _nearestAnniversaryCacheDateKey = key;
    _nearestAnniversaryCache = resolved;
    _hasNearestAnniversaryCache = true;
    return resolved;
  }
  String get coupleSignature => _coupleSignature;
  LibraryThemePreferences get themePreferences => _prefs;
  ThemeAtmosphere get themeAtmosphere => _prefs.themeAtmosphere;
  GalleryThemeId get galleryTheme => _prefs.galleryTheme;
  ThemeScheduleMode get themeScheduleMode => _prefs.themeScheduleMode;
  GalleryThemeId get dayThemeId => _prefs.dayThemeId;
  GalleryThemeId get nightThemeId => _prefs.nightThemeId;
  int get dayStartMinutes => _prefs.dayStartMinutes;
  int get nightStartMinutes => _prefs.nightStartMinutes;

  /// 解析当前有效主题：统一汇总手动、跟随系统与定时昼夜策略。
  GalleryThemeId effectiveGalleryTheme({
    Brightness? platformBrightness,
    DateTime? now,
  }) {
    final isSystemDark = platformBrightness != null
        ? platformBrightness == Brightness.dark
        : _lastPlatformIsDark;
    return _prefs.effectiveGalleryTheme(
      isSystemDark: isSystemDark,
      now: now,
    );
  }

  GalleryThemePack get activeThemePack =>
      GalleryThemePack.of(effectiveGalleryTheme());
  bool get ambientTintEnabled => _prefs.ambientTintEnabled;
  bool get hasSeenIntro => _prefs.hasSeenIntro;
  bool get motionSoundEnabled => _prefs.motionSoundEnabled;
  bool get spaceSaverEnabled => _prefs.spaceSaverEnabled;
  String? get dismissedCapsuleDate => _prefs.dismissedCapsuleDate;
  bool get alwaysShowIntroRitual => _prefs.alwaysShowIntroRitual;
  String? get lastAnniversaryIntroDate => _prefs.lastAnniversaryIntroDate;
  bool get pinchDetentSoundEnabled => _prefs.pinchDetentSoundEnabled;
  bool get viewerDoubleTapZooms => _prefs.viewerDoubleTapZooms;
  bool get privacyRecentsBlurEnabled => _prefs.privacyRecentsBlurEnabled;
  bool get highContrastTextEnabled => _prefs.highContrastTextEnabled;
  bool get vaultFaceDownLockEnabled => _prefs.vaultFaceDownLockEnabled;
  String get clockFaceStyleId => _prefs.clockFaceStyleId;
  bool get clockShowSeconds => _prefs.clockShowSeconds;
  bool get clockAnniversaryEnabled => _prefs.clockAnniversaryEnabled;
  bool get clockChargingAutoEnabled => _prefs.clockChargingAutoEnabled;

  bool get clockAvoidFaceEnabled => _prefs.clockAvoidFaceEnabled;
  int get clockSlideIntervalSeconds => _prefs.clockSlideIntervalSeconds;
  String? get clockAlbumFilterId => _prefs.clockAlbumFilterId;
  String? get recentlyAddedAlbumId => _recentlyAddedAlbumId;

  /// 判断今天是否命中纪念日且当日尚未展示过开场仪式。
  bool shouldShowAnniversaryIntroToday([DateTime? now]) {
    final today = now ?? DateTime.now();
    var hasAnniversaryToday = resolveAnniversariesOn(
      today,
    ).any((resolved) => resolved.daysUntil == 0);
    if (!hasAnniversaryToday && _anniversaryDate.isNotEmpty) {
      final start = _parseDate(_anniversaryDate);
      if (start != null) {
        final targetDay =
            (!AlbumCrudHelper.isLeapYear(today.year) &&
                start.month == 2 &&
                start.day == 29)
            ? 28
            : start.day;
        if (today.year >= start.year &&
            today.month == start.month &&
            today.day == targetDay) {
          hasAnniversaryToday = true;
        }
      }
    }
    return _prefs.shouldShowAnniversaryIntroToday(
      hasAnniversaryToday: hasAnniversaryToday,
      now: today,
    );
  }

  /// 记录今日纪念日开场仪式已播毕并持久化。
  void markAnniversaryIntroShownToday([DateTime? now]) {
    final next = _prefs.markAnniversaryIntroShownToday(now);
    if (identical(next, _prefs)) return;
    _prefs = next;
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setAlwaysShowIntroRitual(bool enabled) {
    if (_prefs.alwaysShowIntroRitual == enabled) return;
    _prefs = _prefs.copyWith(alwaysShowIntroRitual: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setPinchDetentSoundEnabled(bool enabled) {
    if (_prefs.pinchDetentSoundEnabled == enabled) return;
    _prefs = _prefs.copyWith(pinchDetentSoundEnabled: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setViewerDoubleTapZooms(bool enabled) {
    if (_prefs.viewerDoubleTapZooms == enabled) return;
    _prefs = _prefs.copyWith(viewerDoubleTapZooms: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setPrivacyRecentsBlurEnabled(bool enabled) {
    if (_prefs.privacyRecentsBlurEnabled == enabled) return;
    _prefs = _prefs.copyWith(privacyRecentsBlurEnabled: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setHighContrastTextEnabled(bool enabled) {
    if (_prefs.highContrastTextEnabled == enabled) return;
    _prefs = _prefs.copyWith(highContrastTextEnabled: enabled);
    _notifyThemeSelectionChanged();
    _scheduleWrite();
  }

  void setVaultFaceDownLockEnabled(bool enabled) {
    if (_prefs.vaultFaceDownLockEnabled == enabled) return;
    _prefs = _prefs.copyWith(vaultFaceDownLockEnabled: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setClockFaceStyleId(String styleId) {
    final normalized = LibraryThemePreferences.normalizeClockFaceStyleId(
      styleId,
    );
    if (_prefs.clockFaceStyleId == normalized) return;
    _prefs = _prefs.copyWith(clockFaceStyleId: normalized);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setClockShowSeconds(bool enabled) {
    if (_prefs.clockShowSeconds == enabled) return;
    _prefs = _prefs.copyWith(clockShowSeconds: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setClockAnniversaryEnabled(bool enabled) {
    if (_prefs.clockAnniversaryEnabled == enabled) return;
    _prefs = _prefs.copyWith(clockAnniversaryEnabled: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setClockChargingAutoEnabled(bool enabled) {
    if (_prefs.clockChargingAutoEnabled == enabled) return;
    _prefs = _prefs.copyWith(clockChargingAutoEnabled: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setClockAvoidFaceEnabled(bool enabled) {
    if (_prefs.clockAvoidFaceEnabled == enabled) return;
    _prefs = _prefs.copyWith(clockAvoidFaceEnabled: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setClockSlideIntervalSeconds(int seconds) {
    final normalized =
        LibraryThemePreferences.normalizeClockSlideIntervalSeconds(seconds);
    if (_prefs.clockSlideIntervalSeconds == normalized) return;
    _prefs = _prefs.copyWith(clockSlideIntervalSeconds: normalized);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setClockAlbumFilterId(String? filterId) {
    final normalized = LibraryThemePreferences.normalizeClockAlbumFilterId(
      filterId,
    );
    if (_prefs.clockAlbumFilterId == normalized) return;
    _prefs = normalized == null
        ? _prefs.copyWith(clearClockAlbumFilterId: true)
        : _prefs.copyWith(clockAlbumFilterId: normalized);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void clearPersistenceError() {
    if (!_disposed) {
      lastPersistenceErrorNotifier.value = null;
    }
  }

  void setPendingImportFiles(List<String> files) {
    if (!_disposed) {
      final frozen = List<String>.unmodifiable(files);
      pendingImportFilesNotifier.value = frozen;
      pendingImportBannerNotifier.value = pendingImportBannerNotifier.value
          .copyWith(stagingFiles: frozen);
    }
  }

  void setPendingImportBannerState(PendingImportBannerState next) {
    if (!_disposed) {
      pendingImportFilesNotifier.value = List<String>.unmodifiable(
        next.stagingFiles,
      );
      pendingImportBannerNotifier.value = next;
    }
  }

  void clearPendingImportFiles() {
    if (!_disposed) {
      pendingImportFilesNotifier.value = const <String>[];
      pendingImportBannerNotifier.value = PendingImportBannerState.empty;
    }
  }

  /// 仅通知外观/偏好类监听者更新，不使全库排序、媒体路径与检索缓存失效。
  void _notifyPreferencesChanged() {
    _preferencesRevision++;
    if (!_disposed) {
      _preferencesRevisionNotifier.value = _preferencesRevision;
      super.notifyListeners();
      _notifySnapshotSyncListeners();
    }
  }

  /// 仅通知主题/氛围/昼夜策略变更：递增 `preferencesRevision` 与 `themeSelectionNotifier`，
  /// 绝不递增 `libraryRevision` 或使图库查询缓存失效，供顶层主题壳精准刷新。
  void _notifyThemeSelectionChanged() {
    _preferencesRevision++;
    if (!_disposed) {
      _preferencesRevisionNotifier.value = _preferencesRevision;
      _themeSelectionNotifier.value = _themeSelectionNotifier.value + 1;
      super.notifyListeners();
      _notifySnapshotSyncListeners();
    }
  }

  /// 通知图库内容（相册、照片、回收站、分类等）发生变更，使查询缓存失效并递增版本号。
  void _notifyLibraryDataChanged() {
    _libraryRevision++;
    _invalidateQueryCaches();
    if (!_disposed) {
      _libraryRevisionNotifier.value = _libraryRevision;
      _syncAlbumRevisionNotifiers();
      super.notifyListeners();
      _notifySnapshotSyncListeners();
    }
  }

  /// 计算从纪念日起至今的相伴天数（含当天，至少 1 天）；若未设置或格式无效则返回 null。
  int? get togetherDays => togetherDaysOn(DateTime.now());

  /// 计算截至指定日期 [now] 的相伴天数（含当天，至少 1 天），供全屏时钟跨午夜实时刷新。
  int? togetherDaysOn(DateTime now) {
    return civilDayCount(_anniversaryDate, now);
  }

  static int? civilDayCount(String date, DateTime now) =>
      AlbumCrudHelper.civilDayCount(date, now);

  /// 计算距离下一个百天或周年纪念日的友好摘要。
  String? get nextMilestoneSummary => nextMilestoneSummaryOn(DateTime.now());

  String? nextMilestoneSummaryOn(DateTime now) =>
      AlbumCrudHelper.nextMilestoneSummaryOn(_anniversaryDate, now);

  static DateTime? _parseDate(String raw) => AlbumCrudHelper.parseDate(raw);

  /// 校验并格式化纪念日日期为 `YYYY.MM.DD`；非法日期（如 `2023.02.29`）返回 `null`。
  static String? normalizeAnniversaryDate(String raw) =>
      AlbumCrudHelper.normalizeAnniversaryDate(raw);

  /// 计算主纪念日对应的公历日期串（公历直接返回原串，农历自动换算为对应公历串以兼容相伴天数统计）。
  static String _resolvePrimarySolarDateString(AnniversaryItem item) =>
      AlbumCrudHelper.resolvePrimarySolarDateString(item);

  /// 查询指定公历年月内落在每一天的公/农历纪念日（供「拾光」手账月历高亮使用）。
  Map<int, List<ResolvedAnniversary>> resolveAnniversariesInMonth(
    int year,
    int month,
  ) => AlbumCrudHelper.resolveAnniversariesInMonth(_anniversaries, year, month);

  /// 按「离 `now` 最近」规则计算并排序全部纪念日。
  List<ResolvedAnniversary> resolveAnniversariesOn(DateTime now) =>
      AlbumCrudHelper.resolveAnniversariesOn(_anniversaries, now);

  /// O(K) 单遍扫描返回相对于 `now` 最近的一条纪念日；若无纪念日则返回 `null`。
  ResolvedAnniversary? resolveNearestAnniversaryOn(DateTime now) =>
      AlbumCrudHelper.resolveNearestAnniversaryOn(_anniversaries, now);

  List<String> get categories => List<String>.unmodifiable(_categories);

  /// 统计各分类下的相册数与照片数（委托纯逻辑 [AlbumCrudHelper.computeCategoryStats]）。
  Map<String, ({int albumCount, int photoCount})> categoryStats() =>
      AlbumCrudHelper.computeCategoryStats(albums, _categories);

  AlbumSortMode _sortMode = AlbumSortMode.recentlyUpdated;
  List<String> _orderIds = const [];
  Set<String> _hiddenSearchIds = {};
  List<AlbumModel> get albums {
    final cached = _sortedAlbumsCache;
    if (cached != null) return cached;
    return _sortedAlbumsCache = AlbumOrderHelper.sortAlbums(_albums, mode: _sortMode, customOrderIds: _orderIds);
  }

  bool isRecentlyAddedPhoto(String photoId) =>
      _recentlyAddedPhotoIds.contains(photoId);

  void clearRecentlyAddedMarkers() {
    _recentlyAddedPhotoIds.clear();
    _recentlyAddedAlbumId = null;
  }

  Future<void> load({AlbumModel? initialSeedAlbum}) {
    final existing = _loadFuture;
    if (existing != null) return existing;
    final future = _read(initialSeedAlbum);
    _loadFuture = future;
    return future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        if (identical(_loadFuture, future)) _loadFuture = null;
        _loadFailed = true;
        Error.throwWithStackTrace(error, stack);
      },
    );
  }

  Future<void> _releaseNativeFreezeIfHeld() async {
    if (!_nativeFreezeHeld) return;
    final leaseId = _nativeFreezeLeaseId;
    _nativeFreezeHeld = false;
    _nativeFreezeLeaseId = null;
    try {
      if (leaseId != null && leaseId.isNotEmpty) {
        await _channel.invokeMethod<Object?>(
          'exitStorageFreeze',
          <String, Object?>{'leaseId': leaseId},
        );
      } else {
        await _channel.invokeMethod<Object?>('exitStorageFreeze');
      }
    } on MissingPluginException {
      // Safe no-op in pure Dart / test environments.
    } on PlatformException {
      // Continue unlocking Dart store even if native channel reports error.
    }
  }

  /// 同步恢复本地冻结标记、后台取色及待写快照调度（严禁在进入冻结 Future 内 await 自身造成死锁）。
  void _restoreLocalFreezeStateSync() {
    _nativeFreezeHeld = false;
    _nativeFreezeLeaseId = null;
    if (!_storageFrozen) return;
    _storageFrozen = false;
    PhotoPaletteExtractor.setPaused(false);
    if (_disposed) return;
    if (_pendingWriteWhileFrozen || _persistedVersion < _version) {
      _pendingWriteWhileFrozen = false;
      _scheduleWrite(bumpVersion: false);
    }
    if (_loaded) {
      unawaited(_hydratePalettes());
    }
  }

  /// 备份导出/恢复前进入排他存储冻结：取消防抖、等待在途写盘与清理、暂停后台取色并严格校验原生存储闸门返回 `true`。
  /// 并发重入复用同一个在途 Future，杜绝未等原生冻结完成即抢跑返回；
  /// 若原生返回 `false`/`null` 或抛异常，则立即同步恢复本地态并抛出 [StorageFreezeException]。
  Future<void> beginExclusiveStorageFreeze() {
    final inFlight = _enterFreezeFuture;
    if (inFlight != null) return inFlight;
    final future = _beginExclusiveStorageFreezeImpl();
    _enterFreezeFuture = future;
    return future.whenComplete(() {
      if (identical(_enterFreezeFuture, future)) {
        _enterFreezeFuture = null;
      }
    });
  }

  Future<void> _beginExclusiveStorageFreezeImpl() async {
    ++_freezeEpoch;
    _storageFrozen = true;
    PhotoPaletteExtractor.setPaused(true);
    _debounce?.cancel();
    _debounce = null;
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {
        // Ignore stale write failure while entering freeze.
      }
    }
    final inFlightCleanup = _cleanupFuture;
    if (inFlightCleanup != null) {
      try {
        await inFlightCleanup;
      } catch (_) {}
    }
    final inFlightInteraction = _interactionCleanupFuture;
    if (inFlightInteraction != null) {
      try {
        await inFlightInteraction;
      } catch (_) {}
    }
    if (_nativeFreezeHeld) return;
    try {
      Object? result;
      var fellBackToLegacy = false;
      try {
        result = await _channel.invokeMethod<Object?>(
          'enterStorageFreezeLease',
          const <String, Object?>{'reason': 'library_store_exclusive_freeze'},
        );
      } on MissingPluginException {
        fellBackToLegacy = true;
      }
      if (fellBackToLegacy || result == null) {
        result = await _channel.invokeMethod<Object?>('enterStorageFreeze');
      }
      if (result is Map) {
        if (result['ok'] == true) {
          final rawLease = result['leaseId'];
          _nativeFreezeLeaseId =
              rawLease is String && rawLease.trim().isNotEmpty
              ? rawLease.trim()
              : null;
          _nativeFreezeHeld = true;
          return;
        }
      } else if (result == true) {
        _nativeFreezeLeaseId = null;
        _nativeFreezeHeld = true;
        return;
      }
      _restoreLocalFreezeStateSync();
      DiagnosticLogService.instance.record(
        module: 'library_store',
        action: 'freeze',
        code: 'storage_busy',
      );
      throw const StorageFreezeException(
        '存储正忙，稍后重试',
        errorCode: 'storage_busy',
      );
    } on StorageFreezeException {
      rethrow;
    } on MissingPluginException catch (error) {
      _restoreLocalFreezeStateSync();
      DiagnosticLogService.instance.record(
        module: 'library_store',
        action: 'freeze',
        code: 'unsupported',
      );
      throw StorageFreezeException(
        DiagnosticLogService.describeStructuredError('unsupported'),
        errorCode: 'unsupported',
        cause: error,
      );
    } on PlatformException catch (error) {
      _restoreLocalFreezeStateSync();
      final rawCode = error.code.trim();
      final safeCode = rawCode.isNotEmpty
          ? DiagnosticLogService.sanitizeToken(rawCode, fallback: 'io_error')
          : 'io_error';
      DiagnosticLogService.instance.record(
        module: 'library_store',
        action: 'freeze',
        code: safeCode,
      );
      throw StorageFreezeException(
        DiagnosticLogService.describeStructuredError(safeCode),
        errorCode: safeCode,
        cause: error,
      );
    } catch (error) {
      _restoreLocalFreezeStateSync();
      DiagnosticLogService.instance.record(
        module: 'library_store',
        action: 'freeze',
        code: 'io_error',
      );
      throw StorageFreezeException(
        DiagnosticLogService.describeStructuredError('io_error'),
        errorCode: 'io_error',
        cause: error,
      );
    }
  }

  /// 解除排他存储冻结，幂等成对释放原生存储闸门与恢复后台取色，若冻结期间有挂起修改则重新调度写盘。
  Future<void> endExclusiveStorageFreeze() async {
    final inFlightEnter = _enterFreezeFuture;
    if (inFlightEnter != null) {
      try {
        await inFlightEnter;
      } catch (_) {}
    }
    await _releaseNativeFreezeIfHeld();
    _restoreLocalFreezeStateSync();
  }

  /// 离线整库备份恢复后从磁盘重新加载完整图库状态，并彻底清理图像与取色缓存。
  Future<void> reloadFromDisk() async {
    final reloadEpoch = ++_reloadEpoch;
    _debounce?.cancel();
    _debounce = null;
    final inFlightEnter = _enterFreezeFuture;
    if (inFlightEnter != null) {
      try {
        await inFlightEnter;
      } catch (_) {}
    }
    final inFlightWrite = _writeFuture;
    if (inFlightWrite != null) {
      try {
        await inFlightWrite;
      } catch (_) {
        // Ignore stale write failure before replacing state from restored disk.
      }
    }
    final inFlightCleanup = _cleanupFuture;
    if (inFlightCleanup != null) {
      try {
        await inFlightCleanup;
      } catch (_) {}
    }
    final inFlightInteraction = _interactionCleanupFuture;
    if (inFlightInteraction != null) {
      try {
        await inFlightInteraction;
      } catch (_) {}
    }
    if (reloadEpoch != _reloadEpoch) return;
    // 在重新读取新库前必先释放原生排他冻结闸门，防止 readDetailed 被 restore_in_progress 永久拒杀。
    await _releaseNativeFreezeIfHeld();
    if (reloadEpoch != _reloadEpoch) return;
    _storageFrozen = false;
    _pendingWriteWhileFrozen = false;
    PhotoPaletteExtractor.setPaused(false);
    _sortMode = AlbumSortMode.recentlyUpdated;
    _orderIds = const [];
    _albums.clear();
    _trashItems.clear();
    _committedVaultTransferOpIds.clear();
    _dismissedSmartClusterIds.clear();
    _heldVaultDeletions.clear();
    _pendingDuplicateMergeLeases.clear();
    _categories
      ..clear()
      ..addAll(defaultCategories);
    _pendingFileDeletions.clear();
    _pendingInteractionCleanups.clear();
    _deletedLocalPhotoPaths.clear();
    _interactionCleanupIds.clear();
    _interactionCleanupPaths.clear();
    _recentlyAddedPhotoIds.clear();
    _recentlyAddedAlbumId = null;
    _coupleLabel = '我 & 你';
    _anniversaryDate = '';
    _anniversaries.clear();
    _coupleSignature = '把并肩看过的光影，都收进私人画册';
    _prefs = const LibraryThemePreferences();
    _priorityAlbumId = null;
    _version = 0;
    _persistedVersion = 0;
    _loaded = false;
    _loadFailed = false;
    _loadFuture = null;
    if (!_disposed) {
      lastPersistenceErrorNotifier.value = null;
    }
    _libraryRevision++;
    _invalidateQueryCaches();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    PhotoPaletteExtractor.clearCache();
    await load();
  }

  static Future<Object?> _decodeJsonInIsolate(String raw) =>
      Isolate.run(() => jsonDecode(raw));

  void _recordPersistenceError({required String action, required String code}) {
    final safeCode = DiagnosticLogService.sanitizeToken(
      code,
      fallback: 'io_error',
    );
    DiagnosticLogService.instance.record(
      module: 'library_store',
      action: action,
      code: safeCode,
    );
    if (!_disposed) {
      lastPersistenceErrorNotifier.value = safeCode;
    }
  }

  Future<String?> _invokeReadRaw() async {
    const args = <String, dynamic>{'fileName': _storageFileName};
    if (_useDetailedStorage) {
      try {
        final detailed = await _channel.invokeMethod<Object?>(
          'readDetailed',
          args,
        );
        if (detailed is Map) {
          final ok = detailed['ok'];
          final rawErrorCode = detailed['errorCode'];
          final errorCode = rawErrorCode?.toString().trim();
          final exists = detailed['exists'];
          if (ok == false && errorCode != 'not_found') {
            final resolvedCode = (errorCode != null && errorCode.isNotEmpty)
                ? errorCode
                : 'io_error';
            _recordPersistenceError(action: 'read', code: resolvedCode);
            throw StorageReadException(errorCode: resolvedCode);
          }
          if (exists == false) {
            return null;
          }
          final content = detailed['content'];
          if (exists == true && content is! String) {
            _recordPersistenceError(action: 'read', code: 'io_error');
            throw const StorageReadException(errorCode: 'io_error');
          }
          return content is String ? content : null;
        }
        if (detailed is String) {
          return detailed;
        }
      } on MissingPluginException {
        // Fall through to legacy read channel.
      }
    }
    return _channel.invokeMethod<String>('read', args);
  }

  Future<void> _read(AlbumModel? initialSeedAlbum) async {
    String? raw;
    try {
      raw = await _invokeReadRaw();
    } on MissingPluginException {
      // Preserve the demo fallback when the platform channel is unavailable.
    }

    var cleanedLegacyDemo = false;
    if (raw != null) {
      final Object? decoded;
      if (_canUseBackgroundIsolate() &&
          raw.length >= isolateDecodeByteThreshold) {
        Object? isolateDecoded;
        try {
          isolateDecoded = await _decodeJsonInIsolate(raw);
        } catch (_) {
          isolateDecoded = null;
        }
        decoded = isolateDecoded ?? jsonDecode(raw);
      } else {
        decoded = jsonDecode(raw);
      }
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid library state');
      }
      _sortMode = AlbumSortMode.fromWireName(decoded['albumSortMode']?.toString());
      final ids = decoded['customAlbumOrderIds'];
      _orderIds = ids is List ? List.unmodifiable(ids.whereType<String>()) : const [];
      final rawAlbums = decoded['albums'];
      final rawTrashItems = decoded['trashItems'];
      final rawCats = decoded['categories'];
      final pending = decoded['pendingFileDeletions'];
      final pendingInteractions = decoded['pendingInteractionCleanups'];
      final committedVaultOps = decoded['committedVaultTransferOpIds'];
      final heldVaultDeletions = decoded['heldVaultDeletions'];
      if (rawAlbums is! List ||
          (rawTrashItems != null && rawTrashItems is! List) ||
          (committedVaultOps != null &&
              (committedVaultOps is! List ||
                  committedVaultOps.any((op) => op is! String))) ||
          (heldVaultDeletions != null &&
              (heldVaultDeletions is! Map ||
                  heldVaultDeletions.entries.any(
                    (entry) =>
                        entry.key is! String ||
                        (entry.key as String).trim().isEmpty ||
                        entry.value is! List ||
                        (entry.value as List).any((p) => p is! String),
                  ))) ||
          (pending != null &&
              (pending is! List ||
                  pending.any((p) => p is! String || p.isEmpty))) ||
          (pendingInteractions != null &&
              (pendingInteractions is! List ||
                  pendingInteractions.any(
                    (item) =>
                        item is! Map ||
                        item['id'] is! String ||
                        (item['id'] as String).isEmpty ||
                        item['path'] is! String ||
                        item['isLocal'] is! bool,
                  ))) ||
          (rawCats != null &&
              (rawCats is! List || rawCats.any((value) => value is! String))) ||
          (decoded['coupleLabel'] != null &&
              decoded['coupleLabel'] is! String) ||
          (decoded['hasSeenIntro'] != null &&
              decoded['hasSeenIntro'] is! bool)) {
        throw const FormatException('Invalid library fields');
      }
      final parsedAlbums = rawAlbums.map((value) {
        if (value is! Map<String, dynamic>) {
          throw const FormatException('Invalid album');
        }
        return AlbumModel.fromJson(value);
      }).toList();
      final parsedTrashItems = <TrashItemModel>[];
      if (rawTrashItems is List) {
        for (final value in rawTrashItems) {
          if (value is! Map<String, dynamic>) {
            throw const FormatException('Invalid trash item');
          }
          final parsed = TrashItemModel.fromJson(value);
          if (parsed.id.isNotEmpty) {
            parsedTrashItems.add(parsed);
          }
        }
      }
      final cleanedAlbums = <AlbumModel>[];
      for (final album in parsedAlbums) {
        final keptPhotos = album.photos
            .where((photo) => !photo.assetPath.startsWith('assets/photos/'))
            .toList(growable: false);
        final removedDemo = keptPhotos.length != album.photos.length;
        if (removedDemo) {
          cleanedLegacyDemo = true;
        }
        if (album.albumId == 'seaside_20260919' && keptPhotos.isEmpty) {
          cleanedLegacyDemo = true;
          continue;
        }
        if (removedDemo) {
          final hasCover = keptPhotos.any(
            (photo) => photo.id == album.coverPhotoId,
          );
          cleanedAlbums.add(
            album.copyWith(
              photos: keptPhotos,
              coverPhotoId: hasCover
                  ? album.coverPhotoId
                  : (keptPhotos.isNotEmpty ? keptPhotos.first.id : ''),
            ),
          );
        } else {
          cleanedAlbums.add(album);
        }
      }
      final parsedCategories = rawCats == null
          ? List<String>.from(defaultCategories)
          : LinkedHashSet<String>.from(
              (rawCats as List)
                  .cast<String>()
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty && s != '全部'),
            ).toList();
      final savedCouple = decoded['coupleLabel'] as String?;
      _categories
        ..clear()
        ..addAll(parsedCategories);
      _albums
        ..clear()
        ..addAll(cleanedAlbums);
      _trashItems
        ..clear()
        ..addAll(parsedTrashItems);
      _committedVaultTransferOpIds.clear();
      if (committedVaultOps is List) {
        for (final op in committedVaultOps.cast<String>()) {
          _recordCommittedVaultTransferOpId(op);
        }
      }
      _dismissedSmartClusterIds.clear();
      final dismissedClusters = decoded['dismissedSmartClusterIds'];
      if (dismissedClusters is List) {
        for (final id in dismissedClusters.whereType<String>()) {
          _recordDismissedSmartClusterId(id);
        }
      }
      _heldVaultDeletions.clear();
      if (heldVaultDeletions is Map) {
        for (final entry in heldVaultDeletions.entries) {
          final opId = (entry.key as String).trim();
          final paths = (entry.value as List)
              .cast<String>()
              .map((p) => p.trim())
              .where((p) => p.isNotEmpty && !p.startsWith('assets/'))
              .toList(growable: false);
          if (opId.isNotEmpty && paths.isNotEmpty) {
            _heldVaultDeletions[opId] = paths;
          }
        }
      }
      _pendingDuplicateMergeLeases.clear();
      final rawPendingLeases = decoded['pendingDuplicateMergeLeases'];
      if (rawPendingLeases is List) {
        for (final item in rawPendingLeases) {
          final lease = DuplicateMergePendingLease.tryFromJson(item);
          if (lease != null) {
            _pendingDuplicateMergeLeases[lease.mergeOpId] = lease;
          }
        }
      }
      if (pending is List) {
        for (final path in pending.cast<String>()) {
          _pendingFileDeletions[path] = 0;
        }
      }
      if (pendingInteractions is List) {
        for (final item in pendingInteractions) {
          _pendingInteractionCleanups[item['id'] as String] = (
            path: item['path'] as String,
            isLocal: item['isLocal'] as bool,
            version: 0,
          );
        }
      }
      if (savedCouple != null && savedCouple.trim().isNotEmpty) {
        final trimmed = savedCouple.trim();
        if (cleanedLegacyDemo &&
            _albums.isEmpty &&
            trimmed == '小满 & 阿泽') {
          _coupleLabel = '我 & 你';
        } else {
          _coupleLabel = trimmed;
        }
      }
      final savedAnniversary = decoded['anniversaryDate'];
      final trimmedLegacyAnniversary =
          savedAnniversary is String ? savedAnniversary.trim() : '';
      final rawAnniversaries = decoded['anniversaries'];
      _anniversaries.clear();
      if (rawAnniversaries is List) {
        final seenIds = <String>{};
        var hasPrimary = false;
        for (final entry in rawAnniversaries) {
          final parsed = AnniversaryItem.tryFromJson(
            entry,
            normalizeDate: normalizeAnniversaryDate,
          );
          if (parsed == null || !seenIds.add(parsed.id)) continue;
          final effectivePrimary = parsed.isPrimary && !hasPrimary;
          if (effectivePrimary) hasPrimary = true;
          _anniversaries.add(
            effectivePrimary == parsed.isPrimary
                ? parsed
                : parsed.copyWith(isPrimary: false),
          );
        }
        final primaryIdx = _anniversaries.indexWhere((e) => e.isPrimary);
        _anniversaryDate = primaryIdx >= 0
            ? _resolvePrimarySolarDateString(_anniversaries[primaryIdx])
            : '';
      } else {
        final normalizedLegacy = normalizeAnniversaryDate(
          trimmedLegacyAnniversary,
        );
        if (normalizedLegacy != null) {
          _anniversaryDate = normalizedLegacy;
          _anniversaries.add(
            AnniversaryItem(
              id: 'primary_together',
              title: '在一起',
              date: normalizedLegacy,
              repeatYearly: true,
              isPrimary: true,
            ),
          );
        } else {
          // 清理老版本非法脏串，避免阻塞后续主纪念日逻辑
          _anniversaryDate = '';
        }
      }
      final savedSignature = decoded['coupleSignature'];
      if (savedSignature is String && savedSignature.trim().isNotEmpty) {
        _coupleSignature = savedSignature.trim();
      }
      _prefs = LibraryThemePreferences.fromJson(
        decoded,
        preserveHasSeenIntro: _prefs.hasSeenIntro,
      );
      final String? loadedClockFilter = _prefs.clockAlbumFilterId;
      if (loadedClockFilter != null &&
          loadedClockFilter != LibraryThemePreferences.clockFavoritesFilterId &&
          !_albums.any((a) => a.albumId == loadedClockFilter)) {
        _prefs = _prefs.copyWith(clearClockAlbumFilterId: true);
        cleanedLegacyDemo = true;
      }
    } else if (_albums.isEmpty && initialSeedAlbum != null) {
      _coupleLabel = initialSeedAlbum.coupleLabel.trim().isNotEmpty
          ? initialSeedAlbum.coupleLabel
          : _coupleLabel;
      _albums.add(
        initialSeedAlbum.copyWith(
          category: '旅行',
          isPinned: true,
          createdAtMs: initialSeedAlbum.createdAtMs > 0
              ? initialSeedAlbum.createdAtMs
              : 1790000000000,
        ),
      );
    }
    _libraryRevision++;
    _invalidateQueryCaches();
    _loaded = true;
    _loadFailed = false;
    if (!_disposed) {
      lastPersistenceErrorNotifier.value = null;
    }
    if (cleanedLegacyDemo) {
      _scheduleWrite();
    }
    if (!_disposed) {
      _themeSelectionNotifier.value = _themeSelectionNotifier.value + 1;
      super.notifyListeners();
      unawaited(_hydratePalettes());
      if (_pendingFileDeletions.isNotEmpty ||
          _pendingInteractionCleanups.isNotEmpty) {
        unawaited(
          Future<void>(() async {
            try {
              await retryPendingDeletion();
            } catch (_) {
              // Keep the persisted journal for a later retry.
            }
          }),
        );
      }
    }
  }

  /// 将当前浏览相册排入取色队列最高优先级。
  void prioritizeAlbumPalette(String albumId) {
    _priorityAlbumId = albumId;
    if (_loaded && !_disposed && !_storageFrozen) {
      unawaited(_hydratePalettes());
    }
  }

  /// 低优维护任务：将旧版本（paletteVersion < currentPaletteVersion）或缺失色板的照片分批升级至最新取色版本。
  Future<int> upgradeLegacyPalettes() async {
    if (_disposed || _storageFrozen || !_loaded) return 0;
    return _runPaletteHydrationPass(includeLegacyPaletteVersion: true);
  }

  Future<void> _hydratePalettes() async {
    if (_disposed || _storageFrozen) return;
    if (_hydratingPalettes) {
      _pendingHydration = true;
      return;
    }
    _hydratingPalettes = true;
    try {
      do {
        _pendingHydration = false;
        await _runPaletteHydrationPass(includeLegacyPaletteVersion: false);
      } while (_pendingHydration && !_disposed && !_storageFrozen);
    } finally {
      _hydratingPalettes = false;
    }
  }

  List<({String albumId, PhotoItem photo})> _collectPaletteTargets({
    required bool includeLegacyPaletteVersion,
  }) {
    final seen = <String>{};
    final result = <({String albumId, PhotoItem photo})>[];

    bool needsExtraction(PhotoItem photo) {
      if (photo.isLightTone == null) return true;
      return includeLegacyPaletteVersion &&
          photo.paletteVersion < PhotoItem.currentPaletteVersion;
    }

    void addTarget(AlbumModel album, PhotoItem photo) {
      if (!needsExtraction(photo)) return;
      final key = '${album.albumId}::${photo.id}::${photo.assetPath}';
      if (seen.add(key)) {
        result.add((albumId: album.albumId, photo: photo));
      }
    }

    final priorityId = _priorityAlbumId;
    if (priorityId != null) {
      final priorityAlbum = albumById(priorityId);
      if (priorityAlbum != null) {
        final cover = priorityAlbum.coverPhotoOrNull;
        if (cover != null) addTarget(priorityAlbum, cover);
        for (final photo in priorityAlbum.photos) {
          addTarget(priorityAlbum, photo);
        }
      }
    }

    for (final album in _albums) {
      final cover = album.coverPhotoOrNull;
      if (cover != null) addTarget(album, cover);
    }

    for (final album in _albums) {
      for (final photo in album.photos) {
        addTarget(album, photo);
      }
    }

    return result;
  }

  /// 仅原地同步色板更新涉及的已构建引用，避免单张取色触发全库排序、路径集与胶囊缓存失效。
  void _syncAlbumPaletteSnapshotInPlace(
    AlbumModel updatedAlbum,
    PhotoItem updatedPhoto,
  ) {
    final albumId = updatedAlbum.albumId;
    final byId = _albumByIdCache;
    if (byId != null) {
      byId[albumId] = updatedAlbum;
    }
    final sortedAlbums = _sortedAlbumsCache;
    if (sortedAlbums != null) {
      final idx = sortedAlbums.indexWhere((a) => a.albumId == albumId);
      if (idx >= 0) {
        final copy = List<AlbumModel>.of(sortedAlbums);
        copy[idx] = updatedAlbum;
        _sortedAlbumsCache = List<AlbumModel>.unmodifiable(copy);
      }
    }
    final catList = _categoryAlbumsCache[updatedAlbum.category];
    if (catList != null) {
      final idx = catList.indexWhere((a) => a.albumId == albumId);
      if (idx >= 0) {
        final copy = List<AlbumModel>.of(catList);
        copy[idx] = updatedAlbum;
        _categoryAlbumsCache[updatedAlbum.category] =
            List<AlbumModel>.unmodifiable(copy);
      }
    }
    final ordered = _orderedPhotoEntries;
    if (ordered != null) {
      var replaced = false;
      final copy = List<LibraryPhotoEntry>.of(ordered);
      for (var i = 0; i < copy.length; i++) {
        final entry = copy[i];
        if (entry.album.albumId == albumId) {
          copy[i] = LibraryPhotoEntry(
            album: updatedAlbum,
            photo: entry.photo.id == updatedPhoto.id
                ? updatedPhoto
                : entry.photo,
          );
          replaced = true;
        }
      }
      if (replaced) {
        _orderedPhotoEntries = List<LibraryPhotoEntry>.unmodifiable(copy);
      }
    }
    final motionEntries = _motionPhotoEntriesCache;
    if (motionEntries != null) {
      var replaced = false;
      final copy = List<LibraryPhotoEntry>.of(motionEntries);
      for (var i = 0; i < copy.length; i++) {
        final entry = copy[i];
        if (entry.album.albumId == albumId) {
          copy[i] = LibraryPhotoEntry(
            album: updatedAlbum,
            photo: entry.photo.id == updatedPhoto.id
                ? updatedPhoto
                : entry.photo,
          );
          replaced = true;
        }
      }
      if (replaced) {
        _motionPhotoEntriesCache = List<LibraryPhotoEntry>.unmodifiable(copy);
      }
    }
    _syncAlbumRevisionNotifiers(onlyAlbumId: albumId);
  }

  /// 批量原地回填端侧离线识图结果（节流落盘且绝不清空排序缓存与胶囊缓存）。
  int applyPhotoVisionResults(
    Map<String, ({List<String> autoTags, int faceCount, int? modelVersion})>
    resultsByPhotoId, {
    Map<String, List<String>> fineTags = const {},
    bool notify = true,
  }) {
    if (_storageFrozen || resultsByPhotoId.isEmpty) return 0;
    var updatedCount = 0;
    for (var albumIdx = 0; albumIdx < _albums.length; albumIdx++) {
      final album = _albums[albumIdx];
      List<PhotoItem>? nextPhotos;
      final updatedPhotosInAlbum = <PhotoItem>[];
      for (var photoIdx = 0; photoIdx < album.photos.length; photoIdx++) {
        final photo = album.photos[photoIdx];
        final incoming = resultsByPhotoId[photo.id];
        if (incoming == null || !isSearchablePhoto(photo)) continue;
        final normalizedTags = <String>{};
        for (final rawTag in incoming.autoTags) {
          final cleaned = rawTag.trim();
          if (cleaned.isEmpty) continue;
          final resolved = VisionCategory.fromTag(cleaned);
          normalizedTags.add(resolved?.storageKey ?? cleaned.toLowerCase());
        }
        if (incoming.faceCount >= 2) {
          normalizedTags.add(VisionCategory.couple.storageKey);
        }
        final nextTagList = List<String>.unmodifiable(normalizedTags);
        final nextModelVersion = incoming.modelVersion ?? photo.aiModelVersion;
        final changed =
            (fineTags.containsKey(photo.id) && !listEquals(photo.fineTags, fineTags[photo.id])) ||
            !listEquals(photo.autoTags, nextTagList) ||
            photo.faceCount != incoming.faceCount ||
            photo.aiModelVersion != nextModelVersion;
        if (!changed) continue;
        nextPhotos ??= List<PhotoItem>.of(album.photos);
        final updatedPhoto = photo.copyWith(
          fineTags: fineTags[photo.id],
          autoTags: nextTagList,
          faceCount: incoming.faceCount,
          aiModelVersion: nextModelVersion,
        );
        nextPhotos[photoIdx] = updatedPhoto;
        updatedPhotosInAlbum.add(updatedPhoto);
        updatedCount++;
      }
      if (nextPhotos != null) {
        final updatedAlbum = album.copyWith(
          photos: List<PhotoItem>.unmodifiable(nextPhotos),
        );
        _albums[albumIdx] = updatedAlbum;
        for (final p in updatedPhotosInAlbum) {
          _syncAlbumPaletteSnapshotInPlace(updatedAlbum, p);
        }
      }
    }
    if (updatedCount > 0) {
      _scheduleWrite();
      if (notify && !_disposed) {
        super.notifyListeners();
      }
    }
    return updatedCount;
  }

  /// 批量原地回填端侧 AI 人脸构图焦点 `(focusX, focusY) ∈ [-1.0, 1.0]`：
  /// 支持按照片路径或 photoId 匹配，严格跳过暗室路径，且不清空排序/胶囊缓存。
  int applyPhotoFaceFocusResults(
    Map<String, ({double focusX, double focusY})> focusByPath, {
    bool notify = true,
  }) {
    if (focusByPath.isEmpty) return 0;
    var updatedCount = 0;
    for (var albumIdx = 0; albumIdx < _albums.length; albumIdx++) {
      final album = _albums[albumIdx];
      List<PhotoItem>? nextPhotos;
      final updatedPhotosInAlbum = <PhotoItem>[];
      for (var photoIdx = 0; photoIdx < album.photos.length; photoIdx++) {
        final photo = album.photos[photoIdx];
        if (!_isPublicSafeAssetPath(photo.assetPath)) continue;
        final incoming = focusByPath[photo.assetPath] ?? focusByPath[photo.id];
        if (incoming == null) continue;
        if (!incoming.focusX.isFinite || !incoming.focusY.isFinite) continue;
        final nextX = incoming.focusX.clamp(-1.0, 1.0).toDouble();
        final nextY = incoming.focusY.clamp(-1.0, 1.0).toDouble();
        final unchanged =
            photo.focusX != null &&
            photo.focusY != null &&
            (photo.focusX! - nextX).abs() < 1e-4 &&
            (photo.focusY! - nextY).abs() < 1e-4;
        if (unchanged) continue;
        nextPhotos ??= List<PhotoItem>.of(album.photos);
        final updatedPhoto = photo.copyWith(focusX: nextX, focusY: nextY);
        nextPhotos[photoIdx] = updatedPhoto;
        updatedPhotosInAlbum.add(updatedPhoto);
        updatedCount++;
      }
      if (nextPhotos != null) {
        final updatedAlbum = album.copyWith(
          photos: List<PhotoItem>.unmodifiable(nextPhotos),
        );
        _albums[albumIdx] = updatedAlbum;
        for (final p in updatedPhotosInAlbum) {
          _syncAlbumPaletteSnapshotInPlace(updatedAlbum, p);
        }
      }
    }
    if (updatedCount > 0) {
      _scheduleWrite();
      if (notify && !_disposed) {
        super.notifyListeners();
      }
    }
    return updatedCount;
  }

  /// 查询「那年今日」静默回忆（严格排除回收站与暗室，支持平年 2/28 承接 2/29）。
  List<LibraryPhotoEntry> findOnThisDayMemories([DateTime? now]) {
    final trashedIds = _trashItems
        .expand((item) => item.allPhotos)
        .map((photo) => photo.id)
        .toSet();
    return LibraryQuerySelector.findOnThisDayMemories(
      orderedPhotoEntries,
      trashedPhotoIds: trashedIds,
      now: now,
    );
  }

  /// 按莫兰迪/自然主色调筛选公开活跃照片（零额外解码，排除回收站与暗室）。
  List<LibraryPhotoEntry> filterPublicPhotosByColorTone(PhotoColorTone tone) {
    final trashedIds = _trashItems
        .expand((item) => item.allPhotos)
        .map((photo) => photo.id)
        .toSet();
    return LibraryQuerySelector.filterByColorTone(
      orderedPhotoEntries,
      tone,
      trashedPhotoIds: trashedIds,
    );
  }

  /// 单遍统计 7 枚主色调各自命中的公开照片数量。
  Map<PhotoColorTone, int> publicColorToneCounts() {
    final trashedIds = _trashItems
        .expand((item) => item.allPhotos)
        .map((photo) => photo.id)
        .toSet();
    return LibraryQuerySelector.countByColorTone(
      orderedPhotoEntries,
      trashedPhotoIds: trashedIds,
    );
  }

  /// 构建图库多维统计与健康快照。
  LibraryHealthSnapshot buildHealthSnapshot() {
    return LibraryQuerySelector.buildHealthSnapshot(
      albums: _albums,
      trashItems: _trashItems,
    );
  }

  /// 将单张照片从指定 AI 视觉分类永久移出（写入 `mutedAutoTags`）。
  bool mutePhotoAutoTag(String albumId, String photoId, String tag) {
    final cleanTag =
        VisionCategory.fromTag(tag)?.storageKey ?? tag.trim().toLowerCase();
    if (cleanTag.isEmpty) return false;
    final albumIdx = _albums.indexWhere((a) => a.albumId == albumId);
    if (albumIdx < 0) return false;
    final album = _albums[albumIdx];
    final photoIdx = album.photos.indexWhere((p) => p.id == photoId);
    if (photoIdx < 0) return false;
    final photo = album.photos[photoIdx];
    if (photo.mutedAutoTags.contains(cleanTag)) return false;

    final nextMuted = List<String>.unmodifiable(<String>[
      ...photo.mutedAutoTags,
      cleanTag,
    ]);
    final updatedPhoto = photo.copyWith(mutedAutoTags: nextMuted);
    final nextPhotos = List<PhotoItem>.of(album.photos)
      ..[photoIdx] = updatedPhoto;
    final updatedAlbum = album.copyWith(
      photos: List<PhotoItem>.unmodifiable(nextPhotos),
    );
    _albums[albumIdx] = updatedAlbum;
    _syncAlbumPaletteSnapshotInPlace(updatedAlbum, updatedPhoto);
    _scheduleWrite();
    if (!_disposed) {
      super.notifyListeners();
    }
    return true;
  }

  /// 低优批量原地回填历史旧照 EXIF 经纬度，并自动离线反查城市与省区（不清空排序与胶囊缓存）。
  int applyPhotoGpsResults(
    Map<String, ({double latitude, double longitude})> gpsByPathOrId, {
    bool notify = true,
  }) {
    if (gpsByPathOrId.isEmpty) return 0;
    var updatedCount = 0;
    for (var albumIdx = 0; albumIdx < _albums.length; albumIdx++) {
      final album = _albums[albumIdx];
      List<PhotoItem>? nextPhotos;
      final updatedPhotosInAlbum = <PhotoItem>[];
      for (var photoIdx = 0; photoIdx < album.photos.length; photoIdx++) {
        final photo = album.photos[photoIdx];
        if (!_isPublicSafeAssetPath(photo.assetPath)) continue;
        final incoming =
            gpsByPathOrId[photo.assetPath] ?? gpsByPathOrId[photo.id];
        if (incoming == null) continue;
        if (!incoming.latitude.isFinite ||
            !incoming.longitude.isFinite ||
            incoming.latitude.abs() > 90.0 ||
            incoming.longitude.abs() > 180.0 ||
            (incoming.latitude.abs() < 0.0001 &&
                incoming.longitude.abs() < 0.0001)) {
          continue;
        }
        final matchedCity = photo.resolvedCity?.trim().isNotEmpty == true
            ? null
            : OfflineGeoCatalog.resolveFromLatLng(
                incoming.latitude,
                incoming.longitude,
              );
        final nextCity =
            photo.resolvedCity?.trim().isNotEmpty == true
                ? photo.resolvedCity
                : matchedCity?.name;
        final nextProvince =
            photo.resolvedProvince?.trim().isNotEmpty == true
                ? photo.resolvedProvince
                : matchedCity?.province;
        final changed =
            photo.latitude != incoming.latitude ||
            photo.longitude != incoming.longitude ||
            photo.resolvedCity != nextCity ||
            photo.resolvedProvince != nextProvince;
        if (!changed) continue;
        nextPhotos ??= List<PhotoItem>.of(album.photos);
        final updatedPhoto = photo.copyWith(
          latitude: incoming.latitude,
          longitude: incoming.longitude,
          resolvedCity: nextCity,
          resolvedProvince: nextProvince,
        );
        nextPhotos[photoIdx] = updatedPhoto;
        updatedPhotosInAlbum.add(updatedPhoto);
        updatedCount++;
      }
      if (nextPhotos != null) {
        final updatedAlbum = album.copyWith(
          photos: List<PhotoItem>.unmodifiable(nextPhotos),
        );
        _albums[albumIdx] = updatedAlbum;
        for (final p in updatedPhotosInAlbum) {
          _syncAlbumPaletteSnapshotInPlace(updatedAlbum, p);
        }
      }
    }
    if (updatedCount > 0) {
      _scheduleWrite();
      if (notify && !_disposed) {
        super.notifyListeners();
      }
    }
    return updatedCount;
  }

  /// 手动为「秘密角落」或任意照片补选/修正城市与省区（写入 `resolvedCity`/`resolvedProvince`）。
  bool updatePhotoResolvedCity({
    required String photoId,
    String? albumId,
    required String city,
    String? province,
    double? latitude,
    double? longitude,
  }) {
    final cleanCity = city.trim();
    if (cleanCity.isEmpty) return false;
    final catalogMatch = OfflineGeoCatalog.findByName(cleanCity);
    final resolvedProvince =
        province?.trim().isNotEmpty == true
            ? province!.trim()
            : catalogMatch?.province;
    for (var albumIdx = 0; albumIdx < _albums.length; albumIdx++) {
      final album = _albums[albumIdx];
      if (albumId != null && album.albumId != albumId) continue;
      final photoIdx = album.photos.indexWhere((p) => p.id == photoId);
      if (photoIdx < 0) continue;
      final photo = album.photos[photoIdx];
      final updatedPhoto = photo.copyWith(
        resolvedCity: catalogMatch?.name ?? cleanCity,
        resolvedProvince: resolvedProvince,
        latitude: photo.hasGpsCoordinates
            ? photo.latitude
            : (latitude ?? catalogMatch?.latitude),
        longitude: photo.hasGpsCoordinates
            ? photo.longitude
            : (longitude ?? catalogMatch?.longitude),
      );
      final nextPhotos = List<PhotoItem>.of(album.photos)
        ..[photoIdx] = updatedPhoto;
      final updatedAlbum = album.copyWith(
        photos: List<PhotoItem>.unmodifiable(nextPhotos),
      );
      _albums[albumIdx] = updatedAlbum;
      _syncAlbumPaletteSnapshotInPlace(updatedAlbum, updatedPhoto);
      _scheduleWrite();
      if (!_disposed) {
        super.notifyListeners();
      }
      return true;
    }
    return false;
  }

  /// 获取所有需要补读 EXIF GPS 的公开本地照片路径列表（严禁包含暗室与回收站）。
  List<String> publicLocalPhotoPathsNeedingGps({int limit = 200}) {
    final trashedIds = _trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();
    final paths = <String>[];
    final seen = <String>{};
    for (final album in _albums) {
      for (final photo in album.photos) {
        if (trashedIds.contains(photo.id)) continue;
        if (!photo.isLocalFile || !_isPublicSafeAssetPath(photo.assetPath)) {
          continue;
        }
        if (photo.hasGpsCoordinates) continue;
        if (seen.add(photo.assetPath)) {
          paths.add(photo.assetPath);
          if (paths.length >= limit) return paths;
        }
      }
    }
    return paths;
  }

  /// 统计全部公开活跃照片已点亮的离线城市数（严格排除回收站与暗室，供「拾光」入口展示）。
  int get publicVisitedCityCount {
    final trashedIds = _trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();
    final cities = <String>{};
    for (final album in _albums) {
      for (final photo in album.photos) {
        if (trashedIds.contains(photo.id)) continue;
        if (!_isPublicSafeAssetPath(photo.assetPath)) continue;
        final geo = OfflineGeoCatalog.resolvePhoto(photo);
        if (geo != null && geo.city.trim().isNotEmpty) {
          cities.add(geo.city.trim());
        }
      }
    }
    return cities.length;
  }

  /// 将拆封的 `.withyou-album` 单册火漆信封落地为新相册，或按 `sha256` 去重增量合并到既有相册。
  ///
  /// 返回 `{album, addedCount, skippedDuplicateCount, photoIdMap}`（`photoIdMap` 映射旧 photoId -> 落库后 photoId，供悄悄话求并集）。
  ({
    AlbumModel album,
    int addedCount,
    int skippedDuplicateCount,
    Map<String, String> photoIdMap,
  })
  applyWaxEnvelopeImport({
    required AlbumModel importedAlbum,
    String? mergeIntoAlbumId,
    Map<String, String> importedPhotoFiles = const <String, String>{},
    Map<String, String> importedPhotoSha256s = const <String, String>{},
    Map<String, String> importedMotionFiles = const <String, String>{},
    String? importedAudioPath,
  }) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final photoIdMap = <String, String>{};
    final targetIdx = mergeIntoAlbumId == null
        ? -1
        : _albums.indexWhere((a) => a.albumId == mergeIntoAlbumId);

    final existingBySha = <String, PhotoItem>{};
    if (targetIdx >= 0) {
      for (final p in _albums[targetIdx].photos) {
        final sha = p.sha256?.trim().toLowerCase();
        if (sha != null && sha.isNotEmpty) {
          existingBySha[sha] = p;
        }
      }
    }

    /// 将发件方路径映射到本机刚落盘路径；绝不回退返回发件方本机旧路径（杜绝去重跳过时造幽灵裂图）。
    String? resolveMappedPath(
      String original,
      String photoId,
      Map<String, String> mapping,
    ) {
      final cleanOriginal = original.trim();
      if (cleanOriginal.startsWith('assets/')) return cleanOriginal;
      if (mapping.isEmpty) return null;
      final direct = mapping[cleanOriginal] ?? mapping[photoId];
      if (direct != null && direct.trim().isNotEmpty) return direct.trim();
      final baseName = cleanOriginal.replaceAll('\\', '/').split('/').last;
      final byBase = mapping[baseName];
      if (byBase != null && byBase.trim().isNotEmpty) return byBase.trim();
      return null;
    }

    String? resolvePhotoSha(PhotoItem raw, String? mappedAsset) {
      final direct = raw.sha256?.trim().toLowerCase();
      if (direct != null && direct.isNotEmpty) return direct;
      if (importedPhotoSha256s.isEmpty) return null;
      final baseName = raw.assetPath.replaceAll('\\', '/').split('/').last;
      final candidate =
          (mappedAsset != null ? importedPhotoSha256s[mappedAsset] : null) ??
          importedPhotoSha256s[raw.assetPath] ??
          importedPhotoSha256s[raw.id] ??
          importedPhotoSha256s[baseName];
      final normalized = candidate?.trim().toLowerCase();
      return (normalized != null && normalized.isNotEmpty) ? normalized : null;
    }

    final toAttach = <PhotoItem>[];
    var skippedDuplicateCount = 0;
    for (var i = 0; i < importedAlbum.photos.length; i++) {
      final raw = importedAlbum.photos[i];
      final mappedAsset = resolveMappedPath(
        raw.assetPath,
        raw.id,
        importedPhotoFiles,
      );
      final sha = resolvePhotoSha(raw, mappedAsset);
      if (sha != null && sha.isNotEmpty && existingBySha.containsKey(sha)) {
        photoIdMap[raw.id] = existingBySha[sha]!.id;
        skippedDuplicateCount++;
        continue;
      }
      if (mappedAsset == null || !_isPublicSafeAssetPath(mappedAsset)) {
        // 原生层已去重跳过或该照片未实际落盘：绝不回退写入发件方旧路径产生幽灵裂图。
        if (raw.assetPath.trim().isNotEmpty &&
            !raw.assetPath.trim().startsWith('assets/')) {
          skippedDuplicateCount++;
        }
        continue;
      }
      final mappedMotion = raw.motionVideoPath == null
          ? null
          : resolveMappedPath(
              raw.motionVideoPath!,
              raw.id,
              importedMotionFiles,
            );
      final nextId = 'env_${nowMs}_${_idSeq++}_$i';
      photoIdMap[raw.id] = nextId;
      final PhotoItem basePhoto =
          (raw.motionVideoPath != null && mappedMotion == null)
          ? PhotoItem.fromJson(raw.toJson()..remove('motionVideoPath'))
          : raw;
      final prepared = basePhoto.copyWith(
        id: nextId,
        assetPath: mappedAsset,
        motionVideoPath: mappedMotion,
        sha256: sha ?? raw.sha256,
      );
      if (!_canAttachPhoto(prepared)) continue;
      toAttach.add(prepared);
      if (sha != null && sha.isNotEmpty) {
        existingBySha[sha] = prepared;
      }
    }

    if (targetIdx >= 0) {
      final target = _albums[targetIdx];
      final mergedPhotos = List<PhotoItem>.unmodifiable(<PhotoItem>[
        ...target.photos,
        ...toAttach,
      ]);
      final coverId = target.coverPhotoId.isNotEmpty
          ? target.coverPhotoId
          : (mergedPhotos.isNotEmpty ? mergedPhotos.first.id : '');
      final nextBgm = (target.bgmPath == null || target.bgmPath!.isEmpty)
          ? (importedAudioPath?.trim().isNotEmpty == true
                ? importedAudioPath!.trim()
                : target.bgmPath)
          : target.bgmPath;
      final updated = target.copyWith(
        photos: mergedPhotos,
        coverPhotoId: coverId,
        bgmPath: nextBgm,
        bgmTitle:
            (target.bgmTitle == null || target.bgmTitle!.isEmpty) &&
                nextBgm != null
            ? importedAlbum.bgmTitle
            : target.bgmTitle,
        closingLine: '那天一共 ${mergedPhotos.length} 张，下一次去哪呢',
      );
      _albums[targetIdx] = updated;
      if (toAttach.isNotEmpty) {
        _recentlyAddedAlbumId = updated.albumId;
        for (final p in toAttach) {
          _recentlyAddedPhotoIds.add(p.id);
        }
      }
      notifyListeners();
      _scheduleWrite();
      unawaited(_hydratePalettes());
      return (
        album: updated,
        addedCount: toAttach.length,
        skippedDuplicateCount: skippedDuplicateCount,
        photoIdMap: Map<String, String>.unmodifiable(photoIdMap),
      );
    }

    final created = createAlbum(
      title: importedAlbum.title,
      subtitle: importedAlbum.subtitle,
      date: importedAlbum.date,
      category: importedAlbum.category,
      initialPhotos: toAttach,
      bgmPath: importedAudioPath?.trim().isNotEmpty == true
          ? importedAudioPath!.trim()
          : null,
      bgmTitle: importedAudioPath?.trim().isNotEmpty == true
          ? importedAlbum.bgmTitle
          : null,
    );
    return (
      album: created,
      addedCount: created.photos.length,
      skippedDuplicateCount: skippedDuplicateCount,
      photoIdMap: Map<String, String>.unmodifiable(photoIdMap),
    );
  }

  static bool _isPublicSafeAssetPath(String path) =>
      LibraryQuerySelector.isPublicSafeAssetPath(path);

  /// 查询命中指定端侧智能视觉聚落的公开活跃照片（严禁包含回收站与暗室）。
  List<LibraryPhotoEntry> publicPhotosForVisionCategory(
    VisionCategory category,
  ) {
    final trashedIds = _trashItems
        .expand((item) => item.allPhotos)
        .map((photo) => photo.id)
        .toSet();
    final matched = <LibraryPhotoEntry>[];
    for (final entry in orderedPhotoEntries) {
      final p = entry.photo;
      if (trashedIds.contains(p.id)) continue;
      if (!_isPublicSafeAssetPath(p.assetPath)) continue;
      if (p.matchesVisionCategory(category)) {
        matched.add(entry);
      }
    }
    return List<LibraryPhotoEntry>.unmodifiable(matched);
  }

  /// 查询公开活跃照片中的「双人合照」（按 libraryRevision 缓存不可变 List，严禁包含回收站与暗室）。
  List<LibraryPhotoEntry> publicCouplePhotos() {
    final cached = _publicCouplePhotosCache;
    if (cached != null && _publicCouplePhotosCacheRev == _libraryRevision) {
      return cached;
    }
    final computed = publicPhotosForVisionCategory(VisionCategory.couple);
    _publicCouplePhotosCache = computed;
    _publicCouplePhotosCacheRev = _libraryRevision;
    return computed;
  }

  /// 聚合 8 大视觉聚落的公开活跃照片列表（仅返回非空聚落，供搜索空态横滑卡展示）。
  Map<VisionCategory, List<LibraryPhotoEntry>> publicVisionClusters() {
    final trashedIds = _trashItems
        .expand((item) => item.allPhotos)
        .map((photo) => photo.id)
        .toSet();
    final buckets = <VisionCategory, List<LibraryPhotoEntry>>{};
    for (final entry in orderedPhotoEntries) {
      final p = entry.photo;
      if (trashedIds.contains(p.id)) continue;
      if (!_isPublicSafeAssetPath(p.assetPath)) continue;
      for (final cat in VisionCategory.values) {
        if (p.matchesVisionCategory(cat)) {
          buckets.putIfAbsent(cat, () => <LibraryPhotoEntry>[]).add(entry);
        }
      }
    }
    return Map<VisionCategory, List<LibraryPhotoEntry>>.unmodifiable(
      buckets.map(
        (key, value) => MapEntry(key, List<LibraryPhotoEntry>.unmodifiable(value)),
      ),
    );
  }

  Future<int> _runPaletteHydrationPass({
    required bool includeLegacyPaletteVersion,
  }) async {
    const int batchSize = 20;
    const Duration paletteWriteDelay = Duration(milliseconds: 2000);
    final reloadEpoch = _reloadEpoch;
    final freezeEpoch = _freezeEpoch;
    final targets = _collectPaletteTargets(
      includeLegacyPaletteVersion: includeLegacyPaletteVersion,
    );
    var pendingBatch = 0;
    var updatedTotal = 0;
    for (final target in targets) {
      if (_disposed ||
          reloadEpoch != _reloadEpoch ||
          freezeEpoch != _freezeEpoch ||
          _storageFrozen) {
        break;
      }
      final photo = target.photo;
      final extracted = await _extractPalette(photo.assetPath);
      if (_disposed ||
          reloadEpoch != _reloadEpoch ||
          freezeEpoch != _freezeEpoch ||
          _storageFrozen) {
        break;
      }
      if (extracted.isFallback) continue;
      final ai = _albums.indexWhere((album) => album.albumId == target.albumId);
      if (ai < 0) continue;
      final album = _albums[ai];
      final pi = album.photos.indexWhere(
        (item) => item.id == photo.id && item.assetPath == photo.assetPath,
      );
      if (pi < 0) continue;
      final current = album.photos[pi];
      final stillNeeds =
          current.isLightTone == null ||
          (includeLegacyPaletteVersion &&
              current.paletteVersion < PhotoItem.currentPaletteVersion);
      if (!stillNeeds) continue;
      final photos = List<PhotoItem>.from(album.photos);
      final updatedPhoto = current.copyWith(
        primaryAuraHex: extracted.primaryHex,
        secondaryAuraHex: extracted.secondaryHex,
        highlightAuraHex: extracted.highlightHex,
        isLightTone: extracted.isLight,
        paletteVersion: extracted.paletteVersion,
      );
      photos[pi] = updatedPhoto;
      final updatedAlbum = album.copyWith(photos: photos);
      _albums[ai] = updatedAlbum;
      _syncAlbumPaletteSnapshotInPlace(updatedAlbum, updatedPhoto);
      pendingBatch++;
      updatedTotal++;
      if (pendingBatch >= batchSize) {
        pendingBatch = 0;
        if (!_disposed &&
            reloadEpoch == _reloadEpoch &&
            freezeEpoch == _freezeEpoch &&
            !_storageFrozen) {
          super.notifyListeners();
          _scheduleWrite(delay: paletteWriteDelay);
        }
      }
    }
    if (pendingBatch > 0 &&
        !_disposed &&
        reloadEpoch == _reloadEpoch &&
        freezeEpoch == _freezeEpoch &&
        !_storageFrozen) {
      super.notifyListeners();
      _scheduleWrite(delay: paletteWriteDelay);
    }
    return updatedTotal;
  }

  AlbumModel? albumById(String albumId) {
    final cache = _albumByIdCache ??= <String, AlbumModel>{
      for (final album in _albums) album.albumId: album,
    };
    return cache[albumId];
  }

  bool containsPhotoPath(String path) {
    final cache = _photoPathCache ??= _buildPhotoPathCache();
    return cache.contains(path);
  }

  bool containsMediaPath(String path) {
    final cache = _mediaPathCache ??= _buildMediaPathCache();
    return cache.contains(path);
  }

  /// 判断指定路径是否已进入待删除或已清理集合（供「继续上次导入」跳过僵尸路径）。
  bool isPhotoPathDeletedOrPending(String path) {
    return _pendingFileDeletions.containsKey(path) ||
        _deletedLocalPhotoPaths.contains(path) ||
        _interactionCleanupPaths.contains(path);
  }

  Set<String> _buildPhotoPathCache() {
    final paths = <String>{};
    for (final album in _albums) {
      for (final photo in album.photos) {
        paths.add(photo.assetPath);
      }
    }
    return paths;
  }

  Set<String> _buildMediaPathCache() {
    final paths = <String>{};
    for (final album in _albums) {
      final bgmPath = album.bgmPath;
      if (bgmPath != null && bgmPath.isNotEmpty) {
        paths.add(bgmPath);
      }
      for (final photo in album.photos) {
        paths.add(photo.assetPath);
        final motionPath = photo.motionVideoPath;
        if (motionPath != null && motionPath.isNotEmpty) {
          paths.add(motionPath);
        }
      }
    }
    for (final item in _trashItems) {
      paths.addAll(item.referencedLocalMediaPaths);
    }
    return paths;
  }

  /// 收集当前全库有效照片 ID（含公开相册与 30 天回收站，供互动孤儿对账保护回收站照片）。
  Set<String> collectAllValidPhotoIds() {
    final ids = <String>{};
    for (final album in _albums) {
      for (final photo in album.photos) {
        ids.add(photo.id);
      }
    }
    for (final item in _trashItems) {
      for (final photo in item.allPhotos) {
        ids.add(photo.id);
      }
    }
    return ids;
  }

  // MediaReferenceGuard reads this store synchronously a second time. Scope
  // its lookup to the candidate without mutating the lease or other readers.
  final _duplicateLookupKey = Object();

  T queryDuplicateGuard<T>(
    String? mergeOpId,
    String? path,
    T Function() query,
  ) {
    if (mergeOpId == null || path == null) return query();
    return runZoned(query, zoneValues: {_duplicateLookupKey: (mergeOpId, path)});
  }

  /// 收集当前全部有效本地私有媒体路径（含公开相册、30 天回收站与未确认重复合并租约的回退保护路径；排除虚拟 `sync://` URI）。
  Set<String> collectAllActiveMediaPaths({
    String? excludingMergeOpId,
    String? excludingFallbackPath,
  }) {
    final lookup = Zone.current[_duplicateLookupKey] as (String, String)?;
    excludingMergeOpId ??= lookup?.$1;
    excludingFallbackPath ??= lookup?.$2;
    final excluded = normalizeDuplicatePathKey(excludingFallbackPath ?? '');
    final paths = <String>{};
    for (final path in (_mediaPathCache ??= _buildMediaPathCache())) {
      if (path.isNotEmpty &&
          !path.startsWith('assets/') &&
          !path.startsWith('sync://')) {
        paths.add(path);
      }
    }
    for (final lease in _pendingDuplicateMergeLeases.values) {
      final protected = lease.mergeOpId == excludingMergeOpId && excluded.isNotEmpty
          ? lease.protectedPaths(
              excludeFallback: (p) => normalizeDuplicatePathKey(p) == excluded,
            )
          : lease.allProtectedPaths;
      for (final path in protected) {
        if (path.isNotEmpty &&
            !path.startsWith('assets/') &&
            !path.startsWith('sync://')) {
          paths.add(path);
        }
      }
    }
    return paths;
  }

  /// 30 天本地回收站条目（按删除时间倒序，与公开图库视图严格隔离）。
  List<TrashItemModel> get trashItems {
    final cached = _sortedTrashCache;
    if (cached != null) return cached;
    final sorted = List<TrashItemModel>.from(_trashItems)
      ..sort((a, b) => b.deletedAtEpochMs.compareTo(a.deletedAtEpochMs));
    return _sortedTrashCache = List<TrashItemModel>.unmodifiable(sorted);
  }

  /// 回收站内总照片张数（相册条目展开计入其照片数）。
  int get trashCount =>
      _trashItems.fold<int>(0, (sum, item) => sum + item.totalPhotoCount);

  /// 回收站条目个数（含空相册条目）。
  int get trashEntryCount => _trashItems.length;

  bool get hasTrash => _trashItems.isNotEmpty;

  int get trashEstimatedBytes =>
      _trashItems.fold<int>(0, (sum, item) => sum + item.estimatedBytes);

  bool _canAttachPhoto(PhotoItem photo) {
    if (_interactionCleanupIds.contains(photo.id) ||
        _interactionCleanupPaths.contains(photo.assetPath)) {
      return false;
    }
    if (photo.isLocalFile &&
        (_pendingFileDeletions.containsKey(photo.assetPath) ||
            _deletedLocalPhotoPaths.contains(photo.assetPath))) {
      return false;
    }
    final motionPath = photo.motionVideoPath;
    if (motionPath != null &&
        motionPath.isNotEmpty &&
        photo.hasLocalMotionVideo &&
        (_pendingFileDeletions.containsKey(motionPath) ||
            _deletedLocalPhotoPaths.contains(motionPath))) {
      return false;
    }
    return true;
  }

  List<AlbumModel> albumsForCategory(String? category) {
    if (category == null || category == '全部') {
      return albums;
    }
    return _categoryAlbumsCache.putIfAbsent(
      category,
      () => List<AlbumModel>.unmodifiable(
        albums.where((a) => a.category == category),
      ),
    );
  }

  List<LibraryPhotoEntry> allPhotoEntries() => orderedPhotoEntries;

  List<LibraryPhotoEntry> get orderedPhotoEntries =>
      _orderedPhotoEntries ??= _buildOrderedPhotoEntries();

  List<LibraryPhotoEntry> allMotionPhotoEntries() =>
      _motionPhotoEntriesCache ??= List<LibraryPhotoEntry>.unmodifiable(
        orderedPhotoEntries.where((entry) => entry.photo.isMotion),
      );

  int get motionPhotoCount => allMotionPhotoEntries().length;

  List<PhotoItem> photosInAlbumFiltered(
    String albumId, {
    required bool onlyMotion,
  }) {
    final album = albumById(albumId);
    if (album == null) return const <PhotoItem>[];
    if (!onlyMotion) return album.photos;
    return List<PhotoItem>.unmodifiable(
      album.photos.where((photo) => photo.isMotion),
    );
  }

  /// 将 `yyyy.MM.dd` 与 `HH:mm` 合成毫秒级本地拍摄时间戳；日期无效时返回 null。
  static int? composeTakenAtMs(String dateLabel, String timeLabel) =>
      AlbumCrudHelper.composeTakenAtMs(dateLabel, timeLabel);

  List<LibraryPhotoEntry> _buildOrderedPhotoEntries() =>
      AlbumCrudHelper.buildOrderedPhotoEntries(albums);

  List<({String dateLabel, List<LibraryPhotoEntry> entries})>
  groupedAllPhotosByDate() =>
      AlbumCrudHelper.groupEntriesByDate(allPhotoEntries());

  /// 聚合当日「往年今日 + 相爱里程碑」时光胶囊（严格过滤未知拍摄时间，支持平年 2/28 承接 2/29 与精确日历周年）。
  MemoriesCapsulePayload? resolveTodayCapsule({
    DateTime? now,
    int Function(PhotoItem photo)? heartCountFor,
    int Function(PhotoItem photo)? whisperCountFor,
    int? interactionRevision,
  }) {
    final today = now ?? DateTime.now();
    final dateKey = _formatDate(today);
    final canUsePureCache = heartCountFor == null && whisperCountFor == null;
    if (canUsePureCache &&
        _hasCapsuleCache &&
        _capsuleCacheDateKey == dateKey &&
        _capsuleCacheLibraryRevision == _libraryRevision &&
        _capsuleCacheAnniversaryDate == _anniversaryDate) {
      return _capsuleCache;
    }
    final canUseInteractiveCache =
        !canUsePureCache && interactionRevision != null;
    if (canUseInteractiveCache &&
        _hasCapsuleInteractiveCache &&
        _capsuleInteractiveDateKey == dateKey &&
        _capsuleInteractiveLibRev == _libraryRevision &&
        _capsuleInteractiveIntRev == interactionRevision &&
        _capsuleInteractiveAnniversaryDate == _anniversaryDate) {
      return _capsuleInteractiveCache;
    }

    final payload = AlbumCrudHelper.computeTodayCapsule(
      orderedEntries: orderedPhotoEntries,
      anniversaryDate: _anniversaryDate,
      today: today,
      dateKey: dateKey,
      heartCountFor: heartCountFor,
      whisperCountFor: whisperCountFor,
    );
    if (canUsePureCache) {
      _capsuleCacheDateKey = dateKey;
      _capsuleCacheLibraryRevision = _libraryRevision;
      _capsuleCacheAnniversaryDate = _anniversaryDate;
      _capsuleCache = payload;
      _hasCapsuleCache = true;
    } else if (canUseInteractiveCache) {
      _capsuleInteractiveDateKey = dateKey;
      _capsuleInteractiveLibRev = _libraryRevision;
      _capsuleInteractiveIntRev = interactionRevision;
      _capsuleInteractiveAnniversaryDate = _anniversaryDate;
      _capsuleInteractiveCache = payload;
      _hasCapsuleInteractiveCache = true;
    }
    return payload;
  }

  bool isCapsuleDismissedOn(DateTime now) =>
      _prefs.dismissedCapsuleDate == _formatDate(now);

  void dismissCapsuleForDate([DateTime? now]) {
    final key = _formatDate(now ?? DateTime.now());
    if (_prefs.dismissedCapsuleDate == key) return;
    _prefs = _prefs.copyWith(dismissedCapsuleDate: key);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void expandCapsule() {
    if (_prefs.dismissedCapsuleDate == null) return;
    _prefs = _prefs.copyWith(clearDismissedCapsuleDate: true);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void markIntroSeen() {
    if (_prefs.hasSeenIntro) return;
    _prefs = _prefs.copyWith(hasSeenIntro: true);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  void setMotionSoundEnabled(bool enabled) {
    if (_prefs.motionSoundEnabled == enabled) return;
    _prefs = _prefs.copyWith(motionSoundEnabled: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  bool toggleMotionSound() {
    final next = !_prefs.motionSoundEnabled;
    setMotionSoundEnabled(next);
    return next;
  }

  void setSpaceSaverEnabled(bool enabled) {
    if (_prefs.spaceSaverEnabled == enabled) return;
    _prefs = _prefs.copyWith(spaceSaverEnabled: enabled);
    _notifyPreferencesChanged();
    _scheduleWrite();
  }

  bool toggleSpaceSaver() {
    final next = !_prefs.spaceSaverEnabled;
    setSpaceSaverEnabled(next);
    return next;
  }

  void updatePlatformBrightness(
    Brightness brightness, {
    bool notify = true,
  }) {
    final isDark = brightness == Brightness.dark;
    if (_lastPlatformIsDark == isDark) return;
    _lastPlatformIsDark = isDark;
    if (notify && _prefs.themeScheduleMode == ThemeScheduleMode.system) {
      _notifyThemeSelectionChanged();
    }
  }

  /// 昼夜随光定时边界到达时调用：递增 `_preferencesRevision` 与 `themeSelectionNotifier` 并通知全部监听页面同步切换主题。
  void notifyThemeScheduleBoundaryChanged() {
    _notifyThemeSelectionChanged();
  }

  void setThemeScheduleMode(ThemeScheduleMode mode) {
    final next = _prefs.withThemeScheduleMode(mode);
    if (identical(next, _prefs)) return;
    _prefs = next;
    _notifyThemeSelectionChanged();
    _scheduleWrite(delay: const Duration(milliseconds: 650));
  }

  void setDayThemeId(GalleryThemeId id) {
    final next = _prefs.withDayThemeId(id);
    if (identical(next, _prefs)) return;
    _prefs = next;
    _notifyThemeSelectionChanged();
    _scheduleWrite(delay: const Duration(milliseconds: 650));
  }

  void setNightThemeId(GalleryThemeId id) {
    final next = _prefs.withNightThemeId(id);
    if (identical(next, _prefs)) return;
    _prefs = next;
    _notifyThemeSelectionChanged();
    _scheduleWrite(delay: const Duration(milliseconds: 650));
  }

  void setThemeScheduleMinutes({
    int? dayStartMinutes,
    int? nightStartMinutes,
  }) {
    final next = _prefs.withThemeScheduleMinutes(
      dayStartMinutes: dayStartMinutes,
      nightStartMinutes: nightStartMinutes,
    );
    if (identical(next, _prefs)) return;
    _prefs = next;
    _notifyThemeSelectionChanged();
    _scheduleWrite(delay: const Duration(milliseconds: 650));
  }

  void setThemeAtmosphere(ThemeAtmosphere mode) {
    final next = _prefs.withThemeAtmosphere(mode);
    if (identical(next, _prefs)) return;
    _prefs = next;
    _notifyThemeSelectionChanged();
    _scheduleWrite(delay: const Duration(milliseconds: 650));
  }

  void setGalleryTheme(GalleryThemeId id) {
    final next = _prefs.withGalleryTheme(id);
    if (identical(next, _prefs)) return;
    _prefs = next;
    _notifyThemeSelectionChanged();
    _scheduleWrite(delay: const Duration(milliseconds: 650));
  }

  void setAmbientTintEnabled(bool enabled) {
    if (_prefs.ambientTintEnabled == enabled) return;
    _prefs = _prefs.copyWith(ambientTintEnabled: enabled);
    _notifyThemeSelectionChanged();
    _scheduleWrite(delay: const Duration(milliseconds: 650));
  }

  ThemeAtmosphere cycleThemeAtmosphere() {
    final next = _prefs.nextCycledAtmosphere();
    setThemeAtmosphere(next);
    return next;
  }

  void updateCoupleLabel(String label) {
    updateCoupleProfile(coupleLabel: label);
  }

  String _nextAnniversaryId() =>
      'anniv_${DateTime.now().millisecondsSinceEpoch}_${_idSeq++}';

  void updateCoupleProfile({
    String? coupleLabel,
    String? anniversaryDate,
    String? signature,
  }) {
    if (_disposed || _storageFrozen) return;
    if (anniversaryDate != null &&
        anniversaryDate.trim().isNotEmpty &&
        _parseDate(anniversaryDate) == null) {
      throw const FormatException('Invalid anniversary date');
    }
    var albumsChanged = false;
    var prefsChanged = false;
    var anniversaryChanged = false;
    var profileChanged = false;
    if (coupleLabel != null) {
      final trimmed = coupleLabel.trim();
      if (trimmed.isNotEmpty && trimmed != _coupleLabel) {
        _coupleLabel = trimmed;
        for (var i = 0; i < _albums.length; i++) {
          _albums[i] = _albums[i].copyWith(coupleLabel: _coupleLabel);
        }
        albumsChanged = true;
        profileChanged = true;
      }
    }
    if (anniversaryDate != null) {
      final trimmed = anniversaryDate.trim();
      if (trimmed.isEmpty) {
        if (_anniversaryDate.isNotEmpty) {
          _anniversaryDate = '';
          _invalidateCapsuleCache();
          prefsChanged = true;
          anniversaryChanged = true;
        }
        final primaryIdx = _anniversaries.indexWhere((e) => e.isPrimary);
        if (primaryIdx >= 0) {
          final currentPrimary = _anniversaries[primaryIdx];
          if (currentPrimary.title == '在一起') {
            _anniversaries.removeAt(primaryIdx);
          } else {
            _anniversaries[primaryIdx] = currentPrimary.copyWith(
              isPrimary: false,
            );
          }
          _invalidateCapsuleCache();
          prefsChanged = true;
          anniversaryChanged = true;
        }
      } else {
        final normalized = normalizeAnniversaryDate(trimmed)!;
        if (normalized != _anniversaryDate) {
          _anniversaryDate = normalized;
          _invalidateCapsuleCache();
          prefsChanged = true;
          anniversaryChanged = true;
        }
        final primaryIdx = _anniversaries.indexWhere((e) => e.isPrimary);
        if (primaryIdx >= 0) {
          if (_anniversaries[primaryIdx].date != normalized) {
            _anniversaries[primaryIdx] = _anniversaries[primaryIdx].copyWith(
              date: normalized,
            );
            _invalidateCapsuleCache();
            prefsChanged = true;
            anniversaryChanged = true;
          }
        } else {
          final hasDefaultId = _anniversaries.any(
            (e) => e.id == 'primary_together',
          );
          _anniversaries.add(
            AnniversaryItem(
              id: hasDefaultId ? _nextAnniversaryId() : 'primary_together',
              title: '在一起',
              date: normalized,
              repeatYearly: true,
              isPrimary: true,
            ),
          );
          _invalidateCapsuleCache();
          prefsChanged = true;
          anniversaryChanged = true;
        }
      }
    }
    if (signature != null) {
      final trimmed = signature.trim();
      final nextSig = trimmed.isEmpty ? '把并肩看过的光影，都收进私人画册' : trimmed;
      if (nextSig != _coupleSignature) {
        _coupleSignature = nextSig;
        prefsChanged = true;
        profileChanged = true;
      }
    }
    if (!albumsChanged && !prefsChanged) return;
    if (albumsChanged) {
      _notifyLibraryDataChanged();
    } else {
      _notifyPreferencesChanged();
    }
    _scheduleWrite();
    if (anniversaryChanged) {
      _emitLocalMutation(
        LocalLibraryMutationEvent(
          kind: LocalLibraryMutationKind.anniversaryUpdated,
          payload: <String, Object?>{
            'anniversaries': _anniversaries
                .map((a) => a.toJson())
                .toList(growable: false),
            'primaryAnniversaryDate': _anniversaryDate,
          },
        ),
      );
    }
    if (profileChanged) {
      _emitLocalMutation(
        LocalLibraryMutationEvent(
          kind: LocalLibraryMutationKind.coupleProfileUpdated,
          payload: <String, Object?>{
            'coupleLabel': _coupleLabel,
            'coupleSignature': _coupleSignature,
          },
        ),
      );
    }
  }

  /// 按当前单人/双人模式返回展示用档案标题（单人态绝不透出默认「我 & 你」）。
  String displayProfileLabel({
    required bool isPaired,
    String? selfNameOverride,
    String? partnerNameOverride,
    String soloFallback = '我的画册',
  }) {
    return CoupleLabelParser.displayLabelForMode(
      _coupleLabel,
      isPaired: isPaired,
      selfNameOverride: selfNameOverride,
      partnerNameOverride: partnerNameOverride,
      soloFallback: soloFallback,
    );
  }

  /// 返回单人称呼（未自定义时返回 `'我'`）。
  String soloDisplayName() => CoupleLabelParser.soloNameOf(_coupleLabel);

  /// 单人模式更新个人称呼与扉页签名：
  /// 仅更新左名与签名，完整保留既有右名与连接符，便于后续扫码配对平滑过渡。
  void updateSoloProfile({
    required String selfName,
    required String signature,
  }) {
    final parsed = CoupleLabelParser.parse(_coupleLabel);
    final cleanSelf = selfName.trim().isEmpty
        ? CoupleLabelParser.defaultSelfName
        : selfName.trim();
    final nextLabel = CoupleLabelParser.format(
      selfName: cleanSelf,
      partnerName: parsed.partnerName,
      connector: parsed.connector,
    );
    updateCoupleProfile(coupleLabel: nextLabel, signature: signature);
  }

  /// 从双人空间同步最新双方昵称回本地档案，保留现有连接符与扉页签名。
  /// 若伴侣昵称留空或与本机同为默认 `'我'`，自动回退为 `'Ta'`（或非默认对端设备名），彻底杜绝 `'我 & 我'`。
  void syncCoupleProfileFromSpace({
    required String selfName,
    required String partnerName,
    String? partnerDeviceName,
  }) {
    if (_disposed || _storageFrozen || !_loaded) return;
    final parsed = CoupleLabelParser.parse(_coupleLabel);
    final nextSelf = selfName.trim().isEmpty ? parsed.selfName : selfName.trim();
    var nextPartner = partnerName.trim();
    if (nextPartner.isEmpty) {
      nextPartner = parsed.partnerName == CoupleLabelParser.defaultSelfName
          ? 'Ta'
          : (parsed.partnerName.trim().isEmpty ? 'Ta' : parsed.partnerName.trim());
    }
    if (nextPartner == CoupleLabelParser.defaultSelfName &&
        nextSelf == CoupleLabelParser.defaultSelfName) {
      final devFallback = partnerDeviceName?.trim() ?? '';
      const genericDeviceNames = <String>{
        '我的手机',
        '我的平板',
        '我的设备',
        '我的折叠屏',
        '我的桌面端',
        'Ta 的设备',
        '伴侣设备',
      };
      nextPartner =
          (devFallback.isNotEmpty &&
              devFallback != nextSelf &&
              !genericDeviceNames.contains(devFallback))
          ? devFallback
          : 'Ta';
    }
    final nextLabel = CoupleLabelParser.format(
      selfName: nextSelf,
      partnerName: nextPartner,
      connector: parsed.connector,
    );
    final previousSuppressed = _suppressLocalMutationNotifications;
    _suppressLocalMutationNotifications = true;
    try {
      updateCoupleProfile(coupleLabel: nextLabel);
    } finally {
      _suppressLocalMutationNotifications = previousSuppressed;
    }
  }

  /// 同步媒体 Blob 落盘后触发轻量界面刷新（不写盘、不触发本地变更外发），确保封面/网格/看图自动重绘。
  void notifySyncedMediaUpdated() {
    if (_disposed) return;
    notifyListeners();
  }

  // Serialize file verification and publication with orphan removal.
  Future<void> _motionFileTail = Future<void>.value();

  Future<T> withMotionFileAccess<T>(Future<T> Function() action) {
    final result = _motionFileTail.then((_) => action());
    _motionFileTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  static Future<bool> hasMotionFile(Object? path) async {
    if (path is! String || path.trim().isEmpty) return false;
    try {
      final stat = await FileStat.stat(path);
      return stat.type == FileSystemEntityType.file && stat.size > 0;
    } on FileSystemException {
      return false;
    }
  }

  Future<bool> attachSyncedMotion(
    String albumId,
    String id,
    String hash,
    Map<Object?, Object?> meta, {
    required bool Function() authorized,
  }) => withMotionFileAccess(() async {
    final path = meta['motionVideoPath'];
    if (path is! String ||
        !path.endsWith('/motion/$hash.motion.mp4') ||
        !await hasMotionFile(path) ||
        _disposed ||
        _storageFrozen ||
        !authorized()) {
      return false;
    }
    final i = _albums.indexWhere((a) => a.albumId == albumId);
    if (i < 0) return false;
    final album = _albums[i];
    final j = album.photos.indexWhere((p) => p.id == id &&
        p.sha256 == hash && p.assetPath == 'sync://blob/$hash');
    if (j < 0) return false;
    final photos = [...album.photos];
    photos[j] = photos[j].copyWith(mediaType:'motion_photo',motionVideoPath:path,
      motionDurationMs:meta['motionDurationMs'] as int?, hasMotionAudio:meta['hasMotionAudio'] as bool?,
      motionWidth:meta['motionWidth'] as int?,motionHeight:meta['motionHeight'] as int?,
      motionRotation:meta['motionRotation'] as int?);
    _albums[i] = album.copyWith(photos:List.unmodifiable(photos));
    _invalidateQueryCaches();
    _scheduleWrite();
    notifyListeners();
    return true;
  });

  /// 为缺少或非规范 `sha256` 的本地照片静默回写补算出的 64-hex 摘要（不触发外发回调，防循环）。
  bool backfillPhotoSha256({
    required String albumId,
    required String photoId,
    required String sha256,
  }) {
    if (_disposed || _storageFrozen) return false;
    final cleanSha = sha256.trim().toLowerCase();
    if (cleanSha.length != 64) return false;
    final albumIdx = _albums.indexWhere((a) => a.albumId == albumId);
    if (albumIdx < 0) return false;
    final album = _albums[albumIdx];
    final photoIdx = album.photos.indexWhere((p) => p.id == photoId);
    if (photoIdx < 0) return false;
    final current = album.photos[photoIdx];
    if (current.sha256?.trim().toLowerCase() == cleanSha) return false;
    final updatedPhotos = List<PhotoItem>.of(album.photos);
    updatedPhotos[photoIdx] = current.copyWith(sha256: cleanSha);
    _albums[albumIdx] = album.copyWith(
      photos: List<PhotoItem>.unmodifiable(updatedPhotos),
    );
    _invalidateQueryCaches();
    _scheduleWrite();
    return true;
  }

  /// 捕获当前纪念日列表与主日期快照，用于在落盘失败时原子回滚内存状态。
  ({
    List<AnniversaryItem> items,
    String primaryDate,
    int version,
  }) captureAnniversarySnapshot() {
    return (
      items: List<AnniversaryItem>.unmodifiable(_anniversaries),
      primaryDate: _anniversaryDate,
      version: _version,
    );
  }

  /// 写盘失败时恢复纪念日快照，确保不残留未落盘脏条目且不阻塞后续合法持久化。
  void restoreAnniversarySnapshot(
    ({
      List<AnniversaryItem> items,
      String primaryDate,
      int version,
    }) snapshot,
  ) {
    if (_disposed) return;
    _anniversaries
      ..clear()
      ..addAll(snapshot.items);
    _anniversaryDate = snapshot.primaryDate;
    if (_version == snapshot.version + 1 &&
        _persistedVersion == snapshot.version) {
      _debounce?.cancel();
      _debounce = null;
      _version = snapshot.version;
    }
    notifyListeners();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.anniversaryUpdated,
        payload: <String, Object?>{
          'anniversaries': _anniversaries
              .map((a) => a.toJson())
              .toList(growable: false),
          'primaryAnniversaryDate': _anniversaryDate,
        },
      ),
    );
  }

  /// 新增一条纪念日记录并自动持久化；严格尊重调用方显式传入的 `isPrimary`，
  /// 同时兼容公历/农历、闰月、提醒天数与提醒开关。
  AnniversaryItem addAnniversary({
    required String title,
    required String date,
    bool repeatYearly = true,
    bool isPrimary = false,
    String calendarType = AnniversaryItem.calendarTypeSolar,
    bool isLeapMonth = false,
    List<int>? leadDays,
    bool reminderEnabled = false,
  }) {
    if (_disposed || _storageFrozen) {
      throw StateError('Storage is frozen or disposed during addAnniversary');
    }
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Anniversary title is empty');
    }
    final normalizedCalendarType = AnniversaryItem.normalizeCalendarType(
      calendarType,
    );
    final effectiveIsLeap =
        normalizedCalendarType == AnniversaryItem.calendarTypeLunar &&
        isLeapMonth;
    final normalizedDate =
        normalizedCalendarType == AnniversaryItem.calendarTypeLunar
        ? AnniversaryItem.normalizeLunarDate(date, isLeapMonth: effectiveIsLeap)
        : normalizeAnniversaryDate(date);
    if (normalizedDate == null) {
      throw const FormatException('Invalid anniversary date');
    }
    final item = AnniversaryItem(
      id: _nextAnniversaryId(),
      title: cleanTitle,
      date: normalizedDate,
      repeatYearly: repeatYearly,
      isPrimary: isPrimary,
      calendarType: normalizedCalendarType,
      isLeapMonth: effectiveIsLeap,
      leadDays: AnniversaryItem.normalizeLeadDays(leadDays),
      reminderEnabled: reminderEnabled,
    );
    if (isPrimary) {
      for (var i = 0; i < _anniversaries.length; i++) {
        if (_anniversaries[i].isPrimary) {
          _anniversaries[i] = _anniversaries[i].copyWith(isPrimary: false);
        }
      }
      _anniversaryDate = _resolvePrimarySolarDateString(item);
    }
    _anniversaries.add(item);
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.anniversaryUpdated,
        payload: <String, Object?>{
          'anniversaries': _anniversaries
              .map((a) => a.toJson())
              .toList(growable: false),
          'primaryAnniversaryDate': _anniversaryDate,
        },
      ),
    );
    return item;
  }

  /// 修改已有纪念日并保持唯一主纪念日与 `_anniversaryDate` 双向同步。
  bool updateAnniversary(
    String id, {
    String? title,
    String? date,
    bool? repeatYearly,
    bool? isPrimary,
    String? calendarType,
    bool? isLeapMonth,
    List<int>? leadDays,
    bool? reminderEnabled,
  }) {
    if (_disposed || _storageFrozen) return false;
    final idx = _anniversaries.indexWhere((e) => e.id == id);
    if (idx < 0) return false;
    final current = _anniversaries[idx];

    final nextTitle = title == null ? current.title : title.trim();
    if (nextTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', 'Anniversary title is empty');
    }
    final nextCalendarType = calendarType == null
        ? current.calendarType
        : AnniversaryItem.normalizeCalendarType(calendarType);
    final nextIsLeap = nextCalendarType == AnniversaryItem.calendarTypeLunar
        ? (isLeapMonth ?? current.isLeapMonth)
        : false;

    final rawDateToValidate = date ?? current.date;
    final normalizedDate =
        nextCalendarType == AnniversaryItem.calendarTypeLunar
        ? AnniversaryItem.normalizeLunarDate(
            rawDateToValidate,
            isLeapMonth: nextIsLeap,
          )
        : normalizeAnniversaryDate(rawDateToValidate);
    if (normalizedDate == null) {
      throw const FormatException('Invalid anniversary date');
    }
    final nextRepeat = repeatYearly ?? current.repeatYearly;
    final nextPrimary = isPrimary ?? current.isPrimary;
    final nextLeadDays = leadDays == null
        ? current.leadDays
        : AnniversaryItem.normalizeLeadDays(leadDays);
    final nextReminderEnabled = reminderEnabled ?? current.reminderEnabled;

    final updated = current.copyWith(
      title: nextTitle,
      date: normalizedDate,
      repeatYearly: nextRepeat,
      isPrimary: nextPrimary,
      calendarType: nextCalendarType,
      isLeapMonth: nextIsLeap,
      leadDays: nextLeadDays,
      reminderEnabled: nextReminderEnabled,
    );

    var changed = updated != current;
    if (nextPrimary) {
      for (var i = 0; i < _anniversaries.length; i++) {
        if (i != idx && _anniversaries[i].isPrimary) {
          _anniversaries[i] = _anniversaries[i].copyWith(isPrimary: false);
          changed = true;
        }
      }
      final nextPrimarySolarDate = _resolvePrimarySolarDateString(updated);
      if (_anniversaryDate != nextPrimarySolarDate) {
        _anniversaryDate = nextPrimarySolarDate;
        changed = true;
      }
    } else if (current.isPrimary) {
      if (_anniversaryDate.isNotEmpty) {
        _anniversaryDate = '';
        changed = true;
      }
    }

    if (!changed) return false;
    _anniversaries[idx] = updated;
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.anniversaryUpdated,
        payload: <String, Object?>{
          'anniversaries': _anniversaries
              .map((a) => a.toJson())
              .toList(growable: false),
          'primaryAnniversaryDate': _anniversaryDate,
        },
      ),
    );
    return true;
  }

  /// 删除指定纪念日；允许删至 0 条并平滑清空主纪念日日期。
  bool deleteAnniversary(String id) {
    if (_disposed || _storageFrozen) return false;
    final idx = _anniversaries.indexWhere((e) => e.id == id);
    if (idx < 0) return false;
    final removed = _anniversaries.removeAt(idx);
    if (removed.isPrimary) {
      _anniversaryDate = '';
    }
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.anniversaryUpdated,
        payload: <String, Object?>{
          'anniversaries': _anniversaries
              .map((a) => a.toJson())
              .toList(growable: false),
          'primaryAnniversaryDate': _anniversaryDate,
        },
      ),
    );
    return true;
  }

  /// 全局搜索匹配的影集（支持精确子串、全拼、首字母与中英混合容错匹配）。
  List<AlbumModel> searchAlbums(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const <AlbumModel>[];
    return albums
        .where((album) {
          return OfflinePinyinHelper.matches(album.title, trimmed) ||
              OfflinePinyinHelper.matches(album.subtitle, trimmed) ||
              OfflinePinyinHelper.matches(album.category, trimmed) ||
              OfflinePinyinHelper.matches(album.date, trimmed);
        })
        .toList(growable: false);
  }

  /// 全局搜索匹配的照片瞬间与悄悄话，返回照片条目及命中原因摘要（支持全拼/首字母/中英混合及多词空格组合 AND 检索）。
  List<({LibraryPhotoEntry entry, String matchHint})> searchPhotos(
    String query, {
    Map<String, List<WhisperNote>>? userWhispersByPhotoId,
    Iterable<WhisperNote> Function(PhotoItem photo)? userWhispersFor,
    bool Function(PhotoItem photo)? hasVoiceFor,
    bool Function(PhotoItem photo)? isMutualHeartFor,
    String? Function(PhotoItem photo)? resolvedCityFor,
  }) {
    final trimmed = query.trim();
    final q = trimmed.toLowerCase();
    if (q.isEmpty) {
      return const <({LibraryPhotoEntry entry, String matchHint})>[];
    }
    final terms = trimmed
        .split(RegExp(r'\s+'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .take(8)
        .toList(growable: false);
    if (terms.isEmpty) {
      return const <({LibraryPhotoEntry entry, String matchHint})>[];
    }

    String? matchSingleTerm(
      LibraryPhotoEntry entry,
      String term, {
      required List<WhisperNote> Function() loadWhispers,
      required bool hasVoice,
      required bool isMutualHeart,
      required String resolvedCity,
    }) {
      final p = entry.photo;
      final tLower = term.toLowerCase();
      if (OfflinePinyinHelper.matches(p.caption, term)) {
        return p.caption;
      }
      if (OfflinePinyinHelper.matches(p.location, term)) {
        return '地点 · ${p.location}';
      }
      if (resolvedCity.isNotEmpty &&
          OfflinePinyinHelper.matches(resolvedCity, term)) {
        return '城市 · $resolvedCity';
      }
      if (OfflinePinyinHelper.matches(p.dateLabel, term)) {
        return '日期 · ${p.dateLabel}';
      }
      final takenMs = p.takenAtMs ?? p.capturedAtEpochMs;
      if (takenMs != null && takenMs > 0) {
        final dt = DateTime.fromMillisecondsSinceEpoch(takenMs);
        final yearText = '${dt.year}';
        if (yearText.contains(tLower) ||
            '${dt.year}.${dt.month.toString().padLeft(2, '0')}'.contains(
              tLower,
            )) {
          return '日期 · ${p.dateLabel.isNotEmpty ? p.dateLabel : yearText}';
        }
      }
      if (OfflinePinyinHelper.matches(p.weatherTag, term)) {
        return '天气 · ${p.weatherTag}';
      }
      if (p.isLivePhoto && _matchesLiveSearch(tLower)) {
        return '动态照片 · LIVE';
      }
      if (p.isAnimatedImage && _matchesAnimatedImageSearch(tLower)) {
        return '动态照片 · GIF';
      }
      for (final rawTag in p.effectiveAutoTags) {
        if (OfflinePinyinHelper.matches(rawTag, term)) {
          return '画面 · $rawTag';
        }
      }
      for (final tag in [...p.fineTags, ...p.customTags]) {
        if (OfflinePinyinHelper.matches(tag, term)) {
          return '标签 · $tag';
        }
      }
      for (final cat in VisionCategory.values) {
        if (p.matchesVisionCategory(cat) &&
            (OfflinePinyinHelper.matches(cat.label, term) ||
                cat.keywords.any(
                  (kw) => OfflinePinyinHelper.matches(kw, term),
                ))) {
          return '画面 · ${cat.label}';
        }
      }
      final allWhispers = loadWhispers();
      for (final w in allWhispers) {
        if (OfflinePinyinHelper.matches(w.text, term) ||
            OfflinePinyinHelper.matches(w.author, term)) {
          return '悄悄话 · ${w.author}：${w.text}';
        }
      }
      if (allWhispers.isNotEmpty && _matchesWhisperFacetKeyword(tLower)) {
        return '有悄悄话 · ${allWhispers.first.text}';
      }
      if (hasVoice && _matchesVoiceFacetKeyword(tLower)) {
        return '有留声';
      }
      if (isMutualHeart && _matchesMutualHeartFacetKeyword(tLower)) {
        return '双方比心';
      }
      return null;
    }

    final results = <({LibraryPhotoEntry entry, String matchHint})>[];
    for (final entry in orderedPhotoEntries) {
      final p = entry.photo;
      List<WhisperNote>? cachedWhispers;
      List<WhisperNote> loadWhispers() => cachedWhispers ??= _searchableWhispers(
        p.presetWhispers,
        userWhispersFor?.call(p) ?? userWhispersByPhotoId?[p.id],
      ).toList(growable: false);
      final hasVoice = hasVoiceFor?.call(p) ?? false;
      final isMutual = isMutualHeartFor?.call(p) ?? false;
      final resolvedCity =
          resolvedCityFor?.call(p)?.trim() ??
          OfflineGeoCatalog.resolvePhoto(p)?.city.trim() ??
          p.resolvedCity?.trim() ??
          '';

      if (terms.length == 1) {
        final hint = matchSingleTerm(
          entry,
          terms.first,
          loadWhispers: loadWhispers,
          hasVoice: hasVoice,
          isMutualHeart: isMutual,
          resolvedCity: resolvedCity,
        );
        if (hint != null) {
          results.add((entry: entry, matchHint: hint));
        }
        continue;
      }

      final hints = <String>[];
      var allMatched = true;
      for (final term in terms) {
        final hint = matchSingleTerm(
          entry,
          term,
          loadWhispers: loadWhispers,
          hasVoice: hasVoice,
          isMutualHeart: isMutual,
          resolvedCity: resolvedCity,
        );
        if (hint == null) {
          allMatched = false;
          break;
        }
        if (!hints.contains(hint)) {
          hints.add(hint);
        }
      }
      if (allMatched) {
        results.add((entry: entry, matchHint: hints.take(2).join(' · ')));
      }
    }
    return results;
  }

  static bool _matchesWhisperFacetKeyword(String q) =>
      q == '悄悄话' || q == '有悄悄话' || q == '留言' || q == 'qqh' || q == 'qiaoqiaohua';

  static bool _matchesVoiceFacetKeyword(String q) =>
      q == '留声' || q == '有留声' || q == '语音' || q == 'ls' || q == 'liusheng';

  static bool _matchesMutualHeartFacetKeyword(String q) =>
      q == '比心' || q == '双方比心' || q == '挚爱' || q == '双人挚爱' || q == 'bx';

  Iterable<WhisperNote> _searchableWhispers(
    List<WhisperNote> preset,
    Iterable<WhisperNote>? custom,
  ) sync* {
    yield* preset;
    if (custom != null) yield* custom;
  }

  static final RegExp _liveKeywordPattern = RegExp(
    r'(?:^|[^a-z0-9])live(?:photo)?(?:[^a-z0-9]|$)',
  );
  static final RegExp _gifKeywordPattern = RegExp(
    r'(?:^|[^a-z0-9])gif(?:[^a-z0-9]|$)',
  );
  static final RegExp _webpKeywordPattern = RegExp(
    r'(?:^|[^a-z0-9])webp(?:[^a-z0-9]|$)',
  );

  static bool _matchesLiveSearch(String q) =>
      q.contains('实况') || q.contains('动态') || _liveKeywordPattern.hasMatch(q);

  static bool _matchesAnimatedImageSearch(String q) =>
      q.contains('动图') ||
      q.contains('动态') ||
      _gifKeywordPattern.hasMatch(q) ||
      _webpKeywordPattern.hasMatch(q);

  bool addCategory(String name) {
    if (_disposed || _storageFrozen) return false;
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == '全部' || _categories.contains(trimmed)) {
      return false;
    }
    _categories.add(trimmed);
    _invalidateDerivedCaches();
    notifyListeners();
    _scheduleWrite();
    return true;
  }

  bool renameCategory(String oldName, String newName) {
    if (_disposed || _storageFrozen) return false;
    final trimmed = newName.trim();
    if (trimmed.isEmpty ||
        trimmed == '全部' ||
        trimmed == oldName ||
        _categories.contains(trimmed)) {
      return false;
    }
    final idx = _categories.indexOf(oldName);
    if (idx < 0) return false;
    _categories[idx] = trimmed;
    for (var i = 0; i < _albums.length; i++) {
      if (_albums[i].category == oldName) {
        _albums[i] = _albums[i].copyWith(category: trimmed);
      }
    }
    _invalidateDerivedCaches();
    _lastRenamedCategory = (oldName: oldName, newName: trimmed);
    try {
      notifyListeners();
    } finally {
      _lastRenamedCategory = null;
    }
    _scheduleWrite();
    return true;
  }

  void deleteCategory(String name) {
    if (_disposed || _storageFrozen) return;
    if (!_categories.contains(name)) return;
    _categories.remove(name);
    for (var i = 0; i < _albums.length; i++) {
      if (_albums[i].category == name) {
        _albums[i] = _albums[i].copyWith(category: '');
      }
    }
    _invalidateDerivedCaches();
    notifyListeners();
    _scheduleWrite();
  }

  void reorderCategories(int oldIndex, int newIndex) {
    if (_disposed || _storageFrozen) return;
    if (oldIndex < 0 || oldIndex >= _categories.length) return;
    var targetIndex = newIndex;
    if (targetIndex > oldIndex) {
      targetIndex -= 1;
    }
    if (targetIndex < 0 || targetIndex >= _categories.length) return;
    if (oldIndex == targetIndex) return;
    final moved = _categories.removeAt(oldIndex);
    _categories.insert(targetIndex, moved);
    _invalidateDerivedCaches();
    notifyListeners();
    _scheduleWrite();
  }

  ({AlbumModel album, String cleanCat}) _buildNewAlbum({
    required String title,
    required String subtitle,
    required String? date,
    required String category,
    required List<PhotoItem> initialPhotos,
    required bool isPinned,
    required String? bgmPath,
    required String? bgmTitle,
  }) {
    final cleanTitle = AlbumCrudHelper.sanitizeAlbumTitle(title);
    final cleanCat = AlbumCrudHelper.sanitizeCategory(category);
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final cleanDate = (date == null || date.trim().isEmpty)
        ? _formatDate(now)
        : date.trim();
    final cleanBgmPath = bgmPath?.trim();
    final cleanBgmTitle = bgmTitle?.trim();
    final hasBgm = cleanBgmPath != null && cleanBgmPath.isNotEmpty;
    final id = 'album_${nowMs}_${_idSeq++}';
    final photos = List<PhotoItem>.unmodifiable(
      initialPhotos.where(_canAttachPhoto),
    );
    final coverId = photos.isNotEmpty ? photos.first.id : '';
    final album = AlbumModel(
      albumId: id,
      title: cleanTitle,
      date: cleanDate,
      subtitle: subtitle.trim().isEmpty ? '记录这一天的光线与温度' : subtitle.trim(),
      coupleLabel: _coupleLabel,
      coverPhotoId: coverId,
      closingLine: '这一次拍了 ${photos.length} 张，下一次去哪呢',
      photos: photos,
      category: cleanCat,
      createdAtMs: nowMs,
      isPinned: isPinned,
      bgmPath: hasBgm ? cleanBgmPath : null,
      bgmTitle: hasBgm && cleanBgmTitle != null && cleanBgmTitle.isNotEmpty
          ? cleanBgmTitle
          : null,
    );
    return (album: album, cleanCat: cleanCat);
  }

  AlbumModel createAlbum({
    required String title,
    String subtitle = '',
    String? date,
    String category = '',
    List<PhotoItem> initialPhotos = const <PhotoItem>[],
    bool isPinned = false,
    String? bgmPath,
    String? bgmTitle,
    bool emitSyncEvent = true,
  }) {
    if (_disposed || _storageFrozen) {
      throw StateError('Storage is frozen or disposed during createAlbum');
    }
    final built = _buildNewAlbum(
      title: title,
      subtitle: subtitle,
      date: date,
      category: category,
      initialPhotos: initialPhotos,
      isPinned: isPinned,
      bgmPath: bgmPath,
      bgmTitle: bgmTitle,
    );
    final album = built.album;
    final cleanCat = built.cleanCat;
    final id = album.albumId;
    final photos = album.photos;
    if (cleanCat.isNotEmpty && !_categories.contains(cleanCat)) {
      _categories.add(cleanCat);
    }
    _albums.add(album);
    _recentlyAddedAlbumId = id;
    for (final p in photos) {
      _recentlyAddedPhotoIds.add(p.id);
    }
    notifyListeners();
    _scheduleWrite();
    unawaited(_hydratePalettes());
    if (emitSyncEvent) {
      _emitLocalMutation(
        LocalLibraryMutationEvent(
          kind: LocalLibraryMutationKind.albumCreated,
          albumId: id,
          album: album,
          photos: photos,
          photoIds: photos.map((p) => p.id).toList(growable: false),
        ),
      );
    }
    return album;
  }

  /// 原子创建相册并等待快照持久化落盘确认：
  /// - 写盘期间暂不派发 `albumCreated` 同步事件与调色板提取；
  /// - 若 `flushChanges()` 抛错或因冻结/重载未能确认落盘，立即回滚内存中的新相册、
  ///   新增分类、最近添加标记与脏状态并通知监听器，再原样 `rethrow`；
  /// - 仅在确认落盘成功后派发 `albumCreated` 同步事件并返回创建好的 [AlbumModel]。
  Future<AlbumModel> createAlbumAndFlush({
    required String title,
    String subtitle = '',
    String? date,
    String category = '',
    List<PhotoItem> initialPhotos = const <PhotoItem>[],
    bool isPinned = false,
    String? bgmPath,
    String? bgmTitle,
    bool emitSyncEvent = true,
  }) async {
    if (_disposed || _storageFrozen) {
      throw StateError(
        'Storage is frozen or disposed during createAlbumAndFlush',
      );
    }
    if (_loadFailed) {
      throw StateError('Library must be loaded before saving');
    }
    if (!_loaded) {
      await load();
    }
    if (_disposed || _storageFrozen) {
      throw StateError(
        'Storage is frozen or disposed during createAlbumAndFlush',
      );
    }
    final built = _buildNewAlbum(
      title: title,
      subtitle: subtitle,
      date: date,
      category: category,
      initialPhotos: initialPhotos,
      isPinned: isPinned,
      bgmPath: bgmPath,
      bgmTitle: bgmTitle,
    );
    final album = built.album;
    final cleanCat = built.cleanCat;
    final id = album.albumId;
    final photos = album.photos;

    final reloadEpoch = _reloadEpoch;
    final previousVersion = _version;
    final previousPersistedVersion = _persistedVersion;
    final previousPendingWriteWhileFrozen = _pendingWriteWhileFrozen;
    final previousRecentAlbumId = _recentlyAddedAlbumId;
    final addedCategory =
        cleanCat.isNotEmpty && !_categories.contains(cleanCat);
    final newlyAddedRecentPhotoIds = <String>[];

    if (addedCategory) {
      _categories.add(cleanCat);
    }
    _albums.add(album);
    _recentlyAddedAlbumId = id;
    for (final p in photos) {
      if (_recentlyAddedPhotoIds.add(p.id)) {
        newlyAddedRecentPhotoIds.add(p.id);
      }
    }
    _notifyLibraryDataChanged();
    _scheduleWrite();
    final targetVersion = _version;

    try {
      await flushChanges();
      if (reloadEpoch != _reloadEpoch || _persistedVersion < targetVersion) {
        throw StateError('Created album snapshot was not durably persisted');
      }
    } catch (_) {
      if (reloadEpoch == _reloadEpoch) {
        _albums.removeWhere((a) => a.albumId == id);
        if (addedCategory && !_albums.any((a) => a.category == cleanCat)) {
          _categories.remove(cleanCat);
        }
        if (_recentlyAddedAlbumId == id) {
          _recentlyAddedAlbumId = previousRecentAlbumId;
        }
        for (final pid in newlyAddedRecentPhotoIds) {
          _recentlyAddedPhotoIds.remove(pid);
        }
        _rollbackUncommittedVersion(
          previousVersion: previousVersion,
          targetVersion: targetVersion,
          previousPersistedVersion: previousPersistedVersion,
        );
        if (_version == previousVersion &&
            _persistedVersion == previousPersistedVersion) {
          _pendingWriteWhileFrozen = previousPendingWriteWhileFrozen;
        }
        _notifyLibraryDataChanged();
      }
      rethrow;
    }

    if (!_disposed) {
      unawaited(_hydratePalettes());
    }
    if (emitSyncEvent) {
      _emitLocalMutation(
        LocalLibraryMutationEvent(
          kind: LocalLibraryMutationKind.albumCreated,
          albumId: id,
          album: album,
          photos: photos,
          photoIds: photos.map((p) => p.id).toList(growable: false),
        ),
      );
    }
    return album;
  }

  void updateAlbum({
    required String albumId,
    String? title,
    String? subtitle,
    String? date,
    String? category,
    String? coverPhotoId,
    bool? isPinned,
    String? bgmPath,
    String? bgmTitle,
    bool clearBgm = false,
  }) {
    if (_disposed || _storageFrozen) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final String? trimmedCat = category?.trim();
    final String? nextCat = trimmedCat == null
        ? null
        : ((trimmedCat.isEmpty || trimmedCat == '全部') ? '' : trimmedCat);
    final current = _albums[idx];
    if (nextCat != null &&
        nextCat.isNotEmpty &&
        nextCat != current.category &&
        !_categories.contains(nextCat)) {
      _categories.add(nextCat);
    }
    final oldBgmPath = current.bgmPath;
    final shouldClearBgm =
        clearBgm || (bgmPath != null && bgmPath.trim().isEmpty);
    final nextBgmPath = shouldClearBgm ? null : bgmPath?.trim();
    final isReplacingBgmPath =
        nextBgmPath != null && nextBgmPath != oldBgmPath;
    final cleanBgmTitle = shouldClearBgm
        ? null
        : (bgmTitle != null && bgmTitle.trim().isNotEmpty
              ? bgmTitle.trim()
              : null);
    final nextBgmTitle = shouldClearBgm
        ? null
        : (cleanBgmTitle ?? (isReplacingBgmPath ? '自定义配乐' : null));
    final coverChanged =
        coverPhotoId != null && coverPhotoId != current.coverPhotoId;
    _albums[idx] = current.copyWith(
      title: title?.trim().isNotEmpty == true ? title!.trim() : null,
      subtitle: subtitle?.trim(),
      date: date?.trim().isNotEmpty == true ? date!.trim() : null,
      category: nextCat,
      coverPhotoId: coverPhotoId,
      coverAlignmentX: coverChanged ? 0.0 : null,
      coverAlignmentY: coverChanged ? 0.0 : null,
      coverScale: coverChanged ? 1.0 : null,
      isPinned: isPinned,
      bgmPath: nextBgmPath,
      bgmTitle: nextBgmTitle,
      clearBgm: shouldClearBgm,
    );
    final replacedLocalBgm = oldBgmPath != null &&
        oldBgmPath.isNotEmpty &&
        !oldBgmPath.startsWith('assets/') &&
        oldBgmPath != _albums[idx].bgmPath;
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.albumUpdated,
        albumId: albumId,
        album: _albums[idx],
      ),
    );
    if (replacedLocalBgm) {
      _pendingFileDeletions[oldBgmPath] = _version;
      unawaited(_cleanupPendingFilesAfterCommit());
    }
  }

  Future<void> _cleanupPendingFilesAfterCommit() async {
    final reloadEpoch = _reloadEpoch;
    final freezeEpoch = _freezeEpoch;
    if (_storageFrozen) return;
    try {
      await flushChanges();
      if (_storageFrozen ||
          reloadEpoch != _reloadEpoch ||
          freezeEpoch != _freezeEpoch) {
        return;
      }
      await _cleanupFiles();
    } catch (_) {
      // Keep pendingFileDeletions persisted for next startup or retryPendingDeletion.
    }
  }

  Future<void> deleteAlbum(
    String albumId, {
    bool deleteLocalFiles = true,
  }) async {
    if (_disposed || _storageFrozen) {
      throw AlbumDeletionException(
        committed: false,
        cause: StateError('Storage is frozen or disposed during deleteAlbum'),
        message: '当前正在同步或恢复数据，暂时无法删除相册，请稍后重试',
      );
    }
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final removed = _albums.removeAt(idx);
    if (_prefs.clockAlbumFilterId == albumId) {
      _prefs = _prefs.copyWith(clearClockAlbumFilterId: true);
    }
    _scheduleWrite();
    if (deleteLocalFiles &&
        removed.hasCustomBgm &&
        !removed.bgmPath!.startsWith('assets/') &&
        !removed.bgmPath!.startsWith('sync://')) {
      _pendingFileDeletions[removed.bgmPath!] = _version;
    }
    for (final photo in removed.photos) {
      _pendingInteractionCleanups[photo.id] = (
        path: photo.assetPath,
        isLocal: photo.isLocalFile,
        version: _version,
      );
      if (deleteLocalFiles) {
        if (photo.isLocalFile) {
          _pendingFileDeletions[photo.pathIfLocal] = _version;
        }
        if (photo.hasLocalMotionVideo) {
          _pendingFileDeletions[photo.motionVideoPath!] = _version;
        }
      }
    }
    notifyListeners();
    _releaseAlbumNotifierIfIdle(albumId);
    var deletionCommitted = false;
    try {
      await _finishDeletion();
      deletionCommitted = true;
    } on AlbumDeletionException catch (error) {
      deletionCommitted = error.committed;
      rethrow;
    } finally {
      if (deletionCommitted) {
        _emitLocalMutation(
          LocalLibraryMutationEvent(
            kind: LocalLibraryMutationKind.albumDeleted,
            albumId: albumId,
            album: removed,
            photoIds: removed.photos.map((p) => p.id).toList(growable: false),
          ),
        );
      }
    }
  }

  /// 仅撤回尚未持久化成功的内存新建草稿相册，绝不清理本地导入文件。
  void discardDraftAlbum(String albumId) {
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final removed = _albums.removeAt(idx);
    if (_recentlyAddedAlbumId == albumId) {
      _recentlyAddedAlbumId = null;
    }
    if (_prefs.clockAlbumFilterId == albumId) {
      _prefs = _prefs.copyWith(clearClockAlbumFilterId: true);
    }
    for (final p in removed.photos) {
      _recentlyAddedPhotoIds.remove(p.id);
    }
    notifyListeners();
  }

  Future<List<PhotoItem>> addPhotosToAlbum(
    String albumId,
    List<ImportedPhotoRecord> records,
  ) async {
    if (records.isEmpty || albumById(albumId) == null) {
      return const <PhotoItem>[];
    }
    final baseTs = DateTime.now().millisecondsSinceEpoch;
    final items = AlbumCrudHelper.buildPhotoItemsFromImportedRecords(
      records: records,
      baseTs: baseTs,
      containsPhotoPath: containsPhotoPath,
    );
    final attachable = items.where(_canAttachPhoto).toList(growable: false);
    addPhotoItemsToAlbum(albumId, attachable);
    return attachable;
  }

  void addPhotoItemsToAlbum(String albumId, List<PhotoItem> items) {
    if (_disposed || _storageFrozen) return;
    final attachable = items.where(_canAttachPhoto).toList(growable: false);
    if (attachable.isEmpty) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final album = _albums[idx];
    final updatedPhotos = <PhotoItem>[...album.photos, ...attachable];
    final coverId = album.coverPhotoId.isNotEmpty
        ? album.coverPhotoId
        : updatedPhotos.first.id;
    for (final p in attachable) {
      _recentlyAddedPhotoIds.add(p.id);
    }
    _albums[idx] = album.copyWith(
      photos: updatedPhotos,
      coverPhotoId: coverId,
      closingLine: '那天一共 ${updatedPhotos.length} 张，下一次去哪呢',
    );
    notifyListeners();
    _scheduleWrite();
    unawaited(_hydratePalettes());
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.photosAdded,
        albumId: albumId,
        album: _albums[idx],
        photos: attachable,
        photoIds: attachable.map((p) => p.id).toList(growable: false),
      ),
    );
  }

  void setAlbumCover({required String albumId, required String photoId}) {
    if (_disposed || _storageFrozen) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final current = _albums[idx];
    if (!current.photos.any((p) => p.id == photoId)) return;
    final coverChanged = current.coverPhotoId != photoId;
    _albums[idx] = current.copyWith(
      coverPhotoId: photoId,
      coverAlignmentX: coverChanged ? 0.0 : null,
      coverAlignmentY: coverChanged ? 0.0 : null,
      coverScale: coverChanged ? 1.0 : null,
    );
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.albumUpdated,
        albumId: albumId,
        album: _albums[idx],
        payload: <String, Object?>{'coverPhotoId': photoId},
      ),
    );
  }

  /// 开关指定相册的「按天分章」展示模式并持久化。
  void setAlbumChapterByDayEnabled(String albumId, bool enabled) {
    if (_disposed || _storageFrozen) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final current = _albums[idx];
    if (current.chapterByDayEnabled == enabled) return;
    _albums[idx] = current.copyWith(chapterByDayEnabled: enabled);
    notifyListeners();
    _scheduleWrite();
  }

  /// 设置或移除指定相册某一自然日章节的自定义小标题（trim 后最多 24 字，空串移除键）。
  void setAlbumDayChapterTitle(String albumId, String dateKey, String title) {
    if (_disposed || _storageFrozen) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final cleanKey = dateKey.trim();
    if (cleanKey.isEmpty) return;
    final current = _albums[idx];
    final cleanedTitle = AlbumModel.sanitizeDayChapterTitle(title);
    final nextTitles = Map<String, String>.of(current.dayChapterTitles);
    final dotAlias = cleanKey.contains('-')
        ? cleanKey.replaceAll('-', '.')
        : null;
    var changed = false;
    if (cleanedTitle.isEmpty) {
      if (nextTitles.remove(cleanKey) != null) changed = true;
      if (dotAlias != null && nextTitles.remove(dotAlias) != null) {
        changed = true;
      }
    } else {
      if (nextTitles[cleanKey] != cleanedTitle) {
        nextTitles[cleanKey] = cleanedTitle;
        changed = true;
      }
      if (dotAlias != null && nextTitles.remove(dotAlias) != null) {
        changed = true;
      }
    }
    if (!changed) return;
    _albums[idx] = current.copyWith(dayChapterTitles: nextTitles);
    notifyListeners();
    _scheduleWrite();
  }

  /// 更新指定相册的非破坏性封面构图参数（对齐钳位 `[-1.0, 1.0]`，缩放钳位 `[1.0, 2.5]`）。
  void updateAlbumCoverCrop(
    String albumId, {
    String? coverAssetPath,
    required double alignmentX,
    required double alignmentY,
    required double scale,
  }) {
    if (_disposed || _storageFrozen) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final current = _albums[idx];
    final clampedX = AlbumModel.clampCoverAlignment(alignmentX);
    final clampedY = AlbumModel.clampCoverAlignment(alignmentY);
    final clampedScale = AlbumModel.clampCoverScale(scale);

    var nextCoverPhotoId = current.coverPhotoId;
    final cleanAsset = coverAssetPath?.trim();
    if (cleanAsset != null && cleanAsset.isNotEmpty) {
      for (final photo in current.photos) {
        if (photo.assetPath == cleanAsset || photo.id == cleanAsset) {
          nextCoverPhotoId = photo.id;
          break;
        }
      }
    }

    final unchanged =
        nextCoverPhotoId == current.coverPhotoId &&
        (clampedX - current.coverAlignmentX).abs() < 1e-6 &&
        (clampedY - current.coverAlignmentY).abs() < 1e-6 &&
        (clampedScale - current.coverScale).abs() < 1e-6;
    if (unchanged) return;

    _albums[idx] = current.copyWith(
      coverPhotoId: nextCoverPhotoId,
      coverAlignmentX: clampedX,
      coverAlignmentY: clampedY,
      coverScale: clampedScale,
    );
    notifyListeners();
    _scheduleWrite();
  }

  void updatePhotoMeta({
    required String albumId,
    required String photoId,
    String? caption,
    String? location,
    String? dateLabel,
    String? timeLabel,
    int? takenAtMs,
    String? takenTimeSource,
  }) {
    if (_disposed || _storageFrozen) return;
    final ai = _albums.indexWhere((a) => a.albumId == albumId);
    if (ai < 0) return;
    final album = _albums[ai];
    final photos = List<PhotoItem>.from(album.photos);
    final pi = photos.indexWhere((p) => p.id == photoId);
    if (pi < 0) return;
    final current = photos[pi];
    final nextDate = dateLabel?.trim();
    final nextTime = timeLabel?.trim();
    final nextLocation = location?.trim();
    final nextCaption = caption?.trim();
    final dateChanged = nextDate != null && nextDate.isNotEmpty && nextDate != current.dateLabel;
    final timeChanged = nextTime != null && nextTime.isNotEmpty && nextTime != current.timeLabel;
    final locationChanged = nextLocation != null && nextLocation != current.location;
    final captionChanged = nextCaption != null && nextCaption != current.caption;
    final captureChanged = dateChanged || timeChanged ||
        (takenAtMs != null && (takenAtMs != current.takenAtMs ||
            (takenTimeSource != null && takenTimeSource != current.takenTimeSource)));
    if (!captionChanged && !locationChanged && !captureChanged) return;

    final prior = captureSnapshot(current);
    final resolvedDate = dateChanged ? nextDate : current.dateLabel;
    final resolvedTime = timeChanged ? nextTime : current.timeLabel;
    photos[pi] = current.copyWith(
      originalDate: captureChanged ? prior.originalDate ?? prior.date : null,
      originalCity: locationChanged ? prior.originalCity ?? prior.city : null,
      capturedUtcOffsetMinutes: captureChanged ? prior.capturedUtcOffsetMinutes : null,
      caption: nextCaption,
      location: nextLocation,
      clearResolvedCity: locationChanged,
      dateLabel: resolvedDate,
      timeLabel: resolvedTime,
      takenAtMs: captureChanged ? takenAtMs ?? composeTakenAtMs(resolvedDate, resolvedTime) : null,
      takenTimeSource: captureChanged ? takenTimeSource ?? 'manual' : null,
    );
    final delta = photoEditDelta(current, photos[pi]);
    _albums[ai] = album.copyWith(photos: photos);
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.photoMetaUpdated,
        albumId: albumId,
        photoIds: <String>[photoId],
        photos: <PhotoItem>[photos[pi]],
        payload: <String, Object?>{
          if (captionChanged) 'caption': nextCaption,
          if (delta.isNotEmpty) 'edits': {photoId: delta},
          if (locationChanged) 'location': nextLocation,
          if (dateChanged) 'dateLabel': nextDate,
          if (timeChanged) 'timeLabel': nextTime,
        },
      ),
    );
  }

  /// 一键校正单张照片的拍摄时间戳（供看图页 EXIF 暗房卡调用），
  /// 同步更新 `dateLabel` / `timeLabel` / `takenAtMs` / `capturedAtEpochMs` 并标记 `takenTimeSource = 'manual'`。
  bool updatePhotoTakenAt(String albumId, String photoId, int takenAtMs) {
    if (_disposed || _storageFrozen) return false;
    if (takenAtMs <= 0) return false;
    final ai = _albums.indexWhere((a) => a.albumId == albumId);
    if (ai < 0) return false;
    final album = _albums[ai];
    final pi = album.photos.indexWhere((p) => p.id == photoId);
    if (pi < 0) return false;
    final dt = DateTime.fromMillisecondsSinceEpoch(takenAtMs);
    final nextDateLabel = _formatDate(dt);
    final nextTimeLabel =
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    updatePhotoMeta(albumId: albumId, photoId: photoId, dateLabel: nextDateLabel,
        timeLabel: nextTimeLabel, takenAtMs: takenAtMs, takenTimeSource: 'manual');
    return true;
  }

  /// 相册内照片拖拽排序：将 [oldIndex] 处的照片移动至目标槽位 [newIndex]（超出长度自动钳位至末尾），
  /// 并标记 `AlbumModel.customOrderEnabled = true` 持久化保存。
  bool reorderAlbumPhotos(String albumId, int oldIndex, int newIndex) {
    if (_disposed || _storageFrozen) return false;
    final ai = _albums.indexWhere((a) => a.albumId == albumId);
    if (ai < 0) return false;
    final album = _albums[ai];
    final reordered = AlbumCrudHelper.reorderPhotoList(
      album.photos,
      oldIndex,
      newIndex,
      alreadyCustomOrdered: album.customOrderEnabled,
    );
    if (reordered == null) return false;
    final targetIndex = newIndex.clamp(0, album.photos.length - 1);
    final movedPhoto = reordered[targetIndex];
    _albums[ai] = album.copyWith(
      photos: reordered,
      customOrderEnabled: true,
    );
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.photosReordered,
        albumId: albumId,
        album: _albums[ai],
        photoIds: <String>[movedPhoto.id],
        payload: <String, Object?>{
          'movedPhotoId': movedPhoto.id,
          'oldIndex': oldIndex,
          'newIndex': targetIndex,
          'orderedPhotoIds': reordered.map((p) => p.id).toList(growable: false),
        },
      ),
    );
    return true;
  }

  /// 将相册照片恢复为按拍摄时间排序并关闭 `customOrderEnabled`（默认正序讲述完整画册故事线）。
  bool resetAlbumPhotoOrderToChronological(
    String albumId, {
    bool ascending = true,
  }) {
    if (_disposed || _storageFrozen) return false;
    final ai = _albums.indexWhere((a) => a.albumId == albumId);
    if (ai < 0) return false;
    final album = _albums[ai];
    final result = AlbumCrudHelper.sortAlbumPhotosChronologically(
      album.photos,
      ascending: ascending,
    );
    if (!result.orderChanged && !album.customOrderEnabled) return false;
    _albums[ai] = album.copyWith(
      photos: result.sorted,
      customOrderEnabled: false,
    );
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.photosReordered,
        albumId: albumId,
        album: _albums[ai],
        payload: <String, Object?>{
          'resetChronological': true,
          'orderedPhotoIds':
              result.sorted.map((p) => p.id).toList(growable: false),
        },
      ),
    );
    return true;
  }

  /// 批量更新多张照片的地点与/或拍摄日期（留空字段不覆盖原值；修改日期时保留各自时刻并记为 manual）。
  int batchUpdatePhotosMeta({
    required Map<String, List<String>> albumPhotoIds,
    String? location,
    String? dateLabel,
  }) {
    if (_disposed || _storageFrozen) return 0;
    final cleanLocation = location?.trim();
    final cleanDate = dateLabel?.trim();
    final hasLocation = cleanLocation != null && cleanLocation.isNotEmpty;
    final hasDate = cleanDate != null && cleanDate.isNotEmpty;
    if ((!hasLocation && !hasDate) || albumPhotoIds.isEmpty) {
      return 0;
    }
    var updatedCount = 0;
    final updatedByAlbum = <String, List<PhotoItem>>{};
    for (final entry in albumPhotoIds.entries) {
      if (entry.value.isEmpty) continue;
      final ai = _albums.indexWhere((a) => a.albumId == entry.key);
      if (ai < 0) continue;
      final album = _albums[ai];
      final idSet = entry.value.toSet();
      final photos = List<PhotoItem>.from(album.photos);
      final mutatedInAlbum = <PhotoItem>[];
      var albumChanged = false;
      for (var i = 0; i < photos.length; i++) {
        final photo = photos[i];
        if (!idSet.contains(photo.id)) continue;
        final nextTakenAt = hasDate
            ? (composeTakenAtMs(cleanDate, photo.timeLabel) ?? photo.takenAtMs)
            : null;
        final nextPhoto = photo.copyWith(
          location: hasLocation ? cleanLocation : null,
          dateLabel: hasDate ? cleanDate : null,
          takenAtMs: nextTakenAt,
          takenTimeSource: hasDate ? 'manual' : null,
        );
        photos[i] = nextPhoto;
        mutatedInAlbum.add(nextPhoto);
        albumChanged = true;
        updatedCount++;
      }
      if (albumChanged) {
        _albums[ai] = album.copyWith(photos: photos);
        updatedByAlbum[album.albumId] = mutatedInAlbum;
      }
    }
    if (updatedCount > 0) {
      notifyListeners();
      _scheduleWrite();
      final payload = <String, Object?>{
        if (hasLocation) 'location': cleanLocation,
        if (hasDate) 'dateLabel': cleanDate,
      };
      for (final entry in updatedByAlbum.entries) {
        _emitLocalMutation(
          LocalLibraryMutationEvent(
            kind: LocalLibraryMutationKind.photoMetaUpdated,
            albumId: entry.key,
            photoIds: List<String>.unmodifiable(
              entry.value.map((p) => p.id),
            ),
            photos: List<PhotoItem>.unmodifiable(entry.value),
            payload: payload,
          ),
        );
      }
    }
    return updatedCount;
  }

  void movePhotos({
    required String fromAlbumId,
    required String toAlbumId,
    required List<String> photoIds,
  }) {
    if (_disposed || _storageFrozen) return;
    if (fromAlbumId == toAlbumId || photoIds.isEmpty) return;
    final fromIdx = _albums.indexWhere((a) => a.albumId == fromAlbumId);
    final toIdx = _albums.indexWhere((a) => a.albumId == toAlbumId);
    if (fromIdx < 0 || toIdx < 0) return;

    final plan = AlbumCrudHelper.planMovePhotos(
      fromAlbum: _albums[fromIdx],
      toAlbum: _albums[toIdx],
      photoIds: photoIds.toSet(),
    );
    if (plan == null) return;

    _albums[fromIdx] = plan.updatedFromAlbum;
    _albums[toIdx] = plan.updatedToAlbum;
    notifyListeners();
    _scheduleWrite();
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.photosMoved,
        albumId: fromAlbumId,
        secondaryAlbumId: toAlbumId,
        photos: plan.movedPhotos,
        photoIds: plan.movedPhotos.map((p) => p.id).toList(growable: false),
      ),
    );
  }

  Future<void> deletePhotos({
    required String albumId,
    required List<String> photoIds,
    bool deleteLocalFiles = true,
  }) async {
    if (photoIds.isEmpty) return;
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return;
    final existingIds = _albums[idx].photos.map((p) => p.id).toSet();
    final selected = photoIds.where(existingIds.contains).toList();
    if (selected.isEmpty) return;
    await _deletePhotoBatch({albumId: selected}, deleteLocalFiles);
  }

  Future<void> deletePhotoBatch(Map<String, List<String>> groups) =>
      _deletePhotoBatch(groups, true);

  Future<void> _deletePhotoBatch(
    Map<String, List<String>> groups,
    bool deleteLocalFiles,
  ) async {
    if (_disposed || _storageFrozen) {
      throw AlbumDeletionException(
        committed: false,
        cause: StateError('Storage is frozen or disposed during deletePhotos'),
        message: '当前正在同步或恢复数据，暂时无法删除照片，请稍后重试',
      );
    }
    final updates = <int, AlbumModel>{};
    final paths = <String>{};
    final removedPhotos = <PhotoItem>[];
    for (final group in groups.entries) {
      if (group.value.isEmpty) continue;
      final index = _albums.indexWhere((a) => a.albumId == group.key);
      if (index < 0) throw ArgumentError('Unknown album');
      final album = _albums[index];
      final ids = group.value.toSet();
      if (!album.photos.map((p) => p.id).toSet().containsAll(ids)) {
        throw ArgumentError('Unknown photo');
      }
      final removed = album.photos
          .where((p) => ids.contains(p.id))
          .toList(growable: false);
      removedPhotos.addAll(removed);
      final remaining = album.photos.where((p) => !ids.contains(p.id)).toList();
      if (deleteLocalFiles) {
        for (final photo in removed) {
          if (photo.isLocalFile) {
            paths.add(photo.pathIfLocal);
          }
          if (photo.hasLocalMotionVideo) {
            paths.add(photo.motionVideoPath!);
          }
        }
      }
      final nextCover = remaining.any((p) => p.id == album.coverPhotoId)
          ? album.coverPhotoId
          : (remaining.isEmpty ? '' : remaining.first.id);
      final resetCrop = remaining.isEmpty || nextCover != album.coverPhotoId;
      updates[index] = album.copyWith(
        photos: remaining,
        coverPhotoId: nextCover,
        coverAlignmentX: resetCrop ? 0.0 : null,
        coverAlignmentY: resetCrop ? 0.0 : null,
        coverScale: resetCrop ? 1.0 : null,
        closingLine: '那天一共 ${remaining.length} 张，下一次去哪呢',
      );
    }
    if (updates.isEmpty) return;
    for (final update in updates.entries) {
      _albums[update.key] = update.value;
    }
    _scheduleWrite();
    for (final photo in removedPhotos) {
      _pendingInteractionCleanups[photo.id] = (
        path: photo.assetPath,
        isLocal: photo.isLocalFile,
        version: _version,
      );
    }
    for (final path in paths) {
      _pendingFileDeletions[path] = _version;
    }
    notifyListeners();
    var deletionCommitted = false;
    try {
      await _finishDeletion();
      deletionCommitted = true;
    } on AlbumDeletionException catch (error) {
      deletionCommitted = error.committed;
      rethrow;
    } finally {
      if (deletionCommitted) {
        for (final group in groups.entries) {
          if (group.value.isEmpty) continue;
          _emitLocalMutation(
            LocalLibraryMutationEvent(
              kind: LocalLibraryMutationKind.photosDeleted,
              albumId: group.key,
              photoIds: List<String>.unmodifiable(group.value),
            ),
          );
        }
      }
    }
  }

  /// 串行化全部回收站变更，确保并发软删/恢复/永久删除/清空按序提交，写盘失败回滚互不踩踏。
  Future<T> _enqueueTrashMutation<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _trashMutationQueue;
    Future<void> run() async {
      try {
        await previous;
      } catch (_) {
        // 前序失败不得阻塞后续排队变更。
      }
      try {
        final result = await action();
        if (!completer.isCompleted) {
          completer.complete(result);
        }
      } catch (error, stack) {
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      }
    }

    _trashMutationQueue = run();
    return completer.future;
  }

  String _buildTrashPersistenceErrorMessage(String fallbackPrefix) {
    final detail = lastPersistenceError?.trim();
    if (detail != null && detail.isNotEmpty) {
      final friendly = DiagnosticLogService.describeStructuredError(detail);
      return '$fallbackPrefix：$friendly';
    }
    return '$fallbackPrefix，原内容已保留，请稍后重试';
  }

  void _rollbackUncommittedVersion({
    required int previousVersion,
    required int targetVersion,
    required int previousPersistedVersion,
  }) {
    if (_version == targetVersion &&
        _persistedVersion == previousPersistedVersion) {
      _debounce?.cancel();
      _debounce = null;
      _version = previousVersion;
      if (_persistedVersion < _version && !_storageFrozen && !_disposed) {
        _scheduleWrite(bumpVersion: false);
      }
    }
  }

  /// 软删除单个相册内的指定照片至 30 天本地回收站（保留物理文件与心动/悄悄话），
  /// 必须确认本次快照持久化落盘后才返回可用于一键撤销的 batchId；落盘失败精准回滚并抛出 [AlbumDeletionException]。
  Future<String?> softDeletePhotos({
    required String albumId,
    required List<String> photoIds,
    DateTime? now,
  }) async {
    if (photoIds.isEmpty) return null;
    return softDeletePhotoBatch(<String, List<String>>{
      albumId: photoIds,
    }, now: now);
  }

  /// 跨相册批量软删除照片至 30 天本地回收站（串行队列 + 单次事务持久化确认），返回 batchId；
  /// 冻结态或写盘失败时精准回滚本次变更（绝不覆盖无关并发变更）并抛出 `AlbumDeletionException(committed: false)`。
  Future<String?> softDeletePhotoBatch(
    Map<String, List<String>> groups, {
    DateTime? now,
  }) {
    if (groups.isEmpty) return Future<String?>.value(null);
    return _enqueueTrashMutation(
      () => _softDeletePhotoBatchImpl(groups, now: now),
    );
  }

  Future<String?> _softDeletePhotoBatchImpl(
    Map<String, List<String>> groups, {
    DateTime? now,
  }) async {
    if (groups.isEmpty) return null;
    if (_disposed || _storageFrozen) {
      throw AlbumDeletionException(
        committed: false,
        cause: StateError('Storage is frozen or disposed during soft delete'),
        message: '当前正在同步或恢复数据，暂时无法移入回收站，请稍后重试',
      );
    }
    final current = now ?? DateTime.now();
    final nowMs = current.millisecondsSinceEpoch;
    final batchId = 'trash_batch_${nowMs}_${_idSeq++}';
    final plan = AlbumCrudHelper.planSoftDeletePhotoBatch(
      albums: _albums,
      groups: groups,
      nowMs: nowMs,
      batchId: batchId,
      nextTrashId: () => 'tr_${nowMs}_${_idSeq++}',
    );
    if (plan.isEmpty) return null;

    for (final entry in plan.updatedAlbumsByIndex.entries) {
      _albums[entry.key] = entry.value;
    }

    final createdTrashIds = plan.createdTrashItems
        .map((item) => item.id)
        .toSet();
    final reloadEpoch = _reloadEpoch;
    final previousVersion = _version;
    final previousPersistedVersion = _persistedVersion;

    _trashItems.addAll(plan.createdTrashItems);
    _revokeSearch(plan.createdTrashItems.expand((e) => e.allPhotos).map((p) => p.id));
    _notifyLibraryDataChanged();
    _scheduleWrite();
    final targetVersion = _version;

    try {
      await flushChanges();
      if (reloadEpoch != _reloadEpoch || _persistedVersion < targetVersion) {
        throw StateError('Soft-delete snapshot was not durably persisted');
      }
    } catch (error) {
      if (reloadEpoch == _reloadEpoch) {
        _trashItems.removeWhere((item) => createdTrashIds.contains(item.id));
        for (final diff in plan.albumDiffs) {
          final curIdx = _albums.indexWhere((a) => a.albumId == diff.albumId);
          if (curIdx < 0) continue;
          _albums[curIdx] = AlbumCrudHelper.rollbackSoftDeleteAlbumDiff(
            _albums[curIdx],
            diff,
          );
        }
        _rollbackUncommittedVersion(
          previousVersion: previousVersion,
          targetVersion: targetVersion,
          previousPersistedVersion: previousPersistedVersion,
        );
        _notifyLibraryDataChanged();
      }
      throw AlbumDeletionException(
        committed: false,
        cause: error,
        message: _buildTrashPersistenceErrorMessage('未能移入回收站'),
      );
    }
    for (final diff in plan.albumDiffs) {
      _emitLocalMutation(
        LocalLibraryMutationEvent(
          kind: LocalLibraryMutationKind.photosSoftDeleted,
          albumId: diff.albumId,
          photos: diff.removed.map((e) => e.photo).toList(growable: false),
          photoIds: diff.removed.map((e) => e.photo.id).toList(growable: false),
          payload: <String, Object?>{'batchId': batchId},
        ),
      );
    }
    return batchId;
  }

  /// 软删除整本相册至 30 天本地回收站（保留照片、伴生实况视频、专属 BGM 与全部互动），
  /// 必须确认持久化落盘后才返回 batchId；失败精准回滚并抛出 `AlbumDeletionException(committed: false)`。
  Future<String?> softDeleteAlbum(String albumId, {DateTime? now}) {
    return _enqueueTrashMutation(
      () => _softDeleteAlbumImpl(albumId, now: now),
    );
  }

  Future<String?> _softDeleteAlbumImpl(
    String albumId, {
    DateTime? now,
  }) async {
    if (_disposed || _storageFrozen) {
      throw AlbumDeletionException(
        committed: false,
        cause: StateError('Storage is frozen or disposed during album soft delete'),
        message: '当前正在同步或恢复数据，暂时无法将相册移入回收站，请稍后重试',
      );
    }
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return null;
    final previousClockFilterId = _prefs.clockAlbumFilterId;
    final clearedClockFilter = previousClockFilterId == albumId;
    final removed = _albums.removeAt(idx);
    if (clearedClockFilter) {
      _prefs = _prefs.copyWith(clearClockAlbumFilterId: true);
    }
    final current = now ?? DateTime.now();
    final nowMs = current.millisecondsSinceEpoch;
    final batchId = 'trash_batch_${nowMs}_${_idSeq++}';
    final createdItem = AlbumCrudHelper.buildTrashItemForAlbum(
      album: removed,
      nowMs: nowMs,
      batchId: batchId,
      trashId: 'tr_${nowMs}_${_idSeq++}',
    );

    final reloadEpoch = _reloadEpoch;
    final previousVersion = _version;
    final previousPersistedVersion = _persistedVersion;

    _trashItems.add(createdItem);
    _revokeSearch(removed.photos.map((p) => p.id));
    _notifyLibraryDataChanged();
    _scheduleWrite();
    final targetVersion = _version;

    try {
      await flushChanges();
      if (reloadEpoch != _reloadEpoch || _persistedVersion < targetVersion) {
        throw StateError('Soft-delete album snapshot was not durably persisted');
      }
    } catch (error) {
      if (reloadEpoch == _reloadEpoch) {
        _trashItems.removeWhere((item) => item.id == createdItem.id);
        if (!_albums.any((a) => a.albumId == removed.albumId)) {
          final insertAt = idx.clamp(0, _albums.length);
          _albums.insert(insertAt, removed);
        }
        if (clearedClockFilter && _prefs.clockAlbumFilterId == null) {
          _prefs = _prefs.copyWith(clockAlbumFilterId: previousClockFilterId);
        }
        _rollbackUncommittedVersion(
          previousVersion: previousVersion,
          targetVersion: targetVersion,
          previousPersistedVersion: previousPersistedVersion,
        );
        _notifyLibraryDataChanged();
      }
      throw AlbumDeletionException(
        committed: false,
        cause: error,
        message: _buildTrashPersistenceErrorMessage('未能将相册移入回收站'),
      );
    }
    _emitLocalMutation(
      LocalLibraryMutationEvent(
        kind: LocalLibraryMutationKind.albumSoftDeleted,
        albumId: albumId,
        album: removed,
        photoIds: removed.photos.map((p) => p.id).toList(growable: false),
        payload: <String, Object?>{'batchId': batchId},
      ),
    );
    return batchId;
  }

  /// 撤销刚软删的整批照片或相册（常用于 5 秒底部 GlassToast 撤销按钮），
  /// 在串行队列中执行并等待持久化落盘确认；失败精准回滚并抛出 `AlbumDeletionException(committed: false)`。
  Future<int> restoreTrashBatch(String batchId) {
    final trimmed = batchId.trim();
    if (trimmed.isEmpty) return Future<int>.value(0);
    return _enqueueTrashMutation(() async {
      final ids = _trashItems
          .where((item) => item.batchId == trimmed)
          .map((item) => item.id)
          .toList(growable: false);
      if (ids.isEmpty) return 0;
      return _restoreTrashItemsImpl(ids);
    });
  }

  /// 从 30 天本地回收站恢复指定条目：优先恢复整本相册再恢复单张照片；
  /// 单张/批量照片按 `originalAlbumId` 恢复回原相册（封面为空自动补位）；
  /// 若原相册缺失则严格归入稳定 ID [recoveredMemoriesAlbumId] 的「恢复的回忆」相册（绝不按标题误合同名相册）；
  /// 必须持久化落盘确认后才返回恢复条数，失败精准回滚并抛出 `AlbumDeletionException(committed: false)`。
  Future<int> restoreTrashItems(List<String> trashItemIds) {
    if (trashItemIds.isEmpty) return Future<int>.value(0);
    return _enqueueTrashMutation(() => _restoreTrashItemsImpl(trashItemIds));
  }

  Future<int> _restoreTrashItemsImpl(List<String> trashItemIds) async {
    if (trashItemIds.isEmpty) return 0;
    if (_disposed || _storageFrozen) {
      throw AlbumDeletionException(
        committed: false,
        cause: StateError('Storage is frozen or disposed during trash restore'),
        message: '当前正在同步或恢复数据，暂时无法从回收站恢复，请稍后重试',
      );
    }
    final targetIds = trashItemIds.toSet();
    final matchedWithIndices = <({int index, TrashItemModel item})>[];
    for (var i = 0; i < _trashItems.length; i++) {
      final item = _trashItems[i];
      if (targetIds.contains(item.id)) {
        matchedWithIndices.add((index: i, item: item));
      }
    }
    if (matchedWithIndices.isEmpty) return 0;

    final matched =
        matchedWithIndices.map((entry) => entry.item).toList()..sort((a, b) {
          if (a.kind != b.kind) {
            return a.kind == TrashItemKind.album ? -1 : 1;
          }
          return a.deletedAtEpochMs.compareTo(b.deletedAtEpochMs);
        });

    final categoriesBefore = _categories.toSet();
    final albumsBeforeById = <String, AlbumModel>{
      for (final album in _albums) album.albumId: album,
    };
    final createdAlbumIds = <String>{};
    final addedPhotoIdsByAlbum = <String, Set<String>>{};

    var restoredCount = 0;
    final restoredIds = <String>{};
    for (final item in matched) {
      if (item.kind == TrashItemKind.album) {
        final album = item.album;
        if (album == null) {
          restoredIds.add(item.id);
          continue;
        }
        final existedBefore = albumsBeforeById.containsKey(album.albumId);
        final existingBeforeIds = existedBefore
            ? albumsBeforeById[album.albumId]!.photos.map((p) => p.id).toSet()
            : const <String>{};
        _restoreAlbumRecord(album);
        if (!existedBefore) {
          createdAlbumIds.add(album.albumId);
        }
        final tracked = addedPhotoIdsByAlbum.putIfAbsent(
          album.albumId,
          () => <String>{},
        );
        for (final p in album.photos) {
          if (!existingBeforeIds.contains(p.id)) {
            tracked.add(p.id);
          }
        }
        restoredIds.add(item.id);
        restoredCount++;
      } else {
        final photo = item.photo;
        if (photo == null) {
          restoredIds.add(item.id);
          continue;
        }
        final albumIdx = _restoreSinglePhotoRecord(
          photo,
          targetAlbumId: item.originalAlbumId,
          fallbackAlbumTitle: recoveredMemoriesAlbumTitle,
          fallbackCategory: _categories.isEmpty ? '' : _categories.first,
          preserveTargetAlbumId: false,
          missingTargetAlbumId: recoveredMemoriesAlbumId,
          matchByTitleFallback: false,
        );
        if (albumIdx >= 0 && albumIdx < _albums.length) {
          final targetAlbum = _albums[albumIdx];
          final existedBefore = albumsBeforeById.containsKey(
            targetAlbum.albumId,
          );
          if (!existedBefore) {
            createdAlbumIds.add(targetAlbum.albumId);
          }
          final beforePhotos = existedBefore
              ? albumsBeforeById[targetAlbum.albumId]!.photos
                    .map((p) => p.id)
                    .toSet()
              : const <String>{};
          if (!beforePhotos.contains(photo.id)) {
            addedPhotoIdsByAlbum
                .putIfAbsent(targetAlbum.albumId, () => <String>{})
                .add(photo.id);
          }
        }
        restoredIds.add(item.id);
        restoredCount++;
      }
    }

    final mutatedAlbumsSnapshot = <String, ({String cover, String closing})>{
      for (final albumId in addedPhotoIdsByAlbum.keys)
        if (_albums.any((a) => a.albumId == albumId))
          albumId: (() {
            final album = _albums.firstWhere((a) => a.albumId == albumId);
            return (cover: album.coverPhotoId, closing: album.closingLine);
          })(),
    };
    final addedCategories = _categories
        .where((cat) => !categoriesBefore.contains(cat))
        .toSet();

    final reloadEpoch = _reloadEpoch;
    final previousVersion = _version;
    final previousPersistedVersion = _persistedVersion;

    _trashItems.removeWhere((item) => restoredIds.contains(item.id));
    if (restoredCount > 0 || restoredIds.isNotEmpty) {
      _notifyLibraryDataChanged();
      _scheduleWrite();
      final targetVersion = _version;
      try {
        await flushChanges();
        if (reloadEpoch != _reloadEpoch || _persistedVersion < targetVersion) {
          throw StateError('Trash restore snapshot was not durably persisted');
        }
      } catch (error) {
        if (reloadEpoch == _reloadEpoch) {
          // 1) 精准回滚新建相册与既有相册中本次新增的照片/封面/尾注
          for (final entry in addedPhotoIdsByAlbum.entries) {
            final albumId = entry.key;
            final addedPhotoIds = entry.value;
            final curIdx = _albums.indexWhere((a) => a.albumId == albumId);
            if (curIdx < 0) continue;
            final currentAlbum = _albums[curIdx];
            if (createdAlbumIds.contains(albumId)) {
              final remainingPhotos = currentAlbum.photos
                  .where((p) => !addedPhotoIds.contains(p.id))
                  .toList(growable: false);
              if (remainingPhotos.isEmpty) {
                _albums.removeAt(curIdx);
              } else {
                final nextCover =
                    remainingPhotos.any(
                      (p) => p.id == currentAlbum.coverPhotoId,
                    )
                    ? currentAlbum.coverPhotoId
                    : remainingPhotos.first.id;
                _albums[curIdx] = currentAlbum.copyWith(
                  photos: remainingPhotos,
                  coverPhotoId: nextCover,
                  closingLine: '那天一共 ${remainingPhotos.length} 张，下一次去哪呢',
                );
              }
            } else {
              final beforeAlbum = albumsBeforeById[albumId];
              final mutated = mutatedAlbumsSnapshot[albumId];
              final remainingPhotos = currentAlbum.photos
                  .where((p) => !addedPhotoIds.contains(p.id))
                  .toList(growable: false);
              final remainingIds = remainingPhotos.map((p) => p.id).toSet();
              final restoredCover =
                  (beforeAlbum != null &&
                      mutated != null &&
                      currentAlbum.coverPhotoId == mutated.cover &&
                      (beforeAlbum.coverPhotoId.isEmpty ||
                          remainingIds.contains(beforeAlbum.coverPhotoId)))
                  ? beforeAlbum.coverPhotoId
                  : (remainingIds.contains(currentAlbum.coverPhotoId)
                        ? currentAlbum.coverPhotoId
                        : (remainingPhotos.isNotEmpty
                              ? remainingPhotos.first.id
                              : ''));
              final restoredClosing =
                  (beforeAlbum != null &&
                      mutated != null &&
                      currentAlbum.closingLine == mutated.closing &&
                      remainingPhotos.length == beforeAlbum.photos.length)
                  ? beforeAlbum.closingLine
                  : '那天一共 ${remainingPhotos.length} 张，下一次去哪呢';
              _albums[curIdx] = currentAlbum.copyWith(
                photos: remainingPhotos,
                coverPhotoId: restoredCover,
                closingLine: restoredClosing,
              );
            }
          }
          // 2) 精准移除仅由本次恢复创建且不再被任何相册引用的分类
          if (addedCategories.isNotEmpty) {
            final usedCategories = _albums.map((a) => a.category).toSet();
            _categories.removeWhere(
              (cat) =>
                  addedCategories.contains(cat) &&
                  !usedCategories.contains(cat),
            );
          }
          // 3) 按原顺序插回本次被移出的回收站条目
          final existingTrashIds = _trashItems.map((item) => item.id).toSet();
          for (final entry in matchedWithIndices) {
            if (existingTrashIds.contains(entry.item.id)) continue;
            final insertAt = entry.index.clamp(0, _trashItems.length);
            _trashItems.insert(insertAt, entry.item);
            existingTrashIds.add(entry.item.id);
          }
          _rollbackUncommittedVersion(
            previousVersion: previousVersion,
            targetVersion: targetVersion,
            previousPersistedVersion: previousPersistedVersion,
          );
          _notifyLibraryDataChanged();
        }
        throw AlbumDeletionException(
          committed: false,
          cause: error,
          message: _buildTrashPersistenceErrorMessage('从回收站恢复未能保存'),
        );
      }
      unawaited(_hydratePalettes());
      for (final entry in addedPhotoIdsByAlbum.entries) {
        if (entry.value.isEmpty) continue;
        _emitLocalMutation(
          LocalLibraryMutationEvent(
            kind: LocalLibraryMutationKind.trashRestored,
            albumId: entry.key,
            photoIds: entry.value.toList(growable: false),
          ),
        );
      }
    }
    return restoredCount;
  }

  void _restoreAlbumRecord(AlbumModel album) {
    final cleanCat = album.category.trim();
    if (cleanCat.isNotEmpty &&
        cleanCat != '全部' &&
        !_categories.contains(cleanCat)) {
      _categories.add(cleanCat);
    }
    final existingIdx = _albums.indexWhere((a) => a.albumId == album.albumId);
    if (existingIdx < 0) {
      _albums.add(album);
      return;
    }
    final existing = _albums[existingIdx];
    final existingPhotoIds = existing.photos.map((p) => p.id).toSet();
    final merged = <PhotoItem>[
      ...existing.photos,
      ...album.photos.where((p) => !existingPhotoIds.contains(p.id)),
    ];
    final hasValidExistingCover =
        existing.coverPhotoId.isNotEmpty &&
        merged.any(
          (p) => p.id == existing.coverPhotoId && p.assetPath.trim().isNotEmpty,
        );
    final hasValidIncomingCover =
        album.coverPhotoId.isNotEmpty &&
        merged.any(
          (p) => p.id == album.coverPhotoId && p.assetPath.trim().isNotEmpty,
        );
    final nextCover = hasValidExistingCover
        ? existing.coverPhotoId
        : (hasValidIncomingCover
              ? album.coverPhotoId
              : (merged.isNotEmpty ? merged.first.id : ''));
    _albums[existingIdx] = existing.copyWith(
      photos: merged,
      coverPhotoId: nextCover,
      closingLine: '那天一共 ${merged.length} 张，下一次去哪呢',
    );
  }

  int _restoreSinglePhotoRecord(
    PhotoItem photo, {
    String? targetAlbumId,
    required String fallbackAlbumTitle,
    String? fallbackCategory,
    bool preserveTargetAlbumId = false,
    String? missingTargetAlbumId,
    bool matchByTitleFallback = true,
  }) {
    final cleanTargetId = targetAlbumId?.trim();
    var targetIdx = (cleanTargetId != null && cleanTargetId.isNotEmpty)
        ? _albums.indexWhere((a) => a.albumId == cleanTargetId)
        : -1;
    final cleanMissingId = missingTargetAlbumId?.trim();
    if (targetIdx < 0) {
      if (matchByTitleFallback) {
        targetIdx = _albums.indexWhere((a) => a.title == fallbackAlbumTitle);
      } else if (cleanMissingId != null && cleanMissingId.isNotEmpty) {
        targetIdx = _albums.indexWhere((a) => a.albumId == cleanMissingId);
      }
    }
    if (targetIdx >= 0) {
      final album = _albums[targetIdx];
      final alreadyExists = album.photos.any((p) => p.id == photo.id);
      if (alreadyExists) return targetIdx;
      final updatedPhotos = <PhotoItem>[...album.photos, photo];
      final hasValidCover =
          album.coverPhotoId.isNotEmpty &&
          updatedPhotos.any(
            (p) => p.id == album.coverPhotoId && p.assetPath.trim().isNotEmpty,
          );
      final nextCover = hasValidCover ? album.coverPhotoId : photo.id;
      _albums[targetIdx] = album.copyWith(
        photos: updatedPhotos,
        coverPhotoId: nextCover,
        closingLine: '那天一共 ${updatedPhotos.length} 张，下一次去哪呢',
      );
      return targetIdx;
    }

    final trimmedFallback = fallbackCategory?.trim();
    final String cleanCat;
    if (trimmedFallback != null &&
        trimmedFallback.isNotEmpty &&
        trimmedFallback != '全部') {
      cleanCat = trimmedFallback;
    } else {
      cleanCat = _categories.isEmpty ? '' : _categories.first;
    }
    if (cleanCat.isNotEmpty && !_categories.contains(cleanCat)) {
      _categories.add(cleanCat);
    }
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final String resolvedAlbumId;
    if (!matchByTitleFallback &&
        cleanMissingId != null &&
        cleanMissingId.isNotEmpty) {
      resolvedAlbumId = cleanMissingId;
    } else if (preserveTargetAlbumId &&
        cleanTargetId != null &&
        cleanTargetId.isNotEmpty &&
        !_albums.any((a) => a.albumId == cleanTargetId)) {
      resolvedAlbumId = cleanTargetId;
    } else {
      resolvedAlbumId = 'album_${nowMs}_${_idSeq++}';
    }
    _albums.add(
      AlbumModel(
        albumId: resolvedAlbumId,
        title: fallbackAlbumTitle,
        date: photo.dateLabel.isNotEmpty ? photo.dateLabel : _formatDate(now),
        subtitle: '从珍藏记忆中找回的光影',
        coupleLabel: _coupleLabel,
        coverPhotoId: photo.id,
        closingLine: '那天一共 1 张，下一次去哪呢',
        photos: <PhotoItem>[photo],
        category: cleanCat,
        createdAtMs: nowMs,
      ),
    );
    return _albums.length - 1;
  }

  /// 从回收站彻底物理销毁指定条目（严格两步：先单次快照持久化确认再执行物理文件与互动清理）。
  /// - Step 1 快照落盘失败：精准回滚回收站条目与清理队列，抛出 `AlbumDeletionException(committed: false)`；
  /// - Step 2 物理文件或互动清理失败：条目保持已删除并保留持久化重试队列，抛出 `AlbumDeletionException(committed: true)`。
  Future<int> purgeTrashItems(
    List<String> trashItemIds, {
    bool deleteLocalFiles = true,
  }) {
    if (trashItemIds.isEmpty) return Future<int>.value(0);
    return _enqueueTrashMutation(
      () => _purgeTrashItemsImpl(
        trashItemIds,
        deleteLocalFiles: deleteLocalFiles,
      ),
    );
  }

  /// 一键清空回收站全部条目并彻底物理清理（严格两步持久化确认）。
  Future<int> emptyTrash({bool deleteLocalFiles = true}) {
    return _enqueueTrashMutation(() async {
      if (_trashItems.isEmpty) return 0;
      final ids = _trashItems.map((item) => item.id).toList(growable: false);
      return _purgeTrashItemsImpl(ids, deleteLocalFiles: deleteLocalFiles);
    });
  }

  Future<int> _purgeTrashItemsImpl(
    List<String> trashItemIds, {
    required bool deleteLocalFiles,
  }) async {
    if (trashItemIds.isEmpty) return 0;
    if (_disposed || _storageFrozen) {
      throw AlbumDeletionException(
        committed: false,
        cause: StateError('Storage is frozen or disposed during trash purge'),
        message: '当前正在同步或恢复数据，暂时无法永久删除，请稍后重试',
      );
    }
    final targetIds = trashItemIds.toSet();
    final removedWithIndices = <({int index, TrashItemModel item})>[];
    for (var i = 0; i < _trashItems.length; i++) {
      final item = _trashItems[i];
      if (targetIds.contains(item.id)) {
        removedWithIndices.add((index: i, item: item));
      }
    }
    if (removedWithIndices.isEmpty) return 0;
    final removed = removedWithIndices
        .map((entry) => entry.item)
        .toList(growable: false);
    final removedIds = removed.map((item) => item.id).toSet();

    final previousPendingInteractions =
        <String, ({String path, bool isLocal, int version})?>{};
    final previousPendingFiles = <String, int?>{};
    for (final item in removed) {
      for (final photo in item.allPhotos) {
        previousPendingInteractions.putIfAbsent(
          photo.id,
          () => _pendingInteractionCleanups[photo.id],
        );
      }
      if (deleteLocalFiles) {
        for (final path in item.referencedLocalMediaPaths) {
          previousPendingFiles.putIfAbsent(
            path,
            () => _pendingFileDeletions[path],
          );
        }
      }
    }

    final reloadEpoch = _reloadEpoch;
    final previousVersion = _version;
    final previousPersistedVersion = _persistedVersion;

    // Step 1: 单次快照持久化确认（移除回收站条目 + 登记待删文件/互动清理队列）
    _trashItems.removeWhere((item) => removedIds.contains(item.id));
    _enqueueTrashPhysicalCleanup(removed, deleteLocalFiles: deleteLocalFiles);
    final targetVersion = _version;
    _notifyLibraryDataChanged();

    try {
      await flushChanges();
      if (reloadEpoch != _reloadEpoch || _persistedVersion < targetVersion) {
        throw StateError('Trash purge snapshot was not durably persisted');
      }
    } catch (error) {
      if (reloadEpoch == _reloadEpoch) {
        final existingIds = _trashItems.map((item) => item.id).toSet();
        for (final entry in removedWithIndices) {
          if (existingIds.contains(entry.item.id)) continue;
          final insertAt = entry.index.clamp(0, _trashItems.length);
          _trashItems.insert(insertAt, entry.item);
          existingIds.add(entry.item.id);
        }
        for (final entry in previousPendingInteractions.entries) {
          final currentMeta = _pendingInteractionCleanups[entry.key];
          if (currentMeta != null && currentMeta.version == targetVersion) {
            if (entry.value == null) {
              _pendingInteractionCleanups.remove(entry.key);
            } else {
              _pendingInteractionCleanups[entry.key] = entry.value!;
            }
          }
        }
        for (final entry in previousPendingFiles.entries) {
          if (_pendingFileDeletions[entry.key] == targetVersion) {
            if (entry.value == null) {
              _pendingFileDeletions.remove(entry.key);
            } else {
              _pendingFileDeletions[entry.key] = entry.value!;
            }
          }
        }
        _rollbackUncommittedVersion(
          previousVersion: previousVersion,
          targetVersion: targetVersion,
          previousPersistedVersion: previousPersistedVersion,
        );
        _notifyLibraryDataChanged();
      }
      throw AlbumDeletionException(
        committed: false,
        cause: error,
        message: _buildTrashPersistenceErrorMessage('永久删除未能保存'),
      );
    }

    // Step 2: 快照已落盘提交 -> 执行物理文件与互动清理；失败或中途冻结则保留已删态与持久化重试队列。
    try {
      if (_disposed || _storageFrozen) {
        throw StateError('Storage is frozen before post-commit cleanup');
      }
      final freezeEpochBeforeCleanup = _freezeEpoch;
      await _runPostCommitCleanupsMerged();
      if (reloadEpoch == _reloadEpoch &&
          (freezeEpochBeforeCleanup != _freezeEpoch || _storageFrozen)) {
        final hasRemainingFiles = previousPendingFiles.keys.any(
          _pendingFileDeletions.containsKey,
        );
        final hasRemainingInteractions = previousPendingInteractions.keys.any(
          _pendingInteractionCleanups.containsKey,
        );
        if (hasRemainingFiles || hasRemainingInteractions) {
          throw StateError('Storage freeze interrupted post-commit cleanup');
        }
      }
    } catch (error) {
      throw AlbumDeletionException(
        committed: true,
        cause: error,
        message: '已从回收站移除，残留文件或互动清理将在稍后或重启后自动继续',
      );
    }
    return removed.length;
  }

  /// 后台静默扫描并彻底销毁超过 30 天留存期的回收站条目（串行入队，冻结期跳过，异常不外抛留待下次重试）。
  Future<int> purgeExpiredTrashIfNeeded({
    DateTime? now,
    MemoryInteractionStore? interactionStore,
  }) {
    if (_disposed || _storageFrozen || _trashItems.isEmpty) {
      return Future<int>.value(0);
    }
    return _enqueueTrashMutation(() async {
      if (_disposed || _storageFrozen || _trashItems.isEmpty) return 0;
      final current = now ?? DateTime.now();
      final expiredIds = _trashItems
          .where((item) => item.isExpiredAt(current))
          .map((item) => item.id)
          .toList(growable: false);
      if (expiredIds.isEmpty) return 0;
      try {
        final purged = await _purgeTrashItemsImpl(
          expiredIds,
          deleteLocalFiles: true,
        );
        if (interactionStore != null &&
            _durableInteractionCleanup == null &&
            onPhotosDeletedCommitted == null) {
          await interactionStore.reconcileOrphans(collectAllValidPhotoIds());
        }
        return purged;
      } on AlbumDeletionException catch (error) {
        // Step 1 失败已自动回滚返回 0；Step 2 失败条目已持久删除、清理队列留待下次重试。
        return error.committed ? expiredIds.length : 0;
      } catch (_) {
        return 0;
      }
    });
  }

  void _enqueueTrashPhysicalCleanup(
    List<TrashItemModel> removedItems, {
    required bool deleteLocalFiles,
  }) {
    _scheduleWrite();
    for (final item in removedItems) {
      for (final photo in item.allPhotos) {
        _pendingInteractionCleanups[photo.id] = (
          path: photo.assetPath,
          isLocal: photo.isLocalFile,
          version: _version,
        );
      }
      if (deleteLocalFiles) {
        for (final path in item.referencedLocalMediaPaths) {
          _pendingFileDeletions[path] = _version;
        }
      }
    }
  }

  /// 暗室迁入专用：单次原子快照移出指定照片（及按需删空册）、记录 [transferOpId]
  /// 并将 [pendingPlaintextDeletions] 合并入持久化 `_pendingFileDeletions` 队列；
  /// 写盘失败时整体回滚内存状态并向上抛出异常；重复调用同一已提交 [transferOpId] 严格幂等。
  Future<List<PhotoItem>> removePhotosForVaultTransfer(
    String albumId,
    List<String> photoIds, {
    bool removeEmptyAlbum = false,
    String? transferOpId,
    List<String> pendingPlaintextDeletions = const <String>[],
    bool deferFileCleanup = false,
  }) async {
    final cleanOpId = transferOpId?.trim();
    final hasOpId = cleanOpId != null && cleanOpId.isNotEmpty;
    if (hasOpId && hasCommittedVaultTransferOp(cleanOpId)) {
      var queuedNewPaths = false;
      final nextPaths = pendingPlaintextDeletions
          .map((p) => p.trim())
          .where(
            (p) =>
                p.isNotEmpty &&
                !p.startsWith('assets/') &&
                !p.startsWith('sync://'),
          )
          .toList(growable: false);
      if (nextPaths.isNotEmpty) {
        final toAdd = <String>[];
        for (final path in nextPaths) {
          if (!_pendingFileDeletions.containsKey(path) &&
              !_deletedLocalPhotoPaths.contains(path) &&
              !containsMediaPath(path)) {
            toAdd.add(path);
          }
        }
        if (toAdd.isNotEmpty) {
          if (_storageFrozen) {
            throw StateError('Storage is frozen during vault transfer');
          }
          final previousPending = Map<String, int>.of(_pendingFileDeletions);
          final previousHeld = <String, List<String>>{
            for (final entry in _heldVaultDeletions.entries)
              entry.key: List<String>.of(entry.value),
          };
          final previousVersion = _version;
          _scheduleWrite();
          for (final path in toAdd) {
            _pendingFileDeletions[path] = _version;
          }
          if (deferFileCleanup) {
            final existingHeld = _heldVaultDeletions[cleanOpId];
            final mergedHeld = <String>{...?existingHeld, ...toAdd};
            _heldVaultDeletions[cleanOpId] = mergedHeld.toList(growable: false);
          }
          try {
            await flushChanges();
            queuedNewPaths = true;
          } catch (_) {
            _pendingFileDeletions
              ..clear()
              ..addAll(previousPending);
            _heldVaultDeletions
              ..clear()
              ..addAll(previousHeld);
            if (_persistedVersion == previousVersion) {
              _debounce?.cancel();
              _debounce = null;
              _version = previousVersion;
            }
            rethrow;
          }
        }
      }
      if (!deferFileCleanup &&
          (queuedNewPaths || _hasUnheldPendingFileDeletions)) {
        await flushPendingFileDeletionsNow();
      }
      return const <PhotoItem>[];
    }

    if (photoIds.isEmpty) return const <PhotoItem>[];
    if (_storageFrozen) {
      throw StateError('Storage is frozen during vault transfer');
    }
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return const <PhotoItem>[];
    final album = _albums[idx];
    final idSet = photoIds.toSet();
    final removed = album.photos
        .where((p) => idSet.contains(p.id))
        .toList(growable: false);
    if (removed.isEmpty) return const <PhotoItem>[];

    final previousAlbums = List<AlbumModel>.of(_albums);
    final previousOpIds = List<String>.of(_committedVaultTransferOpIds);
    final previousPendingDeletions = Map<String, int>.of(_pendingFileDeletions);
    final previousHeldDeletions = <String, List<String>>{
      for (final entry in _heldVaultDeletions.entries)
        entry.key: List<String>.of(entry.value),
    };
    final previousVersion = _version;

    final remaining = album.photos
        .where((p) => !idSet.contains(p.id))
        .toList(growable: false);
    if (removeEmptyAlbum && remaining.isEmpty) {
      _albums.removeAt(idx);
    } else {
      final nextCover = remaining.any((p) => p.id == album.coverPhotoId)
          ? album.coverPhotoId
          : (remaining.isEmpty ? '' : remaining.first.id);
      final resetCrop = remaining.isEmpty || nextCover != album.coverPhotoId;
      _albums[idx] = album.copyWith(
        photos: remaining,
        coverPhotoId: nextCover,
        coverAlignmentX: resetCrop ? 0.0 : null,
        coverAlignmentY: resetCrop ? 0.0 : null,
        coverScale: resetCrop ? 1.0 : null,
        closingLine: '那天一共 ${remaining.length} 张，下一次去哪呢',
      );
    }
    if (hasOpId) {
      _recordCommittedVaultTransferOpId(cleanOpId);
    }
    _revokeSearch(removed.map((p) => p.id));
    _notifyLibraryDataChanged();
    _scheduleWrite();
    final normalizedPendingPaths = <String>[];
    for (final rawPath in pendingPlaintextDeletions) {
      final path = rawPath.trim();
      if (path.isNotEmpty &&
          !path.startsWith('assets/') &&
          !path.startsWith('sync://')) {
        _pendingFileDeletions[path] = _version;
        normalizedPendingPaths.add(path);
      }
    }
    if (deferFileCleanup && hasOpId && normalizedPendingPaths.isNotEmpty) {
      _heldVaultDeletions[cleanOpId] = List<String>.unmodifiable(
        normalizedPendingPaths.toSet(),
      );
    }
    try {
      await flushChanges();
    } catch (_) {
      _albums
        ..clear()
        ..addAll(previousAlbums);
      _committedVaultTransferOpIds
        ..clear()
        ..addAll(previousOpIds);
      _pendingFileDeletions
        ..clear()
        ..addAll(previousPendingDeletions);
      _heldVaultDeletions
        ..clear()
        ..addAll(previousHeldDeletions);
      if (_persistedVersion == previousVersion) {
        _debounce?.cancel();
        _debounce = null;
        _version = previousVersion;
      }
      _notifyLibraryDataChanged();
      rethrow;
    }
    _emitPhotosTransferredToVault(
      removed.map((p) => p.id).toList(growable: false),
    );
    if (!deferFileCleanup && normalizedPendingPaths.isNotEmpty) {
      await flushPendingFileDeletionsNow();
    }
    return removed;
  }

  /// 立即冲刷持久化 `_pendingFileDeletions` 队列：
  /// 若传入 [releaseVaultOpId]，先解除该暗室迁移事务的延迟删除 hold 并落盘持久化；
  /// 逐项复核公开相册（照片/实况/BGM）与 30 天回收站均无有效引用（且未被其它暗室事务 hold）后再物理删盘，
  /// 删除失败的路径严格保留在队列中供后续/冷启重试；返回所有未受 hold 的待删队列是否已全部清空。
  Future<bool> flushPendingFileDeletionsNow({String? releaseVaultOpId}) async {
    final cleanReleaseId = releaseVaultOpId?.trim();
    final hasReleaseId = cleanReleaseId != null && cleanReleaseId.isNotEmpty;
    if (_disposed || _storageFrozen) {
      if (hasReleaseId && _heldVaultDeletions.containsKey(cleanReleaseId)) {
        return false;
      }
      return !_hasUnheldPendingFileDeletions;
    }
    final previousVersion = _version;
    List<String>? releasedHeldPaths;
    if (hasReleaseId) {
      releasedHeldPaths = _heldVaultDeletions.remove(cleanReleaseId);
      if (releasedHeldPaths != null) {
        _scheduleWrite();
      }
    }
    void rollbackReleasedHold() {
      if (releasedHeldPaths == null || !hasReleaseId) return;
      _heldVaultDeletions[cleanReleaseId] = releasedHeldPaths;
      if (_persistedVersion == previousVersion) {
        _debounce?.cancel();
        _debounce = null;
        _version = previousVersion;
      }
    }

    if (_pendingFileDeletions.isEmpty) {
      if (releasedHeldPaths != null) {
        try {
          await flushChanges();
        } catch (_) {
          rollbackReleasedHold();
          return false;
        }
      }
      return true;
    }
    if (_persistedVersion < _version) {
      try {
        await flushChanges();
      } catch (_) {
        rollbackReleasedHold();
        return false;
      }
    }
    try {
      await _cleanupFiles(deferJournalPersist: false, throwOnFailure: false);
    } catch (_) {
      // 持久化更新或文件删除失败时保留队列供下次重试。
    }
    return !_hasUnheldPendingFileDeletions;
  }

  /// 暗室迁入专用：将整本相册移出公开图库（不进入回收站、不删本地文件），
  /// 必须确认落盘成功后才返回；落盘失败则回滚内存并抛出异常。
  Future<AlbumModel?> removeAlbumForVaultTransfer(String albumId) async {
    if (_storageFrozen) {
      throw StateError('Storage is frozen during vault transfer');
    }
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) return null;
    final previousAlbums = List<AlbumModel>.of(_albums);
    final previousPrefs = _prefs;
    final removed = _albums.removeAt(idx);
    if (_prefs.clockAlbumFilterId == albumId) {
      _prefs = _prefs.copyWith(clearClockAlbumFilterId: true);
    }
    _revokeSearch(removed.photos.map((p) => p.id));
    _notifyLibraryDataChanged();
    _releaseAlbumNotifierIfIdle(albumId);
    _scheduleWrite();
    try {
      await flushChanges();
    } catch (_) {
      _albums
        ..clear()
        ..addAll(previousAlbums);
      _prefs = previousPrefs;
      _notifyLibraryDataChanged();
      rethrow;
    }
    if (removed.photos.isNotEmpty) {
      _emitPhotosTransferredToVault(
        removed.photos.map((p) => p.id).toList(growable: false),
      );
    }
    return removed;
  }

  /// 暗室移出专用：将解密还原后的单张照片放回目标相册（若原相册不存在则放入 [fallbackAlbumTitle]），
  /// 必须确认落盘成功后才返回；落盘失败则回滚内存并向上抛异常，防止暗室误删密文致永久丢图。
  Future<void> restorePhotoFromVault({
    required PhotoItem photo,
    String? targetAlbumId,
    String fallbackAlbumTitle = '从暗室移出',
  }) async {
    if (_storageFrozen) {
      throw StateError('Storage is frozen during vault restore');
    }
    final previousAlbums = List<AlbumModel>.of(_albums);
    final previousCategories = List<String>.of(_categories);
    _restoreSinglePhotoRecord(
      photo,
      targetAlbumId: targetAlbumId,
      fallbackAlbumTitle: fallbackAlbumTitle,
    );
    _notifyLibraryDataChanged();
    _scheduleWrite();
    try {
      await flushChanges();
    } catch (_) {
      _albums
        ..clear()
        ..addAll(previousAlbums);
      _categories
        ..clear()
        ..addAll(previousCategories);
      _notifyLibraryDataChanged();
      rethrow;
    }
    unawaited(_hydratePalettes());
  }

  /// 暗室批量移出专用：单次原子事务将整批解密照片、可选专属 BGM 与 [transferOpId] 挂回公开图库，
  /// 仅执行 1 次 `flushChanges()`；若落盘失败则完整回滚 `_albums` / `_categories` / `_committedVaultTransferOpIds` 并向上抛异常；
  /// 重复传入同一已提交 [transferOpId] 严格幂等直接返回。
  Future<void> restorePhotosFromVaultBatch(
    List<VaultRestorePhotoEntry> entries, {
    String? transferOpId,
  }) async {
    final cleanOpId = transferOpId?.trim();
    final hasOpId = cleanOpId != null && cleanOpId.isNotEmpty;
    if (hasOpId && hasCommittedVaultTransferOp(cleanOpId)) {
      return;
    }
    if (entries.isEmpty && !hasOpId) return;
    if (_storageFrozen) {
      throw StateError('Storage is frozen during vault batch restore');
    }
    final previousAlbums = List<AlbumModel>.of(_albums);
    final previousCategories = List<String>.of(_categories);
    final previousOpIds = List<String>.of(_committedVaultTransferOpIds);
    final previousVersion = _version;

    for (final entry in entries) {
      final fallbackTitle = entry.fallbackAlbumTitle.trim().isNotEmpty
          ? entry.fallbackAlbumTitle.trim()
          : '恢复的回忆';
      _deletedLocalPhotoPaths.remove(entry.photo.assetPath);
      if (entry.photo.hasLocalMotionVideo) {
        _deletedLocalPhotoPaths.remove(entry.photo.motionVideoPath!);
      }
      final albumIdx = _restoreSinglePhotoRecord(
        entry.photo,
        targetAlbumId: entry.targetAlbumId,
        fallbackAlbumTitle: fallbackTitle,
        fallbackCategory: entry.fallbackCategory,
        preserveTargetAlbumId: true,
      );
      final cleanBgmPath = entry.bgmPath?.trim();
      if (albumIdx >= 0 &&
          cleanBgmPath != null &&
          cleanBgmPath.isNotEmpty &&
          !_albums[albumIdx].hasCustomBgm) {
        _deletedLocalPhotoPaths.remove(cleanBgmPath);
        final cleanBgmTitle = entry.bgmTitle?.trim();
        _albums[albumIdx] = _albums[albumIdx].copyWith(
          bgmPath: cleanBgmPath,
          bgmTitle: cleanBgmTitle != null && cleanBgmTitle.isNotEmpty
              ? cleanBgmTitle
              : '自定义配乐',
        );
      }
    }
    if (hasOpId) {
      _recordCommittedVaultTransferOpId(cleanOpId);
    }
    _notifyLibraryDataChanged();
    _scheduleWrite();
    try {
      await flushChanges();
    } catch (_) {
      _albums
        ..clear()
        ..addAll(previousAlbums);
      _categories
        ..clear()
        ..addAll(previousCategories);
      _committedVaultTransferOpIds
        ..clear()
        ..addAll(previousOpIds);
      if (_persistedVersion == previousVersion) {
        _debounce?.cancel();
        _debounce = null;
        _version = previousVersion;
      }
      _notifyLibraryDataChanged();
      rethrow;
    }
    unawaited(_hydratePalettes());
  }

  /// 暗室移出专用：将整本相册移回公开图库，必须确认落盘成功后才返回。
  Future<void> restoreAlbumFromVault(AlbumModel album) async {
    if (_storageFrozen) {
      throw StateError('Storage is frozen during vault restore');
    }
    final previousAlbums = List<AlbumModel>.of(_albums);
    final previousCategories = List<String>.of(_categories);
    _restoreAlbumRecord(album);
    _notifyLibraryDataChanged();
    _scheduleWrite();
    try {
      await flushChanges();
    } catch (_) {
      _albums
        ..clear()
        ..addAll(previousAlbums);
      _categories
        ..clear()
        ..addAll(previousCategories);
      _notifyLibraryDataChanged();
      rethrow;
    }
    unawaited(_hydratePalettes());
  }

  /// Retries an optimistic removal and any deferred file cleanup.
  Future<void> retryPendingDeletion() => _finishDeletion();

  Future<void> _finishDeletion() async {
    final deletionVersion = _version;
    try {
      await flushChanges();
      await _runPostCommitCleanupsMerged();
    } catch (error) {
      throw AlbumDeletionException(
        committed: _persistedVersion >= deletionVersion,
        cause: error,
      );
    }
  }

  /// 合并执行已落盘删除的互动清理与本地文件清理，将清理完成后的 journal 更新合并为至多 1 次写盘
  /// （整套硬删/清空回收站写盘次数由最多 3 次收敛至 <= 2 次）。
  Future<void> _runPostCommitCleanupsMerged() async {
    if (_storageFrozen) return;
    final reloadEpoch = _reloadEpoch;
    final freezeEpoch = _freezeEpoch;
    var journalDirty = false;
    Object? deferredError;
    StackTrace? deferredStack;

    try {
      journalDirty =
          await _flushCommittedInteractionCleanups(deferJournalPersist: true) ||
          journalDirty;
    } catch (error, stack) {
      deferredError = error;
      deferredStack = stack;
    }

    if (deferredError == null &&
        reloadEpoch == _reloadEpoch &&
        freezeEpoch == _freezeEpoch &&
        !_storageFrozen) {
      try {
        journalDirty =
            await _cleanupFiles(deferJournalPersist: true) || journalDirty;
      } catch (error, stack) {
        deferredError = error;
        deferredStack = stack;
      }
    }

    if (reloadEpoch == _reloadEpoch &&
        freezeEpoch == _freezeEpoch &&
        !_storageFrozen &&
        (journalDirty || _persistedVersion < _version)) {
      try {
        if (_persistedVersion >= _version) {
          _scheduleWrite();
        }
        await flushChanges();
      } catch (error, stack) {
        deferredError ??= error;
        deferredStack ??= stack;
      }
    }

    if (deferredError != null) {
      Error.throwWithStackTrace(deferredError, deferredStack!);
    }
  }

  Future<bool> _flushCommittedInteractionCleanups({
    bool deferJournalPersist = false,
  }) async {
    if (_storageFrozen) return false;
    final reloadEpoch = _reloadEpoch;
    final freezeEpoch = _freezeEpoch;
    final existing = _interactionCleanupFuture;
    if (existing != null) {
      await existing;
      if (reloadEpoch != _reloadEpoch ||
          freezeEpoch != _freezeEpoch ||
          _storageFrozen) {
        return false;
      }
      return _flushCommittedInteractionCleanups(
        deferJournalPersist: deferJournalPersist,
      );
    }
    final future = _runInteractionCleanup(
      deferJournalPersist: deferJournalPersist,
    );
    _interactionCleanupFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_interactionCleanupFuture, future)) {
        _interactionCleanupFuture = null;
      }
    }
  }

  Future<bool> _runInteractionCleanup({
    bool deferJournalPersist = false,
  }) async {
    if (_storageFrozen) return false;
    final reloadEpoch = _reloadEpoch;
    final freezeEpoch = _freezeEpoch;
    final durable = _durableInteractionCleanup;
    final legacy = onPhotosDeletedCommitted;
    if (durable == null && legacy == null) return false;
    if (_persistedVersion < _version) {
      await flushChanges();
      if (reloadEpoch != _reloadEpoch ||
          freezeEpoch != _freezeEpoch ||
          _storageFrozen) {
        return false;
      }
    }
    if (_pendingInteractionCleanups.isEmpty) return false;
    final committedIds = <String>[];
    for (final entry in _pendingInteractionCleanups.entries) {
      if (entry.value.version <= _persistedVersion) {
        committedIds.add(entry.key);
      }
    }
    if (committedIds.isEmpty) return false;

    final activePhotoIds = <String>{};
    final activeLocalPaths = <String>{};
    for (final album in _albums) {
      for (final photo in album.photos) {
        activePhotoIds.add(photo.id);
        if (photo.isLocalFile) {
          activeLocalPaths.add(photo.assetPath);
        }
      }
    }
    for (final item in _trashItems) {
      for (final photo in item.allPhotos) {
        activePhotoIds.add(photo.id);
        if (photo.isLocalFile) {
          activeLocalPaths.add(photo.assetPath);
        }
      }
    }

    final orphanIds = <String>{};
    for (final id in committedIds) {
      final meta = _pendingInteractionCleanups[id];
      if (meta == null) continue;
      if (activePhotoIds.contains(id)) continue;
      if (meta.isLocal && activeLocalPaths.contains(meta.path)) continue;
      orphanIds.add(id);
    }
    var journalChanged = false;
    if (orphanIds.isNotEmpty) {
      final entries = {
        for (final id in orphanIds) id: _pendingInteractionCleanups[id]!,
      };
      _interactionCleanupIds.addAll(orphanIds);
      _interactionCleanupPaths.addAll(
        entries.values
            .where((entry) => entry.isLocal)
            .map((entry) => entry.path),
      );
      try {
        if (durable != null) {
          await durable(orphanIds);
          if (reloadEpoch != _reloadEpoch ||
              freezeEpoch != _freezeEpoch ||
              _storageFrozen) {
            return false;
          }
        } else {
          legacy!(orphanIds);
          if (reloadEpoch != _reloadEpoch ||
              freezeEpoch != _freezeEpoch ||
              _storageFrozen) {
            return false;
          }
        }
        for (final entry in entries.entries) {
          if (_pendingInteractionCleanups[entry.key] == entry.value) {
            _pendingInteractionCleanups.remove(entry.key);
            journalChanged = true;
          }
        }
      } finally {
        if (reloadEpoch == _reloadEpoch) {
          _interactionCleanupIds.removeAll(orphanIds);
          _interactionCleanupPaths.removeAll(
            entries.values.map((entry) => entry.path),
          );
        }
      }
    }
    if (journalChanged) {
      _scheduleWrite();
      if (!deferJournalPersist) {
        await flushChanges();
        if (reloadEpoch != _reloadEpoch ||
            freezeEpoch != _freezeEpoch ||
            _storageFrozen) {
          return false;
        }
      }
    }
    return journalChanged;
  }

  Future<bool> _cleanupFiles({
    bool deferJournalPersist = false,
    bool throwOnFailure = true,
  }) async {
    if (_storageFrozen) return false;
    final reloadEpoch = _reloadEpoch;
    final freezeEpoch = _freezeEpoch;
    final existing = _cleanupFuture;
    if (existing != null) {
      try {
        await existing;
      } catch (_) {
        if (throwOnFailure) rethrow;
      }
      if (reloadEpoch != _reloadEpoch ||
          freezeEpoch != _freezeEpoch ||
          _storageFrozen) {
        return false;
      }
      return _cleanupFiles(
        deferJournalPersist: deferJournalPersist,
        throwOnFailure: throwOnFailure,
      );
    }
    final future = _runCleanup(
      deferJournalPersist: deferJournalPersist,
      throwOnFailure: throwOnFailure,
    );
    _cleanupFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_cleanupFuture, future)) _cleanupFuture = null;
    }
  }

  Future<bool> _runCleanup({
    bool deferJournalPersist = false,
    bool throwOnFailure = true,
  }) async {
    if (_storageFrozen) return false;
    final reloadEpoch = _reloadEpoch;
    final freezeEpoch = _freezeEpoch;
    var changed = false;
    var hasFailures = false;
    final heldPaths = _collectHeldVaultDeletionPaths();
    for (final entry in Map<String, int>.from(_pendingFileDeletions).entries) {
      if (reloadEpoch != _reloadEpoch ||
          freezeEpoch != _freezeEpoch ||
          _storageFrozen) {
        return false;
      }
      if (entry.value > _persistedVersion) continue;
      if (heldPaths.contains(entry.key)) continue;
      // 历史残留的 sync:// 虚拟路径绝不调用原生 deleteLocalFile，直接从队列自愈移除。
      if (entry.key.startsWith(PhotoImageProviders.syncBlobScheme) ||
          entry.key.startsWith('sync://')) {
        if (_pendingFileDeletions[entry.key] == entry.value) {
          _pendingFileDeletions.remove(entry.key);
          changed = true;
        }
        continue;
      }
      if (!containsMediaPath(entry.key)) {
        var deleted = false;
        try {
          deleted = await MediaImportService.instance.deleteLocalFile(
            entry.key,
          );
        } catch (_) {
          deleted = false;
        }
        if (reloadEpoch != _reloadEpoch ||
            freezeEpoch != _freezeEpoch ||
            _storageFrozen) {
          return false;
        }
        if (!deleted) {
          hasFailures = true;
          continue;
        }
        _deletedLocalPhotoPaths.add(entry.key);
      }
      if (_pendingFileDeletions[entry.key] == entry.value) {
        _pendingFileDeletions.remove(entry.key);
        changed = true;
      }
    }
    if (reloadEpoch != _reloadEpoch ||
        freezeEpoch != _freezeEpoch ||
        _storageFrozen) {
      return false;
    }
    if (changed) {
      _scheduleWrite();
      if (!deferJournalPersist) {
        await flushChanges();
        if (reloadEpoch != _reloadEpoch ||
            freezeEpoch != _freezeEpoch ||
            _storageFrozen) {
          return false;
        }
      }
    }
    if (hasFailures && throwOnFailure) {
      throw StateError('Unable to delete some local photos');
    }
    return changed;
  }

  String _formatDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }

  /// 生成 `< 20KB` 首屏极速启动摘要（V12.0 M2 `P-05`），严格排除任何暗室与不可公开路径。
  StartupHomeDigest buildStartupDigest() {
    final activePack = activeThemePack;
    final totalPhotoCount = _albums.fold<int>(0, (n, a) => n + a.photos.length);
    final cards = StartupDigestService.buildOrderedCards(_albums,
      sortMode: _sortMode, customOrderIds: _orderIds,
      diskThumbPathResolver: PhotoImageProviders.cachedDiskThumbnailPath,
    );
    return StartupHomeDigest(
      albumSortMode: _sortMode.wireName,
      themePackId: activePack.id.name,
      isDark: activePack.isDark,
      coupleLabel: _coupleLabel,
      anniversaryDate: _anniversaryDate,
      albumCount: _albums.length,
      photoCount: totalPhotoCount,
      cards: List<StartupDigestAlbumCard>.unmodifiable(cards),
    );
  }

  void _scheduleWrite({
    bool bumpVersion = true,
    Duration delay = const Duration(milliseconds: 350),
  }) {
    if (bumpVersion) {
      _version++;
    }
    _debounce?.cancel();
    _debounce = null;
    if (_storageFrozen) {
      _pendingWriteWhileFrozen = true;
      return;
    }
    _debounce = Timer(delay, () {
      _debounce = null;
      if (_disposed || _storageFrozen) return;
      if (ScrollAwareIoScheduler.instance.isBusy) {
        ScrollAwareIoScheduler.instance.scheduleDeferred(
          'library_store_write',
          () => _persist().catchError((Object _) {}),
        );
        return;
      }
      unawaited(_persist().catchError((Object _) {}));
    });
  }

  /// Waits for the state snapshot without waiting for unrelated file cleanup.
  Future<void> flushChanges() async {
    _debounce?.cancel();
    _debounce = null;
    ScrollAwareIoScheduler.instance.cancel('library_store_write');
    if (_storageFrozen) {
      if (_persistedVersion < _version) {
        _pendingWriteWhileFrozen = true;
      }
      return;
    }
    await _persist(flushVersion: _version);
  }

  Future<void> flush() async {
    if (_storageFrozen) {
      if (_persistedVersion < _version) {
        _pendingWriteWhileFrozen = true;
      }
      return;
    }
    await flushChanges();
    await _runPostCommitCleanupsMerged();
  }

  Future<void> _persist({int? flushVersion}) async {
    final reloadEpoch = _reloadEpoch;
    if (_storageFrozen) return;
    if (_version == _persistedVersion) return;
    if (_loadFailed) throw StateError('Library must be loaded before saving');
    await load();
    while (_persistedVersion < _version) {
      if (reloadEpoch != _reloadEpoch || _storageFrozen) return;
      if (_debounce != null &&
          (flushVersion == null || _persistedVersion >= flushVersion)) {
        return;
      }
      final current = _writeFuture ??= _writeSnapshot();
      final succeeded = await current;
      if (identical(_writeFuture, current)) _writeFuture = null;
      if (reloadEpoch != _reloadEpoch || _storageFrozen) return;
      if (!succeeded) throw StateError('Unable to persist library');
    }
  }

  static Future<String> _encodePayloadInIsolate(
    Map<String, dynamic> payload,
  ) => Isolate.run(() => jsonEncode(payload));

  Future<bool> _writeSnapshot() async {
    final version = _version;
    final reloadEpoch = _reloadEpoch;
    if (_storageFrozen) return false;
    var photoCount = 0;
    for (final album in _albums) {
      photoCount += album.photos.length;
    }
    for (final item in _trashItems) {
      photoCount += item.totalPhotoCount;
    }
    final payload = <String, dynamic>{
      'schemaVersion': currentSchemaVersion,
      'categories': List<String>.of(_categories),
      'coupleLabel': _coupleLabel,
      'anniversaryDate': _anniversaryDate,
      'anniversaries': _anniversaries.map((e) => e.toJson()).toList(),
      'coupleSignature': _coupleSignature,
      ..._prefs.toJsonFields(),
      'pendingFileDeletions': _pendingFileDeletions.keys.toList(),
      'pendingInteractionCleanups': _pendingInteractionCleanups.entries
          .map(
            (entry) => <String, dynamic>{
              'id': entry.key,
              'path': entry.value.path,
              'isLocal': entry.value.isLocal,
            },
          )
          .toList(),
      'albumSortMode': _sortMode.wireName,
      'customAlbumOrderIds': _orderIds,
      'albums': _albums.map((a) => a.toJson()).toList(),
      if (_trashItems.isNotEmpty)
        'trashItems': _trashItems.map((item) => item.toJson()).toList(),
      if (_committedVaultTransferOpIds.isNotEmpty)
        'committedVaultTransferOpIds': List<String>.of(
          _committedVaultTransferOpIds,
        ),
      if (_dismissedSmartClusterIds.isNotEmpty)
        'dismissedSmartClusterIds': List<String>.of(
          _dismissedSmartClusterIds,
        ),
      if (_heldVaultDeletions.isNotEmpty)
        'heldVaultDeletions': _heldVaultDeletions.map(
          (key, value) => MapEntry(key, List<String>.of(value)),
        ),
      if (_pendingDuplicateMergeLeases.isNotEmpty)
        'pendingDuplicateMergeLeases': _pendingDuplicateMergeLeases.values
            .map((lease) => lease.toJson())
            .toList(growable: false),
    };
    final String encoded;
    if (_canUseBackgroundIsolate() &&
        photoCount >= isolateEncodePhotoThreshold) {
      String? isolateResult;
      try {
        isolateResult = await _encodePayloadInIsolate(payload);
      } catch (_) {
        isolateResult = null;
      }
      if (reloadEpoch != _reloadEpoch || _storageFrozen) return false;
      if (_version != version) return true;
      encoded = isolateResult ?? jsonEncode(payload);
    } else {
      encoded = jsonEncode(payload);
    }
    final args = <String, dynamic>{
      'fileName': _storageFileName,
      'content': encoded,
    };
    try {
      Object? result;
      if (_useDetailedStorage) {
        try {
          result = await _channel.invokeMethod<Object?>('writeDetailed', args);
        } on MissingPluginException {
          result = await _channel.invokeMethod<Object?>('write', args);
        }
      } else {
        result = await _channel.invokeMethod<Object?>('write', args);
      }
      if (reloadEpoch != _reloadEpoch) return false;
      if (result is Map) {
        final ok = result['ok'] == true;
        if (!ok) {
          final rawErrorCode = result['errorCode'];
          final normalizedCode = rawErrorCode?.toString().trim();
          final errorCode =
              (normalizedCode != null && normalizedCode.isNotEmpty)
              ? normalizedCode
              : 'io_error';
          _recordPersistenceError(action: 'write', code: errorCode);
          return false;
        }
        _persistedVersion = version;
        if (!_disposed) {
          lastPersistenceErrorNotifier.value = null;
        }
        return true;
      }
      if (result != true) {
        _recordPersistenceError(action: 'write', code: 'io_error');
        return false;
      }
      _persistedVersion = version;
      if (!_disposed) {
        lastPersistenceErrorNotifier.value = null;
      }
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      _recordPersistenceError(
        action: 'write',
        code: error.code.isNotEmpty ? error.code : 'io_error',
      );
      return false;
    }
  }

  /// 将一批远端同步回放合并为单次 [notifyListeners] / `_scheduleWrite` / `_hydratePalettes`，
  /// 支持嵌套批处理并在异常退出时安全恢复状态。
  T runBatchSyncedMutations<T>(T Function() action) {
    _syncedBatchDepth += 1;
    try {
      return action();
    } finally {
      _syncedBatchDepth -= 1;
      if (_syncedBatchDepth == 0) {
        final didMutate = _syncedBatchMutated;
        final needsPalette = _syncedBatchNeedsPaletteHydration;
        _syncedBatchMutated = false;
        _syncedBatchNeedsPaletteHydration = false;
        if (didMutate && !_disposed && !_storageFrozen) {
          notifyListeners();
          _scheduleWrite();
          if (needsPalette) {
            unawaited(_hydratePalettes());
          }
        }
      }
    }
  }

  /// 远端双人同步确定性回放入口（供 `CoupleLibraryBridge` 调用）。
  ///
  /// 执行期间强制抑制本地 [onLocalLibraryMutation] 派发，彻底杜绝远端回放再次触发外发死循环；
  /// 照片合入自动基于 [AlbumCrudHelper.deduplicatePhotosBySha256AndId] 按 `sha256` 编年去重。
  bool applySyncedAlbumMutation(SyncedAlbumMutation mutation) {
    if (_disposed || _storageFrozen) return false;
    final previousSuppressed = _suppressLocalMutationNotifications;
    _suppressLocalMutationNotifications = true;
    var mutated = false;
    try {
      switch (mutation.kind) {
        case SyncedAlbumMutationKind.upsertAlbum:
          mutated = _applySyncedUpsertAlbum(mutation);
        case SyncedAlbumMutationKind.upsertPhoto:
          mutated = _applySyncedUpsertPhoto(mutation);
        case SyncedAlbumMutationKind.updatePhotoFields:
          mutated = _applySyncedPhotoFields(mutation);
        case SyncedAlbumMutationKind.reorderAlbumByPhotoIds:
          mutated = _applySyncedReorderAlbum(mutation);
        case SyncedAlbumMutationKind.softTrashPhoto:
          mutated = _applySyncedSoftTrashPhoto(mutation);
        case SyncedAlbumMutationKind.restoreTrashedPhoto:
          mutated = _applySyncedRestoreTrashedPhoto(mutation);
        case SyncedAlbumMutationKind.syncAnniversaries:
          mutated = _applySyncedAnniversaries(mutation);
      }
      if (mutated) {
        final needsPalette =
            mutation.kind == SyncedAlbumMutationKind.upsertPhoto ||
            mutation.kind == SyncedAlbumMutationKind.restoreTrashedPhoto;
        if (_syncedBatchDepth > 0) {
          _syncedBatchMutated = true;
          if (needsPalette) {
            _syncedBatchNeedsPaletteHydration = true;
          }
        } else {
          notifyListeners();
          _scheduleWrite();
          if (needsPalette) {
            unawaited(_hydratePalettes());
          }
        }
      }
    } finally {
      _suppressLocalMutationNotifications = previousSuppressed;
    }
    return mutated;
  }

  bool _applySyncedUpsertAlbum(SyncedAlbumMutation m) {
    final albumId = m.albumId.trim();
    if (albumId.isEmpty) return false;
    final cleanCat = m.albumCategory == null
        ? null
        : AlbumCrudHelper.sanitizeCategory(m.albumCategory!);
    if (cleanCat != null &&
        cleanCat.isNotEmpty &&
        !_categories.contains(cleanCat)) {
      _categories.add(cleanCat);
    }
    final idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx >= 0) {
      final cur = _albums[idx];
      final nextTitle =
          (m.albumTitle != null && m.albumTitle!.trim().isNotEmpty)
          ? m.albumTitle!.trim()
          : cur.title;
      final nextSubtitle =
          (m.albumSubtitle != null && m.albumSubtitle!.trim().isNotEmpty)
          ? m.albumSubtitle!.trim()
          : cur.subtitle;
      final nextCat = cleanCat ?? cur.category;
      final candidateCover = m.albumCoverPhotoId?.trim();
      final String nextCover;
      if (candidateCover != null &&
          candidateCover.isNotEmpty &&
          cur.photos.any((p) => p.id == candidateCover)) {
        nextCover = candidateCover;
      } else if (cur.coverPhotoId.isNotEmpty &&
          cur.photos.any((p) => p.id == cur.coverPhotoId)) {
        nextCover = cur.coverPhotoId;
      } else {
        nextCover = cur.photos.isNotEmpty ? cur.photos.first.id : '';
      }
      final coverChanged = nextCover != cur.coverPhotoId;
      if (nextTitle == cur.title &&
          nextSubtitle == cur.subtitle &&
          nextCat == cur.category &&
          !coverChanged) {
        return false;
      }
      _albums[idx] = cur.copyWith(
        title: nextTitle,
        subtitle: nextSubtitle,
        category: nextCat,
        coverPhotoId: nextCover,
        coverAlignmentX: coverChanged ? 0.0 : null,
        coverAlignmentY: coverChanged ? 0.0 : null,
        coverScale: coverChanged ? 1.0 : null,
      );
      return true;
    }

    final now = DateTime.now();
    _albums.add(
      AlbumModel(
        albumId: albumId,
        title: AlbumCrudHelper.sanitizeAlbumTitle(m.albumTitle ?? ''),
        date: _formatDate(now),
        subtitle: (m.albumSubtitle != null && m.albumSubtitle!.trim().isNotEmpty)
            ? m.albumSubtitle!.trim()
            : '双人共管回忆相册',
        coupleLabel: _coupleLabel,
        // 新建空册不写入悬空 coverPhotoId，待首张同步照入册后自动补位。
        coverPhotoId: '',
        closingLine: '这一次拍了 0 张，下一次去哪呢',
        photos: const <PhotoItem>[],
        category: cleanCat ?? '',
        createdAtMs: now.millisecondsSinceEpoch,
      ),
    );
    return true;
  }

  bool _applySyncedUpsertPhoto(SyncedAlbumMutation m) {
    final photo = m.photo;
    final albumId = m.albumId.trim();
    if (photo == null || albumId.isEmpty) return false;
    if (!_canAttachPhoto(photo)) return false;
    var idx = _albums.indexWhere((a) => a.albumId == albumId);
    if (idx < 0) {
      _applySyncedUpsertAlbum(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.upsertAlbum,
          albumId: albumId,
          albumTitle: m.albumTitle,
        ),
      );
      idx = _albums.indexWhere((a) => a.albumId == albumId);
      if (idx < 0) return false;
    }
    final album = _albums[idx];
    final origShaById = <String, String?>{
      for (final p in album.photos) p.id: p.sha256,
    };
    final dedupe = AlbumCrudHelper.deduplicatePhotosBySha256AndId(
      existing: album.photos,
      incoming: <PhotoItem>[photo],
    );
    if (dedupe.addedPhotos.isEmpty) {
      // 同 ID 或同 sha256 已存在时，若对端补全了 sha256 或带来了非空配文/地点则融合更新。
      final canonicalId =
          dedupe.canonicalIdByIncomingId[photo.id] ?? photo.id;
      final photos = List<PhotoItem>.of(dedupe.mergedPhotos);
      final pi = photos.indexWhere((p) => p.id == canonicalId);
      if (pi >= 0) {
        final cur = photos[pi];
        final origSha = origShaById[canonicalId];
        final updated = cur.copyWith(
          caption: photo.caption.isNotEmpty ? photo.caption : null,
          location: photo.location.isNotEmpty ? photo.location : null,
          dateLabel: photo.dateLabel.isNotEmpty ? photo.dateLabel : null,
          weatherTag: photo.weatherTag.isNotEmpty ? photo.weatherTag : null,
        );
        if (updated.caption != cur.caption ||
            updated.location != cur.location ||
            updated.dateLabel != cur.dateLabel ||
            updated.weatherTag != cur.weatherTag ||
            dedupe.sha256Backfilled ||
            origSha != cur.sha256) {
          photos[pi] = updated;
          _albums[idx] = album.copyWith(
            photos: List<PhotoItem>.unmodifiable(photos),
          );
          return true;
        }
      }
      return false;
    }

    final hasValidCover =
        album.coverPhotoId.isNotEmpty &&
        dedupe.mergedPhotos.any((p) => p.id == album.coverPhotoId);
    final coverId = hasValidCover
        ? album.coverPhotoId
        : dedupe.mergedPhotos.first.id;
    final coverChanged = coverId != album.coverPhotoId;
    _albums[idx] = album.copyWith(
      photos: dedupe.mergedPhotos,
      coverPhotoId: coverId,
      coverAlignmentX: coverChanged ? 0.0 : null,
      coverAlignmentY: coverChanged ? 0.0 : null,
      coverScale: coverChanged ? 1.0 : null,
      closingLine: '那天一共 ${dedupe.mergedPhotos.length} 张，下一次去哪呢',
    );
    return true;
  }

  Set<String> _collectSyncedTargetPhotoIds(SyncedAlbumMutation m) {
    final ids = <String>{};
    final primary = m.photoId.trim();
    if (primary.isNotEmpty) ids.add(primary);
    final incomingPhotoId = m.photo?.id.trim() ?? '';
    if (incomingPhotoId.isNotEmpty) ids.add(incomingPhotoId);
    for (final alias in m.aliasPhotoIds) {
      final trimmed = alias.trim();
      if (trimmed.isNotEmpty) ids.add(trimmed);
    }
    return ids;
  }

  String _normalizePhotoSha256(String? raw) =>
      raw?.trim().toLowerCase() ?? '';

  bool _matchesSyncedPhoto(
    PhotoItem photo, {
    required Set<String> targetIds,
    String normalizedSha256 = '',
    String scopeAlbumId = '',
    String photoAlbumId = '',
  }) {
    if (targetIds.contains(photo.id)) return true;
    if (normalizedSha256.isEmpty) return false;
    final sameAlbum =
        scopeAlbumId.isNotEmpty &&
        photoAlbumId.isNotEmpty &&
        scopeAlbumId == photoAlbumId;
    if (!sameAlbum) return false;
    return _normalizePhotoSha256(photo.sha256) == normalizedSha256;
  }

  bool _matchesSyncedTrashItem(
    TrashItemModel item, {
    required Set<String> targetIds,
    String normalizedSha256 = '',
    String scopeAlbumId = '',
  }) {
    if (item.kind != TrashItemKind.photo) return false;
    final photo = item.photo;
    if (photo == null) return false;
    return _matchesSyncedPhoto(
      photo,
      targetIds: targetIds,
      normalizedSha256: normalizedSha256,
      scopeAlbumId: scopeAlbumId,
      photoAlbumId: item.originalAlbumId.trim(),
    );
  }

  PhotoItem _mergeSyncedPhotoMetadata(PhotoItem base, PhotoItem? incoming) {
    if (incoming == null) return base;
    final baseSha = _normalizePhotoSha256(base.sha256);
    final incomingSha = _normalizePhotoSha256(incoming.sha256);
    final shouldUpgradePath =
        base.isSyncedRemoteBlob &&
        incoming.isLocalFile &&
        incoming.assetPath.trim().isNotEmpty &&
        _canAttachPhoto(incoming);
    return base.copyWith(
      assetPath: shouldUpgradePath ? incoming.assetPath : null,
      caption: incoming.caption.isNotEmpty ? incoming.caption : null,
      location: incoming.location.isNotEmpty ? incoming.location : null,
      dateLabel: incoming.dateLabel.isNotEmpty ? incoming.dateLabel : null,
      weatherTag: incoming.weatherTag.isNotEmpty ? incoming.weatherTag : null,
      chapterNote: incoming.chapterNote.isNotEmpty
          ? incoming.chapterNote
          : null,
      chapterTag: incoming.chapterTag.isNotEmpty ? incoming.chapterTag : null,
      sha256: (baseSha.isEmpty && incomingSha.isNotEmpty) ? incomingSha : null,
      takenAtMs:
          ((base.takenAtMs == null || base.takenAtMs! <= 0) &&
              incoming.takenAtMs != null &&
              incoming.takenAtMs! > 0)
          ? incoming.takenAtMs
          : null,
      createdAtMs: (base.createdAtMs <= 0 && incoming.createdAtMs > 0)
          ? incoming.createdAtMs
          : null,
      fileSizeBytes:
          ((base.fileSizeBytes == null || base.fileSizeBytes! <= 0) &&
              incoming.fileSizeBytes != null &&
              incoming.fileSizeBytes! > 0)
          ? incoming.fileSizeBytes
          : null,
      autoTags: (base.autoTags.isEmpty && incoming.autoTags.isNotEmpty)
          ? incoming.autoTags
          : null,
    );
  }

  List<String>? _parseSyncedTagsField(Map<String, String> fields) {
    final raw = fields.containsKey('autoTags')
        ? fields['autoTags']
        : (fields.containsKey('tags') ? fields['tags'] : null);
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const <String>[];
    if (trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) {
          return decoded
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false);
        }
      } catch (_) {}
    }
    return trimmed
        .split(RegExp(r'[,，]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
  }

  PhotoItem _applyPhotoFieldsMap(PhotoItem cur, Map<String, String> fields) {
    final nextCaption = fields['caption'];
    final nextLocation = fields['location'];
    final nextDate = fields['dateLabel'];
    final nextWeather = fields['weatherTag'];
    final nextNote = fields['chapterNote'] ?? fields['note'];
    final nextChapterTag = fields['chapterTag'];
    final nextTime = fields['timeLabel'];
    final nextAutoTags = _parseSyncedTagsField(fields);
    return applyEditFields(cur.copyWith(
      caption: nextCaption,
      location: nextLocation,
      dateLabel: nextDate,
      weatherTag: nextWeather,
      chapterNote: nextNote,
      chapterTag: nextChapterTag,
      timeLabel: nextTime,
      takenTimeSource: fields['takenTimeSource'],
      autoTags: nextAutoTags,
    ), fields);
  }

  bool _syncedPhotoContentEquals(PhotoItem a, PhotoItem b) =>
      a.id == b.id &&
      a.assetPath == b.assetPath &&
      a.caption == b.caption &&
      a.location == b.location &&
      a.dateLabel == b.dateLabel &&
      a.weatherTag == b.weatherTag &&
      a.timeLabel == b.timeLabel &&
      a.takenTimeSource == b.takenTimeSource &&
      a.chapterNote == b.chapterNote &&
      a.chapterTag == b.chapterTag &&
      _normalizePhotoSha256(a.sha256) == _normalizePhotoSha256(b.sha256) &&
      a.takenAtMs == b.takenAtMs &&
      a.createdAtMs == b.createdAtMs &&
      a.fileSizeBytes == b.fileSizeBytes &&
      a.originalDate == b.originalDate && a.originalCity == b.originalCity &&
      a.capturedUtcOffsetMinutes == b.capturedUtcOffsetMinutes &&
      a.resolvedCity == b.resolvedCity && a.resolvedProvince == b.resolvedProvince &&
      listEquals(a.customTags, b.customTags) && listEquals(a.autoTags, b.autoTags);

  bool _applySyncedPhotoFields(SyncedAlbumMutation m) {
    final targetIds = _collectSyncedTargetPhotoIds(m);
    if (targetIds.isEmpty || m.photoFields.isEmpty) return false;
    final scopeAlbumId = m.albumId.trim();
    final incomingSha = _normalizePhotoSha256(m.photo?.sha256);

    var albumIdx = scopeAlbumId.isNotEmpty
        ? _albums.indexWhere((a) => a.albumId == scopeAlbumId)
        : -1;
    var photoIdx = -1;
    if (albumIdx >= 0) {
      final album = _albums[albumIdx];
      photoIdx = album.photos.indexWhere(
        (p) => _matchesSyncedPhoto(
          p,
          targetIds: targetIds,
          normalizedSha256: incomingSha,
          scopeAlbumId: scopeAlbumId,
          photoAlbumId: album.albumId,
        ),
      );
    }
    if (photoIdx < 0) {
      for (var ai = 0; ai < _albums.length; ai++) {
        final album = _albums[ai];
        final pi = album.photos.indexWhere(
          (p) => _matchesSyncedPhoto(
            p,
            targetIds: targetIds,
            normalizedSha256: incomingSha,
            scopeAlbumId: scopeAlbumId,
            photoAlbumId: album.albumId,
          ),
        );
        if (pi >= 0) {
          albumIdx = ai;
          photoIdx = pi;
          break;
        }
      }
    }

    if (albumIdx >= 0 && photoIdx >= 0) {
      final album = _albums[albumIdx];
      final photos = List<PhotoItem>.of(album.photos);
      final cur = photos[photoIdx];
      final next = _applyPhotoFieldsMap(cur, m.photoFields);
      if (_syncedPhotoContentEquals(cur, next)) {
        return false;
      }
      photos[photoIdx] = next;
      _albums[albumIdx] = album.copyWith(
        photos: List<PhotoItem>.unmodifiable(photos),
      );
      return true;
    }

    // 若活跃相册未命中，则检查回收站中匹配项并同步更新其照片元数据，防止恢复后丢失。
    var trashMutated = false;
    for (var ti = 0; ti < _trashItems.length; ti++) {
      final item = _trashItems[ti];
      if (!_matchesSyncedTrashItem(
        item,
        targetIds: targetIds,
        normalizedSha256: incomingSha,
        scopeAlbumId: scopeAlbumId,
      )) {
        continue;
      }
      final cur = item.photo!;
      final next = _applyPhotoFieldsMap(cur, m.photoFields);
      if (_syncedPhotoContentEquals(cur, next)) continue;
      _trashItems[ti] = item.copyWith(photo: next);
      trashMutated = true;
    }
    return trashMutated;
  }

  bool _applySyncedReorderAlbum(SyncedAlbumMutation m) {
    final albumId = m.albumId.trim();
    if (albumId.isEmpty || m.orderedPhotoIds.isEmpty) return false;
    final ai = _albums.indexWhere((a) => a.albumId == albumId);
    if (ai < 0) return false;
    final album = _albums[ai];
    if (album.photos.length < 2) return false;

    final rank = <String, int>{};
    for (var i = 0; i < m.orderedPhotoIds.length; i++) {
      rank[m.orderedPhotoIds[i]] = i;
    }
    final nextPhotos = List<PhotoItem>.of(album.photos)
      ..sort((a, b) {
        final ra = rank[a.id] ?? 1 << 20;
        final rb = rank[b.id] ?? 1 << 20;
        if (ra != rb) return ra.compareTo(rb);
        return a.id.compareTo(b.id);
      });

    var changed = !album.customOrderEnabled;
    if (!changed) {
      for (var i = 0; i < nextPhotos.length; i++) {
        if (nextPhotos[i].id != album.photos[i].id) {
          changed = true;
          break;
        }
      }
    }
    if (!changed) return false;
    _albums[ai] = album.copyWith(
      photos: List<PhotoItem>.unmodifiable(nextPhotos),
      customOrderEnabled: true,
    );
    return true;
  }

  bool _applySyncedSoftTrashPhoto(SyncedAlbumMutation m) {
    final targetIds = _collectSyncedTargetPhotoIds(m);
    if (targetIds.isEmpty) return false;
    final targetAlbumId = m.albumId.trim();
    final incomingSha = _normalizePhotoSha256(m.photo?.sha256);

    // 先扫描全部相册（优先 m.albumId，也全扫防搬迁残留），移除所有匹配副本。
    final scanOrder = <int>[];
    if (targetAlbumId.isNotEmpty) {
      final preferredIdx = _albums.indexWhere(
        (a) => a.albumId == targetAlbumId,
      );
      if (preferredIdx >= 0) {
        scanOrder.add(preferredIdx);
      }
    }
    for (var i = 0; i < _albums.length; i++) {
      if (!scanOrder.contains(i)) {
        scanOrder.add(i);
      }
    }

    var mutated = false;
    PhotoItem? primaryRemoved;
    AlbumModel? removedFromAlbum;
    final effectiveTargetIds = <String>{...targetIds};
    var effectiveSha = incomingSha;

    for (final ai in scanOrder) {
      final album = _albums[ai];
      final remaining = <PhotoItem>[];
      final removedHere = <PhotoItem>[];
      for (final photo in album.photos) {
        if (_matchesSyncedPhoto(
          photo,
          targetIds: effectiveTargetIds,
          normalizedSha256: effectiveSha,
          scopeAlbumId: targetAlbumId,
          photoAlbumId: album.albumId,
        )) {
          removedHere.add(photo);
          effectiveTargetIds.add(photo.id);
          final pSha = _normalizePhotoSha256(photo.sha256);
          if (effectiveSha.isEmpty && pSha.isNotEmpty) {
            effectiveSha = pSha;
          }
        } else {
          remaining.add(photo);
        }
      }
      if (removedHere.isEmpty) continue;
      _revokeSearch(removedHere.map((p) => p.id));

      if (primaryRemoved == null) {
        primaryRemoved = removedHere.firstWhere(
          (p) => p.isLocalFile,
          orElse: () => removedHere.first,
        );
        removedFromAlbum = album;
      } else if (!primaryRemoved.isLocalFile) {
        final localHit = removedHere.where((p) => p.isLocalFile);
        if (localHit.isNotEmpty) {
          primaryRemoved = localHit.first;
          removedFromAlbum = album;
        }
      }

      final nextCover = remaining.any((p) => p.id == album.coverPhotoId)
          ? album.coverPhotoId
          : (remaining.isEmpty ? '' : remaining.first.id);
      final resetCrop = remaining.isEmpty || nextCover != album.coverPhotoId;
      _albums[ai] = album.copyWith(
        photos: List<PhotoItem>.unmodifiable(remaining),
        coverPhotoId: nextCover,
        coverAlignmentX: resetCrop ? 0.0 : null,
        coverAlignmentY: resetCrop ? 0.0 : null,
        coverScale: resetCrop ? 1.0 : null,
        closingLine: '那天一共 ${remaining.length} 张，下一次去哪呢',
      );
      mutated = true;
    }

    // 构造回收站承载照片：优先保留本地移出照片并用远端字段补齐；乱序场景直接物化 m.photo。
    PhotoItem? trashPhoto;
    if (primaryRemoved != null) {
      trashPhoto = _mergeSyncedPhotoMetadata(primaryRemoved, m.photo);
    } else if (m.photo != null && _canAttachPhoto(m.photo!)) {
      trashPhoto = m.photo!;
    }
    if (trashPhoto == null) return mutated;

    final resolvedAlbumId = targetAlbumId.isNotEmpty
        ? targetAlbumId
        : (removedFromAlbum?.albumId ?? '');
    AlbumModel? metaAlbum = removedFromAlbum;
    if (resolvedAlbumId.isNotEmpty &&
        (metaAlbum == null || metaAlbum.albumId != resolvedAlbumId)) {
      final foundIdx = _albums.indexWhere((a) => a.albumId == resolvedAlbumId);
      if (foundIdx >= 0) {
        metaAlbum = _albums[foundIdx];
      }
    }
    final resolvedAlbumTitle =
        (m.albumTitle != null && m.albumTitle!.trim().isNotEmpty)
        ? m.albumTitle!.trim()
        : (metaAlbum?.title ?? '');
    final resolvedAlbumCategory =
        (m.albumCategory != null && m.albumCategory!.trim().isNotEmpty)
        ? AlbumCrudHelper.sanitizeCategory(m.albumCategory!)
        : metaAlbum?.category;

    final trashSha = _normalizePhotoSha256(trashPhoto.sha256);
    if (effectiveSha.isEmpty && trashSha.isNotEmpty) {
      effectiveSha = trashSha;
    }

    final matchedTrashIndices = <int>[];
    for (var ti = 0; ti < _trashItems.length; ti++) {
      if (_matchesSyncedTrashItem(
        _trashItems[ti],
        targetIds: effectiveTargetIds,
        normalizedSha256: effectiveSha,
        scopeAlbumId: resolvedAlbumId,
      )) {
        matchedTrashIndices.add(ti);
      }
    }

    if (matchedTrashIndices.isNotEmpty) {
      final keepIdx = matchedTrashIndices.first;
      final existing = _trashItems[keepIdx];
      final existingPhoto = existing.photo;
      final mergedPhoto = primaryRemoved != null
          ? (existingPhoto != null &&
                    existingPhoto.isLocalFile &&
                    !trashPhoto.isLocalFile
                ? _mergeSyncedPhotoMetadata(existingPhoto, trashPhoto)
                : trashPhoto)
          : (existingPhoto != null
                ? _mergeSyncedPhotoMetadata(existingPhoto, trashPhoto)
                : trashPhoto);

      final nextDeletedAt =
          m.trashedAtMs ??
          (existing.deletedAtEpochMs > 0
              ? existing.deletedAtEpochMs
              : DateTime.now().millisecondsSinceEpoch);
      final nextExpiresAt = nextDeletedAt + TrashItemModel.defaultRetentionMs;
      final nextOrigAlbumId = resolvedAlbumId.isNotEmpty
          ? resolvedAlbumId
          : existing.originalAlbumId;
      final nextOrigAlbumTitle = resolvedAlbumTitle.isNotEmpty
          ? resolvedAlbumTitle
          : existing.originalAlbumTitle;
      final nextOrigAlbumCategory =
          (resolvedAlbumCategory != null && resolvedAlbumCategory.isNotEmpty)
          ? resolvedAlbumCategory
          : existing.originalAlbumCategory;

      final entryChanged =
          existing.deletedAtEpochMs != nextDeletedAt ||
          existing.expiresAtEpochMs != nextExpiresAt ||
          existing.originalAlbumId != nextOrigAlbumId ||
          existing.originalAlbumTitle != nextOrigAlbumTitle ||
          existing.originalAlbumCategory != nextOrigAlbumCategory ||
          existingPhoto == null ||
          !_syncedPhotoContentEquals(existingPhoto, mergedPhoto);
      if (entryChanged) {
        _trashItems[keepIdx] = existing.copyWith(
          deletedAtEpochMs: nextDeletedAt,
          expiresAtEpochMs: nextExpiresAt,
          originalAlbumId: nextOrigAlbumId,
          originalAlbumTitle: nextOrigAlbumTitle,
          originalAlbumCategory: nextOrigAlbumCategory,
          photo: mergedPhoto,
        );
        mutated = true;
      }

      if (matchedTrashIndices.length > 1) {
        for (var i = matchedTrashIndices.length - 1; i >= 1; i--) {
          _trashItems.removeAt(matchedTrashIndices[i]);
        }
        mutated = true;
      }
      return mutated;
    }

    final deletedAtMs = m.trashedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    _trashItems.add(
      TrashItemModel(
        id: 'tr_sync_${deletedAtMs}_${_idSeq++}',
        kind: TrashItemKind.photo,
        deletedAtEpochMs: deletedAtMs,
        expiresAtEpochMs: deletedAtMs + TrashItemModel.defaultRetentionMs,
        originalAlbumId: resolvedAlbumId,
        originalAlbumTitle: resolvedAlbumTitle,
        originalAlbumCategory: resolvedAlbumCategory,
        photo: trashPhoto,
      ),
    );
    return true;
  }

  bool _applySyncedRestoreTrashedPhoto(SyncedAlbumMutation m) {
    final targetIds = _collectSyncedTargetPhotoIds(m);
    if (targetIds.isEmpty) return false;
    final targetAlbumHint = m.albumId.trim();
    final incomingSha = _normalizePhotoSha256(m.photo?.sha256);

    final matchedIndices = <int>[];
    final effectiveTargetIds = <String>{...targetIds};
    var effectiveSha = incomingSha;

    for (var ti = 0; ti < _trashItems.length; ti++) {
      final item = _trashItems[ti];
      if (_matchesSyncedTrashItem(
        item,
        targetIds: effectiveTargetIds,
        normalizedSha256: effectiveSha,
        scopeAlbumId: targetAlbumHint,
      )) {
        matchedIndices.add(ti);
        final p = item.photo;
        if (p != null) {
          effectiveTargetIds.add(p.id);
          final pSha = _normalizePhotoSha256(p.sha256);
          if (effectiveSha.isEmpty && pSha.isNotEmpty) {
            effectiveSha = pSha;
          }
        }
      }
    }

    PhotoItem? pickedTrashPhoto;
    var fallbackAlbumId = '';
    var fallbackAlbumTitle = '';
    final matchedTrashRecordIds = <String>{};

    for (final ti in matchedIndices) {
      final entry = _trashItems[ti];
      matchedTrashRecordIds.add(entry.id);
      if (fallbackAlbumId.isEmpty && entry.originalAlbumId.trim().isNotEmpty) {
        fallbackAlbumId = entry.originalAlbumId.trim();
      }
      if (fallbackAlbumTitle.isEmpty &&
          entry.originalAlbumTitle.trim().isNotEmpty) {
        fallbackAlbumTitle = entry.originalAlbumTitle.trim();
      }
      final candidate = entry.photo;
      if (candidate == null) continue;
      if (pickedTrashPhoto == null ||
          (!pickedTrashPhoto.isLocalFile && candidate.isLocalFile)) {
        pickedTrashPhoto = candidate;
      }
    }

    final PhotoItem? primaryPhoto;
    if (pickedTrashPhoto != null) {
      primaryPhoto = _mergeSyncedPhotoMetadata(pickedTrashPhoto, m.photo);
    } else if (m.photo != null) {
      primaryPhoto = m.photo!;
    } else {
      // 仅命中损坏空条目时直接清理，保持持久化一致。
      if (matchedIndices.isNotEmpty) {
        for (var i = matchedIndices.length - 1; i >= 0; i--) {
          _trashItems.removeAt(matchedIndices[i]);
        }
        return true;
      }
      return false;
    }

    if (!_canAttachPhoto(primaryPhoto)) return false;

    final rawTargetAlbumId = targetAlbumHint.isNotEmpty
        ? targetAlbumHint
        : fallbackAlbumId;
    final targetAlbumId = rawTargetAlbumId.isNotEmpty
        ? rawTargetAlbumId
        : recoveredMemoriesAlbumId;
    final targetAlbumTitle = rawTargetAlbumId.isNotEmpty
        ? ((m.albumTitle != null && m.albumTitle!.trim().isNotEmpty)
              ? m.albumTitle!.trim()
              : fallbackAlbumTitle)
        : recoveredMemoriesAlbumTitle;

    // 若目标相册已存在按 aliasPhotoIds 匹配的活跃副本，复用其 ID 保证恢复后活跃副本严格唯一。
    var photoToUpsert = primaryPhoto;
    final targetAlbumIdx = _albums.indexWhere(
      (a) => a.albumId == targetAlbumId,
    );
    if (targetAlbumIdx >= 0) {
      final targetAlbum = _albums[targetAlbumIdx];
      final existingIdx = targetAlbum.photos.indexWhere(
        (p) => _matchesSyncedPhoto(
          p,
          targetIds: effectiveTargetIds,
          normalizedSha256: effectiveSha,
          scopeAlbumId: targetAlbumId,
          photoAlbumId: targetAlbum.albumId,
        ),
      );
      if (existingIdx >= 0) {
        final existingActive = targetAlbum.photos[existingIdx];
        if (existingActive.id != photoToUpsert.id) {
          photoToUpsert = existingActive.isLocalFile &&
                  !photoToUpsert.isLocalFile
              ? _mergeSyncedPhotoMetadata(existingActive, photoToUpsert)
              : photoToUpsert.copyWith(id: existingActive.id);
        }
      }
    }

    final upserted = _applySyncedUpsertPhoto(
      SyncedAlbumMutation(
        kind: SyncedAlbumMutationKind.upsertPhoto,
        albumId: targetAlbumId,
        albumTitle: targetAlbumTitle,
        photo: photoToUpsert,
      ),
    );

    final finalSha = _normalizePhotoSha256(photoToUpsert.sha256);
    if (effectiveSha.isEmpty && finalSha.isNotEmpty) {
      effectiveSha = finalSha;
    }
    effectiveTargetIds.add(photoToUpsert.id);

    final presentInTarget = _albums.any(
      (a) =>
          a.albumId == targetAlbumId &&
          a.photos.any(
            (p) => _matchesSyncedPhoto(
              p,
              targetIds: effectiveTargetIds,
              normalizedSha256: effectiveSha,
              scopeAlbumId: targetAlbumId,
              photoAlbumId: a.albumId,
            ),
          ),
    );
    if (!presentInTarget) return false;

    // 一次性移除回收站中全部匹配条目，杜绝残留旧 trash 或重复条目。
    var removedCount = 0;
    for (var i = _trashItems.length - 1; i >= 0; i--) {
      final item = _trashItems[i];
      if (matchedTrashRecordIds.contains(item.id) ||
          _matchesSyncedTrashItem(
            item,
            targetIds: effectiveTargetIds,
            normalizedSha256: effectiveSha,
            scopeAlbumId: targetAlbumId,
          )) {
        _trashItems.removeAt(i);
        removedCount += 1;
      }
    }
    return upserted || removedCount > 0;
  }

  bool _applySyncedAnniversaries(SyncedAlbumMutation m) {
    final incoming = m.anniversaries;
    if (incoming == null) {
      final rawPrimary = m.primaryAnniversaryDate;
      if (rawPrimary == null) return false;
      final trimmed = rawPrimary.trim();
      final nextDate = trimmed.isEmpty ? '' : normalizeAnniversaryDate(trimmed);
      if (nextDate == null || nextDate == _anniversaryDate) return false;
      _anniversaryDate = nextDate;
      return true;
    }

    // 1. 逐条校验合法日期与字段并按 id 去重，保持远端权威快照（支持删除同步）
    final dedupedById = <String, AnniversaryItem>{};
    for (final rawItem in incoming) {
      final cleanId = rawItem.id.trim();
      final cleanTitle = rawItem.title.trim();
      if (cleanId.isEmpty || cleanTitle.isEmpty) continue;
      final normalizedCalendar = AnniversaryItem.normalizeCalendarType(
        rawItem.calendarType,
      );
      final effectiveIsLeap =
          normalizedCalendar == AnniversaryItem.calendarTypeLunar &&
          rawItem.isLeapMonth;
      final normalizedDate =
          normalizedCalendar == AnniversaryItem.calendarTypeLunar
          ? AnniversaryItem.normalizeLunarDate(
              rawItem.date,
              isLeapMonth: effectiveIsLeap,
            )
          : normalizeAnniversaryDate(rawItem.date);
      if (normalizedDate == null) continue;
      dedupedById[cleanId] = rawItem.copyWith(
        id: cleanId,
        title: cleanTitle,
        date: normalizedDate,
        calendarType: normalizedCalendar,
        isLeapMonth: effectiveIsLeap,
        leadDays: AnniversaryItem.normalizeLeadDays(rawItem.leadDays),
      );
    }

    // 2. 强制规范化唯一 isPrimary == true，杜绝出现双主纪念日
    final normalizedList = dedupedById.values.toList();
    final primaryIndices = <int>[];
    for (var i = 0; i < normalizedList.length; i++) {
      if (normalizedList[i].isPrimary) {
        primaryIndices.add(i);
      }
    }
    final normalizedHintPrimaryDate = m.primaryAnniversaryDate == null
        ? null
        : (m.primaryAnniversaryDate!.trim().isEmpty
              ? ''
              : normalizeAnniversaryDate(m.primaryAnniversaryDate!));
    int? keptPrimaryIdx;
    if (primaryIndices.length == 1) {
      keptPrimaryIdx = primaryIndices.first;
    } else if (primaryIndices.length > 1) {
      if (normalizedHintPrimaryDate != null &&
          normalizedHintPrimaryDate.isNotEmpty) {
        for (final idx in primaryIndices) {
          if (_resolvePrimarySolarDateString(normalizedList[idx]) ==
              normalizedHintPrimaryDate) {
            keptPrimaryIdx = idx;
            break;
          }
        }
      }
      keptPrimaryIdx ??= primaryIndices.first;
      for (final idx in primaryIndices) {
        if (idx != keptPrimaryIdx) {
          normalizedList[idx] = normalizedList[idx].copyWith(isPrimary: false);
        }
      }
    }

    // 3. 依据唯一主纪念日或校验后的 primaryAnniversaryDate 计算权威主日期
    final String nextPrimaryDate;
    if (keptPrimaryIdx != null) {
      nextPrimaryDate = _resolvePrimarySolarDateString(
        normalizedList[keptPrimaryIdx],
      );
    } else if (normalizedHintPrimaryDate != null) {
      nextPrimaryDate = normalizedHintPrimaryDate;
    } else {
      nextPrimaryDate = '';
    }

    if (listEquals(_anniversaries, normalizedList) &&
        _anniversaryDate == nextPrimaryDate) {
      return false;
    }
    _anniversaries
      ..clear()
      ..addAll(normalizedList);
    _anniversaryDate = nextPrimaryDate;
    return true;
  }

  /// 构造对接统一引用保护源（[MediaReferenceGuard]）的重复原图删盘守卫。
  ///
  /// 同时接入：
  /// - `MediaReferenceGuard(this, ritualsStore, coupleSpaceStore).protectedPaths` 作为保护快照；
  /// - `MediaReferenceGuard(this, ritualsStore, coupleSpaceStore).canDeleteLocal` 作为删盘前实时复查门禁
  ///   （覆盖公开相册、回收站、百事志、时光胶囊、共享记录、星标常驻、换机与 `MediaReferenceGuard.activeReaders` 读锁）。
  DuplicateMediaReferenceGuard createUnifiedDuplicateReferenceGuard({
    RitualsStore? ritualsStore,
    CoupleSpaceStore? coupleSpaceStore,
    bool Function(String path)? isMigrationOrStarProtected,
    bool Function(String albumId)? isAlbumStarred,
  }) {
    final unifiedGuard = MediaReferenceGuard(
      this,
      ritualsStore,
      coupleSpaceStore,
    );
    return DuplicateMediaReferenceGuard(
      libraryStore: this,
      ritualsStore: ritualsStore,
      coupleSpaceStore: coupleSpaceStore,
      unifiedGuard: unifiedGuard,
      isMigrationOrStarProtected: isMigrationOrStarProtected,
      isAlbumStarred: isAlbumStarred,
    );
  }

  /// R5 预检与提交前共用强校验：核对图库版本、受影响相册、幸存者、成员集合及全部成员静图/实况路径未漂移。
  void verifyDuplicatePhotoMergePlanReady(DuplicateAlbumRewritePlan plan) {
    if (plan.expectedLibraryRevision != null &&
        _libraryRevision != plan.expectedLibraryRevision) {
      throw DuplicateMergeDriftException(
        'Library revision drifted before commit: expected=${plan.expectedLibraryRevision}, actual=$_libraryRevision',
        reason: 'library_revision_drifted_before_commit',
      );
    }
    final targetSha = DuplicatePhotoMergeService.normalizeSha256(plan.sha256);

    for (final rewrite in plan.albumRewrites) {
      final idx = _albums.indexWhere((a) => a.albumId == rewrite.albumId);
      if (idx < 0) {
        throw DuplicateMergeDriftException(
          'Target album missing before commit: ${rewrite.albumId}',
          reason: 'album_missing_before_commit',
        );
      }
      final album = _albums[idx];
      final liveById = <String, PhotoItem>{};
      final liveSameShaIds = <String>{};
      if (_hiddenSearchIds.contains(rewrite.survivorPhotoId) ||
          rewrite.removedPhotoIds.any(_hiddenSearchIds.contains) ||
          rewrite.expectedMemberPhotoIds.any(_hiddenSearchIds.contains)) {
        throw DuplicateMergeDriftException(
          'A duplicate photo is no longer visible',
          reason: 'member_hidden_before_commit',
        );
      }
      for (final photo in album.photos) {
        liveById[photo.id] = photo;
        if (!_hiddenSearchIds.contains(photo.id) &&
            targetSha != null &&
            DuplicatePhotoMergeService.isPhotoPublicSafe(photo) &&
            DuplicatePhotoMergeService.normalizeSha256(photo.sha256) ==
                targetSha) {
          liveSameShaIds.add(photo.id);
        }
      }

      final survivor = liveById[rewrite.survivorPhotoId];
      if (survivor == null) {
        throw DuplicateMergeDriftException(
          'Survivor photo ${rewrite.survivorPhotoId} missing in ${rewrite.albumId}',
          reason: 'survivor_missing_before_commit',
        );
      }
      if (rewrite.expectedSurvivorAssetPath != null &&
          survivor.assetPath != rewrite.expectedSurvivorAssetPath) {
        throw DuplicateMergeDriftException(
          'Survivor asset path drifted for ${rewrite.survivorPhotoId}',
          reason: 'survivor_path_drifted_before_commit',
        );
      }
      if (rewrite.expectedMemberPhotoIds.isNotEmpty && targetSha != null) {
        final expectedSet = rewrite.expectedMemberPhotoIds.toSet();
        if (liveSameShaIds.length != expectedSet.length ||
            !liveSameShaIds.containsAll(expectedSet)) {
          throw DuplicateMergeDriftException(
            'Same-SHA members drifted in ${rewrite.albumId}',
            reason: 'album_members_drifted_before_commit',
          );
        }
      }
      for (final entry in rewrite.expectedAssetPathByPhotoId.entries) {
        final photo = liveById[entry.key];
        if (photo == null || photo.assetPath != entry.value) {
          throw DuplicateMergeDriftException(
            'Member asset path drifted for ${entry.key} in ${rewrite.albumId}',
            reason: 'member_asset_path_drifted_before_commit',
          );
        }
      }
      for (final entry in rewrite.expectedMotionPathByPhotoId.entries) {
        final photo = liveById[entry.key];
        final currentMotion = photo?.motionVideoPath?.trim();
        final expectedMotion = entry.value?.trim();
        final normalizedCurrent =
            (currentMotion == null || currentMotion.isEmpty)
                ? null
                : currentMotion;
        final normalizedExpected =
            (expectedMotion == null || expectedMotion.isEmpty)
                ? null
                : expectedMotion;
        if (photo == null || normalizedCurrent != normalizedExpected) {
          throw DuplicateMergeDriftException(
            'Member motion path drifted for ${entry.key} in ${rewrite.albumId}',
            reason: 'member_motion_path_drifted_before_commit',
          );
        }
      }
    }
  }

  /// R1：当幸存主件确认健康后，从指定合并租约中精准解除单条已复验回退路径的保护并落盘。
  Future<bool> releaseDuplicateMergeFallbackPath({
    required String mergeOpId,
    required String fallbackPath,
  }) async {
    if (_disposed || _storageFrozen || _loadFailed) return false;
    final lease = _pendingDuplicateMergeLeases[mergeOpId];
    if (lease == null) return false;
    final normTarget = normalizeDuplicatePathKey(fallbackPath);
    if (normTarget.isEmpty) return false;

    var changed = false;
    final nextAssets = <String>[];
    for (final p in lease.fallbackAssetPaths) {
      if (normalizeDuplicatePathKey(p) == normTarget) {
        changed = true;
      } else {
        nextAssets.add(p);
      }
    }
    final nextMotions = <String, List<String>>{};
    for (final entry in lease.fallbackMotionPathsBySha.entries) {
      final filtered = <String>[];
      for (final p in entry.value) {
        if (normalizeDuplicatePathKey(p) == normTarget) {
          changed = true;
        } else {
          filtered.add(p);
        }
      }
      if (filtered.isNotEmpty) {
        nextMotions[entry.key] = List<String>.unmodifiable(filtered);
      }
    }
    final pending = lease.pendingWithout(fallbackPath);
    if (!changed && pending.length == lease.pendingDeletionPaths.length) {
      return false;
    }

    _pendingDuplicateMergeLeases[mergeOpId] = lease.copyWith(
      pendingDeletionPaths: pending,
      fallbackAssetPaths: List<String>.unmodifiable(nextAssets),
      fallbackMotionPathsBySha:
          Map<String, List<String>>.unmodifiable(nextMotions),
    );
    _scheduleWrite();
    return true;
  }

  Future<void> retainDuplicateMergeProtectedPath({
    required String mergeOpId,
    required String path,
    bool flushNow = false,
  }) async {
    if (_disposed || _storageFrozen || _loadFailed) return;
    final lease = _pendingDuplicateMergeLeases[mergeOpId];
    if (lease == null || path.trim().isEmpty) return;
    if (!lease.retainedProtectedPaths.contains(path)) {
      _pendingDuplicateMergeLeases[mergeOpId] = lease.copyWith(
        pendingDeletionPaths: lease.pendingWithout(path),
        retainedProtectedPaths: List<String>.unmodifiable([
          ...lease.retainedProtectedPaths,
          path,
        ]),
      );
      _scheduleWrite();
    }
    if (flushNow) await flushChanges();
  }

  Future<void> releaseDuplicateMergeLeaseIfEmpty(
    String mergeOpId, {
    bool flushNow = true,
  }) async {
    final lease = _pendingDuplicateMergeLeases[mergeOpId];
    if (lease == null ||
        lease.fallbackAssetPaths.isNotEmpty ||
        lease.fallbackMotionPathsBySha.isNotEmpty ||
        lease.pendingDeletionPaths.isNotEmpty ||
        lease.retainedProtectedPaths.isNotEmpty) {
      return;
    }
    await releaseDuplicateMergeLease(mergeOpId, flushNow: flushNow);
  }

  /// Healthy canonicals retire recovery copies, never independent protections.
  Future<void> releaseDuplicateMergeLease(
    String mergeOpId, {
    bool flushNow = true,
  }) async {
    if (_disposed || _storageFrozen || _loadFailed) return;
    final lease = _pendingDuplicateMergeLeases[mergeOpId];
    if (lease == null) return;
    if (lease.retainedProtectedPaths.isEmpty &&
        lease.pendingDeletionPaths.isEmpty) {
      _pendingDuplicateMergeLeases.remove(mergeOpId);
    } else {
      if (lease.pendingDeletionPaths.isEmpty &&
          lease.fallbackAssetPaths.isEmpty &&
          lease.fallbackMotionPathsBySha.isEmpty) {
        return;
      }
      _pendingDuplicateMergeLeases[mergeOpId] = lease.copyWith(
        // A crash can leave no durable verdict. Keep those paths independently.
        retainedProtectedPaths: List<String>.unmodifiable({
          ...lease.retainedProtectedPaths,
          ...lease.pendingDeletionPaths,
        }),
        pendingDeletionPaths: const [],
        fallbackAssetPaths: const [],
        fallbackMotionPathsBySha: const {},
      );
    }
    _scheduleWrite();
    if (flushNow) {
      await flushChanges();
    }
  }

  /// R1/R2：当幸存主图或幸存主实况视频失效时，将图库中所有指向失效路径的公开照片自动修复为健康回退副本并落盘确认。
  Future<bool> repairDuplicateMergeMediaPath({
    required String mergeOpId,
    required String brokenPath,
    required String healthyReplacementPath,
    required bool isMotion,
    String? motionSha256,
  }) async {
    if (_disposed || _storageFrozen || _loadFailed) return false;
    final brokenNorm = normalizeDuplicatePathKey(brokenPath);
    final healthyTrim = healthyReplacementPath.trim();
    final healthyNorm = normalizeDuplicatePathKey(healthyTrim);
    if (brokenNorm.isEmpty || healthyNorm.isEmpty || brokenNorm == healthyNorm) {
      return false;
    }

    var repairedAnyPhoto = false;
    for (var i = 0; i < _albums.length; i++) {
      final album = _albums[i];
      var albumChanged = false;
      final nextPhotos = <PhotoItem>[];
      for (final photo in album.photos) {
        if (!DuplicatePhotoMergeService.isPhotoPublicSafe(photo)) {
          nextPhotos.add(photo);
          continue;
        }
        if (!isMotion &&
            photo.isLocalFile &&
            normalizeDuplicatePathKey(photo.assetPath) == brokenNorm) {
          albumChanged = true;
          repairedAnyPhoto = true;
          nextPhotos.add(photo.copyWith(assetPath: healthyTrim));
        } else if (isMotion &&
            photo.hasLocalMotionVideo &&
            photo.motionVideoPath != null &&
            normalizeDuplicatePathKey(photo.motionVideoPath!) == brokenNorm) {
          albumChanged = true;
          repairedAnyPhoto = true;
          nextPhotos.add(photo.copyWith(motionVideoPath: healthyTrim));
        } else {
          nextPhotos.add(photo);
        }
      }
      if (albumChanged) {
        _albums[i] = album.copyWith(
          photos: List<PhotoItem>.unmodifiable(nextPhotos),
        );
      }
    }

    var leaseUpdated = false;
    final lease = _pendingDuplicateMergeLeases[mergeOpId];
    if (lease != null) {
      // Only an actual gallery reference can take over the candidate's protection.
      final pending = repairedAnyPhoto
          ? lease.pendingWithout(healthyTrim)
          : lease.pendingDeletionPaths;
      if (!isMotion) {
        final nextFallbackAssets = lease.fallbackAssetPaths
            .where((p) => normalizeDuplicatePathKey(p) != healthyNorm)
            .toList(growable: false);
        _pendingDuplicateMergeLeases[mergeOpId] = lease.copyWith(
          pendingDeletionPaths: pending,
          canonicalAssetPath: healthyTrim,
          fallbackAssetPaths: List<String>.unmodifiable(nextFallbackAssets),
        );
        leaseUpdated = true;
      } else {
        final nextCanonicalMotions = Map<String, String>.of(
          lease.canonicalMotionBySha,
        );
        final nextFallbackMotions = <String, List<String>>{};
        final cleanSha = motionSha256?.trim().toLowerCase() ?? '';
        if (cleanSha.isNotEmpty) {
          nextCanonicalMotions[cleanSha] = healthyTrim;
        } else {
          for (final entry in lease.canonicalMotionBySha.entries) {
            if (normalizeDuplicatePathKey(entry.value) == brokenNorm) {
              nextCanonicalMotions[entry.key] = healthyTrim;
            }
          }
        }
        for (final entry in lease.fallbackMotionPathsBySha.entries) {
          final filtered = entry.value
              .where((p) => normalizeDuplicatePathKey(p) != healthyNorm)
              .toList(growable: false);
          if (filtered.isNotEmpty) {
            nextFallbackMotions[entry.key] = List<String>.unmodifiable(filtered);
          }
        }
        _pendingDuplicateMergeLeases[mergeOpId] = lease.copyWith(
          pendingDeletionPaths: pending,
          canonicalMotionBySha: Map<String, String>.unmodifiable(
            nextCanonicalMotions,
          ),
          fallbackMotionPathsBySha: Map<String, List<String>>.unmodifiable(
            nextFallbackMotions,
          ),
        );
        leaseUpdated = true;
      }
    }

    if (!repairedAnyPhoto && !leaseUpdated) return false;
    _notifyLibraryDataChanged();
    _scheduleWrite();
    await flushChanges();
    return true;
  }

  /// R5 按字段比较回滚幸存者：仅还原本次合并改写且未被同期并发编辑覆盖的媒体路径与实况元数据字段，
  /// 严禁以旧整张 PhotoItem 覆盖并发写入的标题、实况、日期等任意字段。
  static PhotoItem _rollbackDuplicateMergeSurvivorFields({
    required PhotoItem current,
    required PhotoItem before,
    required PhotoItem after,
  }) {
    final nextAssetPath =
        (before.assetPath != after.assetPath &&
            current.assetPath == after.assetPath)
        ? before.assetPath
        : current.assetPath;
    final nextMotionVideoPath =
        (before.motionVideoPath != after.motionVideoPath &&
            current.motionVideoPath == after.motionVideoPath)
        ? before.motionVideoPath
        : current.motionVideoPath;
    final nextMediaType =
        (before.mediaType != after.mediaType &&
            current.mediaType == after.mediaType)
        ? before.mediaType
        : current.mediaType;
    final nextMotionDurationMs =
        (before.motionDurationMs != after.motionDurationMs &&
            current.motionDurationMs == after.motionDurationMs)
        ? before.motionDurationMs
        : current.motionDurationMs;
    final nextHasMotionAudio =
        (before.hasMotionAudio != after.hasMotionAudio &&
            current.hasMotionAudio == after.hasMotionAudio)
        ? before.hasMotionAudio
        : current.hasMotionAudio;
    final nextMotionWidth =
        (before.motionWidth != after.motionWidth &&
            current.motionWidth == after.motionWidth)
        ? before.motionWidth
        : current.motionWidth;
    final nextMotionHeight =
        (before.motionHeight != after.motionHeight &&
            current.motionHeight == after.motionHeight)
        ? before.motionHeight
        : current.motionHeight;
    final nextMotionRotation =
        (before.motionRotation != after.motionRotation &&
            current.motionRotation == after.motionRotation)
        ? before.motionRotation
        : current.motionRotation;

    return PhotoItem(
      id: current.id,
      assetPath: nextAssetPath,
      timeLabel: current.timeLabel,
      caption: current.caption,
      aspectHint: current.aspectHint,
      chapterIndex: current.chapterIndex,
      chapterTag: current.chapterTag,
      chapterNote: current.chapterNote,
      location: current.location,
      weatherTag: current.weatherTag,
      ambientHex: current.ambientHex,
      primaryAuraHex: current.primaryAuraHex,
      secondaryAuraHex: current.secondaryAuraHex,
      highlightAuraHex: current.highlightAuraHex,
      exifTag: current.exifTag,
      initialHearts: current.initialHearts,
      presetWhispers: current.presetWhispers,
      dateLabel: current.dateLabel,
      createdAtMs: current.createdAtMs,
      takenAtMs: current.takenAtMs,
      takenTimeSource: current.takenTimeSource,
      exifSummary: current.exifSummary,
      isLightTone: current.isLightTone,
      mediaType: nextMediaType,
      motionVideoPath: nextMotionVideoPath,
      motionDurationMs: nextMotionDurationMs,
      hasMotionAudio: nextHasMotionAudio,
      sha256: current.sha256,
      dHash: current.dHash,
      paletteVersion: current.paletteVersion,
      motionWidth: nextMotionWidth,
      motionHeight: nextMotionHeight,
      motionRotation: nextMotionRotation,
      fileSizeBytes: current.fileSizeBytes,
      capturedAtEpochMs: current.capturedAtEpochMs,
      pairedOriginPhotoId: current.pairedOriginPhotoId,
      pairKind: current.pairKind,
      originalDate: current.originalDate,
      originalCity: current.originalCity,
      capturedUtcOffsetMinutes: current.capturedUtcOffsetMinutes,
      customTags: current.customTags,
      fineTags: current.fineTags,
      autoTags: current.autoTags,
      mutedAutoTags: current.mutedAutoTags,
      faceCount: current.faceCount,
      aiModelVersion: current.aiModelVersion,
      latitude: current.latitude,
      longitude: current.longitude,
      resolvedCity: current.resolvedCity,
      resolvedProvince: current.resolvedProvince,
      focusX: current.focusX,
      focusY: current.focusY,
    );
  }

  /// N-33 重复原图原子改写并落盘确认：
  /// 1. 持有 [MediaReferenceGuard.acquireConfirmed] 读锁，防止改写落盘窗口期与后台缓存淘汰并发撞车；
  /// 2. 提交前核对 `expectedLibraryRevision`、受影响相册、幸存者、成员集合及全部成员静图/实况路径未漂移；
  /// 3. 保留各相册照片关系，静图收敛至主副本，实况视频按每册独立目标无损收敛或保留原绑定；
  /// 4. 同事务落盘 [DuplicateMergePendingLease] 持久保护回退路径，强制执行 `flushChanges()` 确认落盘；
  ///    若失败则按字段比较回滚幸存者并还原租约，绝不整张覆盖同期并发编辑。
  Future<DuplicateLibraryCommitOutcome> applyDuplicatePhotoMergePlan(
    DuplicateAlbumRewritePlan plan, {
    VoidCallback? beforeCommitCheck,
    VoidCallback Function()? onAcquireCommitRedirect,
  }) async {
    if (_disposed || _storageFrozen || _loadFailed) {
      throw StateError(
        'Library is unavailable or frozen during duplicate photo merge',
      );
    }
    if (plan.albumRewrites.isEmpty) {
      return const DuplicateLibraryCommitOutcome(committed: true);
    }

    final hooks = Zone.current[plan]
        as ({VoidCallback check, VoidCallback Function() redirect})?;
    final releaseReadLock = await MediaReferenceGuard.acquireConfirmed();
    VoidCallback? releaseRedirect;
    try {
      verifyDuplicatePhotoMergePlanReady(plan);
      beforeCommitCheck?.call();
      hooks?.check();
      releaseRedirect = (hooks?.redirect ?? onAcquireCommitRedirect)?.call();

      final previousVersion = _version;
      final previousLease = _pendingDuplicateMergeLeases[plan.mergeOpId];
      final mutatedAlbumsBefore = <String, AlbumModel>{};
      final mutatedAlbumsAfter = <String, AlbumModel>{};
      final rewrittenSurvivorByAlbum =
          <String, ({PhotoItem before, PhotoItem after})>{};
      final removedPhotosByAlbum = <String, List<PhotoItem>>{};
      final previousCleanupEntries =
          <String, ({String path, bool isLocal, int version})?>{};

      var convergedCount = 0;
      var removedSameAlbumCount = 0;
      var mutatedAnyAlbum = false;
      final removedPhotos = <PhotoItem>[];
      final affectedAlbumIds = <String>[];
      final affectedPhotoIds = <String>[];

      for (final rewrite in plan.albumRewrites) {
        final idx = _albums.indexWhere((a) => a.albumId == rewrite.albumId);
        if (idx < 0) continue;
        final album = _albums[idx];
        affectedAlbumIds.add(album.albumId);
        affectedPhotoIds.add(rewrite.survivorPhotoId);
        final removedSet = rewrite.removedPhotoIds.toSet();
        final nextPhotos = <PhotoItem>[];
        final albumRemoved = <PhotoItem>[];
        var albumTouched = false;

        final targetMotionPath = rewrite.targetMotionVideoPath;
        final hasTargetMotion =
            targetMotionPath != null && targetMotionPath.isNotEmpty;

        for (final photo in album.photos) {
          if (removedSet.contains(photo.id)) {
            removedSameAlbumCount += 1;
            removedPhotos.add(photo);
            albumRemoved.add(photo);
            albumTouched = true;
            continue;
          }
          if (photo.id == rewrite.survivorPhotoId) {
            final needsAssetUpdate = photo.assetPath != plan.canonicalAssetPath;
            final needsMotionUpdate =
                hasTargetMotion && photo.motionVideoPath != targetMotionPath;
            if (needsAssetUpdate || needsMotionUpdate) {
              convergedCount += 1;
              albumTouched = true;
              final updatedSurvivor = photo.copyWith(
                assetPath: plan.canonicalAssetPath,
                motionVideoPath:
                    hasTargetMotion ? targetMotionPath : photo.motionVideoPath,
                mediaType: hasTargetMotion
                    ? (rewrite.targetMediaType ?? photo.mediaType)
                    : photo.mediaType,
                motionDurationMs: hasTargetMotion
                    ? (rewrite.targetMotionDurationMs ?? photo.motionDurationMs)
                    : photo.motionDurationMs,
                hasMotionAudio: hasTargetMotion
                    ? (rewrite.targetHasMotionAudio ?? photo.hasMotionAudio)
                    : photo.hasMotionAudio,
                motionWidth: hasTargetMotion
                    ? (rewrite.targetMotionWidth ?? photo.motionWidth)
                    : photo.motionWidth,
                motionHeight: hasTargetMotion
                    ? (rewrite.targetMotionHeight ?? photo.motionHeight)
                    : photo.motionHeight,
                motionRotation: hasTargetMotion
                    ? (rewrite.targetMotionRotation ?? photo.motionRotation)
                    : photo.motionRotation,
              );
              rewrittenSurvivorByAlbum[album.albumId] = (
                before: photo,
                after: updatedSurvivor,
              );
              nextPhotos.add(updatedSurvivor);
            } else {
              nextPhotos.add(photo);
            }
          } else {
            nextPhotos.add(photo);
          }
        }

        if (albumTouched) {
          mutatedAnyAlbum = true;
          mutatedAlbumsBefore[album.albumId] = album;
          if (albumRemoved.isNotEmpty) {
            removedPhotosByAlbum[album.albumId] = albumRemoved;
          }
          final nextCover = removedSet.contains(album.coverPhotoId)
              ? (nextPhotos.any((p) => p.id == rewrite.survivorPhotoId)
                    ? rewrite.survivorPhotoId
                    : (nextPhotos.isEmpty ? '' : nextPhotos.first.id))
              : album.coverPhotoId;
          final updatedAlbum = album.copyWith(
            photos: List<PhotoItem>.unmodifiable(nextPhotos),
            coverPhotoId: nextCover,
          );
          mutatedAlbumsAfter[album.albumId] = updatedAlbum;
          _albums[idx] = updatedAlbum;
        }
      }

      if (!mutatedAnyAlbum) {
        return const DuplicateLibraryCommitOutcome(committed: true);
      }

      final hasFallbackPaths =
          plan.fallbackAssetPaths.isNotEmpty ||
          plan.fallbackMotionPathsBySha.isNotEmpty;
      if (hasFallbackPaths ||
          plan.candidateRedundantPaths.isNotEmpty ||
          plan.preRewriteProtectedPaths.isNotEmpty) {
        _pendingDuplicateMergeLeases[plan.mergeOpId] =
            DuplicateMergePendingLease(
              mergeOpId: plan.mergeOpId,
              sha256: plan.sha256.toLowerCase(),
              canonicalAssetPath: plan.canonicalAssetPath,
              canonicalMotionBySha: plan.canonicalMotionPathsBySha,
              fallbackAssetPaths: plan.fallbackAssetPaths,
              fallbackMotionPathsBySha: plan.fallbackMotionPathsBySha,
              pendingDeletionPaths: List<String>.unmodifiable(
                plan.candidateRedundantPaths.difference(
                  plan.preRewriteProtectedPaths.toSet(),
                ),
              ),
              retainedProtectedPaths: List<String>.unmodifiable({
                ...?previousLease?.pendingDeletionPaths,
                ...?previousLease?.retainedProtectedPaths,
                ...plan.preRewriteProtectedPaths,
              }),
              affectedAlbumIds: List<String>.unmodifiable(affectedAlbumIds),
              affectedPhotoIds: List<String>.unmodifiable(affectedPhotoIds),
              createdAtMs: DateTime.now().millisecondsSinceEpoch,
            );
      }

      _notifyLibraryDataChanged();
      _scheduleWrite();
      final targetVersion = _version;
      for (final photo in removedPhotos) {
        previousCleanupEntries[photo.id] = _pendingInteractionCleanups[photo.id];
        _pendingInteractionCleanups[photo.id] = (
          path: photo.assetPath,
          isLocal: photo.isLocalFile,
          version: targetVersion,
        );
      }

      try {
        await flushChanges();
        if (_persistedVersion < targetVersion) {
          throw StateError(
            'Duplicate merge snapshot did not reach targetVersion=$targetVersion',
          );
        }
      } catch (_) {
        // R5 精准按字段回滚：还原本次改写但保留同期并发修改的任意字段（含标题、新增实况等）。
        for (final entry in mutatedAlbumsBefore.entries) {
          final albumId = entry.key;
          final beforeAlbum = entry.value;
          final afterAlbum = mutatedAlbumsAfter[albumId];
          final currentIdx = _albums.indexWhere((a) => a.albumId == albumId);
          if (currentIdx < 0) continue;
          final currentAlbum = _albums[currentIdx];
          if (identical(currentAlbum, afterAlbum)) {
            _albums[currentIdx] = beforeAlbum;
          } else {
            final rewrittenPair = rewrittenSurvivorByAlbum[albumId];
            final removedForAlbum =
                removedPhotosByAlbum[albumId] ?? const <PhotoItem>[];
            final mergedPhotos = <PhotoItem>[
              for (final p in currentAlbum.photos)
                if (rewrittenPair != null && p.id == rewrittenPair.before.id)
                  _rollbackDuplicateMergeSurvivorFields(
                    current: p,
                    before: rewrittenPair.before,
                    after: rewrittenPair.after,
                  )
                else
                  p,
            ];
            final existingIds = mergedPhotos.map((p) => p.id).toSet();
            for (final rem in removedForAlbum) {
              if (!existingIds.contains(rem.id)) {
                mergedPhotos.add(rem);
              }
            }
            _albums[currentIdx] = currentAlbum.copyWith(
              photos: List<PhotoItem>.unmodifiable(mergedPhotos),
              coverPhotoId: currentAlbum.coverPhotoId == afterAlbum?.coverPhotoId
                  ? beforeAlbum.coverPhotoId
                  : currentAlbum.coverPhotoId,
            );
          }
        }
        if (previousLease == null) {
          _pendingDuplicateMergeLeases.remove(plan.mergeOpId);
        } else {
          _pendingDuplicateMergeLeases[plan.mergeOpId] = previousLease;
        }
        for (final entry in previousCleanupEntries.entries) {
          final prev = entry.value;
          if (prev == null) {
            _pendingInteractionCleanups.remove(entry.key);
          } else {
            _pendingInteractionCleanups[entry.key] = prev;
          }
        }
        if (_persistedVersion == previousVersion && _version == targetVersion) {
          _debounce?.cancel();
          _debounce = null;
          _version = previousVersion;
        }
        _notifyLibraryDataChanged();
        rethrow;
      }

      return DuplicateLibraryCommitOutcome(
        committed: true,
        convergedPhotoCount: convergedCount,
        removedSameAlbumCount: removedSameAlbumCount,
      );
    } finally {
      try {
        releaseRedirect?.call();
      } finally {
        releaseReadLock();
      }
    }
  }

  @override
  void notifyListeners() {
    _libraryRevision++;
    _invalidateQueryCaches();
    _libraryRevisionNotifier.value = _libraryRevision;
    _syncAlbumRevisionNotifiers();
    super.notifyListeners();
    _notifySnapshotSyncListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    onLocalLibraryMutation = null;
    _localMutationListeners.clear();
    onPhotosTransferredToVault = null;
    _vaultTransferListeners.clear();
    _snapshotSyncListeners.clear();
    _debounce?.cancel();
    _debounce = null;
    ScrollAwareIoScheduler.instance.cancel('library_store_write');
    unawaited(flush().catchError((Object _) {}));
    lastPersistenceErrorNotifier.dispose();
    pendingImportFilesNotifier.dispose();
    pendingImportBannerNotifier.dispose();
    _themeSelectionNotifier.dispose();
    _libraryRevisionNotifier.dispose();
    _preferencesRevisionNotifier.dispose();
    _albumListStructureRevisionNotifier.dispose();
    for (final notifier in _albumRevisionNotifiers.values) {
      notifier.dispose();
    }
    _albumRevisionNotifiers.clear();
    _albumTrackedSignatures.clear();
    super.dispose();
  }
}

class _ScopedLibraryIntValueListenable implements ValueListenable<int> {
  _ScopedLibraryIntValueListenable(
    this._isStoreDisposed,
    this._acquire,
    this._releaseIfUnused,
    this._readCurrent,
  );

  final bool Function() _isStoreDisposed;
  final ValueNotifier<int> Function() _acquire;
  final void Function() _releaseIfUnused;
  final int Function() _readCurrent;
  final List<VoidCallback> _listeners = <VoidCallback>[];
  ValueNotifier<int>? _backing;

  @override
  int get value => _backing?.value ?? _readCurrent();

  void _onBackingChanged() {
    final snapshot = List<VoidCallback>.of(_listeners);
    for (final cb in snapshot) {
      cb();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    if (_isStoreDisposed()) return;
    if (_listeners.isEmpty) {
      final backing = _acquire();
      _backing = backing;
      backing.addListener(_onBackingChanged);
    }
    _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty) {
      final backing = _backing;
      _backing = null;
      if (backing != null && !_isStoreDisposed()) {
        try {
          backing.removeListener(_onBackingChanged);
        } catch (_) {}
      }
      _releaseIfUnused();
    }
  }
}

/// Immutable summary driving the home pending-import recovery banner without
/// fabricating photo paths or counts when only corrupted journals or read
/// failures are present.
@immutable
class PendingImportBannerState {
  const PendingImportBannerState({
    this.stagingFiles = const <String>[],
    this.recoverablePhotoCount = 0,
    this.pendingConfirmation = false,
    this.unverifiedIssueCount = 0,
    this.scanFailed = false,
    this.inProgressCount = 0,
  });

  static const PendingImportBannerState empty = PendingImportBannerState();

  final List<String> stagingFiles;
  final int recoverablePhotoCount;
  final bool pendingConfirmation;
  final int unverifiedIssueCount;
  final bool scanFailed;
  final int inProgressCount;

  bool get hasPendingWork =>
      stagingFiles.isNotEmpty ||
      recoverablePhotoCount > 0 ||
      pendingConfirmation ||
      unverifiedIssueCount > 0 ||
      scanFailed ||
      inProgressCount > 0;

  PendingImportBannerState copyWith({
    List<String>? stagingFiles,
    int? recoverablePhotoCount,
    bool? pendingConfirmation,
    int? unverifiedIssueCount,
    bool? scanFailed,
    int? inProgressCount,
  }) {
    return PendingImportBannerState(
      stagingFiles: stagingFiles ?? this.stagingFiles,
      recoverablePhotoCount:
          recoverablePhotoCount ?? this.recoverablePhotoCount,
      pendingConfirmation: pendingConfirmation ?? this.pendingConfirmation,
      unverifiedIssueCount: unverifiedIssueCount ?? this.unverifiedIssueCount,
      scanFailed: scanFailed ?? this.scanFailed,
      inProgressCount: inProgressCount ?? this.inProgressCount,
    );
  }
}

extension on PhotoItem {
  String get pathIfLocal => assetPath;
}
