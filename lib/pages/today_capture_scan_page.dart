import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/vision_cluster_model.dart';
import '../services/album_library_store.dart';
import '../services/local_media_gallery_service.dart';
import '../services/media_import_service.dart';
import '../services/offline_vision_service.dart';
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
import '../widgets/triage_deck_controls.dart';

/// 「扫描今日拍摄」智能分类选图导入返回结果（携带端侧预计算 AI 标签，入库零重复推理）。
@immutable
class TodayCaptureImportResult {
  const TodayCaptureImportResult({
    required this.records,
    required this.targetAlbumId,
    this.visionBySourceUri =
        const <String, ({List<String> autoTags, int faceCount})>{},
    this.visionByRecordIndex =
        const <int, ({List<String> autoTags, int faceCount})>{},
  });

  final List<ImportedPhotoRecord> records;
  final String targetAlbumId;
  final Map<String, ({List<String> autoTags, int faceCount})> visionBySourceUri;
  final Map<int, ({List<String> autoTags, int faceCount})> visionByRecordIndex;

  /// AlbumCrudHelper keeps the first record per path and skips existing items.
  Map<String, int> firstRecordIndexByPath() {
    final indices = <String, int>{};
    for (var i = 0; i < records.length; i++) {
      indices.putIfAbsent(records[i].path, () => i);
    }
    return indices;
  }
}

/// 打开「扫描今日拍摄 & AI 智能分类选图」阳光桌面极净页面。
Future<TodayCaptureImportResult?> openTodayCaptureScanPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  String? initialAlbumId,
  LocalMediaGalleryService? galleryService,
  OfflineVisionService? visionService,
}) {
  return Navigator.of(context).push<TodayCaptureImportResult>(
    GalleryPageRoute<TodayCaptureImportResult>(
      builder: (_) => TodayCaptureScanPage(
        theme: theme,
        libraryStore: libraryStore,
        initialAlbumId: initialAlbumId,
        galleryService: galleryService,
        visionService: visionService,
      ),
    ),
  );
}

enum _ScanRangeMode { today, recent3Days }

class TodayCaptureScanPage extends StatefulWidget {
  const TodayCaptureScanPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    this.initialAlbumId,
    this.galleryService,
    this.visionService,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final String? initialAlbumId;
  final LocalMediaGalleryService? galleryService;
  final OfflineVisionService? visionService;

  @override
  State<TodayCaptureScanPage> createState() => _TodayCaptureScanPageState();
}

