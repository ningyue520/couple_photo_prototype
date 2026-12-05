import 'package:material_ui/material_ui.dart';

import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../utils/lunar_calendar.dart';
import '../../widgets/glass_toast.dart';
import '../../widgets/spring_pressable.dart';

/// V8.0-M1 「拾光」Tab（严格遵循杂志主次分层 & 阳光桌面 0 纹理纯色 + 0.6px 细线）：
/// - 顶部主区：「恋爱手账月历」（有照日期嵌微缩圆角封面 + `+N` 等宽角标，公/农历纪念日叠主题圆环，
///   支持年月切换与「仅看有照」，选中日期下方展开当天照片胶片横带与「放映这一天」轻按钮）
/// - 中部：2×2 极净纯色四宫格轻卡（恋爱 100 件小事 / 足迹与年度画报 / 时光胶囊信 / 拾光放映室）
/// - 底部极简入口条：「桌面杂志小组件」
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
    this.initialFocusMonth,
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
  final DateTime? initialFocusMonth;

  @override
  State<HomeMomentsTab> createState() => _HomeMomentsTabState();
}

class _HomeMomentsTabState extends State<HomeMomentsTab> {
  late DateTime _displayMonth;
  late DateTime _selectedDate;
  bool _onlyPhotoDays = false;

  @override
  void initState() {
    super.initState();
    final now = widget.initialFocusMonth ?? DateTime.now();
    _displayMonth = DateTime(now.year, now.month, 1);
    _selectedDate = DateTime(now.year, now.month, now.day);
  }

