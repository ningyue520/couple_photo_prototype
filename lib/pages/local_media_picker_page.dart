import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/background_import_coordinator.dart';
import '../services/guest_showcase_lock_controller.dart';
import '../services/local_media_gallery_service.dart';
import '../services/media_import_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/detent_pinch_zoom_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/grid_drag_select_controller.dart';
import '../widgets/lazy_layout_helpers.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import 'today_capture_scan_page.dart';

/// 内置全分类相册选图器的返回结果：已安全拷贝至私有目录的照片记录与目标相册 ID。
@immutable
class LocalMediaPickerResult {
  const LocalMediaPickerResult({
    required this.records,
    required this.targetAlbumId,
    this.queuedInBackground = false,
    this.queuedTaskId,
  });

  final List<ImportedPhotoRecord> records;
  final String targetAlbumId;
  final bool queuedInBackground;
  final String? queuedTaskId;
}

/// 打开阳光桌面极净内置全分类相册选择器。
///
/// - 首次进入自动检查并请求相册读取权限，拒绝或部分授权时提供清晰引导与系统选择器兜底；
/// - 顶栏支持手机全部相册分类下拉与搜索、以及「全部 / 实况与动图 / 隐藏已收录」快捷筛选；
/// - 网格分页加载硬件缩略图，后台异步探测 `LIVE` / `GIF` / `WEBP` / `APNG` 动图角标与已收录角标；
/// - 支持长按缩略图微预览、滑动连选与 1–100 张顺序多选、未完成草稿轻量恢复、以及后台静默队列一步导入。
Future<LocalMediaPickerResult?> showLocalMediaPickerPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  String? initialAlbumId,
  bool lockTargetAlbum = false,
  bool enableBackgroundImport = false,
  BackgroundImportCoordinator? importCoordinator,
  String? parentBatchId,
  LocalMediaGalleryService? galleryService,
}) {
  return Navigator.of(context).push<LocalMediaPickerResult>(
    GalleryPageRoute<LocalMediaPickerResult>(
      builder: (_) => LocalMediaPickerPage(
        theme: theme,
        libraryStore: libraryStore,
        initialAlbumId: initialAlbumId,
        lockTargetAlbum: lockTargetAlbum,
        enableBackgroundImport: enableBackgroundImport,
        importCoordinator: importCoordinator,
        parentBatchId: parentBatchId,
        galleryService: galleryService,
      ),
    ),
  );
}

enum _PickerMediaFilter { all, animatedOnly }

class LocalMediaPickerPage extends StatefulWidget {
  const LocalMediaPickerPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    this.initialAlbumId,
    this.lockTargetAlbum = false,
    this.enableBackgroundImport = false,
    this.importCoordinator,
    this.parentBatchId,
    this.galleryService,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final String? initialAlbumId;
  final bool lockTargetAlbum;
  final bool enableBackgroundImport;
  final BackgroundImportCoordinator? importCoordinator;
  final String? parentBatchId;
  final LocalMediaGalleryService? galleryService;

  /// 仅当本次后台导入确有成功入库照片且图库快照已持久化成功时才允许播放成功庆祝触感。
  static bool shouldTriggerImportSuccessHaptic(
    BackgroundImportSummary summary,
  ) {
    return summary.succeededCount > 0 && !summary.persistenceFailed;
  }

  @override
  State<LocalMediaPickerPage> createState() => _LocalMediaPickerPageState();
}