class _TodayCaptureScanPageState extends State<TodayCaptureScanPage>
    with WidgetsBindingObserver {
  static const String _filterAll = '__all__';
  static const String _filterOther = '__other__';
  static const int _visionBatchSize = 6;
  static const int _probeBatchSize = 24;

  late final LocalMediaGalleryService _gallery;
  late final OfflineVisionService _vision;
  final GridDragSelectController _dragSelectController =
      GridDragSelectController();
  final ScrollController _gridScrollController = ScrollController();

  LocalGalleryPermissionStatus? _permissionStatus;
  bool _checkingPermission = true;
  bool _awaitingSettings = false;
  bool _loadingRange = false;
  bool _scanningVision = false;
  bool _visionSupported = true;
  bool _importing = false;

  _ScanRangeMode _rangeMode = _ScanRangeMode.today;
  bool _hideScreenshots = true;
  String _activeCategoryKey = _filterAll;

  int _scanEpoch = 0;
  int _visionProcessed = 0;

  List<LocalMediaAsset> _assets = const <LocalMediaAsset>[];
  final Map<String, String> _probedKinds = <String, String>{};
  final Map<String, ({List<String> autoTags, int faceCount})> _visionByAssetId =
      <String, ({List<String> autoTags, int faceCount})>{};
  final Set<String> _analyzedAssetIds = <String>{};

  final List<String> _selectedIds = <String>[];
  final Map<String, LocalMediaAsset> _selectedAssetsById =
      <String, LocalMediaAsset>{};
  final List<List<String>> _selectionUndoStack = <List<String>>[];
  bool _dragUndoSnapshotCaptured = false;

  void _onDragSelectChanged() {
    if (!_dragSelectController.isDragging) {
      _dragUndoSnapshotCaptured = false;
    }
  }

  void _pushSelectionSnapshot() {
    if (_selectionUndoStack.length >= 24) {
      _selectionUndoStack.removeAt(0);
    }
    _selectionUndoStack.add(List<String>.of(_selectedIds));
  }

  void _undoLastSelection() {
    if (_importing || _selectionUndoStack.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    final List<String> prevIds = _selectionUndoStack.removeLast();
    final Map<String, LocalMediaAsset> byId = <String, LocalMediaAsset>{
      for (final LocalMediaAsset asset in _assets) asset.id: asset,
    };
    setState(() {
      _selectedIds
        ..clear()
        ..addAll(prevIds.where(byId.containsKey));
      _selectedAssetsById
        ..clear()
        ..addEntries(
          _selectedIds
              .map((id) => byId[id])
              .whereType<LocalMediaAsset>()
              .map((a) => MapEntry<String, LocalMediaAsset>(a.id, a)),
        );
    });
  }

  String? _targetAlbumId;
  MediaImportProgress? _importProgress;
  StreamSubscription<MediaImportProgress>? _progressSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _dragSelectController.addListener(_onDragSelectChanged);
    _gallery = widget.galleryService ?? LocalMediaGalleryService.instance;
    _vision = widget.visionService ?? OfflineVisionService.instance;
    _targetAlbumId = _resolveInitialAlbumId();
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scanEpoch++;
    _progressSub?.cancel();
    _dragSelectController.removeListener(_onDragSelectChanged);
    _dragSelectController.dispose();
    _gridScrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _awaitingSettings) {
      _awaitingSettings = false;
      unawaited(_bootstrap());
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

  String _ensureTargetAlbumId() {
    final resolved = _resolvedTargetAlbum;
    if (resolved != null) return resolved.albumId;
    final created = widget.libraryStore.createAlbum(title: '美好时光');
    _targetAlbumId = created.albumId;
    return created.albumId;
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
      await _scanCurrentRange();
    }
  }

  Future<void> _requestPermissionOrSettings() async {
    V3HapticsBridge.trigger('light_tap');
    if (_permissionStatus == LocalGalleryPermissionStatus.permanentlyDenied) {
      _awaitingSettings = true;
      final opened = await _gallery.openAppSettings();
      if (opened || !mounted) return;
      _awaitingSettings = false;
    }
    setState(() => _checkingPermission = true);
    final status = await _gallery.requestPermission();
    if (!mounted) return;
    setState(() {
      _permissionStatus = status;
      _checkingPermission = false;
    });
    if (status.canReadMedia) {
      await _scanCurrentRange();
    }
  }

  (int startMs, int endMs) _computeRangeMillis() {
    final now = DateTime.now();
    final startOfToday = DateTime(now.year, now.month, now.day);
    final start = _rangeMode == _ScanRangeMode.today
        ? startOfToday
        : startOfToday.subtract(const Duration(days: 2));
    return (start.millisecondsSinceEpoch, now.millisecondsSinceEpoch);
  }

  Future<void> _scanCurrentRange() async {
    final epoch = ++_scanEpoch;
    final (startMs, endMs) = _computeRangeMillis();
    setState(() {
      _loadingRange = true;
      _scanningVision = false;
      _visionProcessed = 0;
      _activeCategoryKey = _filterAll;
      _assets = const <LocalMediaAsset>[];
      _visionByAssetId.clear();
      _analyzedAssetIds.clear();
      _selectedIds.clear();
      _selectedAssetsById.clear();
      _selectionUndoStack.clear();
    });

    final result = await _gallery.listMediaInRange(
      startMs: startMs,
      endMs: endMs,
      includeScreenshots: !_hideScreenshots,
      limit: 200,
    );
    if (!mounted || epoch != _scanEpoch) return;

    final filtered = _hideScreenshots
        ? result.items.where((e) => !e.isScreenshot).toList(growable: false)
        : result.items;

    setState(() {
      _assets = List<LocalMediaAsset>.unmodifiable(filtered);
      _loadingRange = false;
    });

    if (filtered.isEmpty) return;

    unawaited(_probeAnimatedInBackground(filtered, epoch));
    unawaited(_runOfflineVisionClassification(filtered, epoch));
  }

  Future<void> _probeAnimatedInBackground(
    List<LocalMediaAsset> items,
    int epoch,
  ) async {
    final ids = items.map((e) => e.id).toList(growable: false);
    for (var start = 0; start < ids.length; start += _probeBatchSize) {
      if (!mounted || epoch != _scanEpoch) return;
      final end = (start + _probeBatchSize).clamp(0, ids.length);
      final kinds = await _gallery.probeAnimatedBatch(ids.sublist(start, end));
      if (!mounted || epoch != _scanEpoch) return;
      if (kinds.isNotEmpty) {
        var changed = false;
        for (final entry in kinds.entries) {
          if (_probedKinds[entry.key] != entry.value) {
            _probedKinds[entry.key] = entry.value;
            changed = true;
          }
        }
        if (changed) setState(() {});
      }
    }
  }

  Future<void> _runOfflineVisionClassification(
    List<LocalMediaAsset> items,
    int epoch,
  ) async {
    setState(() {
      _scanningVision = true;
      _visionProcessed = 0;
    });

    try {
      for (var start = 0; start < items.length; start += _visionBatchSize) {
        if (!mounted || epoch != _scanEpoch) return;
        final end = (start + _visionBatchSize).clamp(0, items.length);
        final chunk = items.sublist(start, end);
        final batch = chunk
            .map(
              (asset) => (
                photoId: asset.id,
                path: asset.uri,
                isAnimated: _effectiveKindFor(asset) != LocalMediaAsset.kindStill,
              ),
            )
            .toList(growable: false);

        final response = await _vision.analyzeMediaItems(batch);
        if (!mounted || epoch != _scanEpoch) return;

        if (!response.supported) {
          setState(() {
            _visionSupported = false;
            _scanningVision = false;
          });
          return;
        }

        for (final item in response.results) {
          if (item.skipped) continue;
          _analyzedAssetIds.add(item.photoId);
          _visionByAssetId[item.photoId] = (
            autoTags: item.autoTags,
            faceCount: item.faceCount,
          );
        }
        for (final asset in chunk) {
          _analyzedAssetIds.add(asset.id);
        }

        setState(() {
          _visionProcessed = end;
        });
      }
    } finally {
      if (mounted && epoch == _scanEpoch) {
        setState(() => _scanningVision = false);
      }
    }
  }

  void _cancelVisionScan() {
    V3HapticsBridge.trigger('light_tap');
    _scanEpoch++;
    setState(() => _scanningVision = false);
  }

  String _effectiveKindFor(LocalMediaAsset asset) =>
      _probedKinds[asset.id] ?? asset.quickMediaKind;

  bool _isAlreadyImported(LocalMediaAsset asset) {
    final entries = widget.libraryStore.orderedPhotoEntries;
    if (entries.isEmpty) return false;
    final takenMs = asset.dateTakenMs;
    final sizeBytes = asset.sizeBytes;
    for (final entry in entries) {
      final photo = entry.photo;
      if (sizeBytes > 0 &&
          photo.fileSizeBytes != null &&
          photo.fileSizeBytes == sizeBytes &&
          takenMs != null &&
          photo.takenAtMs != null &&
          (photo.takenAtMs! - takenMs).abs() <= 2000) {
        return true;
      }
    }
    return false;
  }

  bool _assetMatchesCategory(LocalMediaAsset asset, String key) {
    if (key == _filterAll) return true;
    final meta = _visionByAssetId[asset.id];
    if (key == _filterOther) {
      if (!_analyzedAssetIds.contains(asset.id)) return false;
      if (meta == null) return true;
      return meta.autoTags.isEmpty && meta.faceCount < 2;
    }
    if (meta == null) return false;
    if (key == VisionCategory.couple.storageKey) {
      return meta.faceCount >= 2 ||
          meta.autoTags.contains(VisionCategory.couple.storageKey);
    }
    return meta.autoTags.contains(key);
  }

  List<LocalMediaAsset> get _visibleAssets {
    if (_activeCategoryKey == _filterAll) return _assets;
    return _assets
        .where((asset) => _assetMatchesCategory(asset, _activeCategoryKey))
        .toList(growable: false);
  }

  List<({String key, String label, int count})> _buildCategoryTabs() {
    final tabs = <({String key, String label, int count})>[
      (
        key: _filterAll,
        label: _rangeMode == _ScanRangeMode.today ? '全部今日' : '全部近3天',
        count: _assets.length,
      ),
    ];
    for (final cat in VisionCategory.values) {
      final count = _assets
          .where((asset) => _assetMatchesCategory(asset, cat.storageKey))
          .length;
      if (count > 0) {
        tabs.add((key: cat.storageKey, label: cat.label, count: count));
      }
    }
    final otherCount = _assets
        .where((asset) => _assetMatchesCategory(asset, _filterOther))
        .length;
    if (otherCount > 0) {
      tabs.add((key: _filterOther, label: '其他瞬间', count: otherCount));
    }
    return tabs;
  }

  void _toggleSelect(LocalMediaAsset asset) {
    if (_dragSelectController.shouldSuppressTap) return;
    final idx = _selectedIds.indexOf(asset.id);
    if (idx >= 0) {
      V3HapticsBridge.trigger('light_tap');
      _pushSelectionSnapshot();
      setState(() {
        _selectedIds.removeAt(idx);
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
    _pushSelectionSnapshot();
    setState(() {
      _selectedIds.add(asset.id);
      _selectedAssetsById[asset.id] = asset;
    });
  }

  void _applyDragSelection(String assetId, bool targetSelected) {
    final idx = _selectedIds.indexOf(assetId);
    if (targetSelected) {
      if (idx >= 0) return;
      if (_selectedIds.length >= MediaImportService.maxImportBatchSize) return;
      final asset = _assets.where((e) => e.id == assetId).firstOrNull;
      if (asset == null) return;
      if (!_dragUndoSnapshotCaptured) {
        _pushSelectionSnapshot();
        if (_dragSelectController.isDragging) {
          _dragUndoSnapshotCaptured = true;
        }
      }
      setState(() {
        _selectedIds.add(assetId);
        _selectedAssetsById[assetId] = asset;
      });
    } else if (idx >= 0) {
      if (!_dragUndoSnapshotCaptured) {
        _pushSelectionSnapshot();
        if (_dragSelectController.isDragging) {
          _dragUndoSnapshotCaptured = true;
        }
      }
      setState(() {
        _selectedIds.removeAt(idx);
        _selectedAssetsById.remove(assetId);
      });
    }
  }

  void _toggleSelectAllVisible() {
    final visible = _visibleAssets;
    if (visible.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    _pushSelectionSnapshot();
    final allSelected = visible.every(
      (asset) => _selectedAssetsById.containsKey(asset.id),
    );
    setState(() {
      if (allSelected) {
        for (final asset in visible) {
          _selectedIds.remove(asset.id);
          _selectedAssetsById.remove(asset.id);
        }
      } else {
        for (final asset in visible) {
          if (_selectedAssetsById.containsKey(asset.id)) continue;
          if (_selectedIds.length >= MediaImportService.maxImportBatchSize) {
            break;
          }
          _selectedIds.add(asset.id);
          _selectedAssetsById[asset.id] = asset;
        }
      }
    });
  }

  Future<void> _openTargetAlbumSheet() async {
    if (_importing) return;
    V3HapticsBridge.trigger('light_tap');
    final albums = widget.libraryStore.albums;
    final pack = widget.theme.pack;
    bool popped = false;
    final chosenId = await showGalleryModalSheet<String>(
      context: context,
      theme: widget.theme,
      sheetKey: const Key('today_scan_target_album_sheet'),
      title: '选择收录目标相册',
      trailing: Builder(
        builder: (modalCtx) => SpringPressable(
          key: const Key('today_scan_create_album_btn'),
          onTap: () {
            if (popped) return;
            if (ModalRoute.of(modalCtx)?.isCurrent == true) {
              popped = true;
              Navigator.of(modalCtx).pop('__create__');
            }
          },
          borderRadius: 999,
          rippleColor: pack.accent,
          child: Container(
            constraints: const BoxConstraints(minHeight: 36),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: pack.surfaceSecondary,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '+ 新建相册',
              style: ThemeTypography.metaStyle(
                color: pack.accent,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
      maxHeightFactor: 0.65,
      contentPadding: EdgeInsets.zero,
      builder: (sheetCtx) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Divider(height: 0.6, thickness: 0.6, color: pack.cardBorder),
            Flexible(
              child: BoundedLazyList(
                itemCount: albums.length,
                estimatedItemExtent: 48,
                verticalPadding: 22,
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
                  itemCount: albums.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 0.6,
                    thickness: 0.6,
                    color: pack.cardBorder,
                  ),
                  itemBuilder: (context, index) {
                    final album = albums[index];
                    final selected =
                        album.albumId == _resolvedTargetAlbum?.albumId;
                    return InkWell(
                      onTap: () {
                        if (popped) return;
                        if (ModalRoute.of(sheetCtx)?.isCurrent == true) {
                          popped = true;
                          Navigator.of(sheetCtx).pop(album.albumId);
                        }
                      },
                      borderRadius: BorderRadius.circular(12),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                album.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  color: pack.textPrimary,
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
                                color: pack.textSecondary,
                                fontSize: 12.5,
                              ),
                            ),
                            if (selected) ...<Widget>[
                              const SizedBox(width: 8),
                              Icon(
                                Icons.check_rounded,
                                size: 18,
                                color: pack.accent,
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
      },
    );
    if (!mounted || chosenId == null) return;
    if (chosenId == '__create__') {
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

  Future<void> _fallbackToSystemPicker() async {
    if (_importing) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() => _importing = true);
    try {
      final result = await MediaImportService.instance.pickPhotosDetailed(
        spaceSaver: widget.libraryStore.spaceSaverEnabled,
      );
      if (!mounted) return;
      final message = formatImportStatusMessage(result);
      if (message != null) {
        GlassToast.show(context, message, theme: widget.theme);
      }
      if (result.photos.isEmpty) return;
      final albumId = _ensureTargetAlbumId();
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(
          TodayCaptureImportResult(
            records: result.photos,
            targetAlbumId: albumId,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _confirmImport() async {
    if (_importing || _selectedIds.isEmpty) return;
    V3HapticsBridge.trigger('glass_switch');
    final orderedSelectedAssets = _selectedIds
        .map((id) => _selectedAssetsById[id])
        .whereType<LocalMediaAsset>()
        .where((asset) => asset.uri.trim().isNotEmpty)
        .toList(growable: false);
    if (orderedSelectedAssets.isEmpty) return;

    final uris = orderedSelectedAssets
        .map((asset) => asset.uri)
        .toList(growable: false);

    setState(() {
      _importing = true;
      _importProgress = null;
    });
    _progressSub?.cancel();
    _progressSub = MediaImportService.instance.watchImportProgress().listen((
      progress,
    ) {
      if (mounted) setState(() => _importProgress = progress);
    });

    try {
      final result = await MediaImportService.instance.importUrisDetailed(
        uris,
        spaceSaver: widget.libraryStore.spaceSaverEnabled,
        maxCount: MediaImportService.maxImportBatchSize,
      );
      if (!mounted) return;
      final msg = formatImportStatusMessage(result);
      if (msg != null) {
        GlassToast.show(
          context,
          msg,
          theme: widget.theme,
          icon: result.status == MediaImportStatus.failure
              ? Icons.error_outline_rounded
              : Icons.info_outline_rounded,
        );
      }
      if (result.photos.isEmpty) return;

      final visionByUri =
          <String, ({List<String> autoTags, int faceCount})>{};
      final visionByIndex =
          <int, ({List<String> autoTags, int faceCount})>{};
      for (var i = 0; i < orderedSelectedAssets.length; i++) {
        final asset = orderedSelectedAssets[i];
        final meta = _visionByAssetId[asset.id];
        if (meta != null) {
          visionByUri[asset.uri] = meta;
        }
      }
      for (var i = 0; i < result.photos.length; i++) {
        final record = result.photos[i];
        final sourceIndex = record.itemIndex ?? i;
        if (sourceIndex >= 0 && sourceIndex < orderedSelectedAssets.length) {
          final asset = orderedSelectedAssets[sourceIndex];
          final meta = _visionByAssetId[asset.id];
          if (meta != null) {
            visionByIndex[i] = meta;
          }
        }
      }

      final albumId = _ensureTargetAlbumId();
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(
          TodayCaptureImportResult(
            records: result.photos,
            targetAlbumId: albumId,
            visionBySourceUri: Map.unmodifiable(visionByUri),
            visionByRecordIndex: Map.unmodifiable(visionByIndex),
          ),
        );
      }
    } finally {
      _progressSub?.cancel();
      _progressSub = null;
      if (mounted) {
        setState(() {
          _importing = false;
          _importProgress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pack = widget.theme.pack;
    final spec = AppWindowSpec.of(context);
    final canRead = _permissionStatus?.canReadMedia == true;
    final isLimited = _permissionStatus == LocalGalleryPermissionStatus.limited;
    final bool compactScrollChrome = spec.isCompactHeight;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: widget.theme.statusBarIconBrightness,
        statusBarBrightness:
            widget.theme.isLight ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: pack.canvasBase,
        systemNavigationBarIconBrightness: widget.theme.statusBarIconBrightness,
      ),
      child: PopScope(
        canPop: !_importing,
        child: Scaffold(
          key: const Key('today_capture_scan_page'),
          backgroundColor: pack.canvasBase,
          body: SafeArea(
            child: Stack(
              children: <Widget>[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildHeader(spec, compactBar: compactScrollChrome),
                    if (!compactScrollChrome) ...<Widget>[
                      if (isLimited) _buildLimitedBanner(spec),
                      if (canRead) _buildRangeControls(spec),
                      if (canRead && _scanningVision)
                        _buildVisionProgressBar(spec),
                      if (canRead && _assets.isNotEmpty) _buildCategoryBar(spec),
                      if (canRead && _visibleAssets.isNotEmpty)
                        _buildBatchSelectRow(spec),
                      Expanded(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: spec.contentMaxWidth,
                            ),
                            child: _buildBody(spec, canRead: canRead),
                          ),
                        ),
                      ),
                    ] else
                      // 矮横屏仅吸顶极简顶栏（约 48dp）与底部确认条，其余控制条并入 CustomScrollView 随网格滚走
                      Expanded(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: spec.contentMaxWidth,
                            ),
                            child: _buildCompactScrollBody(
                              spec,
                              canRead: canRead,
                              isLimited: isLimited,
                            ),
                          ),
                        ),
                      ),
                    if (canRead)
                      _buildBottomBar(spec, compactBar: compactScrollChrome),
                  ],
                ),
                if (_importing) _buildImportingOverlay(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(AppWindowSpec spec, {bool compactBar = false}) {
    final bool isTablet = spec.isTabletDevice;
    final double hPad = isTablet ? spec.horizontalPadding : 12.0;
    return Container(
      decoration: BoxDecoration(
        color: widget.theme.canvasBase,
        border: Border(
          bottom: BorderSide(color: widget.theme.cardBorderColor, width: 0.6),
        ),
      ),
      child: AppResponsiveStage(
        spec: spec,
        horizontalPadding: hPad,
        topPadding: compactBar ? 0 : 6,
        bottomPadding: compactBar ? 0 : 8,
        child: Row(
        children: <Widget>[
          GalleryBackButton(
            key: const Key('today_scan_close_btn'),
            theme: widget.theme,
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
            child: compactBar
                ? Text(
                    '扫描今日拍摄',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '扫描今日拍摄',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: widget.theme.textPrimary,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '100% 本机端侧离线智能分类 · 照片绝不上传',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: widget.theme.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
          ),
          TextButton(
            key: const Key('today_scan_system_fallback_btn'),
            onPressed: _importing ? null : _fallbackToSystemPicker,
            style: TextButton.styleFrom(
              foregroundColor: widget.theme.textSecondary,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '系统选图',
              style: ThemeTypography.metaStyle(
                color: widget.theme.textSecondary,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildLimitedBanner(AppWindowSpec spec) {
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: 8,
      child: Container(
        key: const Key('today_scan_limited_banner'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              '当前仅授权部分照片，可补充授权扫描全部今日拍摄',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: widget.theme.textSecondary,
                fontSize: 11.5,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: _importing ? null : _requestPermissionOrSettings,
            style: TextButton.styleFrom(
              foregroundColor: widget.theme.accent,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '补充授权',
              style: ThemeTypography.metaStyle(
                color: widget.theme.accent,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildRangeControls(AppWindowSpec spec) {
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: 10,
      bottomPadding: 6,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            _pillChip(
              chipKey: const Key('today_scan_range_today'),
              label: '今天',
              selected: _rangeMode == _ScanRangeMode.today,
              onTap: _importing
                  ? null
                  : () {
                      if (_rangeMode == _ScanRangeMode.today) return;
                      V3HapticsBridge.trigger('light_tap');
                      setState(() => _rangeMode = _ScanRangeMode.today);
                      unawaited(_scanCurrentRange());
                    },
            ),
            const SizedBox(width: 8),
            _pillChip(
              chipKey: const Key('today_scan_range_3days'),
              label: '近 3 天',
              selected: _rangeMode == _ScanRangeMode.recent3Days,
              onTap: _importing
                  ? null
                  : () {
                      if (_rangeMode == _ScanRangeMode.recent3Days) return;
                      V3HapticsBridge.trigger('light_tap');
                      setState(() => _rangeMode = _ScanRangeMode.recent3Days);
                      unawaited(_scanCurrentRange());
                    },
            ),
            const SizedBox(width: 8),
            _pillChip(
              chipKey: const Key('today_scan_hide_screenshots'),
              label: _hideScreenshots ? '已隐藏截屏' : '包含截屏',
              selected: _hideScreenshots,
              onTap: _importing
                  ? null
                  : () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(() => _hideScreenshots = !_hideScreenshots);
                      unawaited(_scanCurrentRange());
                    },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVisionProgressBar(AppWindowSpec spec) {
    final total = _assets.length;
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: 4,
      bottomPadding: 4,
      child: Container(
        key: const Key('today_scan_vision_progress'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: widget.theme.paperFrameBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              color: widget.theme.accent,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '离线智能分类中 $_visionProcessed / $total（可边扫边选）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.numeralStyle(
                color: widget.theme.textPrimary,
                fontSize: 12,
              ),
            ),
          ),
          TextButton(
            key: const Key('today_scan_stop_vision_btn'),
            onPressed: _importing ? null : _cancelVisionScan,
            style: TextButton.styleFrom(
              foregroundColor: widget.theme.textSecondary,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '停止',
              style: ThemeTypography.metaStyle(
                color: widget.theme.textSecondary,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildCategoryBar(AppWindowSpec spec) {
    final tabs = _buildCategoryTabs();
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: 4,
      bottomPadding: 6,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            for (var i = 0; i < tabs.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: 8),
              _pillChip(
                chipKey: ValueKey<String>('today_scan_cat_${tabs[i].key}'),
                label: '${tabs[i].label} ${tabs[i].count}',
                selected: _activeCategoryKey == tabs[i].key,
                onTap: _importing
                    ? null
                    : () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() => _activeCategoryKey = tabs[i].key);
                      },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBatchSelectRow(AppWindowSpec spec) {
    final visible = _visibleAssets;
    final allSelected =
        visible.isNotEmpty &&
        visible.every((asset) => _selectedAssetsById.containsKey(asset.id));
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;
    return AppResponsiveStage(
      spec: spec,
      horizontalPadding: hPad,
      topPadding: 2,
      bottomPadding: 6,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              !_visionSupported
                  ? '共 ${visible.length} 张 · 当前设备仅支持按时间浏览'
                  : '当前分类 ${visible.length} 张 · 已选 ${_selectedIds.length} 张',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: widget.theme.textSecondary,
                fontSize: 12,
              ),
            ),
          ),
          TextButton(
            key: const Key('today_scan_select_all_btn'),
            onPressed: _importing ? null : _toggleSelectAllVisible,
            style: TextButton.styleFrom(
              foregroundColor: widget.theme.accent,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              allSelected ? '取消全选' : '全选本类',
              style: ThemeTypography.metaStyle(
                color: widget.theme.accent,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactScrollBody(
    AppWindowSpec spec, {
    required bool canRead,
    required bool isLimited,
  }) {
    final List<Widget> headerSlivers = <Widget>[
      if (isLimited) SliverToBoxAdapter(child: _buildLimitedBanner(spec)),
      if (canRead) SliverToBoxAdapter(child: _buildRangeControls(spec)),
      if (canRead && _scanningVision)
        SliverToBoxAdapter(child: _buildVisionProgressBar(spec)),
      if (canRead && _assets.isNotEmpty)
        SliverToBoxAdapter(child: _buildCategoryBar(spec)),
      if (canRead && _visibleAssets.isNotEmpty)
        SliverToBoxAdapter(child: _buildBatchSelectRow(spec)),
    ];

    if (_checkingPermission || _loadingRange) {
      return CustomScrollView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          ...headerSlivers,
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: widget.theme.accent,
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (!canRead) {
      return CustomScrollView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          ...headerSlivers,
          SliverFillRemaining(
            hasScrollBody: false,
            child: _buildPermissionGuide(),
          ),
        ],
      );
    }

    final visible = _visibleAssets;
    if (visible.isEmpty) {
      return CustomScrollView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          ...headerSlivers,
          SliverFillRemaining(
            hasScrollBody: false,
            child: _buildEmptyStateWidget(),
          ),
        ],
      );
    }

    final bool isTablet = spec.isTabletDevice;
    final double gridHPad = isTablet ? spec.horizontalPadding : 6.0;
    final double gridSpacing = isTablet ? 6.0 : 4.0;
    final orderedVisibleIds = visible.map((e) => e.id).toList(growable: false);

    return LayoutBuilder(
      builder: (context, constraints) {
        final double availW = math.max(
          160.0,
          constraints.maxWidth - gridHPad * 2,
        );
        final int crossAxisCount = spec.gridColumnsForWidth(
          availW,
          targetTileWidth: isTablet ? 156.0 : 144.0,
          minCols: 3,
          maxCols: isTablet ? 7 : 6,
        );
        return GridDragSelectRegion(
          controller: _dragSelectController,
          enabled: !_importing,
          orderedItemKeys: orderedVisibleIds,
          isSelected: (id) => _selectedAssetsById.containsKey(id),
          onApplySelection: _applyDragSelection,
          scrollController: _gridScrollController,
          child: KeyedSubtree(
            key: const Key('today_scan_media_grid'),
            child: CustomScrollView(
              key: const PageStorageKey<String>('today_scan_media_grid_scroll'),
              controller: _gridScrollController,
              physics: LockableBouncingScrollPhysics(
                lockedListenable: _dragSelectController.isDraggingListenable,
              ),
              slivers: <Widget>[
                ...headerSlivers,
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    gridHPad,
                    isTablet ? 4 : 2,
                    gridHPad,
                    16,
                  ),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      mainAxisSpacing: gridSpacing,
                      crossAxisSpacing: gridSpacing,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => _buildAssetGridTile(
                        visible[index],
                        index: index,
                      ),
                      childCount: visible.length,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPermissionGuide() {
    final isPerm =
        _permissionStatus == LocalGalleryPermissionStatus.permanentlyDenied;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Container(
          key: const Key('today_scan_permission_guide'),
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: widget.theme.paperFrameBg,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: widget.theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.auto_awesome_outlined,
                size: 36,
                color: widget.theme.accent,
              ),
              const SizedBox(height: 12),
              Text(
                '需要相册读取权限以扫描今日拍摄',
                textAlign: TextAlign.center,
                style: ThemeTypography.sectionHeadingStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '授权后将 100% 在手机本地离线归类今天拍的照片，绝不联网上传；也可直接改用系统照片选择器。',
                textAlign: TextAlign.center,
                style: ThemeTypography.bodyStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 13,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: SpringPressable(
                  key: const Key('today_scan_grant_btn'),
                  onTap: _requestPermissionOrSettings,
                  borderRadius: 999,
                  rippleColor: widget.theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    decoration: BoxDecoration(
                      color: widget.theme.controlActiveBg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      isPerm ? '前往系统设置开启' : '授予相册权限',
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.controlActiveFg,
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
                  onTap: _fallbackToSystemPicker,
                  borderRadius: 999,
                  rippleColor: widget.theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    decoration: BoxDecoration(
                      color: widget.theme.surfaceSecondary,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: widget.theme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '改用系统照片选择器（兜底）',
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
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
    );
  }

  Widget _buildEmptyStateWidget() {
    return GalleryEmptyState(
      theme: widget.theme,
      illustration: GalleryEmptyIllustration.timelineSpark,
      title: _rangeMode == _ScanRangeMode.today
          ? '今天还没有新拍的照片'
          : '近 3 天暂未找到匹配照片',
      privacyBadgeLabel: '仅扫描本机相册 · 零上传',
      actionLabel: _rangeMode == _ScanRangeMode.today ? '试试扫描近 3 天拍摄' : null,
      actionKey: const Key('today_scan_empty_switch_3days'),
      onAction: _rangeMode == _ScanRangeMode.today
          ? () {
              setState(() => _rangeMode = _ScanRangeMode.recent3Days);
              unawaited(_scanCurrentRange());
            }
          : null,
    );
  }

  Widget _buildAssetGridTile(LocalMediaAsset asset, {required int index}) {
    final selectedIdx = _selectedIds.indexOf(asset.id);
    final isSelected = selectedIdx >= 0;
    final kind = _effectiveKindFor(asset);
    final badge = LocalMediaAsset.badgeLabelForKind(kind);
    final imported = _isAlreadyImported(asset);

    return GridDragSelectItem(
      controller: _dragSelectController,
      itemKey: asset.id,
      index: index,
      child: Semantics(
        button: true,
        selected: isSelected,
        label:
            '${asset.displayName.isNotEmpty ? asset.displayName : '今日照片'}${imported ? '，已收录' : ''}',
        child: GestureDetector(
          key: ValueKey<String>('today_scan_tile_${asset.id}'),
          onTap: _importing ? null : () => _toggleSelect(asset),
          child: Container(
            decoration: BoxDecoration(
              color: widget.theme.surfaceSecondary,
              borderRadius: BorderRadius.circular(6),
              border: isSelected
                  ? Border.all(color: widget.theme.accent, width: 2)
                  : null,
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                _TodayThumbImage(
                  assetId: asset.id,
                  galleryService: _gallery,
                  theme: widget.theme,
                ),
                if (isSelected)
                  ColoredBox(
                    color: widget.theme.accent.withValues(alpha: 0.14),
                  ),
                if (imported)
                  Positioned(
                    left: 5,
                    top: 5,
                    child: Container(
                      key: ValueKey<String>(
                        'today_scan_imported_${asset.id}',
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5.5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xB3171615),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        '已收录',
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
                          ? widget.theme.accent
                          : const Color(0x52171615),
                      border: Border.all(
                        color: isSelected
                            ? widget.theme.onAccent
                            : const Color(0xD8FFFFFF),
                        width: 1.2,
                      ),
                    ),
                    child: isSelected
                        ? Text(
                            '${selectedIdx + 1}',
                            style: ThemeTypography.numeralStyle(
                              color: widget.theme.onAccent,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          )
                        : null,
                  ),
                ),
                if (badge != null)
                  Positioned(
                    right: 5,
                    bottom: 5,
                    child: Container(
                      key: ValueKey<String>(
                        'today_scan_badge_${asset.id}',
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5.5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xB8171615),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        badge,
                        style: ThemeTypography.numeralStyle(
                          color: const Color(0xFFFAF8F5),
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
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

  Widget _buildBody(AppWindowSpec spec, {required bool canRead}) {
    if (_checkingPermission || _loadingRange) {
      return Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: widget.theme.accent,
          ),
        ),
      );
    }

    if (!canRead) {
      return _buildPermissionGuide();
    }

    final visible = _visibleAssets;
    if (visible.isEmpty) {
      return _buildEmptyStateWidget();
    }

    final bool isTablet = spec.isTabletDevice;
    final double gridHPad = isTablet ? spec.horizontalPadding : 6.0;
    final double gridSpacing = isTablet ? 6.0 : 4.0;
    final orderedVisibleIds = visible.map((e) => e.id).toList(growable: false);

    return LayoutBuilder(
      builder: (context, constraints) {
        final double availW = math.max(
          160.0,
          constraints.maxWidth - gridHPad * 2,
        );
        final int crossAxisCount = spec.gridColumnsForWidth(
          availW,
          targetTileWidth: isTablet ? 156.0 : 144.0,
          minCols: 3,
          maxCols: isTablet ? 7 : 6,
        );
        return GridDragSelectRegion(
          controller: _dragSelectController,
          enabled: !_importing,
          orderedItemKeys: orderedVisibleIds,
          isSelected: (id) => _selectedAssetsById.containsKey(id),
          onApplySelection: _applyDragSelection,
          scrollController: _gridScrollController,
          child: KeyedSubtree(
            key: const Key('today_scan_media_grid'),
            child: GridView.builder(
              key: const PageStorageKey<String>('today_scan_media_grid_scroll'),
              controller: _gridScrollController,
              physics: LockableBouncingScrollPhysics(
                lockedListenable: _dragSelectController.isDraggingListenable,
              ),
              padding: EdgeInsets.fromLTRB(
                gridHPad,
                isTablet ? 4 : 2,
                gridHPad,
                16,
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: gridSpacing,
                crossAxisSpacing: gridSpacing,
              ),
              itemCount: visible.length,
              itemBuilder: (context, index) => _buildAssetGridTile(
                visible[index],
                index: index,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBottomBar(AppWindowSpec spec, {bool compactBar = false}) {
    final targetAlbum = _resolvedTargetAlbum;
    final selectedCount = _selectedIds.length;
    final canImport = selectedCount > 0 && !_importing;
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 12.0;

    return Container(
      decoration: BoxDecoration(
        color: widget.theme.paperFrameBg,
        border: Border(
          top: BorderSide(color: widget.theme.cardBorderColor, width: 0.6),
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
              enabled: !_importing,
              excludeSemantics: true,
              label: targetAlbum != null
                  ? '选择目标相册，当前 ${targetAlbum.title}'
                  : '选择目标相册，新建相册',
              child: Opacity(
                opacity: _importing ? 0.5 : 1.0,
                child: SpringPressable(
                  key: const Key('today_scan_target_album_pill'),
                  onTap: _importing ? null : _openTargetAlbumSheet,
                  borderRadius: 999,
                  rippleColor: widget.theme.accent,
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: compactBar ? 6.5 : 9,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.surfaceSecondary,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: widget.theme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.folder_open_rounded,
                          size: 15.5,
                          color: widget.theme.accent,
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
                              color: widget.theme.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.unfold_more_rounded,
                          size: 15,
                          color: widget.theme.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          TriageUndoPillButton(
            buttonKey: const Key('today_scan_undo_btn'),
            theme: widget.theme,
            enabled: !_importing && _selectionUndoStack.isNotEmpty,
            compact: compactBar || MediaQuery.sizeOf(context).width <= 360.0,
            onTap: _undoLastSelection,
          ),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            enabled: canImport,
            excludeSemantics: true,
            label: '导入已选 $selectedCount 张照片',
            child: SpringPressable(
              key: const Key('today_scan_import_btn'),
              onTap: canImport ? _confirmImport : null,
              borderRadius: 999,
              rippleColor: widget.theme.accent,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: compactBar ? 7.5 : 10,
                ),
                decoration: BoxDecoration(
                  color: canImport
                      ? widget.theme.accent
                      : widget.theme.surfaceSecondary,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '导入 $selectedCount',
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.numeralStyle(
                    color: canImport
                        ? widget.theme.onAccent
                        : widget.theme.textSecondary.withValues(alpha: 0.65),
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

  Widget _buildImportingOverlay() {
    final progress = _importProgress;
    final label = progress != null && progress.total > 0
        ? '正在原图收录 ${progress.processed} / ${progress.total}…'
        : '正在原图收录所选照片…';
    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0x66171615),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: OpticalSurfaceCard(
                theme: widget.theme,
                borderRadius: 18,
                elevation: 0.9,
                color: widget.theme.paperFrameBg,
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 16,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: widget.theme.accent,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: widget.theme.textPrimary,
                          fontSize: 13.5,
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

  Widget _pillChip({
    required Key chipKey,
    required String label,
    required bool selected,
    required VoidCallback? onTap,
  }) {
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
          rippleColor: widget.theme.accent,
          child: AnimatedContainer(
            duration: AppMotion.reduceMotionOf(context)
                ? Duration.zero
                : AppMotion.quickSwitch,
            curve: AppMotion.switchCurve,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
            decoration: BoxDecoration(
              color: selected
                  ? widget.theme.controlActiveBg
                  : widget.theme.paperFrameBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected
                    ? widget.theme.controlActiveBg
                    : widget.theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: ThemeTypography.metaStyle(
                color: selected
                    ? widget.theme.controlActiveFg
                    : widget.theme.textPrimary,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TodayThumbImage extends StatefulWidget {
  const _TodayThumbImage({
    required this.assetId,
    required this.galleryService,
    required this.theme,
  });

  final String assetId;
  final LocalMediaGalleryService galleryService;
  final AdaptivePhotoTheme theme;

  @override
  State<_TodayThumbImage> createState() => _TodayThumbImageState();
}

class _TodayThumbImageState extends State<_TodayThumbImage> {
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _future = widget.galleryService.loadThumbnail(
      widget.assetId,
      width: 280,
      height: 280,
    );
  }

  @override
  void didUpdateWidget(covariant _TodayThumbImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetId != widget.assetId) {
      _future = widget.galleryService.loadThumbnail(
        widget.assetId,
        width: 280,
        height: 280,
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
            fit: BoxFit.cover,
            cacheWidth: 280,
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
