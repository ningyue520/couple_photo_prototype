import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show BoxHitTestResult, PipelineOwner, RenderSliverGrid, RenderFractionalTranslation, RenderProxySliver, SliverHitTestResult, PaintingContext;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../services/album_library_store.dart';
import '../utils/photo_edit_actions.dart';
import '../services/diagnostic_log_service.dart';
import '../services/guest_showcase_lock_controller.dart';
import '../services/haptics_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/photo_warmup_service.dart';
import '../services/postcard_batch_print_renderer.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_merge_engine.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/album_day_chapters.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import '../utils/scoped_photo_visibility_notifier.dart';
import '../utils/timeline_virtual_index.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/v124/v124_import_triage_sheet.dart';
import '../widgets/album_chapter_toc_sheet.dart';
import '../widgets/album_cover_crop_sheet.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/couple_postcard_exchange_panel.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/detent_pinch_zoom_stage.dart';
import '../widgets/floating_import_progress_pill.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/gallery_photo_card.dart';
import '../widgets/glass_toast.dart';
import '../widgets/grid_drag_select_controller.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/postcard_batch_print_sheet.dart';
import '../widgets/postcard_export_sheet.dart';
import '../widgets/private_photo_share_choice.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/timeline_fast_scrubber.dart';
import '../widgets/timeline_year_month_views.dart';
import '../widgets/wax_envelope_export_sheet.dart';
import 'album/desk_album_layout.dart';
import 'album/tablet_album_split_view.dart';
import 'couple_match_triage_page.dart';
import 'editorial_collage_studio_page.dart';
import 'local_media_picker_page.dart';
import 'memory_player_page.dart';
import 'photo_compare_page.dart';
import 'photo_viewer_page.dart';
import 'quick_triage_page.dart';
import 'vault_gate_page.dart';

part 'album/grid_focus.dart';

enum AlbumLayoutMode { editorial, grid }

/// 页面一：沉浸式相册内页（V4 / V11 全尺寸响应式）：
/// - 手机竖屏：45% 屏高杂志级无框封面 + 吸顶轻栏 + 错落画册流 / 2-4 列网格（100% 零改动）
/// - 平板竖屏：横向双拼精装头卡（高 <= 170dp）+ 3-4 列网格 / 2 栏对开画册
/// - 平板横屏：左 320dp 精装扉页与章节目录树 + 右 4-6 列网格 / 2 栏大跨页杂志编排
class AlbumPage extends StatefulWidget {
  const AlbumPage({
    super.key,
    required this.albumId,
    required this.libraryStore,
    required this.interactionStore,
    this.onOpenCoupleTriage,
    this.onOpenCoView,
    this.headerExtraBadge,
    this.coupleSpaceStore,
    this.coupleLibraryBridge,
    this.onManageCoupleSpace,
  });

  final String albumId;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;

  /// V11 预留槽位：进入本相册「双人默契挑图」协作回调。
  final VoidCallback? onOpenCoupleTriage;

  /// V11 预留槽位：开启本相册「双人同屏翻相册」协作回调。
  final VoidCallback? onOpenCoView;

  /// V11 预留槽位：扉页/顶栏附加共管模式或成员徽章。
  final Widget? headerExtraBadge;

  /// V11.0 可选双人实时共管状态仓库（未注入或单人未配对态 100% 零变动）。
  final CoupleSpaceStore? coupleSpaceStore;

  /// V11.1 可选双人数据桥接器（用于挑图淘汰与挚爱收藏真实双向回写）。
  final CoupleLibraryBridge? coupleLibraryBridge;

  /// R2-P1-APP-06: 复用首页壳层完整接线的「管理情侣空间」回调，避免相册共管面板落入无接线 fallback。
  final VoidCallback? onManageCoupleSpace;

  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> with TickerProviderStateMixin {
  final _scrollController = _AlbumScrollController();
  _GridFocus? _focus;
  _GridFocus? _settlingRow;
  // Reflow and caught tiles can outlive the gesture that started them.
  final _reflowOrigins = <String, Offset>{};
  final _caughtTiles = <String, _RenderTileTravel>{};

  bool _pinchContact = false;
  int _rowSettleToken = 0;
  ValueListenable<PinchZoomProgress<int>>? _pinchProgressListenable;
  Listenable? _rowMotionListenable;
  late final _reflow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  )..addStatusListener((status) {
    if (status == AnimationStatus.completed) _reflowOrigins.clear();
  });
  late final _rowSettle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  void _clearTileTravel() {
    for (final tile in _caughtTiles.values.toList()) {
      tile.clearFreeze();
    }
    _reflowOrigins.clear();
  }

  int _detentIndexForColumns(List<PinchZoomDetent<int>> detents, int columns) {
    final idx = detents.indexWhere((d) => d.value == columns);
    return idx >= 0 ? idx : 0;
  }

  _RenderTileTravel? _findActiveTileTravel(RenderBox box) {
    RenderObject? node = box.parent;
    while (node is RenderBox) {
      if (node is _RenderTileTravel) {
        final Offset frac = node.currentFraction();
        if (node.isFrozen || frac.distanceSquared > 1e-8) {
          return node;
        }
        return null;
      }
      node = node.parent;
    }
    return null;
  }

  (int, int, List<int>) _gridSlot(int index, List<AlbumDayChapter> chapters) {
    final preceding = <int>[];
    var local = index;
    var groupLength = _cachedDisplayPhotos.length;
    for (final chapter in chapters) {
      if (local < chapter.photos.length) {
        groupLength = chapter.photos.length;
        break;
      }
      local -= chapter.photos.length;
      preceding.add(chapter.photos.length);
    }
    return (local, groupLength, preceding);
  }

  // A library edit can move a held photo before the next pointer event.
  // Transfer its painted position to the new slot before the viewport lays out.
  bool _retainHeldFocus(_GridFocus focus) {
    if (focus.isSettlingRelease ||
        _scrollController.positions.length != 1 ||
        AppMotion.reduceMotionOf(context)) {
      return false;
    }
    final index = _cachedDisplayPhotos.indexWhere((p) => p.id == focus.id);
    if (index < 0) return false;
    final (local, length, preceding) = _gridSlot(index, _cachedDayChapters);
    // A removed chapter also removes a header of independent height.
    if (preceding.length != focus.precedingCounts.length) return false;
    final position = _scrollController.position as _AlbumPosition;
    final count = focus.activeColumns;
    final oldX = focus.x(count) +
        focus.currentShift(_pinchProgressListenable?.value, _rowSettle.value) +
        focus.frozenTravelX;
    final oldY = focus.y(count) +
        (focus.frozenTravel == null ? 0.0 : focus.initialTravelY);
    if (_settlingRow != null) {
      // Transfer the outgoing row to tile travel before the held row
      // takes ownership of horizontal compensation and its release clock.
      final stage = _scrollableStageKey.currentContext?.findRenderObject();
      if (stage is! RenderBox || !stage.hasSize) return false;
      _captureReflowOrigins(focus, stage.localToGlobal(Offset.zero) & stage.size);
      _settlingRow = null;
      _rowSettle.stop();
      _reflow.forward(from: 0);
    }
    _reflowOrigins.remove(focus.id);
    focus.reanchorInPlace(
      nextId: focus.id,
      nextIndex: index,
      nextLocalIndex: local,
      nextGroupLength: length,
      nextPrecedingCounts: preceding,
      nextColumns: count,
      nextDetentIndex: focus.activeDetentIndex,
      nextScroll: position.pinchTarget ?? position.pixels,
      remainingDx: 0,
      nextFraction: focus.fraction,
    );
    focus.activeShift = oldX - focus.x(count);
    focus.scroll += focus.y(count) - oldY;
    position.pinchTarget = focus.scroll;
    position.editedFocus = focus;
    return true;
  }

  void _captureFocus(
    Offset center,
    int columns,
    List<PinchZoomDetent<int>> detents,
  ) {
    _pinchContact = true;
    ++_rowSettleToken;
    final previous = _rowSettle.isAnimating ? _settlingRow : _focus;
    _focus = null;
    final int detentIndex = _detentIndexForColumns(detents, columns);
    if (_scrollController.positions.length != 1) {
      if (!_rowSettle.isAnimating) _rowSettle.value = 0;
      return;
    }
    final stage = _scrollableStageKey.currentContext?.findRenderObject();
    if (stage is! RenderBox || !stage.hasSize) {
      if (!_rowSettle.isAnimating) _rowSettle.value = 0;
      return;
    }
    final bounds = stage.localToGlobal(Offset.zero) & stage.size;
    var best = double.infinity;
    GridDragSelectItem? nearestItem;
    RenderBox? nearestBox;
    Offset fraction = Offset.zero;
    double width = 0;
    for (final entry in _itemKeys.entries) {
      final ctx = entry.value.currentContext;
      final box = ctx?.findRenderObject();
      if (ctx == null ||
          box is! RenderBox ||
          !box.attached ||
          !box.hasSize ||
          box.size.isEmpty) {
        continue;
      }
      final transform = box.getTransformTo(null);
      final rect = Rect.fromPoints(
        MatrixUtils.transformPoint(transform, Offset.zero),
        MatrixUtils.transformPoint(transform, box.size.bottomRight(Offset.zero)),
      );
      if (!rect.overlaps(bounds) || !rect.isFinite) continue;
      final nearest = Offset(
        center.dx.clamp(rect.left, rect.right),
        center.dy.clamp(rect.top, rect.bottom),
      );
      final distance = (nearest - center).distanceSquared;
      if (distance > best) continue;
      final item = ctx.findAncestorWidgetOfExactType<GridDragSelectItem>();
      if (item == null) continue;
      // The keyed focal card paints above overlapping travelling neighbours.
      final paintedFocal = item.key != null;
      if (distance == best &&
          (distance != 0 ||
              (!paintedFocal && _findActiveTileTravel(box)?.isFrozen != true))) {
        continue;
      }
      final point = box.globalToLocal(nearest);
      nearestItem = item;
      nearestBox = box;
      width = box.size.width;
      fraction = Offset(
        (point.dx / width).clamp(0.0, 1.0),
        (point.dy / box.size.height).clamp(0.0, 1.0),
      );
      best = distance;
      if (best == 0 && paintedFocal) break;
    }
    if (nearestItem == null || nearestBox == null) {
      if (!_rowSettle.isAnimating) _rowSettle.value = 0;
      return;
    }
    final _RenderTileTravel? activeTravel = _findActiveTileTravel(nearestBox);
    final Offset frozenTravelOffset =
        activeTravel?.freezeAtCurrentPixelOffset() ?? Offset.zero;
    if (activeTravel != null) {
      final id = nearestItem.itemKey;
      _caughtTiles[id] = activeTravel;
      activeTravel.onThaw = () {
        if (identical(_caughtTiles[id], activeTravel)) _caughtTiles.remove(id);
      };
    }
    final (local, groupLength, preceding) =
        _gridSlot(nearestItem.index, _lastChapters);
    if (previous != null &&
        _rowSettle.isAnimating &&
        (previous.id == nearestItem.itemKey ||
            previous.sameRowAs(
              candidateLocalIndex: local,
              candidatePrecedingCounts: preceding,
              candidateColumns: columns,
            ))) {
      // 半归位期间重新捏住同一张照片任意位置，或同一物理行的相邻照片：
      // 保留该行当前水平补偿并冻结飞行中的 _TileTravel，按第二次真实落点重算图内比例并原地重锚，
      // 停止 _rowSettle 但不修改 _rowSettle.value，确保落指静止及反向换列均零跳变。
      final double remainingDx = previous.currentShift(
        _pinchProgressListenable?.value,
        _rowSettle.value,
      );
      _rowSettle.stop();
      _settlingRow = null;
      previous.reanchorInPlace(
        nextId: nearestItem.itemKey,
        nextIndex: nearestItem.index,
        nextLocalIndex: local,
        nextGroupLength: groupLength,
        nextPrecedingCounts: preceding,
        nextColumns: columns,
        nextDetentIndex: detentIndex,
        nextScroll: _scrollController.offset,
        remainingDx: remainingDx,
        nextFraction: fraction,
        nextWidth: width,
        nextFrozenTravel: activeTravel,
        nextFrozenTravelOffset: frozenTravelOffset,
      );
      _focus = previous;
      return;
    }
    if (previous != null &&
        !_rowSettle.isAnimating &&
        !identical(previous.frozenTravel, activeTravel)) {
      previous.clearFrozenTravel();
    }
    // 换捏不同行照片时，若旧焦点行仍在平滑归位，保持其继续平滑收尾而非突兀归零，
    // 仅在真正发生下一次跨档重建时才重置 _rowSettle。
    if (!_rowSettle.isAnimating) {
      _rowSettle.value = 0;
    }
    _focus = _GridFocus(
      nearestItem.itemKey,
      nearestItem.index,
      local,
      groupLength,
      preceding,
      fraction,
      width,
      columns,
      _scrollController.offset,
      initialDetentIndex: detentIndex,
      frozenTravel: activeTravel,
      frozenTravelOffset: frozenTravelOffset,
    );
  }

  void _captureReflowOrigins(_GridFocus focus, Rect bounds) {
    _clearTileTravel();
    for (final entry in _itemKeys.entries) {
      if (entry.key == focus.id) continue;
      final box = entry.value.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final center = box.localToGlobal(box.size.center(Offset.zero));
      if (center.isFinite && bounds.inflate(box.size.height).contains(center)) {
        _reflowOrigins[entry.key] = center;
      }
    }
  }

  void _alignFocus(int columns, List<PinchZoomDetent<int>> detents) {
    final focus = _focus;
    if (focus == null ||
        (_rowSettle.isAnimating &&
            _rowSettle.status == AnimationStatus.reverse &&
            focus.isSettlingRelease) ||
        _scrollController.positions.length != 1 ||
        focus.index >= _cachedDisplayPhotos.length ||
        _cachedDisplayPhotos[focus.index].id != focus.id) {
      return;
    }
    final position = _scrollController.position as _AlbumPosition;
    position.editedFocus = null;
    position.pinchTarget =
        focus.scroll +
        focus.y(columns) -
        focus.y(focus.columns) -
        focus.initialTravelY;
    if (AppMotion.reduceMotionOf(context)) {
      focus.clearFrozenTravel();
      return;
    }
    final stage = _scrollableStageKey.currentContext?.findRenderObject();
    if (stage is! RenderBox || !stage.hasSize) return;
    final bounds = stage.localToGlobal(Offset.zero) & stage.size;
    _captureReflowOrigins(focus, bounds);
    focus.onColumnsChanged(
      nextColumns: columns,
      nextDetentIndex: _detentIndexForColumns(detents, columns),
      progress: _pinchProgressListenable?.value,
      settleValue: _rowSettle.value,
    );
    _settlingRow = null;
    _rowSettle.stop();
    _rowSettle.value = 1;
    _reflow.forward(from: 0);
  }

