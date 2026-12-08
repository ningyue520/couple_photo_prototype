import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/love_bucket_list_catalog.dart';
import '../../data/offline_geo_catalog.dart';
import '../../models/time_capsule_model.dart';
import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../services/rituals_store.dart';
import '../../services/sync/couple_space_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../utils/lunar_calendar.dart';
import '../../widgets/app_responsive_stage.dart';
import '../../widgets/elastic_photo_accordion.dart';
import '../../widgets/gallery_modal_sheet.dart';
import '../../widgets/gallery_page_route.dart';
import '../../widgets/lazy_layout_helpers.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';
import '../couple_activity_feed_page.dart';

/// V8.0-M2 「拾光」Tab（方案 B 轻相纸微格美学 × 方案 C 默认可折叠周/月双态）：
/// - 顶部主区：「恋爱手账日历」默认以 7 天周日历条轻量呈现，首屏一屏全览周历 + 当日胶片横带 +
///   2×2 四宫格 + 桌面小组件入口；点月标题或微拉手经 `AnimatedSize` 丝滑展开/收起完整月视图；
/// - 轻相纸微格：统一 10dp 圆角微底槽、有照格铺满微缩图 + 底部极轻暗渐变托白字、多图右上角
///   仅点缀 4.5dp 迷你温润白点（零厚重黑底药丸）、选中态外扩 1.5px 留白双环、纪念日极细 1px 环；
/// - 中部：2×2 极净纯色四宫格轻卡（恋爱 100 件小事 / 足迹与年度画报 / 时光胶囊信 / 拾光放映室）；
/// - 底部极简入口条：「桌面杂志小组件」。
class HomeMomentsTab extends StatefulWidget {
  const HomeMomentsTab({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    required this.safeBottom,
    required this.onOpenPhotoEntries,
    required this.onPlayDayEntries,
    required this.onOpenTheaterHub,
    required this.onOpenWidgetStudio,
    required this.onOpenAnniversaries,
    required this.onScrollDelta,
    this.ritualsStore,
    this.onOpenBucketList,
    this.onOpenFootprintAndAnnual,
    this.onOpenTimeCapsules,
    this.onOpenMilestones,
    this.onTapDayCapsule,
    this.initialFocusMonth,
    this.initialCalendarExpanded = false,
    this.scrollToTopSignal,
    this.nowOverride,
    this.coupleFeedSlot,
    this.coupleSpaceStore,
    this.onOpenCoupleActivityFeed,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final double safeBottom;
  final void Function(List<LibraryPhotoEntry> entries, int index)
      onOpenPhotoEntries;
  final void Function(String dateKey, List<LibraryPhotoEntry> entries)
      onPlayDayEntries;
  final ValueChanged<String?> onOpenTheaterHub;
  final VoidCallback onOpenWidgetStudio;
  final VoidCallback onOpenAnniversaries;
  final void Function(double delta, double pixels) onScrollDelta;
  final RitualsStore? ritualsStore;
  final VoidCallback? onOpenBucketList;
  final VoidCallback? onOpenFootprintAndAnnual;
  final VoidCallback? onOpenTimeCapsules;
  final VoidCallback? onOpenMilestones;
  final ValueChanged<TimeCapsuleEntry>? onTapDayCapsule;
  final DateTime? initialFocusMonth;
  final bool initialCalendarExpanded;

  /// 双击底部 Dock 拾光 Tab 时触发临界阻尼丝滑回顶的递增信号。
  final ValueListenable<int>? scrollToTopSignal;

  /// 可选时钟覆盖（用于单测确定性验证「那年今日」静默回忆卡）。
  final DateTime? nowOverride;

  /// V11.0 预留双人同框动态轻卡槽位（平板横屏落于右栏顶部，其余端优雅顺排）。
  final Widget? coupleFeedSlot;

  /// V11.0 可选双人实时共管仓库（已配对时默认呈现极净同框动态摘要卡；未配对 0 像素）。
  final CoupleSpaceStore? coupleSpaceStore;

  /// R2-P1-APP-01: 优先复用首页壳层完整接线的双人动态页入口（含 CoupleLibraryBridge 与共享回收站回调）。
  final VoidCallback? onOpenCoupleActivityFeed;

  @override
  State<HomeMomentsTab> createState() => _HomeMomentsTabState();
}

class _HomeMomentsTabState extends State<HomeMomentsTab> {
  final ScrollController _scrollController = ScrollController();
  late Listenable _mergedListenable;
  late DateTime _displayMonth;
  late DateTime _selectedDate;
  late bool _calendarExpanded;
  bool _userToggledCalendar = false;
  bool _onlyPhotoDays = false;
  bool _openingCoupleFeed = false;
  bool _openingDayCapsulesSheet = false;
  bool _isCouplePaired = false;

  void _rebuildMergedListenable() {
    // 仅订阅图库与仪式仓库；coupleSpaceStore 下沉至双人动态卡与标题副文局部监听，
    // 彻底避免双人同步高频心跳重建整页拾光。
    _mergedListenable = Listenable.merge(<Listenable>[
      widget.libraryStore,
      ?widget.ritualsStore,
    ]);
  }

  void _onCoupleStorePairedChanged() {
    final bool nextPaired = widget.coupleSpaceStore?.isPaired ?? false;
    if (nextPaired != _isCouplePaired && mounted) {
      setState(() {
        _isCouplePaired = nextPaired;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _rebuildMergedListenable();
    _isCouplePaired = widget.coupleSpaceStore?.isPaired ?? false;
    widget.coupleSpaceStore?.addListener(_onCoupleStorePairedChanged);
    final now = widget.initialFocusMonth ?? widget.nowOverride ?? DateTime.now();
    _displayMonth = DateTime(now.year, now.month, 1);
    _selectedDate = DateTime(now.year, now.month, now.day);
    _calendarExpanded = widget.initialCalendarExpanded;
    widget.scrollToTopSignal?.addListener(_scrollToTopSmoothly);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_userToggledCalendar &&
        !_calendarExpanded &&
        AppWindowSpec.of(context).useLeftNavRail) {
      _calendarExpanded = true;
    }
  }

  @override
  void didUpdateWidget(covariant HomeMomentsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.libraryStore, widget.libraryStore)) {
      _cachedEntriesRef = null;
      _cachedLibraryRevision = -1;
      _cachedEntriesCount = -1;
      _cachedFirstEntry = null;
      _cachedOnThisDayLibRev = -1;
      _cachedOnThisDayDateKey = '';
      _cachedOnThisDayEntries = const <LibraryPhotoEntry>[];
      _cachedAnnivKey = '';
    }
    if (!identical(oldWidget.ritualsStore, widget.ritualsStore)) {
      _cachedBucketStateRef = null;
    }
    if (!identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.ritualsStore, widget.ritualsStore)) {
      _rebuildMergedListenable();
    }
    if (!identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      oldWidget.coupleSpaceStore?.removeListener(_onCoupleStorePairedChanged);
      widget.coupleSpaceStore?.addListener(_onCoupleStorePairedChanged);
      _isCouplePaired = widget.coupleSpaceStore?.isPaired ?? false;
    }
    if (!identical(oldWidget.scrollToTopSignal, widget.scrollToTopSignal)) {
      oldWidget.scrollToTopSignal?.removeListener(_scrollToTopSmoothly);
      widget.scrollToTopSignal?.addListener(_scrollToTopSmoothly);
    }
  }

  @override
  void dispose() {
    widget.coupleSpaceStore?.removeListener(_onCoupleStorePairedChanged);
    widget.scrollToTopSignal?.removeListener(_scrollToTopSmoothly);
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToTopSmoothly() {
    if (!mounted || !_scrollController.hasClients) return;
    if (_scrollController.offset <= 1.0) return;
    if (AppMotion.reduceMotionOf(context)) {
      _scrollController.jumpTo(0.0);
    } else {
      _scrollController.animateTo(
        0.0,
        duration: AppMotion.cardSwap,
        curve: AppMotion.swapCurve,
      );
    }
  }

  static String _formatDateKey(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}.'
        '${date.month.toString().padLeft(2, '0')}.'
        '${date.day.toString().padLeft(2, '0')}';
  }

  static String _formatMonthIssue(DateTime month) {
    return '${month.year.toString().padLeft(4, '0')}.'
        '${month.month.toString().padLeft(2, '0')}';
  }

  static DateTime _clampCalendarDate(DateTime candidate) {
    if (candidate.year < 1900) return DateTime(1900, 1, 1);
    if (candidate.year > 2100) return DateTime(2100, 12, 31);
    return DateTime(candidate.year, candidate.month, candidate.day);
  }

  static final RegExp _dateRegExp = RegExp(
    r'(\d{4})[./-](\d{1,2})[./-](\d{1,2})',
  );

  static DateTime? _parseDateString(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final match = _dateRegExp.firstMatch(clean);
    if (match == null) return null;
    final y = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    final d = int.tryParse(match.group(3)!);
    if (y == null ||
        m == null ||
        d == null ||
        y < 1900 ||
        y > 2100 ||
        m < 1 ||
        m > 12 ||
        d < 1 ||
        d > 31) {
      return null;
    }
    final dt = DateTime(y, m, d);
    if (dt.year != y || dt.month != m || dt.day != d) {
      return null;
    }
    return dt;
  }

  static DateTime? _resolvePhotoDate(LibraryPhotoEntry entry) {
    final fromPhoto = _parseDateString(entry.photo.dateLabel);
    if (fromPhoto != null) return fromPhoto;
    final fromAlbum = _parseDateString(entry.album.date);
    if (fromAlbum != null) return fromAlbum;
    final ms = entry.photo.createdAtMs;
    if (ms > 0 && ms <= 4102444800000) {
      try {
        final dt = DateTime.fromMillisecondsSinceEpoch(ms);
        return DateTime(dt.year, dt.month, dt.day);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Map<String, List<LibraryPhotoEntry>> _indexEntriesByDate(
    List<LibraryPhotoEntry> allEntries,
  ) {
    final map = <String, List<LibraryPhotoEntry>>{};
    for (final entry in allEntries) {
      final dt = _resolvePhotoDate(entry);
      if (dt == null) continue;
      final key = _formatDateKey(dt);
      map.putIfAbsent(key, () => <LibraryPhotoEntry>[]).add(entry);
    }
    return map;
  }

  /// 收集指定月份的公历与农历纪念日（直接消费单一真源 `resolveAnniversariesInMonth`）。
  Map<String, List<String>> _indexAnniversariesForMonth(
    int year,
    int month,
    AlbumLibraryStore store,
  ) {
    final byDay = store.resolveAnniversariesInMonth(year, month);
    if (byDay.isEmpty) return const <String, List<String>>{};
    final result = <String, List<String>>{};
    for (final entry in byDay.entries) {
      final key = _formatDateKey(DateTime(year, month, entry.key));
      final titles = <String>[];
      for (final resolved in entry.value) {
        final label = resolved.cardTitle;
        if (!titles.contains(label)) {
          titles.add(label);
        }
      }
      if (titles.isNotEmpty) {
        result[key] = titles;
      }
    }
    return result;
  }

  List<DateTime> _currentWeekDays() {
    final monday = _selectedDate.subtract(
      Duration(days: _selectedDate.weekday - 1),
    );
    return List<DateTime>.generate(
      7,
      (i) => DateTime(monday.year, monday.month, monday.day + i),
      growable: false,
    );
  }

  void _shiftCalendarStep(int direction) {
    if (_calendarExpanded) {
      _shiftMonth(direction);
    } else {
      _shiftWeek(direction);
    }
  }

  void _shiftWeek(int deltaWeeks) {
    V3HapticsBridge.trigger('light_tap');
    final nextDate = _clampCalendarDate(
      _selectedDate.add(Duration(days: deltaWeeks * 7)),
    );
    setState(() {
      _selectedDate = nextDate;
      _displayMonth = DateTime(nextDate.year, nextDate.month, 1);
    });
  }

  void _shiftMonth(int deltaMonths) {
    V3HapticsBridge.trigger('light_tap');
    final candidate = DateTime(
      _displayMonth.year,
      _displayMonth.month + deltaMonths,
      1,
    );
    final nextMonth = candidate.year < 1900
        ? DateTime(1900, 1, 1)
        : (candidate.year > 2100 ? DateTime(2100, 12, 1) : candidate);
    final maxDay = DateTime(nextMonth.year, nextMonth.month + 1, 0).day;
    setState(() {
      _displayMonth = nextMonth;
      _selectedDate = DateTime(
        nextMonth.year,
        nextMonth.month,
        _selectedDate.day.clamp(1, maxDay),
      );
    });
  }

  void _jumpToDate(DateTime date) {
    V3HapticsBridge.trigger('light_tap');
    final clamped = _clampCalendarDate(date);
    setState(() {
      _displayMonth = DateTime(clamped.year, clamped.month, 1);
      _selectedDate = clamped;
    });
  }

  void _toggleCalendarExpanded() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _userToggledCalendar = true;
      _calendarExpanded = !_calendarExpanded;
      _displayMonth = DateTime(_selectedDate.year, _selectedDate.month, 1);
    });
  }

  List<LibraryPhotoEntry>? _cachedEntriesRef;
  int _cachedLibraryRevision = -1;
  int _cachedEntriesCount = -1;
  LibraryPhotoEntry? _cachedFirstEntry;
  Map<String, List<LibraryPhotoEntry>> _cachedEntriesByDate =
      const <String, List<LibraryPhotoEntry>>{};
  Map<String, ({int dayCount, int frameCount})> _cachedMonthStats =
      const <String, ({int dayCount, int frameCount})>{};
  DateTime? _cachedLatestPhotoDate;
  int _cachedLitCityCount = 0;

  int _cachedOnThisDayLibRev = -1;
  String _cachedOnThisDayDateKey = '';
  List<LibraryPhotoEntry> _cachedOnThisDayEntries = const <LibraryPhotoEntry>[];

  Object? _cachedBucketStateRef;
  int _cachedTotalBucket = LoveBucketCatalog.volume1.length;
  int _cachedDoneBucket = 0;

  void _ensureEntriesMemoized(
    List<LibraryPhotoEntry> allEntries,
    int libraryRevision,
  ) {
    if (identical(allEntries, _cachedEntriesRef)) return;
    if (_cachedLibraryRevision == libraryRevision &&
        _cachedEntriesCount == allEntries.length &&
        (allEntries.isEmpty ||
            identical(allEntries.first, _cachedFirstEntry))) {
      _cachedEntriesRef = allEntries;
      return;
    }
    _cachedEntriesRef = allEntries;
    _cachedLibraryRevision = libraryRevision;
    _cachedEntriesCount = allEntries.length;
    _cachedFirstEntry = allEntries.isEmpty ? null : allEntries.first;
    final Map<String, List<LibraryPhotoEntry>> byDate = _indexEntriesByDate(
      allEntries,
    );
    _cachedEntriesByDate = byDate;
    _cachedLitCityCount = _countLitCities(allEntries);

    // 单遍汇总各月有照天数/照片帧数并记录最新有照日期，避免每次点日历 O(D log D) 排序
    final monthStats = <String, ({int dayCount, int frameCount})>{};
    String? latestKey;
    for (final entry in byDate.entries) {
      final String key = entry.key;
      if (latestKey == null || key.compareTo(latestKey) > 0) {
        latestKey = key;
      }
      if (key.length >= 7) {
        final String monthKey = key.substring(0, 7);
        final prev = monthStats[monthKey];
        monthStats[monthKey] = (
          dayCount: (prev?.dayCount ?? 0) + 1,
          frameCount: (prev?.frameCount ?? 0) + entry.value.length,
        );
      }
    }
    _cachedMonthStats = monthStats;
    _cachedLatestPhotoDate = latestKey == null
        ? null
        : _parseDateString(latestKey);
  }

  List<LibraryPhotoEntry> _resolveOnThisDayMemoized(
    AlbumLibraryStore store,
    DateTime now,
  ) {
    final int libRev = store.libraryRevision;
    final String dayKey = '${now.year}-${now.month}-${now.day}';
    if (libRev == _cachedOnThisDayLibRev &&
        dayKey == _cachedOnThisDayDateKey) {
      return _cachedOnThisDayEntries;
    }
    _cachedOnThisDayLibRev = libRev;
    _cachedOnThisDayDateKey = dayKey;
    _cachedOnThisDayEntries = store.findOnThisDayMemories(now);
    return _cachedOnThisDayEntries;
  }

  ({int total, int done}) _resolveBucketSummaryMemoized(RitualsStore? rituals) {
    final bucketState = rituals?.bucketList;
    if (bucketState == null) {
      return (total: LoveBucketCatalog.volume1.length, done: 0);
    }
    if (identical(bucketState, _cachedBucketStateRef)) {
      return (total: _cachedTotalBucket, done: _cachedDoneBucket);
    }
    final merged = LoveBucketCatalog.mergedItems(bucketState);
    int done = 0;
    for (final item in merged) {
      if (bucketState.isCompleted(item.id)) {
        done += 1;
      }
    }
    _cachedBucketStateRef = bucketState;
    _cachedTotalBucket = merged.length;
    _cachedDoneBucket = done;
    return (total: _cachedTotalBucket, done: _cachedDoneBucket);
  }

  int _countLitCities(List<LibraryPhotoEntry> allEntries) {
    final cities = <String>{};
    for (final entry in allEntries) {
      final geo = OfflineGeoCatalog.resolvePhoto(entry.photo);
      if (geo != null && geo.city.trim().isNotEmpty) {
        cities.add(geo.city.trim());
      }
    }
    return cities.length;
  }

  String _formatCapsuleCardSubtitle(RitualsStore? rituals, DateTime now) {
    if (rituals == null) return '火漆封印寄给未来';
    final due = rituals.dueSealedCapsules(now).length;
    final sealed = rituals.sealedTimeCapsules.length;
    final opened = rituals.openedTimeCapsules.length;
    if (due > 0) {
      return '$due 封到期可启封 · 点击破蜡';
    }
    if (sealed > 0 && opened > 0) {
      return '$sealed 封待启封 · $opened 封珍藏';
    }
    if (sealed > 0) {
      return '$sealed 封火漆待启封';
    }
    if (opened > 0) {
      return '已珍藏 $opened 封时光信';
    }
    return '火漆封印寄给未来';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) => _buildMomentsBody(context),
    );
  }

  String _cachedAnnivKey = '';
  Map<String, List<String>> _cachedVisibleAnniversaries =
      const <String, List<String>>{};

  Map<String, List<String>> _resolveVisibleAnniversaries(
    AlbumLibraryStore store,
    List<DateTime> weekDays,
  ) {
    final annivSig = store.anniversaries
        .map(
          (a) =>
              '${a.id}:${a.date}:${a.repeatYearly}:${a.calendarType}:${a.isLeapMonth}:${a.title}',
        )
        .join('|');
    final weekSig = _calendarExpanded
        ? 'exp'
        : '${weekDays.first.year}-${weekDays.first.month}-${weekDays.first.day}';
    final key = '${_displayMonth.year}-${_displayMonth.month}#$weekSig#$annivSig';
    if (key == _cachedAnnivKey) {
      return _cachedVisibleAnniversaries;
    }
    final result = <String, List<String>>{
      ..._indexAnniversariesForMonth(
        _displayMonth.year,
        _displayMonth.month,
        store,
      ),
    };
    if (!_calendarExpanded) {
      final seenMonths = <String>{
        '${_displayMonth.year}-${_displayMonth.month}',
      };
      for (final d in weekDays) {
        final token = '${d.year}-${d.month}';
        if (seenMonths.add(token)) {
          result.addAll(
            _indexAnniversariesForMonth(d.year, d.month, store),
          );
        }
      }
    }
    _cachedAnnivKey = key;
    _cachedVisibleAnniversaries = result;
    return result;
  }

  Widget _buildMomentsBody(BuildContext context) {
    final theme = widget.theme;
    final store = widget.libraryStore;
    final rituals = widget.ritualsStore;
    final now = widget.nowOverride ?? DateTime.now();
    final windowSpec = AppWindowSpec.of(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isTabletLandscape = windowSpec.useLeftNavRail;
    final bool isTabletPortrait =
        windowSpec.isTabletDevice && !isTabletLandscape;
    final bool isPhoneLandscape = windowSpec.isPhoneLandscape;
    final bool isTabletWide = windowSpec.isTabletDevice;
    final bool isWide = screenWidth >= 520;
    final double hPad = windowSpec.isTabletDevice
        ? windowSpec.horizontalPadding
        : (isPhoneLandscape
              ? 20.0
              : (isWide ? 24.0 : (screenWidth <= 345 ? 16.0 : 20.0)));
    final double maxStageWidth = isTabletPortrait
        ? windowSpec.contentMaxWidth
        : (isPhoneLandscape
              ? 560.0
              : (isTabletWide
                    ? math.min(screenWidth - 48.0, 880.0)
                    : (isWide ? 540.0 : double.infinity)));

    final onThisDayEntries = _resolveOnThisDayMemoized(store, now);

    final allEntries = store.allPhotoEntries();
    _ensureEntriesMemoized(allEntries, store.libraryRevision);
    final entriesByDate = _cachedEntriesByDate;
    final int litCityCount = _cachedLitCityCount;
    final weekDays = _currentWeekDays();

    // 收集当前月（以及周视图跨月时相邻月）的公/农历纪念日（按月与纪念日签名记忆化缓存）
    final visibleAnniversaries = _resolveVisibleAnniversaries(store, weekDays);

    final selectedKey = _formatDateKey(_selectedDate);
    final selectedDayEntries =
        entriesByDate[selectedKey] ?? const <LibraryPhotoEntry>[];
    final selectedDayAnniversaries =
        visibleAnniversaries[selectedKey] ?? const <String>[];
    final selectedDayCapsules =
        rituals?.capsulesOnDateKey(selectedKey) ?? const <TimeCapsuleEntry>[];

    // 当月与当周照片统计（当月直接 O(1) 命中记忆化统计表）
    final monthKey = _formatMonthIssue(_displayMonth);
    final monthStat = _cachedMonthStats[monthKey];
    final int monthPhotoDayCount = monthStat?.dayCount ?? 0;
    final int monthPhotoFrameCount = monthStat?.frameCount ?? 0;
    int weekPhotoDayCount = 0;
    for (final d in weekDays) {
      if ((entriesByDate[_formatDateKey(d)] ?? const <LibraryPhotoEntry>[])
          .isNotEmpty) {
        weekPhotoDayCount += 1;
      }
    }

    final DateTime? latestPhotoDate = _cachedLatestPhotoDate;

    Widget constrainStage(Widget child, {Key? stageKey}) {
      if (!isWide && !isPhoneLandscape) return child;
      return Center(
        child: ConstrainedBox(
          key: stageKey,
          constraints: BoxConstraints(maxWidth: maxStageWidth),
          child: child,
        ),
      );
    }

    final bucketSummary = _resolveBucketSummaryMemoized(rituals);
    final int totalBucket = bucketSummary.total;
    final int doneBucket = bucketSummary.done;

    final Widget bucketTile = _MomentsFeatureTile(
      tileKey: const Key('moments_card_bucket_list'),
      icon: Icons.checklist_rounded,
      title: '恋爱 100 件小事',
      subtitle: '已点亮 $doneBucket / $totalBucket · 成就墙',
      theme: theme,
      isPreview: false,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        widget.onOpenBucketList?.call();
      },
    );
    final Widget footprintTile = _MomentsFeatureTile(
      tileKey: const Key('moments_card_footprint'),
      icon: Icons.map_outlined,
      title: '足迹与年度画报',
      subtitle: litCityCount > 0
          ? '已点亮 $litCityCount 城 · 年度画报'
          : '已点亮 0 城 · 离线地图',
      theme: theme,
      isPreview: false,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        widget.onOpenFootprintAndAnnual?.call();
      },
    );
    final Widget capsuleTile = _MomentsFeatureTile(
      tileKey: const Key('moments_card_capsule'),
      icon: Icons.mail_outline_rounded,
      title: '时光胶囊信',
      subtitle: _formatCapsuleCardSubtitle(rituals, now),
      theme: theme,
      isPreview: false,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        widget.onOpenTimeCapsules?.call();
      },
    );
    final Widget theaterTile = _MomentsFeatureTile(
      tileKey: const Key('moments_card_theater'),
      icon: Icons.play_circle_outline_rounded,
      title: '拾光放映室',
      subtitle: store.albums.isEmpty
          ? '配乐重温每一段回忆'
          : '${store.albums.length} 本影集 · 配乐重温',
      theme: theme,
      isPreview: false,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        widget.onOpenTheaterHub(
          selectedDayEntries.isNotEmpty ? selectedKey : null,
        );
      },
    );
    final Widget milestonesSquareTile = _MomentsFeatureTile(
      tileKey: const Key('moments_milestones_entry'),
      icon: Icons.timeline_rounded,
      title: '我们的里程碑',
      subtitle: '时光纵轴 · 自动收录重要时刻',
      theme: theme,
      isPreview: false,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        widget.onOpenMilestones?.call();
      },
    );
    final Widget widgetStudioSquareTile = _MomentsFeatureTile(
      tileKey: const Key('moments_widget_studio_entry'),
      icon: Icons.widgets_outlined,
      title: '桌面杂志小组件',
      subtitle: '纯色皮肤预览与一键添桌',
      theme: theme,
      isPreview: false,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        widget.onOpenWidgetStudio();
      },
    );

    Widget buildSixEntryGrid({required int columns}) {
      final List<Widget> tiles = <Widget>[
        bucketTile,
        footprintTile,
        capsuleTile,
        theaterTile,
        milestonesSquareTile,
        widgetStudioSquareTile,
      ];
      final double clampedTextScale = MediaQuery.textScalerOf(
        context,
      ).scale(1.0).clamp(1.0, 1.2);
      final double tileHeight = 108.0 + (clampedTextScale - 1.0) * 44.0;
      final List<Widget> rows = <Widget>[];
      for (int i = 0; i < tiles.length; i += columns) {
        final List<Widget> rowChildren = <Widget>[];
        for (int c = 0; c < columns; c++) {
          if (c > 0) rowChildren.add(const SizedBox(width: 10));
          final int idx = i + c;
          rowChildren.add(
            Expanded(
              child: idx < tiles.length
                  ? RepaintBoundary(child: tiles[idx])
                  : const SizedBox.shrink(),
            ),
          );
        }
        if (rows.isNotEmpty) rows.add(const SizedBox(height: 10));
        rows.add(
          SizedBox(
            height: tileHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: rowChildren,
            ),
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      );
    }

    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;

    String resolveMomentsOwnerLabel(bool isPaired) {
      if (isPaired && coupleStore != null) {
        final me = coupleStore.space.me?.displayName.trim() ?? '';
        final partner = coupleStore.space.partner?.displayName.trim() ?? '';
        if (me.isNotEmpty && partner.isNotEmpty) {
          return '$me & $partner';
        }
        return store.coupleLabel;
      }
      final raw = store.coupleLabel.trim();
      if (raw.isEmpty || raw == '我 & 你' || raw == '小满 & 阿泽') {
        return '我的时光手账';
      }
      for (final sep in const <String>['&', '＆', '♡', '♥', '·', '•']) {
        final idx = raw.indexOf(sep);
        if (idx > 0) {
          final left = raw.substring(0, idx).trim();
          return (left.isEmpty || left == '我') ? '我的时光手账' : '$left 的时光手账';
        }
      }
      return raw == '我' ? '我的时光手账' : raw;
    }

    Widget buildCoupleAwareWidget(Widget Function(bool isPaired) builder) {
      if (coupleStore == null) return builder(false);
      return AnimatedBuilder(
        animation: coupleStore,
        builder: (context, _) => builder(coupleStore.isPaired),
      );
    }

    Widget buildTabletCountdownStrip({required double rightPaneWidth}) {
      final sealed = rituals?.sealedTimeCapsules ?? const <TimeCapsuleEntry>[];
      final int readyCapsules = sealed.where((c) => c.isDueAt(now)).length;
      final int sealedCapsules = sealed.length - readyCapsules;
      final int totalFrames = allEntries.length;
      final bool useTwoByTwoMetrics = rightPaneWidth < 430.0;
      return OpticalSurfaceCard(
        key: const Key('moments_tablet_countdown_card'),
        theme: theme,
        borderRadius: theme.cardRadius,
        color: theme.cardSurfaceBg,
        compact: true,
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      buildCoupleAwareWidget(
                        (isCouplePaired) => Text(
                          store.togetherDays != null
                              ? (isCouplePaired
                                    ? '并肩相伴第 ${store.togetherDays} 天'
                                    : '记录时光第 ${store.togetherDays} 天')
                              : '光影手账总览',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.titleStyle(
                            color: theme.textPrimary,
                            fontSize: 18,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        readyCapsules > 0
                            ? '$readyCapsules 封时光胶囊已到期可启封 · 共 ${store.anniversaries.length} 个纪念日'
                            : sealedCapsules > 0
                                ? '$sealedCapsules 封胶囊静待启封 · 把温柔按日收藏'
                                : (monthPhotoDayCount > 0
                                      ? '本月已点亮 $monthPhotoDayCount 个光影瞬间 · 累计 $totalFrames 帧'
                                      : '在左侧月历轻点任意一天，或记录一个值得记住的纪念日'),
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
                if (latestPhotoDate != null &&
                    selectedDayEntries.isEmpty) ...<Widget>[
                  const SizedBox(width: 10),
                  SpringPressable(
                    onTap: () => _jumpToDate(latestPhotoDate),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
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
                      child: Text(
                        '最近有照',
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            if (useTwoByTwoMetrics)
              Column(
                key: const Key('moments_tablet_metrics_2x2'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Expanded(
                          child: _TabletMomentsMetricChip(
                            theme: theme,
                            label: '本月瞬间',
                            value: '$monthPhotoFrameCount 帧',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _TabletMomentsMetricChip(
                            theme: theme,
                            label: '纪念日',
                            value: '${store.anniversaries.length} 个',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Expanded(
                          child: _TabletMomentsMetricChip(
                            theme: theme,
                            label: '百事志',
                            value: '$doneBucket / $totalBucket',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _TabletMomentsMetricChip(
                            theme: theme,
                            label: '点亮城市',
                            value: '$litCityCount 城',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            else
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      child: _TabletMomentsMetricChip(
                        theme: theme,
                        label: '本月瞬间',
                        value: '$monthPhotoFrameCount 帧',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _TabletMomentsMetricChip(
                        theme: theme,
                        label: '纪念日',
                        value: '${store.anniversaries.length} 个',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _TabletMomentsMetricChip(
                        theme: theme,
                        label: '百事志',
                        value: '$doneBucket / $totalBucket',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _TabletMomentsMetricChip(
                        theme: theme,
                        label: '点亮城市',
                        value: '$litCityCount 城',
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    }

    final Widget headerRow = Padding(
      padding: EdgeInsets.fromLTRB(
        hPad,
        isTabletLandscape ? 12 : 10,
        hPad,
        10,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          Expanded(
            child: Semantics(
              header: true,
              button: true,
              label: '拾光，轻点返回顶部',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  _scrollToTopSmoothly();
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '拾光',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.titleStyle(
                        color: theme.textPrimary,
                        fontSize: 24,
                        letterSpacing: theme.pack.titleLetterSpacing * 0.8,
                      ),
                    ),
                    const SizedBox(height: 2),
                    buildCoupleAwareWidget((isCouplePaired) {
                      final String ownerLabel = resolveMomentsOwnerLabel(
                        isCouplePaired,
                      );
                      return Text(
                        store.togetherDays != null
                            ? '$ownerLabel · ${isCouplePaired ? "相伴" : "记录"}第 ${store.togetherDays} 天'
                            : '$ownerLabel · 把温柔按日收藏',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 12,
                        ).copyWith(
                          fontFeatures: ThemeTypography.tabularFigures,
                        ),
                      );
                    }),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            label: '管理纪念日',
            child: SpringPressable(
              key: const Key('moments_anniversary_shortcut_btn'),
              onTap: widget.onOpenAnniversaries,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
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
                      Icons.cake_outlined,
                      size: 14,
                      color: theme.accent,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '纪念日',
                      style: ThemeTypography.metaStyle(
                        color: theme.textPrimary,
                        fontSize: 11.8,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );

    Widget? buildLocalizedCoupleFeedSlot({
      EdgeInsetsGeometry padding = EdgeInsets.zero,
    }) {
      if (widget.coupleFeedSlot != null) {
        return Padding(padding: padding, child: widget.coupleFeedSlot);
      }
      if (coupleStore == null || !_isCouplePaired) return null;
      return AnimatedBuilder(
        animation: coupleStore,
        builder: (context, _) {
          if (!coupleStore.isPaired) return const SizedBox.shrink();
          return Padding(
            padding: padding,
            child: _buildCoupleFeedSummaryCard(
              context: context,
              store: coupleStore,
              theme: theme,
            ),
          );
        },
      );
    }

    if (isTabletLandscape) {
      final Widget? tabletCoupleFeedSlot = buildLocalizedCoupleFeedSlot(
        padding: const EdgeInsets.only(bottom: 12),
      );
      // 平板横屏右侧固定 2 列舒展大卡（3 行饱满填充，彻底消除下半屏大片死白）。
      const int rightColumns = 2;

      return NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.vertical &&
              notification.scrollDelta != null) {
            widget.onScrollDelta(
              notification.scrollDelta!,
              notification.metrics.pixels,
            );
          }
          return false;
        },
        child: SafeArea(
          bottom: false,
          left: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double paneTotalW =
                  constraints.hasBoundedWidth && constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : math.max(560.0, screenWidth - windowSpec.navRailWidth);
              final double availableW = math.max(
                320.0,
                paneTotalW - hPad * 2 - 22.0,
              );
              final double leftPaneWidth = availableW * 0.45;
              final double rightPaneWidth = availableW * 0.55;
              return KeyedSubtree(
                key: const Key('home_moments_tab'),
                child: CustomScrollView(
                  key: const PageStorageKey<String>('home_moments_scroll'),
                  controller: _scrollController,
                  scrollCacheExtent: windowSpec.scrollCacheExtentSpec,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  slivers: <Widget>[
                    buildResponsiveStageSliver(
                      spec: windowSpec,
                      horizontalPadding: 0.0,
                      child: headerRow,
                    ),
                    buildResponsiveStageSliver(
                      spec: windowSpec,
                      horizontalPadding: hPad,
                      topPadding: 2.0,
                      child: Row(
                        key: const Key('moments_tablet_landscape_split'),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(
                            flex: 45,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                _buildJournalCalendarCard(
                                  context: context,
                                  theme: theme,
                                  now: now,
                                  screenWidth: leftPaneWidth,
                                  dpr: dpr,
                                  weekDays: weekDays,
                                  entriesByDate: entriesByDate,
                                  visibleAnniversaries: visibleAnniversaries,
                                  selectedKey: selectedKey,
                                  selectedDayEntries: selectedDayEntries,
                                  selectedDayAnniversaries:
                                      selectedDayAnniversaries,
                                  selectedDayCapsules: selectedDayCapsules,
                                  monthPhotoDayCount: monthPhotoDayCount,
                                  monthPhotoFrameCount: monthPhotoFrameCount,
                                  weekPhotoDayCount: weekPhotoDayCount,
                                  latestPhotoDate: latestPhotoDate,
                                ),
                                if (!_calendarExpanded) ...<Widget>[
                                  const SizedBox(height: 12),
                                  _buildTabletCollapsedHighlightsCard(
                                    context: context,
                                    theme: theme,
                                    allEntries: allEntries,
                                    selectedDayEntries: selectedDayEntries,
                                    leftPaneWidth: leftPaneWidth,
                                    dpr: dpr,
                                    latestPhotoDate: latestPhotoDate,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 22),
                          Expanded(
                            flex: 55,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                buildTabletCountdownStrip(
                                  rightPaneWidth: rightPaneWidth,
                                ),
                                const SizedBox(height: 12),
                                ?tabletCoupleFeedSlot,
                                if (onThisDayEntries.isNotEmpty) ...<Widget>[
                                  _buildOnThisDayQuietCard(
                                    context: context,
                                    theme: theme,
                                    entries: onThisDayEntries,
                                    now: now,
                                    screenWidth: rightPaneWidth,
                                    dpr: dpr,
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                buildSixEntryGrid(columns: rightColumns),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: SizedBox(height: widget.safeBottom + 44),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
    }

    final Widget? portraitCoupleFeedSlot = buildLocalizedCoupleFeedSlot(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
    );

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.vertical &&
            notification.scrollDelta != null) {
          widget.onScrollDelta(
            notification.scrollDelta!,
            notification.metrics.pixels,
          );
        }
        return false;
      },
      child: SafeArea(
        bottom: false,
        child: KeyedSubtree(
          key: const Key('home_moments_tab'),
          child: CustomScrollView(
            key: const PageStorageKey<String>('home_moments_scroll'),
            controller: _scrollController,
          scrollCacheExtent: windowSpec.scrollCacheExtentSpec,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: <Widget>[
            // 极净杂志顶栏（轻点标题丝滑回顶）
            SliverToBoxAdapter(
              child: constrainStage(
                headerRow,
                stageKey: isTabletPortrait
                    ? const Key('moments_tablet_portrait_stage')
                    : null,
              ),
            ),

            // V11.0 双人同框动态预留卡槽（未配对不占一像素，局部订阅 coupleSpaceStore）
            if (portraitCoupleFeedSlot != null)
              SliverToBoxAdapter(
                child: constrainStage(portraitCoupleFeedSlot),
              ),

            // 0. V10.0 「那年今日」零打扰静默回忆卡（仅当存在往年同日照片时温润呈现，严格零红点）
            if (onThisDayEntries.isNotEmpty)
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
                    child: _buildOnThisDayQuietCard(
                      context: context,
                      theme: theme,
                      entries: onThisDayEntries,
                      now: now,
                      screenWidth: isTabletPortrait
                          ? windowSpec.contentMaxWidth
                          : (isPhoneLandscape ? 560.0 : screenWidth),
                      dpr: dpr,
                    ),
                  ),
                ),
              ),

            // 1. 顶部主区：方案 B 轻相纸微格 × 方案 C 默认周日历可展开月历 + 当日胶片横带
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
                  child: _buildJournalCalendarCard(
                    context: context,
                    theme: theme,
                    now: now,
                    screenWidth: isTabletPortrait
                        ? windowSpec.contentMaxWidth
                        : (isPhoneLandscape ? 560.0 : screenWidth),
                    dpr: dpr,
                    weekDays: weekDays,
                    entriesByDate: entriesByDate,
                    visibleAnniversaries: visibleAnniversaries,
                    selectedKey: selectedKey,
                    selectedDayEntries: selectedDayEntries,
                    selectedDayAnniversaries: selectedDayAnniversaries,
                    selectedDayCapsules: selectedDayCapsules,
                    monthPhotoDayCount: monthPhotoDayCount,
                    monthPhotoFrameCount: monthPhotoFrameCount,
                    weekPhotoDayCount: weekPhotoDayCount,
                    latestPhotoDate: latestPhotoDate,
                  ),
                ),
              ),
            ),

            if (isTabletPortrait)
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    key: const Key('moments_tablet_portrait_grid'),
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 0),
                    child: buildSixEntryGrid(columns: 3),
                  ),
                ),
              )
            else ...<Widget>[
              // 2. 中部：2×2 极净纯色四宫格轻卡（补齐 IntrinsicHeight + stretch 保证同行卡片严格等高）
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
                    child: Column(
                      children: <Widget>[
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Expanded(child: bucketTile),
                              const SizedBox(width: 10),
                              Expanded(child: footprintTile),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Expanded(child: capsuleTile),
                              const SizedBox(width: 10),
                              Expanded(child: theaterTile),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // 3. 底部极简入口区：我们的里程碑 + 桌面杂志小组件（零红点、零数字徽章）
              SliverToBoxAdapter(
                child: constrainStage(
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 0),
                    child: Builder(
                      builder: (context) {
                        final milestonesTile = Semantics(
                          button: true,
                          label: '我们的里程碑，时光纵轴，自动收录重要时刻',
                          child: SpringPressable(
                            key: const Key('moments_milestones_entry'),
                            onTap: () {
                              V3HapticsBridge.trigger('light_tap');
                              widget.onOpenMilestones?.call();
                            },
                            borderRadius: theme.cardRadius - 4,
                            pressedScale: 0.985,
                            rippleColor: theme.accent,
                            child: OpticalSurfaceCard(
                              theme: theme,
                              borderRadius: theme.cardRadius - 4,
                              color: theme.cardSurfaceBg,
                              compact: true,
                              padding: const EdgeInsets.fromLTRB(
                                14,
                                12,
                                12,
                                12,
                              ),
                              child: Row(
                                children: <Widget>[
                                  Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: theme.accent.withValues(
                                        alpha: theme.isLight ? 0.12 : 0.22,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.timeline_rounded,
                                      size: 18,
                                      color: theme.accent,
                                    ),
                                  ),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Text(
                                          '我们的里程碑',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.bodyStyle(
                                            color: theme.textPrimary,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 1.5),
                                        Text(
                                          '时光纵轴 · 自动收录重要时刻',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.metaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 11.4,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 19,
                                    color: theme.textSecondary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                        final widgetStudioTile = Semantics(
                          button: true,
                          label: '桌面杂志小组件，纯色皮肤预览与一键添桌',
                          child: SpringPressable(
                            key: const Key('moments_widget_studio_entry'),
                            onTap: () {
                              V3HapticsBridge.trigger('light_tap');
                              widget.onOpenWidgetStudio();
                            },
                            borderRadius: theme.cardRadius - 4,
                            pressedScale: 0.985,
                            rippleColor: theme.accent,
                            child: OpticalSurfaceCard(
                              theme: theme,
                              borderRadius: theme.cardRadius - 4,
                              color: theme.cardSurfaceBg,
                              compact: true,
                              padding: const EdgeInsets.fromLTRB(
                                14,
                                12,
                                12,
                                12,
                              ),
                              child: Row(
                                children: <Widget>[
                                  Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: theme.accent.withValues(
                                        alpha: theme.isLight ? 0.12 : 0.22,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.widgets_outlined,
                                      size: 18,
                                      color: theme.accent,
                                    ),
                                  ),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Text(
                                          '桌面杂志小组件',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.bodyStyle(
                                            color: theme.textPrimary,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 1.5),
                                        Text(
                                          '2×2 / 4×2 / 4×4 纯色皮肤预览与一键添桌',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.metaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 11.4,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 19,
                                    color: theme.textSecondary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                        if (isTabletWide) {
                          return Row(
                            children: <Widget>[
                              Expanded(child: milestonesTile),
                              const SizedBox(width: 12),
                              Expanded(child: widgetStudioTile),
                            ],
                          );
                        }
                        return Column(
                          children: <Widget>[
                            milestonesTile,
                            const SizedBox(height: 10),
                            widgetStudioTile,
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ],

            SliverToBoxAdapter(
              child: SizedBox(height: widget.safeBottom + 108),
            ),
          ],
          ),
        ),
      ),
    );
  }

  /// 平板横屏左栏折叠月历为周历时，下方自动补呈轻精选画册卡，消除 550dp 空洞。
  Widget _buildTabletCollapsedHighlightsCard({
    required BuildContext context,
    required AdaptivePhotoTheme theme,
    required List<LibraryPhotoEntry> allEntries,
    required List<LibraryPhotoEntry> selectedDayEntries,
    required double leftPaneWidth,
    required double dpr,
    required DateTime? latestPhotoDate,
  }) {
    final List<LibraryPhotoEntry> sourceEntries =
        selectedDayEntries.length >= 3
            ? selectedDayEntries
            : allEntries;
    final List<LibraryPhotoEntry> highlights = sourceEntries
        .take(6)
        .toList(growable: false);
    final String heading = selectedDayEntries.length >= 3
        ? '当日光影精选'
        : '近期光影精选';

    return OpticalSurfaceCard(
      key: const Key('moments_tablet_collapsed_highlights_card'),
      theme: theme,
      borderRadius: theme.cardRadius,
      color: theme.cardSurfaceBg,
      compact: true,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  heading,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SpringPressable(
                onTap: _toggleCalendarExpanded,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    '展开月历',
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (highlights.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Text(
                latestPhotoDate != null
                    ? '周历模式下可随时展开完整月历，回顾每一天珍藏'
                    : '导入第一组照片后，这里会自动呈现精选瞬间',
                textAlign: TextAlign.center,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 12.0,
                ),
              ),
            )
          else
            Column(
              children: <Widget>[
                for (int row = 0; row < (highlights.length + 2) ~/ 3; row++) ...<Widget>[
                  if (row > 0) const SizedBox(height: 6),
                  Row(
                    children: <Widget>[
                      for (int col = 0; col < 3; col++) ...<Widget>[
                        if (col > 0) const SizedBox(width: 6),
                        Expanded(
                          child: () {
                            final int idx = row * 3 + col;
                            if (idx >= highlights.length) {
                              return const SizedBox.shrink();
                            }
                            final entry = highlights[idx];
                            return GestureDetector(
                              onTap: () {
                                V3HapticsBridge.trigger('light_tap');
                                widget.onOpenPhotoEntries(sourceEntries, idx);
                              },
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: AspectRatio(
                                  aspectRatio: 1.0,
                                  child: Image(
                                    image: PhotoImageProviders.stillForTier(
                                      entry.photo.assetPath,
                                      tier: PhotoDecodeTier.microGrid,
                                      logicalScreenWidth: leftPaneWidth / 3,
                                      devicePixelRatio: dpr,
                                      isAnimated: entry.photo.isAnimatedImage,
                                      sha256: entry.photo.sha256,
                                    ),
                                    fit: BoxFit.cover,
                                    alignment: entry.photo.smartAlignment,
                                    gaplessPlayback: true,
                                    errorBuilder: (_, _, _) => ColoredBox(
                                      color: theme.surfaceSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }(),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  LibraryPhotoEntry? _findCouplePhotoEntry(
    CoupleSpaceStore store,
    String photoId,
  ) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return null;
    final canonicalId = store.mergeEngine.resolveCanonicalPhotoId(cleanId);
    for (final entry in widget.libraryStore.allPhotoEntries()) {
      final entryCanonical = store.mergeEngine.resolveCanonicalPhotoId(
        entry.photo.id,
      );
      if (entry.photo.id == cleanId ||
          entry.photo.id == canonicalId ||
          entryCanonical == canonicalId) {
        return entry;
      }
    }
    return null;
  }

  Widget _buildCoupleFeedThumbnail(
    BuildContext context,
    CoupleSpaceStore store,
    String photoId,
    AdaptivePhotoTheme theme,
  ) {
    final entry = _findCouplePhotoEntry(store, photoId);
    if (entry == null) {
      return ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.photo_outlined,
            size: 18,
            color: theme.textSecondary.withValues(alpha: 0.72),
          ),
        ),
      );
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Image(
      image: PhotoImageProviders.stillForTier(
        entry.photo.assetPath,
        tier: PhotoDecodeTier.microGrid,
        logicalScreenWidth: 84.0,
        devicePixelRatio: dpr,
        isAnimated: entry.photo.isAnimatedImage,
        sha256: entry.photo.sha256,
      ),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            size: 18,
            color: theme.textSecondary.withValues(alpha: 0.72),
          ),
        ),
      ),
    );
  }

  void _openCoupleFeedPhoto(CoupleSpaceStore store, String photoId) {
    final entry = _findCouplePhotoEntry(store, photoId);
    if (entry == null) return;
    final album =
        widget.libraryStore.albumById(entry.album.albumId) ?? entry.album;
    final albumEntries = album.photos
        .map((photo) => LibraryPhotoEntry(album: album, photo: photo))
        .toList(growable: false);
    if (albumEntries.isEmpty) return;
    final idx = albumEntries.indexWhere((e) => e.photo.id == entry.photo.id);
    widget.onOpenPhotoEntries(albumEntries, idx >= 0 ? idx : 0);
  }

  Future<void> _openCoupleActivityFeedPage(
    CoupleSpaceStore store,
    AdaptivePhotoTheme theme,
  ) async {
    if (!mounted || _openingCoupleFeed) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _openingCoupleFeed = true;
    V3HapticsBridge.trigger('light_tap');
    try {
      if (widget.onOpenCoupleActivityFeed != null) {
        widget.onOpenCoupleActivityFeed!();
        return;
      }
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => CoupleActivityFeedPage(
            store: store,
            theme: theme,
            photoThumbnailBuilder: (ctx, photoId) =>
                _buildCoupleFeedThumbnail(ctx, store, photoId, theme),
            onOpenPhoto: (photoId) => _openCoupleFeedPhoto(store, photoId),
          ),
        ),
      );
    } finally {
      _openingCoupleFeed = false;
    }
  }

  Widget _buildCoupleFeedSummaryCard({
    required BuildContext context,
    required CoupleSpaceStore store,
    required AdaptivePhotoTheme theme,
  }) {
    final activities = store.aggregatedActivities;
    final latest = activities.isNotEmpty ? activities.first : null;
    final partnerName = store.space.partner?.displayName.trim();
    final String heading = (partnerName != null && partnerName.isNotEmpty)
        ? '与 $partnerName 的同框动态'
        : '双人同框动态';
    final String summary = latest != null
        ? latest.summaryText
        : '空间已同步 · 点此查看共同回忆与 30 天安全回收站';
    return Semantics(
      button: true,
      label: '$heading，$summary',
      child: SpringPressable(
        key: const Key('moments_couple_feed_summary_card'),
        onTap: () => _openCoupleActivityFeedPage(store, theme),
        borderRadius: theme.cardRadius,
        rippleColor: theme.accent,
        child: OpticalSurfaceCard(
          theme: theme,
          borderRadius: theme.cardRadius,
          color: theme.cardSurfaceBg,
          compact: true,
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accentSoft,
                ),
                child: Icon(
                  Icons.auto_awesome_outlined,
                  size: 17,
                  color: theme.accent,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      heading,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: theme.textPrimary,
                        fontSize: 13.8,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.6,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: theme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOnThisDayQuietCard({
    required BuildContext context,
    required AdaptivePhotoTheme theme,
    required List<LibraryPhotoEntry> entries,
    required DateTime now,
    required double screenWidth,
    required double dpr,
  }) {
    final previews = entries.take(3).toList(growable: false);
    final years = <int>{};
    for (final entry in entries) {
      final dt = _resolvePhotoDate(entry);
      if (dt != null && dt.year < now.year) {
        years.add(dt.year);
      }
    }
    final sortedYears = years.toList()..sort();
    final int yearsAgo = sortedYears.isNotEmpty
        ? math.max(1, now.year - sortedYears.first)
        : 1;
    final String monthDayText =
        '${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
    final String yearSubtitle = sortedYears.length > 1
        ? '${sortedYears.first}–${sortedYears.last} · 共 ${entries.length} 帧往年今日'
        : '$yearsAgo 年前的今天 · 共 ${entries.length} 帧回忆';

    final String theaterLabel = _isCouplePaired ? '双人剧场' : '拾光剧场';

    return Semantics(
      container: true,
      label: '那年今日静默回忆，$yearSubtitle，点击浏览或一键重温$theaterLabel',
      child: OpticalSurfaceCard(
        key: const Key('moments_on_this_day_card'),
        theme: theme,
        color: theme.paperFrameBg,
        borderRadius: theme.cardRadius,
        padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
        compact: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  widget.onOpenPhotoEntries(entries, 0);
                },
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    _buildOnThisDayThumbStack(
                      previews: previews,
                      theme: theme,
                      screenWidth: screenWidth,
                      dpr: dpr,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Icon(
                                Icons.history_rounded,
                                size: 13,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  '那年今日 · $monthDayText',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.monoMetaStyle(
                                    color: theme.accent,
                                    fontSize: 11.0,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            entries.first.photo.caption.trim().isNotEmpty
                                ? entries.first.photo.caption.trim()
                                : entries.first.album.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.sectionHeadingStyle(
                              color: theme.textPrimary,
                              fontSize: 14.5,
                              height: 1.25,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            yearSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Semantics(
              button: true,
              excludeSemantics: true,
              label: '重温那年今日$theaterLabel',
              child: SpringPressable(
                key: const Key('moments_on_this_day_play_btn'),
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  widget.onPlayDayEntries('那年今日 · $monthDayText', entries);
                },
                borderRadius: 999,
                rippleColor: theme.accent,
                feedbackStyle: SpringFeedbackStyle.ritual,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  child: Center(
                    widthFactor: 1.0,
                    heightFactor: 1.0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 7.5,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.controlActiveBg,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.play_arrow_rounded,
                            size: 15,
                            color: theme.controlActiveFg,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            '重温',
                            style: ThemeTypography.metaStyle(
                              color: theme.controlActiveFg,
                              fontSize: 11.8,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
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

  Widget _buildOnThisDayThumbStack({
    required List<LibraryPhotoEntry> previews,
    required AdaptivePhotoTheme theme,
    required double screenWidth,
    required double dpr,
  }) {
    const double thumbW = 36.0;
    const double thumbH = 46.0;
    const double step = 12.0;
    final double stackW = thumbW + (previews.length - 1) * step;
    return SizedBox(
      width: stackW,
      height: thumbH,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          for (int i = previews.length - 1; i >= 0; i--)
            Positioned(
              left: i * step,
              top: 0,
              width: thumbW,
              height: thumbH,
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(9),
                  color: theme.paperFrameBg,
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(7.5),
                  child: Image(
                    image: PhotoImageProviders.stillForTier(
                      previews[i].photo.assetPath,
                      tier: PhotoDecodeTier.microGrid,
                      logicalScreenWidth: screenWidth * 0.2,
                      devicePixelRatio: dpr,
                      isAnimated: previews[i].photo.isAnimatedImage,
                      sha256: previews[i].photo.sha256,
                    ),
                    fit: BoxFit.cover,
                    alignment: previews[i].photo.smartAlignment,
                    gaplessPlayback: true,
                    errorBuilder: (context, _, _) =>
                        ColoredBox(color: theme.surfaceSecondary),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildJournalCalendarCard({
    required BuildContext context,
    required AdaptivePhotoTheme theme,
    required DateTime now,
    required double screenWidth,
    required double dpr,
    required List<DateTime> weekDays,
    required Map<String, List<LibraryPhotoEntry>> entriesByDate,
    required Map<String, List<String>> visibleAnniversaries,
    required String selectedKey,
    required List<LibraryPhotoEntry> selectedDayEntries,
    required List<String> selectedDayAnniversaries,
    required List<TimeCapsuleEntry> selectedDayCapsules,
    required int monthPhotoDayCount,
    required int monthPhotoFrameCount,
    required int weekPhotoDayCount,
    required DateTime? latestPhotoDate,
  }) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final bool compact = screenWidth <= 345;
    final bool isSelectedToday =
        _selectedDate.year == now.year &&
        _selectedDate.month == now.month &&
        _selectedDate.day == now.day;

    final List<BoxShadow> cardShadows = theme.opticalCardShadows(compact: true);

    final String issueSubtitle = monthPhotoFrameCount > 0
        ? '本月 $monthPhotoFrameCount 帧'
        : '本月暂无照片';

    return OpticalRimOverlay(
      theme: theme,
      borderRadius: theme.cardRadius,
      inset: theme.cardBorderWidth,
      child: Container(
        key: const Key('moments_calendar_card'),
      padding: EdgeInsets.fromLTRB(
        compact ? 11 : 14,
        13,
        compact ? 11 : 14,
        13,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(theme.cardRadius),
        color: theme.paperFrameBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
        boxShadow: cardShadows,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // 方案 B 紧凑刊头：左侧 2026.12 等宽刊号 + 展开箭头 + 极淡副标；右侧合一 < 今 > 轻胶囊 + 有照胶囊
          Row(
            children: <Widget>[
              Expanded(
                child: Semantics(
                  button: true,
                  label: _calendarExpanded ? '收起完整月历' : '展开完整月历',
                  child: GestureDetector(
                    key: const Key('moments_calendar_expand_toggle'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggleCalendarExpanded,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Flexible(
                                child: Text(
                                  _formatMonthIssue(_displayMonth),
                                  key: const Key('moments_calendar_month_label'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.numeralStyle(
                                    color: theme.textPrimary,
                                    fontSize: compact ? 15.0 : 16.5,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: 0.3,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 2),
                              AnimatedRotation(
                                turns: _calendarExpanded ? 0.5 : 0.0,
                                duration: reduceMotion
                                    ? Duration.zero
                                    : const Duration(milliseconds: 200),
                                child: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 17,
                                  color: theme.textSecondary,
                                ),
                              ),
                            ],
                          ),
                          Text(
                            issueSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary.withValues(alpha: 0.78),
                              fontSize: 10.6,
                            ).copyWith(
                              fontFeatures: ThemeTypography.tabularFigures,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // 紧密合一 < 今 > 轻胶囊（视觉紧凑，上下透明外扩触控热区 >= 44dp）
              Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  Positioned.fill(
                    top: 8,
                    bottom: 8,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary.withValues(
                            alpha: theme.isLight ? 0.65 : 0.55,
                          ),
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _CalendarCapsuleStepBtn(
                        key: const Key('moments_calendar_prev_month'),
                        icon: Icons.chevron_left_rounded,
                        semanticLabel: _calendarExpanded ? '上一个月' : '上一周',
                        theme: theme,
                        compact: compact,
                        onTap: () => _shiftCalendarStep(-1),
                      ),
                      Container(
                        width: 0.6,
                        height: 12,
                        color: theme.dividerColor,
                      ),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '回到今天',
                        child: GestureDetector(
                          key: const Key('moments_calendar_today_btn'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _jumpToDate(now),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: compact ? 30.0 : 34.0,
                              minHeight: 44.0,
                            ),
                            child: Center(
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 6.5 : 8.0,
                                ),
                                child: Text(
                                  '今',
                                  textScaler: TextScaler.noScaling,
                                  style: ThemeTypography.metaStyle(
                                    color: isSelectedToday
                                        ? theme.textSecondary
                                        : theme.accent,
                                    fontSize: 11.2,
                                    fontWeight: isSelectedToday
                                        ? FontWeight.w500
                                        : FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Container(
                        width: 0.6,
                        height: 12,
                        color: theme.dividerColor,
                      ),
                      _CalendarCapsuleStepBtn(
                        key: const Key('moments_calendar_next_month'),
                        icon: Icons.chevron_right_rounded,
                        semanticLabel: _calendarExpanded ? '下一个月' : '下一周',
                        theme: theme,
                        compact: compact,
                        onTap: () => _shiftCalendarStep(1),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(width: 6),
              // 极轻「有照」筛选胶囊（保持视觉精巧，垂直透明外扩至 44dp 触控区）
              Semantics(
                button: true,
                toggled: _onlyPhotoDays,
                excludeSemantics: true,
                label: '仅看有照日期',
                child: GestureDetector(
                  key: const Key('moments_calendar_only_photos_toggle'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() => _onlyPhotoDays = !_onlyPhotoDays);
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44.0,
                      minHeight: 44.0,
                    ),
                    child: Center(
                      child: AnimatedContainer(
                        duration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 180),
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 8 : 9.5,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: _onlyPhotoDays
                              ? theme.accent.withValues(
                                  alpha: theme.isLight ? 0.14 : 0.24,
                                )
                              : theme.surfaceSecondary.withValues(
                                  alpha: theme.isLight ? 0.55 : 0.45,
                                ),
                          border: Border.all(
                            color: _onlyPhotoDays
                                ? theme.accent.withValues(alpha: 0.48)
                                : theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Text(
                          '有照',
                          textScaler: TextScaler.noScaling,
                          style: ThemeTypography.metaStyle(
                            color: _onlyPhotoDays
                                ? theme.accent
                                : theme.textSecondary,
                            fontSize: 11.0,
                            fontWeight: _onlyPhotoDays
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          // 星期表头
          Row(
            children: const <String>['一', '二', '三', '四', '五', '六', '日']
                .map(
                  (weekday) => Expanded(
                    child: Center(
                      child: Text(
                        weekday,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary.withValues(alpha: 0.78),
                          fontSize: 10.8,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                )
                .toList(growable: false),
          ),
          const SizedBox(height: 6),

          // 方案 C：默认周日历单行 <-> 完整月视图平滑展开/收起
          AnimatedSize(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _calendarExpanded
                ? _buildMonthGrid(
                    theme: theme,
                    now: now,
                    screenWidth: screenWidth,
                    dpr: dpr,
                    entriesByDate: entriesByDate,
                    visibleAnniversaries: visibleAnniversaries,
                    selectedKey: selectedKey,
                  )
                : _buildWeekRow(
                    theme: theme,
                    now: now,
                    weekDays: weekDays,
                    screenWidth: screenWidth,
                    dpr: dpr,
                    entriesByDate: entriesByDate,
                    visibleAnniversaries: visibleAnniversaries,
                    selectedKey: selectedKey,
                  ),
          ),

          if (_onlyPhotoDays &&
              (_calendarExpanded
                  ? monthPhotoDayCount == 0
                  : weekPhotoDayCount == 0) &&
              latestPhotoDate != null) ...<Widget>[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.center,
              child: SpringPressable(
                key: const Key('moments_jump_latest_photo_month_btn'),
                onTap: () => _jumpToDate(latestPhotoDate),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.surfaceSecondary.withValues(
                      alpha: theme.isLight ? 0.65 : 0.55,
                    ),
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: Text(
                    '${_calendarExpanded ? '本月' : '本周'}暂无照片 · 跳到最近有照（${latestPhotoDate.year}.${latestPhotoDate.month.toString().padLeft(2, '0')}）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 11.0,
                      fontWeight: FontWeight.w500,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ),
              ),
            ),
          ],

          // 极细拉手 / 展开收起切换区
          const SizedBox(height: 7),
          Semantics(
            button: true,
            label: _calendarExpanded ? '收起为周日历' : '展开完整月历',
            child: GestureDetector(
              key: const Key('moments_calendar_drawer_handle'),
              behavior: HitTestBehavior.opaque,
              onTap: _toggleCalendarExpanded,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Container(
                      width: 24,
                      height: 3,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.textSecondary.withValues(alpha: 0.24),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _calendarExpanded ? '收起月历' : '展开月历',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary.withValues(alpha: 0.72),
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 4),
          Divider(height: 1, color: theme.dividerColor),
          const SizedBox(height: 10),

          // 选中日期下方展开：当天照片胶片横带 / 弹性手风琴横栏 + 胶囊重温轻条 + 轻胶囊「放映这一天」
          _buildSelectedDayStrip(
            context: context,
            theme: theme,
            now: now,
            screenWidth: screenWidth,
            dpr: dpr,
            selectedKey: selectedKey,
            dayEntries: selectedDayEntries,
            anniversaryTitles: selectedDayAnniversaries,
            dayCapsules: selectedDayCapsules,
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildWeekRow({
    required AdaptivePhotoTheme theme,
    required DateTime now,
    required List<DateTime> weekDays,
    required double screenWidth,
    required double dpr,
    required Map<String, List<LibraryPhotoEntry>> entriesByDate,
    required Map<String, List<String>> visibleAnniversaries,
    required String selectedKey,
  }) {
    return StaticMatrixGrid(
      key: const Key('moments_calendar_week_grid'),
      crossAxisCount: 7,
      crossAxisSpacing: 4.5,
      mainAxisSpacing: 5,
      childAspectRatio: 0.96,
      children: List<Widget>.generate(weekDays.length, (index) {
        final date = weekDays[index];
        return _buildDayGridItem(
          date: date,
          now: now,
          isOutsideDisplayMonth: date.month != _displayMonth.month,
          theme: theme,
          screenWidth: screenWidth,
          dpr: dpr,
          entriesByDate: entriesByDate,
          visibleAnniversaries: visibleAnniversaries,
          selectedKey: selectedKey,
        );
      }, growable: false),
    );
  }

  Widget _buildMonthGrid({
    required AdaptivePhotoTheme theme,
    required DateTime now,
    required double screenWidth,
    required double dpr,
    required Map<String, List<LibraryPhotoEntry>> entriesByDate,
    required Map<String, List<String>> visibleAnniversaries,
    required String selectedKey,
  }) {
    final firstDayOfMonth = DateTime(_displayMonth.year, _displayMonth.month, 1);
    final daysInMonth =
        DateTime(_displayMonth.year, _displayMonth.month + 1, 0).day;
    final int leadingEmpty = firstDayOfMonth.weekday - 1;
    final int totalCells = ((leadingEmpty + daysInMonth + 6) ~/ 7) * 7;

    return StaticMatrixGrid(
      key: const Key('moments_calendar_month_grid'),
      crossAxisCount: 7,
      crossAxisSpacing: 4.5,
      mainAxisSpacing: 5,
      childAspectRatio: 0.96,
      children: List<Widget>.generate(totalCells, (index) {
        final dayNumber = index - leadingEmpty + 1;
        if (dayNumber < 1 || dayNumber > daysInMonth) {
          return const SizedBox.shrink();
        }
        final date = DateTime(
          _displayMonth.year,
          _displayMonth.month,
          dayNumber,
        );
        return _buildDayGridItem(
          date: date,
          now: now,
          isOutsideDisplayMonth: false,
          theme: theme,
          screenWidth: screenWidth,
          dpr: dpr,
          entriesByDate: entriesByDate,
          visibleAnniversaries: visibleAnniversaries,
          selectedKey: selectedKey,
        );
      }, growable: false),
    );
  }

  Widget _buildDayGridItem({
    required DateTime date,
    required DateTime now,
    required bool isOutsideDisplayMonth,
    required AdaptivePhotoTheme theme,
    required double screenWidth,
    required double dpr,
    required Map<String, List<LibraryPhotoEntry>> entriesByDate,
    required Map<String, List<String>> visibleAnniversaries,
    required String selectedKey,
  }) {
    final key = _formatDateKey(date);
    final dayEntries = entriesByDate[key] ?? const <LibraryPhotoEntry>[];
    final hasPhotos = dayEntries.isNotEmpty;
    final hasAnniversary = visibleAnniversaries.containsKey(key);
    final hasCapsule =
        (widget.ritualsStore?.capsulesOnDateKey(key).isNotEmpty ?? false);
    final isSelected = key == selectedKey;
    final isToday =
        date.year == now.year && date.month == now.month && date.day == now.day;

    if (_onlyPhotoDays && !hasPhotos && !hasAnniversary && !hasCapsule) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: theme.surfaceSecondary.withValues(
            alpha: theme.isLight ? 0.22 : 0.16,
          ),
        ),
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            '${date.day}',
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary.withValues(alpha: 0.28),
              fontSize: 11,
            ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
          ),
        ),
      );
    }

    return _CalendarDayCell(
      dayNumber: date.day,
      dateKey: key,
      entries: dayEntries,
      hasAnniversary: hasAnniversary,
      hasCapsule: hasCapsule,
      isSelected: isSelected,
      isToday: isToday,
      isMutedMonth: isOutsideDisplayMonth,
      theme: theme,
      screenWidth: screenWidth,
      dpr: dpr,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        setState(() {
          _selectedDate = date;
          _displayMonth = DateTime(date.year, date.month, 1);
        });
      },
    );
  }

  Widget _buildSelectedDayStrip({
    required BuildContext context,
    required AdaptivePhotoTheme theme,
    required DateTime now,
    required double screenWidth,
    required double dpr,
    required String selectedKey,
    required List<LibraryPhotoEntry> dayEntries,
    required List<String> anniversaryTitles,
    required List<TimeCapsuleEntry> dayCapsules,
  }) {
    final lunar = LunarCalendar.solarToLunar(_selectedDate);
    final lunarText = lunar != null ? lunar.formatChinese(withPrefix: false) : '';
    final windowSpec = AppWindowSpec.of(context);
    final double viewportWidth = MediaQuery.sizeOf(context).width;
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool useAccordion = dayEntries.length >= 3;
    final int accordionMaxVisible = viewportWidth <= 345.0 ? 4 : 5;
    final int visibleAccordionCount = math.min(
      accordionMaxVisible,
      dayEntries.length,
    );
    final int hiddenAccordionCount = math.max(
      0,
      dayEntries.length - visibleAccordionCount,
    );
    final bool showAccordionHint =
        useAccordion &&
        viewportWidth > 345.0 &&
        screenWidth >= 340.0 &&
        textScale <= 1.25;
    final double accordionHeight = windowSpec.useLeftNavRail
        ? (windowSpec.isShortTabletLandscape ? 136.0 : 164.0)
        : (windowSpec.isTabletDevice
              ? 212.0
              : ((windowSpec.isPhoneLandscape || windowSpec.isCompactHeight)
                    ? 136.0
                    : (viewportWidth <= 345.0 ? 172.0 : 192.0)));
    // 方案 2（拆完自动消失）：仅当日存在「已到期且尚未启封」的时光信时才展示底部轻纸签
    final List<TimeCapsuleEntry> dueDayCapsules = dayCapsules
        .where((c) => c.isSealed && c.isDueAt(now))
        .toList(growable: false);

    return Column(
      key: const Key('moments_selected_day_strip'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    lunarText.isNotEmpty
                        ? '$selectedKey · 农历$lunarText'
                        : selectedKey,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 13.0,
                      fontWeight: FontWeight.w600,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                  const SizedBox(height: 1.5),
                  Text(
                    anniversaryTitles.isNotEmpty
                        ? '纪念日：${anniversaryTitles.join('、')}'
                        : (dayEntries.isNotEmpty
                            ? '共收藏 ${dayEntries.length} 帧瞬间'
                            : '这一天还没有记录照片'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: anniversaryTitles.isNotEmpty
                          ? theme.accent
                          : theme.textSecondary,
                      fontSize: 11.3,
                      fontWeight: anniversaryTitles.isNotEmpty
                          ? FontWeight.w500
                          : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            if (showAccordionHint) ...<Widget>[
              const SizedBox(width: 6),
              Text(
                '轻触展开',
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary.withValues(alpha: 0.72),
                  fontSize: 10.6,
                ),
              ),
            ],
            if (dayEntries.isNotEmpty) ...<Widget>[
              const SizedBox(width: 8),
              // 方案 B 轻盈「放映这一天」：限缩文本防大字挤扁左侧日期，透明外扩 44dp 热区
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.15,
                child: Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: '放映这一天',
                  child: SpringPressable(
                    key: const Key('moments_play_day_btn'),
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      widget.onPlayDayEntries(selectedKey, dayEntries);
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10.5,
                            vertical: 5.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.surfaceSecondary.withValues(
                              alpha: theme.isLight ? 0.68 : 0.56,
                            ),
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.play_arrow_rounded,
                                size: 13.5,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '放映这一天',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textPrimary,
                                  fontSize: 11.2,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        if (dayEntries.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          if (useAccordion) ...<Widget>[
            ElasticPhotoAccordion(
              entries: dayEntries,
              maxVisibleCount: accordionMaxVisible,
              theme: theme,
              selectedKey: selectedKey,
              height: accordionHeight,
              dpr: dpr,
              onOpenPhotoIndex: (index) =>
                  widget.onOpenPhotoEntries(dayEntries, index),
            ),
            if (hiddenAccordionCount > 0) ...<Widget>[
              const SizedBox(height: 2),
              Align(
                alignment: Alignment.centerRight,
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.15,
                  child: Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '查看当日全部 ${dayEntries.length} 张照片',
                    child: SpringPressable(
                      key: const Key('moments_day_strip_more_btn'),
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        widget.onOpenPhotoEntries(
                          dayEntries,
                          visibleAccordionCount,
                        );
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9.5,
                              vertical: 4.5,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.surfaceSecondary.withValues(
                                alpha: theme.isLight ? 0.65 : 0.52,
                              ),
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '+$hiddenAccordionCount · 全部',
                                  maxLines: 1,
                                  softWrap: false,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 10.8,
                                    fontWeight: FontWeight.w600,
                                  ).copyWith(
                                    fontFeatures:
                                        ThemeTypography.tabularFigures,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 13.5,
                                  color: theme.accent,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ] else
            SizedBox(
              height: 74,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                itemCount: dayEntries.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final entry = dayEntries[index];
                  return Semantics(
                    button: true,
                    label:
                        '查看 ${entry.photo.caption.isNotEmpty ? entry.photo.caption : selectedKey} 照片',
                    child: SpringPressable(
                      key: ValueKey<String>(
                        'moments_day_strip_photo_${entry.photo.id}',
                      ),
                      onTap: () => widget.onOpenPhotoEntries(dayEntries, index),
                      borderRadius: 11,
                      pressedScale: 0.96,
                      rippleColor: theme.accent,
                      child: Container(
                        width: 70,
                        height: 74,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(11),
                          color: theme.surfaceSecondary,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            Image(
                              image: PhotoImageProviders.stillForTier(
                                entry.photo.assetPath,
                                tier: PhotoDecodeTier.microGrid,
                                logicalScreenWidth: screenWidth * 0.25,
                                devicePixelRatio: dpr,
                                isAnimated: entry.photo.isAnimatedImage,
                                sha256: entry.photo.sha256,
                              ),
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, _, _) => ColoredBox(
                                color: theme.surfaceSecondary,
                              ),
                            ),
                            if (entry.photo.isMotion)
                              Positioned(
                                right: 4,
                                bottom: 4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(5),
                                    color: theme.pack.opticalShadowInk
                                        .withValues(alpha: 0.44),
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: 0.20,
                                      ),
                                      width: 0.5,
                                    ),
                                  ),
                                  child: const Text(
                                    'LIVE',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 8.5,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
        if (dueDayCapsules.isNotEmpty) ...<Widget>[
          const SizedBox(height: 9),
          _buildDayCapsuleCompactNote(
            theme: theme,
            selectedKey: selectedKey,
            dueDayCapsules: dueDayCapsules,
          ),
        ],
      ],
    );
  }

  void _triggerDayCapsuleTap(TimeCapsuleEntry capsule) {
    V3HapticsBridge.trigger('light_tap');
    if (widget.onTapDayCapsule != null) {
      widget.onTapDayCapsule!(capsule);
    } else {
      widget.onOpenTimeCapsules?.call();
    }
  }

  /// 月历选中日下方精致单行纯色轻纸签（方案 2 · 拆完自动消失）：
  /// 仅当日存在「已到期且尚未启封」时光信时显示，无论 1 封还是 N 封严格只占 1 行（~40–42dp）；
  /// 全部启封完毕或仅剩未到期信件时自动消失，已启封信件统一在「时光胶囊信 → 已启封珍藏」重温。
  Widget _buildDayCapsuleCompactNote({
    required AdaptivePhotoTheme theme,
    required String selectedKey,
    required List<TimeCapsuleEntry> dueDayCapsules,
  }) {
    final bool single = dueDayCapsules.length == 1;
    final first = dueDayCapsules.first;
    final Color primaryWax = first.sealStyle.waxColor;
    final Color primaryWaxFg = theme.isLight
        ? first.sealStyle.waxShadow
        : first.sealStyle.emblemColor;
    final Color noteFill = Color.alphaBlend(
      primaryWax.withValues(alpha: theme.isLight ? 0.032 : 0.075),
      theme.paperFrameBg,
    );

    if (single) {
      return Semantics(
        button: true,
        label: '时光信已到期，${first.title}，点击启封',
        child: SpringPressable(
          key: const Key('moments_day_capsule_strip'),
          onTap: () => _triggerDayCapsuleTap(first),
          borderRadius: 12,
          pressedScale: 0.985,
          rippleColor: primaryWax,
          child: Container(
            key: ValueKey<String>('moments_day_capsule_item_${first.id}'),
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: noteFill,
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: primaryWax.withValues(
                      alpha: theme.isLight ? 0.13 : 0.26,
                    ),
                  ),
                  child: Icon(
                    Icons.mail_outline_rounded,
                    size: 12.5,
                    color: primaryWaxFg,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '时光信已到期 · 《${first.title}》',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 12.2,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '启封',
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    color: primaryWaxFg,
                    fontSize: 11.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 15,
                  color: theme.textSecondary.withValues(alpha: 0.72),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 多封（>= 2）：仍严格占 1 行紧凑纸签，左侧微交叠双蜡色圆章，点击弹出纯色底浮层逐一启封
    final Color secondWax = dueDayCapsules[1].sealStyle.waxColor;
    return Semantics(
      button: true,
      label: '这一天有 ${dueDayCapsules.length} 封时光信待启封，点击查看',
      child: SpringPressable(
        key: const Key('moments_day_capsule_strip'),
        onTap: () => _showDayCapsulesSheet(
          theme: theme,
          selectedKey: selectedKey,
          dueDayCapsules: dueDayCapsules,
        ),
        borderRadius: 12,
        pressedScale: 0.985,
        rippleColor: primaryWax,
        child: Container(
          key: const Key('moments_day_capsule_summary_tile'),
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: noteFill,
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Row(
            children: <Widget>[
              // 精致微交叠双蜡色微章
              SizedBox(
                width: 28,
                height: 20,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    Positioned(
                      left: 10,
                      top: 1,
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: secondWax.withValues(
                            alpha: theme.isLight ? 0.22 : 0.36,
                          ),
                          border: Border.all(
                            color: theme.paperFrameBg,
                            width: 1.2,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      top: 1,
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: primaryWax.withValues(
                            alpha: theme.isLight ? 0.16 : 0.32,
                          ),
                          border: Border.all(
                            color: theme.paperFrameBg,
                            width: 1.2,
                          ),
                        ),
                        child: Icon(
                          Icons.mail_outline_rounded,
                          size: 10,
                          color: primaryWaxFg,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '这一天有 ${dueDayCapsules.length} 封时光信待启封',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 12.2,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '查看',
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  color: primaryWaxFg,
                  fontSize: 11.0,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: theme.textSecondary.withValues(alpha: 0.72),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showDayCapsulesSheet({
    required AdaptivePhotoTheme theme,
    required String selectedKey,
    required List<TimeCapsuleEntry> dueDayCapsules,
  }) async {
    if (_openingDayCapsulesSheet || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    _openingDayCapsulesSheet = true;
    TimeCapsuleEntry? selected;
    try {
      selected = await showGalleryModalSheet<TimeCapsuleEntry>(
        context: context,
        theme: theme,
        sheetKey: const Key('moments_day_capsules_sheet'),
        title: '$selectedKey 待启封时光信',
        trailing: Text(
          '共 ${dueDayCapsules.length} 封',
          style: ThemeTypography.metaStyle(
            color: theme.textSecondary,
            fontSize: 11.8,
          ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
        ),
        maxHeightFactor: 0.72,
        contentPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        builder: (sheetCtx) {
          final maxH = (MediaQuery.sizeOf(sheetCtx).height * 0.72).clamp(
            240.0,
            520.0,
          );
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Divider(height: 1, color: theme.dividerColor),
              Flexible(
                child: BoundedLazyList(
                  itemCount: dueDayCapsules.length,
                  estimatedItemExtent: 64.0,
                  verticalPadding: 10.0,
                  fallbackMaxHeight: (maxH - 88.0).clamp(160.0, 420.0),
                  child: ListView.separated(
                    padding: const EdgeInsets.only(top: 6, bottom: 2),
                    itemCount: dueDayCapsules.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 1, color: theme.dividerColor),
                    itemBuilder: (ctx, idx) {
                      final capsule = dueDayCapsules[idx];
                      final wax = capsule.sealStyle.waxColor;
                      final waxFg = theme.isLight
                          ? capsule.sealStyle.waxShadow
                          : capsule.sealStyle.emblemColor;
                      return InkWell(
                        key: ValueKey<String>(
                          'moments_day_capsule_sheet_item_${capsule.id}',
                        ),
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          if (!sheetCtx.mounted) return;
                          if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                            return;
                          }
                          Navigator.of(sheetCtx).pop(capsule);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 11,
                          ),
                          child: Row(
                            children: <Widget>[
                              Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: wax.withValues(
                                    alpha: theme.isLight ? 0.13 : 0.26,
                                  ),
                                ),
                                child: Icon(
                                  Icons.mail_outline_rounded,
                                  size: 14.5,
                                  color: waxFg,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      capsule.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.bodyStyle(
                                        color: theme.textPrimary,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 1.5),
                                    Text(
                                      '已到期 · ${capsule.sealStyle.label}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        color: waxFg,
                                        fontSize: 11.2,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '启封',
                                maxLines: 1,
                                softWrap: false,
                                style: ThemeTypography.metaStyle(
                                  color: waxFg,
                                  fontSize: 11.2,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 16,
                                color: theme.textSecondary,
                              ),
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
    } finally {
      _openingDayCapsulesSheet = false;
    }
    if (selected != null && mounted) {
      _triggerDayCapsuleTap(selected);
    }
  }
}

class _CalendarCapsuleStepBtn extends StatelessWidget {
  const _CalendarCapsuleStepBtn({
    super.key,
    required this.icon,
    required this.semanticLabel,
    required this.theme,
    required this.compact,
    required this.onTap,
  });

  final IconData icon;
  final String semanticLabel;
  final AdaptivePhotoTheme theme;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: compact ? 30.0 : 34.0,
            minHeight: 44.0,
          ),
          child: Center(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 4.0 : 5.5),
              child: Icon(icon, size: 16, color: theme.textPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

/// 方案 B 轻相纸微格日期单元格：
/// - 统一 10dp 圆角微底槽（`surfaceSecondary` 极淡浅槽）；
/// - 有照格铺满微缩图 + 底部极轻透明暗渐变托白字，彻底移除黑底 `+N` 药丸；
/// - 多图（>1 张）仅在右上角点缀 4.5dp 迷你温润白点；
/// - 选中态为外扩 1.5px 留白双环；纪念日叠极细 1px `accent` 细环。
class _CalendarDayCell extends StatelessWidget {
  const _CalendarDayCell({
    required this.dayNumber,
    required this.dateKey,
    required this.entries,
    required this.hasAnniversary,
    this.hasCapsule = false,
    required this.isSelected,
    required this.isToday,
    required this.isMutedMonth,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
  });

  final int dayNumber;
  final String dateKey;
  final List<LibraryPhotoEntry> entries;
  final bool hasAnniversary;
  final bool hasCapsule;
  final bool isSelected;
  final bool isToday;
  final bool isMutedMonth;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool hasPhotos = entries.isNotEmpty;
    final cover = hasPhotos ? entries.first.photo : null;
    final bool hasMultiplePhotos = entries.length > 1;

    final Color slotBg = theme.surfaceSecondary.withValues(
      alpha: theme.isLight ? 0.45 : 0.35,
    );
    final Color cellFill = hasPhotos
        ? theme.surfaceSecondary
        : (isToday
            ? theme.accent.withValues(alpha: theme.isLight ? 0.11 : 0.20)
            : slotBg);

    final Color innerBorderColor = hasAnniversary
        ? theme.accent
        : (isToday && !isSelected
            ? theme.accent.withValues(alpha: 0.45)
            : Colors.transparent);
    final double innerBorderWidth =
        hasAnniversary ? 1.0 : (isToday && !isSelected ? 0.8 : 0.0);

    final Widget innerTile = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(isSelected ? 8.5 : 10),
        color: cellFill,
        border: innerBorderWidth > 0
            ? Border.all(color: innerBorderColor, width: innerBorderWidth)
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (cover != null) ...<Widget>[
            Image(
              image: PhotoImageProviders.stillForTier(
                cover.assetPath,
                tier: PhotoDecodeTier.microGrid,
                logicalScreenWidth: screenWidth / 7,
                devicePixelRatio: dpr,
                isAnimated: cover.isAnimatedImage,
                sha256: cover.sha256,
              ),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => ColoredBox(color: slotBg),
            ),
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: <double>[0.45, 1.0],
                    colors: <Color>[
                      Color(0x001E1B18),
                      Color(0x781E1B18),
                    ],
                  ),
                ),
              ),
            ),
          ],
          Align(
            alignment: hasPhotos ? Alignment.bottomCenter : Alignment.center,
            child: Padding(
              padding: hasPhotos
                  ? const EdgeInsets.only(bottom: 2.5, left: 2, right: 2)
                  : const EdgeInsets.symmetric(horizontal: 2),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '$dayNumber',
                  style: ThemeTypography.metaStyle(
                    color: hasPhotos
                        ? Colors.white
                        : (hasAnniversary || isToday || isSelected
                            ? theme.accent
                            : (isMutedMonth
                                ? theme.textSecondary.withValues(alpha: 0.55)
                                : theme.textPrimary)),
                    fontSize: hasPhotos ? 10.6 : 12.0,
                    fontWeight: (isSelected || isToday || hasPhotos)
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                ),
              ),
            ),
          ),
          // 多张照片：右上角仅点缀 4.5dp 迷你温润白点
          if (hasMultiplePhotos)
            Positioned(
              top: 4,
              right: 4,
              child: Container(
                key: ValueKey<String>('moments_day_multi_dot_$dateKey'),
                width: 4.5,
                height: 4.5,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFFFDFBF7),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: const Color(0xFF1E1B18).withValues(alpha: 0.35),
                      blurRadius: 2,
                    ),
                  ],
                ),
              ),
            ),
          // 纪念日微点：无多图点放右上角，有多图点放左上角避免重叠
          if (hasAnniversary)
            Positioned(
              top: 3.5,
              left: hasMultiplePhotos ? 3.5 : null,
              right: hasMultiplePhotos ? null : 3.5,
              child: Container(
                width: 4.5,
                height: 4.5,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent,
                  border: hasPhotos
                      ? Border.all(
                          color: const Color(0xFFFDFBF7),
                          width: 0.7,
                        )
                      : null,
                ),
              ),
            ),
          // 时光胶囊信写信/启封日小巧信封微标（放在左上或左下避免重叠）
          if (hasCapsule)
            Positioned(
              top: (hasAnniversary && hasMultiplePhotos) ? null : 3,
              bottom: (hasAnniversary && hasMultiplePhotos) ? 3 : null,
              left: 3,
              child: Container(
                key: ValueKey<String>('moments_day_capsule_badge_$dateKey'),
                padding: const EdgeInsets.all(1.2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3.5),
                  color: hasPhotos
                      ? const Color(0x9E1E1B18)
                      : theme.accent.withValues(
                          alpha: theme.isLight ? 0.14 : 0.24,
                        ),
                ),
                child: Icon(
                  Icons.mail_rounded,
                  size: 8.5,
                  color: hasPhotos ? const Color(0xFFFDFBF7) : theme.accent,
                ),
              ),
            ),
        ],
      ),
    );

    // 选中态：优雅的外扩 1.5px 留白双环
    return Semantics(
      button: true,
      selected: isSelected,
      label:
          '$dateKey${hasPhotos ? '，${entries.length}张照片' : ''}${hasAnniversary ? '，纪念日' : ''}',
      child: GestureDetector(
        key: ValueKey<String>('moments_day_cell_$dateKey'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: isSelected
            ? Container(
                padding: const EdgeInsets.all(1.6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(11.5),
                  color: theme.paperFrameBg,
                  border: Border.all(
                    color: theme.accent,
                    width: 1.5,
                  ),
                ),
                child: innerTile,
              )
            : innerTile,
      ),
    );
  }
}

class _MomentsFeatureTile extends StatelessWidget {
  const _MomentsFeatureTile({
    required this.tileKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.theme,
    required this.isPreview,
    required this.onTap,
  });

  final Key tileKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final AdaptivePhotoTheme theme;
  final bool isPreview;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double cardRadius = theme.cardRadius - 4;
    final bool compact = MediaQuery.sizeOf(context).width <= 345;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: SpringPressable(
        key: tileKey,
        onTap: onTap,
        borderRadius: cardRadius,
        pressedScale: 0.98,
        rippleColor: theme.accent,
        child: OpticalRimOverlay(
          theme: theme,
          borderRadius: cardRadius,
          inset: theme.cardBorderWidth,
          child: Container(
            padding: EdgeInsets.fromLTRB(
              compact ? 11 : 13,
              12,
              compact ? 11 : 13,
              12,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(cardRadius),
              color: theme.cardSurfaceBg,
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
              boxShadow: theme.opticalCardShadows(compact: true),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.accent.withValues(
                          alpha: isPreview
                              ? (theme.isLight ? 0.08 : 0.14)
                              : (theme.isLight ? 0.14 : 0.24),
                        ),
                      ),
                      child: Icon(
                        icon,
                        size: 17,
                        color: isPreview ? theme.textSecondary : theme.accent,
                      ),
                    ),
                    const Spacer(),
                    if (!isPreview)
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 17,
                        color: theme.accent,
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    title,
                    maxLines: 1,
                    softWrap: false,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 13.8,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 2.5),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.0,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TabletMomentsMetricChip extends StatelessWidget {
  const _TabletMomentsMetricChip({
    required this.theme,
    required this.label,
    required this.value,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: theme.surfaceSecondary.withValues(
          alpha: theme.isLight ? 0.62 : 0.48,
        ),
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.bodyStyle(
              color: theme.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 10.8,
            ),
          ),
        ],
      ),
    );
  }
}