  static String _formatDateKey(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}.'
        '${date.month.toString().padLeft(2, '0')}.'
        '${date.day.toString().padLeft(2, '0')}';
  }

  static DateTime? _parseDateString(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final match = RegExp(r'(\d{4})[./-](\d{1,2})[./-](\d{1,2})').firstMatch(
      clean,
    );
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

  /// 收集当前展示月份中所有公历与农历纪念日（直接消费单一真源 `resolveAnniversariesInMonth`）。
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
    setState(() {
      _displayMonth = DateTime(date.year, date.month, 1);
      _selectedDate = DateTime(date.year, date.month, date.day);
    });
  }

  void _showMilestonePreviewToast(
    BuildContext context, {
    required String title,
    required String milestone,
  }) {
    V3HapticsBridge.trigger('light_tap');
    GlassToast.show(
      context,
      '「$title」将于 $milestone 正式解锁，敬请期待',
      theme: widget.theme,
      icon: Icons.auto_awesome_outlined,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final store = widget.libraryStore;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isWide = screenWidth >= 520;
    final double hPad = isWide ? 24.0 : (screenWidth <= 345 ? 16.0 : 20.0);
    final double maxStageWidth = isWide ? 540.0 : double.infinity;

    final allEntries = store.allPhotoEntries();
    final entriesByDate = _indexEntriesByDate(allEntries);
    final monthAnniversaries = _indexAnniversariesForMonth(
      _displayMonth.year,
      _displayMonth.month,
      store,
    );

    final selectedKey = _formatDateKey(_selectedDate);
    final selectedDayEntries =
        entriesByDate[selectedKey] ?? const <LibraryPhotoEntry>[];
    final selectedDayAnniversaries =
        monthAnniversaries[selectedKey] ?? const <String>[];

    // 当月含照片的天数与最近含照片日期（便于无照月一键跳回）
    final monthPrefix =
        '${_displayMonth.year.toString().padLeft(4, '0')}.${_displayMonth.month.toString().padLeft(2, '0')}.';
    final int monthPhotoDayCount =
        entriesByDate.keys.where((k) => k.startsWith(monthPrefix)).length;
    DateTime? latestPhotoDate;
    if (entriesByDate.isNotEmpty) {
      final latestKey = (entriesByDate.keys.toList()..sort()).last;
      latestPhotoDate = _parseDateString(latestKey);
    }

    Widget constrainStage(Widget child) {
      if (!isWide) return child;
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxStageWidth),
          child: child,
        ),
      );
    }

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
        child: CustomScrollView(
          key: const Key('home_moments_tab'),
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: <Widget>[
            // 极净杂志顶栏
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      Expanded(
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
                                letterSpacing:
                                    theme.pack.titleLetterSpacing * 0.8,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              store.togetherDays != null
                                  ? '${store.coupleLabel} · 相伴第 ${store.togetherDays} 天'
                                  : '${store.coupleLabel} · 把温柔按日收藏',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 12,
                              ).copyWith(
                                fontFeatures: ThemeTypography.tabularFigures,
                              ),
                            ),
                          ],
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
                              vertical: 6.5,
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
                ),
              ),
            ),

            // 1. 顶部主区：恋爱手账月历 + 当日照片胶片横带
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
                  child: _buildJournalCalendarCard(
                    context: context,
                    theme: theme,
                    screenWidth: screenWidth,
                    dpr: dpr,
                    entriesByDate: entriesByDate,
                    monthAnniversaries: monthAnniversaries,
                    selectedKey: selectedKey,
                    selectedDayEntries: selectedDayEntries,
                    selectedDayAnniversaries: selectedDayAnniversaries,
                    monthPhotoDayCount: monthPhotoDayCount,
                    latestPhotoDate: latestPhotoDate,
                  ),
                ),
              ),
            ),

            // 2. 中部：2×2 极净纯色四宫格轻卡
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
                  child: Column(
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: _MomentsFeatureTile(
                              tileKey: const Key('moments_card_bucket_list'),
                              icon: Icons.checklist_rounded,
                              title: '恋爱 100 件小事',
                              subtitle: 'M3 解锁 · 照片点亮成就墙',
                              theme: theme,
                              isPreview: true,
                              onTap: () => _showMilestonePreviewToast(
                                context,
                                title: '恋爱 100 件小事',
                                milestone: 'V8.0-M3',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _MomentsFeatureTile(
                              tileKey: const Key('moments_card_footprint'),
                              icon: Icons.map_outlined,
                              title: '足迹与年度画报',
                              subtitle: 'M4 解锁 · 离线点亮城市地图',
                              theme: theme,
                              isPreview: true,
                              onTap: () => _showMilestonePreviewToast(
                                context,
                                title: '足迹与年度画报',
                                milestone: 'V8.0-M4',
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: _MomentsFeatureTile(
                              tileKey: const Key('moments_card_capsule'),
                              icon: Icons.mail_outline_rounded,
                              title: '时光胶囊信',
                              subtitle: 'M4 解锁 · 火漆封印寄给未来',
                              theme: theme,
                              isPreview: true,
                              onTap: () => _showMilestonePreviewToast(
                                context,
                                title: '时光胶囊信',
                                milestone: 'V8.0-M4',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _MomentsFeatureTile(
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
                                  selectedDayEntries.isNotEmpty
                                      ? selectedKey
                                      : null,
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // 3. 底部极简入口条：桌面杂志小组件
            SliverToBoxAdapter(
              child: constrainStage(
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 0),
                  child: SpringPressable(
                    key: const Key('moments_widget_studio_entry'),
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      widget.onOpenWidgetStudio();
                    },
                    borderRadius: theme.cardRadius - 4,
                    pressedScale: 0.985,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(
                          theme.cardRadius - 4,
                        ),
                        color: theme.cardSurfaceBg,
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: theme.cardBorderWidth,
                        ),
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
                              crossAxisAlignment: CrossAxisAlignment.start,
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
                ),
              ),
            ),

            SliverToBoxAdapter(
              child: SizedBox(height: widget.safeBottom + 108),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildJournalCalendarCard({
    required BuildContext context,
    required AdaptivePhotoTheme theme,
    required double screenWidth,
    required double dpr,
    required Map<String, List<LibraryPhotoEntry>> entriesByDate,
    required Map<String, List<String>> monthAnniversaries,
    required String selectedKey,
    required List<LibraryPhotoEntry> selectedDayEntries,
    required List<String> selectedDayAnniversaries,
    required int monthPhotoDayCount,
    required DateTime? latestPhotoDate,
  }) {
    final now = DateTime.now();
    final isCurrentMonth =
        _displayMonth.year == now.year && _displayMonth.month == now.month;
    final firstDayOfMonth = DateTime(_displayMonth.year, _displayMonth.month, 1);
    final daysInMonth =
        DateTime(_displayMonth.year, _displayMonth.month + 1, 0).day;
    // 周一为每周第 1 列（leadingEmpty 范围 0..6）
    final int leadingEmpty = firstDayOfMonth.weekday - 1;
    final int totalCells = ((leadingEmpty + daysInMonth + 6) ~/ 7) * 7;
    final bool compact = screenWidth <= 345;

    final Color shadowInk =
        theme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);
    final List<BoxShadow> cardShadows = theme.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.045 : 0.22) * theme.shadowStrength,
              ),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ];

    return Container(
      key: const Key('moments_calendar_card'),
      padding: EdgeInsets.fromLTRB(
        compact ? 12 : 15,
        14,
        compact ? 12 : 15,
        14,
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
          // 月份切换 & 仅看有照开关
          Row(
            children: <Widget>[
              _CalendarNavIconBtn(
                key: const Key('moments_calendar_prev_month'),
                icon: Icons.chevron_left_rounded,
                semanticLabel: '上一个月',
                theme: theme,
                onTap: () => _shiftMonth(-1),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        '${_displayMonth.year} 年 ${_displayMonth.month} 月',
                        key: const Key('moments_calendar_month_label'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: compact ? 14.5 : 15.5,
                          fontWeight: FontWeight.w600,
                        ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                      ),
                    ),
                    if (!isCurrentMonth) ...<Widget>[
                      const SizedBox(width: 6),
                      SpringPressable(
                        key: const Key('moments_calendar_today_btn'),
                        onTap: () => _jumpToDate(now),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.surfaceSecondary,
                          ),
                          child: Text(
                            '今',
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 10.8,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              _CalendarNavIconBtn(
                key: const Key('moments_calendar_next_month'),
                icon: Icons.chevron_right_rounded,
                semanticLabel: '下一个月',
                theme: theme,
                onTap: () => _shiftMonth(1),
              ),
              const SizedBox(width: 6),
              SpringPressable(
                key: const Key('moments_calendar_only_photos_toggle'),
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() => _onlyPhotoDays = !_onlyPhotoDays);
                },
                borderRadius: 999,
                rippleColor: theme.accent,
                child: AnimatedContainer(
                  duration: AppMotion.reduceMotionOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 8 : 9.5,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: _onlyPhotoDays
                        ? theme.controlActiveBg
                        : theme.surfaceSecondary.withValues(alpha: 0.78),
                    border: Border.all(
                      color: _onlyPhotoDays
                          ? theme.controlActiveBg
                          : theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: Text(
                    '仅看有照',
                    style: ThemeTypography.metaStyle(
                      color: _onlyPhotoDays
                          ? theme.controlActiveFg
                          : theme.textSecondary,
                      fontSize: 11,
                      fontWeight:
                          _onlyPhotoDays ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 星期表头
          Row(
            children: const <String>['一', '二', '三', '四', '五', '六', '日']
                .map(
                  (weekday) => Expanded(
                    child: Center(
                      child: Text(
                        weekday,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                )
                .toList(growable: false),
          ),
          const SizedBox(height: 6),

          // 月视图 7 列网格
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: totalCells,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              crossAxisSpacing: 4,
              mainAxisSpacing: 5,
              childAspectRatio: 0.92,
            ),
            itemBuilder: (context, index) {
              final dayNumber = index - leadingEmpty + 1;
              if (dayNumber < 1 || dayNumber > daysInMonth) {
                return const SizedBox.shrink();
              }
              final date = DateTime(
                _displayMonth.year,
                _displayMonth.month,
                dayNumber,
              );
              final key = _formatDateKey(date);
              final dayEntries =
                  entriesByDate[key] ?? const <LibraryPhotoEntry>[];
              final hasPhotos = dayEntries.isNotEmpty;
              final hasAnniversary = monthAnniversaries.containsKey(key);
              final isSelected = key == selectedKey;
              final isToday =
                  date.year == now.year &&
                  date.month == now.month &&
                  date.day == now.day;

              if (_onlyPhotoDays && !hasPhotos && !hasAnniversary) {
                return Center(
                  child: Text(
                    '$dayNumber',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary.withValues(alpha: 0.28),
                      fontSize: 11,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                );
              }

              return _CalendarDayCell(
                dayNumber: dayNumber,
                dateKey: key,
                entries: dayEntries,
                hasAnniversary: hasAnniversary,
                isSelected: isSelected,
                isToday: isToday,
                theme: theme,
                screenWidth: screenWidth,
                dpr: dpr,
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() => _selectedDate = date);
                },
              );
            },
          ),

          if (_onlyPhotoDays &&
              monthPhotoDayCount == 0 &&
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
                    horizontal: 12,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.surfaceSecondary,
                  ),
                  child: Text(
                    '本月暂无照片 · 跳到最近有照月份（${latestPhotoDate.year}.${latestPhotoDate.month.toString().padLeft(2, '0')}）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 11.2,
                      fontWeight: FontWeight.w500,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ),
              ),
            ),
          ],

          const SizedBox(height: 12),
          Divider(height: 1, color: theme.dividerColor),
          const SizedBox(height: 11),

          // 选中日期下方展开：当天照片胶片横带 + 「放映这一天」轻按钮
          _buildSelectedDayStrip(
            theme: theme,
            screenWidth: screenWidth,
            dpr: dpr,
            selectedKey: selectedKey,
            dayEntries: selectedDayEntries,
            anniversaryTitles: selectedDayAnniversaries,
          ),
        ],
      ),
    );
  }

  Widget _buildSelectedDayStrip({
    required AdaptivePhotoTheme theme,
    required double screenWidth,
    required double dpr,
    required String selectedKey,
    required List<LibraryPhotoEntry> dayEntries,
    required List<String> anniversaryTitles,
  }) {
    final lunar = LunarCalendar.solarToLunar(_selectedDate);
    final lunarText = lunar != null ? lunar.formatChinese(withPrefix: false) : '';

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
                      fontSize: 13.2,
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
                      fontSize: 11.4,
                      fontWeight: anniversaryTitles.isNotEmpty
                          ? FontWeight.w500
                          : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            if (dayEntries.isNotEmpty) ...<Widget>[
              const SizedBox(width: 8),
              SpringPressable(
                key: const Key('moments_play_day_btn'),
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  widget.onPlayDayEntries(selectedKey, dayEntries);
                },
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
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
                        size: 14,
                        color: theme.controlActiveFg,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '放映这一天',
                        style: ThemeTypography.metaStyle(
                          color: theme.controlActiveFg,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
        if (dayEntries.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          SizedBox(
            height: 76,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: dayEntries.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final entry = dayEntries[index];
                return Semantics(
                  button: true,
                  label: '查看 ${entry.photo.caption.isNotEmpty ? entry.photo.caption : selectedKey} 照片',
                  child: SpringPressable(
                    key: ValueKey<String>(
                      'moments_day_strip_photo_${entry.photo.id}',
                    ),
                    onTap: () => widget.onOpenPhotoEntries(dayEntries, index),
                    borderRadius: 12,
                    pressedScale: 0.96,
                    rippleColor: theme.accent,
                    child: Container(
                      width: 72,
                      height: 76,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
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
                                  color: const Color(0xB81E1B18),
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
      ],
    );
  }
}

class _CalendarNavIconBtn extends StatelessWidget {
  const _CalendarNavIconBtn({
    super.key,
    required this.icon,
    required this.semanticLabel,
    required this.theme,
    required this.onTap,
  });

  final IconData icon;
  final String semanticLabel;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: theme.surfaceSecondary.withValues(alpha: 0.8),
          ),
          child: Icon(icon, size: 18, color: theme.textPrimary),
        ),
      ),
    );
  }
}

class _CalendarDayCell extends StatelessWidget {
  const _CalendarDayCell({
    required this.dayNumber,
    required this.dateKey,
    required this.entries,
    required this.hasAnniversary,
    required this.isSelected,
    required this.isToday,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
  });

  final int dayNumber;
  final String dateKey;
  final List<LibraryPhotoEntry> entries;
  final bool hasAnniversary;
  final bool isSelected;
  final bool isToday;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasPhotos = entries.isNotEmpty;
    final cover = hasPhotos ? entries.first.photo : null;
    final extraCount = entries.length - 1;

    final Color borderColor = isSelected
        ? theme.controlActiveBg
        : (hasAnniversary
            ? theme.accent
            : (isToday
                ? theme.accent.withValues(alpha: 0.45)
                : Colors.transparent));
    final double borderWidth = isSelected
        ? 1.6
        : (hasAnniversary ? 1.5 : (isToday ? 1.0 : 0.0));

    return Semantics(
      button: true,
      selected: isSelected,
      label: '$dateKey${hasPhotos ? '，${entries.length}张照片' : ''}${hasAnniversary ? '，纪念日' : ''}',
      child: GestureDetector(
        key: ValueKey<String>('moments_day_cell_$dateKey'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            color: !hasPhotos
                ? (isSelected
                    ? theme.controlActiveBg
                    : (isToday
                        ? theme.accent.withValues(
                            alpha: theme.isLight ? 0.10 : 0.20,
                          )
                        : Colors.transparent))
                : theme.surfaceSecondary,
            border: borderWidth > 0
                ? Border.all(color: borderColor, width: borderWidth)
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
                  ),
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => ColoredBox(
                    color: theme.surfaceSecondary,
                  ),
                ),
                const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Color(0x521E1B18),
                          Color(0x181E1B18),
                          Color(0x661E1B18),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
              Align(
                alignment: hasPhotos ? Alignment.topLeft : Alignment.center,
                child: Padding(
                  padding: hasPhotos
                      ? const EdgeInsets.only(left: 4, top: 2.5)
                      : EdgeInsets.zero,
                  child: Text(
                    '$dayNumber',
                    style: ThemeTypography.metaStyle(
                      color: hasPhotos
                          ? Colors.white
                          : (isSelected
                              ? theme.controlActiveFg
                              : (hasAnniversary || isToday
                                  ? theme.accent
                                  : theme.textPrimary)),
                      fontSize: hasPhotos ? 10.5 : 12.0,
                      fontWeight: (isSelected || isToday || hasPhotos)
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ),
              ),
              if (hasPhotos && extraCount > 0)
                Positioned(
                  right: 2.5,
                  bottom: 2.5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3.5,
                      vertical: 0.5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(5),
                      color: const Color(0xCC1F1C19),
                    ),
                    child: Text(
                      '+$extraCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 8.8,
                        fontWeight: FontWeight.w600,
                        fontFeatures: ThemeTypography.tabularFigures,
                      ),
                    ),
                  ),
                ),
              if (hasAnniversary)
                Positioned(
                  top: 3,
                  right: 3,
                  child: Container(
                    width: 5.5,
                    height: 5.5,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.accent,
                      border: hasPhotos
                          ? Border.all(color: Colors.white, width: 0.8)
                          : null,
                    ),
                  ),
                ),
            ],
          ),
        ),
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
    return SpringPressable(
      key: tileKey,
      onTap: onTap,
      borderRadius: theme.cardRadius - 4,
      pressedScale: 0.98,
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(13, 13, 13, 13),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(theme.cardRadius - 4),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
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
            const SizedBox(height: 11),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.bodyStyle(
                color: theme.textPrimary,
                fontSize: 13.8,
                fontWeight: FontWeight.w600,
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
    );
  }
}
