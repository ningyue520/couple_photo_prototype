import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../services/album_library_store.dart';
import '../../services/haptics_service.dart';
import '../../services/memory_interaction_store.dart';
import '../../services/photo_warmup_service.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../utils/timeline_virtual_index.dart';
import '../../widgets/app_responsive_stage.dart';
import '../../widgets/bounded_page_keep_alive.dart';
import '../../widgets/detent_pinch_zoom_stage.dart';
import '../../widgets/gallery_modal_sheet.dart';
import '../../widgets/gallery_photo_card.dart';
import '../../widgets/grid_drag_select_controller.dart';
import '../../widgets/keep_alive_tab_stage.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';
import '../../widgets/timeline_fast_scrubber.dart';
import '../../widgets/timeline_year_month_views.dart';
import 'home_paging_physics.dart';
import 'home_types.dart';

/// 首页「全部时光」连续 5 档光学变焦环档位序列：`2列 ↔ 3列 ↔ 4列 ↔ 月 ↔ 年`。
enum TimelinePinchDetent {
  day2('2列', 2.0, TimelineZoomLevel.day, 2),
  day3('3列', 3.0, TimelineZoomLevel.day, 3),
  day4('4列', 4.0, TimelineZoomLevel.day, 4),
  month('月', 5.4, TimelineZoomLevel.month, 4),
  year('年', 7.2, TimelineZoomLevel.year, 4);

  const TimelinePinchDetent(
    this.label,
    this.visualColumns,
    this.zoomLevel,
    this.gridColumns,
  );

  final String label;
  final double visualColumns;
  final TimelineZoomLevel zoomLevel;
  final int gridColumns;

  static const List<PinchZoomDetent<TimelinePinchDetent>> orderedDetents =
      <PinchZoomDetent<TimelinePinchDetent>>[
        PinchZoomDetent<TimelinePinchDetent>(
          value: TimelinePinchDetent.day2,
          label: '2列',
          visualColumns: 2.0,
        ),
        PinchZoomDetent<TimelinePinchDetent>(
          value: TimelinePinchDetent.day3,
          label: '3列',
          visualColumns: 3.0,
        ),
        PinchZoomDetent<TimelinePinchDetent>(
          value: TimelinePinchDetent.day4,
          label: '4列',
          visualColumns: 4.0,
        ),
        PinchZoomDetent<TimelinePinchDetent>(
          value: TimelinePinchDetent.month,
          label: '月',
          visualColumns: 5.4,
        ),
        PinchZoomDetent<TimelinePinchDetent>(
          value: TimelinePinchDetent.year,
          label: '年',
          visualColumns: 7.2,
        ),
      ];

  static List<PinchZoomDetent<TimelinePinchDetent>> orderedDetentsFor(
    AppWindowSpec spec,
  ) {
    final int c0 = spec.timelineColumnsForDetent(0);
    final int c1 = spec.timelineColumnsForDetent(1);
    final int c2 = spec.timelineColumnsForDetent(2);
    if (c0 == 2 && c1 == 3 && c2 == 4) {
      return orderedDetents;
    }
    return <PinchZoomDetent<TimelinePinchDetent>>[
      PinchZoomDetent<TimelinePinchDetent>(
        value: TimelinePinchDetent.day2,
        label: '$c0列',
        visualColumns: c0.toDouble(),
      ),
      PinchZoomDetent<TimelinePinchDetent>(
        value: TimelinePinchDetent.day3,
        label: '$c1列',
        visualColumns: c1.toDouble(),
      ),
      PinchZoomDetent<TimelinePinchDetent>(
        value: TimelinePinchDetent.day4,
        label: '$c2列',
        visualColumns: c2.toDouble(),
      ),
      PinchZoomDetent<TimelinePinchDetent>(
        value: TimelinePinchDetent.month,
        label: '月',
        visualColumns: c2 * 1.32,
      ),
      PinchZoomDetent<TimelinePinchDetent>(
        value: TimelinePinchDetent.year,
        label: '年',
        visualColumns: c2 * 1.68,
      ),
    ];
  }

  static TimelinePinchDetent fromState(
    TimelineZoomLevel zoomLevel,
    int gridColumns,
  ) {
    return switch (zoomLevel) {
      TimelineZoomLevel.year => TimelinePinchDetent.year,
      TimelineZoomLevel.month => TimelinePinchDetent.month,
      TimelineZoomLevel.day => switch (gridColumns) {
        <= 2 => TimelinePinchDetent.day2,
        >= 4 => TimelinePinchDetent.day4,
        _ => TimelinePinchDetent.day3,
      },
    };
  }

  static TimelinePinchDetent fromDayTier(
    TimelineZoomLevel zoomLevel,
    int dayDetentTier,
  ) {
    return switch (zoomLevel) {
      TimelineZoomLevel.year => TimelinePinchDetent.year,
      TimelineZoomLevel.month => TimelinePinchDetent.month,
      TimelineZoomLevel.day => switch (dayDetentTier.clamp(0, 2)) {
        0 => TimelinePinchDetent.day2,
        2 => TimelinePinchDetent.day4,
        _ => TimelinePinchDetent.day3,
      },
    };
  }
}

/// 首页「全部时光」照片时间流视图（V10.0 全栈体验重塑版）：
/// - 搭载 [DetentPinchZoomStage] 光学变焦环级 5 档连续多段式双指缩放引擎（`2列 ↔ 3列 ↔ 4列 ↔ 月 ↔ 年`），
///   二指触屏零 `setState` 物理锁定滚动、真实双指焦点缩放、四阶线性马达段落触感与顶部光学刻度浮标；
/// - 顶栏 `2列 / 3列 / 4列` 与 `日 / 月 / 年` 胶囊随双指连续进度 120Hz 实时联动；
/// - 缩略图走 `PhotoImageProviders.sharedGridTile` 共享标准解码桶与 `entry.photo.smartAlignment` AI 人脸锚点防裁脸；
/// - 集成 [GridDragSelectController] 支持多选态横向触发滑动连选与上下边缘自动滚屏；
/// - 实时向 [PhotoWarmupService] 汇报滚动速度分档，高速甩滑自动暂停昂贵预热解码。
class HomeTimelineView extends StatefulWidget {
  const HomeTimelineView({
    super.key,
    this.scrollController,
    this.scrollToTopSignal,
    required this.theme,
    required this.interactionStore,
    required this.filteredEntries,
    this.entriesForFilter,
    required this.gridColumns,
    required this.timelineFilter,
    required this.isSelecting,
    required this.selectedCompositeKeys,
    required this.hiddenSourcePhotoId,
    required this.safeBottom,
    required this.compositeKeyFor,
    this.keyForPhotoId,
    this.onScrollMetricsChanged,
    required this.onGridColumnsChanged,
    required this.onToggleSelecting,
    required this.onFilterChanged,
    required this.onEmptyActionTap,
    required this.onToggleSelectEntry,
    required this.onStartSelectEntry,
    this.onOpenPhoto,
    this.onOpenPhotoWithRect,
    this.onOpenPhotoWithProvider,
    this.initialZoomLevel = TimelineZoomLevel.day,
    this.onZoomLevelChanged,
    this.pinchSoundEnabled = true,
    this.isCouplePaired = false,
    this.onSetSelectEntry,
    this.onPinchHapticCue,
  });

  final ScrollController? scrollController;
  final ValueListenable<int>? scrollToTopSignal;
  final AdaptivePhotoTheme theme;
  final MemoryInteractionStore interactionStore;
  final List<LibraryPhotoEntry> filteredEntries;
  final List<LibraryPhotoEntry> Function(TimelineFilter filter)? entriesForFilter;
  final int gridColumns;
  final TimelineFilter timelineFilter;
  final bool isSelecting;
  final Set<String> selectedCompositeKeys;
  final ValueListenable<String?> hiddenSourcePhotoId;
  final double safeBottom;
  final String Function(LibraryPhotoEntry entry) compositeKeyFor;
  final GlobalKey Function(String photoId)? keyForPhotoId;
  final void Function(double delta, double pixels)? onScrollMetricsChanged;
  final ValueChanged<int> onGridColumnsChanged;
  final VoidCallback onToggleSelecting;
  final ValueChanged<TimelineFilter> onFilterChanged;
  final VoidCallback onEmptyActionTap;
  final void Function(String compositeKey, bool currentlySelected)
  onToggleSelectEntry;
  final ValueChanged<String> onStartSelectEntry;
  final void Function(List<LibraryPhotoEntry> entries, int index)? onOpenPhoto;
  final void Function(
    List<LibraryPhotoEntry> entries,
    int index,
    Rect? Function(String photoId) resolveRect,
  )?
  onOpenPhotoWithRect;
  final void Function(
    List<LibraryPhotoEntry> entries,
    int index,
    Rect? Function(String photoId) resolveRect,
    ImageProvider initialProvider,
  )?
  onOpenPhotoWithProvider;
  final TimelineZoomLevel initialZoomLevel;
  final ValueChanged<TimelineZoomLevel>? onZoomLevelChanged;
  final bool pinchSoundEnabled;
  final bool isCouplePaired;
  final void Function(String compositeKey, bool targetSelected)? onSetSelectEntry;
  final ValueChanged<HapticCue>? onPinchHapticCue;

  @override
  State<HomeTimelineView> createState() => _HomeTimelineViewState();
}

class _HomeTimelineViewState extends State<HomeTimelineView> {
  final Map<String, GlobalKey> _ownedPhotoKeys = <String, GlobalKey>{};
  final Map<TimelineFilter, GlobalKey> _filterChipKeys =
      <TimelineFilter, GlobalKey>{
        for (final f in TimelineFilter.values) f: GlobalKey(),
      };
  late final PageController _filterPageCtrl;
  late final ValueNotifier<double> _filterPageValue;
  final ScrollController _chipScrollCtrl = ScrollController();
  final Map<TimelineFilter, ScrollController> _dayScrollControllers =
      <TimelineFilter, ScrollController>{};
  final ScrollController _monthScrollCtrl = ScrollController();

  late TimelineZoomLevel _zoomLevel;
  late int _dayDetentTier;
  late final DetentPinchZoomController<TimelinePinchDetent> _pinchController;
  final GridDragSelectController _dragSelectController =
      GridDragSelectController();

  // A disabled, retained region may end its controller session on rebuild.
  // Never let that cancel the visible page's drag selection.
  final _inactiveSelection = GridDragSelectController();

  String? _pendingDayMonthKey;
  int? _pendingMonthYear;

  int? _programmaticTargetPage;
  int _programmaticAnimToken = 0;
  bool _isUserDragging = false;
  late final TimelineFilter _externalControllerFilter;
  double _lastVerticalPixels = 0.0;
  int _lastScrollUpdateMs = 0;
  final ValueNotifier<bool> _scrubMicroTierNotifier = ValueNotifier<bool>(false);
  Timer? _scrubRecoverTimer;
  Timer? _scrubPrebuildTimer;
  final Set<String> _scrubPrebuildQueuedShas = <String>{};
  final List<PhotoItem> _scrubPrebuildCandidates = <PhotoItem>[];

  // 按筛选栏目分别缓存日期分组、索引表与按月/按年聚合结果，确保切换零卡顿。
  final Map<TimelineFilter, _MemoizedTimelinePage> _pageCache =
      <TimelineFilter, _MemoizedTimelinePage>{};
  List<LibraryPhotoEntry>? _cachedMonthsEntriesRef;
  List<TimelineMonthGroup> _cachedMonths = const <TimelineMonthGroup>[];
  List<LibraryPhotoEntry>? _cachedYearsEntriesRef;
  List<TimelineYearGroup> _cachedYears = const <TimelineYearGroup>[];

  static int _indexOfFilter(TimelineFilter filter) =>
      TimelineFilter.values.indexOf(filter).clamp(
        0,
        TimelineFilter.values.length - 1,
      );

  static int _tierFromLegacyColumns(int gridColumns) {
    if (gridColumns <= 2) return 0;
    if (gridColumns >= 4) return 2;
    return 1;
  }

  bool _usesStandardPhoneColumns(AppWindowSpec spec) =>
      spec.timelineColumnsForDetent(0) == 2;