  final ScopedPhotoVisibilityNotifier _hiddenSourcePhotoId =
      ScopedPhotoVisibilityNotifier();
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};
  int _newSourceKeys = 0;
  final Map<String, GlobalKey> _chapterKeys = <String, GlobalKey>{};
  final GlobalKey _scrollableStageKey = GlobalKey(
    debugLabel: 'album_scrollable_stage',
  );
  final ValueNotifier<int> _activeChapterIndex = ValueNotifier<int>(0);
  late Listenable _storeListenable;
  List<AlbumDayChapter> _lastChapters = const <AlbumDayChapter>[];
  Timer? _chapterDetectThrottleTimer;
  bool _pendingChapterDetect = false;
  int _programmaticChapterJumpToken = 0;
  bool _isProgrammaticChapterJumping = false;
  Timer? _programmaticChapterJumpUnlockTimer;
  int? _pinnedEndChapterIndex;
  final ValueNotifier<bool> _scrubMicroTierNotifier = ValueNotifier<bool>(false);
  Timer? _scrubRecoverTimer;
  double _lastVerticalPixels = 0.0;
  int _lastScrollUpdateMs = 0;

  // 记忆化派生列表缓存：避免每次多选、吸顶切换或无关互动刷新全量重扫分章/精选/动态。
  int _cachedLibRev = -1;
  int _cachedIntRev = -1;
  AlbumModel? _cachedAlbumRef;
  AlbumPhotoFilter? _cachedFilterForChapters;
  String _cachedChapterSig = '';
  String _cachedRailChapterSig = '';
  List<PhotoItem> _cachedMotionPhotos = const <PhotoItem>[];
  List<PhotoItem> _cachedFeaturedPhotos = const <PhotoItem>[];
  List<AlbumDayChapter> _cachedDayChapters = const <AlbumDayChapter>[];
  List<AlbumDayChapter> _cachedRailDayChapters = const <AlbumDayChapter>[];
  List<PhotoItem> _cachedDisplayPhotos = const <PhotoItem>[];
  GalleryThemeId? _cachedMaterialThemeId;
  ThemeData? _cachedMaterialThemeData;

  static const double _stickyTwoRowBarHeight = 92.0;
  static const double _stickyOneRowBarHeight = 54.0;
  bool _lastHasPhotosForSticky = true;

  ThemeData _materialThemeFor(AdaptivePhotoTheme theme) {
    final pack = theme.pack;
    if (_cachedMaterialThemeData != null && _cachedMaterialThemeId == pack.id) {
      return _cachedMaterialThemeData!;
    }
    _cachedMaterialThemeId = pack.id;
    _cachedMaterialThemeData = AppTheme.buildTheme(
      isLight: !pack.isDark,
      pack: pack,
    );
    return _cachedMaterialThemeData!;
  }

  static const List<PinchZoomDetent<int>> _gridPinchDetents =
      <PinchZoomDetent<int>>[
        PinchZoomDetent<int>(value: 2, label: '2列', visualColumns: 2.0),
        PinchZoomDetent<int>(value: 3, label: '3列', visualColumns: 3.0),
        PinchZoomDetent<int>(value: 4, label: '4列', visualColumns: 4.0),
      ];

  static const List<PinchZoomDetent<int>> _tabletPortraitGridDetents =
      <PinchZoomDetent<int>>[
        PinchZoomDetent<int>(value: 3, label: '3列', visualColumns: 3.0),
        PinchZoomDetent<int>(value: 4, label: '4列', visualColumns: 4.0),
        PinchZoomDetent<int>(value: 5, label: '5列', visualColumns: 5.0),
      ];

  static const List<PinchZoomDetent<int>> _tabletLandscapeGridDetents =
      <PinchZoomDetent<int>>[
        PinchZoomDetent<int>(value: 4, label: '4列', visualColumns: 4.0),
        PinchZoomDetent<int>(value: 5, label: '5列', visualColumns: 5.0),
        PinchZoomDetent<int>(value: 6, label: '6列', visualColumns: 6.0),
      ];

  static List<PinchZoomDetent<int>> _gridDetentsFor(AppWindowSpec spec) {
    if (spec.useLeftNavRail) return _tabletLandscapeGridDetents;
    if (spec.isTabletDevice && spec.isPortrait) {
      return _tabletPortraitGridDetents;
    }
    if (spec.isPhoneLandscape) {
      return _tabletPortraitGridDetents;
    }
    return _gridPinchDetents;
  }

  static const double _gridSpacing = 8;

  static EdgeInsets _gridInsets(AppWindowSpec spec) {
    if (spec.useLeftNavRail) return const EdgeInsets.fromLTRB(12, 0, 16, 0);
    return EdgeInsets.symmetric(
      horizontal: spec.isTabletDevice ? spec.horizontalPadding : 16,
    );
  }

  int _resolveEffectiveGridColumns(AppWindowSpec spec) {
    if (spec.isPhoneLandscape) {
      return _landscapePhoneColumns ??
          spec.gridColumnsForWidth(
            spec.width - 32.0,
            targetTileWidth: 168.0,
            minCols: 3,
            maxCols: 5,
          );
    }
    if (spec.useLeftNavRail) {
      return _gridColumns.clamp(4, 6);
    }
    if (spec.isTabletDevice && spec.isPortrait) {
      return _gridColumns.clamp(3, 5);
    }
    return _gridColumns.clamp(2, 4);
  }

  void _setGridColumns(AppWindowSpec spec, int columns) {
    setState(() {
      _layoutMode = AlbumLayoutMode.grid;
      if (spec.isPhoneLandscape) {
        _landscapePhoneColumns = columns;
      } else {
        _gridColumns = columns;
      }
    });
  }

  void _cycleGridColumns(AppWindowSpec spec) {
    final detents = _gridDetentsFor(spec);
    if (detents.isEmpty) return;
    final int current = _resolveEffectiveGridColumns(spec);
    final int idx = detents.indexWhere((d) => d.value == current);
    final int nextCols = detents[(idx + 1) % detents.length].value;
    V3HapticsBridge.trigger('light_tap');
    _setGridColumns(spec, nextCols);
  }

  int? _landscapePhoneColumns;
  AlbumLayoutMode _layoutMode = AlbumLayoutMode.editorial;
  AlbumPhotoFilter _photoFilter = AlbumPhotoFilter.all;
  int _gridColumns = 3;
  final ValueNotifier<double> _scrollRatio = ValueNotifier<double>(0.0);
  final GridDragSelectController _dragSelectController =
      GridDragSelectController();
  double _lastHeroHeight = 320.0;
  bool _isHeaderPinned = false;
  bool _isSelecting = false;
  bool _isReordering = false;
  bool _isTrashBusy = false;
  bool _deleteFlowBusy = false;
  bool _isVaultBusy = false;
  bool _importFlowBusy = false;
  bool _pickingAudio = false;
  bool _triageMutationBusy = false;
  final Set<String> _selectedPhotoIds = <String>{};

  void _onInteractionStoreChanged() {
    if (!mounted) return;
    if (_photoFilter == AlbumPhotoFilter.featured) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    // V11.2 顶层移除 interactionStore 过度订阅：看图器点赞/留悄悄话绝不触发下层整页 AlbumPage 重建。
    _storeListenable = Listenable.merge(<Listenable>[
      widget.libraryStore,
      ?widget.coupleSpaceStore,
    ]);
    widget.interactionStore.addListener(_onInteractionStoreChanged);
    PhotoWarmupService.scrollVelocityTierListenable.addListener(
      _onScrollVelocityTierChanged,
    );
    _scrollController.addListener(_onScroll);
    widget.libraryStore.prioritizeAlbumPalette(widget.albumId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final album = widget.libraryStore.albumById(widget.albumId);
      if (album != null && album.photos.isNotEmpty) {
        unawaited(PhotoWarmupService.warmupEditorialBatch(context, album));
      }
    });
  }

  @override
  void didUpdateWidget(covariant AlbumPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      _storeListenable = Listenable.merge(<Listenable>[
        widget.libraryStore,
        ?widget.coupleSpaceStore,
      ]);
    }
    if (!identical(oldWidget.interactionStore, widget.interactionStore)) {
      oldWidget.interactionStore.removeListener(_onInteractionStoreChanged);
      widget.interactionStore.addListener(_onInteractionStoreChanged);
    }
    if (oldWidget.albumId != widget.albumId ||
        !identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore) ||
        !identical(oldWidget.interactionStore, widget.interactionStore)) {
      _focus = null;
      _settlingRow = null;
      _clearTileTravel();
      _cachedLibRev = -1;
      _cachedIntRev = -1;
      _cachedAlbumRef = null;
      _cachedChapterSig = '';
      _cachedRailChapterSig = '';
      if (oldWidget.albumId != widget.albumId) {
        _itemKeys.clear();
        _newSourceKeys = 0;
        _chapterKeys.clear();
        _selectedPhotoIds.clear();
        _isSelecting = false;
        _isReordering = false;
        _releaseProgrammaticChapterJumpLock(clearPinnedEnd: true);
        widget.libraryStore.prioritizeAlbumPalette(widget.albumId);
      }
    }
  }

  @override
  void dispose() {
    widget.interactionStore.removeListener(_onInteractionStoreChanged);
    PhotoWarmupService.scrollVelocityTierListenable.removeListener(
      _onScrollVelocityTierChanged,
    );
    PhotoWarmupService.reportScrollVelocity(0.0);
    _scrubRecoverTimer?.cancel();
    _scrubRecoverTimer = null;
    _scrubMicroTierNotifier.dispose();
    _chapterDetectThrottleTimer?.cancel();
    _chapterDetectThrottleTimer = null;
    _programmaticChapterJumpUnlockTimer?.cancel();
    _programmaticChapterJumpUnlockTimer = null;
    _clearTileTravel();
    _settlingRow = null;
    _focus = null;
    _reflow.dispose();
    _rowSettle.dispose();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _scrollRatio.dispose();
    _dragSelectController.dispose();
    _hiddenSourcePhotoId.dispose();
    _activeChapterIndex.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final maxScroll = math.max(1.0, pos.maxScrollExtent);
    final ratio = (pos.pixels / maxScroll).clamp(0.0, 1.0);
    final pinned = pos.pixels >= (_lastHeroHeight - 12.0);
    if ((ratio - _scrollRatio.value).abs() > 0.015) {
      _scrollRatio.value = ratio;
    }
    if (pinned != _isHeaderPinned && mounted) {
      setState(() {
        _isHeaderPinned = pinned;
      });
    }
    _scheduleThrottledChapterDetect();
  }

  void _onScrollVelocityTierChanged() {
    if (!mounted) return;
    final tier = PhotoWarmupService.currentScrollVelocityTier;
    if (tier == ScrollVelocityTier.fastFling) {
      _scrubRecoverTimer?.cancel();
      _scrubRecoverTimer = null;
      if (!_scrubMicroTierNotifier.value) {
        _scrubMicroTierNotifier.value = true;
      }
    } else if (_scrubMicroTierNotifier.value) {
      _scrubRecoverTimer?.cancel();
      _scrubRecoverTimer = Timer(const Duration(milliseconds: 120), () {
        _scrubRecoverTimer = null;
        if (mounted &&
            PhotoWarmupService.currentScrollVelocityTier !=
                ScrollVelocityTier.fastFling) {
          _scrubMicroTierNotifier.value = false;
        }
      });
    }
  }

  bool _handleAlbumVerticalScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollEndNotification) {
      PhotoWarmupService.reportScrollVelocity(0.0);
      _lastScrollUpdateMs = 0;
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      final pixels = notification.metrics.pixels;
      final delta = notification.scrollDelta ?? (pixels - _lastVerticalPixels);
      _lastVerticalPixels = pixels;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final dtMs = _lastScrollUpdateMs > 0 ? (nowMs - _lastScrollUpdateMs) : 16;
      _lastScrollUpdateMs = nowMs;
      final dtSec = math.max(0.008, dtMs / 1000.0);
      PhotoWarmupService.reportScrollVelocity(delta / dtSec);
    }
    return false;
  }

  GlobalKey _keyForChapter(String dateKey) {
    return _chapterKeys.putIfAbsent(dateKey, GlobalKey.new);
  }

  double _currentStickyBarTotalHeight(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
    if (AppWindowSpec.of(context).useLeftNavRail) {
      return topPad + 10.0;
    }
    return topPad +
        (_lastHasPhotosForSticky
            ? _stickyTwoRowBarHeight
            : _stickyOneRowBarHeight);
  }

  void _beginProgrammaticChapterJump(
    int targetIdx, {
    required bool reduceMotion,
  }) {
    final int token = ++_programmaticChapterJumpToken;
    _isProgrammaticChapterJumping = true;
    _pinnedEndChapterIndex = null;
    _chapterDetectThrottleTimer?.cancel();
    _chapterDetectThrottleTimer = null;
    _pendingChapterDetect = false;
    _programmaticChapterJumpUnlockTimer?.cancel();
    _activeChapterIndex.value = targetIdx;
    // 兜底防锁死保护：即便滚动动画异常中断也必在短时后释放锁。
    _programmaticChapterJumpUnlockTimer = Timer(
      reduceMotion
          ? const Duration(milliseconds: 120)
          : const Duration(milliseconds: 700),
      () => _finishProgrammaticChapterJump(token, targetIdx),
    );
  }

  void _finishProgrammaticChapterJump(int token, int targetIdx) {
    if (token != _programmaticChapterJumpToken) return;
    _programmaticChapterJumpUnlockTimer?.cancel();
    _programmaticChapterJumpUnlockTimer = null;
    _isProgrammaticChapterJumping = false;
    if (!mounted || !_scrollController.hasClients) return;
    final ScrollPosition pos = _scrollController.position;
    final bool atBottom =
        pos.maxScrollExtent <= 0.0 || pos.pixels >= pos.maxScrollExtent - 16.0;
    if (atBottom && targetIdx >= 0 && targetIdx < _lastChapters.length) {
      // 末章内容不足整屏、滚动触底时标题无法抵达顶部锚线：锁定目标章直至用户主动滚动，杜绝弹回上一章。
      _pinnedEndChapterIndex = targetIdx;
      if (_activeChapterIndex.value != targetIdx) {
        _activeChapterIndex.value = targetIdx;
      }
    }
  }

  void _releaseProgrammaticChapterJumpLock({required bool clearPinnedEnd}) {
    if (_isProgrammaticChapterJumping) {
      _programmaticChapterJumpToken++;
      _isProgrammaticChapterJumping = false;
      _programmaticChapterJumpUnlockTimer?.cancel();
      _programmaticChapterJumpUnlockTimer = null;
    }
    if (clearPinnedEnd) {
      _pinnedEndChapterIndex = null;
    }
  }

  void _scheduleThrottledChapterDetect() {
    if (!mounted || _lastChapters.length < 2) return;
    if (_isProgrammaticChapterJumping) return;
    if (_chapterDetectThrottleTimer != null) {
      _pendingChapterDetect = true;
      return;
    }
    _updateActiveChapterFromScroll();
    _chapterDetectThrottleTimer = Timer(const Duration(milliseconds: 60), () {
      _chapterDetectThrottleTimer = null;
      if (!mounted) return;
      if (_isProgrammaticChapterJumping) {
        _pendingChapterDetect = false;
        return;
      }
      if (_pendingChapterDetect) {
        _pendingChapterDetect = false;
        _updateActiveChapterFromScroll();
      }
    });
  }

  void _updateActiveChapterFromScroll() {
    if (!mounted || _lastChapters.length < 2) return;
    if (_isProgrammaticChapterJumping) return;

    if (_scrollController.hasClients) {
      final ScrollPosition pos = _scrollController.position;
      final bool atBottom =
          pos.maxScrollExtent <= 0.0 ||
          pos.pixels >= pos.maxScrollExtent - 16.0;
      if (_pinnedEndChapterIndex != null) {
        if (atBottom && _pinnedEndChapterIndex! < _lastChapters.length) {
          if (_activeChapterIndex.value != _pinnedEndChapterIndex) {
            _activeChapterIndex.value = _pinnedEndChapterIndex!;
          }
          return;
        }
        _pinnedEndChapterIndex = null;
      }
      if (pos.maxScrollExtent > 0.0 &&
          pos.pixels >= pos.maxScrollExtent - 12.0) {
        final int lastIdx = _lastChapters.length - 1;
        final BuildContext? lastCtx =
            _chapterKeys[_lastChapters[lastIdx].dateKey]?.currentContext;
        if (lastCtx != null && lastCtx.mounted) {
          final RenderObject? lastRender = lastCtx.findRenderObject();
          if (lastRender is RenderBox && lastRender.hasSize) {
            final double lastTop = lastRender.localToGlobal(Offset.zero).dy;
            final double screenH = MediaQuery.sizeOf(context).height;
            if (lastTop >= 0.0 && lastTop <= screenH - 36.0) {
              if (_activeChapterIndex.value != lastIdx) {
                _activeChapterIndex.value = lastIdx;
              }
              return;
            }
          }
        }
      }
    }

    // 相对精准跳转目标（sticky + 8dp）留出 24dp 防回弹容差带，避免 Bouncing 落点差 2~5px 引发来回跳章。
    final double thresholdY = _currentStickyBarTotalHeight(context) + 32.0;
    int? detectedIndex;
    for (var i = 0; i < _lastChapters.length; i++) {
      final ctx = _chapterKeys[_lastChapters[i].dateKey]?.currentContext;
      if (ctx == null || !ctx.mounted) continue;
      final renderObj = ctx.findRenderObject();
      if (renderObj is! RenderBox || !renderObj.hasSize) continue;
      final top = renderObj.localToGlobal(Offset.zero).dy;
      if (top <= thresholdY) {
        detectedIndex = i;
      } else if (detectedIndex == null) {
        detectedIndex = i;
        break;
      }
    }
    if (detectedIndex != null && detectedIndex != _activeChapterIndex.value) {
      _activeChapterIndex.value = detectedIndex;
    }
  }

  Future<void> _openCoverCropSheet(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (!_guardCuratorMutation(
      album,
      theme,
      actionLabel: '调整相册封面构图',
    )) {
      return;
    }
    final cover = album.coverPhotoOrNull;
    if (cover == null) {
      GlassToast.show(
        context,
        '请先往这本相册里添加照片后再调整封面构图',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    final result = await showAlbumCoverCropSheet(
      context,
      theme: theme,
      album: album,
    );
    if (!mounted || result == null) return;
    widget.libraryStore.updateAlbumCoverCrop(
      album.albumId,
      coverAssetPath: cover.assetPath,
      alignmentX: result.alignmentX,
      alignmentY: result.alignmentY,
      scale: result.scale,
    );
    GlassToast.show(
      context,
      '已保存封面构图',
      theme: theme,
      icon: Icons.crop_rounded,
    );
  }

  Future<void> _openChapterTocSheet(
    AlbumModel album,
    List<AlbumDayChapter> chapters,
    List<PhotoItem> orderedPhotos,
    AdaptivePhotoTheme theme,
  ) async {
    if (chapters.length < 2) return;
    final selected = await showAlbumChapterTocSheet(
      context,
      theme: theme,
      album: album,
      chapters: chapters,
      activeChapterIndex: _activeChapterIndex.value,
    );
    if (!mounted || selected == null) return;
    _jumpToChapter(selected, chapters, orderedPhotos);
  }

  bool _scrollToChapterExact(
    String dateKey, {
    required Duration duration,
    VoidCallback? onCompleted,
  }) {
    if (!mounted || !_scrollController.hasClients) return false;
    final ctx = _chapterKeys[dateKey]?.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return false;

    final double targetTopY = _currentStickyBarTotalHeight(context) + 8.0;
    final double currentTopY = renderObj.localToGlobal(Offset.zero).dy;
    final double delta = currentTopY - targetTopY;
    final double maxExtent = _scrollController.position.maxScrollExtent;
    final double targetOffset =
        (_scrollController.offset + delta).clamp(0.0, maxExtent);

    if ((targetOffset - _scrollController.offset).abs() < 1.0) {
      onCompleted?.call();
      return true;
    }
    if (duration <= Duration.zero) {
      _scrollController.jumpTo(targetOffset);
      onCompleted?.call();
    } else {
      unawaited(
        _scrollController
            .animateTo(
              targetOffset,
              duration: duration,
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (!mounted) return;
              onCompleted?.call();
            }),
      );
    }
    return true;
  }

  void _refineChapterJumpPostFrame(
    String dateKey, {
    required Duration duration,
    required int jumpToken,
    required int targetIdx,
    int remainingAttempts = 2,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || jumpToken != _programmaticChapterJumpToken) return;
      final aligned = _scrollToChapterExact(
        dateKey,
        duration: duration,
        onCompleted: () => _finishProgrammaticChapterJump(jumpToken, targetIdx),
      );
      if (!aligned) {
        if (remainingAttempts > 1) {
          _refineChapterJumpPostFrame(
            dateKey,
            duration: duration,
            jumpToken: jumpToken,
            targetIdx: targetIdx,
            remainingAttempts: remainingAttempts - 1,
          );
        } else {
          _finishProgrammaticChapterJump(jumpToken, targetIdx);
        }
      }
    });
  }

  void _jumpToChapter(
    AlbumDayChapter target,
    List<AlbumDayChapter> chapters,
    List<PhotoItem> orderedPhotos,
  ) {
    final targetIdx = chapters.indexWhere((c) => c.dateKey == target.dateKey);
    if (targetIdx < 0) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    _beginProgrammaticChapterJump(targetIdx, reduceMotion: reduceMotion);
    final int jumpToken = _programmaticChapterJumpToken;
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 280);

    // 已挂载在视口树内时直接按真实吸顶高度精准滚动，绝不被 120–140dp 吸顶轻栏遮挡。
    if (_scrollToChapterExact(
      target.dateKey,
      duration: duration,
      onCompleted: () => _finishProgrammaticChapterJump(jumpToken, targetIdx),
    )) {
      return;
    }

    if (!_scrollController.hasClients) {
      _finishProgrammaticChapterJump(jumpToken, targetIdx);
      return;
    }
    int photosBefore = 0;
    for (var i = 0; i < targetIdx; i++) {
      photosBefore += chapters[i].photos.length;
    }
    final maxExtent = _scrollController.position.maxScrollExtent;
    final double ratio = orderedPhotos.isEmpty
        ? 0.0
        : (photosBefore / orderedPhotos.length).clamp(0.0, 1.0);
    final double bodyScrollable = math.max(0.0, maxExtent - _lastHeroHeight);
    final double approxOffset = (targetIdx == 0
            ? _lastHeroHeight
            : (_lastHeroHeight + ratio * bodyScrollable))
        .clamp(0.0, maxExtent);

    if (reduceMotion) {
      _scrollController.jumpTo(approxOffset);
      // reduceMotion 下同样补跑 post-frame 二次精校，修正横竖图混排导致的估算偏差。
      _refineChapterJumpPostFrame(
        target.dateKey,
        duration: Duration.zero,
        jumpToken: jumpToken,
        targetIdx: targetIdx,
      );
    } else {
      unawaited(
        _scrollController
            .animateTo(
              approxOffset,
              duration: duration,
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (!mounted || jumpToken != _programmaticChapterJumpToken) {
                return;
              }
              _refineChapterJumpPostFrame(
                target.dateKey,
                duration: const Duration(milliseconds: 160),
                jumpToken: jumpToken,
                targetIdx: targetIdx,
              );
            }),
      );
    }
  }

  Future<void> _editDayChapterTitle(
    AlbumModel album,
    AlbumDayChapter chapter,
    AdaptivePhotoTheme theme,
  ) async {
    HapticsService.instance.trigger(HapticCue.lightTap);
    final controller = TextEditingController(text: chapter.customTitle ?? '');
    String? nextValue;
    try {
      nextValue = await showGalleryModalSheet<String>(
        context: context,
        theme: theme,
        sheetKey: const Key('album_chapter_title_sheet'),
        title: '${chapter.displayTag}${chapter.shortDateLabel.isNotEmpty ? ' · ${chapter.shortDateLabel}' : ''}',
        subtitle: '编辑当日小标题',
        builder: (sheetCtx) {
          return MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.15,
            child: KeyboardAwareSheetWrapper(
              theme: theme,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  TextField(
                    key: const Key('album_chapter_title_input'),
                    controller: controller,
                    maxLength: 24,
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14.5,
                    ),
                    decoration: InputDecoration(
                      hintText: chapter.defaultLocation.isNotEmpty
                          ? '默认：${chapter.defaultLocation}（留空可恢复默认）'
                          : '写一句当日小标题（最多 24 字）',
                      hintStyle: ThemeTypography.metaStyle(
                        color: theme.inputHint(0.7),
                        fontSize: 13.0,
                      ),
                      filled: true,
                      fillColor: theme.surfaceSecondary.withValues(
                        alpha: theme.isLight ? 0.65 : 0.55,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: theme.accent,
                          width: 1.0,
                        ),
                      ),
                    ),
                    onSubmitted: (val) {
                      if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                        return;
                      }
                      Navigator.of(sheetCtx).pop(val);
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      TextButton(
                        onPressed: () {
                          if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                            return;
                          }
                          Navigator.of(sheetCtx).pop('');
                        },
                        child: Text(
                          '恢复默认',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                            return;
                          }
                          Navigator.of(sheetCtx).pop(null);
                        },
                        child: Text(
                          '取消',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SpringPressable(
                        key: const Key('album_chapter_title_save_btn'),
                        onTap: () {
                          if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                            return;
                          }
                          Navigator.of(sheetCtx).pop(controller.text);
                        },
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.controlActiveBg,
                          ),
                          child: Text(
                            '保存',
                            style: ThemeTypography.metaStyle(
                              color: theme.controlActiveFg,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      );
    } finally {
      controller.dispose();
    }

    if (!mounted || nextValue == null) return;
    final trimmed = nextValue.trim();
    widget.libraryStore.setAlbumDayChapterTitle(
      album.albumId,
      chapter.dateKey,
      trimmed,
    );
    HapticsService.instance.trigger(HapticCue.lightTap);
    GlassToast.show(
      context,
      trimmed.isEmpty ? '已恢复默认章节名' : '已更新 ${chapter.displayTag} 标题',
      theme: theme,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  void _syncHeaderPinnedFromPosition() {
    if (!mounted) return;
    final bool pinned = _scrollController.hasClients &&
        _scrollController.position.pixels >= (_lastHeroHeight - 12.0);
    if (pinned != _isHeaderPinned) {
      setState(() {
        _isHeaderPinned = pinned;
      });
    }
  }

  void _scheduleSyncHeaderPinned() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncHeaderPinnedFromPosition();
    });
  }

  GlobalKey _keyForPhoto(String photoId) {
    return _itemKeys.putIfAbsent(photoId, () {
      // Sweep in batches after sliver reparenting and disposal have finished.
      // Pinch capture should not scan every photo visited since page entry.
      if (++_newSourceKeys == 128) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _newSourceKeys = 0;
          if (!mounted) return;
          _itemKeys.removeWhere((_, key) => key.currentContext == null);
        });
      }
      return GlobalKey();
    });
  }

  Rect? _resolveSourceRect(String photoId) {
    if (!mounted) return null;
    final bool stillPresent = _cachedDisplayPhotos.any((p) => p.id == photoId);
    if (!stillPresent) return null;
    final key = _itemKeys[photoId];
    final ctx = key?.currentContext;
    if (ctx == null || !ctx.mounted) return null;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize || !renderObj.attached) {
      return null;
    }
    final size = renderObj.size;
    if (size.isEmpty) return null;
    final topLeft = renderObj.localToGlobal(Offset.zero);
    final rect = topLeft & size;
    final viewport = Offset.zero & MediaQuery.sizeOf(context);
    if (!rect.overlaps(viewport)) return null;
    return rect;
  }

  TimelineSectionOffsetIndex _buildAlbumGridSectionIndex({
    required AlbumModel album,
    required List<PhotoItem> displayPhotos,
    required List<AlbumDayChapter> dayChapters,
    required double stageWidth,
    required int columns,
    required double horizontalPadding,
    required double textScale,
  }) {
    const double spacing = _gridSpacing;
    const double aspect = 0.92;
    final double gridW = math.max(
      48.0,
      stageWidth - horizontalPadding * 2 - spacing * (columns - 1),
    );
    final double itemW = gridW / math.max(1, columns);
    final double itemH = itemW / aspect;
    final bool useChapters =
        album.chapterByDayEnabled && dayChapters.isNotEmpty && !_isReordering;
    final double headerH = useChapters
        ? (44.0 + (textScale.clamp(1.0, 1.8) - 1.0) * 14.0)
        : 0.0;

    final specs = <TimelineSectionSpec>[];
    if (useChapters) {
      for (final chapter in dayChapters) {
        if (chapter.photos.isEmpty) continue;
        final ym = chapter.isUndated
            ? null
            : TimelinePeriodAggregator.resolveStrictYearMonth(
                chapter.photos.first,
              );
        specs.add(
          TimelineSectionSpec(
            monthKey: ym == null
                ? TimelineFastScrubber.unknownDateMonthKey
                : TimelinePeriodAggregator.monthKeyOf(ym.year, ym.month),
            displayMonthLabel: ym == null
                ? TimelineFastScrubber.unknownDateDisplayLabel
                : TimelinePeriodAggregator.displayMonthOf(ym.year, ym.month),
            itemCount: chapter.photos.length,
          ),
        );
      }
    } else {
      String? activeKey;
      String activeLabel = '';
      int runCount = 0;
      for (final photo in displayPhotos) {
        final ym = TimelinePeriodAggregator.resolveStrictYearMonth(photo);
        final key = ym == null
            ? TimelineFastScrubber.unknownDateMonthKey
            : TimelinePeriodAggregator.monthKeyOf(ym.year, ym.month);
        final label = ym == null
            ? TimelineFastScrubber.unknownDateDisplayLabel
            : TimelinePeriodAggregator.displayMonthOf(ym.year, ym.month);
        if (activeKey == key) {
          runCount++;
        } else {
          if (activeKey != null && runCount > 0) {
            specs.add(
              TimelineSectionSpec(
                monthKey: activeKey,
                displayMonthLabel: activeLabel,
                itemCount: runCount,
              ),
            );
          }
          activeKey = key;
          activeLabel = label;
          runCount = 1;
        }
      }
      if (activeKey != null && runCount > 0) {
        specs.add(
          TimelineSectionSpec(
            monthKey: activeKey,
            displayMonthLabel: activeLabel,
            itemCount: runCount,
          ),
        );
      }
    }
    return TimelineSectionOffsetIndex(
      sections: List<TimelineSectionSpec>.unmodifiable(specs),
      columns: columns,
      itemHeight: itemH,
      headerHeight: headerH,
      spacing: spacing,
    );
  }

  Future<void> _addPhotosToThisAlbum(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_importFlowBusy) return;
    _importFlowBusy = true;
    try {
      final result = await showLocalMediaPickerPage(
        context,
        theme: theme,
        libraryStore: widget.libraryStore,
        initialAlbumId: album.albumId,
        lockTargetAlbum: true,
        enableBackgroundImport: true,
      );
      if (result == null || result.queuedInBackground || result.records.isEmpty ||
          !mounted || GuestShowcaseLockController.instance.locked) {
        return;
      }
      final store = widget.libraryStore;
      if (store.albumById(result.targetAlbumId) == null) {
        GlassToast.show(
          context,
          '该相册已移除，未能写入照片',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      try {
        await store.addPhotosToAlbum(result.targetAlbumId, result.records);
        if (mounted &&
            await saveImportedPhotos(
              context,
              store,
              result.records,
              theme: theme,
            )) {
          V3HapticsBridge.trigger('heart_bloom');
        }
      } catch (error) {
        if (!mounted || GuestShowcaseLockController.instance.locked) return;
        GlassToast.show(
          context,
          _describeTrashFailure(error, fallback: '收录照片失败，请稍后重试'),
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _importFlowBusy = false;
    }
  }

  double _gridStageWidth(AppWindowSpec spec, double width) {
    if (spec.useLeftNavRail) {
      return math.max(320.0, width - TabletAlbumSplitView.leftRailWidth);
    }
    return spec.isTabletDevice ? math.min(width, spec.contentMaxWidth) : width;
  }

  Future<void> _openViewer(
    AlbumModel album,
    List<PhotoItem> photos,
    int index, {
    ImageProvider? initialProvider,
    bool initialCoViewing = false,
  }) async {
    if (photos.isEmpty || index < 0 || index >= photos.length) {
      return;
    }
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final windowSpec = AppWindowSpec.of(context);
    final grid = _layoutMode == AlbumLayoutMode.grid;
    final width = grid ? _gridStageWidth(windowSpec, screenWidth) : screenWidth * 0.92;
    final columns = grid ? _resolveEffectiveGridColumns(windowSpec) : null;
    ImageProvider thumbnail(PhotoItem photo) => PhotoImageProviders.stillForTier(
      photo.assetPath,
      tier: grid ? PhotoDecodeTier.microGrid : PhotoDecodeTier.editorialCard,
      logicalScreenWidth: width,
      devicePixelRatio: dpr,
      columns: columns,
      isAnimated: photo.isAnimatedImage,
      sha256: photo.sha256,
    );

    final entries = <LibraryPhotoEntry>[
      for (final p in photos) LibraryPhotoEntry(album: album, photo: p),
    ];
    final initial = photos[index];
    final resolvedInitialProvider = initialProvider ?? thumbnail(initial);
    final thumbProviders = _AlbumLazyThumbProviderMap(
      photos: photos,
      seedPhoto: initial,
      seedProvider: resolvedInitialProvider,
      resolveFallback: thumbnail,
    );

    final handle = PhotoZoomHandle(
      initialPhoto: initial,
      initialProvider: resolvedInitialProvider,
      sourceRadius: 12.0,
    );
    final double spreadRightWidth = screenWidth >= 1024.0
        ? 372.0
        : (screenWidth * 0.40).clamp(320.0, 368.0);
    final EdgeInsets targetStageInsets = windowSpec.useLeftNavRail
        ? EdgeInsets.only(right: spreadRightWidth)
        : EdgeInsets.zero;

    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      PhotoZoomRoute(
        handle: handle,
        resolveSourceRect: _resolveSourceRect,
        hiddenPhotoIdNotifier: _hiddenSourcePhotoId,
        targetStageInsets: targetStageInsets,
        pageBuilder: (routeCtx, routeAnimation, hideViewerPhotoNotifier) {
          return PhotoViewerPage(
            entries: entries,
            initialIndex: index,
            interactionStore: widget.interactionStore,
            libraryStore: widget.libraryStore,
            thumbnailProviders: thumbProviders,
            coupleSpaceStore: widget.coupleSpaceStore,
            coupleLibraryBridge: widget.coupleLibraryBridge,
            initialCoViewing: initialCoViewing,
            zoomHandle: handle,
            hideViewerPhotoNotifier: hideViewerPhotoNotifier,
            hiddenSourcePhotoIdNotifier: _hiddenSourcePhotoId,
            onRequestEditPhoto: (ctx, entry) {
              return showEditPhotoMetaDialog(
                ctx,
                libraryStore: widget.libraryStore,
                entry: entry,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: widget.libraryStore.effectiveGalleryTheme(),
                  photo: entry.photo,
                  ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
                ),
              );
            },
            onRequestMovePhoto: (ctx, entry) async {
              final targetId = await showMovePhotosSheet(
                ctx,
                libraryStore: widget.libraryStore,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: widget.libraryStore.effectiveGalleryTheme(),
                  photo: entry.photo,
                  ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
                ),
                excludeAlbumId: entry.album.albumId,
              );
              if (targetId != null) {
                widget.libraryStore.movePhotos(
                  fromAlbumId: entry.album.albumId,
                  toAlbumId: targetId,
                  photoIds: <String>[entry.photo.id],
                );
              }
            },
          );
        },
      ),
    );
  }

  Future<void> _playMemory(AlbumModel album) async {
    if (album.photos.isEmpty) {
      GlassToast.show(
        context,
        '请先往这本相册里添加照片哦',
        theme: AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: widget.libraryStore.effectiveGalleryTheme(),
          ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
        ),
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: album,
          store: widget.interactionStore,
          libraryStore: widget.libraryStore,
        ),
      ),
    );
  }

  Future<void> _showAlbumMoreMenu(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final bool isCouplePaired = widget.coupleSpaceStore?.isPaired == true;
    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      title: album.title,
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.85,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                leading: Icon(Icons.edit_outlined, color: theme.accent),
                title: Text(
                  '编辑相册名称 / 分类 / 封面',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('edit'),
              ),
              if (album.coverPhotoOrNull != null) ...<Widget>[
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('album_cover_crop_action'),
                  leading: Icon(Icons.crop_rounded, color: theme.accent),
                  title: Text(
                    '调整封面构图',
                    style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                  ),
                  subtitle: Text(
                    album.hasCustomCoverCrop
                        ? '已自定义构图 · 轻点拖动微调'
                        : '拖动与缩放，无损对齐主画报与分册封面',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  onTap: () => Navigator.of(sheetCtx).pop('cover_crop'),
                ),
              ],
              if (album.photos.length >= 2) ...<Widget>[
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('album_more_reorder_tile'),
                  leading: Icon(
                    Icons.drag_indicator_rounded,
                    color: theme.accent,
                  ),
                  title: Text(
                    _isReordering ? '退出拖拽排序' : '长按拖拽自定义排序',
                    style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                  ),
                  subtitle: Text(
                    album.customOrderEnabled
                        ? '当前：自定义顺序 · 可一键恢复按时间排序'
                        : '当前：按时间排序 · 长按照片浮起互换位置',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  onTap: () => Navigator.of(sheetCtx).pop('toggle_reorder'),
                ),
              ],
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_more_bgm_tile'),
                leading: Icon(Icons.music_note_rounded, color: theme.accent),
                title: Text(
                  '剧场配乐',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  album.hasCustomBgm
                      ? (album.bgmTitle?.trim().isNotEmpty == true
                            ? album.bgmTitle!.trim()
                            : '专属配乐')
                      : '默认 · 海浪轻语',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('bgm'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_more_play_tile'),
                leading: Icon(
                  Icons.play_circle_outline_rounded,
                  color: theme.accent,
                ),
                title: Text(
                  '放映这本相册',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('play'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_more_wax_envelope_tile'),
                leading: Icon(
                  Icons.mark_email_unread_outlined,
                  color: theme.accent,
                ),
                title: Text(
                  isCouplePaired ? '封缄寄给 TA（火漆信封）' : '封缄火漆信封（打包分享）',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '打包本册照片、悄悄话与配乐离线分享',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('wax_envelope'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_quick_triage_tile'),
                leading: Icon(Icons.bolt_rounded, color: theme.accent),
                title: Text(
                  '闪电筛图',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '左滑待删 · 右滑保留 · 上滑心动',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('triage'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(Icons.checklist_rounded, color: theme.accent),
                title: Text(
                  '批量管理相册内照片',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('select'),
              ),
              if (album.photos.isNotEmpty) ...<Widget>[
                ListTile(
                  key: const Key('album_guest_showcase_tile'),
                  leading: Icon(Icons.lock_outline_rounded, color: theme.accent),
                  title: Text('借人看图锁定',
                      style: ThemeTypography.bodyStyle(color: theme.textPrimary)),
                  subtitle: Text('只展示本相册的照片',
                      style: ThemeTypography.metaStyle(fontSize: 12, color: theme.textSecondary)),
                  onTap: () => Navigator.of(sheetCtx).pop('guest_showcase'),
                ),
                Divider(height: 1, color: theme.dividerColor),
              ],
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: theme.dangerColor,
                ),
                title: Text(
                  '删除整本相册',
                  style: ThemeTypography.bodyStyle(color: theme.dangerColor),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('delete'),
              ),
            ],
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'guest_showcase') {
      await GuestShowcaseLockController.instance.begin(
        context, library: widget.libraryStore, couple: widget.coupleSpaceStore,
        albumId: album.albumId,
      );
      return;
    }
    if (action == 'toggle_reorder') {
      _toggleReorderMode(album, theme);
      return;
    }
    if (action == 'edit') {
      if (!_guardCuratorMutation(
        album,
        theme,
        actionLabel: '编辑相册信息',
      )) {
        return;
      }
      await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        existingAlbum: album,
      );
    } else if (action == 'cover_crop') {
      await _openCoverCropSheet(album, theme);
    } else if (action == 'bgm') {
      await _showAlbumBgmSheet(album, theme);
    } else if (action == 'play') {
      await _playMemory(album);
    } else if (action == 'wax_envelope') {
      final latestAlbum = widget.libraryStore.albumById(album.albumId) ?? album;
      if (latestAlbum.photos.isEmpty) {
        GlassToast.show(
          context,
          isCouplePaired
              ? '请先往这本相册里添加照片后再封缄寄出哦'
              : '请先往这本相册里添加照片后再封缄打包分享哦',
          theme: theme,
          icon: Icons.photo_library_outlined,
        );
        return;
      }
      await showWaxEnvelopeExportSheet(
        context,
        theme: theme,
        album: latestAlbum,
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        isPaired: isCouplePaired,
      );
    } else if (action == 'triage') {
      await _openQuickTriage(album, theme);
    } else if (action == 'select') {
      setState(() {
        _isSelecting = true;
        _selectedPhotoIds.clear();
      });
    } else if (action == 'delete') {
      if (!_guardCuratorMutation(
        album,
        theme,
        actionLabel: '删除整本相册',
      )) {
        return;
      }
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          title: Text('删除「${album.title}」？',
              style: TextStyle(color: theme.textPrimary, fontSize: 17)),
          content: Text(
            '相册内 ${album.photos.length} 帧记录将移入 30 天回收站，30 天内随时可恢复。',
            style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(false);
              },
              child: Text('取消', style: TextStyle(color: theme.textSecondary)),
            ),
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(true);
              },
              child: Text('删除',
                  style: TextStyle(color: theme.dangerColor)),
            ),
          ],
        ),
      );
      if (confirm == true && mounted) {
        if (_isTrashBusy) return;
        _isTrashBusy = true;
        final messenger = ScaffoldMessenger.maybeOf(context);
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        try {
          final batchId = await widget.libraryStore.softDeleteAlbum(
            album.albumId,
          );
          if (!mounted) return;
          if (batchId == null) {
            GlassToast.show(
              context,
              '该相册已变化，请稍后重试',
              theme: theme,
              icon: Icons.info_outline_rounded,
            );
            return;
          }
          V3HapticsBridge.trigger('glass_switch');
          _showTrashUndoBar(
            messenger: messenger,
            theme: theme,
            message: '已将「${album.title}」移入 30 天回收站',
            batchId: batchId,
            bottomMargin: safeBottom + 78,
          );
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        } catch (error) {
          if (!mounted) return;
          GlassToast.show(
            context,
            _describeTrashFailure(
              error,
              fallback: '删除相册失败，原相册已保留，请重试',
            ),
            theme: theme,
            icon: Icons.error_outline_rounded,
          );
        } finally {
          _isTrashBusy = false;
        }
      }
    }
  }

  Future<void> _openQuickTriage(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (!_guardCuratorMutation(
      album,
      theme,
      actionLabel: '快筛删除相册内照片',
    )) {
      return;
    }
    if (album.photos.isEmpty) {
      GlassToast.show(
        context,
        '请先往这本相册里添加照片哦',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    final result = await Navigator.of(context).push<QuickTriageResult?>(
      GalleryPageRoute<QuickTriageResult?>(
        builder: (_) => QuickTriagePage(
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
    if (!mounted || result == null || !result.hasDeletedBatch) return;
    final latestAlbum = widget.libraryStore.albumById(album.albumId);
    final remainingMotion = latestAlbum == null
        ? 0
        : widget.libraryStore
              .photosInAlbumFiltered(album.albumId, onlyMotion: true)
              .length;
    if (_photoFilter == AlbumPhotoFilter.motion && remainingMotion == 0) {
      setState(() {
        _photoFilter = AlbumPhotoFilter.all;
      });
    }
    _showTrashUndoBar(
      messenger: ScaffoldMessenger.maybeOf(context),
      theme: theme,
      message: '已将 ${result.deletedCount} 张照片移入 30 天回收站',
      batchId: result.deletedBatchId!,
      bottomMargin: MediaQuery.paddingOf(context).bottom + 78,
    );
  }

  Future<void> _openCompareSelected(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.length != 2) return;
    final selected = album.photos
        .where((p) => _selectedPhotoIds.contains(p.id))
        .toList(growable: false);
    if (selected.length != 2) return;
    V3HapticsBridge.trigger('light_tap');
    String? eliminatedBatchId;
    String? eliminatedPhotoId;
    await Navigator.of(context).push<PhotoItem?>(
      GalleryPageRoute<PhotoItem?>(
        builder: (_) => PhotoComparePage(
          photoA: selected[0],
          photoB: selected[1],
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          onEliminate: (target) async {
            if (!_guardCuratorMutation(
              album,
              theme,
              actionLabel: '删除相册内照片',
            )) {
              return;
            }
            final batchId = await widget.libraryStore.softDeletePhotos(
              albumId: album.albumId,
              photoIds: <String>[target.id],
            );
            if (batchId == null) {
              throw const AlbumDeletionException(
                committed: false,
                cause: 'photo_not_found',
              );
            }
            eliminatedBatchId = batchId;
            eliminatedPhotoId = target.id;
          },
        ),
      ),
    );
    if (!mounted) return;
    if (eliminatedBatchId == null || eliminatedPhotoId == null) return;
    final latestAlbum = widget.libraryStore.albumById(album.albumId);
    final validIds =
        latestAlbum?.photos.map((p) => p.id).toSet() ?? const <String>{};
    final remainingMotion = latestAlbum == null
        ? 0
        : widget.libraryStore
              .photosInAlbumFiltered(album.albumId, onlyMotion: true)
              .length;
    setState(() {
      _selectedPhotoIds.remove(eliminatedPhotoId);
      _selectedPhotoIds.removeWhere((id) => !validIds.contains(id));
      if (_selectedPhotoIds.isEmpty) {
        _isSelecting = false;
      }
      if (_photoFilter == AlbumPhotoFilter.motion && remainingMotion == 0) {
        _photoFilter = AlbumPhotoFilter.all;
      }
    });
    V3HapticsBridge.trigger('glass_switch');
    _showTrashUndoBar(
      messenger: ScaffoldMessenger.maybeOf(context),
      theme: theme,
      message: '已将淘汰照片移入 30 天回收站',
      batchId: eliminatedBatchId!,
      bottomMargin: MediaQuery.paddingOf(context).bottom + 78,
    );
  }

  Future<void> _moveSelectedPhotosToVault(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty || _isVaultBusy) return;
    if (!_guardCuratorMutation(
      album,
      theme,
      actionLabel: '将照片移入隐私暗室',
    )) {
      return;
    }
    final vaultStore = VaultScope.readMaybeOf(context);
    if (vaultStore == null) {
      GlassToast.show(
        context,
        '当前环境暂未启用隐私暗室',
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }
    _isVaultBusy = true;
    try {
      if (!vaultStore.isUnlocked) {
        V3HapticsBridge.trigger('light_tap');
        await Navigator.of(context).push<bool>(
          GalleryPageRoute<bool>(
            builder: (_) => VaultGatePage(
              libraryStore: widget.libraryStore,
              interactionStore: widget.interactionStore,
              vaultStore: vaultStore,
              popOnUnlock: true,
            ),
          ),
        );
        if (!mounted || !vaultStore.isUnlocked) return;
      }
      final ids = _selectedPhotoIds.toList(growable: false);
      if (ids.isEmpty) return;
      final result = await vaultStore.movePhotosToVaultDetailed(
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        sourceAlbumId: album.albumId,
        photoIds: ids,
      );
      if (!mounted) return;
      if (result.isFailed) {
        final errorText =
            (result.errorCode != null && result.errorCode!.trim().isNotEmpty)
            ? DiagnosticLogService.describeStructuredError(result.errorCode)
            : (result.message.trim().isNotEmpty
                  ? result.message.trim()
                  : '移入隐私暗室失败，请稍后重试');
        GlassToast.show(
          context,
          errorText,
          theme: theme,
          icon: Icons.lock_outline_rounded,
        );
        return;
      }
      if (result.isCompleted && result.count == 0) {
        GlassToast.show(
          context,
          '仅支持将本机导入的照片移入隐私暗室',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      if (result.isInProgress) {
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          '迁移尚在处理，将在重试或解锁后自动完成',
          theme: theme,
          icon: Icons.hourglass_top_rounded,
          duration: const Duration(milliseconds: 2400),
        );
      } else {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已移入隐私暗室（${result.count} 张）',
          theme: theme,
          icon: Icons.lock_rounded,
        );
      }
      if (widget.libraryStore.albumById(album.albumId) == null) {
        if (Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
        return;
      }
      final remainingMotion = widget.libraryStore
          .photosInAlbumFiltered(album.albumId, onlyMotion: true)
          .length;
      setState(() {
        _selectedPhotoIds.clear();
        _isSelecting = false;
        if (_photoFilter == AlbumPhotoFilter.motion && remainingMotion == 0) {
          _photoFilter = AlbumPhotoFilter.all;
        }
      });
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        error.code == 'busy'
            ? '暗室操作正在进行，请稍候'
            : DiagnosticLogService.describeStructuredError(error.code),
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      final last = vaultStore.lastTransferResult;
      final errorText =
          (last?.errorCode != null && last!.errorCode!.trim().isNotEmpty)
          ? DiagnosticLogService.describeStructuredError(last.errorCode)
          : (last != null && last.message.trim().isNotEmpty
                ? last.message.trim()
                : '移入隐私暗室未完成，原相册已完整保留');
      GlassToast.show(
        context,
        errorText,
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
    } finally {
      _isVaultBusy = false;
    }
  }

  String _describeTrashFailure(Object error, {required String fallback}) {
    if (error is AlbumDeletionException) {
      if (error.message != null && error.message!.trim().isNotEmpty) {
        return error.message!.trim();
      }
      final cause = error.cause;
      if (cause is String && cause.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause);
      }
      if (cause is StorageFreezeException &&
          cause.errorCode != null &&
          cause.errorCode!.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause.errorCode);
      }
      return error.displayMessage;
    }
    if (error is StorageFreezeException &&
        error.errorCode != null &&
        error.errorCode!.trim().isNotEmpty) {
      return DiagnosticLogService.describeStructuredError(error.errorCode);
    }
    return fallback;
  }

  /// V11.1 策展人守护校验：已配对且本册为策展人守护模式、且本机非策展人时温柔拦截删除与改序。
  bool _guardCuratorMutation(
    AlbumModel album,
    AdaptivePhotoTheme theme, {
    required String actionLabel,
  }) {
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) return true;
    final SharedAlbumMeta? meta = coupleStore.mergeEngine.albums[album.albumId];
    if (meta == null || meta.collabMode != AlbumCollabMode.curatorGuarded) {
      return true;
    }
    final String curatorId = meta.curatorMemberId.trim();
    if (curatorId.isEmpty || curatorId == coupleStore.myMemberId) {
      return true;
    }
    final String? curatorName = coupleStore.space
        .findMember(curatorId)
        ?.displayName
        .trim();
    final String who =
        (curatorName != null && curatorName.isNotEmpty) ? curatorName : '策展人';
    HapticsService.instance.trigger(HapticCue.glassSwitch);
    GlassToast.show(
      context,
      '本相册已开启策展人守护，仅 $who 可$actionLabel哦',
      theme: theme,
      icon: Icons.shield_outlined,
    );
    return false;
  }

  String _rawCoupleLabelFor(AlbumModel album) {
    final trimmed = album.coupleLabel.trim();
    return trimmed.isNotEmpty ? trimmed : widget.libraryStore.coupleLabel;
  }

  String _displayCoverDateAndLabel(AlbumModel album) {
    final coupleStore = widget.coupleSpaceStore;
    final bool isPaired = coupleStore?.isPaired == true;
    final String raw = _rawCoupleLabelFor(album);
    if (isPaired) {
      final label = CoupleLabelParser.displayLabelForMode(
        raw,
        isPaired: true,
        selfNameOverride: coupleStore?.space.me?.displayName,
        partnerNameOverride: coupleStore?.space.partner?.displayName,
      );
      return '${album.date} · $label';
    }
    final soloName = CoupleLabelParser.soloNameOf(raw);
    if (soloName.isEmpty || soloName == CoupleLabelParser.defaultSelfName) {
      return album.date;
    }
    return '${album.date} · $soloName';
  }

  AlbumModel _albumForTabletPortraitHero(AlbumModel album) {
    final coupleStore = widget.coupleSpaceStore;
    final bool isPaired = coupleStore?.isPaired == true;
    final String nextLabel = CoupleLabelParser.displayLabelForMode(
      _rawCoupleLabelFor(album),
      isPaired: isPaired,
      selfNameOverride: isPaired ? coupleStore?.space.me?.displayName : null,
      partnerNameOverride:
          isPaired ? coupleStore?.space.partner?.displayName : null,
      soloFallback: '我的画册',
    );
    if (nextLabel == album.coupleLabel) return album;
    return album.copyWith(coupleLabel: nextLabel);
  }

  AlbumModel _albumForTabletSplitView(AlbumModel album) {
    final coupleStore = widget.coupleSpaceStore;
    final bool isPaired = coupleStore?.isPaired == true;
    final String raw = _rawCoupleLabelFor(album);
    if (isPaired) {
      final nextLabel = CoupleLabelParser.displayLabelForMode(
        raw,
        isPaired: true,
        selfNameOverride: coupleStore?.space.me?.displayName,
        partnerNameOverride: coupleStore?.space.partner?.displayName,
      );
      return nextLabel == album.coupleLabel
          ? album
          : album.copyWith(coupleLabel: nextLabel);
    }
    final soloName = CoupleLabelParser.soloNameOf(raw);
    final String splitLabel =
        (soloName.isEmpty || soloName == CoupleLabelParser.defaultSelfName)
        ? '${CoupleLabelParser.defaultSelfName} ${CoupleLabelParser.defaultConnector} ${CoupleLabelParser.defaultPartnerName}'
        : soloName;
    return splitLabel == album.coupleLabel
        ? album
        : album.copyWith(coupleLabel: splitLabel);
  }

  PhotoItem? _findPhotoForTriage(AlbumModel album, String photoId) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return null;
    final coupleStore = widget.coupleSpaceStore;
    final String canonicalId =
        coupleStore?.mergeEngine.resolveCanonicalPhotoId(cleanId) ?? cleanId;
    final Set<String> candidateIds = <String>{cleanId, canonicalId};
    final latestAlbum = widget.libraryStore.albumById(album.albumId) ?? album;
    for (final photo in latestAlbum.photos) {
      final photoCanonical =
          coupleStore?.mergeEngine.resolveCanonicalPhotoId(photo.id) ??
          photo.id;
      if (candidateIds.contains(photo.id) ||
          candidateIds.contains(photoCanonical)) {
        return photo;
      }
    }
    for (final entry in widget.libraryStore.allPhotoEntries()) {
      final photoCanonical =
          coupleStore?.mergeEngine.resolveCanonicalPhotoId(entry.photo.id) ??
          entry.photo.id;
      if (candidateIds.contains(entry.photo.id) ||
          candidateIds.contains(photoCanonical)) {
        return entry.photo;
      }
    }
    return null;
  }

  Widget _buildTriagePhotoPreview(
    BuildContext context,
    AlbumModel album,
    String photoId,
    AdaptivePhotoTheme theme,
  ) {
    final photo = _findPhotoForTriage(album, photoId);
    if (photo == null) {
      return ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.photo_outlined,
            size: 28,
            color: theme.textSecondary.withValues(alpha: 0.72),
          ),
        ),
      );
    }
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final double width = MediaQuery.sizeOf(context).width * 0.72;
    return Image(
      image: PhotoImageProviders.stillForTier(
        photo.assetPath,
        tier: PhotoDecodeTier.editorialCard,
        logicalScreenWidth: width,
        devicePixelRatio: dpr,
        isAnimated: photo.isAnimatedImage,
        sha256: photo.sha256,
      ),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            size: 26,
            color: theme.textSecondary.withValues(alpha: 0.72),
          ),
        ),
      ),
    );
  }

  Future<MatchTriageAlbumCreateResult> _createMatchedAlbumFromTriage(
    AlbumModel sourceAlbum,
    List<String> photoIds,
  ) async {
    if (_triageMutationBusy) {
      return const MatchTriageAlbumCreateResult(
        savedCount: 0,
        errorMessage: '正在处理上一项操作，请稍候重试',
      );
    }
    _triageMutationBusy = true;
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final selectedPhotos = <PhotoItem>[];
      final seenPaths = <String>{};
      for (int i = 0; i < photoIds.length; i++) {
        final photo = _findPhotoForTriage(sourceAlbum, photoIds[i]);
        if (photo == null) continue;
        if (!seenPaths.add(photo.assetPath)) continue;
        selectedPhotos.add(
          photo.copyWith(id: '${photo.id}_match_${nowMs}_$i'),
        );
      }
      if (selectedPhotos.isEmpty) {
        return const MatchTriageAlbumCreateResult(
          savedCount: 0,
          errorMessage: '未找到可保存的本地照片，请稍后重试',
        );
      }
      final created = await widget.libraryStore.createAlbumAndFlush(
        title: '${sourceAlbum.title} · 默契精选',
        subtitle: '双人默契挑图精选 ${selectedPhotos.length} 帧',
        category: sourceAlbum.category,
        initialPhotos: selectedPhotos,
      );
      if (mounted) {
        V3HapticsBridge.trigger('heart_bloom');
      }
      return MatchTriageAlbumCreateResult(
        savedCount: created.photos.length,
        albumTitle: created.title,
      );
    } catch (_) {
      return const MatchTriageAlbumCreateResult(
        savedCount: 0,
        errorMessage: '精选相册保存失败，请检查存储空间后重试',
      );
    } finally {
      _triageMutationBusy = false;
    }
  }

  Future<int> _starMatchedPhotosFromTriage(
    AlbumModel sourceAlbum,
    List<String> photoIds,
  ) async {
    if (_triageMutationBusy) return -1;
    _triageMutationBusy = true;
    try {
      final bridge = widget.coupleLibraryBridge;
      final coupleStore = widget.coupleSpaceStore;
      int starred = 0;
      for (final pid in photoIds) {
        final photo = _findPhotoForTriage(sourceAlbum, pid);
        final targetPhotoId = photo?.id ?? pid;
        if (bridge != null) {
          if (photo == null && !bridge.isSyncActive) {
            continue;
          }
          await bridge.toggleFavoriteHeart(
            albumId: sourceAlbum.albumId,
            photoId: targetPhotoId,
            liked: true,
          );
          starred += 1;
        } else {
          if (photo == null &&
              (coupleStore == null || !coupleStore.isPaired)) {
            continue;
          }
          if (photo != null &&
              widget.interactionStore.extraHeartsFor(targetPhotoId) <= 0) {
            widget.interactionStore.addHeart(targetPhotoId);
          }
          if (coupleStore != null && coupleStore.isPaired) {
            await coupleStore.toggleDualHeart(
              photoId: targetPhotoId,
              liked: true,
            );
          }
          starred += 1;
        }
      }
      if (starred > 0) {
        await widget.interactionStore.flush();
        if (mounted) {
          V3HapticsBridge.trigger('heart_bloom');
        }
      }
      return starred;
    } finally {
      _triageMutationBusy = false;
    }
  }

  void _toggleReorderMode(AlbumModel album, AdaptivePhotoTheme theme) {
    if (album.photos.length < 2) return;
    if (!_isReordering &&
        !_guardCuratorMutation(
          album,
          theme,
          actionLabel: '调整相册排序',
        )) {
      return;
    }
    HapticsService.instance.trigger(HapticCue.glassSwitch);
    setState(() {
      _isReordering = !_isReordering;
      if (_isReordering) {
        _layoutMode = AlbumLayoutMode.grid;
        _photoFilter = AlbumPhotoFilter.all;
        _isSelecting = false;
        _selectedPhotoIds.clear();
      }
    });
  }

  void _resetOrderToChronological(AlbumModel album, AdaptivePhotoTheme theme) {
    if (!_guardCuratorMutation(
      album,
      theme,
      actionLabel: '调整相册排序',
    )) {
      return;
    }
    HapticsService.instance.trigger(HapticCue.glassSwitch);
    widget.libraryStore.resetAlbumPhotoOrderToChronological(album.albumId);
    if (_isReordering) {
      setState(() => _isReordering = false);
    }
    GlassToast.show(
      context,
      '已恢复按拍摄时间排序',
      theme: theme,
      icon: Icons.schedule_rounded,
    );
  }

  void _showTrashUndoBar({
    required ScaffoldMessengerState? messenger,
    required AdaptivePhotoTheme theme,
    required String message,
    required String batchId,
    required double bottomMargin,
  }) {
    if (!mounted) return;
    final BuildContext toastCtx = context;
    var undoRunning = false;
    GlassToast.show(
      toastCtx,
      message,
      theme: theme,
      icon: Icons.delete_outline_rounded,
      duration: const Duration(seconds: 5),
      toastKey: const Key('trash_undo_snackbar'),
      actionKey: const Key('trash_undo_action_btn'),
      actionLabel: '撤销',
      onAction: () {
        if (undoRunning) return;
        undoRunning = true;
        V3HapticsBridge.trigger('light_tap');
        unawaited(() async {
          try {
            final restored = await widget.libraryStore.restoreTrashBatch(
              batchId,
            );
            if (restored > 0) {
              V3HapticsBridge.trigger('heart_bloom');
              if (mounted) {
                GlassToast.show(
                  context,
                  '已撤销删除，恢复 $restored 张照片',
                  theme: theme,
                  icon: Icons.restore_rounded,
                );
              }
            }
          } catch (error) {
            if (mounted) {
              GlassToast.show(
                context,
                _describeTrashFailure(
                  error,
                  fallback: '撤销恢复失败，请稍后重试或前往回收站恢复',
                ),
                theme: theme,
                icon: Icons.error_outline_rounded,
              );
            }
          } finally {
            undoRunning = false;
          }
        }());
      },
    );
  }

  Future<void> _showAlbumBgmSheet(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_pickingAudio) {
      GlassToast.show(
        context,
        '正在读取背景音乐，请稍候…',
        theme: theme,
        icon: Icons.music_note_rounded,
      );
      return;
    }
    final currentTitle = album.hasCustomBgm
        ? (album.bgmTitle?.trim().isNotEmpty == true
            ? album.bgmTitle!.trim()
            : '专属配乐')
        : '默认 · 海浪轻语';

    final choice = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('album_bgm_sheet'),
      title: '剧场配乐',
      subtitle: '当前：$currentTitle',
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.72,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_bgm_pick_btn'),
                leading: Icon(
                  Icons.library_music_outlined,
                  color: theme.accent,
                ),
                title: Text(
                  '选择本地音乐',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '支持 MP3 / M4A / FLAC / WAV 等常见音频',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 11.5,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('pick'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_bgm_clear_btn'),
                leading: Icon(
                  Icons.waves_rounded,
                  color: album.hasCustomBgm ? theme.accent : theme.textSecondary,
                ),
                title: Text(
                  '恢复默认海浪音',
                  style: ThemeTypography.bodyStyle(
                    color: album.hasCustomBgm
                        ? theme.textPrimary
                        : theme.textSecondary,
                  ),
                ),
                trailing: album.hasCustomBgm
                    ? null
                    : Text(
                        '使用中',
                        style: ThemeTypography.metaStyle(
                          fontSize: 11.5,
                          color: theme.textSecondary,
                        ),
                      ),
                onTap: () => Navigator.of(sheetCtx).pop('clear'),
              ),
            ],
          ),
        );
      },
    );

    if (!mounted || choice == null) return;
    if (choice == 'pick') {
      if (_pickingAudio) return;
      setState(() => _pickingAudio = true);
      try {
        final res = await MediaImportService.instance.pickAudio();
        final pickedPath = res.path;
        if (!mounted) {
          if (res.status == AudioPickStatus.success &&
              pickedPath != null &&
              pickedPath.isNotEmpty &&
              !widget.libraryStore.containsMediaPath(pickedPath)) {
            unawaited(MediaImportService.instance.deleteLocalFile(pickedPath));
          }
          return;
        }
        if (res.status == AudioPickStatus.cancelled) return;
        if (res.status == AudioPickStatus.success &&
            pickedPath != null &&
            pickedPath.isNotEmpty) {
          if (widget.libraryStore.albumById(album.albumId) == null) {
            if (!widget.libraryStore.containsMediaPath(pickedPath)) {
              unawaited(MediaImportService.instance.deleteLocalFile(pickedPath));
            }
            return;
          }
          final title = res.title?.trim().isNotEmpty == true
              ? res.title!.trim()
              : '专属配乐';
          widget.libraryStore.updateAlbum(
            albumId: album.albumId,
            bgmPath: pickedPath,
            bgmTitle: title,
          );
          V3HapticsBridge.trigger('heart_bloom');
          GlassToast.show(
            context,
            '已设置剧场配乐 · $title',
            theme: theme,
            icon: Icons.music_note_rounded,
          );
        } else {
          GlassToast.show(
            context,
            DiagnosticLogService.describeStructuredError(res.errorCode),
            theme: theme,
            icon: Icons.error_outline_rounded,
          );
        }
      } finally {
        if (mounted) {
          setState(() => _pickingAudio = false);
        } else {
          _pickingAudio = false;
        }
      }
    } else if (choice == 'clear') {
      final latestAlbum = widget.libraryStore.albumById(album.albumId);
      if (latestAlbum != null && latestAlbum.hasCustomBgm) {
        widget.libraryStore.updateAlbum(
          albumId: album.albumId,
          clearBgm: true,
        );
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          '已恢复默认海浪音',
          theme: theme,
          icon: Icons.waves_rounded,
        );
      }
    }
  }

  Future<void> _moveSelectedPhotos(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty) return;
    if (!_guardCuratorMutation(
      album,
      theme,
      actionLabel: '移动相册内照片',
    )) {
      return;
    }
    final targetId = await showMovePhotosSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
      excludeAlbumId: album.albumId,
    );
    if (targetId == null || !mounted) return;
    widget.libraryStore.movePhotos(
      fromAlbumId: album.albumId,
      toAlbumId: targetId,
      photoIds: _selectedPhotoIds.toList(growable: false),
    );
    final remainingMotion = widget.libraryStore
        .photosInAlbumFiltered(album.albumId, onlyMotion: true)
        .length;
    setState(() {
      _selectedPhotoIds.clear();
      _isSelecting = false;
      if (_photoFilter == AlbumPhotoFilter.motion && remainingMotion == 0) {
        _photoFilter = AlbumPhotoFilter.all;
      }
    });
    _scheduleSyncHeaderPinned();
    V3HapticsBridge.trigger('heart_bloom');
  }

  Future<void> _batchEditSelectedPhotos(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty) return;
    if (!_guardCuratorMutation(
      album,
      theme,
      actionLabel: '批量编辑照片信息',
    )) {
      return;
    }
    final firstSelected = album.photos
        .where((p) => _selectedPhotoIds.contains(p.id))
        .firstOrNull;
    final result = await showBatchEditPhotosMetaDialog(
      context,
      theme: theme,
      selectedCount: _selectedPhotoIds.length,
      initialDateLabel: firstSelected?.dateLabel,
    );
    if (result == null || !mounted) return;
    if (result.location == null && result.dateLabel == null) {
      GlassToast.show(
        context,
        '未填写地点或日期，已保留当前选区',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    final updated = widget.libraryStore.batchUpdatePhotosMeta(
      albumPhotoIds: <String, List<String>>{
        album.albumId: _selectedPhotoIds.toList(growable: false),
      },
      location: result.location,
      dateLabel: result.dateLabel,
    );
    if (updated <= 0) {
      GlassToast.show(
        context,
        '未修改任何字段，已保留当前选区',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    setState(() {
      _selectedPhotoIds.clear();
      _isSelecting = false;
    });
    V3HapticsBridge.trigger('glass_switch');
    GlassToast.show(
      context,
      '已更新 $updated 张照片信息',
      theme: theme,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  Future<void> _deleteSelectedPhotos(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_deleteFlowBusy || _isTrashBusy || _selectedPhotoIds.isEmpty) return;
    _deleteFlowBusy = true;
    try {
      await _deleteSelectedPhotosLocked(album, theme);
    } finally {
      _deleteFlowBusy = false;
    }
  }

  Future<void> _deleteSelectedPhotosLocked(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty) return;
    if (!_guardCuratorMutation(
      album,
      theme,
      actionLabel: '删除相册内照片',
    )) {
      return;
    }
    final count = _selectedPhotoIds.length;
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    final bool isCouplePaired = coupleStore != null && coupleStore.isPaired;
    final List<String> selectedIdsList = _selectedPhotoIds.toList(
      growable: false,
    );
    final List<String> partnerProtectedIds = isCouplePaired
        ? selectedIdsList
              .where((id) => coupleStore.dualHeartStateOf(id).includesPartner)
              .toList(growable: false)
        : const <String>[];

    if (partnerProtectedIds.isNotEmpty) {
      final decision = await showGalleryModalSheet<String>(
        context: context,
        theme: theme,
        sheetKey: const Key('album_favorite_lock_sheet'),
        title: 'Ta 也珍藏了这里的照片',
        subtitle:
            '所选照片中有 ${partnerProtectedIds.length} 张被伴侣点亮喜欢或设为双人挚爱。建议仅在你这边隐藏，把珍藏留给 Ta。',
        builder: (sheetCtx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SpringPressable(
              key: const Key('album_favorite_lock_hide_btn'),
              onTap: () {
                if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                Navigator.of(sheetCtx).pop('hide_for_me');
              },
              borderRadius: 14,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: theme.controlActiveBg,
                ),
                alignment: Alignment.center,
                child: Text(
                  '改为仅在我这里隐藏（保留给 Ta）',
                  style: ThemeTypography.bodyStyle(
                    color: theme.controlActiveFg,
                    fontSize: 13.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SpringPressable(
              key: const Key('album_favorite_lock_trash_btn'),
              onTap: () {
                if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                Navigator.of(sheetCtx).pop('trash_anyway');
              },
              borderRadius: 14,
              rippleColor: theme.dangerColor,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: theme.surfaceSecondary,
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  '仍移入 30 天共同回收站',
                  style: ThemeTypography.bodyStyle(
                    color: theme.dangerColor,
                    fontSize: 13.4,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      if (!mounted || decision == null) return;
      if (decision == 'hide_for_me') {
        if (_isTrashBusy || coupleStore == null) return;
        _isTrashBusy = true;
        try {
          for (final id in selectedIdsList) {
            await coupleStore.hidePhotoForMeOnly(photoId: id, hidden: true);
          }
          if (!mounted) return;
          setState(() {
            _selectedPhotoIds.clear();
            _isSelecting = false;
          });
          GlassToast.show(
            context,
            '已仅在你这里隐藏 $count 张照片，伴侣珍藏完整保留',
            theme: theme,
            icon: Icons.visibility_off_outlined,
          );
        } catch (error) {
          if (mounted) {
            GlassToast.show(
              context,
              _describeTrashFailure(
                error,
                fallback: '隐藏照片失败，原照片已保留，请稍后重试',
              ),
              theme: theme,
              icon: Icons.error_outline_rounded,
            );
          }
        } finally {
          _isTrashBusy = false;
        }
        return;
      }
    }

    final ok = partnerProtectedIds.isNotEmpty
        ? true
        : await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: theme.paperFrameBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text('删除这 $count 张照片？',
            style: TextStyle(color: theme.textPrimary, fontSize: 17)),
        content: Text(
          '它们将移入 30 天回收站，30 天内可随时恢复。',
          style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () {
              if (ModalRoute.of(dCtx)?.isCurrent != true) return;
              Navigator.of(dCtx).pop(false);
            },
            child: Text('取消', style: TextStyle(color: theme.textSecondary)),
          ),
          TextButton(
            onPressed: () {
              if (ModalRoute.of(dCtx)?.isCurrent != true) return;
              Navigator.of(dCtx).pop(true);
            },
            child:
                Text('确认删除', style: TextStyle(color: theme.dangerColor)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || _isTrashBusy) return;
    _isTrashBusy = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final ids = _selectedPhotoIds.toList(growable: false);
    try {
      final batchId = await widget.libraryStore.softDeletePhotos(
        albumId: album.albumId,
        photoIds: ids,
      );
      if (!mounted) return;
      if (batchId == null) {
        GlassToast.show(
          context,
          '选中照片列表已变化，请重新选择后重试',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      final remainingMotion = widget.libraryStore
          .photosInAlbumFiltered(album.albumId, onlyMotion: true)
          .length;
      setState(() {
        _selectedPhotoIds.clear();
        _isSelecting = false;
        if (_photoFilter == AlbumPhotoFilter.motion && remainingMotion == 0) {
          _photoFilter = AlbumPhotoFilter.all;
        }
      });
      _scheduleSyncHeaderPinned();
      V3HapticsBridge.trigger('glass_switch');
      _showTrashUndoBar(
        messenger: messenger,
        theme: theme,
        message: '已将 $count 张照片移入 30 天回收站',
        batchId: batchId,
        bottomMargin: safeBottom + 78,
      );
    } catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        _describeTrashFailure(
          error,
          fallback: '移入回收站失败，原照片已保留，请重试',
        ),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      _isTrashBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _storeListenable,
      builder: (context, _) {
        final album = widget.libraryStore.albumById(widget.albumId);
        final effectiveThemeId = widget.libraryStore.effectiveGalleryTheme();
        if (album == null) {
          final fallbackTheme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: effectiveThemeId,
            ambientTintEnabled: false,
          );
          return Theme(
            data: _materialThemeFor(fallbackTheme),
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: fallbackTheme.statusBarIconBrightness,
                statusBarBrightness:
                    fallbackTheme.isLight ? Brightness.light : Brightness.dark,
                systemNavigationBarColor: fallbackTheme.surfacePrimary,
                systemNavigationBarIconBrightness:
                    fallbackTheme.statusBarIconBrightness,
              ),
              child: Scaffold(
                backgroundColor: fallbackTheme.surfacePrimary,
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      '该相册已移除，点击返回',
                      style: TextStyle(color: fallbackTheme.textPrimary),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        final theme = AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: effectiveThemeId,
          ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
        );

        final int libRev = widget.libraryStore.libraryRevision;
        final int intRev = widget.interactionStore.interactionRevision;
        final bool albumChanged =
            libRev != _cachedLibRev || !identical(album, _cachedAlbumRef);
        final bool interactionChanged = intRev != _cachedIntRev;

        if (albumChanged) {
          _cachedMotionPhotos = List<PhotoItem>.unmodifiable(
            widget.libraryStore.photosInAlbumFiltered(
              album.albumId,
              onlyMotion: true,
            ),
          );
          // 修剪已删除/移出相册的过期 GlobalKey，防止删图后 Map 只增不减。
          if (_itemKeys.isNotEmpty) {
            final liveIds = <String>{for (final p in album.photos) p.id};
            _itemKeys.removeWhere((id, _) => !liveIds.contains(id));
          }
        }
        if (albumChanged || interactionChanged) {
          _cachedFeaturedPhotos = List<PhotoItem>.unmodifiable(
            album.photos.where(
              (p) => widget.interactionStore.isFeaturedPhoto(p.id),
            ),
          );
        }

        final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
        final bool isCouplePaired = coupleStore != null && coupleStore.isPaired;

        bool isHiddenForMe(PhotoItem p) {
          if (!isCouplePaired) return false;
          final canonical = coupleStore.mergeEngine.resolveCanonicalPhotoId(
            p.id,
          );
          final rec = coupleStore.mergeEngine.photos[canonical];
          return rec != null &&
              rec.hiddenByMemberIds.contains(coupleStore.myMemberId);
        }

        final List<PhotoItem> visibleAlbumPhotos = isCouplePaired
            ? album.photos
                  .where((p) => !isHiddenForMe(p))
                  .toList(growable: false)
            : album.photos;

        final motionPhotos = isCouplePaired
            ? _cachedMotionPhotos
                  .where((p) => !isHiddenForMe(p))
                  .toList(growable: false)
            : _cachedMotionPhotos;
        final featuredPhotos = isCouplePaired
            ? _cachedFeaturedPhotos
                  .where((p) => !isHiddenForMe(p))
                  .toList(growable: false)
            : _cachedFeaturedPhotos;
        final motionCount = motionPhotos.length;
        final featuredCount = featuredPhotos.length;
        final bool coupleOnlyFilter =
            _photoFilter == AlbumPhotoFilter.mineOnly ||
            _photoFilter == AlbumPhotoFilter.partnerOnly ||
            _photoFilter == AlbumPhotoFilter.mutualFavorite;
        final effectiveFilter =
            ((_photoFilter == AlbumPhotoFilter.motion && motionCount == 0) ||
                (coupleOnlyFilter && !isCouplePaired))
            ? AlbumPhotoFilter.all
            : _photoFilter;
        if ((_photoFilter == AlbumPhotoFilter.motion && motionCount == 0) ||
            (coupleOnlyFilter && !isCouplePaired)) {
          final staleFilter = _photoFilter;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _photoFilter == staleFilter) {
              setState(() {
                _photoFilter = AlbumPhotoFilter.all;
                _selectedPhotoIds.clear();
              });
            }
          });
        }
        final List<PhotoItem> filteredPhotos = switch (effectiveFilter) {
          AlbumPhotoFilter.all => visibleAlbumPhotos,
          AlbumPhotoFilter.featured => featuredPhotos,
          AlbumPhotoFilter.motion => motionPhotos,
          AlbumPhotoFilter.mineOnly => visibleAlbumPhotos
              .where((p) {
                if (!isCouplePaired) return true;
                final canonical = coupleStore.mergeEngine
                    .resolveCanonicalPhotoId(p.id);
                final rec = coupleStore.mergeEngine.photos[canonical];
                return rec == null ||
                    rec.addedByMemberId.isEmpty ||
                    rec.addedByMemberId == coupleStore.myMemberId;
              })
              .toList(growable: false),
          AlbumPhotoFilter.partnerOnly => visibleAlbumPhotos
              .where((p) {
                if (!isCouplePaired) return false;
                final canonical = coupleStore.mergeEngine
                    .resolveCanonicalPhotoId(p.id);
                final rec = coupleStore.mergeEngine.photos[canonical];
                return rec != null &&
                    rec.addedByMemberId.isNotEmpty &&
                    rec.addedByMemberId != coupleStore.myMemberId;
              })
              .toList(growable: false),
          AlbumPhotoFilter.mutualFavorite => visibleAlbumPhotos
              .where(
                (p) =>
                    isCouplePaired &&
                    coupleStore.dualHeartStateOf(p.id).isMutual,
              )
              .toList(growable: false),
        };
        final bool chapterByDayEnabled = album.chapterByDayEnabled;
        final String filteredPhotoSig = filteredPhotos.isEmpty
            ? '0'
            : '${filteredPhotos.length}:${filteredPhotos.first.id}:${filteredPhotos.last.id}';
        final String nextChapterSig =
            '${album.albumId}|$libRev|${effectiveFilter.name}|$chapterByDayEnabled|$isCouplePaired|$filteredPhotoSig|${effectiveFilter == AlbumPhotoFilter.featured ? intRev : 0}';
        final bool needsChapterRecompute =
            albumChanged ||
            _cachedFilterForChapters != effectiveFilter ||
            _cachedChapterSig != nextChapterSig;
        if (needsChapterRecompute) {
          _cachedLibRev = libRev;
          _cachedIntRev = intRev;
          _cachedAlbumRef = album;
          _cachedFilterForChapters = effectiveFilter;
          _cachedChapterSig = nextChapterSig;
          _cachedDayChapters =
              (chapterByDayEnabled && filteredPhotos.isNotEmpty)
              ? List<AlbumDayChapter>.unmodifiable(
                  AlbumDayChapterBuilder.build(
                    album,
                    photosOverride: filteredPhotos,
                  ),
                )
              : const <AlbumDayChapter>[];
          _cachedDisplayPhotos =
              (chapterByDayEnabled && _cachedDayChapters.isNotEmpty)
              ? List<PhotoItem>.unmodifiable(<PhotoItem>[
                  for (final chapter in _cachedDayChapters) ...chapter.photos,
                ])
              : filteredPhotos;
          // A revision can append photos without changing either tracked row.
          bool moved(_GridFocus row) =>
              row.index >= _cachedDisplayPhotos.length ||
              _cachedDisplayPhotos[row.index].id != row.id;
          final focus = _focus;
          if (focus != null && moved(focus) && !_retainHeldFocus(focus)) {
            _focus = null;
          }
          final settling = _settlingRow;
          if (settling != null && moved(settling)) {
            _settlingRow = null;
            _rowSettle.stop();
          }
          if (_chapterKeys.isNotEmpty) {
            final liveChapterKeys = <String>{
              for (final c in _cachedDayChapters) c.dateKey,
            };
            _chapterKeys.removeWhere((k, _) => !liveChapterKeys.contains(k));
          }
          if (_itemKeys.isNotEmpty) {
            final livePhotoIds = <String>{
              for (final p in _cachedDisplayPhotos) p.id,
            };
            _itemKeys.removeWhere((id, _) => !livePhotoIds.contains(id));
          }
        } else {
          _cachedLibRev = libRev;
          _cachedIntRev = intRev;
          _cachedAlbumRef = album;
        }

        final List<AlbumDayChapter> dayChapters = _cachedDayChapters;
        _lastChapters = dayChapters;
        _lastHasPhotosForSticky = album.photos.isNotEmpty;
        if (dayChapters.isEmpty) {
          if (_activeChapterIndex.value != 0) {
            _activeChapterIndex.value = 0;
          }
        } else if (_activeChapterIndex.value >= dayChapters.length) {
          _activeChapterIndex.value = dayChapters.length - 1;
        }
        final List<PhotoItem> displayPhotos = _cachedDisplayPhotos;

        if (album.photos.isEmpty && (_isSelecting || _isHeaderPinned)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final latestAlbum = widget.libraryStore.albumById(widget.albumId);
            final stillEmpty = latestAlbum == null || latestAlbum.photos.isEmpty;
            if (stillEmpty) {
              if (_isSelecting || _isHeaderPinned) {
                setState(() {
                  _isSelecting = false;
                  _selectedPhotoIds.clear();
                  _isHeaderPinned = false;
                });
              }
            } else {
              _syncHeaderPinnedFromPosition();
            }
          });
        } else if (displayPhotos.isEmpty && _isSelecting) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _isSelecting) {
              setState(() {
                _isSelecting = false;
                _selectedPhotoIds.clear();
              });
            }
          });
        }
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final screenSize = MediaQuery.sizeOf(context);
        final AppWindowSpec windowSpec = AppWindowSpec.of(context);
        final bool isTabletLandscape = windowSpec.useLeftNavRail;
        final bool isTabletPortrait =
            windowSpec.isTabletDevice && !isTabletLandscape;
        final double heroHeight = isTabletPortrait
            ? 176.0 + MediaQuery.paddingOf(context).top
            : (windowSpec.isCompactHeight
                  ? math.max(
                      (screenSize.height * 0.36).clamp(132.0, 172.0),
                      MediaQuery.paddingOf(context).top + 124.0,
                    )
                  : (screenSize.height * 0.45).clamp(245.0, 385.0));
        _lastHeroHeight = isTabletLandscape ? 0.0 : heroHeight;

        List<AlbumDayChapter> railDayChapters = dayChapters;
        if (isTabletLandscape && !chapterByDayEnabled) {
          final String nextRailSig =
              '${album.albumId}|$libRev|${effectiveFilter.name}|$filteredPhotoSig';
          if (_cachedRailChapterSig != nextRailSig) {
            _cachedRailChapterSig = nextRailSig;
            _cachedRailDayChapters = filteredPhotos.isEmpty
                ? const <AlbumDayChapter>[]
                : List<AlbumDayChapter>.unmodifiable(
                    AlbumDayChapterBuilder.build(
                      album,
                      photosOverride: filteredPhotos,
                    ),
                  );
          }
          railDayChapters = _cachedRailDayChapters;
        }

        final List<PinchZoomDetent<int>> activeGridDetents = _gridDetentsFor(
          windowSpec,
        );
        final int effectiveGridCols = _resolveEffectiveGridColumns(windowSpec);

        final bool effectivePinned =
            !isTabletLandscape && album.photos.isNotEmpty && _isHeaderPinned;
        final bool useLightStatusBar =
            !isTabletLandscape &&
            !isTabletPortrait &&
            !effectivePinned &&
            album.coverPhotoOrNull != null;

        final Widget? coupleCollabBadge = coupleStore != null
            ? Builder(
                builder: (badgeCtx) {
                  final SharedAlbumMeta? meta = isCouplePaired
                      ? coupleStore.mergeEngine.albums[album.albumId]
                      : null;
                  final bool isSealedSurprise =
                      isCouplePaired && meta?.isSealedSurprise == true;
                  final String badgeLabel = isSealedSurprise ? '惊喜筹备' : '共享';
                  return Semantics(
                    button: true,
                    label: isCouplePaired
                        ? '相册共享设置：$badgeLabel'
                        : '共享这本相册（连线另一半）',
                    child: SpringPressable(
                      key: const Key('album_couple_collab_badge'),
                      onTap: () => unawaited(
                        showAlbumCollabModeSheet(
                          badgeCtx,
                          store: coupleStore,
                          theme: theme,
                          albumId: album.albumId,
                          albumTitle: album.title,
                          coupleLibraryBridge: widget.coupleLibraryBridge,
                          onManageCoupleSpace: widget.onManageCoupleSpace,
                        ),
                      ),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.accentSoft,
                          border: Border.all(
                            color: theme.accent.withValues(alpha: 0.36),
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              isSealedSurprise
                                  ? Icons.card_giftcard_rounded
                                  : Icons.people_outline_rounded,
                              size: 13,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              badgeLabel,
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.metaStyle(
                                color: theme.accent,
                                fontSize: 11.2,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              )
            : null;

        final Widget? effectiveHeaderExtraBadge =
            widget.headerExtraBadge != null && coupleCollabBadge != null
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  widget.headerExtraBadge!,
                  const SizedBox(width: 6),
                  coupleCollabBadge,
                ],
              )
            : (widget.headerExtraBadge ?? coupleCollabBadge);

        final VoidCallback? effectiveOnOpenCoupleTriage =
            widget.onOpenCoupleTriage ??
            (isCouplePaired && displayPhotos.isNotEmpty
                ? () {
                    HapticsService.instance.trigger(HapticCue.lightTap);
                    Navigator.of(context).push<void>(
                      GalleryPageRoute<void>(
                        builder: (_) => CoupleMatchTriagePage(
                          store: coupleStore,
                          theme: theme,
                          albumId: album.albumId,
                          albumTitle: album.title,
                          // R2-P1-APP-06: 挂载 bridge 时传 null 以启用动态候选照片实时刷新。
                          candidatePhotoIds: widget.coupleLibraryBridge != null
                              ? null
                              : displayPhotos
                                    .map((p) => p.id)
                                    .toList(growable: false),
                          bridge: widget.coupleLibraryBridge,
                          photoPreviewBuilder: (ctx, photoId) =>
                              _buildTriagePhotoPreview(
                                ctx,
                                album,
                                photoId,
                                theme,
                              ),
                          onTrashEliminatedPhotos:
                              widget.coupleLibraryBridge != null
                              ? (targetAlbumId, ids) =>
                                    widget.coupleLibraryBridge!
                                        .trashTriageEliminatedPhotos(
                                          albumId: targetAlbumId,
                                          photoIds: ids,
                                        )
                              : (targetAlbumId, ids) async {
                                  if (ids.isEmpty) return 0;
                                  try {
                                    final allowedIds = <String>[];
                                    for (final id in ids) {
                                      final canonical = coupleStore.mergeEngine
                                          .resolveCanonicalPhotoId(id);
                                      final existsInEngine = coupleStore
                                          .mergeEngine
                                          .photos
                                          .containsKey(canonical);
                                      final res = await coupleStore
                                          .requestTrashPhoto(
                                            photoId: id,
                                            confirmedByBoth: true,
                                            reason: 'co_triage_eliminated',
                                          );
                                      final blocked =
                                          res.outcome ==
                                              MergeApplyOutcome
                                                  .blockedByFavoriteProtectionLock ||
                                          res.outcome ==
                                              MergeApplyOutcome
                                                  .blockedByCuratorGuard ||
                                          res.outcome ==
                                              MergeApplyOutcome
                                                  .blockedBySecurityGuard;
                                      if (!blocked &&
                                          (res.didMutateState ||
                                              !coupleStore.isPaired ||
                                              !existsInEngine)) {
                                        allowedIds.add(id);
                                      }
                                    }
                                    if (allowedIds.isEmpty) return 0;
                                    final batchId = await widget.libraryStore
                                        .softDeletePhotos(
                                          albumId: targetAlbumId,
                                          photoIds: allowedIds,
                                        );
                                    return batchId != null
                                        ? allowedIds.length
                                        : 0;
                                  } catch (_) {
                                    return 0;
                                  }
                                },
                          onCreateMatchedAlbum: (photoIds) =>
                              _createMatchedAlbumFromTriage(album, photoIds),
                          onStarMatchedPhotos: (photoIds) =>
                              _starMatchedPhotosFromTriage(album, photoIds),
                        ),
                      ),
                    );
                  }
                : null);

        final VoidCallback? effectiveOnOpenCoView =
            widget.onOpenCoView ??
            (isCouplePaired && displayPhotos.isNotEmpty
                ? () {
                    HapticsService.instance.trigger(HapticCue.lightTap);
                    unawaited(
                      _openViewer(
                        album,
                        displayPhotos,
                        0,
                        initialCoViewing: true,
                      ),
                    );
                  }
                : null);

        final Widget scrollableStage = DetentPinchZoomStage<int>(
          key: _scrollableStageKey,
          theme: theme,
          detents: activeGridDetents,
          activeValue: effectiveGridCols,
          gridLayout: (
            spacing: _gridSpacing,
            horizontalInsets: _gridInsets(windowSpec).horizontal,
            maxWidth: isTabletPortrait
                ? windowSpec.contentMaxWidth
                : double.infinity,
          ),
          enabled: _layoutMode == AlbumLayoutMode.grid &&
              displayPhotos.isNotEmpty &&
              !_isReordering,
          soundEnabled: widget.libraryStore.pinchDetentSoundEnabled,
          snapHapticCooldownMs: 72,
          dialTopInset: isTabletLandscape
              ? 18.0
              : MediaQuery.paddingOf(context).top +
                  (effectivePinned ? 100.0 : 56.0),
          onFirstContact: () => _pinchContact = false,
          onPinchStart: (center) =>
              _captureFocus(center, effectiveGridCols, activeGridDetents),
          onPinchEnd: () {
            // 使用单调令牌守护松手清理：二次捏合打断 _rowSettle.reverse() 时绝不误清 _focus。
            final released = _focus;
            final int token = ++_rowSettleToken;
            if (released == null) {
              // An edit invalidates the grid coordinates, but a caught tile
              // can still be mounted and waiting for this pointer release.
              for (final tile in _caughtTiles.values.toList()) {
                if (AppMotion.reduceMotionOf(context)) {
                  tile.clearFreeze();
                } else {
                  tile.releaseWith(this, _rowSettle.duration!);
                }
              }
              return;
            }
            final reduceMotion = AppMotion.reduceMotionOf(context);
            if (reduceMotion) {
              released.clearFrozenTravel();
            } else {
              released.releaseFrozenTravel(this, _rowSettle.duration!);
            }
            final bool needsSettle =
                !reduceMotion &&
                released.beginRelease(
                  _pinchProgressListenable?.value,
                  _rowSettle.value,
                );
            if (!needsSettle) {
              if (!_rowSettle.isAnimating) {
                _rowSettle.value = 0;
              }
              if (_reflow.isAnimating) {
                void onReflowDone(AnimationStatus status) {
                  if (status == AnimationStatus.completed ||
                      status == AnimationStatus.dismissed) {
                    _reflow.removeStatusListener(onReflowDone);
                    if (mounted &&
                        token == _rowSettleToken &&
                        identical(_focus, released)) {
                      _focus = null;
                    }
                  }
                }
                _reflow.addStatusListener(onReflowDone);
              } else {
                _focus = null;
              }
              return;
            }
            _settlingRow = released;
            _rowSettle.value = 1;
            unawaited(
              _rowSettle.reverse().then<void>((_) {
                if (identical(_settlingRow, released)) _settlingRow = null;
                if (mounted &&
                    token == _rowSettleToken &&
                    identical(_focus, released)) {
                  _focus = null;
                }
              }, onError: (_) {}),
            );
          },
          onDetentChanged: (nextCols) {
            _alignFocus(nextCols, activeGridDetents);
            if (mounted &&
                _resolveEffectiveGridColumns(windowSpec) != nextCols) {
              _setGridColumns(windowSpec, nextCols);
            }
          },
          builder: (context, scrollLockListenable, progressListenable) {
            if (!identical(_pinchProgressListenable, progressListenable)) {
              _pinchProgressListenable = progressListenable;
              _rowMotionListenable = Listenable.merge(<Listenable>[
                _rowSettle,
                progressListenable,
              ]);
            }
            final canDragSelect = _isSelecting &&
                _layoutMode == AlbumLayoutMode.grid &&
                !_isReordering &&
                displayPhotos.isNotEmpty;
            return GridDragSelectRegion(
              controller: _dragSelectController,
              enabled: canDragSelect,
              orderedItemKeys: canDragSelect
                  ? displayPhotos.map((p) => p.id).toList(growable: false)
                  : const <String>[],
              scrollController: _scrollController,
              isSelected: (photoId) => _selectedPhotoIds.contains(photoId),
              onApplySelection: (photoId, targetSelected) {
                if (!mounted) return;
                setState(() {
                  if (targetSelected) {
                    _selectedPhotoIds.add(photoId);
                  } else {
                    _selectedPhotoIds.remove(photoId);
                  }
                });
              },
              child: NotificationListener<ScrollStartNotification>(
                onNotification: (notification) {
                  if (notification.metrics.axis == Axis.vertical &&
                      notification.dragDetails != null) {
                    // 用户手指主动触摸拖拽列表时立即解除程序化章节跳转锁，恢复 100% 跟手联动。
                    _releaseProgrammaticChapterJumpLock(clearPinnedEnd: true);
                  }
                  return false;
                },
                child: NotificationListener<ScrollNotification>(
                  onNotification: _handleAlbumVerticalScrollNotification,
                  child: NotificationListener<ScrollMetricsNotification>(
                    onNotification: (notification) {
                      if (notification.metrics.axis == Axis.vertical) {
                        _scheduleSyncHeaderPinned();
                      }
                      return false;
                    },
                    child: CustomScrollView(
                  key: PageStorageKey<String>('album_scroll_${album.albumId}'),
                  controller: _scrollController,
                  scrollCacheExtent: windowSpec.scrollCacheExtentSpec,
                  physics: LockableBouncingScrollPhysics(
                    keepDragRecognizer: true,
                    lockedListenable: scrollLockListenable,
                    secondaryLockedListenable:
                        _dragSelectController.isDraggingListenable,
                    parent: const AlwaysScrollableScrollPhysics(),
                  ),
                  slivers: <Widget>[
                    if (!isTabletLandscape) ...<Widget>[
                      // 1. 手机 45% 屏高杂志封面 / 平板竖屏横向双拼头卡（<= 170dp）
                      SliverToBoxAdapter(
                        child: isTabletPortrait
                            ? TabletAlbumPortraitHeroCard(
                                album: _albumForTabletPortraitHero(album),
                                theme: theme,
                                interactionStore: widget.interactionStore,
                                canManage: displayPhotos.isNotEmpty,
                                isSelecting: _isSelecting,
                                headerExtraBadge: effectiveHeaderExtraBadge,
                                onOpenCoupleTriage: effectiveOnOpenCoupleTriage,
                                onOpenCoView: effectiveOnOpenCoView,
                                onBack: () => Navigator.of(context).pop(),
                                onAddPhotos: () =>
                                    _addPhotosToThisAlbum(album, theme),
                                onToggleSelecting: () {
                                  V3HapticsBridge.trigger('light_tap');
                                  setState(() {
                                    _isReordering = false;
                                    _isSelecting = !_isSelecting;
                                    if (!_isSelecting) {
                                      _selectedPhotoIds.clear();
                                    }
                                  });
                                },
                                onMoreTap: () =>
                                    _showAlbumMoreMenu(album, theme),
                              )
                            : _buildCoverHero(
                                context,
                                album: album,
                                theme: theme,
                                height: heroHeight,
                              ),
                      ),

                      // 2. 封面下方极克制吸顶工具轻栏
                      SliverPersistentHeader(
                        pinned: true,
                        delegate: AlbumModeHeaderDelegate(
                          album: album,
                          theme: theme,
                          topPadding: MediaQuery.paddingOf(context).top,
                          isPinned: effectivePinned,
                          isSelecting:
                              _isSelecting && displayPhotos.isNotEmpty,
                          isReordering: _isReordering,
                          customOrderEnabled: album.customOrderEnabled,
                          layoutMode: _layoutMode,
                          photoFilter: effectiveFilter,
                          motionCount: motionCount,
                          featuredCount: featuredCount,
                          chapterByDayEnabled: chapterByDayEnabled,
                          gridColumns: effectiveGridCols,
                          onCycleGridColumns: () =>
                              _cycleGridColumns(windowSpec),
                          dayChapters: dayChapters,
                          activeChapterIndexNotifier: _activeChapterIndex,
                          interactionStore: widget.interactionStore,
                          onBack: () => Navigator.of(context).pop(),
                          onToggleSelecting: displayPhotos.isEmpty
                              ? null
                              : () {
                                  V3HapticsBridge.trigger('light_tap');
                                  setState(() {
                                    _isReordering = false;
                                    _isSelecting = !_isSelecting;
                                    if (!_isSelecting) {
                                      _selectedPhotoIds.clear();
                                    }
                                  });
                                },
                          onMoreTap: () => _showAlbumMoreMenu(album, theme),
                          onModeChanged: (mode) {
                            if (_layoutMode != mode) {
                              V3HapticsBridge.trigger('light_tap');
                              setState(() {
                                _layoutMode = mode;
                                if (mode != AlbumLayoutMode.grid) {
                                  _isReordering = false;
                                }
                              });
                            }
                          },
                          onFilterChanged: (nextFilter) {
                            if (_photoFilter != nextFilter) {
                              V3HapticsBridge.trigger('light_tap');
                              setState(() {
                                _photoFilter = nextFilter;
                                _selectedPhotoIds.clear();
                                if (nextFilter != AlbumPhotoFilter.all) {
                                  _isReordering = false;
                                }
                              });
                              _scheduleSyncHeaderPinned();
                            }
                          },
                          onToggleChapterByDay: () {
                            HapticsService.instance.trigger(
                              HapticCue.glassSwitch,
                            );
                            widget.libraryStore.setAlbumChapterByDayEnabled(
                              album.albumId,
                              !chapterByDayEnabled,
                            );
                          },
                          onToggleReorder: album.photos.length >= 2
                              ? () => _toggleReorderMode(album, theme)
                              : null,
                          onResetChronological: album.customOrderEnabled
                              ? () => _resetOrderToChronological(album, theme)
                              : null,
                          onOpenChapterToc: dayChapters.length >= 2
                              ? () => _openChapterTocSheet(
                                  album,
                                  dayChapters,
                                  displayPhotos,
                                  theme,
                                )
                              : null,
                          // 平板竖屏由上方精装头卡唯一承载双人共享/挑图/同屏入口，防止上下重复挂两份。
                          couplePaired: isTabletPortrait
                              ? false
                              : isCouplePaired,
                          coupleCollabBadge: isTabletPortrait
                              ? null
                              : coupleCollabBadge,
                          onOpenCoupleTriage: isTabletPortrait
                              ? null
                              : effectiveOnOpenCoupleTriage,
                          onOpenCoView: isTabletPortrait
                              ? null
                              : effectiveOnOpenCoView,
                        ),
                      ),
                    ] else
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: MediaQuery.paddingOf(context).top + 10.0,
                        ),
                      ),

                    if (_isReordering &&
                        _layoutMode == AlbumLayoutMode.grid &&
                        displayPhotos.length >= 2)
                      SliverToBoxAdapter(
                        child: _buildReorderGuideBanner(
                          album,
                          theme,
                          isTabletLandscape: isTabletLandscape,
                        ),
                      ),

                    // 3. 内容体：空相册引导 / 空精选提示 / 错落画册流 / 连续段落缩放网格
                    if (album.photos.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        fillOverscroll: false,
                        child: _buildEmptyAlbumState(
                          album,
                          theme,
                          isTabletLandscape: isTabletLandscape,
                        ),
                      )
                    else if (displayPhotos.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        fillOverscroll: false,
                        child: _buildEmptyFeaturedState(
                          album,
                          theme,
                          isTabletLandscape: isTabletLandscape,
                          effectiveFilter: effectiveFilter,
                          hasHiddenPhotos:
                              album.photos.length > visibleAlbumPhotos.length,
                        ),
                      )
                    else ...<Widget>[
                      if (_layoutMode == AlbumLayoutMode.editorial)
                        _buildEditorialSliver(
                          album,
                          displayPhotos,
                          dayChapters,
                          theme,
                          isTabletLandscape: isTabletLandscape,
                        )
                      else
                        ValueListenableBuilder<PinchZoomProgress<int>>(
                          valueListenable: progressListenable,
                          builder: (_, progress, grid) =>
                              _PinchGridLayer(progress: progress, child: grid!),
                          child: SliverMainAxisGroup(
                            slivers: _buildGridSlivers(
                              album,
                              displayPhotos,
                              dayChapters,
                              theme,
                              windowSpec: windowSpec,
                              effectiveGridCols: effectiveGridCols,
                              effectiveFilter: effectiveFilter,
                            ),
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: _buildClosingFooter(album, theme),
                      ),
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: safeBottom + (_isSelecting ? 104 : 44),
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
        );

        return Theme(
          data: _materialThemeFor(theme),
          child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: useLightStatusBar
                ? Brightness.light
                : theme.statusBarIconBrightness,
            statusBarBrightness: useLightStatusBar
                ? Brightness.dark
                : (theme.isLight ? Brightness.light : Brightness.dark),
            systemNavigationBarColor: theme.surfacePrimary,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            backgroundColor: theme.surfacePrimary,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Builder(
                      builder: (context) {
                        final bgTheme = AdaptivePhotoTheme.fromAlbumWithPack(
                          album,
                          themeId: effectiveThemeId,
                          ambientTintEnabled:
                              widget.libraryStore.ambientTintEnabled,
                        );
                        return Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            SilkShaderCanvas(
                              theme: bgTheme,
                              animate: false,
                              tyndallIntensity: 0.30,
                            ),
                            SurfaceTextureLayer(theme: bgTheme),
                          ],
                        );
                      },
                    ),
                  ),
                ),

                if (isTabletLandscape)
                  TabletAlbumSplitView(
                    album: _albumForTabletSplitView(album),
                    theme: theme,
                    interactionStore: widget.interactionStore,
                    layoutMode: _layoutMode,
                    photoFilter: effectiveFilter,
                    motionCount: motionCount,
                    featuredCount: featuredCount,
                    chapterByDayEnabled: chapterByDayEnabled,
                    gridColumns: effectiveGridCols,
                    onCycleGridColumns: () => _cycleGridColumns(windowSpec),
                    dayChapters: railDayChapters,
                    activeChapterIndexNotifier: _activeChapterIndex,
                    isSelecting: _isSelecting && displayPhotos.isNotEmpty,
                    isReordering: _isReordering,
                    customOrderEnabled: album.customOrderEnabled,
                    canManage: displayPhotos.isNotEmpty,
                    headerExtraBadge: effectiveHeaderExtraBadge,
                    couplePaired: isCouplePaired,
                    onOpenCoupleTriage: effectiveOnOpenCoupleTriage,
                    onOpenCoView: effectiveOnOpenCoView,
                    onBack: () => Navigator.of(context).pop(),
                    onAddPhotos: () => _addPhotosToThisAlbum(album, theme),
                    onToggleSelecting: displayPhotos.isEmpty
                        ? null
                        : () {
                            V3HapticsBridge.trigger('light_tap');
                            setState(() {
                              _isReordering = false;
                              _isSelecting = !_isSelecting;
                              if (!_isSelecting) _selectedPhotoIds.clear();
                            });
                          },
                    onMoreTap: () => _showAlbumMoreMenu(album, theme),
                    onModeChanged: (mode) {
                      if (_layoutMode != mode) {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _layoutMode = mode;
                          if (mode != AlbumLayoutMode.grid) {
                            _isReordering = false;
                          }
                        });
                      }
                    },
                    onFilterChanged: (nextFilter) {
                      if (_photoFilter != nextFilter) {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _photoFilter = nextFilter;
                          _selectedPhotoIds.clear();
                          if (nextFilter != AlbumPhotoFilter.all) {
                            _isReordering = false;
                          }
                        });
                      }
                    },
                    onToggleChapterByDay: () {
                      HapticsService.instance.trigger(HapticCue.glassSwitch);
                      widget.libraryStore.setAlbumChapterByDayEnabled(
                        album.albumId,
                        !chapterByDayEnabled,
                      );
                    },
                    onSelectChapter: (chapter) {
                      if (!chapterByDayEnabled) {
                        widget.libraryStore.setAlbumChapterByDayEnabled(
                          album.albumId,
                          true,
                        );
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!mounted) return;
                          _jumpToChapter(
                            chapter,
                            _lastChapters,
                            _cachedDisplayPhotos,
                          );
                        });
                        return;
                      }
                      _jumpToChapter(chapter, dayChapters, displayPhotos);
                    },
                    onToggleReorder: album.photos.length >= 2
                        ? () => _toggleReorderMode(album, theme)
                        : null,
                    onResetChronological: album.customOrderEnabled
                        ? () => _resetOrderToChronological(album, theme)
                        : null,
                    rightStage: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        scrollableStage,
                        if (_layoutMode == AlbumLayoutMode.grid &&
                            !_isSelecting &&
                            !_isReordering &&
                            displayPhotos.length >=
                                TimelineFastScrubber.minPhotoThreshold)
                          Builder(
                            builder: (scrubberCtx) {
                              final sectionIndex = _buildAlbumGridSectionIndex(
                                album: album,
                                displayPhotos: displayPhotos,
                                dayChapters: dayChapters,
                                stageWidth: math.max(
                                  240.0,
                                  screenSize.width * 0.62,
                                ),
                                columns: effectiveGridCols,
                                horizontalPadding: 14.0,
                                textScale: MediaQuery.textScalerOf(
                                  scrubberCtx,
                                ).scale(1.0),
                              );
                              return TimelineFastScrubber(
                                theme: theme,
                                scrollController: _scrollController,
                                stops: sectionIndex.buildScrubberStops(),
                                sectionIndex: sectionIndex,
                                totalPhotoCount: displayPhotos.length,
                                topInset: 16.0,
                                bottomInset: safeBottom + 24.0,
                              );
                            },
                          ),
                        if (_isSelecting && displayPhotos.isNotEmpty)
                          Positioned(
                            left: 20,
                            right: 20,
                            bottom: safeBottom + 14,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 540.0,
                                ),
                                child: _buildSelectionBottomBar(
                                  album,
                                  theme,
                                  displayPhotos: displayPhotos,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  )
                else
                  scrollableStage,

                if (!isTabletLandscape &&
                    _layoutMode == AlbumLayoutMode.grid &&
                    !_isSelecting &&
                    !_isReordering &&
                    displayPhotos.length >=
                        TimelineFastScrubber.minPhotoThreshold)
                  Builder(
                    builder: (scrubberCtx) {
                      final topSafe = MediaQuery.paddingOf(scrubberCtx).top;
                      final sectionIndex = _buildAlbumGridSectionIndex(
                        album: album,
                        displayPhotos: displayPhotos,
                        dayChapters: dayChapters,
                        stageWidth: screenSize.width,
                        columns: effectiveGridCols,
                        horizontalPadding: isTabletPortrait
                            ? windowSpec.horizontalPadding
                            : 14.0,
                        textScale: MediaQuery.textScalerOf(
                          scrubberCtx,
                        ).scale(1.0),
                      );
                      return TimelineFastScrubber(
                        theme: theme,
                        scrollController: _scrollController,
                        stops: sectionIndex.buildScrubberStops(),
                        sectionIndex: sectionIndex,
                        totalPhotoCount: displayPhotos.length,
                        leadingOffset: heroHeight + _stickyTwoRowBarHeight,
                        topInset: topSafe + _stickyTwoRowBarHeight + 10.0,
                        bottomInset: safeBottom + 24.0,
                      );
                    },
                  ),

                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: FloatingImportProgressPill(
                    theme: theme,
                    onTap: () => unawaited(
                      showV124ImportTriageSheet(
                        context,
                        bridge: widget.coupleLibraryBridge,
                        theme: theme,
                        libraryStore: widget.libraryStore,
                        coupleSpaceStore: widget.coupleSpaceStore,
                      ),
                    ),
                  ),
                ),

                // 固定于安全区上方的悬浮导航栏（手机竖屏专用；平板竖/横由扉页头卡承接）
                if (!isTabletLandscape && !isTabletPortrait && !effectivePinned)
                  Positioned(
                    top: MediaQuery.paddingOf(context).top + 8,
                    left: 16,
                    right: 16,
                    child: _buildTopFloatingNavBar(
                      context,
                      album,
                      theme,
                      canManage: displayPhotos.isNotEmpty,
                    ),
                  ),

                // 多选批量操作底栏（手机 & 平板竖屏）
                if (!isTabletLandscape &&
                    _isSelecting &&
                    displayPhotos.isNotEmpty)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: safeBottom + 14,
                    child: isTabletPortrait
                        ? Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: 540.0,
                              ),
                              child: _buildSelectionBottomBar(
                                album,
                                theme,
                                displayPhotos: displayPhotos,
                              ),
                            ),
                          )
                        : _buildSelectionBottomBar(
                            album,
                            theme,
                            displayPhotos: displayPhotos,
                          ),
                  ),
              ],
            ),
          ),
        ),
        );
      },
    );
  }

  Widget _buildCoverHero(
    BuildContext context, {
    required AlbumModel album,
    required AdaptivePhotoTheme theme,
    required double height,
  }) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final double topInset = MediaQuery.paddingOf(context).top;
    final bool isCompactHeight = AppWindowSpec.of(context).isCompactHeight;
    final cover = album.coverPhotoOrNull;

    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 全幅高清封面（统一应用非破坏性自定义构图，默认偏上保护人脸不切顶）
          cover != null
              ? AlbumCoverCropImage(
                  album: album,
                  image: PhotoImageProviders.stillForTier(
                    cover.assetPath,
                    tier: PhotoDecodeTier.fullHero,
                    logicalScreenWidth: screenWidth,
                    devicePixelRatio: dpr,
                    isAnimated: cover.isAnimatedImage,
                    sha256: cover.sha256,
                  ),
                )
              : Container(
                  color: theme.surfaceSecondary,
                  child: Center(
                    child: Icon(
                      Icons.photo_album_outlined,
                      size: 48,
                      color: theme.textSecondary,
                    ),
                  ),
                ),

          // 顶部浅压护眼确保按钮清晰
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: MediaQuery.paddingOf(context).top + 68,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    AppTheme.warmScrimDark.withValues(alpha: 0.36),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          // 底部 40% 克制暖炭电影压暗，托起清晰白色标题而不漂白照片
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: height * 0.44,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Colors.transparent,
                    AppTheme.warmScrimDark.withValues(alpha: 0.44),
                    AppTheme.warmScrimDark.withValues(alpha: 0.78),
                  ],
                  stops: const <double>[0.0, 0.48, 1.0],
                ),
              ),
            ),
          ),

          // 底部实体书封接纸圆弧衔接边
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: theme.canvasBase,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(18),
                ),
              ),
            ),
          ),

          // 封面底部信息（手机横屏短视口自动缩字号、隐藏副标题并硬隔离顶钮区，杜绝重叠）
          Positioned(
            top: isCompactHeight ? topInset + 54 : null,
            left: 20,
            right: 20,
            bottom: isCompactHeight ? 14 : 22,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            if (album.category.trim().isNotEmpty) ...<Widget>[
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 116,
                                ),
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: isCompactHeight ? 8 : 9,
                                    vertical: isCompactHeight ? 2.5 : 3.5,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.pack.opticalShadowInk
                                        .withValues(alpha: 0.42),
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: 0.24,
                                      ),
                                      width: 0.6,
                                    ),
                                  ),
                                  child: Text(
                                    album.category,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: isCompactHeight ? 10.0 : 10.5,
                                      color: Colors.white,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Expanded(
                              child: Text(
                                _displayCoverDateAndLabel(album),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.secondaryMetaStyle.copyWith(
                                  fontSize: isCompactHeight ? 10.8 : 11.5,
                                  color: Colors.white.withValues(alpha: 0.86),
                                  fontFeatures: ThemeTypography.tabularFigures,
                                ),
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: isCompactHeight ? 3 : 6),
                        Text(
                          album.title,
                          key: const Key('album_cover_hero_title'),
                          maxLines: isCompactHeight ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.albumTitleStyle.copyWith(
                            fontSize: isCompactHeight ? 19 : 27,
                            height: isCompactHeight ? 1.12 : 1.18,
                            letterSpacing: theme.pack.titleLetterSpacing,
                            color: Colors.white,
                            shadows: <Shadow>[
                              Shadow(
                                color: AppTheme.warmScrimDark.withValues(
                                  alpha: 0.42,
                                ),
                                blurRadius: 10,
                              ),
                            ],
                          ),
                        ),
                        if (!isCompactHeight &&
                            album.subtitle.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            album.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.bodyStyle.copyWith(
                              fontSize: 13,
                              color: Colors.white.withValues(alpha: 0.88),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopFloatingNavBar(
    BuildContext context,
    AlbumModel album,
    AdaptivePhotoTheme theme, {
    bool canManage = true,
  }) {
    return Row(
      key: const Key('album_cover_top_nav_bar'),
      children: <Widget>[
        _buildHeroCircleAction(
          icon: Icons.arrow_back_ios_new_rounded,
          theme: theme,
          onTap: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SpringPressable(
          onTap: () => _addPhotosToThisAlbum(album, theme),
          borderRadius: 999,
          rippleColor: theme.accent,
          child: LiquidGlassContainer(
            theme: theme,
            borderRadius: 999,
            blurSigma: 0,
            enableBlur: false,
            fillColor: theme.glassFillElevated,
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 7,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.add_photo_alternate_outlined,
                  size: 15,
                  color: theme.accent,
                ),
                const SizedBox(width: 4),
                Text(
                  '加图',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: theme.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        SpringPressable(
          onTap: canManage
              ? () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() {
                    _isSelecting = !_isSelecting;
                    if (!_isSelecting) _selectedPhotoIds.clear();
                  });
                }
              : null,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: Opacity(
            opacity: canManage ? 1.0 : 0.42,
            child: LiquidGlassContainer(
              theme: theme,
              borderRadius: 999,
              blurSigma: 0,
              enableBlur: false,
              fillColor: _isSelecting
                  ? theme.accent.withValues(alpha: 0.25)
                  : theme.glassFillElevated,
              padding: const EdgeInsets.symmetric(
                horizontal: 11,
                vertical: 7,
              ),
              child: Text(
                _isSelecting ? '完成' : '管理',
                style: TextStyle(
                  fontSize: 12.5,
                  color: _isSelecting ? theme.accent : theme.textPrimary,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        _buildHeroCircleAction(
          icon: Icons.more_horiz_rounded,
          theme: theme,
          onTap: () => _showAlbumMoreMenu(album, theme),
        ),
      ],
    );
  }

  Widget _buildHeroCircleAction({
    required IconData icon,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return SpringPressable(
      onTap: onTap,
      borderRadius: 999,
      rippleColor: theme.accent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 42, minHeight: 42),
        child: Center(
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: LiquidGlassContainer(
            theme: theme,
            borderRadius: 999,
            blurSigma: 0,
            enableBlur: false,
            fillColor: theme.glassFillElevated,
            padding: const EdgeInsets.all(8.5),
            child: Icon(icon, size: 18, color: theme.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _buildEditorialSliver(
    AlbumModel album,
    List<PhotoItem> photos,
    List<AlbumDayChapter> dayChapters,
    AdaptivePhotoTheme theme, {
    bool isTabletLandscape = false,
  }) {
    return DeskAlbumSpreadSliver(
      album: album,
      photos: photos,
      theme: theme,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      hiddenSourcePhotoId: _hiddenSourcePhotoId,
      isSelecting: _isSelecting,
      selectedPhotoIds: _selectedPhotoIds,
      keyForPhoto: _keyForPhoto,
      dayChapters: album.chapterByDayEnabled && dayChapters.isNotEmpty
          ? dayChapters
          : null,
      keyForChapter: _keyForChapter,
      isTabletLandscapeSplit: isTabletLandscape,
      onEditChapterTitle: (chapter) =>
          _editDayChapterTitle(album, chapter, theme),
      onPhotoTap: (i) {
        final photo = photos[i];
        if (_isSelecting) {
          V3HapticsBridge.trigger('light_tap');
          setState(() {
            if (!_selectedPhotoIds.remove(photo.id)) {
              _selectedPhotoIds.add(photo.id);
            }
          });
        } else {
          _openViewer(album, photos, i);
        }
      },
      onPhotoTapWithProvider: (i, provider) {
        final photo = photos[i];
        if (_isSelecting) {
          V3HapticsBridge.trigger('light_tap');
          setState(() {
            if (!_selectedPhotoIds.remove(photo.id)) {
              _selectedPhotoIds.add(photo.id);
            }
          });
        } else {
          _openViewer(album, photos, i, initialProvider: provider);
        }
      },
      onPhotoLongPress: (photo) {
        V3HapticsBridge.trigger('light_tap');
        setState(() {
          _isSelecting = true;
          _selectedPhotoIds.add(photo.id);
        });
      },
    );
  }

  Widget _buildReorderGuideBanner(
    AlbumModel album,
    AdaptivePhotoTheme theme, {
    bool isTabletLandscape = false,
  }) {
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final bool isTabletPortrait =
        windowSpec.isTabletDevice && !isTabletLandscape;
    final Widget bannerCard = OpticalSurfaceCard(
      key: const Key('album_reorder_guide_banner'),
      theme: theme,
      color: theme.paperFrameBg,
      borderRadius: 14,
      compact: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: <Widget>[
          Icon(Icons.drag_indicator_rounded, size: 16, color: theme.accent),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '长按任意照片浮起拖拽，松手即保存自定义顺序',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textPrimary,
                fontSize: 11.8,
              ),
            ),
          ),
          if (album.customOrderEnabled) ...<Widget>[
            const SizedBox(width: 6),
            SpringPressable(
              key: const Key('album_reset_chrono_btn'),
              onTap: () => _resetOrderToChronological(album, theme),
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 5,
                ),
                child: Text(
                  '按时间排序',
                  style: ThemeTypography.metaStyle(
                    color: theme.accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(width: 4),
          SpringPressable(
            key: const Key('album_finish_reorder_btn'),
            onTap: () => setState(() => _isReordering = false),
            borderRadius: 999,
            rippleColor: theme.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 5,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.controlActiveBg,
              ),
              child: Text(
                '完成',
                style: ThemeTypography.metaStyle(
                  color: theme.controlActiveFg,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (isTabletPortrait) {
      return AppResponsiveStage(
        spec: windowSpec,
        horizontalPadding: windowSpec.horizontalPadding,
        topPadding: 10,
        bottomPadding: 2,
        child: bannerCard,
      );
    }
    return Padding(
      padding: isTabletLandscape
          ? const EdgeInsets.fromLTRB(12, 0, 16, 10)
          : const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: bannerCard,
    );
  }

  List<Widget> _buildGridSlivers(
    AlbumModel album,
    List<PhotoItem> photos,
    List<AlbumDayChapter> dayChapters,
    AdaptivePhotoTheme theme, {
    required AppWindowSpec windowSpec,
    required int effectiveGridCols,
    required AlbumPhotoFilter effectiveFilter,
  }) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final bool isTabletLandscape = windowSpec.useLeftNavRail;
    final bool isTabletPortrait =
        windowSpec.isTabletDevice && !isTabletLandscape;
    final stageWidth = _gridStageWidth(windowSpec, screenWidth);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final insets = _gridInsets(windowSpec);
    final leftPad = insets.left;
    final rightPad = insets.right;
    final hPad = insets.horizontal / 2;

    final focalIndex = _focus?.index ?? -1;
    final focalKey = focalIndex < 0
        ? null
        : GlobalObjectKey(_keyForPhoto(_focus!.id));

    Widget buildGridTile(PhotoItem photo, int globalIndex) {
      final standardProvider = PhotoImageProviders.sharedGridTile(
        photo.assetPath,
        logicalScreenWidth: stageWidth,
        devicePixelRatio: dpr,
        columns: effectiveGridCols,
        isAnimated: photo.isAnimatedImage,
        sha256: photo.sha256,
      );
      final isCover = photo.id == album.coverPhotoId;

      Widget buildCard({required bool withSourceKey}) {
        Widget buildTileWidget(int syncBadgeTick) {
          return ValueListenableBuilder<bool>(
            valueListenable: _scrubMicroTierNotifier,
            builder: (context, useScrubMicro, _) {
              final tileProvider = useScrubMicro
                  ? PhotoImageProviders.scrubMicroTile(
                      photo.assetPath,
                      logicalScreenWidth: stageWidth,
                      devicePixelRatio: dpr,
                      isAnimated: photo.isAnimatedImage,
                      sha256: photo.sha256,
                    )
                  : standardProvider;
              return GalleryPhotoCard(
                photo: photo,
                provider: tileProvider,
                theme: theme,
                lightweight: true,
                imageAlignment: photo.smartAlignment,
                sourceKey: withSourceKey ? _keyForPhoto(photo.id) : null,
                hiddenPhotoIdListenable:
                    withSourceKey ? _hiddenSourcePhotoId : null,
                borderRadius: 11,
                selectionMode: _isSelecting,
                isSelected: _selectedPhotoIds.contains(photo.id),
                badgeText: isCover
                    ? '封面'
                    : (syncBadgeTick > 0 ? '已同步' : null),
                onTap: withSourceKey
                    ? () {
                        if (_pinchContact || _dragSelectController.shouldSuppressTap) return;
                        if (_isReordering) return;
                        if (_isSelecting) {
                          V3HapticsBridge.trigger('light_tap');
                          setState(() {
                            if (!_selectedPhotoIds.remove(photo.id)) {
                              _selectedPhotoIds.add(photo.id);
                            }
                          });
                        } else {
                          _openViewer(
                            album,
                            photos,
                            globalIndex,
                            initialProvider: standardProvider,
                          );
                        }
                      }
                    : () {},
                onLongPress: (!withSourceKey || _isReordering)
                    ? null
                    : () {
                        if (_pinchContact) return;
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _isSelecting = true;
                          _selectedPhotoIds.add(photo.id);
                        });
                      },
              );
            },
          );
        }

        final coupleStore = widget.coupleSpaceStore;
        if (!withSourceKey || coupleStore == null || !coupleStore.isPaired) {
          return buildTileWidget(0);
        }
        return ValueListenableBuilder<int>(
          valueListenable: coupleStore.photoSyncBadgeListenable(photo.id),
          builder: (context, syncBadgeTick, _) => buildTileWidget(syncBadgeTick),
        );
      }

      final Widget card = buildCard(withSourceKey: true);

      if (_isReordering && effectiveFilter == AlbumPhotoFilter.all) {
        final double tileWidth =
            ((stageWidth - hPad * 2 - (effectiveGridCols - 1) * _gridSpacing) /
                    effectiveGridCols)
                .clamp(68.0, 180.0);
        return DragTarget<String>(
          key: Key('album_reorder_target_${photo.id}'),
          onWillAcceptWithDetails: (details) => details.data != photo.id,
          onAcceptWithDetails: (details) {
            final draggedId = details.data;
            if (draggedId == photo.id) return;
            final latestAlbum =
                widget.libraryStore.albumById(album.albumId) ?? album;
            final rawFrom = latestAlbum.photos.indexWhere(
              (p) => p.id == draggedId,
            );
            final rawTo = latestAlbum.photos.indexWhere(
              (p) => p.id == photo.id,
            );
            if (rawFrom < 0 || rawTo < 0 || rawFrom == rawTo) return;
            HapticsService.instance.trigger(HapticCue.magneticSnap);
            widget.libraryStore.reorderAlbumPhotos(
              album.albumId,
              rawFrom,
              rawTo,
            );
          },
          builder: (context, candidateData, rejectedData) {
            final bool isHovered = candidateData.isNotEmpty;
            return LongPressDraggable<String>(
              key: Key('album_reorder_draggable_${photo.id}'),
              data: photo.id,
              hapticFeedbackOnStart: true,
              onDragStarted: () =>
                  HapticsService.instance.trigger(HapticCue.lightTap),
              feedback: Material(
                color: Colors.transparent,
                child: Transform.scale(
                  scale: 1.06,
                  child: SizedBox(
                    width: tileWidth,
                    height: tileWidth / 0.92,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(13),
                        boxShadow: theme.opticalCardShadows(elevation: 1.4),
                      ),
                      child: IgnorePointer(
                        child: buildCard(withSourceKey: false),
                      ),
                    ),
                  ),
                ),
              ),
              childWhenDragging: Opacity(
                opacity: 0.28,
                child: IgnorePointer(
                  child: buildCard(withSourceKey: false),
                ),
              ),
              child: AnimatedContainer(
                duration: AppMotion.quickSwitch,
                curve: AppMotion.switchCurve,
                decoration: isHovered
                    ? BoxDecoration(
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: theme.accent, width: 2.0),
                      )
                    : null,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    card,
                    Positioned(
                      top: 6,
                      right: 6,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: Colors.black.withValues(alpha: 0.54),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              const Icon(
                                Icons.drag_indicator_rounded,
                                size: 11,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                '${globalIndex + 1}',
                                style: ThemeTypography.monoMetaStyle(
                                  fontSize: 9.8,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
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

      final item = GridDragSelectItem(
        key: globalIndex == focalIndex ? focalKey : null,
        controller: _isSelecting ? _dragSelectController : null,
        itemKey: photo.id,
        index: globalIndex,
        child: card,
      );
      final origin = _caughtTiles[photo.id]?._origin ?? _reflowOrigins[photo.id];
      final tile = origin == null
          ? item
          : _TileTravel(origin: origin, animation: _reflow, child: item);
      final focus = _settlingRow ?? _focus;
      final progressListenable = _pinchProgressListenable;
      final rowMotion = _rowMotionListenable;
      if (focus == null ||
          focus.activeShift == 0 ||
          progressListenable == null ||
          rowMotion == null) {
        return tile;
      }
      return focus.positionTile(
        globalIndex,
        effectiveGridCols,
        _rowSettle,
        progressListenable,
        rowMotion,
        tile,
      );
    }

    if (album.chapterByDayEnabled &&
        dayChapters.isNotEmpty &&
        !_isReordering) {
      final slivers = <Widget>[];
      var offset = 0;
      for (var cIdx = 0; cIdx < dayChapters.length; cIdx++) {
        final chapter = dayChapters[cIdx];
        final int startOffset = offset;
        offset += chapter.photos.length;
        final Widget chapterHeader = AlbumDayChapterHeader(
          chapter: chapter,
          theme: theme,
          anchorKey: _keyForChapter(chapter.dateKey),
          onEditTitle: (c) => _editDayChapterTitle(album, c, theme),
          horizontalPadding: isTabletPortrait
              ? 0.0
              : (isTabletLandscape ? leftPad : hPad),
          topPadding: cIdx == 0 ? (isTabletLandscape ? 2.0 : 14.0) : 20.0,
          bottomPadding: 10,
        );
        slivers.add(
          SliverToBoxAdapter(
            child: KeyedSubtree(
              key: (isTabletLandscape && cIdx == 0)
                  ? const Key('split_right_pane_top')
                  : null,
              child: isTabletPortrait
                  ? AppResponsiveStage(
                      spec: windowSpec,
                      horizontalPadding: hPad,
                      child: chapterHeader,
                    )
                  : chapterHeader,
            ),
          ),
        );
        final Widget chapterGrid = _AlbumGrid(
          focalIndex: focalIndex - startOffset,
          focalKey: focalIndex >= startOffset && focalIndex < offset ? focalKey : null,
          delegate: SliverChildBuilderDelegate(
            (context, idx) =>
                buildGridTile(chapter.photos[idx], startOffset + idx),
            childCount: chapter.photos.length,
          ),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: effectiveGridCols,
            crossAxisSpacing: _gridSpacing,
            mainAxisSpacing: 8,
            childAspectRatio: _GridFocus.aspect,
          ),
        );
        slivers.add(
          isTabletPortrait
              ? buildResponsiveStageSliverWrapper(
                  spec: windowSpec,
                  horizontalPadding: hPad,
                  bottomPadding: 8,
                  sliver: chapterGrid,
                )
              : SliverPadding(
                  padding: EdgeInsets.fromLTRB(leftPad, 0, rightPad, 8),
                  sliver: chapterGrid,
                ),
        );
      }
      return slivers;
    }

    final Widget plainGrid = _AlbumGrid(
      focalIndex: focalIndex,
      focalKey: focalKey,
      key: isTabletLandscape ? const Key('split_right_pane_top') : null,
      delegate: SliverChildBuilderDelegate(
        (context, index) => buildGridTile(photos[index], index),
        childCount: photos.length,
      ),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: effectiveGridCols,
        crossAxisSpacing: _gridSpacing,
        mainAxisSpacing: 8,
        childAspectRatio: _GridFocus.aspect,
      ),
    );
    return <Widget>[
      isTabletPortrait
          ? buildResponsiveStageSliverWrapper(
              spec: windowSpec,
              horizontalPadding: hPad,
              topPadding: 16.0,
              bottomPadding: 12.0,
              sliver: plainGrid,
            )
          : SliverPadding(
              padding: EdgeInsets.fromLTRB(
                leftPad,
                isTabletLandscape ? 0.0 : 16.0,
                rightPad,
                12.0,
              ),
              sliver: plainGrid,
            ),
    ];
  }

  Widget _buildEmptyFeaturedState(
    AlbumModel album,
    AdaptivePhotoTheme theme, {
    bool isTabletLandscape = false,
    AlbumPhotoFilter effectiveFilter = AlbumPhotoFilter.featured,
    bool hasHiddenPhotos = false,
  }) {
    final bool allHiddenForMe =
        effectiveFilter == AlbumPhotoFilter.all && hasHiddenPhotos;
    final IconData iconData = switch (effectiveFilter) {
      AlbumPhotoFilter.all when hasHiddenPhotos =>
        Icons.visibility_off_outlined,
      AlbumPhotoFilter.mineOnly => Icons.person_outline_rounded,
      AlbumPhotoFilter.partnerOnly => Icons.favorite_border_rounded,
      AlbumPhotoFilter.mutualFavorite => Icons.favorite_rounded,
      _ => Icons.auto_awesome_outlined,
    };
    final String headline = switch (effectiveFilter) {
      AlbumPhotoFilter.all when hasHiddenPhotos => '本册照片均已仅对你隐藏',
      AlbumPhotoFilter.mineOnly => '这册还没有你上传的照片',
      AlbumPhotoFilter.partnerOnly => '这册还没有 Ta 上传的照片',
      AlbumPhotoFilter.mutualFavorite => '这册还没有双人挚爱瞬间',
      _ => '这册还没有精选瞬间',
    };
    final String bodyText = switch (effectiveFilter) {
      AlbumPhotoFilter.all when hasHiddenPhotos =>
        '你已将本册中的全部照片设为「仅我隐藏」，伴侣视角仍完整保留；可前往「双人动态 → 仅我隐藏」随时恢复展示',
      AlbumPhotoFilter.mineOnly => '从本机导入照片到这本相册后，这里会展示由你记录的瞬间',
      AlbumPhotoFilter.partnerOnly => '等 Ta 往这本相册里添加或同步新照片后，就会出现在这里',
      AlbumPhotoFilter.mutualFavorite => '你和 Ta 同时为同一张照片点亮心动，就会点亮双人挚爱收录到这里',
      _ => '给照片点亮心动、写下悄悄话或录一段留声，都会自动收录到精选里',
    };
    return Padding(
      key: isTabletLandscape ? const Key('split_right_pane_top') : null,
      padding: EdgeInsets.fromLTRB(
        isTabletLandscape ? 12 : 24,
        isTabletLandscape ? 0 : 32,
        isTabletLandscape ? 16 : 24,
        32,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420.0),
          child: OpticalRimOverlay(
            theme: theme,
            borderRadius: theme.cardRadius,
            inset: theme.cardBorderWidth,
            child: Container(
              key: const Key('album_featured_empty_state'),
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(theme.cardRadius),
                color: theme.paperFrameBg,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
                boxShadow: theme.opticalCardShadows(compact: true),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.accent.withValues(
                        alpha: theme.isLight ? 0.10 : 0.16,
                      ),
                    ),
                    child: Icon(
                      iconData,
                      size: 25,
                      color: theme.accent,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    headline,
                    textAlign: TextAlign.center,
                    style: AppTheme.chapterQuoteStyle.copyWith(
                      fontSize: 16,
                      color: theme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    bodyText,
                    textAlign: TextAlign.center,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12.5,
                      height: 1.45,
                      color: theme.textSecondary,
                    ),
                  ),
                  if (!allHiddenForMe) ...<Widget>[
                    const SizedBox(height: 18),
                    SpringPressable(
                      key: const Key('album_featured_empty_reset_btn'),
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _photoFilter = AlbumPhotoFilter.all;
                          _selectedPhotoIds.clear();
                        });
                        _scheduleSyncHeaderPinned();
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.controlActiveBg,
                        ),
                        child: Text(
                          '回看全部照片',
                          style: TextStyle(
                            color: theme.controlActiveFg,
                            fontSize: 13.2,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyAlbumState(
    AlbumModel album,
    AdaptivePhotoTheme theme, {
    bool isTabletLandscape = false,
  }) {
    return Padding(
      key: isTabletLandscape ? const Key('split_right_pane_top') : null,
      padding: EdgeInsets.fromLTRB(
        isTabletLandscape ? 12 : 24,
        isTabletLandscape ? 0 : 32,
        isTabletLandscape ? 16 : 24,
        32,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420.0),
          child: OpticalRimOverlay(
            theme: theme,
            borderRadius: theme.cardRadius,
            inset: theme.cardBorderWidth,
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(theme.cardRadius),
                color: theme.paperFrameBg,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
                boxShadow: theme.opticalCardShadows(compact: true),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.accent.withValues(
                        alpha: theme.isLight ? 0.10 : 0.16,
                      ),
                    ),
                    child: Icon(
                      Icons.add_photo_alternate_outlined,
                      size: 28,
                      color: theme.accent,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '这本画册还在等第一帧光影',
                    textAlign: TextAlign.center,
                    style: AppTheme.chapterQuoteStyle.copyWith(
                      fontSize: 16,
                      color: theme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '从手机相册多选导入，或者当场拍一张放进来',
                    textAlign: TextAlign.center,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12.5,
                      color: theme.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  SpringPressable(
                    onTap: () => _addPhotosToThisAlbum(album, theme),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.controlActiveBg,
                      ),
                      child: Text(
                        '立刻添置照片',
                        style: TextStyle(
                          color: theme.controlActiveFg,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildClosingFooter(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) {
    final closingText = album.closingLine.isNotEmpty
        ? album.closingLine
        : '那天的风与光线，都藏进了这一册里';
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 16, 28, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 24,
            height: 1.0,
            margin: const EdgeInsets.only(bottom: 12),
            color: theme.dividerColor,
          ),
          Text(
            closingText,
            key: const Key('album_closing_line_text'),
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.secondaryMetaStyle.copyWith(
              fontSize: 12.5,
              height: 1.5,
              color: theme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openSelectionMoreMenu(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final count = _selectedPhotoIds.length;
    final bool canSetCover = count == 1;
    final bool canCompare = count == 2;
    final bool hasSelection = count > 0;
    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('album_selection_more_sheet'),
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.78,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                key: const Key('album_compare_btn'),
                leading: Icon(
                  Icons.compare_rounded,
                  color: canCompare
                      ? theme.accent
                      : theme.textSecondary.withValues(alpha: 0.48),
                ),
                title: Text(
                  '双图对比',
                  style: ThemeTypography.bodyStyle(
                    color: canCompare
                        ? theme.textPrimary
                        : theme.textSecondary.withValues(alpha: 0.55),
                    fontWeight: canCompare ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
                subtitle: Text(
                  canCompare ? '同步 5× 放大对比所选 2 张照片' : '请正好选中 2 张照片以开启对比',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(
                  canCompare ? 'compare' : 'compare_disabled',
                ),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_selection_batch_edit_tile'),
                leading: Icon(
                  Icons.edit_note_rounded,
                  color: hasSelection
                      ? theme.accent
                      : theme.textSecondary.withValues(alpha: 0.48),
                ),
                title: Text(
                  '批量整理',
                  style: ThemeTypography.bodyStyle(
                    color: hasSelection
                        ? theme.textPrimary
                        : theme.textSecondary.withValues(alpha: 0.55),
                  ),
                ),
                subtitle: Text(
                  hasSelection ? '统一修改所选 $count 张照片的地点与日期' : '请先选中至少 1 张照片',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(
                  hasSelection ? 'batch_edit' : 'none_selected',
                ),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                enabled: hasSelection,
                title: Text('拍摄日期与城市', style: ThemeTypography.bodyStyle(color: theme.textPrimary)),
                onTap: () => Navigator.of(sheetCtx).pop('capture'),
              ),
              ListTile(
                enabled: hasSelection,
                title: Text('标签', style: ThemeTypography.bodyStyle(color: theme.textPrimary)),
                onTap: () => Navigator.of(sheetCtx).pop('tags'),
              ),
              ListTile(
                key: const Key('album_selection_batch_print_tile'),
                leading: Icon(
                  Icons.print_outlined,
                  color: hasSelection
                      ? theme.accent
                      : theme.textSecondary.withValues(alpha: 0.48),
                ),
                title: Text(
                  '批量冲印卡',
                  style: ThemeTypography.bodyStyle(
                    color: hasSelection
                        ? theme.textPrimary
                        : theme.textSecondary.withValues(alpha: 0.55),
                  ),
                ),
                subtitle: Text(
                  hasSelection
                      ? '导出所选 $count 张 4×6 实体冲印卡与声纹拍立得'
                      : '请先选中至少 1 张照片',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(
                  hasSelection ? 'batch_print' : 'none_selected',
                ),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_selection_triage_tile'),
                leading: Icon(Icons.bolt_rounded, color: theme.accent),
                title: Text(
                  '闪电筛图',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '左滑待删 · 右滑保留 · 上滑心动',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('triage'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_move_to_vault_btn'),
                leading: Icon(
                  Icons.lock_outline_rounded,
                  color: hasSelection
                      ? theme.accent
                      : theme.textSecondary.withValues(alpha: 0.48),
                ),
                title: Text(
                  '移入隐私暗室',
                  style: ThemeTypography.bodyStyle(
                    color: hasSelection
                        ? theme.textPrimary
                        : theme.textSecondary.withValues(alpha: 0.55),
                  ),
                ),
                subtitle: Text(
                  hasSelection ? '硬件级加密迁移所选 $count 张照片' : '请先选中至少 1 张照片',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(
                  hasSelection ? 'vault' : 'none_selected',
                ),
              ),
              if (canSetCover) ...<Widget>[
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('album_selection_set_cover_tile'),
                  leading: Icon(
                    Icons.photo_album_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '设为封面',
                    style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                  ),
                  onTap: () => Navigator.of(sheetCtx).pop('set_cover'),
                ),
              ],
            ],
          ),
        );
      },
    );

    if (!mounted || action == null) return;
    if (action == 'compare') {
      await _openCompareSelected(album, theme);
    } else if (action == 'compare_disabled') {
      GlassToast.show(
        context,
        '请正好选择 2 张照片以开启双图对比',
        theme: theme,
        icon: Icons.compare_rounded,
      );
    } else if (action == 'none_selected') {
      GlassToast.show(
        context,
        '请先勾选至少 1 张照片',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
    } else if (action == 'capture' || action == 'tags') {
      if (!_guardCuratorMutation(album, theme, actionLabel: '批量编辑照片信息')) return;
      final byId = {for (final p in album.photos) p.id: p};
      await editPhotoSelection(context, theme, widget.libraryStore,
          _selectedPhotoIds.map((id) => byId[id]).whereType<PhotoItem>().toList(), tags: action == 'tags');
    } else if (action == 'batch_edit') {
      await _batchEditSelectedPhotos(album, theme);
    } else if (action == 'batch_print') {
      await _openBatchPrintForSelected(album, theme);
    } else if (action == 'triage') {
      await _openQuickTriage(album, theme);
    } else if (action == 'vault') {
      await _moveSelectedPhotosToVault(album, theme);
    } else if (action == 'set_cover' && _selectedPhotoIds.length == 1) {
      widget.libraryStore.setAlbumCover(
        albumId: album.albumId,
        photoId: _selectedPhotoIds.first,
      );
      V3HapticsBridge.trigger('light_tap');
      setState(() {
        _selectedPhotoIds.clear();
        _isSelecting = false;
      });
      GlassToast.show(
        context,
        '已设为「${album.title}」封面',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
    }
  }

  Future<void> _openCollageForSelected(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.length < 2 || _selectedPhotoIds.length > 6) return;
    final entries = album.photos
        .where((p) => _selectedPhotoIds.contains(p.id))
        .map((p) => LibraryPhotoEntry(album: album, photo: p))
        .toList(growable: false);
    if (entries.length < 2) return;
    V3HapticsBridge.trigger('light_tap');
    await openEditorialCollageStudioPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      initialEntries: entries,
    );
  }

  void _selectAllForCurrentDay(
    AlbumModel album,
    List<PhotoItem> displayPhotos,
  ) {
    if (displayPhotos.isEmpty) return;
    PhotoItem? anchor;
    if (_selectedPhotoIds.isNotEmpty) {
      final String lastId = _selectedPhotoIds.last;
      anchor = displayPhotos.where((p) => p.id == lastId).firstOrNull;
    }
    anchor ??= displayPhotos.first;
    final String dayKey = AlbumDayChapterBuilder.resolvePhotoSelectionDateKey(
      anchor,
    );
    final List<PhotoItem> dayPhotos = displayPhotos
        .where(
          (p) =>
              AlbumDayChapterBuilder.resolvePhotoSelectionDateKey(p) == dayKey,
        )
        .toList(growable: false);
    if (dayPhotos.isEmpty) return;
    final bool allSelected = dayPhotos.every(
      (p) => _selectedPhotoIds.contains(p.id),
    );
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      if (allSelected) {
        for (final p in dayPhotos) {
          _selectedPhotoIds.remove(p.id);
        }
      } else {
        for (final p in dayPhotos) {
          _selectedPhotoIds.add(p.id);
        }
      }
    });
  }

  Future<void> _shareSelectedPhotos(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    final List<PhotoItem> selected = <PhotoItem>[
      for (final String id in _selectedPhotoIds)
        if (_findPhotoForTriage(album, id) case final PhotoItem item) item,
    ];
    if (selected.isEmpty) return;

    final List<String> localPaths = <String>[];
    for (final PhotoItem item in selected) {
      final String p = item.assetPath.trim();
      if (p.isNotEmpty &&
          !p.startsWith('sync://') &&
          !p.startsWith('assets/') &&
          !p.startsWith('asset:')) {
        localPaths.add(p);
      }
    }

    if (localPaths.isEmpty) {
      if (selected.length == 1) {
        await showPostcardExportSheet(
          context,
          entry: LibraryPhotoEntry(album: album, photo: selected.first),
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          coupleSpaceStore: widget.coupleSpaceStore,
          theme: theme,
        );
        return;
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        '当前选中照片尚未落盘到本机，可勾选 2~6 张使用「拼图」导出',
        theme: theme,
        icon: Icons.ios_share_rounded,
      );
      return;
    }

    final snapshots = [
      for (final photo in selected)
        PhotoShareSnapshot(
          LibraryPhotoEntry(album: album, photo: photo),
          widget.libraryStore,
          widget.coupleSpaceStore,
        ),
    ];
    final orderedUniquePaths = localPaths.toSet().toList(growable: false);
    final motionCount = selected.where((p) => p.isLivePhoto).length;
    final privacy = await choosePrivatePhotoShare(
      context,
      filePaths: orderedUniquePaths,
      motionCount: motionCount,
      canPublish: () => mounted && snapshots.every((s) => s.stillAllowed),
    );
    if (!mounted || privacy == null) return;
    if (snapshots.any((snapshot) => !snapshot.stillAllowed)) {
      GlassToast.show(context, '照片状态已变化，请重新选择', theme: theme);
      return;
    }
    final res = orderedUniquePaths.length == 1
        ? await MediaImportService.instance.shareFile(
            orderedUniquePaths.first,
            privacy: privacy,
            canPublish: () => mounted && snapshots.every((s) => s.stillAllowed),
          )
        : await MediaImportService.instance.shareFiles(
            orderedUniquePaths,
            privacy: privacy,
            canPublish: () => mounted && snapshots.every((s) => s.stillAllowed),
          );
    if (!mounted || res.ok) return;
    GlassToast.show(
      context,
      privacy ? '隐私分享失败，请确认照片仍可访问且为支持的 JPEG 或 PNG' : '拉起系统分享失败，请重试',
      theme: theme,
      icon: Icons.error_outline_rounded,
    );
  }

  Future<void> _openBatchPrintForSelected(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty) {
      GlassToast.show(
        context,
        '请先勾选至少 1 张照片',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    final entries = <LibraryPhotoEntry>[
      for (final photo in album.photos)
        if (_selectedPhotoIds.contains(photo.id))
          LibraryPhotoEntry(album: album, photo: photo),
    ];
    if (entries.isEmpty) return;
    if (entries.length > PostcardBatchPrintRenderer.maxBatchCount) {
      GlassToast.show(
        context,
        '单次最多冲印 50 张，已载入前 50 张分批导出',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
    }
    final summary = await showPostcardBatchPrintSheet(
      context,
      entries: entries,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      coupleSpaceStore: widget.coupleSpaceStore,
      theme: theme,
    );
    if (!mounted || summary == null) return;
    if (!summary.cancelled &&
        summary.succeededCount > 0 &&
        summary.failedCount == 0) {
      setState(() {
        _selectedPhotoIds.clear();
        _isSelecting = false;
      });
    }
  }

  Widget _buildSelectionBottomBar(
    AlbumModel album,
    AdaptivePhotoTheme theme, {
    required List<PhotoItem> displayPhotos,
  }) {
    final count = _selectedPhotoIds.length;
    final canCollage = count >= 2 && count <= 6;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final buttonHPad = compact ? 9.0 : 11.5;
    final buttonFontSize = compact ? 11.6 : 12.2;
    final buttonGap = compact ? 5.0 : 7.0;
    final Color shadowInk = theme.pack.opticalShadowInk;

    Widget buildQuickIconChip({
      required Key chipKey,
      required IconData icon,
      required String label,
      required bool enabled,
      required VoidCallback onTap,
    }) {
      return Semantics(
        button: true,
        enabled: enabled,
        label: label,
        child: Opacity(
          opacity: enabled ? 1.0 : 0.45,
          child: SpringPressable(
            key: chipKey,
            onTap: enabled ? onTap : null,
            borderRadius: 999,
            rippleColor: theme.accent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              child: Center(
                widthFactor: 1.0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.surfaceSecondary,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(icon, size: 13.5, color: theme.accent),
                      const SizedBox(width: 4),
                      Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        style: ThemeTypography.metaStyle(
                          fontSize: 11.2,
                          fontWeight: FontWeight.w500,
                          color: theme.textPrimary,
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

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        key: const Key('album_selection_bottom_bar'),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 14,
          vertical: 9,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          color: theme.glassFillElevated,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(alpha: theme.isLight ? 0.08 : 0.30),
              blurRadius: 20,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    '已选 $count 帧',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: compact ? 11.8 : 12.5,
                      fontWeight: FontWeight.w600,
                      color: theme.textPrimary,
                      fontFeatures: ThemeTypography.tabularFigures,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            buildQuickIconChip(
                              chipKey:
                                  const Key('album_selection_select_day_btn'),
                              icon: Icons.select_all_rounded,
                              label: '全选当天',
                              enabled: displayPhotos.isNotEmpty,
                              onTap: () =>
                                  _selectAllForCurrentDay(album, displayPhotos),
                            ),
                            const SizedBox(width: 6),
                            buildQuickIconChip(
                              chipKey: const Key('album_selection_vault_btn'),
                              icon: Icons.lock_outline_rounded,
                              label: '移入暗室',
                              enabled: count > 0,
                              onTap: () =>
                                  unawaited(_moveSelectedPhotosToVault(album, theme)),
                            ),
                            const SizedBox(width: 6),
                            buildQuickIconChip(
                              chipKey: const Key('album_selection_share_btn'),
                              icon: Icons.ios_share_rounded,
                              label: '分享',
                              enabled: count > 0,
                              onTap: () =>
                                  unawaited(_shareSelectedPhotos(album, theme)),
                            ),
                            const SizedBox(width: 6),
                            buildQuickIconChip(
                              chipKey: const Key('album_selection_guest_showcase_btn'),
                              icon: Icons.visibility_outlined,
                              label: '借人看图',
                              enabled: count > 0,
                              onTap: () => unawaited(
                                GuestShowcaseLockController.instance.begin(
                                  context,
                                  library: widget.libraryStore,
                                  couple: widget.coupleSpaceStore,
                                  albumId: album.albumId,
                                  selectedIds: Set<String>.of(_selectedPhotoIds),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: buttonGap,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: <Widget>[
                  if (canCollage)
                    Semantics(
                      button: true,
                      label: '拼图',
                      child: Tooltip(
                        message: '高定出片拼图',
                        child: SpringPressable(
                          key: const Key('album_selection_collage_btn'),
                          onTap: () => _openCollageForSelected(album, theme),
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: compact ? 8.5 : 10.5,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.accent.withValues(
                                alpha: theme.isLight ? 0.14 : 0.24,
                              ),
                              border: Border.all(
                                color: theme.accent.withValues(alpha: 0.4),
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Text(
                              '拼图',
                              style: TextStyle(
                                fontSize: buttonFontSize,
                                fontWeight: FontWeight.w600,
                                color: theme.accent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Semantics(
                    button: true,
                    enabled: count > 0,
                    label: '批量冲印卡',
                    child: Tooltip(
                      message: '批量导出 4×6 冲印卡',
                      child: Opacity(
                        opacity: count > 0 ? 1.0 : 0.45,
                        child: SpringPressable(
                          key: const Key('album_selection_batch_print_btn'),
                          onTap: count == 0
                              ? null
                              : () => unawaited(
                                  _openBatchPrintForSelected(album, theme),
                                ),
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: compact ? 8.5 : 10.5,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.cardSurfaceBg,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.print_outlined,
                                  size: compact ? 13 : 14,
                                  color: theme.accent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '批量冲印卡',
                                  style: TextStyle(
                                    fontSize: buttonFontSize,
                                    fontWeight: FontWeight.w600,
                                    color: theme.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '移入相册',
                    child: Tooltip(
                      message: '移入相册',
                      child: SpringPressable(
                        key: const Key('album_selection_move_btn'),
                        onTap: count == 0
                            ? () {}
                            : () => _moveSelectedPhotos(album, theme),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: buttonHPad,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: count == 0
                                ? theme.controlActiveBg.withValues(alpha: 0.35)
                                : theme.controlActiveBg,
                          ),
                          child: Text(
                            '移入相册',
                            style: TextStyle(
                              fontSize: buttonFontSize,
                              fontWeight: FontWeight.w600,
                              color: theme.controlActiveFg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '删除',
                    child: Tooltip(
                      message: '删除所选照片',
                      child: SpringPressable(
                        key: const Key('album_selection_delete_btn'),
                        onTap: count == 0
                            ? () {}
                            : () => _deleteSelectedPhotos(album, theme),
                        borderRadius: 999,
                        rippleColor: theme.dangerColor,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: buttonHPad,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.dangerColor.withValues(
                              alpha: count == 0 ? 0.10 : 0.16,
                            ),
                          ),
                          child: Text(
                            '删除',
                            style: TextStyle(
                              fontSize: buttonFontSize,
                              fontWeight: FontWeight.w500,
                              color: count == 0
                                  ? theme.textSecondary
                                  : theme.dangerColor,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '更多操作',
                    child: Tooltip(
                      message: '更多操作',
                      child: SpringPressable(
                        key: const Key('album_selection_more_btn'),
                        onTap: () => _openSelectionMoreMenu(album, theme),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 9 : 11,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.cardSurfaceBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                '更多',
                                style: TextStyle(
                                  fontSize: buttonFontSize,
                                  fontWeight: FontWeight.w500,
                                  color: theme.textPrimary,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.more_horiz_rounded,
                                size: compact ? 14 : 15,
                                color: theme.textPrimary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 相册看图 O(1) 懒查找缩略图映射：
/// 打开看图器瞬间不再遍历全册照片构造所有 `ImageProvider`，直接透传被点击卡片当前精确实例，
/// 其余照片仅在看图器实际按 ID 请求时懒创建并缓存。
class _AlbumLazyThumbProviderMap extends MapBase<String, ImageProvider>
    implements ViewerThumbnailSource {
  _AlbumLazyThumbProviderMap({
    required List<PhotoItem> photos,
    required PhotoItem seedPhoto,
    required ImageProvider seedProvider,
    required ImageProvider Function(PhotoItem photo) resolveFallback,
  }) : this._internal(photos, seedPhoto, seedProvider, resolveFallback);

  _AlbumLazyThumbProviderMap._internal(
    this._photos,
    this._seedPhoto,
    ImageProvider seedProvider,
    this._resolveFallback,
  ) {
    _cache[_seedPhoto.id] = seedProvider;
  }

  static const int _maxCachedProviders = 96;
  final List<PhotoItem> _photos;
  final PhotoItem _seedPhoto;
  final ImageProvider Function(PhotoItem photo) _resolveFallback;
  final LinkedHashMap<String, ImageProvider> _cache =
      LinkedHashMap<String, ImageProvider>();
  Map<String, PhotoItem>? _photoIndex;

  @override
  ImageProvider? thumbnailFor(PhotoItem photo) {
    final source = photo.id == _seedPhoto.id
        ? _seedPhoto
        : _ensurePhotoIndex()[photo.id];
    if (source == null ||
        source.assetPath != photo.assetPath ||
        source.sha256 != photo.sha256 ||
        source.isAnimatedImage != photo.isAnimatedImage) {
      return null;
    }
    return this[photo.id];
  }

  Map<String, PhotoItem> _ensurePhotoIndex() {
    final existing = _photoIndex;
    if (existing != null) return existing;
    final map = <String, PhotoItem>{};
    for (final p in _photos) {
      // Match the first occurrence selected by the viewer for legacy duplicates.
      map[p.id] ??= p;
    }
    _photoIndex = map;
    return map;
  }

  void _trimCacheIfNeeded() {
    while (_cache.length > _maxCachedProviders) {
      _cache.remove(_cache.keys.first);
    }
  }

  @override
  ImageProvider? operator [](Object? key) {
    if (key is! String) return null;
    final cached = _cache[key];
    if (cached != null) return cached;
    final photo = key == _seedPhoto.id ? _seedPhoto : _ensurePhotoIndex()[key];
    if (photo == null) return null;
    final created = _resolveFallback(photo);
    _cache[key] = created;
    _trimCacheIfNeeded();
    return created;
  }

  @override
  void operator []=(String key, ImageProvider value) {
    _cache[key] = value;
    _trimCacheIfNeeded();
  }

  @override
  void clear() {
    _cache.clear();
  }

  @override
  Iterable<String> get keys => _cache.keys;

  @override
  ImageProvider? remove(Object? key) => _cache.remove(key);
}
