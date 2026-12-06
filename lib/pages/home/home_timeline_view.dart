import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/album_library_store.dart';
import '../../services/haptics_service.dart';
import '../../services/memory_interaction_store.dart';
import '../../services/photo_warmup_service.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/detent_pinch_zoom_stage.dart';
import '../../widgets/gallery_modal_sheet.dart';
import '../../widgets/gallery_photo_card.dart';
import '../../widgets/grid_drag_select_controller.dart';
import '../../widgets/keep_alive_tab_stage.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';
import '../../widgets/timeline_fast_scrubber.dart';
import '../../widgets/timeline_year_month_views.dart';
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
    this.initialZoomLevel = TimelineZoomLevel.day,
    this.onZoomLevelChanged,
    this.pinchSoundEnabled = true,
    this.onSetSelectEntry,
    this.onPinchHapticCue,
  });

  final ScrollController? scrollController;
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
  final TimelineZoomLevel initialZoomLevel;
  final ValueChanged<TimelineZoomLevel>? onZoomLevelChanged;
  final bool pinchSoundEnabled;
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
  late final DetentPinchZoomController<TimelinePinchDetent> _pinchController;
  final GridDragSelectController _dragSelectController =
      GridDragSelectController();

  String? _pendingDayMonthKey;
  int? _pendingMonthYear;

  int? _programmaticTargetPage;
  int _programmaticAnimToken = 0;
  double _lastVerticalPixels = 0.0;
  int _lastScrollUpdateMs = 0;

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

  TimelinePinchDetent get _activeDetent =>
      TimelinePinchDetent.fromState(_zoomLevel, widget.gridColumns);

  @override
  void initState() {
    super.initState();
    _zoomLevel = widget.initialZoomLevel;
    final initialDetent = _activeDetent;
    _pinchController = DetentPinchZoomController<TimelinePinchDetent>(
      detents: TimelinePinchDetent.orderedDetents,
      initialIndex: initialDetent.index,
    );
    final initialIdx = _indexOfFilter(widget.timelineFilter);
    _filterPageCtrl = PageController(initialPage: initialIdx);
    _filterPageValue = ValueNotifier<double>(initialIdx.toDouble());
    _filterPageCtrl.addListener(_onFilterPageScroll);
  }

  @override
  void didUpdateWidget(covariant HomeTimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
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

  @override
  void dispose() {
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
    _dragSelectController.dispose();
    super.dispose();
  }

  ScrollController _dayScrollControllerFor(TimelineFilter filter) {
    if (filter == widget.timelineFilter && widget.scrollController != null) {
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

  void _handlePinchDetentChanged(TimelinePinchDetent next) {
    if (widget.isSelecting) return;
    if (next.zoomLevel != _zoomLevel) {
      _setZoomLevel(next.zoomLevel, haptic: false);
    }
    if (next.zoomLevel == TimelineZoomLevel.day &&
        widget.gridColumns != next.gridColumns) {
      widget.onGridColumnsChanged(next.gridColumns);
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
      final textScale = MediaQuery.textScalerOf(context).scale(1.0);
      final memo = _memoizedPageFor(
        widget.timelineFilter,
        widget.filteredEntries,
      );
      final stops = _scrubberStopsFor(
        memo,
        screenWidth: screenWidth,
        gridColumns: widget.gridColumns,
        textScale: textScale,
      );
      TimelineScrubberStop? match;
      for (final s in stops) {
        if (s.monthKey == monthKey) {
          match = s;
          break;
        }
      }
      if (match == null) return;
      final maxExtent = ctrl.position.maxScrollExtent;
      final target = match.estimatedOffset.clamp(0.0, maxExtent);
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
      final bool narrow = screenWidth <= 345;
      final double hPad = narrow ? 14.0 : 16.0;
      final double tileSize = math.max(
        24.0,
        (screenWidth - hPad * 2 - 4.0 * 3) / 4.0,
      );

      double offset = 0.0;
      bool found = false;
      for (final group in months) {
        if (group.year == year) {
          found = true;
          break;
        }
        final rows = (group.entries.length + 3) ~/ 4;
        offset += 54.0 + rows * tileSize + math.max(0, rows - 1) * 4.0;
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
    final activeKey = _ownedPhotoKeys['${widget.timelineFilter.name}::$photoId'];
    final ctx = activeKey?.currentContext;
    if (ctx == null) return null;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return null;
    final topLeft = renderObj.localToGlobal(Offset.zero);
    return topLeft & renderObj.size;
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

  List<TimelineScrubberStop> _scrubberStopsFor(
    _MemoizedTimelinePage memo, {
    required double screenWidth,
    required int gridColumns,
    required double textScale,
  }) {
    final String cacheKey =
        '${screenWidth.round()}_${gridColumns}_${textScale.clamp(1.0, 2.0).toStringAsFixed(2)}';
    final cached = memo.stopsCache[cacheKey];
    if (cached != null) return cached;
    final built = _buildScrubberStops(
      memo.groups,
      screenWidth: screenWidth,
      gridColumns: gridColumns,
      textScale: textScale,
    );
    memo.stopsCache[cacheKey] = built;
    return built;
  }

  List<TimelineScrubberStop> _buildScrubberStops(
    List<({String dateLabel, List<LibraryPhotoEntry> entries})> groups, {
    required double screenWidth,
    required int gridColumns,
    double textScale = 1.0,
  }) {
    if (groups.isEmpty) return const <TimelineScrubberStop>[];
    final double spacing = gridColumns == 4 ? 5.0 : 8.0;
    final double aspect = gridColumns == 2 ? 0.84 : 1.0;
    final double gridW = math.max(
      48.0,
      screenWidth - 32.0 - spacing * (gridColumns - 1),
    );
    final double itemW = gridW / gridColumns;
    final double itemH = itemW / aspect;
    final double headerH = 42.0 + (textScale.clamp(1.0, 1.8) - 1.0) * 14.0;

    final rawStops = <({String key, String label, double offset})>[];
    final seenMonths = <String>{};
    double cursor = 0.0;

    for (final group in groups) {
      if (group.entries.isNotEmpty) {
        final ym = TimelinePeriodAggregator.resolveYearMonth(
          group.entries.first,
        );
        final monthKey = TimelinePeriodAggregator.monthKeyOf(ym.year, ym.month);
        if (seenMonths.add(monthKey)) {
          rawStops.add((
            key: monthKey,
            label: TimelinePeriodAggregator.displayMonthOf(ym.year, ym.month),
            offset: cursor,
          ));
        }
      }
      final rows = (group.entries.length + gridColumns - 1) ~/ gridColumns;
      cursor += headerH + rows * itemH + math.max(0, rows - 1) * spacing;
    }

    if (rawStops.isEmpty) return const <TimelineScrubberStop>[];
    final double totalEst = math.max(1.0, cursor);
    return List<TimelineScrubberStop>.generate(rawStops.length, (i) {
      final item = rawStops[i];
      final double frac = rawStops.length == 1
          ? 0.0
          : (item.offset / totalEst).clamp(0.0, 1.0);
      return TimelineScrubberStop(
        monthKey: item.key,
        displayLabel: item.label,
        estimatedOffset: item.offset,
        fraction: frac,
      );
    }, growable: false);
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
    final gridColumns = widget.gridColumns;
    final isSelecting = widget.isSelecting;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final bool narrow = screenWidth <= 345;
    final reduceMotion = AppMotion.reduceMotionOf(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: narrow ? 16 : 20),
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
                                _SlidingColumnsSelector(
                                  theme: theme,
                                  gridColumns: gridColumns,
                                  compact: screenWidth <= 360,
                                  pinchProgressListenable:
                                      _pinchController.progressListenable,
                                  onChanged: (cols) {
                                    if (_zoomLevel != TimelineZoomLevel.day) {
                                      _setZoomLevel(
                                        TimelineZoomLevel.day,
                                        haptic: false,
                                      );
                                    }
                                    widget.onGridColumnsChanged(cols);
                                  },
                                ),
                                SizedBox(width: narrow ? 6 : 8),
                                Builder(
                                  builder: (context) {
                                    final canSelect =
                                        activeEntries.isNotEmpty || isSelecting;
                                    return Semantics(
                                      button: true,
                                      label: isSelecting ? '完成多选' : '多选照片',
                                      child: SpringPressable(
                                        onTap: canSelect
                                            ? () {
                                                V3HapticsBridge.trigger(
                                                  'light_tap',
                                                );
                                                if (!isSelecting &&
                                                    _zoomLevel !=
                                                        TimelineZoomLevel.day) {
                                                  _setZoomLevel(
                                                    TimelineZoomLevel.day,
                                                    haptic: false,
                                                  );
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
                                ),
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
                          _TimelineZoomControl(
                            theme: theme,
                            zoomLevel: _zoomLevel,
                            compact: narrow,
                            disabled: isSelecting,
                            pinchProgressListenable:
                                _pinchController.progressListenable,
                            onSelected: (level) => _setZoomLevel(level),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                // 横向筛选胶囊条：全宽无遮挡，随下方 PageView 滑动实时平滑插值色板并自动居中当前栏目
                ValueListenableBuilder<double>(
                  valueListenable: _filterPageValue,
                  builder: (context, pagePos, _) {
                    final effectivePos = _zoomLevel == TimelineZoomLevel.day
                        ? pagePos
                        : _indexOfFilter(widget.timelineFilter).toDouble();
                    return SingleChildScrollView(
                      controller: _chipScrollCtrl,
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        children: <Widget>[
                          for (int i = 0; i < TimelineFilter.values.length; i++)
                            Padding(
                              key: _filterChipKeys[TimelineFilter.values[i]],
                              padding: EdgeInsets.only(
                                right: i == TimelineFilter.values.length - 1
                                    ? 0
                                    : 6,
                              ),
                              child: _buildFilterChip(
                                context,
                                filter: TimelineFilter.values[i],
                                highlight: (1.0 - (effectivePos - i).abs())
                                    .clamp(0.0, 1.0),
                                theme: theme,
                              ),
                            ),
                        ],
                      ),
                    );
                  },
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
            detents: TimelinePinchDetent.orderedDetents,
            activeValue: _activeDetent,
            enabled: !isSelecting,
            soundEnabled: widget.pinchSoundEnabled,
            onDetentChanged: _handlePinchDetentChanged,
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
                    TimelineZoomLevel.day => PageView.builder(
                      key: const Key('timeline_filter_page_view'),
                      controller: _filterPageCtrl,
                      physics: lockedPagerPhysics,
                      onPageChanged: _handlePageChanged,
                      itemCount: TimelineFilter.values.length,
                      itemBuilder: (context, pageIndex) {
                        final pageFilter = TimelineFilter.values[pageIndex];
                        return _buildFilterPageBody(
                          context,
                          pageFilter,
                          scrollLockListenable: scrollLockListenable,
                        );
                      },
                    ),
                    TimelineZoomLevel.month => TimelineMonthGalleryView(
                      key: const ValueKey<String>('timeline_month_view'),
                      theme: theme,
                      months: _memoizedMonths(activeEntries),
                      safeBottom: widget.safeBottom,
                      scrollController: _monthScrollCtrl,
                      physics: lockedVerticalPhysics,
                      onScrollMetricsChanged: widget.onScrollMetricsChanged,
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
                    TimelineZoomLevel.year => TimelineYearGalleryView(
                      key: const ValueKey<String>('timeline_year_view'),
                      theme: theme,
                      years: _memoizedYears(activeEntries),
                      safeBottom: widget.safeBottom,
                      physics: lockedVerticalPhysics,
                      onScrollMetricsChanged: widget.onScrollMetricsChanged,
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

  Widget _buildFilterChip(
    BuildContext context, {
    required TimelineFilter filter,
    required double highlight,
    required AdaptivePhotoTheme theme,
  }) {
    final Color bgColor = Color.lerp(
      theme.cardSurfaceBg,
      theme.controlActiveBg,
      highlight,
    )!;
    final Color borderColor = Color.lerp(
      theme.cardBorderColor,
      theme.controlActiveBg,
      highlight,
    )!;
    final Color textColor = Color.lerp(
      theme.textPrimary,
      theme.controlActiveFg,
      highlight,
    )!;

    return Semantics(
      button: true,
      selected: filter == widget.timelineFilter,
      label: '筛选${filter.label}',
      child: SpringPressable(
        key: Key('timeline_filter_${filter.name}'),
        onTap: () {
          if (widget.timelineFilter != filter) {
            V3HapticsBridge.trigger('light_tap');
            // 由父级回写 timelineFilter 后在 didUpdateWidget 单一路径驱动动画，避免双次启动竞态。
            widget.onFilterChanged(filter);
          }
        },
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
              filter.label,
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
          actionLabel: pageFilter == TimelineFilter.all ? '导入第一张照片' : '查看全部照片',
          onAction: widget.onEmptyActionTap,
        ),
      ),
    );
  }

  Widget _buildFilterPageBody(
    BuildContext context,
    TimelineFilter pageFilter, {
    required ValueListenable<bool> scrollLockListenable,
  }) {
    final theme = widget.theme;
    final gridColumns = widget.gridColumns;
    final isSelecting = widget.isSelecting && pageFilter == widget.timelineFilter;
    final selectedCompositeKeys = widget.selectedCompositeKeys;
    final safeBottom = widget.safeBottom;

    final entries = _entriesFor(pageFilter);
    final memo = _memoizedPageFor(pageFilter, entries);
    final groups = memo.groups;
    final indexMap = memo.indexMap;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final scrollCtrl = _dayScrollControllerFor(pageFilter);
    final bool scrubberEnabled =
        !isSelecting &&
        pageFilter == widget.timelineFilter &&
        entries.length >= TimelineFastScrubber.minPhotoThreshold;
    final stops = scrubberEnabled
        ? _scrubberStopsFor(
            memo,
            screenWidth: screenWidth,
            gridColumns: gridColumns,
            textScale: textScale,
          )
        : const <TimelineScrubberStop>[];

    final ScrollPhysics dayListPhysics = LockableBouncingScrollPhysics(
      lockedListenable: scrollLockListenable,
      secondaryLockedListenable: isSelecting
          ? _dragSelectController.isDraggingListenable
          : null,
      parent: const AlwaysScrollableScrollPhysics(),
    );

    final Widget scrollView = NotificationListener<ScrollNotification>(
      onNotification: (n) => _handleVerticalScrollNotification(n, pageFilter),
      child: CustomScrollView(
        key: PageStorageKey<String>('home_timeline_page_${pageFilter.name}'),
        controller: scrollCtrl,
        scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
        physics: dayListPhysics,
        slivers: <Widget>[
          if (groups.isEmpty)
            _buildEmptyStateSliver(theme, pageFilter, safeBottom)
          else ...<Widget>[
            for (final group in groups) ...<Widget>[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 9),
                  child: _TimelineDateSectionHeader(
                    dateLabel: group.dateLabel,
                    count: group.entries.length,
                    theme: theme,
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid(
                  delegate: SliverChildBuilderDelegate(
                    (context, idx) {
                      final entry = group.entries[idx];
                      final cKey = widget.compositeKeyFor(entry);
                      final fullIdx = indexMap[cKey] ?? 0;
                      final selected = selectedCompositeKeys.contains(cKey);
                      // V10.0 共享标准网格离散解码桶：2列 / 3列 / 4列 100% 命中同一缓存键零重解码闪烁
                      final provider = PhotoImageProviders.sharedGridTile(
                        entry.photo.assetPath,
                        logicalScreenWidth: screenWidth,
                        devicePixelRatio: dpr,
                        isAnimated: entry.photo.isAnimatedImage,
                        sha256: entry.photo.sha256,
                      );

                      final photoCard = Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          GalleryPhotoCard(
                            photo: entry.photo,
                            provider: provider,
                            theme: theme,
                            lightweight: true,
                            imageAlignment: entry.photo.smartAlignment,
                            sourceKey: _keyForPhoto(
                              pageFilter,
                              entry.photo.id,
                            ),
                            hiddenPhotoIdListenable: widget.hiddenSourcePhotoId,
                            borderRadius: gridColumns == 4
                                ? 8
                                : (gridColumns == 2 ? 10 : 11),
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
                                if (widget.onOpenPhotoWithRect != null) {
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
                                    if (_pinchController.isScrollLocked) return;
                                    V3HapticsBridge.trigger('light_tap');
                                    widget.onStartSelectEntry(cKey);
                                  },
                          ),
                          if (gridColumns <= 3 && !isSelecting)
                            Positioned(
                              right: 6,
                              bottom: 6,
                              child: ValueListenableBuilder(
                                valueListenable: widget.interactionStore
                                    .photoInteractionListenableFor(
                                      entry.photo.id,
                                    ),
                                builder: (context, _, _) {
                                  final totalHearts =
                                      entry.photo.initialHearts +
                                      widget.interactionStore.extraHeartsFor(
                                        entry.photo.id,
                                      );
                                  final hasVoice = widget.interactionStore
                                      .hasVoiceNote(entry.photo.id);
                                  final hasWhisper = widget.interactionStore
                                      .whispersFor(entry.photo)
                                      .isNotEmpty;
                                  if (!hasWhisper &&
                                      !hasVoice &&
                                      totalHearts < 2) {
                                    return const SizedBox.shrink();
                                  }
                                  return IgnorePointer(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                        color: AppTheme.warmScrimDark
                                            .withValues(alpha: 0.56),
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
                                          if (hasVoice &&
                                              (hasWhisper || totalHearts >= 2))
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

                      Widget tileWidget;
                      if (gridColumns == 2) {
                        final captionText =
                            entry.photo.caption.trim().isNotEmpty
                            ? entry.photo.caption.trim()
                            : entry.photo.location;
                        tileWidget = Container(
                          padding: const EdgeInsets.fromLTRB(5, 5, 5, 6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.paperFrameBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.7,
                            ),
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
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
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
                    },
                    childCount: group.entries.length,
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: gridColumns,
                    crossAxisSpacing: gridColumns == 4 ? 5 : 8,
                    mainAxisSpacing: gridColumns == 4 ? 5 : 8,
                    childAspectRatio: gridColumns == 2 ? 0.84 : 1.0,
                  ),
                ),
              ),
            ],
            SliverToBoxAdapter(child: SizedBox(height: safeBottom + 104)),
          ],
        ],
      ),
    );

    return Stack(
      children: <Widget>[
        if (pageFilter == widget.timelineFilter)
          GridDragSelectRegion(
            controller: _dragSelectController,
            enabled: isSelecting,
            scrollController: scrollCtrl,
            orderedItemKeys: memo.orderedKeys,
            isSelected: (key) => selectedCompositeKeys.contains(key),
            onApplySelection: _applyDragSelection,
            child: scrollView,
          )
        else
          scrollView,
        if (scrubberEnabled)
          TimelineFastScrubber(
            theme: theme,
            scrollController: scrollCtrl,
            stops: stops,
            totalPhotoCount: entries.length,
            enabled: scrubberEnabled,
            topInset: 8,
            bottomInset: safeBottom + 102,
          ),
      ],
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
  final Map<String, List<TimelineScrubberStop>> stopsCache =
      <String, List<TimelineScrubberStop>>{};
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

/// 顶部 `2列 | 3列 | 4列` 临界阻尼弹簧滑行胶囊选择器（双指缩放期间随连续进度 120Hz 实时跟随滑动）。
class _SlidingColumnsSelector extends StatefulWidget {
  const _SlidingColumnsSelector({
    required this.theme,
    required this.gridColumns,
    required this.pinchProgressListenable,
    this.compact = false,
    required this.onChanged,
  });

  final AdaptivePhotoTheme theme;
  final int gridColumns;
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
  static const List<int> _options = <int>[2, 3, 4];
  static const SpringDescription _spring = SpringDescription(
    mass: 1.0,
    stiffness: 400.0,
    damping: 32.0,
  );

  late final AnimationController _ctrl;

  static double _indexFor(int cols) {
    final idx = _options.indexOf(cols);
    return (idx < 0 ? 1 : idx).toDouble();
  }

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(
      vsync: this,
      value: _indexFor(widget.gridColumns),
    );
  }

  @override
  void didUpdateWidget(covariant _SlidingColumnsSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gridColumns != widget.gridColumns) {
      final target = _indexFor(widget.gridColumns);
      if (AppMotion.reduceMotionOf(context)) {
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
        width: slotWidth * _options.length,
        height: slotHeight,
        child: ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[
            _ctrl,
            widget.pinchProgressListenable,
          ]),
          builder: (context, _) {
            final pinch = widget.pinchProgressListenable.value;
            final bool followPinch =
                pinch.isInteracting && pinch.continuousIndex <= 2.35;
            final double rawPos = followPinch
                ? pinch.continuousIndex
                : _ctrl.value;
            final double pos = rawPos.clamp(-0.08, (_options.length - 1) + 0.08);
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
                    for (int i = 0; i < _options.length; i++)
                      Semantics(
                        button: true,
                        selected: widget.gridColumns == _options[i],
                        label: '切换为${_options[i]}列网格',
                        child: GestureDetector(
                          key: Key('timeline_grid_columns_${_options[i]}'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            final cols = _options[i];
                            V3HapticsBridge.trigger('light_tap');
                            widget.onChanged(cols);
                          },
                          child: SizedBox(
                            width: slotWidth,
                            height: slotHeight,
                            child: Center(
                              child: Text(
                                '${_options[i]}列',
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
  });

  final String dateLabel;
  final int count;
  final AdaptivePhotoTheme theme;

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
          child: Row(
            children: <Widget>[
              Flexible(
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
          ),
        ),
      ],
    );
  }
}