  int _effectiveGridColumnsFor(AppWindowSpec spec) {
    if (_usesStandardPhoneColumns(spec)) {
      return widget.gridColumns;
    }
    return spec.timelineColumnsForDetent(_dayDetentTier.clamp(0, 2));
  }

  TimelinePinchDetent _activeDetentFor(AppWindowSpec spec) {
    if (_usesStandardPhoneColumns(spec)) {
      return TimelinePinchDetent.fromState(_zoomLevel, widget.gridColumns);
    }
    return TimelinePinchDetent.fromDayTier(_zoomLevel, _dayDetentTier);
  }

  @override
  void initState() {
    super.initState();
    _zoomLevel = widget.initialZoomLevel;
    _dayDetentTier = _tierFromLegacyColumns(widget.gridColumns);
    final initialDetent = TimelinePinchDetent.fromState(
      _zoomLevel,
      widget.gridColumns,
    );
    _pinchController = DetentPinchZoomController<TimelinePinchDetent>(
      detents: TimelinePinchDetent.orderedDetents,
      initialIndex: initialDetent.index,
    );
    final initialIdx = _indexOfFilter(widget.timelineFilter);
    _externalControllerFilter = widget.timelineFilter;
    _filterPageCtrl = PageController(initialPage: initialIdx);
    _filterPageValue = ValueNotifier<double>(initialIdx.toDouble());
    _filterPageCtrl.addListener(_onFilterPageScroll);
    widget.scrollToTopSignal?.addListener(_onScrollToTopRequested);
    PhotoWarmupService.scrollVelocityTierListenable.addListener(
      _onTimelineScrollVelocityChanged,
    );
  }