class _LocalMediaPickerPageState extends State<LocalMediaPickerPage>
    with WidgetsBindingObserver {
  static const int _pageSize = 60;
  static const int _probeBatchSize = 24;

  late final LocalMediaGalleryService _gallery;
  final ScrollController _scrollController = ScrollController();
  final GridDragSelectController _dragSelectController =
      GridDragSelectController();

  LocalGalleryPermissionStatus? _permissionStatus;
  bool _checkingPermission = true;
  bool _loadingBuckets = false;
  bool _loadingPage = false;
  bool _importing = false;
  bool _openingTodayScan = false;
  bool _hasMore = false;
  bool _awaitingSettingsReturn = false;
  bool _nextPageScheduled = false;
  bool _hideImported = false;
  int _nextOffset = 0;
  int _loadEpoch = 0;
  int _guestEpoch = 0;

  List<LocalMediaBucket> _buckets = const <LocalMediaBucket>[];
  String _selectedBucketId = LocalMediaBucket.allBucketId;
  _PickerMediaFilter _filter = _PickerMediaFilter.all;

  final List<LocalMediaAsset> _assets = <LocalMediaAsset>[];
  final Map<String, LocalMediaAsset> _assetsById = <String, LocalMediaAsset>{};
  final Map<String, String> _probedKinds = <String, String>{};
  final Set<String> _probedIds = <String>{};
  final Map<String, bool> _importedMatchCache = <String, bool>{};

  /// 按用户点选先后顺序保存已选媒体 ID。
  final List<String> _selectedIds = <String>[];
  final Map<String, LocalMediaAsset> _selectedAssetsById =
      <String, LocalMediaAsset>{};

  String? _targetAlbumId;
  MediaImportResult? _pendingDraftImport;
  MediaImportProgress? _importProgress;
  StreamSubscription<MediaImportProgress>? _progressSub;

  @override
  void initState() {
    super.initState();
    GuestShowcaseLockController.instance.addListener(_onGuestLockChanged);
    WidgetsBinding.instance.addObserver(this);
    _gallery = widget.galleryService ?? LocalMediaGalleryService.instance;
    _targetAlbumId = _resolveInitialAlbumId();
    _scrollController.addListener(_onScroll);
    unawaited(_bootstrap());
    unawaited(_checkPendingImports());
  }

  @override
  void dispose() {
    GuestShowcaseLockController.instance.removeListener(_onGuestLockChanged);
    WidgetsBinding.instance.removeObserver(this);
    _progressSub?.cancel();
    _dragSelectController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onGuestLockChanged() {
    _guestEpoch++;
    if (!mounted) return;
    setState(() => _pendingDraftImport = null);
    if (!GuestShowcaseLockController.instance.locked) {
      unawaited(_checkPendingImports());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _awaitingSettingsReturn) {
      _awaitingSettingsReturn = false;
      unawaited(_recheckPermissionAfterSettings());
    }
  }

  Future<void> _recheckPermissionAfterSettings() async {
    final status = await _gallery.checkPermission();
    if (!mounted) return;
    setState(() => _permissionStatus = status);
    if (status.canReadMedia && _assets.isEmpty) {
      await _loadBucketsAndFirstPage();
    }
  }

  String? _resolveInitialAlbumId() {
    final requested = widget.initialAlbumId?.trim();
    if (requested != null &&
        requested.isNotEmpty &&
        widget.libraryStore.albumById(requested) != null) {
      return requested;
    }
    final albums = widget.libraryStore.albums;
    return albums.isNotEmpty ? albums.first.albumId : null;
  }

  AlbumModel? get _resolvedTargetAlbum {
    final id = _targetAlbumId;
    if (id != null && id.isNotEmpty) {
      final found = widget.libraryStore.albumById(id);
      if (found != null) return found;
    }
    final albums = widget.libraryStore.albums;
    return albums.isNotEmpty ? albums.first : null;
  }

  LocalMediaBucket get _currentBucket {
    for (final bucket in _buckets) {
      if (bucket.id == _selectedBucketId) return bucket;
    }
    if (_buckets.isNotEmpty) return _buckets.first;
    return const LocalMediaBucket(
      id: LocalMediaBucket.allBucketId,
      name: '全部照片',
      count: 0,
    );
  }

  String _effectiveKindFor(LocalMediaAsset asset) {
    return _probedKinds[asset.id] ?? asset.quickMediaKind;
  }

  static String _normalizedBasename(String rawPathOrName) {
    final trimmed = rawPathOrName.trim();
    if (trimmed.isEmpty) return '';
    final normalized = trimmed.replaceAll('\\', '/');
    final slashIdx = normalized.lastIndexOf('/');
    final base = slashIdx >= 0 ? normalized.substring(slashIdx + 1) : normalized;
    return base.toLowerCase();
  }

  /// 基于「文件大小 + 拍摄时间」与「文件名 + 拍摄时间 / 大小」比对本库是否已收录该本地照片。
  bool _isAlreadyImported(LocalMediaAsset asset) {
    final cached = _importedMatchCache[asset.id];
    if (cached != null) return cached;
    final entries = widget.libraryStore.orderedPhotoEntries;
    if (entries.isEmpty) {
      _importedMatchCache[asset.id] = false;
      return false;
    }
    final int? takenMs = asset.dateTakenMs;
    final int sizeBytes = asset.sizeBytes;
    final String assetBase = _normalizedBasename(asset.displayName);
    var matched = false;
    for (final entry in entries) {
      final photo = entry.photo;
      final bool timeMatches =
          takenMs != null &&
          photo.takenAtMs != null &&
          (photo.takenAtMs! - takenMs).abs() <= 2000;
      final bool sizeMatches =
          sizeBytes > 0 &&
          photo.fileSizeBytes != null &&
          photo.fileSizeBytes == sizeBytes;
      if (sizeMatches && timeMatches) {
        matched = true;
        break;
      }
      if (assetBase.isNotEmpty) {
        final photoBase = _normalizedBasename(photo.assetPath);
        final bool nameMatches = photoBase.isNotEmpty && photoBase == assetBase;
        if (nameMatches && (timeMatches || sizeMatches)) {
          matched = true;
          break;
        }
      }
    }
    _importedMatchCache[asset.id] = matched;
    return matched;
  }

  List<LocalMediaAsset> get _visibleAssets {
    Iterable<LocalMediaAsset> list = _assets;
    if (_filter == _PickerMediaFilter.animatedOnly) {
      list = list.where(
        (asset) => _effectiveKindFor(asset) != LocalMediaAsset.kindStill,
      );
    }
    if (_hideImported) {
      list = list.where((asset) => !_isAlreadyImported(asset));
    }
    if (identical(list, _assets)) return _assets;
    return list.toList(growable: false);
  }

  Future<void> _bootstrap() async {
    setState(() => _checkingPermission = true);
    var status = await _gallery.checkPermission();
    if (!mounted) return;
    if (status == LocalGalleryPermissionStatus.denied) {
      status = await _gallery.requestPermission();
      if (!mounted) return;
    }
    setState(() {
      _permissionStatus = status;
      _checkingPermission = false;
    });
    if (status.canReadMedia) {
      await _loadBucketsAndFirstPage();
    }
  }

  Future<void> _checkPendingImports() async {
    final guestEpoch = _guestEpoch;
    final scan = await MediaImportService.instance.listPendingImportsDetailed();
    if (!mounted || scan.readFailed || guestEpoch != _guestEpoch ||
        GuestShowcaseLockController.instance.locked) {
      return;
    }
    final activePaths = widget.libraryStore.collectAllActiveMediaPaths();
    MediaImportResult? draft;
    for (final batch in scan.batches) {
      if (batch.batchId != null) continue;
      final batchOpId = batch.operationId?.trim();
      if (batchOpId == null || batchOpId.isEmpty || batch.photos.isEmpty) {
        continue;
      }
      final consistent = batch.photos.every(
        (photo) => photo.operationId?.trim() == batchOpId,
      );
      if (!consistent) continue;
      final unclaimed = batch.photos
          .where((photo) {
            final path = photo.path.trim();
            return path.isNotEmpty && !activePaths.contains(path);
          })
          .toList(growable: false);
      if (unclaimed.isEmpty) continue;
      draft = MediaImportResult(
        operationId: batchOpId,
        status: batch.status,
        photos: List<ImportedPhotoRecord>.unmodifiable(unclaimed),
        failureCount: batch.failureCount,
        failureReasons: batch.failureReasons,
        failedItems: batch.failedItems,
        journalPersisted: batch.journalPersisted,
        errorCode: batch.errorCode,
      );
      break;
    }
    if (!mounted || draft == null) return;
    setState(() => _pendingDraftImport = draft);
  }

  Future<void> _requestGalleryPermission() async {
    V3HapticsBridge.trigger('light_tap');
    if (_permissionStatus == LocalGalleryPermissionStatus.permanentlyDenied) {
      _awaitingSettingsReturn = true;
      final opened = await _gallery.openAppSettings();
      if (opened || !mounted) return;
      _awaitingSettingsReturn = false;
    }
    setState(() => _checkingPermission = true);
    final status = await _gallery.requestPermission();
    if (!mounted) return;
    setState(() {
      _permissionStatus = status;
      _checkingPermission = false;
    });
    if (status.canReadMedia) {
      await _loadBucketsAndFirstPage();
    }
  }

  Future<void> _loadBucketsAndFirstPage() async {
    final epoch = ++_loadEpoch;
    setState(() {
      _loadingBuckets = true;
      _assets.clear();
      _assetsById.clear();
      _importedMatchCache.clear();
      _nextOffset = 0;
      _hasMore = false;
    });
    final buckets = await _gallery.listBuckets();
    if (!mounted || epoch != _loadEpoch) return;
    final resolvedBuckets = buckets.isNotEmpty
        ? buckets
        : const <LocalMediaBucket>[
            LocalMediaBucket(
              id: LocalMediaBucket.allBucketId,
              name: '全部照片',
              count: 0,
            ),
          ];
    final hasSelected = resolvedBuckets.any((b) => b.id == _selectedBucketId);
    setState(() {
      _buckets = resolvedBuckets;
      if (!hasSelected) {
        _selectedBucketId = resolvedBuckets.first.id;
      }
      _loadingBuckets = false;
    });
    await _loadNextPage(epoch: epoch);
  }

  Future<void> _switchBucket(LocalMediaBucket bucket) async {
    if (bucket.id == _selectedBucketId && _assets.isNotEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    final epoch = ++_loadEpoch;
    setState(() {
      _selectedBucketId = bucket.id;
      _assets.clear();
      _assetsById.clear();
      _importedMatchCache.clear();
      _nextOffset = 0;
      _hasMore = false;
    });
    await _loadNextPage(epoch: epoch);
  }

  Future<void> _loadNextPage({int? epoch}) async {
    if (_loadingPage) return;
    final activeEpoch = epoch ?? _loadEpoch;
    setState(() => _loadingPage = true);
    final page = await _gallery.listMedia(
      bucketId: _selectedBucketId,
      offset: _nextOffset,
      limit: _pageSize,
    );
    if (!mounted || activeEpoch != _loadEpoch) return;
    final existingIds = _assets.map((e) => e.id).toSet();
    final fresh = page.items
        .where((item) => existingIds.add(item.id))
        .toList(growable: false);
    setState(() {
      _assets.addAll(fresh);
      for (final asset in fresh) {
        _assetsById[asset.id] = asset;
      }
      _nextOffset += page.items.length;
      _hasMore = page.hasMore && page.items.isNotEmpty;
      _loadingPage = false;
    });
    unawaited(_probeAnimatedInBackground(fresh, activeEpoch));
  }

  Future<void> _probeAnimatedInBackground(
    List<LocalMediaAsset> items,
    int epoch,
  ) async {
    final idsToProbe = items
        .map((item) => item.id)
        .where((id) => !_probedIds.contains(id))
        .toList(growable: false);
    if (idsToProbe.isEmpty) return;
    for (var start = 0; start < idsToProbe.length; start += _probeBatchSize) {
      if (!mounted || epoch != _loadEpoch) return;
      final end = (start + _probeBatchSize).clamp(0, idsToProbe.length);
      final chunk = idsToProbe.sublist(start, end);
      _probedIds.addAll(chunk);
      final kinds = await _gallery.probeAnimatedBatch(chunk);
      if (!mounted || epoch != _loadEpoch) return;
      if (kinds.isNotEmpty) {
        var changed = false;
        for (final entry in kinds.entries) {
          if (_probedKinds[entry.key] != entry.value) {
            _probedKinds[entry.key] = entry.value;
            changed = true;
          }
        }
        if (changed) {
          setState(() {});
        }
      }
    }
  }

  void _onScroll() {
    if (!_hasMore || _loadingPage) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 420) {
      unawaited(_loadNextPage());
    }
  }

  void _toggleSelect(LocalMediaAsset asset) {
    if (_dragSelectController.shouldSuppressTap) return;
    final existingIdx = _selectedIds.indexOf(asset.id);
    if (existingIdx >= 0) {
      V3HapticsBridge.trigger('light_tap');
      setState(() {
        _selectedIds.removeAt(existingIdx);
        _selectedAssetsById.remove(asset.id);
      });
      return;
    }
    if (_selectedIds.length >= MediaImportService.maxImportBatchSize) {
      GlassToast.show(
        context,
        '单次最多选择 ${MediaImportService.maxImportBatchSize} 张照片',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _selectedIds.add(asset.id);
      _selectedAssetsById[asset.id] = asset;
    });
  }

  void _applyDragSelection(String assetId, bool targetSelected) {
    final existingIdx = _selectedIds.indexOf(assetId);
    if (targetSelected) {
      if (existingIdx >= 0) return;
      if (_selectedIds.length >= MediaImportService.maxImportBatchSize) return;
      final asset = _assetsById[assetId];
      if (asset == null) return;
      setState(() {
        _selectedIds.add(assetId);
        _selectedAssetsById[assetId] = asset;
      });
    } else if (existingIdx >= 0) {
      setState(() {
        _selectedIds.removeAt(existingIdx);
        _selectedAssetsById.remove(assetId);
      });
    }
  }

  String _ensureTargetAlbumId() {
    final resolved = _resolvedTargetAlbum;
    if (resolved != null) return resolved.albumId;
    final created = widget.libraryStore.createAlbum(title: '美好时光');
    _targetAlbumId = created.albumId;
    return created.albumId;
  }

  Future<void> _fallbackToSystemPicker() async {
    if (_importing || GuestShowcaseLockController.instance.locked) return;
    final guestEpoch = _guestEpoch;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _importing = true;
      _importProgress = null;
    });
    _attachProgressStream();
    try {
      final result = await MediaImportService.instance.pickPhotosDetailed(
        spaceSaver: widget.libraryStore.spaceSaverEnabled,
      );
      if (!mounted || guestEpoch != _guestEpoch ||
          GuestShowcaseLockController.instance.locked) {
        return;
      }
      _handleImportResult(result);
    } finally {
      _detachProgressStream();
      if (mounted) {
        setState(() {
          _importing = false;
          _importProgress = null;
        });
      }
    }
  }

  Future<void> _confirmImportSelected() async {
    if (GuestShowcaseLockController.instance.locked) return;
    final guestEpoch = _guestEpoch;
    if (_importing || _selectedIds.isEmpty) return;
    V3HapticsBridge.trigger('glass_switch');
    final uris = _selectedIds
        .map((id) => _selectedAssetsById[id]?.uri)
        .whereType<String>()
        .where((uri) => uri.trim().isNotEmpty)
        .toList(growable: false);
    if (uris.isEmpty) return;

    if (widget.enableBackgroundImport) {
      final albumId = _ensureTargetAlbumId();
      final albumTitle = widget.libraryStore.albumById(albumId)?.title ?? '';
      final coordinator =
          widget.importCoordinator ?? BackgroundImportCoordinator.instance;
      final taskId = coordinator.enqueueUriImport(
        uris: uris,
        targetAlbumId: albumId,
        targetAlbumTitle: albumTitle,
        parentBatchId: widget.parentBatchId,
        spaceSaver: widget.libraryStore.spaceSaverEnabled,
        libraryStore: widget.libraryStore,
        onCompleted: (summary) async {
          if (LocalMediaPickerPage.shouldTriggerImportSuccessHaptic(summary)) {
            V3HapticsBridge.trigger('heart_bloom');
          } else if (summary.persistenceFailed) {
            V3HapticsBridge.trigger('error_tick');
          }
        },
      );
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(
          LocalMediaPickerResult(
            records: const <ImportedPhotoRecord>[],
            targetAlbumId: albumId,
            queuedInBackground: true,
            queuedTaskId: taskId,
          ),
        );
      }
      return;
    }

    setState(() {
      _importing = true;
      _importProgress = null;
    });
    _attachProgressStream();
    try {
      final result = await MediaImportService.instance.importUrisDetailed(
        uris,
        spaceSaver: widget.libraryStore.spaceSaverEnabled,
        maxCount: MediaImportService.maxImportBatchSize,
      );
      if (!mounted || guestEpoch != _guestEpoch ||
          GuestShowcaseLockController.instance.locked) {
        return;
      }
      _handleImportResult(result);
    } finally {
      _detachProgressStream();
      if (mounted) {
        setState(() {
          _importing = false;
          _importProgress = null;
        });
      }
    }
  }

  void _recoverDraftImport() {
    final draft = _pendingDraftImport;
    if (GuestShowcaseLockController.instance.locked ||
        draft == null || draft.photos.isEmpty || _importing) {
      return;
    }
    V3HapticsBridge.trigger('glass_switch');
    final albumId = _ensureTargetAlbumId();
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(
        LocalMediaPickerResult(
          records: draft.photos,
          targetAlbumId: albumId,
        ),
      );
    }
  }

  void _handleImportResult(MediaImportResult result) {
    if (GuestShowcaseLockController.instance.locked) return;
    final message = formatImportStatusMessage(result);
    if (message != null && mounted) {
      GlassToast.show(
        context,
        message,
        theme: widget.theme,
        icon: result.status == MediaImportStatus.failure
            ? Icons.error_outline_rounded
            : Icons.info_outline_rounded,
      );
    }
    if (result.photos.isEmpty) return;
    final albumId = _ensureTargetAlbumId();
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(
        LocalMediaPickerResult(
          records: result.photos,
          targetAlbumId: albumId,
        ),
      );
    }
  }

  void _attachProgressStream() {
    _progressSub?.cancel();
    _progressSub = MediaImportService.instance.watchImportProgress().listen((
      progress,
    ) {
      if (!mounted) return;
      setState(() => _importProgress = progress);
    });
  }

  void _detachProgressStream() {
    _progressSub?.cancel();
    _progressSub = null;
  }

  Future<void> _openBucketDropdownSheet() async {
    if (_buckets.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    final chosen = await showGalleryModalSheet<LocalMediaBucket>(
      context: context,
      theme: widget.theme,
      sheetKey: const Key('local_picker_bucket_sheet'),
      maxHeightFactor: 0.76,
      contentPadding: EdgeInsets.zero,
      builder: (sheetCtx) => _BucketPickerSheet(
        theme: widget.theme,
        buckets: _buckets,
        selectedBucketId: _selectedBucketId,
        galleryService: _gallery,
      ),
    );
    if (chosen != null && mounted) {
      await _switchBucket(chosen);
    }
  }

  Future<void> _openTargetAlbumSheet() async {
    if (widget.lockTargetAlbum || _importing) return;
    V3HapticsBridge.trigger('light_tap');
    final chosenId = await showGalleryModalSheet<String>(
      context: context,
      theme: widget.theme,
      sheetKey: const Key('local_picker_target_album_sheet'),
      maxHeightFactor: 0.68,
      contentPadding: EdgeInsets.zero,
      builder: (sheetCtx) => _TargetAlbumPickerSheet(
        theme: widget.theme,
        libraryStore: widget.libraryStore,
        selectedAlbumId: _resolvedTargetAlbum?.albumId,
      ),
    );
    if (!mounted || chosenId == null) return;
    if (chosenId == '__create_new__') {
      final created = await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: widget.theme,
      );
      if (created != null && mounted) {
        setState(() => _targetAlbumId = created.albumId);
      }
      return;
    }
    setState(() => _targetAlbumId = chosenId);
  }

  Future<void> _openQuickPreview(LocalMediaAsset asset) async {
    V3HapticsBridge.trigger('light_tap');
    final kind = _effectiveKindFor(asset);
    final badge = LocalMediaAsset.badgeLabelForKind(kind);
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭预览',
      barrierColor: const Color(0xB8171615),
      transitionDuration: AppMotion.quickSwitch,
      pageBuilder: (dialogCtx, _, _) {
        final selectedIndex = _selectedIds.indexOf(asset.id);
        final isSelected = selectedIndex >= 0;
        final theme = widget.theme;
        return SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double maxW = math.max(180.0, constraints.maxWidth);
              final double maxH = math.max(180.0, constraints.maxHeight);
              final double side = math
                  .min(360.0, math.min(maxW - 48.0, maxH - 136.0))
                  .clamp(140.0, 360.0);
              final double cardMaxW = math.min(
                360.0,
                math.max(260.0, math.min(maxW - 32.0, side + 40.0)),
              );
              final double outerPad = maxH < 460.0 ? 12.0 : 24.0;
              return Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(outerPad),
                  child: Material(
                    color: Colors.transparent,
                    child: Container(
                      key: const Key('local_picker_quick_preview'),
                      constraints: BoxConstraints(maxWidth: cardMaxW),
                      decoration: BoxDecoration(
                        color: theme.paperFrameBg,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          SizedBox(
                            height: side,
                            child: Container(
                              color: theme.surfaceSecondary,
                              child: Stack(
                                fit: StackFit.expand,
                                children: <Widget>[
                                  _GalleryThumbImage(
                                    assetId: asset.id,
                                    galleryService: _gallery,
                                    width: 640,
                                    height: 640,
                                    theme: theme,
                                    fit: BoxFit.contain,
                                  ),
                                  if (badge != null)
                                    Positioned(
                                      right: 12,
                                      bottom: 12,
                                      child: _MediaKindBadge(
                                        label: badge,
                                        theme: theme,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                            child: Row(
                              children: <Widget>[
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        asset.displayName.isNotEmpty
                                            ? asset.displayName
                                            : '本地照片',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.bodyStyle(
                                          color: theme.textPrimary,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        asset.width > 0 && asset.height > 0
                                            ? '${asset.width} × ${asset.height}'
                                                  '${badge != null ? ' · $badge' : ''}'
                                            : (badge ?? asset.mimeType),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.metaStyle(
                                          color: theme.textSecondary,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                SpringPressable(
                                  onTap: () {
                                    _toggleSelect(asset);
                                    if (ModalRoute.of(dialogCtx)?.isCurrent ==
                                        true) {
                                      Navigator.of(dialogCtx).pop();
                                    }
                                  },
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isSelected
                                          ? theme.surfaceSecondary
                                          : theme.accent,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      isSelected ? '取消选中' : '选中此图',
                                      style: ThemeTypography.bodyStyle(
                                        color: isSelected
                                            ? theme.textPrimary
                                            : theme.onAccent,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _openTodayCaptureScan() async {
    if (_importing || _openingTodayScan) return;
    _openingTodayScan = true;
    V3HapticsBridge.trigger('light_tap');
    try {
      final scanResult = await openTodayCaptureScanPage(
        context,
        theme: widget.theme,
        libraryStore: widget.libraryStore,
        initialAlbumId: _targetAlbumId ?? widget.initialAlbumId,
        galleryService: _gallery,
      );
      if (!mounted || scanResult == null || scanResult.records.isEmpty) return;
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(
          LocalMediaPickerResult(
            records: scanResult.records,
            targetAlbumId: scanResult.targetAlbumId,
          ),
        );
      }
    } finally {
      _openingTodayScan = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (GuestShowcaseLockController.instance.locked) {
      return const Scaffold(body: SizedBox.shrink(key: Key('v125_picker_locked')));
    }
    final theme = widget.theme;
    final spec = AppWindowSpec.of(context);
    final bool isTabletLandscape = spec.useLeftNavRail;
    final bool compactStrip = spec.isPhoneLandscape || spec.isCompactHeight;
    final bool compactScrollChrome = spec.isCompactHeight;
    final canRead = _permissionStatus?.canReadMedia == true;
    final isLimited = _permissionStatus == LocalGalleryPermissionStatus.limited;
    final bool showPersistentBucketRail =
        isTabletLandscape && canRead && _buckets.isNotEmpty;
    final List<Widget> scrollHeaderSlivers = compactScrollChrome
        ? <Widget>[
            if (_pendingDraftImport != null)
              SliverToBoxAdapter(
                child: _buildDraftRecoveryBar(theme, spec: spec),
              ),
            if (isLimited)
              SliverToBoxAdapter(
                child: _buildLimitedAccessBanner(theme, spec: spec),
              ),
            if (canRead && !compactStrip)
              SliverToBoxAdapter(
                child: _buildTodayScanBanner(theme, spec: spec),
              ),
            if (canRead)
              SliverToBoxAdapter(
                child: _buildFilterRow(
                  theme,
                  spec: spec,
                  includeCompactTodayScan: compactStrip,
                ),
              ),
          ]
        : const <Widget>[];

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        statusBarBrightness: theme.isLight ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: theme.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: PopScope(
        canPop: !_importing,
        child: Scaffold(
          key: const Key('local_media_picker_page'),
          backgroundColor: theme.canvasBase,
          body: SafeArea(
            child: Stack(
              children: <Widget>[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildTopBar(
                      theme,
                      spec: spec,
                      canRead: canRead,
                      hideBucketDropdown: showPersistentBucketRail,
                    ),
                    if (!compactScrollChrome) ...<Widget>[
                      if (_pendingDraftImport != null)
                        _buildDraftRecoveryBar(theme, spec: spec),
                      if (isLimited)
                        _buildLimitedAccessBanner(theme, spec: spec),
                      if (canRead && !compactStrip)
                        _buildTodayScanBanner(theme, spec: spec),
                      if (canRead)
                        _buildFilterRow(
                          theme,
                          spec: spec,
                          includeCompactTodayScan: compactStrip,
                        ),
                    ],
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: spec.contentMaxWidth,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              if (showPersistentBucketRail)
                                KeyedSubtree(
                                  key: const Key(
                                    'local_picker_tablet_landscape_split',
                                  ),
                                  child: _buildTabletBucketRail(
                                    theme,
                                    spec: spec,
                                  ),
                                ),
                              Expanded(
                                child: _buildBodyContent(
                                  theme,
                                  spec: spec,
                                  canRead: canRead,
                                  hasSideBucketRail: showPersistentBucketRail,
                                  headerSlivers: scrollHeaderSlivers,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (canRead) _buildBottomBar(theme, spec: spec),
                  ],
                ),
                if (_importing) _buildImportingOverlay(theme),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabletBucketRail(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(spec.horizontalPadding, 4, 12, 12),
      child: SizedBox(
        width: 220.0,
        child: OpticalSurfaceCard(
          key: const Key('local_picker_tablet_bucket_rail'),
          theme: theme,
          color: theme.paperFrameBg,
          borderRadius: 18,
          elevation: 0.75,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                child: Text(
                  '系统相册目录',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  key: const PageStorageKey<String>(
                    'local_picker_tablet_bucket_rail_scroll',
                  ),
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  itemCount: _buckets.length,
                  itemBuilder: (context, index) {
                    final bucket = _buckets[index];
                    final bool selected = bucket.id == _selectedBucketId;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Semantics(
                        button: true,
                        enabled: !_importing,
                        selected: selected,
                        label: '${bucket.name}，共 ${bucket.count} 张',
                        child: SpringPressable(
                          key: ValueKey<String>(
                            'local_picker_rail_bucket_${bucket.id}',
                          ),
                          onTap: _importing
                              ? null
                              : () => unawaited(_switchBucket(bucket)),
                          borderRadius: 12,
                          rippleColor: theme.accent,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: selected
                                  ? theme.accentSoft
                                  : Colors.transparent,
                              border: Border.all(
                                color: selected
                                    ? theme.accent.withValues(alpha: 0.32)
                                    : Colors.transparent,
                                width: 0.6,
                              ),
                            ),
                            child: Row(
                              children: <Widget>[
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(7),
                                  child: SizedBox(
                                    width: 30,
                                    height: 30,
                                    child: bucket.coverId != null
                                        ? _GalleryThumbImage(
                                            assetId: bucket.coverId!,
                                            galleryService: _gallery,
                                            width: 96,
                                            height: 96,
                                            theme: theme,
                                          )
                                        : ColoredBox(
                                            color: theme.surfaceSecondary,
                                            child: Icon(
                                              Icons.photo_library_outlined,
                                              size: 14,
                                              color: theme.textSecondary,
                                            ),
                                          ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    bucket.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: selected
                                          ? theme.accent
                                          : theme.textPrimary,
                                      fontSize: 12.4,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (bucket.count > 0) ...<Widget>[
                                  const SizedBox(width: 6),
                                  Text(
                                    '${bucket.count}',
                                    style: ThemeTypography.numeralStyle(
                                      color: selected
                                          ? theme.accent
                                          : theme.textSecondary,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
    required bool canRead,
    required bool hideBucketDropdown,
  }) {
    final bucket = _currentBucket;
    final bool isTablet = spec.isTabletDevice;
    final bool compactBar = spec.isPhoneLandscape || spec.isCompactHeight;
    final double hPad = isTablet ? spec.horizontalPadding : 12.0;
    return Container(
      decoration: BoxDecoration(
        color: theme.canvasBase,
        border: Border(
          bottom: BorderSide(color: theme.cardBorderColor, width: 0.6),
        ),
      ),
      child: AppResponsiveStage(
        spec: spec,
        horizontalPadding: hPad,
        topPadding: compactBar ? 2 : 6,
        bottomPadding: compactBar ? 2 : 8,
        child: Row(
          children: <Widget>[
          GalleryBackButton(
            key: const Key('local_picker_close_btn'),
            theme: theme,
            enabled: !_importing,
            tooltip: '返回',
            onTap: () {
              if (_importing) return;
              if (ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop();
              }
            },
          ),
          const SizedBox(width: 4),
          Expanded(
            child: canRead
                ? (hideBucketDropdown
                      // 平板横屏已有左侧持久化目录轨时隐藏冗余目录下拉胶囊，改为简洁当前目录标题
                      ? Row(
                          children: <Widget>[
                            Flexible(
                              child: Text(
                                bucket.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: theme.textPrimary,
                                  fontSize: 16.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (bucket.count > 0) ...<Widget>[
                              const SizedBox(width: 8),
                              Text(
                                '${bucket.count} 张',
                                style: ThemeTypography.numeralStyle(
                                  color: theme.textSecondary,
                                  fontSize: 12.5,
                                ),
                              ),
                            ],
                          ],
                        )
                      : Align(
                          alignment: Alignment.centerLeft,
                          child: SpringPressable(
                            key: const Key('local_picker_bucket_dropdown'),
                            onTap: (_loadingBuckets || _importing)
                                ? null
                                : _openBucketDropdownSheet,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: compactBar ? 5 : 7,
                              ),
                              decoration: BoxDecoration(
                                color: theme.paperFrameBg,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                  width: 0.6,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Flexible(
                                    child: Text(
                                      bucket.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.bodyStyle(
                                        color: theme.textPrimary,
                                        fontSize: compactBar ? 13.5 : 14.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (bucket.count > 0) ...<Widget>[
                                    const SizedBox(width: 5),
                                    Text(
                                      '${bucket.count}',
                                      style: ThemeTypography.numeralStyle(
                                        color: theme.textSecondary,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(width: 2),
                                  Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    size: 18,
                                    color: theme.textSecondary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ))
                : Text(
                    '选择照片',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: compactBar ? 15.5 : 16.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
          ),
          const SizedBox(width: 6),
          TextButton(
            key: const Key('local_picker_system_fallback_top_btn'),
            onPressed: _importing ? null : _fallbackToSystemPicker,
            style: TextButton.styleFrom(
              foregroundColor: theme.textSecondary,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '系统选图',
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
        ),
      ),
    );
  }

  Widget _buildTodayScanBanner(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
  }) {
    final bool narrow = spec.width < 360.0;
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: 8,
      child: clampResponsiveTextScale(
        context: context,
        maxScale: 1.2,
        child: Semantics(
          button: true,
          enabled: !_importing,
          label: '扫描今日拍摄，按本机离线智能分类快速选图',
          child: SpringPressable(
            key: const Key('local_picker_today_scan_btn'),
            onTap: _importing ? null : _openTodayCaptureScan,
            borderRadius: 14,
            rippleColor: theme.accent,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: narrow ? 10 : 12,
                vertical: 8,
              ),
              decoration: BoxDecoration(
                color: theme.paperFrameBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.accentSoft,
                    ),
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      size: 14,
                      color: theme.accent,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      narrow ? '扫描今日拍摄' : '扫描今日拍摄 · 离线智能分类选图',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textPrimary,
                        fontSize: 12.4,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 17,
                    color: theme.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDraftRecoveryBar(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
  }) {
    final count = _pendingDraftImport?.photos.length ?? 0;
    final bool compactStrip = spec.isPhoneLandscape || spec.isCompactHeight;
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: compactStrip ? 4 : 8,
      child: Container(
        key: const Key('local_picker_draft_recovery_bar'),
        padding: EdgeInsets.symmetric(
          horizontal: compactStrip ? 10 : 12,
          vertical: compactStrip ? 4.5 : 9,
        ),
      decoration: BoxDecoration(
        color: theme.paperFrameBg,
        borderRadius: BorderRadius.circular(compactStrip ? 10 : 14),
        border: Border.all(color: theme.cardBorderColor, width: 0.6),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.history_rounded,
            size: compactStrip ? 15 : 17,
            color: theme.accent,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              compactStrip
                  ? '有 $count 张待恢复草稿'
                  : '发现上次未完成的 $count 张导入草稿',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textPrimary,
                fontSize: compactStrip ? 11.5 : 12.5,
              ),
            ),
          ),
          const SizedBox(width: 8),
          SpringPressable(
            key: const Key('local_picker_recover_draft_btn'),
            onTap: _importing ? null : _recoverDraftImport,
            borderRadius: 999,
            rippleColor: theme.accent,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compactStrip ? 9 : 11,
                vertical: compactStrip ? 3.5 : 5,
              ),
              decoration: BoxDecoration(
                color: theme.accent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '一键恢复',
                style: ThemeTypography.metaStyle(
                  color: theme.onAccent,
                  fontSize: compactStrip ? 11.2 : 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildLimitedAccessBanner(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
  }) {
    final bool compactStrip = spec.isPhoneLandscape || spec.isCompactHeight;
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: compactStrip ? 4 : 8,
      child: Container(
        key: const Key('local_picker_limited_banner'),
        padding: EdgeInsets.symmetric(
          horizontal: compactStrip ? 10 : 12,
          vertical: compactStrip ? 4 : 8,
        ),
      decoration: BoxDecoration(
        color: theme.surfaceSecondary,
        borderRadius: BorderRadius.circular(compactStrip ? 10 : 12),
        border: Border.all(color: theme.cardBorderColor, width: 0.6),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.photo_library_outlined,
            size: compactStrip ? 14.5 : 16,
            color: theme.textSecondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              compactStrip
                  ? '仅授权访问部分照片'
                  : '当前仅授权访问部分照片，可补充授权以浏览全部分类',
              maxLines: compactStrip ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: compactStrip ? 11.2 : 12,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            key: const Key('local_picker_expand_limited_btn'),
            onPressed: _importing ? null : _requestGalleryPermission,
            style: TextButton.styleFrom(
              foregroundColor: theme.accent,
              padding: EdgeInsets.symmetric(
                horizontal: 8,
                vertical: compactStrip ? 2 : 4,
              ),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '补充授权',
              style: ThemeTypography.metaStyle(
                color: theme.accent,
                fontSize: compactStrip ? 11.5 : 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildFilterRow(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
    bool includeCompactTodayScan = false,
  }) {
    final animatedCount = _assets
        .where((asset) => _effectiveKindFor(asset) != LocalMediaAsset.kindStill)
        .length;
    final importedCount = _assets.where(_isAlreadyImported).length;
    final bool compactStrip = spec.isPhoneLandscape || spec.isCompactHeight;
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: compactStrip ? 5 : 10,
      bottomPadding: compactStrip ? 5 : 8,
      child: Row(
        children: <Widget>[
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  if (includeCompactTodayScan) ...<Widget>[
                    _FilterCapsule(
                      chipKey: const Key('local_picker_today_scan_btn'),
                      label: '扫描今日拍摄',
                      selected: false,
                      theme: theme,
                      onTap: _importing ? null : _openTodayCaptureScan,
                    ),
                    const SizedBox(width: 8),
                  ],
                  _FilterCapsule(
                    chipKey: const Key('local_picker_filter_all'),
                    label: '全部',
                    selected: _filter == _PickerMediaFilter.all,
                    theme: theme,
                    onTap: _importing
                        ? null
                        : () {
                            if (_filter == _PickerMediaFilter.all) return;
                            V3HapticsBridge.trigger('light_tap');
                            setState(() => _filter = _PickerMediaFilter.all);
                          },
                  ),
                  const SizedBox(width: 8),
                  _FilterCapsule(
                    chipKey: const Key('local_picker_filter_animated'),
                    label: animatedCount > 0
                        ? '实况与动图 $animatedCount'
                        : '实况与动图',
                    selected: _filter == _PickerMediaFilter.animatedOnly,
                    theme: theme,
                    onTap: _importing
                        ? null
                        : () {
                            if (_filter == _PickerMediaFilter.animatedOnly) {
                              return;
                            }
                            V3HapticsBridge.trigger('light_tap');
                            setState(
                              () => _filter = _PickerMediaFilter.animatedOnly,
                            );
                          },
                  ),
                  if (importedCount > 0 || _hideImported) ...<Widget>[
                    const SizedBox(width: 8),
                    _FilterCapsule(
                      chipKey: const Key('picker_hide_imported_chip'),
                      label: _hideImported
                          ? '已隐藏已收录 $importedCount'
                          : '隐藏已收录 $importedCount',
                      selected: _hideImported,
                      theme: theme,
                      onTap: _importing
                          ? null
                          : () {
                              V3HapticsBridge.trigger('light_tap');
                              setState(() => _hideImported = !_hideImported);
                            },
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_selectedIds.isNotEmpty) ...<Widget>[
            const SizedBox(width: 6),
            TextButton(
              key: const Key('local_picker_clear_selection_btn'),
              onPressed: _importing
                  ? null
                  : () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(() {
                        _selectedIds.clear();
                        _selectedAssetsById.clear();
                      });
                    },
              style: TextButton.styleFrom(
                foregroundColor: theme.textSecondary,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                '清空已选',
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBodyContent(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
    required bool canRead,
    required bool hasSideBucketRail,
    List<Widget> headerSlivers = const <Widget>[],
  }) {
    Widget wrapWithHeaderSlivers(Widget body) {
      if (headerSlivers.isEmpty) return body;
      return CustomScrollView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          ...headerSlivers,
          SliverFillRemaining(hasScrollBody: false, child: body),
        ],
      );
    }

    if (_checkingPermission) {
      return wrapWithHeaderSlivers(
        Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: theme.accent,
            ),
          ),
        ),
      );
    }

    if (!canRead) {
      return wrapWithHeaderSlivers(_buildPermissionGuide(theme));
    }

    final visible = _visibleAssets;
    if (visible.isEmpty && _loadingPage) {
      return wrapWithHeaderSlivers(
        Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: theme.accent,
            ),
          ),
        ),
      );
    }

    if (visible.isEmpty) {
      if (_hideImported && _assets.isNotEmpty) {
        return wrapWithHeaderSlivers(
          GalleryEmptyState(
            theme: theme,
            illustration: GalleryEmptyIllustration.albumFrame,
            title: '当前目录照片已全部收录',
            subtitle: '已自动隐藏重复项，可随时显示已收录照片。',
            privacyBadgeLabel: '本机挑选 · 不上传原图',
            actionLabel: '显示已收录照片',
            actionKey: const Key('picker_show_imported_empty_btn'),
            onAction: () {
              V3HapticsBridge.trigger('light_tap');
              setState(() => _hideImported = false);
            },
          ),
        );
      }
      return wrapWithHeaderSlivers(
        GalleryEmptyState(
          theme: theme,
          illustration: _filter == _PickerMediaFilter.animatedOnly
              ? GalleryEmptyIllustration.timelineSpark
              : GalleryEmptyIllustration.albumFrame,
          title: _filter == _PickerMediaFilter.animatedOnly
              ? '当前分类暂未发现实况或动图'
              : '这个相册目录里还没有照片',
          privacyBadgeLabel: '本机挑选 · 不上传原图',
          actionLabel: (_filter == _PickerMediaFilter.animatedOnly && _hasMore)
              ? '继续扫描更多照片'
              : null,
          onAction: (_filter == _PickerMediaFilter.animatedOnly && _hasMore)
              ? () => unawaited(_loadNextPage())
              : null,
        ),
      );
    }

    final bool isTablet = spec.isTabletDevice;
    final double gridSpacing = isTablet ? 4.0 : 3.0;
    final double padLeft = hasSideBucketRail
        ? 0.0
        : (isTablet ? spec.horizontalPadding : 4.0);
    final double padRight = isTablet ? spec.horizontalPadding : 4.0;
    final orderedVisibleIds = visible
        .map((asset) => asset.id)
        .toList(growable: false);

    Widget buildGridItem(BuildContext context, int index) {
      if (index >= visible.length) {
        if (!_loadingPage && !_nextPageScheduled) {
          _nextPageScheduled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _nextPageScheduled = false;
            if (mounted && _hasMore && !_loadingPage) {
              unawaited(_loadNextPage());
            }
          });
        }
        return Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              color: theme.accent,
            ),
          ),
        );
      }
      final asset = visible[index];
      final selectedOrder = _selectedIds.indexOf(asset.id);
      final kind = _effectiveKindFor(asset);
      final badge = LocalMediaAsset.badgeLabelForKind(kind);
      final alreadyImported = _isAlreadyImported(asset);

      return GridDragSelectItem(
        controller: _dragSelectController,
        itemKey: asset.id,
        index: index,
        child: _MediaGridTile(
          key: ValueKey<String>('local_picker_tile_${asset.id}'),
          asset: asset,
          galleryService: _gallery,
          theme: theme,
          selectedOrder: selectedOrder >= 0 ? selectedOrder + 1 : null,
          badgeLabel: badge,
          isAlreadyImported: alreadyImported,
          onTap: _importing ? null : () => _toggleSelect(asset),
          onLongPress: _importing
              ? null
              : () => unawaited(_openQuickPreview(asset)),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final double availW = math.max(
          160.0,
          constraints.maxWidth - padLeft - padRight,
        );
        final int computedCols = spec.gridColumnsForWidth(
          availW,
          targetTileWidth: isTablet ? 156.0 : 144.0,
          minCols: 3,
          maxCols: isTablet ? 7 : 6,
        );
        // 840x600 带左侧栏等紧凑宽屏下，确保每格宽 >= 116dp 杜绝角标重叠碰撞
        final int maxSafeCols = hasSideBucketRail
            ? math.max(3, (availW / 116.0).floor())
            : (isTablet ? 7 : 6);
        final int crossAxisCount = math.min(computedCols, maxSafeCols);
        final int totalItemCount = visible.length + (_hasMore ? 1 : 0);

        return GridDragSelectRegion(
          controller: _dragSelectController,
          enabled: !_importing,
          orderedItemKeys: orderedVisibleIds,
          isSelected: (id) => _selectedAssetsById.containsKey(id),
          onApplySelection: _applyDragSelection,
          scrollController: _scrollController,
          child: KeyedSubtree(
            key: const Key('local_picker_media_grid'),
            child: headerSlivers.isNotEmpty
                ? CustomScrollView(
                    key: const PageStorageKey<String>(
                      'local_picker_media_grid_scroll',
                    ),
                    controller: _scrollController,
                    physics: LockableBouncingScrollPhysics(
                      lockedListenable:
                          _dragSelectController.isDraggingListenable,
                    ),
                    scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
                    slivers: <Widget>[
                      ...headerSlivers,
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          padLeft,
                          isTablet ? 4 : 2,
                          padRight,
                          16,
                        ),
                        sliver: SliverGrid(
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: crossAxisCount,
                                mainAxisSpacing: gridSpacing,
                                crossAxisSpacing: gridSpacing,
                              ),
                          delegate: SliverChildBuilderDelegate(
                            buildGridItem,
                            childCount: totalItemCount,
                          ),
                        ),
                      ),
                    ],
                  )
                : GridView.builder(
                    key: const PageStorageKey<String>(
                      'local_picker_media_grid_scroll',
                    ),
                    controller: _scrollController,
                    physics: LockableBouncingScrollPhysics(
                      lockedListenable:
                          _dragSelectController.isDraggingListenable,
                    ),
                    scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
                    padding: EdgeInsets.fromLTRB(
                      padLeft,
                      isTablet ? 4 : 2,
                      padRight,
                      16,
                    ),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      mainAxisSpacing: gridSpacing,
                      crossAxisSpacing: gridSpacing,
                    ),
                    itemCount: totalItemCount,
                    itemBuilder: buildGridItem,
                  ),
          ),
        );
      },
    );
  }

  Widget _buildPermissionGuide(AdaptivePhotoTheme theme) {
    final isPermanent =
        _permissionStatus == LocalGalleryPermissionStatus.permanentlyDenied;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: OpticalSurfaceCard(
          key: const Key('local_picker_permission_guide'),
          theme: theme,
          borderRadius: 22,
          elevation: 0.7,
          color: theme.paperFrameBg,
          padding: const EdgeInsets.all(22),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: theme.surfaceSecondary,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.collections_outlined,
                  size: 24,
                  color: theme.accent,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '需要相册读取权限以展示手机全部分类',
                textAlign: TextAlign.center,
                style: ThemeTypography.sectionHeadingStyle(
                  color: theme.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isPermanent
                    ? '你已关闭相册读取权限。可前往系统设置开启，或直接使用系统照片选择器继续导入。'
                    : '授权后可浏览相机、自建相册、微信等全部本地目录，并实时识别实况与动图；照片 100% 本地处理，不联网上传。',
                textAlign: TextAlign.center,
                style: ThemeTypography.bodyStyle(
                  color: theme.textSecondary,
                  fontSize: 13,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: SpringPressable(
                  key: const Key('local_picker_grant_permission_btn'),
                  onTap: _requestGalleryPermission,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    decoration: BoxDecoration(
                      color: theme.controlActiveBg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      isPermanent ? '前往系统设置开启' : '授予相册权限',
                      style: ThemeTypography.bodyStyle(
                        color: theme.controlActiveFg,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: SpringPressable(
                  key: const Key('local_picker_system_fallback_btn'),
                  onTap: _fallbackToSystemPicker,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    decoration: BoxDecoration(
                      color: theme.surfaceSecondary,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '改用系统照片选择器（兜底）',
                      style: ThemeTypography.bodyStyle(
                        color: theme.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
  }) {
    final targetAlbum = _resolvedTargetAlbum;
    final selectedCount = _selectedIds.length;
    final canImport = selectedCount > 0 && !_importing;
    final bool isTablet = spec.isTabletDevice;
    final bool compactBar = spec.isPhoneLandscape || spec.isCompactHeight;
    final double hPad = isTablet ? spec.horizontalPadding : 12.0;

    return Container(
      key: const Key('local_picker_bottom_bar'),
      decoration: BoxDecoration(
        color: theme.paperFrameBg,
        border: Border(
          top: BorderSide(color: theme.cardBorderColor, width: 0.6),
        ),
      ),
      child: AppResponsiveStage(
        spec: spec,
        horizontalPadding: hPad,
        topPadding: compactBar ? 6 : 10,
        bottomPadding: compactBar ? 6 : 12,
        child: Row(
        children: <Widget>[
          Expanded(
            child: Semantics(
              button: true,
              enabled: !widget.lockTargetAlbum && !_importing,
              excludeSemantics: true,
              label: targetAlbum != null
                  ? '选择目标相册，当前 ${targetAlbum.title}'
                  : '选择目标相册，新建相册',
              child: Opacity(
                opacity: _importing ? 0.5 : 1.0,
                child: SpringPressable(
                  key: const Key('local_picker_target_album_pill'),
                  onTap: (widget.lockTargetAlbum || _importing)
                      ? null
                      : _openTargetAlbumSheet,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: compactBar ? 6.5 : 9,
                    ),
                    decoration: BoxDecoration(
                      color: theme.surfaceSecondary,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          widget.lockTargetAlbum
                              ? Icons.photo_album_outlined
                              : Icons.folder_open_rounded,
                          size: 15.5,
                          color: theme.accent,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            targetAlbum != null
                                ? '收录至：${targetAlbum.title}'
                                : '收录至：新建相册',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.metaStyle(
                              color: theme.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (!widget.lockTargetAlbum) ...<Widget>[
                          const SizedBox(width: 2),
                          Icon(
                            Icons.unfold_more_rounded,
                            size: 15,
                            color: theme.textSecondary,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Semantics(
            button: true,
            enabled: canImport,
            excludeSemantics: true,
            label: '导入已选 $selectedCount 张照片',
            child: SpringPressable(
              key: const Key('local_picker_import_btn'),
              onTap: canImport ? _confirmImportSelected : null,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: AnimatedContainer(
                duration: theme.pack.effectiveSwitchDuration(context),
                padding: EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: compactBar ? 7.5 : 10,
                ),
                decoration: BoxDecoration(
                  color: canImport ? theme.accent : theme.surfaceSecondary,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  selectedCount > 0 ? '导入 $selectedCount' : '导入 0',
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.numeralStyle(
                    color: canImport
                        ? theme.onAccent
                        : theme.textSecondary.withValues(alpha: 0.65),
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildImportingOverlay(AdaptivePhotoTheme theme) {
    final progress = _importProgress;
    final label = progress != null && progress.total > 0
        ? '正在原图收录 ${progress.processed} / ${progress.total}…'
        : '正在安全收录原图…';
    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0x66171615),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 16,
                ),
                decoration: BoxDecoration(
                  color: theme.paperFrameBg,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: theme.cardBorderColor, width: 0.6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.accent,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FilterCapsule extends StatelessWidget {
  const _FilterCapsule({
    required this.chipKey,
    required this.label,
    required this.selected,
    required this.theme,
    required this.onTap,
  });

  final Key chipKey;
  final String label;
  final bool selected;
  final AdaptivePhotoTheme theme;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      excludeSemantics: true,
      label: label,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.48,
        child: SpringPressable(
          key: chipKey,
          onTap: onTap,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: AnimatedContainer(
            duration: theme.pack.effectiveSwitchDuration(context),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6.5),
            decoration: BoxDecoration(
              color: selected ? theme.controlActiveBg : theme.paperFrameBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected ? theme.controlActiveBg : theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: ThemeTypography.metaStyle(
                color: selected ? theme.controlActiveFg : theme.textPrimary,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MediaGridTile extends StatelessWidget {
  const _MediaGridTile({
    super.key,
    required this.asset,
    required this.galleryService,
    required this.theme,
    required this.selectedOrder,
    required this.badgeLabel,
    required this.isAlreadyImported,
    required this.onTap,
    required this.onLongPress,
  });

  final LocalMediaAsset asset;
  final LocalMediaGalleryService galleryService;
  final AdaptivePhotoTheme theme;
  final int? selectedOrder;
  final String? badgeLabel;
  final bool isAlreadyImported;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final isSelected = selectedOrder != null;
    final String semanticTitle = asset.displayName.isNotEmpty
        ? asset.displayName
        : '本地照片';
    return Semantics(
      button: true,
      selected: isSelected,
      label:
          '$semanticTitle${isAlreadyImported ? '，已收录' : ''}${isSelected ? '，已选第 $selectedOrder 张' : ''}',
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          decoration: BoxDecoration(
            color: theme.surfaceSecondary,
            borderRadius: BorderRadius.circular(4),
            border: isSelected
                ? Border.all(color: theme.accent, width: 2.0)
                : null,
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              _GalleryThumbImage(
                assetId: asset.id,
                galleryService: galleryService,
                width: 280,
                height: 280,
                theme: theme,
              ),
              if (isSelected)
                ColoredBox(color: theme.accent.withValues(alpha: 0.14)),
              if (isAlreadyImported)
                Positioned(
                  left: 5,
                  top: 5,
                  child: Container(
                    key: ValueKey<String>('picker_imported_badge_${asset.id}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5.5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xA6171615),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: const Color(0x33FFFFFF),
                        width: 0.5,
                      ),
                    ),
                    child: Text(
                      '已收录',
                      maxLines: 1,
                      softWrap: false,
                      style: ThemeTypography.metaStyle(
                        color: const Color(0xFFFAF8F5),
                        fontSize: 9.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isSelected
                        ? theme.accent
                        : const Color(0x52171615),
                    border: Border.all(
                      color: isSelected
                          ? theme.onAccent.withValues(alpha: 0.9)
                          : const Color(0xD8FFFFFF),
                      width: 1.2,
                    ),
                  ),
                  child: isSelected
                      ? Text(
                          '$selectedOrder',
                          style: ThemeTypography.numeralStyle(
                            color: theme.onAccent,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        )
                      : null,
                ),
              ),
              if (badgeLabel != null)
                Positioned(
                  right: 5,
                  bottom: 5,
                  child: _MediaKindBadge(
                    key: ValueKey<String>('local_picker_badge_${asset.id}'),
                    label: badgeLabel!,
                    theme: theme,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MediaKindBadge extends StatelessWidget {
  const _MediaKindBadge({
    super.key,
    required this.label,
    required this.theme,
  });

  final String label;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xB8171615),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: const Color(0x38FFFFFF),
          width: 0.6,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        style: ThemeTypography.numeralStyle(
          color: const Color(0xFFFAF8F5),
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _GalleryThumbImage extends StatefulWidget {
  const _GalleryThumbImage({
    required this.assetId,
    required this.galleryService,
    required this.width,
    required this.height,
    required this.theme,
    this.fit = BoxFit.cover,
  });

  final String assetId;
  final LocalMediaGalleryService galleryService;
  final int width;
  final int height;
  final AdaptivePhotoTheme theme;
  final BoxFit fit;

  @override
  State<_GalleryThumbImage> createState() => _GalleryThumbImageState();
}

class _GalleryThumbImageState extends State<_GalleryThumbImage> {
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _future = widget.galleryService.loadThumbnail(
      widget.assetId,
      width: widget.width,
      height: widget.height,
    );
  }

  @override
  void didUpdateWidget(covariant _GalleryThumbImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetId != widget.assetId ||
        oldWidget.width != widget.width ||
        oldWidget.height != widget.height) {
      _future = widget.galleryService.loadThumbnail(
        widget.assetId,
        width: widget.width,
        height: widget.height,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes != null && bytes.isNotEmpty) {
          return Image.memory(
            bytes,
            fit: widget.fit,
            cacheWidth: widget.width,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _placeholder(),
          );
        }
        return _placeholder();
      },
    );
  }

  Widget _placeholder() {
    return ColoredBox(
      color: widget.theme.surfaceSecondary,
      child: Center(
        child: Icon(
          Icons.image_outlined,
          size: 20,
          color: widget.theme.textSecondary.withValues(alpha: 0.35),
        ),
      ),
    );
  }
}

class _BucketPickerSheet extends StatefulWidget {
  const _BucketPickerSheet({
    required this.theme,
    required this.buckets,
    required this.selectedBucketId,
    required this.galleryService,
  });

  final AdaptivePhotoTheme theme;
  final List<LocalMediaBucket> buckets;
  final String selectedBucketId;
  final LocalMediaGalleryService galleryService;

  @override
  State<_BucketPickerSheet> createState() => _BucketPickerSheetState();
}

class _BucketPickerSheetState extends State<_BucketPickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<LocalMediaBucket> get _filteredBuckets {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.buckets;
    return widget.buckets
        .where((b) => b.name.toLowerCase().contains(q))
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final filtered = _filteredBuckets;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );

    final Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: TextField(
            key: const Key('local_picker_bucket_search_input'),
            controller: _searchCtrl,
            onChanged: (value) => setState(() => _query = value),
            style: ThemeTypography.bodyStyle(
              color: theme.textPrimary,
              fontSize: 14,
            ),
            cursorColor: theme.accent,
            decoration: InputDecoration(
              hintText: '搜索手机相册分类（如 相机、微信、截屏）',
              hintStyle: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 13,
              ),
              prefixIcon: Icon(
                Icons.search_rounded,
                size: 18,
                color: theme.textSecondary,
              ),
              filled: true,
              fillColor: theme.surfaceSecondary,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(
                  color: theme.accent.withValues(alpha: 0.55),
                  width: 1.0,
                ),
              ),
            ),
          ),
        ),
        Flexible(
          child: filtered.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Text(
                    '没有找到匹配的相册分类',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                )
              : BoundedLazyList(
                  itemCount: filtered.length,
                  estimatedItemExtent: 65,
                  verticalPadding: 18,
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 0.6,
                      thickness: 0.6,
                      color: theme.dividerColor,
                    ),
                    itemBuilder: (context, index) {
                      final bucket = filtered[index];
                      final selected = bucket.id == widget.selectedBucketId;
                      return InkWell(
                        key: ValueKey<String>(
                          'local_picker_bucket_item_${bucket.id}',
                        ),
                        onTap: () {
                          if (ModalRoute.of(context)?.isCurrent == true) {
                            Navigator.of(context).pop(bucket);
                          }
                        },
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Row(
                            children: <Widget>[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: SizedBox(
                                  width: 44,
                                  height: 44,
                                  child: bucket.coverId != null
                                      ? _GalleryThumbImage(
                                          assetId: bucket.coverId!,
                                          galleryService: widget.galleryService,
                                          width: 140,
                                          height: 140,
                                          theme: theme,
                                        )
                                      : ColoredBox(
                                          color: theme.surfaceSecondary,
                                          child: Icon(
                                            Icons.photo_library_outlined,
                                            size: 18,
                                            color: theme.textSecondary,
                                          ),
                                        ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  bucket.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.bodyStyle(
                                    color: theme.textPrimary,
                                    fontSize: 14.5,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${bucket.count}',
                                style: ThemeTypography.numeralStyle(
                                  color: theme.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                              if (selected) ...<Widget>[
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.check_rounded,
                                  size: 18,
                                  color: theme.accent,
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );

    if (isDesktopModal) {
      return content;
    }
    return KeyboardAwareSheetWrapper(
      theme: theme,
      child: content,
    );
  }
}

class _TargetAlbumPickerSheet extends StatelessWidget {
  const _TargetAlbumPickerSheet({
    required this.theme,
    required this.libraryStore,
    required this.selectedAlbumId,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final String? selectedAlbumId;

  @override
  Widget build(BuildContext context) {
    final albums = libraryStore.albums;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 14, 10),
          child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '选择收录目标相册',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  SpringPressable(
                    key: const Key('local_picker_create_album_btn'),
                    onTap: () {
                      if (ModalRoute.of(context)?.isCurrent == true) {
                        Navigator.of(context).pop('__create_new__');
                      }
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: theme.surfaceSecondary,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '+ 新建相册',
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 0.6, thickness: 0.6, color: theme.dividerColor),
            Flexible(
              child: albums.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '还没有相册，点击右上角「+ 新建相册」或直接导入将自动创建。',
                        textAlign: TextAlign.center,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    )
                  : BoundedLazyList(
                      itemCount: albums.length,
                      estimatedItemExtent: 48,
                      verticalPadding: 22,
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
                        itemCount: albums.length,
                        separatorBuilder: (_, _) => Divider(
                          height: 0.6,
                          thickness: 0.6,
                          color: theme.dividerColor,
                        ),
                        itemBuilder: (context, index) {
                        final album = albums[index];
                        final selected = album.albumId == selectedAlbumId;
                        return InkWell(
                          key: ValueKey<String>(
                            'local_picker_album_opt_${album.albumId}',
                          ),
                          onTap: () {
                            if (ModalRoute.of(context)?.isCurrent == true) {
                              Navigator.of(context).pop(album.albumId);
                            }
                          },
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Row(
                              children: <Widget>[
                                Icon(
                                  Icons.photo_album_outlined,
                                  size: 18,
                                  color: selected
                                      ? theme.accent
                                      : theme.textSecondary,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    album.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.bodyStyle(
                                      color: theme.textPrimary,
                                      fontSize: 14.5,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${album.photos.length} 张',
                                  style: ThemeTypography.numeralStyle(
                                    color: theme.textSecondary,
                                    fontSize: 12.5,
                                  ),
                                ),
                                if (selected) ...<Widget>[
                                  const SizedBox(width: 8),
                                  Icon(
                                    Icons.check_rounded,
                                    size: 18,
                                    color: theme.accent,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    ),
            ),
          ],
    );
  }
}