  void _onTimelineScrollVelocityChanged() {
    if (!mounted) return;
    final tier = PhotoWarmupService.scrollVelocityTierListenable.value;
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

  @override
  void didUpdateWidget(covariant HomeTimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollToTopSignal, widget.scrollToTopSignal)) {
      oldWidget.scrollToTopSignal?.removeListener(_onScrollToTopRequested);
      widget.scrollToTopSignal?.addListener(_onScrollToTopRequested);
    }
    if (oldWidget.gridColumns != widget.gridColumns) {
      final spec = AppWindowSpec.of(context);
      final options = spec.timelineDayColumnOptions;
      final idx = options.indexOf(widget.gridColumns);
      if (idx >= 0) {
        _dayDetentTier = idx;
      } else {
        _dayDetentTier = _tierFromLegacyColumns(widget.gridColumns);
      }
    }
    if (widget.isSelecting && _zoomLevel != TimelineZoomLevel.day) {
      // 原地同步状态，并将外部回调与页面对齐推迟至 post-frame，避免在生命周期内同步触发 setState/回调。
      _zoomLevel = TimelineZoomLevel.day;
      _pendingDayMonthKey = null;
      _pendingMonthYear = null;
      final targetIdx = _indexOfFilter(widget.timelineFilter);
      _filterPageValue.value = targetIdx.toDouble();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _syncFilterPageToActiveImmediate();
        widget.onZoomLevelChanged?.call(TimelineZoomLevel.day);
      });
    }
    if (oldWidget.timelineFilter != widget.timelineFilter) {
      final targetIdx = _indexOfFilter(widget.timelineFilter);
      if (_zoomLevel == TimelineZoomLevel.day && _filterPageCtrl.hasClients) {
        final currentPage = _filterPageCtrl.page?.round() ?? targetIdx;
        if (currentPage != targetIdx) {
          _animateToFilterPage(targetIdx);
        }
      } else {
        _filterPageValue.value = targetIdx.toDouble();
        // 按月视图下原地切换筛选数据时顺滑同步单实例 PageView 页码，并把按月滚动归顶
        if (_filterPageCtrl.hasClients) {
          _filterPageCtrl.jumpToPage(targetIdx);
        }
        if (_zoomLevel == TimelineZoomLevel.month &&
            _pendingMonthYear == null &&
            _monthScrollCtrl.hasClients &&
            _monthScrollCtrl.positions.length == 1 &&
            _monthScrollCtrl.offset > 0) {
          _monthScrollCtrl.jumpTo(0.0);
        }
      }
    }
  }

  void _enqueueScrubPrebuildIfEligible(PhotoItem photo) {
    if (!photo.isLocalFile) return;
    final sha = photo.sha256?.trim().toLowerCase() ?? '';
    if (sha.isEmpty || _scrubPrebuildQueuedShas.contains(sha)) return;
    if (PhotoImageProviders.cachedDiskThumbnailPath(
          sha,
          tier: PhotoDecodeTier.scrubMicro,
        ) !=
        null) {
      _scrubPrebuildQueuedShas.add(sha);
      return;
    }
    _scrubPrebuildQueuedShas.add(sha);
    if (_scrubPrebuildQueuedShas.length > 4096) {
      _scrubPrebuildQueuedShas.clear();
      _scrubPrebuildQueuedShas.add(sha);
    }
    _scrubPrebuildCandidates.add(photo);
    if (_scrubPrebuildTimer == null &&
        PhotoWarmupService.currentScrollVelocityTier !=
            ScrollVelocityTier.fastFling) {
      _scrubPrebuildTimer = Timer(const Duration(milliseconds: 160), () {
        _scrubPrebuildTimer = null;
        if (!mounted || _scrubPrebuildCandidates.isEmpty) return;
        final batch = List<PhotoItem>.of(_scrubPrebuildCandidates);
        _scrubPrebuildCandidates.clear();
        unawaited(
          PhotoWarmupService.prebuildScrubMicroThumbs(
            batch,
            maxBatch: 8,
          ),
        );
      });
    }
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_onScrollToTopRequested);
    _scrubRecoverTimer?.cancel();
    _scrubRecoverTimer = null;
    _scrubPrebuildTimer?.cancel();
    _scrubPrebuildTimer = null;
    _scrubPrebuildCandidates.clear();
    PhotoWarmupService.scrollVelocityTierListenable.removeListener(
      _onTimelineScrollVelocityChanged,
    );
    _scrubMicroTierNotifier.dispose();
    PhotoWarmupService.reportScrollVelocity(0.0);
    _filterPageCtrl
      ..removeListener(_onFilterPageScroll)
      ..dispose();
    _filterPageValue.dispose();
    _chipScrollCtrl.dispose();
    for (final ctrl in _dayScrollControllers.values) {
      ctrl.dispose();
    }
    _dayScrollControllers.clear();
    _monthScrollCtrl.dispose();
    _pinchController.dispose();
    _inactiveSelection.dispose();
    _dragSelectController.dispose();
    super.dispose();
  }

  void _onScrollToTopRequested() {
    if (!mounted) return;
    final ctrl = _dayScrollControllerFor(widget.timelineFilter);
    if (!ctrl.hasClients || ctrl.offset <= 1.0) return;
    if (AppMotion.reduceMotionOf(context)) {
      ctrl.jumpTo(0.0);
    } else {
      unawaited(
        ctrl.animateTo(
          0.0,
          duration: AppMotion.cardSwap,
          curve: AppMotion.swapCurve,
        ),
      );
    }
  }

  ScrollController _dayScrollControllerFor(TimelineFilter filter) {
    // 固定绑定外部 scrollController 至初始筛选页，绝不在切页/跨 50% 时交换控制器
    // 导致双 CustomScrollView 同时卸载重挂载并丢失各自滚动位置。
    if (filter == _externalControllerFilter &&
        widget.scrollController != null) {
      return widget.scrollController!;
    }
    return _dayScrollControllers.putIfAbsent(filter, ScrollController.new);
  }

  void _syncFilterPageToActiveImmediate() {
    final targetIdx = _indexOfFilter(widget.timelineFilter);
    _filterPageValue.value = targetIdx.toDouble();
    if (_filterPageCtrl.hasClients && _filterPageCtrl.positions.length == 1) {
      final currentPage = _filterPageCtrl.page?.round() ?? targetIdx;
      if (currentPage != targetIdx) {
        _programmaticTargetPage = null;
        _filterPageCtrl.jumpToPage(targetIdx);
      }
    }
  }

  void _setZoomLevel(
    TimelineZoomLevel next, {
    bool haptic = true,
    String? targetMonthKey,
    int? targetYear,
  }) {
    if (widget.isSelecting && next != TimelineZoomLevel.day) {
      return;
    }
    final bool returningToDay =
        next == TimelineZoomLevel.day && _zoomLevel != TimelineZoomLevel.day;
    if (next == _zoomLevel && targetMonthKey == null && targetYear == null) {
      return;
    }
    if (haptic) {
      unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
    }
    setState(() {
      _zoomLevel = next;
      _pendingDayMonthKey = targetMonthKey;
      _pendingMonthYear = targetYear;
    });
    if (returningToDay) {
      _syncFilterPageToActiveImmediate();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _zoomLevel == TimelineZoomLevel.day) {
          _syncFilterPageToActiveImmediate();
        }
      });
    }
    widget.onZoomLevelChanged?.call(next);

    if (targetMonthKey != null && next == TimelineZoomLevel.day) {
      _scheduleJumpToDayMonth(targetMonthKey);
    } else if (targetYear != null && next == TimelineZoomLevel.month) {
      _scheduleJumpToMonthYear(targetYear);
    }
  }

  void _handlePinchDetentTransition(
    TimelinePinchDetent prev,
    TimelinePinchDetent next,
    Alignment focalAlignment,
    AppWindowSpec spec,
  ) {
    if (widget.isSelecting) return;
    if (prev.zoomLevel != TimelineZoomLevel.day ||
        next.zoomLevel != TimelineZoomLevel.day) {
      return;
    }
    final int prevTier = switch (prev) {
      TimelinePinchDetent.day2 => 0,
      TimelinePinchDetent.day4 => 2,
      _ => 1,
    };
    final int nextTier = switch (next) {
      TimelinePinchDetent.day2 => 0,
      TimelinePinchDetent.day4 => 2,
      _ => 1,
    };
    if (prevTier == nextTier) return;
    final int oldCols = spec.timelineColumnsForDetent(prevTier);
    final int newCols = spec.timelineColumnsForDetent(nextTier);
    if (oldCols <= 0 || newCols <= 0 || oldCols == newCols) return;

    final ctrl = _dayScrollControllerFor(widget.timelineFilter);
    if (!ctrl.hasClients || ctrl.positions.length != 1) return;
    final double oldOffset = ctrl.offset;
    final double viewportH = ctrl.position.viewportDimension;
    final double focalFrac = ((focalAlignment.y + 1.0) * 0.5).clamp(0.15, 0.85);
    final double anchorY = oldOffset + viewportH * focalFrac;
    // 列宽按 1/cols 变化，网格总高度大致按 (oldCols / newCols)^2 / (oldCols / newCols) = (oldCols / newCols) 变化
    // （行高 ∝ 1/cols，行数 ∝ 1/cols，整体纵轴密度比例约 (oldCols / newCols)^2；受日期头固定高度折衷取 1.45 次幂）。
    final double scaleRatio = math.pow(oldCols / newCols, 1.45).toDouble();
    final double targetOffset = math.max(
      0.0,
      anchorY * scaleRatio - viewportH * focalFrac,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _zoomLevel != TimelineZoomLevel.day) return;
      if (!ctrl.hasClients || ctrl.positions.length != 1) return;
      final clamped = targetOffset.clamp(0.0, ctrl.position.maxScrollExtent);
      if ((ctrl.offset - clamped).abs() > 4.0) {
        ctrl.jumpTo(clamped);
      }
    });
  }

  void _handlePinchDetentChanged(
    TimelinePinchDetent next,
    AppWindowSpec spec,
  ) {
    if (widget.isSelecting) return;
    if (next.zoomLevel != _zoomLevel) {
      _setZoomLevel(next.zoomLevel, haptic: false);
    }
    if (next.zoomLevel == TimelineZoomLevel.day) {
      final int tier = switch (next) {
        TimelinePinchDetent.day2 => 0,
        TimelinePinchDetent.day4 => 2,
        _ => 1,
      };
      final int targetCols = spec.timelineColumnsForDetent(tier);
      if (_dayDetentTier != tier) {
        setState(() => _dayDetentTier = tier);
      }
      if (widget.gridColumns != targetCols) {
        widget.onGridColumnsChanged(targetCols);
      }
    }
  }

  void _scheduleJumpToDayMonth(String monthKey, {int retry = 0}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _zoomLevel != TimelineZoomLevel.day ||
          _pendingDayMonthKey != monthKey) {
        return;
      }
      _syncFilterPageToActiveImmediate();
      final ctrl = _dayScrollControllerFor(widget.timelineFilter);
      if (!ctrl.hasClients || ctrl.positions.length != 1) {
        if (retry < 3) {
          _scheduleJumpToDayMonth(monthKey, retry: retry + 1);
        } else {
          _pendingDayMonthKey = null;
        }
        return;
      }
      _pendingDayMonthKey = null;
      final screenWidth = MediaQuery.sizeOf(context).width;
      final spec = AppWindowSpec.of(context);
      final textScale = MediaQuery.textScalerOf(context).scale(1.0);
      final memo = _memoizedPageFor(
        widget.timelineFilter,
        widget.filteredEntries,
      );
      final effectiveCols = _effectiveGridColumnsFor(spec);
      final bool isPhone = _usesStandardPhoneColumns(spec);
      final bool isCoarseDetent = isPhone
          ? effectiveCols == 2
          : _dayDetentTier == 0;
      final bool isDenseDetent = isPhone
          ? effectiveCols == 4
          : _dayDetentTier == 2;
      final double gridHPad = isPhone ? 16.0 : spec.horizontalPadding;
      final double gridSpacing = isDenseDetent ? 5.0 : (isPhone ? 8.0 : 9.0);
      final index = _sectionIndexFor(
        memo,
        screenWidth: math.max(240.0, screenWidth - spec.navRailWidth),
        gridColumns: effectiveCols,
        coarseDetent: isCoarseDetent,
        denseDetent: isDenseDetent,
        horizontalPadding: gridHPad,
        gridSpacing: gridSpacing,
        textScale: textScale,
      );
      final double? directOffset = index.offsetForMonthKey(monthKey);
      if (directOffset == null) return;
      final maxExtent = ctrl.position.maxScrollExtent;
      final target = directOffset.clamp(0.0, maxExtent);
      if (AppMotion.reduceMotionOf(context)) {
        ctrl.jumpTo(target);
      } else {
        unawaited(
          ctrl.animateTo(
            target,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
  }

  void _scheduleJumpToMonthYear(int year, {int retry = 0}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _zoomLevel != TimelineZoomLevel.month ||
          _pendingMonthYear != year) {
        return;
      }
      if (!_monthScrollCtrl.hasClients ||
          _monthScrollCtrl.positions.length != 1) {
        if (retry < 3) {
          _scheduleJumpToMonthYear(year, retry: retry + 1);
        } else {
          _pendingMonthYear = null;
        }
        return;
      }
      _pendingMonthYear = null;
      final months = _memoizedMonths(widget.filteredEntries);
      final screenWidth = MediaQuery.sizeOf(context).width;
      final spec = AppWindowSpec.of(context);
      final int monthCols = spec.timelineColumnsForDetent(3);
      double offset = 0.0;
      bool found = false;
      if (monthCols > 1) {
        final double contentW = math.max(
          240.0,
          screenWidth - spec.navRailWidth - spec.horizontalPadding * 2,
        );
        const double gridSpacing = 14.0;
        final double cellW =
            (contentW - gridSpacing * (monthCols - 1)) / monthCols;
        final double cellH = cellW / 1.05;
        for (var i = 0; i < months.length; i++) {
          if (months[i].year == year) {
            final int row = i ~/ monthCols;
            offset = 10.0 + row * (cellH + gridSpacing);
            found = true;
            break;
          }
        }
      } else {
        final bool narrow = screenWidth <= 345;
        final double hPad = narrow ? 14.0 : 16.0;
        final double tileSize = math.max(
          24.0,
          (screenWidth - hPad * 2 - 4.0 * 3) / 4.0,
        );
        for (final group in months) {
          if (group.year == year) {
            found = true;
            break;
          }
          final rows = (group.entries.length + 3) ~/ 4;
          offset += 54.0 + rows * tileSize + math.max(0, rows - 1) * 4.0;
        }
      }
      if (!found) return;
      final target = offset.clamp(
        0.0,
        _monthScrollCtrl.position.maxScrollExtent,
      );
      if (AppMotion.reduceMotionOf(context)) {
        _monthScrollCtrl.jumpTo(target);
      } else {
        unawaited(
          _monthScrollCtrl.animateTo(
            target,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
  }

  void _onFilterPageScroll() {
    if (!_filterPageCtrl.hasClients) return;
    final page = _filterPageCtrl.page;
    if (page != null) {
      _filterPageValue.value = page.clamp(
        0.0,
        (TimelineFilter.values.length - 1).toDouble(),
      );
    }
  }

  void _animateToFilterPage(int targetIdx) {
    if (!_filterPageCtrl.hasClients) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final int token = ++_programmaticAnimToken;
    if (reduceMotion) {
      _programmaticTargetPage = null;
      _filterPageCtrl.jumpToPage(targetIdx);
      _filterPageValue.value = targetIdx.toDouble();
      return;
    }
    _programmaticTargetPage = targetIdx;
    unawaited(
      _filterPageCtrl
          .animateToPage(
            targetIdx,
            duration: const Duration(milliseconds: 220),
            curve: AppMotion.swapCurve,
          )
          .whenComplete(() {
            if (_programmaticAnimToken == token &&
                _programmaticTargetPage == targetIdx) {
              _programmaticTargetPage = null;
            }
          }),
    );
  }

  void _scrollFilterChipIntoView(
    TimelineFilter filter, {
    bool onlyIfClipped = true,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_chipScrollCtrl.hasClients) return;
      final chipCtx = _filterChipKeys[filter]?.currentContext;
      if (chipCtx == null || !chipCtx.mounted) return;
      if (onlyIfClipped) {
        final renderObj = chipCtx.findRenderObject();
        if (renderObj is RenderBox && renderObj.hasSize) {
          final screenW = MediaQuery.sizeOf(context).width;
          final left = renderObj.localToGlobal(Offset.zero).dx;
          final right = left + renderObj.size.width;
          if (left >= 12.0 && right <= screenW - 12.0) {
            return;
          }
        }
      }
      final reduceMotion = AppMotion.reduceMotionOf(context);
      unawaited(
        Scrollable.ensureVisible(
          chipCtx,
          alignment: 0.5,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  void _handlePageChanged(int index) {
    if (_programmaticTargetPage != null && _programmaticTargetPage != index) {
      return;
    }
    final bool wasProgrammatic = _programmaticTargetPage == index;
    _programmaticTargetPage = null;
    // 手指仍然按住拖动跨过 50% 时绝不触发整壳 setState 与重型业务回调，
    // 统一交由 ScrollEndNotification 落定后再提交状态。
    if (_isUserDragging && !wasProgrammatic) {
      return;
    }
    final nextFilter = TimelineFilter.values[index.clamp(
      0,
      TimelineFilter.values.length - 1,
    )];
    if (!wasProgrammatic) {
      _scrollFilterChipIntoView(nextFilter);
    }
    if (nextFilter != widget.timelineFilter) {
      V3HapticsBridge.trigger('light_tap');
      widget.onFilterChanged(nextFilter);
    }
  }

  void _applyDragSelection(String compositeKey, bool targetSelected) {
    if (widget.onSetSelectEntry != null) {
      widget.onSetSelectEntry!(compositeKey, targetSelected);
      return;
    }
    final currentlySelected = widget.selectedCompositeKeys.contains(
      compositeKey,
    );
    if (currentlySelected != targetSelected) {
      widget.onToggleSelectEntry(compositeKey, currentlySelected);
    }
  }

  GlobalKey? _keyForPhoto(TimelineFilter filter, String photoId) {
    final bool isActiveFilter = filter == widget.timelineFilter;
    final external = widget.keyForPhotoId;
    if (external != null) {
      return isActiveFilter ? external(photoId) : null;
    }
    return _ownedPhotoKeys.putIfAbsent(
      '${filter.name}::$photoId',
      GlobalKey.new,
    );
  }

  Rect? _resolvePhotoRect(String photoId) {
    if (!mounted) return null;
    final activeEntries = _entriesFor(widget.timelineFilter);
    final bool stillPresent = activeEntries.any((e) => e.photo.id == photoId);
    if (!stillPresent) return null;
    final external = widget.keyForPhotoId;
    final activeKey = external != null
        ? external(photoId)
        : _ownedPhotoKeys['${widget.timelineFilter.name}::$photoId'];
    final ctx = activeKey?.currentContext;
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

  List<LibraryPhotoEntry> _entriesFor(TimelineFilter filter) {
    if (filter == widget.timelineFilter) {
      return widget.filteredEntries;
    }
    final resolver = widget.entriesForFilter;
    if (resolver != null) {
      return resolver(filter);
    }
    return const <LibraryPhotoEntry>[];
  }

  _MemoizedTimelinePage _memoizedPageFor(
    TimelineFilter filter,
    List<LibraryPhotoEntry> entries,
  ) {
    final cached = _pageCache[filter];
    if (cached != null && identical(cached.entriesRef, entries)) {
      return cached;
    }
    final map = <String, List<LibraryPhotoEntry>>{};
    final indexMap = <String, int>{};
    final orderedKeys = <String>[];
    final activeIds = <String>{};
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final cKey = widget.compositeKeyFor(entry);
      activeIds.add(entry.photo.id);
      indexMap[cKey] = i;
      orderedKeys.add(cKey);
      map
          .putIfAbsent(entry.photo.dateLabel, () => <LibraryPhotoEntry>[])
          .add(entry);
    }
    // 修剪已删除/移出当前筛选的过期 GlobalKey，防止大库删改后 Map 只增不减。
    if (_ownedPhotoKeys.isNotEmpty) {
      final prefix = '${filter.name}::';
      _ownedPhotoKeys.removeWhere(
        (key, _) =>
            key.startsWith(prefix) &&
            !activeIds.contains(key.substring(prefix.length)),
      );
    }
    final groups = map.entries
        .map((e) => (dateLabel: e.key, entries: e.value))
        .toList(growable: false);
    final next = _MemoizedTimelinePage(
      entriesRef: entries,
      groups: groups,
      indexMap: indexMap,
      orderedKeys: List<String>.unmodifiable(orderedKeys),
    );
    _pageCache[filter] = next;
    return next;
  }

  List<TimelineMonthGroup> _memoizedMonths(List<LibraryPhotoEntry> entries) {
    if (identical(_cachedMonthsEntriesRef, entries)) {
      return _cachedMonths;
    }
    _cachedMonthsEntriesRef = entries;
    _cachedMonths = TimelinePeriodAggregator.groupByMonth(entries);
    return _cachedMonths;
  }

  List<TimelineYearGroup> _memoizedYears(List<LibraryPhotoEntry> entries) {
    if (identical(_cachedYearsEntriesRef, entries)) {
      return _cachedYears;
    }
    _cachedYearsEntriesRef = entries;
    _cachedYears = TimelinePeriodAggregator.groupByYear(entries);
    return _cachedYears;
  }

  TimelineSectionOffsetIndex _sectionIndexFor(
    _MemoizedTimelinePage memo, {
    required double screenWidth,
    required int gridColumns,
    required bool coarseDetent,
    required bool denseDetent,
    required double horizontalPadding,
    required double gridSpacing,
    required double textScale,
  }) {
    final String cacheKey =
        '${screenWidth.round()}_${gridColumns}_${coarseDetent}_${denseDetent}_'
        '${horizontalPadding.round()}_${gridSpacing.round()}_'
        '${textScale.clamp(1.0, 2.0).toStringAsFixed(2)}';
    final cached = memo.sectionIndexCache[cacheKey];
    if (cached != null) return cached;
    final built = _buildSectionOffsetIndex(
      memo.groups,
      screenWidth: screenWidth,
      gridColumns: gridColumns,
      coarseDetent: coarseDetent,
      denseDetent: denseDetent,
      horizontalPadding: horizontalPadding,
      gridSpacing: gridSpacing,
      textScale: textScale,
    );
    memo.sectionIndexCache[cacheKey] = built;
    return built;
  }

  TimelineSectionOffsetIndex _buildSectionOffsetIndex(
    List<({String dateLabel, List<LibraryPhotoEntry> entries})> groups, {
    required double screenWidth,
    required int gridColumns,
    bool coarseDetent = false,
    bool denseDetent = false,
    double horizontalPadding = 16.0,
    double? gridSpacing,
    double textScale = 1.0,
  }) {
    if (groups.isEmpty) {
      return TimelineSectionOffsetIndex(
        sections: const <TimelineSectionSpec>[],
        columns: gridColumns,
        itemHeight: 120.0,
        headerHeight: 42.0,
        spacing: 8.0,
      );
    }
    final double spacing = gridSpacing ?? (denseDetent ? 5.0 : 8.0);
    final double aspect = coarseDetent ? 0.84 : 1.0;
    final double gridW = math.max(
      48.0,
      screenWidth - horizontalPadding * 2 - spacing * (gridColumns - 1),
    );
    final double itemW = gridW / gridColumns;
    final double itemH = itemW / aspect;
    final double headerH = 42.0 + (textScale.clamp(1.0, 1.8) - 1.0) * 14.0;

    final specs = <TimelineSectionSpec>[];
    for (final group in groups) {
      if (group.entries.isEmpty) continue;
      final ym = TimelinePeriodAggregator.resolveStrictYearMonth(
        group.entries.first.photo,
      );
      if (ym == null) {
        specs.add(
          TimelineSectionSpec(
            monthKey: TimelineFastScrubber.unknownDateMonthKey,
            displayMonthLabel: TimelineFastScrubber.unknownDateDisplayLabel,
            itemCount: group.entries.length,
          ),
        );
      } else {
        specs.add(
          TimelineSectionSpec(
            monthKey: TimelinePeriodAggregator.monthKeyOf(ym.year, ym.month),
            displayMonthLabel: TimelinePeriodAggregator.displayMonthOf(
              ym.year,
              ym.month,
            ),
            itemCount: group.entries.length,
          ),
        );
      }
    }

    return TimelineSectionOffsetIndex(
      sections: List<TimelineSectionSpec>.unmodifiable(specs),
      columns: gridColumns,
      itemHeight: itemH,
      headerHeight: headerH,
      spacing: spacing,
    );
  }

  bool _handleVerticalScrollNotification(
    ScrollNotification notification,
    TimelineFilter pageFilter,
  ) {
    if (pageFilter != widget.timelineFilter) return false;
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
      widget.onScrollMetricsChanged?.call(delta, pixels);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final activeEntries = widget.filteredEntries;
    final isSelecting = widget.isSelecting;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final bool isLandscapeRail = windowSpec.useLeftNavRail;
    final bool narrow = screenWidth <= 345;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final List<int> dayColumnOptions = windowSpec.timelineDayColumnOptions;
    final int effectiveGridColumns = _effectiveGridColumnsFor(windowSpec);
    final List<PinchZoomDetent<TimelinePinchDetent>> activeDetents =
        TimelinePinchDetent.orderedDetentsFor(windowSpec);
    final TimelinePinchDetent activeDetent = _activeDetentFor(windowSpec);
    final int monthCols = windowSpec.timelineColumnsForDetent(3);
    final int yearCols = windowSpec.timelineColumnsForDetent(4);
    final double headerHPad = windowSpec.isPhoneLayout
        ? (narrow ? 16.0 : 20.0)
        : windowSpec.horizontalPadding;

    final Widget selectActionButton = Builder(
      builder: (context) {
        final canSelect = activeEntries.isNotEmpty || isSelecting;
        return Semantics(
          button: true,
          label: isSelecting ? '完成多选' : '多选照片',
          child: SpringPressable(
            onTap: canSelect
                ? () {
                    V3HapticsBridge.trigger('light_tap');
                    if (!isSelecting && _zoomLevel != TimelineZoomLevel.day) {
                      _setZoomLevel(TimelineZoomLevel.day, haptic: false);
                    }
                    widget.onToggleSelecting();
                  }
                : null,
            borderRadius: 999,
            rippleColor: theme.accent,
            child: Opacity(
              opacity: canSelect ? 1.0 : 0.42,
              child: LiquidGlassContainer(
                theme: theme,
                borderRadius: 999,
                blurSigma: 0,
                enableBlur: false,
                fillColor: isSelecting
                    ? theme.controlActiveBg
                    : theme.glassFillElevated,
                padding: EdgeInsets.symmetric(
                  horizontal: narrow ? 10 : 12,
                  vertical: 7,
                ),
                child: Text(
                  isSelecting ? '完成' : '选择',
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: isSelecting
                        ? theme.controlActiveFg
                        : theme.textPrimary,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    final bool tightLandscapeControls =
        isLandscapeRail && (screenWidth - windowSpec.navRailWidth) < 920.0;
    final Widget columnsSelector = _SlidingColumnsSelector(
      theme: theme,
      gridColumns: effectiveGridColumns,
      columnOptions: dayColumnOptions,
      compact: screenWidth <= 360 || tightLandscapeControls,
      pinchProgressListenable: _pinchController.progressListenable,
      onChanged: (cols) {
        final nextTier = dayColumnOptions.indexOf(cols);
        if (nextTier >= 0 && nextTier != _dayDetentTier) {
          setState(() => _dayDetentTier = nextTier);
        }
        if (_zoomLevel != TimelineZoomLevel.day) {
          _setZoomLevel(TimelineZoomLevel.day, haptic: false);
        }
        widget.onGridColumnsChanged(cols);
      },
    );

    final Widget zoomControl = _TimelineZoomControl(
      theme: theme,
      zoomLevel: _zoomLevel,
      compact: narrow || tightLandscapeControls,
      disabled: isSelecting,
      pinchProgressListenable: _pinchController.progressListenable,
      onSelected: (level) => _setZoomLevel(level),
    );

    Widget buildFilterStrip({required EdgeInsetsGeometry padding}) {
      return SingleChildScrollView(
        controller: _chipScrollCtrl,
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: padding,
        child: Row(
          children: <Widget>[
            for (int i = 0; i < TimelineFilter.values.length; i++)
              Padding(
                key: _filterChipKeys[TimelineFilter.values[i]],
                padding: EdgeInsets.only(
                  right: i == TimelineFilter.values.length - 1 ? 0 : 6,
                ),
                child: _TimelineFilterChip(
                  filter: TimelineFilter.values[i],
                  index: i,
                  pagePosListenable: _filterPageValue,
                  useStaticPagePos: _zoomLevel != TimelineZoomLevel.day,
                  selectedFilter: widget.timelineFilter,
                  theme: theme,
                  onTap: () {
                    final target = TimelineFilter.values[i];
                    if (widget.timelineFilter != target) {
                      V3HapticsBridge.trigger('light_tap');
                      widget.onFilterChanged(target);
                    }
                  },
                ),
              ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SafeArea(
          bottom: false,
          left: !isLandscapeRail,
          child: isLandscapeRail
              ? Padding(
                  padding: EdgeInsets.fromLTRB(headerHPad, 12, headerHPad, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: <Widget>[
                          Text(
                            '全部时光',
                            maxLines: 1,
                            softWrap: false,
                            textScaler: MediaQuery.textScalerOf(
                              context,
                            ).clamp(maxScaleFactor: 1.2),
                            style: ThemeTypography.titleStyle(
                              fontSize: 22,
                              color: theme.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              '共 ${activeEntries.length} 帧温柔瞬间',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.monoMetaStyle(
                                fontSize: 12,
                                letterSpacing: 0.2,
                                fontWeight: FontWeight.w400,
                                color: theme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // 平板横屏：筛选胶囊与列数/粒度/选择胶囊优雅单行排布
                      Row(
                        key: const Key('timeline_landscape_single_row_controls'),
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          Expanded(
                            child: buildFilterStrip(padding: EdgeInsets.zero),
                          ),
                          const SizedBox(width: 12),
                          MediaQuery.withClampedTextScaling(
                            maxScaleFactor: 1.15,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                columnsSelector,
                                const SizedBox(width: 8),
                                zoomControl,
                                const SizedBox(width: 8),
                                selectActionButton,
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                )
              : windowSpec.isCompactHeight
                  ? Padding(
                      key: const Key('timeline_compact_landscape_header'),
                      padding: const EdgeInsets.fromLTRB(0, 6, 0, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: headerHPad),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: <Widget>[
                                Text(
                                  '全部时光',
                                  maxLines: 1,
                                  softWrap: false,
                                  textScaler: MediaQuery.textScalerOf(
                                    context,
                                  ).clamp(maxScaleFactor: 1.15),
                                  style: ThemeTypography.titleStyle(
                                    fontSize: 19.5,
                                    color: theme.textPrimary,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '共 ${activeEntries.length} 帧',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.monoMetaStyle(
                                      fontSize: 11.5,
                                      letterSpacing: 0.2,
                                      fontWeight: FontWeight.w400,
                                      color: theme.textSecondary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                MediaQuery.withClampedTextScaling(
                                  maxScaleFactor: 1.12,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      columnsSelector,
                                      const SizedBox(width: 6),
                                      zoomControl,
                                      const SizedBox(width: 6),
                                      selectActionButton,
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          buildFilterStrip(
                            padding: EdgeInsets.symmetric(horizontal: headerHPad),
                          ),
                        ],
                      ),
                    )
                  : Padding(
                  padding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: headerHPad),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: <Widget>[
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        '全部时光',
                                        maxLines: 1,
                                        softWrap: false,
                                        textScaler: MediaQuery.textScalerOf(
                                          context,
                                        ).clamp(maxScaleFactor: 1.25),
                                        style: ThemeTypography.titleStyle(
                                          fontSize: screenWidth <= 360 ? 25 : 28,
                                          color: theme.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                MediaQuery.withClampedTextScaling(
                                  maxScaleFactor: 1.15,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      columnsSelector,
                                      SizedBox(width: narrow ? 6 : 8),
                                      selectActionButton,
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text(
                                    '共 ${activeEntries.length} 帧温柔瞬间',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.monoMetaStyle(
                                      fontSize: 12,
                                      letterSpacing: 0.2,
                                      fontWeight: FontWeight.w400,
                                      color: theme.textSecondary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                zoomControl,
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      // 横向筛选胶囊条：全宽无遮挡，随下方 PageView 滑动实时平滑插值色板并自动居中当前栏目
                      buildFilterStrip(
                        padding: EdgeInsets.symmetric(horizontal: headerHPad),
                      ),
                    ],
                  ),
                ),
        ),
        // 下方内容体：光学变焦环级连续多段式双指缩放引擎（零 rebuild 锁定滚屏 + 顶部纯色光学刻度浮标）
        Expanded(
          child: DetentPinchZoomStage<TimelinePinchDetent>(
            key: const Key('timeline_detent_pinch_stage'),
            theme: theme,
            controller: _pinchController,
            detents: activeDetents,
            activeValue: activeDetent,
            enabled: !isSelecting,
            soundEnabled: widget.pinchSoundEnabled,
            onDetentTransition: (prev, next, focal) =>
                _handlePinchDetentTransition(prev, next, focal, windowSpec),
            onDetentChanged: (next) =>
                _handlePinchDetentChanged(next, windowSpec),
            onHapticCue: widget.onPinchHapticCue,
            builder: (context, scrollLockListenable, _) {
              final ScrollPhysics lockedVerticalPhysics =
                  LockableBouncingScrollPhysics(
                    lockedListenable: scrollLockListenable,
                    parent: const AlwaysScrollableScrollPhysics(),
                  );
              final ScrollPhysics lockedPagerPhysics =
                  LockablePageScrollPhysics(
                    lockedListenable: scrollLockListenable,
                    secondaryLockedListenable:
                        _dragSelectController.isDraggingListenable,
                    staticLocked: isSelecting,
                    parent: const BouncingScrollPhysics(),
                  );

              return KeepAliveTabStage<TimelineZoomLevel>(
                values: TimelineZoomLevel.values,
                activeTab: _zoomLevel,
                slideDistance: 0.0,
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                reverseDuration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 80),
                tabBuilder: (context, level, isLevelActive) {
                  return switch (level) {
                    TimelineZoomLevel.day => NotificationListener<
                      ScrollNotification
                    >(
                      onNotification: (notification) {
                        if (notification.depth != 0) return false;
                        if (notification is ScrollStartNotification &&
                            notification.dragDetails != null) {
                          _isUserDragging = true;
                          if (_programmaticTargetPage != null) {
                            _programmaticTargetPage = null;
                            _programmaticAnimToken += 1;
                          }
                        } else if (notification is ScrollEndNotification) {
                          _isUserDragging = false;
                          if (_programmaticTargetPage == null &&
                              _filterPageCtrl.hasClients &&
                              _filterPageCtrl.position.haveDimensions) {
                            final int settledIdx =
                                (_filterPageCtrl.page ?? 0.0)
                                    .round()
                                    .clamp(0, TimelineFilter.values.length - 1);
                            final settledFilter =
                                TimelineFilter.values[settledIdx];
                            if (settledFilter != widget.timelineFilter) {
                              _scrollFilterChipIntoView(settledFilter);
                              V3HapticsBridge.trigger('light_tap');
                              widget.onFilterChanged(settledFilter);
                            }
                          }
                        }
                        return false;
                      },
                      child: HomePageWindow(
                        pagerKey: const Key('timeline_filter_page_view'),
                        controller: _filterPageCtrl,
                        physics: HomePagingPhysics(parent: lockedPagerPhysics),
                        onPageChanged: _handlePageChanged,
                        itemCount: TimelineFilter.values.length,
                        itemBuilder: (context, pageIndex) {
                          final pageFilter = TimelineFilter.values[pageIndex];
                          return RepaintBoundary(
                            key: ValueKey<String>(
                              'timeline_filter_page_${pageFilter.name}',
                            ),
                            child: _buildFilterPageBody(
                              context,
                              pageFilter,
                              windowSpec: windowSpec,
                              effectiveGridColumns: effectiveGridColumns,
                              scrollLockListenable: scrollLockListenable,
                            ),
                          );
                        },
                      ),
                    ),
                    TimelineZoomLevel.month => monthCols <= 1
                        ? TimelineMonthGalleryView(
                            key: const ValueKey<String>('timeline_month_view'),
                            theme: theme,
                            months: _memoizedMonths(activeEntries),
                            safeBottom: widget.safeBottom,
                            scrollController: _monthScrollCtrl,
                            physics: lockedVerticalPhysics,
                            onScrollMetricsChanged:
                                widget.onScrollMetricsChanged,
                            emptyStateSliver: _buildEmptyStateSliver(
                              theme,
                              widget.timelineFilter,
                              widget.safeBottom,
                            ),
                            onSelectMonth: (monthGroup) => _setZoomLevel(
                              TimelineZoomLevel.day,
                              targetMonthKey: monthGroup.monthKey,
                            ),
                          )
                        : _AdaptiveTimelineMonthGridView(
                            key: const ValueKey<String>('timeline_month_view'),
                            theme: theme,
                            months: _memoizedMonths(activeEntries),
                            columns: monthCols,
                            horizontalPadding: headerHPad,
                            bottomClearance: isLandscapeRail
                                ? widget.safeBottom + 32.0
                                : widget.safeBottom + 108.0,
                            scrollController: _monthScrollCtrl,
                            physics: lockedVerticalPhysics,
                            onScrollMetricsChanged:
                                widget.onScrollMetricsChanged,
                            emptyStateSliver: _buildEmptyStateSliver(
                              theme,
                              widget.timelineFilter,
                              widget.safeBottom,
                            ),
                            onSelectMonth: (monthGroup) => _setZoomLevel(
                              TimelineZoomLevel.day,
                              targetMonthKey: monthGroup.monthKey,
                            ),
                          ),
                    TimelineZoomLevel.year => yearCols <= 1
                        ? TimelineYearGalleryView(
                            key: const ValueKey<String>('timeline_year_view'),
                            theme: theme,
                            years: _memoizedYears(activeEntries),
                            safeBottom: widget.safeBottom,
                            physics: lockedVerticalPhysics,
                            onScrollMetricsChanged:
                                widget.onScrollMetricsChanged,
                            emptyStateSliver: _buildEmptyStateSliver(
                              theme,
                              widget.timelineFilter,
                              widget.safeBottom,
                            ),
                            onSelectYear: (yearGroup) => _setZoomLevel(
                              TimelineZoomLevel.month,
                              targetYear: yearGroup.year,
                            ),
                          )
                        : _AdaptiveTimelineYearGridView(
                            key: const ValueKey<String>('timeline_year_view'),
                            theme: theme,
                            years: _memoizedYears(activeEntries),
                            columns: yearCols,
                            horizontalPadding: headerHPad,
                            bottomClearance: isLandscapeRail
                                ? widget.safeBottom + 32.0
                                : widget.safeBottom + 108.0,
                            physics: lockedVerticalPhysics,
                            onScrollMetricsChanged:
                                widget.onScrollMetricsChanged,
                            emptyStateSliver: _buildEmptyStateSliver(
                              theme,
                              widget.timelineFilter,
                              widget.safeBottom,
                            ),
                            onSelectYear: (yearGroup) => _setZoomLevel(
                              TimelineZoomLevel.month,
                              targetYear: yearGroup.year,
                            ),
                          ),
                  };
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyStateSliver(
    AdaptivePhotoTheme theme,
    TimelineFilter pageFilter,
    double safeBottom,
  ) {
    final String? subtitle = switch (pageFilter) {
      TimelineFilter.coupleTogether => '离线智能识图完成分析后，双人同框照将自动汇聚于此',
      TimelineFilter.motion => '导入实况照片或动图后，会动的瞬间将自动归类于此',
      TimelineFilter.still => '当前影集中尚未包含静态照片记录',
      _ => null,
    };

    return SliverFillRemaining(
      hasScrollBody: false,
      fillOverscroll: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: safeBottom + 104),
        child: GalleryEmptyState(
          theme: theme,
          illustration: pageFilter == TimelineFilter.all
              ? GalleryEmptyIllustration.albumFrame
              : GalleryEmptyIllustration.timelineSpark,
          title: pageFilter == TimelineFilter.all
              ? '还没有收入照片'
              : '暂无符合「${pageFilter.label}」的照片',
          subtitle: subtitle,
          privacyBadgeLabel: widget.isCouplePaired
              ? '双人端到端加密 · 仅你们可见'
              : '仅存本机 · 离线守护',
          actionLabel: pageFilter == TimelineFilter.all ? '导入第一张照片' : '查看全部照片',
          onAction: widget.onEmptyActionTap,
        ),
      ),
    );
  }

  Widget _buildFilterPageBody(
    BuildContext context,
    TimelineFilter pageFilter, {
    required AppWindowSpec windowSpec,
    required int effectiveGridColumns,
    required ValueListenable<bool> scrollLockListenable,
  }) {
    final theme = widget.theme;
    final gridColumns = effectiveGridColumns;
    final bool isPhone = _usesStandardPhoneColumns(windowSpec);
    final bool isCoarseDetent = isPhone ? gridColumns == 2 : _dayDetentTier == 0;
    final bool isDenseDetent = isPhone ? gridColumns == 4 : _dayDetentTier == 2;
    final double gridHPad = isPhone ? 16.0 : windowSpec.horizontalPadding;
    final double sectionHPad = isPhone ? 20.0 : windowSpec.horizontalPadding;
    final double gridSpacing = isDenseDetent ? 5.0 : (isPhone ? 8.0 : 9.0);
    final double bottomClearance = windowSpec.useLeftNavRail
        ? (widget.isSelecting ? widget.safeBottom + 96.0 : widget.safeBottom + 28.0)
        : widget.safeBottom + 104.0;
    final isSelecting = widget.isSelecting && pageFilter == widget.timelineFilter;
    final selectedCompositeKeys = widget.selectedCompositeKeys;
    final safeBottom = widget.safeBottom;

    final entries = _entriesFor(pageFilter);
    final memo = _memoizedPageFor(pageFilter, entries);
    final groups = memo.groups;
    final indexMap = memo.indexMap;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final EdgeInsets mediaPad = MediaQuery.paddingOf(context);
    final double safeLeft = windowSpec.useLeftNavRail ? 0.0 : mediaPad.left;
    final double safeRight = mediaPad.right;
    final contentWidth = math.max(
      240.0,
      screenWidth - windowSpec.navRailWidth - safeLeft - safeRight,
    );
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final scrollCtrl = _dayScrollControllerFor(pageFilter);
    final bool scrubberEnabled =
        !isSelecting &&
        pageFilter == widget.timelineFilter &&
        entries.length >= TimelineFastScrubber.minPhotoThreshold;
    final TimelineSectionOffsetIndex? sectionIndex = scrubberEnabled
        ? _sectionIndexFor(
            memo,
            screenWidth: contentWidth,
            gridColumns: gridColumns,
            coarseDetent: isCoarseDetent,
            denseDetent: isDenseDetent,
            horizontalPadding: gridHPad,
            gridSpacing: gridSpacing,
            textScale: textScale,
          )
        : null;
    final stops = sectionIndex?.buildScrubberStops() ??
        const <TimelineScrubberStop>[];

    final ScrollPhysics dayListPhysics = LockableBouncingScrollPhysics(
      lockedListenable: scrollLockListenable,
      secondaryLockedListenable: isSelecting
          ? _dragSelectController.isDraggingListenable
          : null,
      parent: const AlwaysScrollableScrollPhysics(),
    );

    final double gridW = math.max(
      48.0,
      contentWidth - gridHPad * 2 - gridSpacing * (gridColumns - 1),
    );
    final double itemW = gridW / gridColumns;
    final double itemH = itemW / (isCoarseDetent ? 0.84 : 1.0);
    final List<_TimelineFlatRow> flatRows = groups.isEmpty
        ? const <_TimelineFlatRow>[]
        : memo.flatRowsFor(gridColumns);

    Widget buildPhotoTile(
      LibraryPhotoEntry entry,
      String cKey,
      int fullIdx,
      bool selected,
    ) {
      _enqueueScrubPrebuildIfEligible(entry.photo);
      final standardProvider = PhotoImageProviders.sharedGridTile(
        entry.photo.assetPath,
        logicalScreenWidth: contentWidth,
        devicePixelRatio: dpr,
        columns: gridColumns,
        isAnimated: entry.photo.isAnimatedImage,
        sha256: entry.photo.sha256,
      );

      final photoCard = Stack(
        fit: StackFit.expand,
        children: <Widget>[
          ValueListenableBuilder<bool>(
            valueListenable: _scrubMicroTierNotifier,
            builder: (context, useScrubMicro, _) {
              final tileProvider = useScrubMicro
                  ? PhotoImageProviders.scrubMicroTile(
                      entry.photo.assetPath,
                      logicalScreenWidth: contentWidth,
                      devicePixelRatio: dpr,
                      isAnimated: entry.photo.isAnimatedImage,
                      sha256: entry.photo.sha256,
                    )
                  : standardProvider;
              return GalleryPhotoCard(
                photo: entry.photo,
                provider: tileProvider,
                theme: theme,
                lightweight: true,
                imageAlignment: entry.photo.smartAlignment,
                sourceKey: _keyForPhoto(pageFilter, entry.photo.id),
                hiddenPhotoIdListenable: widget.hiddenSourcePhotoId,
                borderRadius: isDenseDetent ? 8 : (isCoarseDetent ? 10 : 11),
                selectionMode: isSelecting,
                isSelected: selected,
                onTap: () {
                  if (_dragSelectController.shouldSuppressTap) {
                    return;
                  }
                  if (isSelecting) {
                    V3HapticsBridge.trigger('light_tap');
                    widget.onToggleSelectEntry(cKey, selected);
                  } else {
                    if (widget.onOpenPhotoWithProvider != null) {
                      widget.onOpenPhotoWithProvider!(
                        entries,
                        fullIdx,
                        _resolvePhotoRect,
                        standardProvider,
                      );
                    } else if (widget.onOpenPhotoWithRect != null) {
                      widget.onOpenPhotoWithRect!(
                        entries,
                        fullIdx,
                        _resolvePhotoRect,
                      );
                    } else {
                      widget.onOpenPhoto?.call(entries, fullIdx);
                    }
                  }
                },
                onLongPress: isSelecting
                    ? null
                    : () {
                        if (_pinchController.isScrollLocked) {
                          return;
                        }
                        V3HapticsBridge.trigger('light_tap');
                        widget.onStartSelectEntry(cKey);
                      },
              );
            },
          ),
          if (!isDenseDetent && !isSelecting)
            Positioned(
              right: 6,
              bottom: 6,
              child: ValueListenableBuilder(
                valueListenable: widget.interactionStore
                    .photoInteractionListenableFor(entry.photo.id),
                builder: (context, _, _) {
                  final totalHearts =
                      entry.photo.initialHearts +
                      widget.interactionStore.extraHeartsFor(entry.photo.id);
                  final hasVoice = widget.interactionStore.hasVoiceNote(
                    entry.photo.id,
                  );
                  final hasWhisper = widget.interactionStore
                      .whispersFor(entry.photo)
                      .isNotEmpty;
                  if (!hasWhisper && !hasVoice && totalHearts < 2) {
                    return const SizedBox.shrink();
                  }
                  return IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: AppTheme.warmScrimDark.withValues(alpha: 0.56),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (hasVoice)
                            const Icon(
                              Icons.graphic_eq_rounded,
                              size: 9.5,
                              color: Colors.white,
                            ),
                          if (hasVoice && (hasWhisper || totalHearts >= 2))
                            const SizedBox(width: 3),
                          if (hasWhisper)
                            const Icon(
                              Icons.chat_bubble_outline_rounded,
                              size: 9.5,
                              color: Colors.white,
                            ),
                          if (hasWhisper && totalHearts >= 2)
                            const SizedBox(width: 3),
                          if (totalHearts >= 2)
                            Icon(
                              Icons.favorite_rounded,
                              size: 9.5,
                              color: theme.accent,
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      );

      final Widget tileWidget;
      if (isCoarseDetent) {
        final captionText = entry.photo.caption.trim().isNotEmpty
            ? entry.photo.caption.trim()
            : entry.photo.location;
        tileWidget = Container(
          padding: const EdgeInsets.fromLTRB(5, 5, 5, 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: theme.paperFrameBg,
            border: Border.all(color: theme.cardBorderColor, width: 0.7),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: theme.subtleShadowColor,
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(child: photoCard),
              const SizedBox(height: 5),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Row(
                  children: <Widget>[
                    Text(
                      entry.photo.timeLabel,
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.accent,
                        fontSize: 10,
                        letterSpacing: 0.25,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        captionText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      } else {
        tileWidget = photoCard;
      }

      return GridDragSelectItem(
        controller: isSelecting ? _dragSelectController : null,
        itemKey: cKey,
        index: fullIdx,
        child: tileWidget,
      );
    }

    // 单一虚拟化 SliverList.builder：无论库内有多少天（180~3000天），
    // 恒定只有 1 个 Sliver，彻底根治多 SliverGrid 强制预构建全部日期首张卡片并冲爆 ImageCache 的灾难。
    final Widget scrollView = NotificationListener<ScrollNotification>(
      onNotification: (n) => _handleVerticalScrollNotification(n, pageFilter),
      child: CustomScrollView(
        key: PageStorageKey<String>('home_timeline_page_${pageFilter.name}'),
        controller: scrollCtrl,
        scrollCacheExtent: windowSpec.scrollCacheExtentSpec,
        physics: dayListPhysics,
        slivers: <Widget>[
          if (groups.isEmpty)
            _buildEmptyStateSliver(theme, pageFilter, safeBottom)
          else ...<Widget>[
            SliverList(
              delegate: _TimelineRowsDelegate(
                (context, rowIndex) {
                  final row = flatRows[rowIndex];
                  final group = groups[row.groupIndex];
                  if (row.isHeader) {
                    return Padding(
                      padding: EdgeInsets.fromLTRB(
                        sectionHPad + safeLeft,
                        12,
                        sectionHPad + safeRight,
                        9,
                      ),
                      child: _TimelineDateSectionHeader(
                        dateLabel: group.dateLabel,
                        count: group.entries.length,
                        theme: theme,
                        isSelecting: widget.isSelecting,
                        allSelected:
                            widget.isSelecting &&
                            group.entries.isNotEmpty &&
                            group.entries.every(
                              (e) => selectedCompositeKeys.contains(
                                widget.compositeKeyFor(e),
                              ),
                            ),
                        onToggleSelectDay: widget.isSelecting
                            ? () {
                                final allSelected =
                                    group.entries.isNotEmpty &&
                                    group.entries.every(
                                      (e) => selectedCompositeKeys.contains(
                                        widget.compositeKeyFor(e),
                                      ),
                                    );
                                for (final e in group.entries) {
                                  final cKey = widget.compositeKeyFor(e);
                                  final currentlySelected =
                                      selectedCompositeKeys.contains(cKey);
                                  if (allSelected && currentlySelected) {
                                    if (widget.onSetSelectEntry != null) {
                                      widget.onSetSelectEntry!(cKey, false);
                                    } else {
                                      widget.onToggleSelectEntry(cKey, true);
                                    }
                                  } else if (!allSelected &&
                                      !currentlySelected) {
                                    if (widget.onSetSelectEntry != null) {
                                      widget.onSetSelectEntry!(cKey, true);
                                    } else {
                                      widget.onToggleSelectEntry(cKey, false);
                                    }
                                  }
                                }
                              }
                            : null,
                      ),
                    );
                  }

                  final int startIdx = row.itemStart;
                  final int endIdx = math.min(
                    startIdx + gridColumns,
                    group.entries.length,
                  );
                  final int countInRow = endIdx - startIdx;
                  return Padding(
                    padding: EdgeInsets.fromLTRB(
                      gridHPad + safeLeft,
                      0,
                      gridHPad + safeRight,
                      row.isLastRowInGroup ? 0 : gridSpacing,
                    ),
                    child: SizedBox(
                      height: itemH,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (int col = 0; col < gridColumns; col++) ...<
                            Widget
                          >[
                            if (col > 0) SizedBox(width: gridSpacing),
                            Expanded(
                              child: col < countInRow
                                  ? (() {
                                      final entry =
                                          group.entries[startIdx + col];
                                      final cKey = widget.compositeKeyFor(
                                        entry,
                                      );
                                      final fullIdx = indexMap[cKey] ?? 0;
                                      final selected = selectedCompositeKeys
                                          .contains(cKey);
                                      return buildPhotoTile(
                                        entry,
                                        cKey,
                                        fullIdx,
                                        selected,
                                      );
                                    })()
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
                childCount: flatRows.length,
                // External keys migrate between pages and selection is mutable.
                // Ordinary filter changes only affect the surrounding controls.
                inputs: widget.isSelecting || widget.keyForPhotoId != null
                    ? null
                    : (
                        memo, theme, widget.interactionStore,
                        widget.hiddenSourcePhotoId, widget.compositeKeyFor,
                        gridColumns, itemH, gridSpacing, gridHPad, sectionHPad,
                        safeLeft, safeRight, contentWidth, dpr,
                        isCoarseDetent, isDenseDetent,
                      ),
              ),
            ),
            SliverToBoxAdapter(child: SizedBox(height: bottomClearance)),
          ],
        ],
      ),
    );

    // 始终保持固定 GridDragSelectRegion 树深度，绝不在切换活跃筛选时卸载重挂载 CustomScrollView。
    return Stack(
      children: <Widget>[
        GridDragSelectRegion(
          controller: pageFilter == widget.timelineFilter
              ? _dragSelectController
              : _inactiveSelection,
          enabled: isSelecting,
          scrollController: scrollCtrl,
          orderedItemKeys: memo.orderedKeys,
          isSelected: (key) => selectedCompositeKeys.contains(key),
          onApplySelection: _applyDragSelection,
          child: scrollView,
        ),
        if (scrubberEnabled)
          Positioned.fill(
            right: safeRight,
            child: Stack(
              children: <Widget>[
                TimelineFastScrubber(
                  theme: theme,
                  scrollController: scrollCtrl,
                  stops: stops,
                  sectionIndex: sectionIndex,
                  totalPhotoCount: entries.length,
                  enabled: scrubberEnabled,
                  topInset: 8,
                  bottomInset: windowSpec.useLeftNavRail
                      ? safeBottom + 24
                      : safeBottom + 102,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _TimelineRowsDelegate extends SliverChildBuilderDelegate {
  _TimelineRowsDelegate(
    super.builder, {
    required super.childCount,
    required this.inputs,
  }) : super(addAutomaticKeepAlives: false);

  final Record? inputs;

  @override
  bool shouldRebuild(covariant _TimelineRowsDelegate oldDelegate) =>
      inputs == null || inputs != oldDelegate.inputs;
}

class _TimelineFlatRow {
  const _TimelineFlatRow.header(this.groupIndex)
    : isHeader = true,
      itemStart = 0,
      isLastRowInGroup = false;

  const _TimelineFlatRow.photos({
    required this.groupIndex,
    required this.itemStart,
    required this.isLastRowInGroup,
  }) : isHeader = false;

  final bool isHeader;
  final int groupIndex;
  final int itemStart;
  final bool isLastRowInGroup;
}

class _TimelineFilterChip extends StatefulWidget {
  const _TimelineFilterChip({
    required this.filter,
    required this.index,
    required this.pagePosListenable,
    required this.useStaticPagePos,
    required this.selectedFilter,
    required this.theme,
    required this.onTap,
  });

  final TimelineFilter filter;
  final int index;
  final ValueListenable<double> pagePosListenable;
  final bool useStaticPagePos;
  final TimelineFilter selectedFilter;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  State<_TimelineFilterChip> createState() => _TimelineFilterChipState();
}

class _TimelineFilterChipState extends State<_TimelineFilterChip> {
  double _highlight = 0.0;

  double _computeHighlight() {
    if (widget.useStaticPagePos) {
      return widget.filter == widget.selectedFilter ? 1.0 : 0.0;
    }
    final pos = widget.pagePosListenable.value;
    return (1.0 - (pos - widget.index).abs()).clamp(0.0, 1.0);
  }

  @override
  void initState() {
    super.initState();
    _highlight = _computeHighlight();
    widget.pagePosListenable.addListener(_onPagePosChanged);
  }

  @override
  void didUpdateWidget(covariant _TimelineFilterChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pagePosListenable != widget.pagePosListenable) {
      oldWidget.pagePosListenable.removeListener(_onPagePosChanged);
      widget.pagePosListenable.addListener(_onPagePosChanged);
    }
    _highlight = _computeHighlight();
  }

  @override
  void dispose() {
    widget.pagePosListenable.removeListener(_onPagePosChanged);
    super.dispose();
  }

  void _onPagePosChanged() {
    if (!mounted || widget.useStaticPagePos) return;
    final next = _computeHighlight();
    // 远端胶囊（highlight 始终为 0）拖动期间零 rebuild。
    if ((next - _highlight).abs() < 0.004) return;
    setState(() => _highlight = next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final h = _highlight;
    final Color bgColor = Color.lerp(
      theme.cardSurfaceBg,
      theme.controlActiveBg,
      h,
    )!;
    final Color borderColor = Color.lerp(
      theme.cardBorderColor,
      theme.controlActiveBg,
      h,
    )!;
    final Color textColor = Color.lerp(
      theme.textPrimary,
      theme.controlActiveFg,
      h,
    )!;

    return Semantics(
      button: true,
      selected: widget.filter == widget.selectedFilter,
      label: '筛选${widget.filter.label}',
      child: SpringPressable(
        key: Key('timeline_filter_${widget.filter.name}'),
        onTap: widget.onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: bgColor,
            border: Border.all(color: borderColor, width: 0.6),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              widget.filter.label,
              style: ThemeTypography.metaStyle(
                fontSize: 11.8,
                // 稳定字重避免滑动横移时胶囊宽度抖动
                fontWeight: FontWeight.w500,
                color: textColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MemoizedTimelinePage {
  _MemoizedTimelinePage({
    required this.entriesRef,
    required this.groups,
    required this.indexMap,
    required this.orderedKeys,
  });

  final List<LibraryPhotoEntry> entriesRef;
  final List<({String dateLabel, List<LibraryPhotoEntry> entries})> groups;
  final Map<String, int> indexMap;
  final List<String> orderedKeys;
  final Map<String, TimelineSectionOffsetIndex> sectionIndexCache =
      <String, TimelineSectionOffsetIndex>{};
  final Map<int, List<_TimelineFlatRow>> _flatRowsCache =
      <int, List<_TimelineFlatRow>>{};

  List<_TimelineFlatRow> flatRowsFor(int columns) {
    final safeCols = columns < 1 ? 1 : columns;
    final cached = _flatRowsCache[safeCols];
    if (cached != null) return cached;
    final rows = <_TimelineFlatRow>[];
    for (var g = 0; g < groups.length; g++) {
      final count = groups[g].entries.length;
      if (count == 0) continue;
      rows.add(_TimelineFlatRow.header(g));
      for (var start = 0; start < count; start += safeCols) {
        rows.add(
          _TimelineFlatRow.photos(
            groupIndex: g,
            itemStart: start,
            isLastRowInGroup: start + safeCols >= count,
          ),
        );
      }
    }
    final frozen = List<_TimelineFlatRow>.unmodifiable(rows);
    _flatRowsCache[safeCols] = frozen;
    return frozen;
  }
}

/// 顶部极克制「日 / 月 / 年」三档切换（`<= 345dp` 窄屏自动收敛为单枚循环切换胶囊防溢出，
/// 双指缩放期间随连续进度 120Hz 实时联动高亮）。
class _TimelineZoomControl extends StatelessWidget {
  const _TimelineZoomControl({
    required this.theme,
    required this.zoomLevel,
    required this.compact,
    required this.disabled,
    required this.pinchProgressListenable,
    required this.onSelected,
  });

  final AdaptivePhotoTheme theme;
  final TimelineZoomLevel zoomLevel;
  final bool compact;
  final bool disabled;
  final ValueListenable<PinchZoomProgress<TimelinePinchDetent>>
  pinchProgressListenable;
  final ValueChanged<TimelineZoomLevel> onSelected;

  @override
  Widget build(BuildContext context) {
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Opacity(
        opacity: disabled ? 0.42 : 1.0,
        child: compact ? _buildCompactCycleButton() : _buildSegmentedControl(),
      ),
    );
  }

  Widget _buildCompactCycleButton() {
    return Semantics(
      button: true,
      label: '切换视图粒度，当前按${zoomLevel.label}',
      child: SpringPressable(
        key: const Key('timeline_zoom_cycle_btn'),
        onTap: disabled ? null : () => onSelected(zoomLevel.nextCycle),
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: theme.glassFillElevated,
            border: Border.all(color: theme.cardBorderColor, width: 0.6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                '按${zoomLevel.label}',
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  color: theme.textPrimary,
                  fontSize: 11.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.unfold_more_rounded,
                size: 12.5,
                color: theme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSegmentedControl() {
    return ValueListenableBuilder<PinchZoomProgress<TimelinePinchDetent>>(
      valueListenable: pinchProgressListenable,
      builder: (context, progress, _) {
        final double effectiveZoomPos;
        if (progress.isInteracting) {
          final double z = progress.continuousIndex;
          effectiveZoomPos = z <= 2.0 ? 0.0 : (z - 2.0).clamp(0.0, 2.0);
        } else {
          effectiveZoomPos = zoomLevel.index.toDouble();
        }

        return Container(
          padding: const EdgeInsets.all(2.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: theme.glassFillElevated,
            border: Border.all(color: theme.cardBorderColor, width: 0.6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final level in TimelineZoomLevel.values)
                _buildZoomSegment(
                  level: level,
                  highlight: (1.0 - (effectiveZoomPos - level.index).abs())
                      .clamp(0.0, 1.0),
                  livePinching: progress.isInteracting,
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildZoomSegment({
    required TimelineZoomLevel level,
    required double highlight,
    required bool livePinching,
  }) {
    final Color bg = Color.lerp(
      Colors.transparent,
      theme.controlActiveBg,
      highlight,
    )!;
    final Color fg = Color.lerp(
      theme.textSecondary,
      theme.controlActiveFg,
      highlight,
    )!;
    return Semantics(
      button: true,
      selected: zoomLevel == level,
      label: '按${level.label}浏览',
      child: GestureDetector(
        key: Key('timeline_zoom_${level.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: disabled ? null : () => onSelected(level),
        child: AnimatedContainer(
          duration: livePinching
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 4.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: bg,
          ),
          child: Text(
            level.label,
            maxLines: 1,
            softWrap: false,
            style: ThemeTypography.metaStyle(
              fontSize: 11.2,
              fontWeight: highlight >= 0.5 ? FontWeight.w600 : FontWeight.w400,
              color: fg,
            ),
          ),
        ),
      ),
    );
  }
}

/// 顶部自适应列数临界阻尼弹簧滑行胶囊选择器（手机 `2/3/4列`、平板竖 `3/4/5列`、平板横 `4/6/8列`；
/// 双指缩放期间随连续进度 120Hz 实时跟随滑动）。
class _SlidingColumnsSelector extends StatefulWidget {
  const _SlidingColumnsSelector({
    required this.theme,
    required this.gridColumns,
    required this.columnOptions,
    required this.pinchProgressListenable,
    this.compact = false,
    required this.onChanged,
  });

  final AdaptivePhotoTheme theme;
  final int gridColumns;
  final List<int> columnOptions;
  final ValueListenable<PinchZoomProgress<TimelinePinchDetent>>
  pinchProgressListenable;
  final bool compact;
  final ValueChanged<int> onChanged;

  @override
  State<_SlidingColumnsSelector> createState() =>
      _SlidingColumnsSelectorState();
}

class _SlidingColumnsSelectorState extends State<_SlidingColumnsSelector>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _spring = SpringDescription(
    mass: 1.0,
    stiffness: 400.0,
    damping: 32.0,
  );

  late final AnimationController _ctrl;
  late Listenable _mergedListenable;

  double _indexFor(int cols, List<int> options) {
    final idx = options.indexOf(cols);
    return (idx < 0 ? 1 : idx).toDouble();
  }

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(
      vsync: this,
      value: _indexFor(widget.gridColumns, widget.columnOptions),
    );
    _mergedListenable = Listenable.merge(<Listenable>[
      _ctrl,
      widget.pinchProgressListenable,
    ]);
  }

  @override
  void didUpdateWidget(covariant _SlidingColumnsSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.pinchProgressListenable,
      widget.pinchProgressListenable,
    )) {
      _mergedListenable = Listenable.merge(<Listenable>[
        _ctrl,
        widget.pinchProgressListenable,
      ]);
    }
    final bool optionsChanged = !listEquals(
      oldWidget.columnOptions,
      widget.columnOptions,
    );
    if (oldWidget.gridColumns != widget.gridColumns || optionsChanged) {
      final target = _indexFor(widget.gridColumns, widget.columnOptions);
      if (optionsChanged || AppMotion.reduceMotionOf(context)) {
        _ctrl.stop();
        _ctrl.value = target;
      } else {
        _ctrl.animateWith(
          SpringSimulation(
            _spring,
            _ctrl.value,
            target,
            _ctrl.velocity.clamp(-6.0, 6.0),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final options = widget.columnOptions;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(
      1.0,
      1.15,
    );
    final double baseW = widget.compact ? 31.0 : 35.0;
    final double slotWidth = (baseW * textScale).roundToDouble();
    final double slotHeight = (26.0 * textScale).roundToDouble();

    return LiquidGlassContainer(
      theme: theme,
      borderRadius: 999,
      blurSigma: 0,
      enableBlur: false,
      fillColor: theme.glassFillElevated,
      padding: const EdgeInsets.all(3),
      child: SizedBox(
        width: slotWidth * options.length,
        height: slotHeight,
        child: ListenableBuilder(
          listenable: _mergedListenable,
          builder: (context, _) {
            final pinch = widget.pinchProgressListenable.value;
            final bool followPinch =
                pinch.isInteracting && pinch.continuousIndex <= 2.35;
            final double rawPos = followPinch
                ? pinch.continuousIndex
                : _ctrl.value;
            final double pos = rawPos.clamp(-0.08, (options.length - 1) + 0.08);
            final double stretch = followPinch
                ? 1.0
                : (1.0 + math.min(0.04, _ctrl.velocity.abs() * 0.005));
            return Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: 0,
                  top: 0,
                  width: slotWidth,
                  height: slotHeight,
                  child: IgnorePointer(
                    child: Transform.translate(
                      offset: Offset(pos * slotWidth, 0),
                      child: Transform.scale(
                        scaleX: stretch,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.controlActiveBg,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (int i = 0; i < options.length; i++)
                      Semantics(
                        button: true,
                        selected: widget.gridColumns == options[i],
                        label: '切换为${options[i]}列网格',
                        child: GestureDetector(
                          key: Key('timeline_grid_columns_${options[i]}'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            final cols = options[i];
                            V3HapticsBridge.trigger('light_tap');
                            widget.onChanged(cols);
                          },
                          child: SizedBox(
                            width: slotWidth,
                            height: slotHeight,
                            child: Center(
                              child: Text(
                                '${options[i]}列',
                                textScaler: MediaQuery.textScalerOf(
                                  context,
                                ).clamp(maxScaleFactor: 1.2),
                                style: ThemeTypography.metaStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: Color.lerp(
                                    theme.textSecondary,
                                    theme.controlActiveFg,
                                    (1.0 - (pos - i).abs()).clamp(0.0, 1.0),
                                  )!,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _TimelineDateSectionHeader extends StatelessWidget {
  const _TimelineDateSectionHeader({
    required this.dateLabel,
    required this.count,
    required this.theme,
    this.isSelecting = false,
    this.allSelected = false,
    this.onToggleSelectDay,
  });

  final String dateLabel;
  final int count;
  final AdaptivePhotoTheme theme;
  final bool isSelecting;
  final bool allSelected;
  final VoidCallback? onToggleSelectDay;

  @override
  Widget build(BuildContext context) {
    final parts = dateLabel.split('.');
    final hasFullParts = parts.length == 3 && parts[0].length == 4;
    final monthDay = hasFullParts ? '${parts[1]}.${parts[2]}' : dateLabel;
    final yearPrefix = hasFullParts ? '${parts[0]} · ' : '';

    return Row(
      children: <Widget>[
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: theme.accent,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          monthDay,
          style: ThemeTypography.numeralStyle(
            color: theme.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double maxLabelW = math.max(
                0.0,
                constraints.maxWidth - 22.0,
              );
              return Row(
                children: <Widget>[
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxLabelW),
                    child: Text(
                      '$yearPrefix$count 帧',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.5,
                        letterSpacing: 0.25,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Container(
                      height: 0.6,
                      color: theme.dividerColor,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        if (isSelecting && onToggleSelectDay != null) ...<Widget>[
          const SizedBox(width: 8),
          Semantics(
            button: true,
            excludeSemantics: true,
            label: allSelected ? '取消当天全选 $dateLabel' : '全选当天 $dateLabel',
            onTap: onToggleSelectDay,
            child: SpringPressable(
              key: ValueKey<String>('timeline_day_select_all_$dateLabel'),
              onTap: onToggleSelectDay,
              borderRadius: 999,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 36, minWidth: 44),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: allSelected
                        ? theme.controlActiveBg
                        : theme.surfaceSecondary,
                    border: Border.all(
                      color: allSelected ? theme.accent : theme.cardBorderColor,
                    ),
                  ),
                  child: Text(
                    allSelected ? '取消当天' : '全选当天',
                    style: ThemeTypography.metaStyle(
                      color: allSelected
                          ? theme.controlActiveFg
                          : theme.textPrimary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// V11.0 平板多列月度画册视图（平板竖 2 列 / 平板横 3 列，零 `shrinkWrap`，纯 SliverGrid）。
class _AdaptiveTimelineMonthGridView extends StatelessWidget {
  const _AdaptiveTimelineMonthGridView({
    super.key,
    required this.theme,
    required this.months,
    required this.columns,
    required this.horizontalPadding,
    required this.bottomClearance,
    required this.onSelectMonth,
    required this.emptyStateSliver,
    this.scrollController,
    this.physics,
    this.onScrollMetricsChanged,
  });

  final AdaptivePhotoTheme theme;
  final List<TimelineMonthGroup> months;
  final int columns;
  final double horizontalPadding;
  final double bottomClearance;
  final ValueChanged<TimelineMonthGroup> onSelectMonth;
  final Widget emptyStateSliver;
  final ScrollController? scrollController;
  final ScrollPhysics? physics;
  final void Function(double delta, double pixels)? onScrollMetricsChanged;

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);
    final int effectiveColumns = resolveAdaptiveGridColumns(
      maxColumns: columns,
      itemCount: months.length,
      minColumns: 1,
    );
    final double stageMaxWidth = switch (effectiveColumns) {
      1 => math.min(spec.contentMaxWidth, 600.0),
      2 => math.min(spec.contentMaxWidth, 940.0),
      _ => spec.contentMaxWidth,
    };
    final double screenWidth = math.max(
      240.0,
      math.min(
        MediaQuery.sizeOf(context).width - spec.navRailWidth,
        stageMaxWidth.isFinite ? stageMaxWidth : double.infinity,
      ),
    );
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final double cardRadius = theme.cardRadius.clamp(16.0, 22.0);
    final double cardAspectRatio = effectiveColumns == 1
        ? (spec.isCompactHeight ? 1.95 : 1.38)
        : (spec.isCompactHeight ? 1.32 : 1.05);

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.vertical && onScrollMetricsChanged != null) {
          onScrollMetricsChanged!(n.scrollDelta ?? 0.0, n.metrics.pixels);
        }
        return false;
      },
      child: KeyedSubtree(
        key: const Key('timeline_month_scroll_view'),
        child: CustomScrollView(
          key: const PageStorageKey<String>('timeline_month_scroll'),
          controller: scrollController,
        scrollCacheExtent: AppWindowSpec.of(context).scrollCacheExtentSpec,
        physics:
            physics ??
            const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
        slivers: <Widget>[
          if (months.isEmpty)
            emptyStateSliver
          else ...<Widget>[
            buildResponsiveStageSliverWrapper(
              spec: spec,
              maxWidth: stageMaxWidth,
              horizontalPadding: horizontalPadding,
              topPadding: 10.0,
              sliver: SliverGrid(
                key: const Key('timeline_adaptive_month_grid'),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final group = months[index];
                    final preview = group.entries.take(4).toList(growable: false);
                    final meta = group.locationSummary.isNotEmpty
                        ? '${group.entries.length} 帧 · ${group.locationSummary}'
                        : '${group.entries.length} 帧';
                    return Semantics(
                      button: true,
                      label: '${group.monthKey}，$meta，轻触展开按日视图',
                      child: SpringPressable(
                        key: Key('timeline_month_card_${group.monthKey}'),
                        onTap: () {
                          HapticsService.instance.trigger(HapticCue.lightTap);
                          onSelectMonth(group);
                        },
                        borderRadius: cardRadius,
                        pressedScale: 0.985,
                        rippleColor: theme.accent,
                        child: OpticalRimOverlay(
                          theme: theme,
                          borderRadius: cardRadius,
                          inset: theme.cardBorderWidth,
                          child: MediaQuery.withClampedTextScaling(
                            maxScaleFactor: 1.2,
                            child: Container(
                              padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(cardRadius),
                              color: theme.paperFrameBg,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                              boxShadow: theme.opticalCardShadows(compact: true),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                Row(
                                  key: Key(
                                    'timeline_month_header_${group.monthKey}',
                                  ),
                                  children: <Widget>[
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: theme.accent,
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    Text(
                                      group.monthKey,
                                      maxLines: 1,
                                      softWrap: false,
                                      style: ThemeTypography.numeralStyle(
                                        color: theme.textPrimary,
                                        fontSize: 16.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        meta,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.right,
                                        style: ThemeTypography.monoMetaStyle(
                                          color: theme.textSecondary,
                                          fontSize: 11.0,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Expanded(
                                  child: Row(
                                    children: <Widget>[
                                      for (int col = 0; col < 2; col++) ...<Widget>[
                                        if (col > 0) const SizedBox(width: 4),
                                        Expanded(
                                          child: Column(
                                            children: <Widget>[
                                              for (int row = 0; row < 2; row++) ...<Widget>[
                                                if (row > 0)
                                                  const SizedBox(height: 4),
                                                Expanded(
                                                  child: _buildMonthCell(
                                                    preview: preview,
                                                    idx: row * 2 + col,
                                                    screenWidth: math.max(
                                                      120.0,
                                                      screenWidth /
                                                          effectiveColumns,
                                                    ),
                                                    dpr: dpr,
                                                  ),
                                                ),
                                              ],
                                            ],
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
                        ),
                      ),
                    );
                  },
                  childCount: months.length,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: effectiveColumns,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 14,
                  childAspectRatio: cardAspectRatio,
                ),
              ),
            ),
            SliverToBoxAdapter(child: SizedBox(height: bottomClearance)),
          ],
        ],
        ),
      ),
    );
  }

  Widget _buildMonthCell({
    required List<LibraryPhotoEntry> preview,
    required int idx,
    required double screenWidth,
    required double dpr,
  }) {
    if (idx >= preview.length) {
      return DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          color: theme.surfaceSecondary.withValues(alpha: 0.48),
        ),
      );
    }
    final entry = preview[idx];
    return ClipRRect(
      borderRadius: BorderRadius.circular(7),
      child: Image(
        image: PhotoImageProviders.stillForTier(
          entry.photo.assetPath,
          tier: PhotoDecodeTier.microGrid,
          logicalScreenWidth: screenWidth,
          devicePixelRatio: dpr,
          isAnimated: entry.photo.isAnimatedImage,
          sha256: entry.photo.sha256,
        ),
        fit: BoxFit.cover,
        alignment: entry.photo.smartAlignment,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => ColoredBox(color: theme.surfaceSecondary),
      ),
    );
  }
}

/// V11.0 平板多列年度画册卡片墙（平板竖 2 列 / 平板横 3 列，纯 SliverGrid）。
class _AdaptiveTimelineYearGridView extends StatelessWidget {
  const _AdaptiveTimelineYearGridView({
    super.key,
    required this.theme,
    required this.years,
    required this.columns,
    required this.horizontalPadding,
    required this.bottomClearance,
    required this.onSelectYear,
    required this.emptyStateSliver,
    this.physics,
    this.onScrollMetricsChanged,
  });

  final AdaptivePhotoTheme theme;
  final List<TimelineYearGroup> years;
  final int columns;
  final double horizontalPadding;
  final double bottomClearance;
  final ValueChanged<TimelineYearGroup> onSelectYear;
  final Widget emptyStateSliver;
  final ScrollPhysics? physics;
  final void Function(double delta, double pixels)? onScrollMetricsChanged;

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);
    final int effectiveColumns = resolveAdaptiveGridColumns(
      maxColumns: columns,
      itemCount: years.length,
      minColumns: 1,
    );
    final double stageMaxWidth = switch (effectiveColumns) {
      1 => math.min(spec.contentMaxWidth, 560.0),
      2 => math.min(spec.contentMaxWidth, 920.0),
      _ => spec.contentMaxWidth,
    };
    final double screenWidth = math.max(
      240.0,
      math.min(
        MediaQuery.sizeOf(context).width - spec.navRailWidth,
        stageMaxWidth.isFinite ? stageMaxWidth : double.infinity,
      ),
    );
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final double cardRadius = theme.cardRadius.clamp(18.0, 24.0);
    final double photoRadius = theme.pack.photoRadius.clamp(12.0, 16.0);
    final double cardAspectRatio = effectiveColumns == 1
        ? (spec.isCompactHeight ? 1.85 : 1.24)
        : (spec.isCompactHeight ? 1.32 : 0.96);

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.vertical && onScrollMetricsChanged != null) {
          onScrollMetricsChanged!(n.scrollDelta ?? 0.0, n.metrics.pixels);
        }
        return false;
      },
      child: KeyedSubtree(
        key: const Key('timeline_year_scroll_view'),
        child: CustomScrollView(
          key: const PageStorageKey<String>('timeline_year_scroll'),
          scrollCacheExtent: AppWindowSpec.of(context).scrollCacheExtentSpec,
        physics:
            physics ??
            const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
        slivers: <Widget>[
          if (years.isEmpty)
            emptyStateSliver
          else ...<Widget>[
            buildResponsiveStageSliverWrapper(
              spec: spec,
              maxWidth: stageMaxWidth,
              horizontalPadding: horizontalPadding,
              topPadding: 12.0,
              sliver: SliverGrid(
                key: const Key('timeline_adaptive_year_grid'),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final group = years[index];
                    final cover = group.coverEntry.photo;
                    final statsText = group.cityCount > 0
                        ? '${group.entries.length} 帧 · ${group.cityCount} 城'
                        : '${group.entries.length} 帧 · ${group.months.length} 月';
                    final String monthSpan = group.months.isEmpty
                        ? ''
                        : (() {
                            final int earliestMonth = group.months.last.month;
                            final int latestMonth = group.months.first.month;
                            return earliestMonth == latestMonth
                                ? '${latestMonth.toString().padLeft(2, '0')}月'
                                : '${earliestMonth.toString().padLeft(2, '0')}月 – ${latestMonth.toString().padLeft(2, '0')}月';
                          })();
                    final String cityLine = group.cityNames.isEmpty
                        ? (monthSpan.isEmpty ? statsText : monthSpan)
                        : (monthSpan.isEmpty
                              ? group.cityNames.take(3).join(' · ')
                              : '$monthSpan · ${group.cityNames.take(3).join(' · ')}');
                    final provider = PhotoImageProviders.stillForTier(
                      cover.assetPath,
                      tier: PhotoDecodeTier.editorialCard,
                      logicalScreenWidth: screenWidth / effectiveColumns,
                      devicePixelRatio: dpr,
                      isAnimated: cover.isAnimatedImage,
                      sha256: cover.sha256,
                    );

                    return Semantics(
                      button: true,
                      label: '${group.yearLabel}年，$statsText，轻触查看按月画册',
                      child: SpringPressable(
                        key: Key('timeline_year_card_${group.year}'),
                        onTap: () {
                          HapticsService.instance.trigger(
                            HapticCue.glassSwitch,
                          );
                          onSelectYear(group);
                        },
                        borderRadius: cardRadius,
                        pressedScale: 0.982,
                        rippleColor: theme.accent,
                        child: OpticalRimOverlay(
                          theme: theme,
                          borderRadius: cardRadius,
                          inset: theme.cardBorderWidth,
                          child: MediaQuery.withClampedTextScaling(
                            maxScaleFactor: 1.2,
                            child: Container(
                              padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(cardRadius),
                              color: theme.paperFrameBg,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                              boxShadow: theme.opticalCardShadows(compact: true),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: <Widget>[
                                    Text(
                                      group.yearLabel,
                                      maxLines: 1,
                                      softWrap: false,
                                      style: ThemeTypography.displayNumeralStyle(
                                        color: theme.textPrimary,
                                        fontSize: 28.0,
                                        letterSpacing: -0.6,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3.5,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            color: theme.surfaceSecondary
                                                .withValues(
                                                  alpha: theme.isLight
                                                      ? 0.78
                                                      : 0.64,
                                                ),
                                          ),
                                          child: Text(
                                            statsText,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.monoMetaStyle(
                                              color: theme.textSecondary,
                                              fontSize: 10.8,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Expanded(
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(
                                      photoRadius,
                                    ),
                                    child: Image(
                                      image: provider,
                                      fit: BoxFit.cover,
                                      alignment: cover.smartAlignment,
                                      gaplessPlayback: true,
                                      errorBuilder: (_, _, _) => ColoredBox(
                                        color: theme.surfaceSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 9),
                                Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: Text(
                                        cityLine,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            ThemeTypography.editorialCaptionStyle(
                                              color: theme.textSecondary,
                                              fontSize: 11.5,
                                            ),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.chevron_right_rounded,
                                      size: 16,
                                      color: theme.textSecondary.withValues(
                                        alpha: 0.72,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          ),
                        ),
                      ),
                    );
                  },
                  childCount: years.length,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: effectiveColumns,
                  crossAxisSpacing: 16,
                  mainAxisSpacing: 16,
                  childAspectRatio: cardAspectRatio,
                ),
              ),
            ),
            SliverToBoxAdapter(child: SizedBox(height: bottomClearance)),
          ],
        ],
        ),
      ),
    );
  }
}
