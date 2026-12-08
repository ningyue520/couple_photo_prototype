import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/library_query_selector.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 自然语活字筛选句中的「瞬间维度」选项。
enum InlinePhraseMoment {
  all('all', '全部瞬间', Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
  mutualLove(
    'mutual_love',
    '双人挚爱',
    Icons.favorite_border_rounded,
    Icons.favorite_rounded,
  ),
  couplePhoto(
    'couple_photo',
    '双人合照',
    Icons.people_outline_rounded,
    Icons.people_rounded,
  ),
  withVoice(
    'with_voice',
    '有留声',
    Icons.graphic_eq_rounded,
    Icons.graphic_eq_rounded,
  ),
  withWhisper(
    'with_whisper',
    '有悄悄话',
    Icons.chat_bubble_outline_rounded,
    Icons.chat_bubble_rounded,
  ),
  motion(
    'motion',
    '实况动图',
    Icons.motion_photos_on_outlined,
    Icons.motion_photos_on_rounded,
  );

  const InlinePhraseMoment(
    this.storageKey,
    this.label,
    this.icon,
    this.activeIcon,
  );

  final String storageKey;
  final String label;
  final IconData icon;
  final IconData activeIcon;

  /// 根据是否处于双人配对态返回自然语义文案（默认 `isPaired: true` 100% 向后兼容）。
  String labelFor({bool isPaired = true}) {
    if (isPaired) return label;
    return switch (this) {
      InlinePhraseMoment.mutualLove => '心动精选',
      InlinePhraseMoment.couplePhoto => '合照瞬间',
      _ => label,
    };
  }
}

/// 自然语活字筛选句的 3 枚可点选词槽标识。
enum InlinePhraseSlot {
  year('year', '年份'),
  location('location', '地点'),
  moment('moment', '瞬间');

  const InlinePhraseSlot(this.slotKey, this.label);

  final String slotKey;
  final String label;
}

/// 自然语活字筛选句的不可变组合状态。
@immutable
class InlinePhraseFilter {
  const InlinePhraseFilter({
    this.year,
    this.location,
    this.moment = InlinePhraseMoment.all,
  });

  static const InlinePhraseFilter empty = InlinePhraseFilter();

  final int? year;
  final String? location;
  final InlinePhraseMoment moment;

  bool get isEmpty =>
      year == null &&
      (location == null || location!.trim().isEmpty) &&
      moment == InlinePhraseMoment.all;

  bool get isNotEmpty => !isEmpty;

  int get activeCount {
    var count = 0;
    if (year != null) count++;
    if (location != null && location!.trim().isNotEmpty) count++;
    if (moment != InlinePhraseMoment.all) count++;
    return count;
  }

  InlinePhraseFilter copyWith({
    int? year,
    bool clearYear = false,
    String? location,
    bool clearLocation = false,
    InlinePhraseMoment? moment,
  }) {
    final String? nextLocation = clearLocation
        ? null
        : (location ?? this.location);
    final String? normalizedLocation =
        (nextLocation == null || nextLocation.trim().isEmpty)
        ? null
        : nextLocation.trim();
    return InlinePhraseFilter(
      year: clearYear ? null : (year ?? this.year),
      location: normalizedLocation,
      moment: moment ?? this.moment,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is InlinePhraseFilter &&
        other.year == year &&
        other.location == location &&
        other.moment == moment;
  }

  @override
  int get hashCode => Object.hash(year, location, moment);
}

/// 单个活字候选项及其对应的真实公开照片计数。
@immutable
class InlinePhraseOption<T> {
  const InlinePhraseOption({
    required this.value,
    required this.label,
    required this.count,
  });

  final T value;
  final String label;
  final int count;
}

/// 从公开活跃图库单遍离线提取的自然语候选目录（严格排除回收站与暗室）。
@immutable
class InlinePhraseCatalog {
  const InlinePhraseCatalog({
    required this.yearOptions,
    required this.locationOptions,
    required this.totalPublicPhotoCount,
    this.isPaired = true,
  });

  static const InlinePhraseCatalog empty = InlinePhraseCatalog(
    yearOptions: <InlinePhraseOption<int?>>[
      InlinePhraseOption<int?>(value: null, label: '全部年份', count: 0),
    ],
    locationOptions: <InlinePhraseOption<String?>>[
      InlinePhraseOption<String?>(value: null, label: '全部地点', count: 0),
    ],
    totalPublicPhotoCount: 0,
  );

  static final RegExp _fourDigitYearPattern = RegExp(r'(19\d{2}|20\d{2}|2100)');

  final List<InlinePhraseOption<int?>> yearOptions;
  final List<InlinePhraseOption<String?>> locationOptions;
  final int totalPublicPhotoCount;

  /// 是否处于双人配对态；为 `false` 时将「双人挚爱 / 双人合照」温和切换为「心动精选 / 合照瞬间」。
  final bool isPaired;

  /// 解析瞬间维度在双人/单人态下的自然语义展示文案。
  static String momentLabel(
    InlinePhraseMoment moment, {
    bool isPaired = true,
  }) => moment.labelFor(isPaired: isPaired);

  /// 解析照片所属年份（优先使用可信拍摄日期，次选 dateLabel 四位年份与拍摄时间戳）。
  static int? resolvePhotoYear(PhotoItem photo) {
    final resolved = LibraryQuerySelector.resolveMemoryDate(photo);
    if (resolved != null && resolved.year >= 1990 && resolved.year <= 2100) {
      return resolved.year;
    }
    final labelMatch = _fourDigitYearPattern.firstMatch(photo.dateLabel.trim());
    if (labelMatch != null) {
      final parsed = int.tryParse(labelMatch.group(1)!);
      if (parsed != null && parsed >= 1990 && parsed <= 2100) {
        return parsed;
      }
    }
    final ts = photo.effectiveTakenAtMs;
    if (ts > 0) {
      final year = DateTime.fromMillisecondsSinceEpoch(ts).year;
      if (year >= 1990 && year <= 2100) {
        return year;
      }
    }
    return null;
  }

  /// 解析照片展示地点（优先 location，其次离线反解析 resolvedCity）。
  static String? resolvePhotoLocation(PhotoItem photo) {
    final loc = photo.location.trim();
    if (loc.isNotEmpty) return loc;
    final city = photo.resolvedCity?.trim() ?? '';
    if (city.isNotEmpty) return city;
    return null;
  }

  /// 单遍 O(N) 离线提取公开活跃照片的年份与地点目录。
  factory InlinePhraseCatalog.extract({
    required Iterable<LibraryPhotoEntry> orderedEntries,
    Set<String> trashedPhotoIds = const <String>{},
    bool isPaired = true,
  }) {
    var total = 0;
    final yearCounts = <int, int>{};
    final locationCounts = <String, int>{};
    final locationLatestTs = <String, int>{};

    for (final entry in orderedEntries) {
      final photo = entry.photo;
      if (trashedPhotoIds.contains(photo.id)) continue;
      if (!LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
        continue;
      }
      total++;
      final year = resolvePhotoYear(photo);
      if (year != null) {
        yearCounts[year] = (yearCounts[year] ?? 0) + 1;
      }
      final loc = resolvePhotoLocation(photo);
      if (loc != null) {
        locationCounts[loc] = (locationCounts[loc] ?? 0) + 1;
        final ts = photo.effectiveTakenAtMs;
        final prev = locationLatestTs[loc] ?? -1;
        if (ts > prev) {
          locationLatestTs[loc] = ts;
        }
      }
    }

    final sortedYears = yearCounts.keys.toList(growable: false)
      ..sort((a, b) => b.compareTo(a));
    final sortedLocations = locationCounts.keys.toList(growable: false)
      ..sort((a, b) {
        final countCmp = (locationCounts[b] ?? 0).compareTo(
          locationCounts[a] ?? 0,
        );
        if (countCmp != 0) return countCmp;
        final tsCmp = (locationLatestTs[b] ?? 0).compareTo(
          locationLatestTs[a] ?? 0,
        );
        if (tsCmp != 0) return tsCmp;
        return a.compareTo(b);
      });

    return InlinePhraseCatalog(
      yearOptions: List<InlinePhraseOption<int?>>.unmodifiable(
        <InlinePhraseOption<int?>>[
          InlinePhraseOption<int?>(value: null, label: '全部年份', count: total),
          for (final y in sortedYears)
            InlinePhraseOption<int?>(
              value: y,
              label: '$y年',
              count: yearCounts[y] ?? 0,
            ),
        ],
      ),
      locationOptions: List<InlinePhraseOption<String?>>.unmodifiable(
        <InlinePhraseOption<String?>>[
          InlinePhraseOption<String?>(
            value: null,
            label: '全部地点',
            count: total,
          ),
          for (final loc in sortedLocations)
            InlinePhraseOption<String?>(
              value: loc,
              label: loc,
              count: locationCounts[loc] ?? 0,
            ),
        ],
      ),
      totalPublicPhotoCount: total,
      isPaired: isPaired,
    );
  }

  /// 校验单张照片是否命中当前自然语活字筛选条件。
  static bool matchesPhoto(
    PhotoItem photo,
    InlinePhraseFilter filter, {
    required bool Function(PhotoItem photo) isMutualLove,
    required bool Function(PhotoItem photo) hasVoice,
    required bool Function(PhotoItem photo) hasWhisper,
    bool Function(PhotoItem photo)? isCouplePhoto,
  }) {
    if (filter.isEmpty) return true;
    if (filter.year != null && resolvePhotoYear(photo) != filter.year) {
      return false;
    }
    final targetLoc = filter.location?.trim();
    if (targetLoc != null && targetLoc.isNotEmpty) {
      final photoLoc = photo.location.trim();
      final resolvedCity = photo.resolvedCity?.trim() ?? '';
      if (photoLoc != targetLoc && resolvedCity != targetLoc) {
        return false;
      }
    }
    return switch (filter.moment) {
      InlinePhraseMoment.all => true,
      InlinePhraseMoment.mutualLove => isMutualLove(photo),
      InlinePhraseMoment.couplePhoto =>
        (isCouplePhoto ?? (PhotoItem p) => p.isCouplePhoto)(photo),
      InlinePhraseMoment.withVoice => hasVoice(photo),
      InlinePhraseMoment.withWhisper => hasWhisper(photo),
      InlinePhraseMoment.motion => photo.isMotion,
    };
  }
}

/// V11.5 模块 A：回忆检索「自然语活字筛选句」纯 Flutter 原生组件。
///
/// - 中文自然语结构：`翻看 [全部年份 / 2025年…] 在 [全部地点 / 京都…] 拍下的 [全部瞬间 / 双人挚爱 / 双人合照 / 有留声 / 有悄悄话 / 实况动图] 回忆`；
/// - 极简零误触交互：单点整个活字胶囊即直接展开/收起清爽贴靠候选列表，一站式直选任意条件，消除“点文字循环 + 点小箭头展开”双小热区误触；
/// - 活字平滑变形：`AnimatedSize` + `AnimatedSwitcher` 临界阻尼变宽重排居中，`AppMotion.reduceMotionOf(context)` 下瞬切无过冲；
/// - 双端零溢出：平板宽幅居中舒展，手机与 `320×568 @1.5x` 极端窄屏通过 `Wrap(alignment: WrapAlignment.center)` + `ConstrainedBox` 限宽省略优雅折行。
class InlinePhraseFilterBar extends StatefulWidget {
  const InlinePhraseFilterBar({
    super.key,
    required this.theme,
    required this.value,
    required this.catalog,
    required this.matchedCount,
    required this.onChanged,
    this.momentCounts,
    this.isTabletWide = false,
    this.hasExternalFilter = false,
    this.isPaired = true,
    this.onResetAll,
  });

  final AdaptivePhotoTheme theme;
  final InlinePhraseFilter value;
  final InlinePhraseCatalog catalog;
  final int matchedCount;
  final ValueChanged<InlinePhraseFilter> onChanged;
  final Map<InlinePhraseMoment, int>? momentCounts;
  final bool isTabletWide;
  final bool hasExternalFilter;

  /// 是否处于双人配对态（默认 `true` 向后兼容；单人态设为 `false` 自动切换温和单人语义文案）。
  final bool isPaired;
  final VoidCallback? onResetAll;

  @override
  State<InlinePhraseFilterBar> createState() => _InlinePhraseFilterBarState();
}

class _InlinePhraseFilterBarState extends State<InlinePhraseFilterBar> {
  InlinePhraseSlot? _expandedSlot;

  void _togglePicker(InlinePhraseSlot slot) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _expandedSlot = _expandedSlot == slot ? null : slot;
    });
  }

  void _selectYear(int? year) {
    V3HapticsBridge.trigger('light_tap');
    setState(() => _expandedSlot = null);
    widget.onChanged(
      year == null
          ? widget.value.copyWith(clearYear: true)
          : widget.value.copyWith(year: year),
    );
  }

  void _selectLocation(String? location) {
    V3HapticsBridge.trigger('light_tap');
    setState(() => _expandedSlot = null);
    widget.onChanged(
      location == null
          ? widget.value.copyWith(clearLocation: true)
          : widget.value.copyWith(location: location),
    );
  }

  void _selectMoment(InlinePhraseMoment moment) {
    V3HapticsBridge.trigger('light_tap');
    setState(() => _expandedSlot = null);
    widget.onChanged(widget.value.copyWith(moment: moment));
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final isWide = widget.isTabletWide;
    final Duration animDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 260);
    final Curve animCurve = reduceMotion ? Curves.linear : AppMotion.swapCurve;

    return LayoutBuilder(
      builder: (context, constraints) {
        final Size screenSize = MediaQuery.sizeOf(context);
        final double availWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : screenSize.width;
        final bool isNarrow = availWidth < 340.0;
        final bool isCompactScreen = !isWide &&
            (isNarrow || screenSize.height < 620.0);
        final double phraseFontSize = isWide
            ? (availWidth >= 760.0 ? 17.5 : 15.8)
            : (isCompactScreen ? 12.2 : 13.5);
        final double chipFontSize = isWide
            ? (availWidth >= 760.0 ? 18.0 : 16.0)
            : (isCompactScreen ? 12.6 : 14.2);
        final double chipIconSize = isWide
            ? (availWidth >= 760.0 ? 17.5 : 16.0)
            : (isCompactScreen ? 13.0 : 14.8);
        final double maxChipWidth = math.max(
          92.0,
          math.min(
            availWidth - 12.0,
            isWide ? 248.0 : (isCompactScreen ? 156.0 : 200.0),
          ),
        );
        final double momentPrefixReserve = isWide
            ? 68.0
            : (isCompactScreen ? 52.0 : 58.0);
        final double momentMaxChipWidth = math.max(
          86.0,
          math.min(maxChipWidth, availWidth - momentPrefixReserve),
        );

        final TextStyle phraseWordStyle = ThemeTypography.bodyStyle(
          color: theme.textSecondary.withValues(alpha: 0.88),
          fontSize: phraseFontSize,
          fontWeight: FontWeight.w400,
          height: 1.32,
          letterSpacing: 0.15,
        );

        final String yearLabel = widget.value.year == null
            ? '全部年份'
            : '${widget.value.year}年';
        final String locationLabel =
            (widget.value.location == null ||
                widget.value.location!.trim().isEmpty)
            ? '全部地点'
            : widget.value.location!.trim();
        final InlinePhraseMoment moment = widget.value.moment;
        final bool effectivePaired = widget.isPaired && widget.catalog.isPaired;
        final String momentLabel = moment.labelFor(isPaired: effectivePaired);

        final Color momentIconColor = moment == InlinePhraseMoment.mutualLove
            ? theme.roseInk
            : (moment == InlinePhraseMoment.all
                  ? theme.textSecondary
                  : theme.accent);

        return Column(
          key: const Key('inline_phrase_filter_bar'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _buildMaybeAnimatedSize(
              reduceMotion: reduceMotion,
              duration: animDuration,
              curve: animCurve,
              alignment: Alignment.topCenter,
              child: Center(
                child: Wrap(
                  key: const Key('inline_phrase_sentence'),
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: isWide ? 8 : (isCompactScreen ? 4 : 6),
                  runSpacing: isWide ? 4 : (isCompactScreen ? 1 : 2),
                  children: <Widget>[
                    Text('翻看', style: phraseWordStyle),
                    _InlineMorphPhraseChip(
                      slotKey: const Key('inline_phrase_slot_year'),
                      pickerTriggerKey: const Key(
                        'inline_phrase_picker_trigger_year',
                      ),
                      semanticLabel: '年份筛选：$yearLabel，轻点展开选择列表',
                      theme: theme,
                      label: yearLabel,
                      useMonoNumeral: widget.value.year != null,
                      icon: Icons.calendar_today_rounded,
                      iconColor: widget.value.year != null
                          ? theme.accent
                          : theme.textSecondary,
                      isActive: widget.value.year != null,
                      isExpanded: _expandedSlot == InlinePhraseSlot.year,
                      fontSize: chipFontSize,
                      iconSize: chipIconSize,
                      maxWidth: maxChipWidth,
                      isWide: isWide,
                      isCompact: isCompactScreen,
                      reduceMotion: reduceMotion,
                      onTap: () => _togglePicker(InlinePhraseSlot.year),
                    ),
                    Text('在', style: phraseWordStyle),
                    _InlineMorphPhraseChip(
                      slotKey: const Key('inline_phrase_slot_location'),
                      pickerTriggerKey: const Key(
                        'inline_phrase_picker_trigger_location',
                      ),
                      semanticLabel: '地点筛选：$locationLabel，轻点展开选择列表',
                      theme: theme,
                      label: locationLabel,
                      icon: Icons.place_outlined,
                      iconColor: widget.value.location != null
                          ? theme.accent
                          : theme.textSecondary,
                      isActive: widget.value.location != null,
                      isExpanded: _expandedSlot == InlinePhraseSlot.location,
                      fontSize: chipFontSize,
                      iconSize: chipIconSize,
                      maxWidth: maxChipWidth,
                      isWide: isWide,
                      isCompact: isCompactScreen,
                      reduceMotion: reduceMotion,
                      onTap: () => _togglePicker(InlinePhraseSlot.location),
                    ),
                    // 将「拍下的」与瞬间胶囊轻编组，防止手机换行时孤词悬垂首行末尾
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: availWidth),
                      child: Row(
                        key: const Key('inline_phrase_moment_group'),
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          Text('拍下的', style: phraseWordStyle),
                          SizedBox(width: isWide ? 8 : (isCompactScreen ? 4 : 6)),
                          Flexible(
                            child: _InlineMorphPhraseChip(
                              slotKey: const Key('inline_phrase_slot_moment'),
                              pickerTriggerKey: const Key(
                                'inline_phrase_picker_trigger_moment',
                              ),
                              semanticLabel:
                                  '瞬间筛选：$momentLabel，轻点展开选择列表',
                              theme: theme,
                              label: momentLabel,
                              icon: moment == InlinePhraseMoment.all
                                  ? moment.icon
                                  : moment.activeIcon,
                              iconColor: momentIconColor,
                              isActive: moment != InlinePhraseMoment.all,
                              isExpanded:
                                  _expandedSlot == InlinePhraseSlot.moment,
                              fontSize: chipFontSize,
                              iconSize: chipIconSize,
                              maxWidth: momentMaxChipWidth,
                              isWide: isWide,
                              isCompact: isCompactScreen,
                              reduceMotion: reduceMotion,
                              onTap: () =>
                                  _togglePicker(InlinePhraseSlot.moment),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text('回忆', style: phraseWordStyle),
                  ],
                ),
              ),
            ),
            _buildMaybeAnimatedSize(
              reduceMotion: reduceMotion,
              duration: animDuration,
              curve: animCurve,
              alignment: Alignment.topCenter,
              child: AnimatedSwitcher(
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                switchInCurve: animCurve,
                switchOutCurve: Curves.easeOut,
                transitionBuilder: (child, animation) {
                  if (reduceMotion) return child;
                  return FadeTransition(opacity: animation, child: child);
                },
                child: _expandedSlot == null
                    ? const SizedBox.shrink(key: ValueKey<String>('picker_none'))
                    : Padding(
                        key: ValueKey<String>(
                          'picker_${_expandedSlot!.slotKey}',
                        ),
                        padding: EdgeInsets.only(top: isWide ? 10 : 8),
                        child: _buildAnchoredPicker(
                          slot: _expandedSlot!,
                          theme: theme,
                          availWidth: availWidth,
                          isWide: isWide,
                          reduceMotion: reduceMotion,
                        ),
                      ),
              ),
            ),
            SizedBox(height: isWide ? 10 : (isCompactScreen ? 4.5 : 7)),
            _buildCountSummaryRow(
              theme: theme,
              isWide: isWide,
              isCompact: isCompactScreen,
            ),
          ],
        );
      },
    );
  }

  Widget _buildCountSummaryRow({
    required AdaptivePhotoTheme theme,
    required bool isWide,
    required bool isCompact,
  }) {
    final bool canReset = widget.value.isNotEmpty || widget.hasExternalFilter;
    final TextStyle hintStyle = ThemeTypography.editorialCaptionStyle(
      color: theme.textSecondary,
      fontSize: isWide ? 12.6 : (isCompact ? 10.6 : 11.8),
      height: 1.3,
    );
    final TextStyle monoCountStyle = ThemeTypography.monoMetaStyle(
      color: widget.value.isNotEmpty ? theme.accent : theme.textPrimary,
      fontSize: isWide ? 12.8 : (isCompact ? 10.8 : 12.0),
      fontWeight: FontWeight.w600,
    );

    return Center(
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        runSpacing: 3,
        children: <Widget>[
          Text.rich(
            key: const Key('inline_phrase_count_summary'),
            TextSpan(
              style: hintStyle,
              children: <InlineSpan>[
                TextSpan(
                  text: isCompact
                      ? '点词组选条件 · 已找到 '
                      : '轻点任意词组展开选择 · 已找到 ',
                ),
                TextSpan(
                  text: '${widget.matchedCount}',
                  style: monoCountStyle,
                ),
                const TextSpan(text: ' 张回忆'),
              ],
            ),
            textAlign: TextAlign.center,
          ),
          if (canReset)
            Semantics(
              button: true,
              label: '清空活字与筛选条件',
              child: Listener(
                behavior: HitTestBehavior.opaque,
                child: SpringPressable(
                  key: const Key('inline_phrase_reset_btn'),
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() => _expandedSlot = null);
                    if (widget.onResetAll != null) {
                      widget.onResetAll!();
                    } else {
                      widget.onChanged(InlinePhraseFilter.empty);
                    }
                  },
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Center(
                      widthFactor: 1.0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        child: Text(
                          '清空筛选',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: isWide ? 11.5 : 10.8,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAnchoredPicker({
    required InlinePhraseSlot slot,
    required AdaptivePhotoTheme theme,
    required double availWidth,
    required bool isWide,
    required bool reduceMotion,
  }) {
    final double maxOptionWidth = math.max(
      96.0,
      math.min(availWidth - 40.0, isWide ? 220.0 : 180.0),
    );

    final List<Widget> optionChips;
    final int optionCount;
    switch (slot) {
      case InlinePhraseSlot.year:
        final options = widget.catalog.yearOptions;
        optionCount = options.length;
        optionChips = <Widget>[
          for (final opt in options)
            _AnchoredOptionPill(
              key: ValueKey<String>(
                'inline_phrase_option_year_${opt.value ?? 'all'}',
              ),
              theme: theme,
              label: opt.label,
              count: opt.count,
              selected: widget.value.year == opt.value,
              maxWidth: maxOptionWidth,
              useMonoLabel: opt.value != null,
              reduceMotion: reduceMotion,
              onTap: () => _selectYear(opt.value),
            ),
        ];
      case InlinePhraseSlot.location:
        final options = widget.catalog.locationOptions;
        optionCount = options.length;
        optionChips = <Widget>[
          for (final opt in options)
            _AnchoredOptionPill(
              key: ValueKey<String>(
                'inline_phrase_option_location_${opt.value ?? 'all'}',
              ),
              theme: theme,
              label: opt.label,
              count: opt.count,
              selected: widget.value.location == opt.value,
              maxWidth: maxOptionWidth,
              reduceMotion: reduceMotion,
              onTap: () => _selectLocation(opt.value),
            ),
        ];
      case InlinePhraseSlot.moment:
        const moments = InlinePhraseMoment.values;
        final bool effectivePaired = widget.isPaired && widget.catalog.isPaired;
        optionCount = moments.length;
        optionChips = <Widget>[
          for (final m in moments)
            _AnchoredOptionPill(
              key: ValueKey<String>('inline_phrase_option_moment_${m.storageKey}'),
              theme: theme,
              label: m.labelFor(isPaired: effectivePaired),
              icon: widget.value.moment == m ? m.activeIcon : m.icon,
              count: widget.momentCounts?[m],
              selected: widget.value.moment == m,
              maxWidth: maxOptionWidth,
              reduceMotion: reduceMotion,
              onTap: () => _selectMoment(m),
            ),
        ];
    }

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: isWide ? 660.0 : availWidth,
        ),
        child: OpticalSurfaceCard(
          key: const Key('inline_phrase_anchored_picker'),
          theme: theme,
          borderRadius: 18,
          compact: true,
          elevation: 0.85,
          borderWidth: 0.6,
          color: theme.pack.glassFillElevated,
          padding: EdgeInsets.fromLTRB(
            isWide ? 14 : 11,
            2,
            isWide ? 4 : 2,
            11,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        style: ThemeTypography.editorialCaptionStyle(
                          color: theme.textSecondary,
                          fontSize: 11.4,
                          fontWeight: FontWeight.w500,
                        ),
                        children: <InlineSpan>[
                          TextSpan(text: '直选${slot.label} · 共 '),
                          TextSpan(
                            text: '$optionCount',
                            style: ThemeTypography.monoMetaStyle(
                              color: theme.textPrimary,
                              fontSize: 11.4,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const TextSpan(text: ' 项'),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '收起选择列表',
                    child: GestureDetector(
                      key: const Key('inline_phrase_picker_close_btn'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() => _expandedSlot = null);
                      },
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: Icon(
                            Icons.close_rounded,
                            size: 15,
                            color: theme.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 132),
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Wrap(
                    alignment: isWide
                        ? WrapAlignment.center
                        : WrapAlignment.start,
                    spacing: 7,
                    runSpacing: 7,
                    children: optionChips,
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

/// 单个可平滑变宽重排的活字内联胶囊：
/// - 整个胶囊统一为一个饱满触控热区，轻点即直接展开/收起贴靠候选列表（告别双小热区误触）；
/// - 保留 `pickerTriggerKey` 兼容既有测试锚点，同时无固定高度限制防 1.5x~2.0x 大字号裁切；
/// - 使用 `AnimatedSize` + `AnimatedSwitcher` 实现临界阻尼平滑变宽（`reduceMotion` 下无过冲瞬切）。
class _InlineMorphPhraseChip extends StatelessWidget {
  const _InlineMorphPhraseChip({
    required this.slotKey,
    required this.pickerTriggerKey,
    required this.semanticLabel,
    required this.theme,
    required this.label,
    required this.icon,
    required this.iconColor,
    required this.isActive,
    required this.isExpanded,
    required this.fontSize,
    required this.iconSize,
    required this.maxWidth,
    required this.isWide,
    required this.isCompact,
    required this.reduceMotion,
    required this.onTap,
    this.useMonoNumeral = false,
  });

  final Key slotKey;
  final Key pickerTriggerKey;
  final String semanticLabel;
  final AdaptivePhotoTheme theme;
  final String label;
  final IconData icon;
  final Color iconColor;
  final bool isActive;
  final bool isExpanded;
  final double fontSize;
  final double iconSize;
  final double maxWidth;
  final bool isWide;
  final bool isCompact;
  final bool reduceMotion;
  final VoidCallback onTap;
  final bool useMonoNumeral;

  @override
  Widget build(BuildContext context) {
    final Duration sizeDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 280);
    final Duration switchDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 220);
    final Curve dampedCurve = reduceMotion
        ? Curves.linear
        : AppMotion.swapCurve;

    final Color chipBg = (isActive || isExpanded)
        ? theme.pack.glassFillElevated
        : theme.surfaceSecondary.withValues(
            alpha: theme.isLight ? 0.68 : 0.72,
          );
    final Color chipBorder = isExpanded
        ? theme.accent.withValues(alpha: theme.isLight ? 0.68 : 0.78)
        : (isActive
              ? theme.accent.withValues(alpha: theme.isLight ? 0.48 : 0.60)
              : theme.cardBorderColor.withValues(
                  alpha: theme.isLight ? 0.85 : 0.72,
                ));
    final double borderWidth = (isActive || isExpanded) ? 0.8 : 0.5;

    final TextStyle labelStyle = useMonoNumeral
        ? ThemeTypography.numeralStyle(
            color: theme.textPrimary,
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            height: 1.2,
            letterSpacing: 0.1,
          )
        : ThemeTypography.sectionHeadingStyle(
            color: theme.textPrimary,
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            height: 1.2,
            letterSpacing: 0.15,
          );

    final double hitMinHeight = isWide ? 44.0 : (isCompact ? 40.0 : 42.0);
    final double visualMinHeight = isWide ? 38.0 : (isCompact ? 32.0 : 36.0);

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxWidth,
        minHeight: hitMinHeight,
      ),
      child: Semantics(
        button: true,
        selected: isActive,
        expanded: isExpanded,
        label: semanticLabel,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          child: SpringPressable(
            key: slotKey,
            onTap: onTap,
            borderRadius: 999,
            rippleColor: theme.accent,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: maxWidth,
                minHeight: hitMinHeight,
              ),
              child: Center(
                widthFactor: 1.0,
                child: AnimatedContainer(
                  constraints: BoxConstraints(
                    maxWidth: maxWidth,
                    minHeight: visualMinHeight,
                  ),
                  duration: switchDuration,
                  curve: dampedCurve,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: chipBg,
                    border: Border.all(color: chipBorder, width: borderWidth),
                    boxShadow: (isActive || isExpanded)
                        ? theme.pack.opticalCardShadows(
                            compact: true,
                            elevation: 0.45,
                          )
                        : const <BoxShadow>[],
                  ),
                  child: OpticalRimOverlay(
                    theme: theme,
                    borderRadius: 999,
                    strokeWidth: 0.65,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        isWide ? 13 : (isCompact ? 8.5 : 10.5),
                        isWide ? 7.5 : (isCompact ? 4.5 : 6),
                        isWide ? 10 : (isCompact ? 7 : 8.5),
                        isWide ? 7.5 : (isCompact ? 4.5 : 6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          Flexible(
                            child: _buildMaybeAnimatedSize(
                              reduceMotion: reduceMotion,
                              duration: sizeDuration,
                              curve: dampedCurve,
                              alignment: Alignment.center,
                              child: AnimatedSwitcher(
                                duration: switchDuration,
                                reverseDuration: reduceMotion
                                    ? Duration.zero
                                    : const Duration(milliseconds: 150),
                                switchInCurve: dampedCurve,
                                switchOutCurve: Curves.easeOut,
                                layoutBuilder:
                                    (currentChild, previousChildren) {
                                      return Stack(
                                        alignment: Alignment.center,
                                        children: <Widget>[
                                          ...previousChildren,
                                          ?currentChild,
                                        ],
                                      );
                                    },
                                transitionBuilder: (child, animation) {
                                  if (reduceMotion) return child;
                                  final slide = Tween<Offset>(
                                    begin: const Offset(0.0, 0.16),
                                    end: Offset.zero,
                                  ).animate(animation);
                                  return FadeTransition(
                                    opacity: animation,
                                    child: SlideTransition(
                                      position: slide,
                                      child: child,
                                    ),
                                  );
                                },
                                child: Row(
                                  key: ValueKey<String>('$label|$isActive'),
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(icon, size: iconSize, color: iconColor),
                                    SizedBox(width: isWide ? 6 : 4.5),
                                    Flexible(
                                      child: Text(
                                        label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: labelStyle,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          SizedBox(width: isWide ? 4.5 : 3),
                          KeyedSubtree(
                            key: pickerTriggerKey,
                            child: AnimatedRotation(
                              turns: isExpanded ? 0.5 : 0.0,
                              duration: switchDuration,
                              curve: dampedCurve,
                              child: Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: isWide ? 16.5 : 14.5,
                                color: isExpanded
                                    ? theme.accent
                                    : theme.textSecondary.withValues(
                                        alpha: 0.82,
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
            ),
          ),
        ),
      ),
    );
  }
}

/// 避免 Flutter `AnimatedSize(duration: Duration.zero)` 在 `performLayout` 内同步触发
/// `markNeedsLayout` 断言；开启 `reduceMotion` 时直接透传子组件实现零延迟瞬切。
Widget _buildMaybeAnimatedSize({
  required bool reduceMotion,
  required Duration duration,
  required Curve curve,
  required AlignmentGeometry alignment,
  required Widget child,
}) {
  if (reduceMotion) return child;
  return AnimatedSize(
    duration: duration,
    curve: curve,
    alignment: alignment,
    child: child,
  );
}

class _AnchoredOptionPill extends StatelessWidget {
  const _AnchoredOptionPill({
    super.key,
    required this.theme,
    required this.label,
    required this.selected,
    required this.maxWidth,
    required this.reduceMotion,
    required this.onTap,
    this.count,
    this.icon,
    this.useMonoLabel = false,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final int? count;
  final IconData? icon;
  final bool selected;
  final double maxWidth;
  final bool useMonoLabel;
  final bool reduceMotion;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Duration duration = reduceMotion
        ? Duration.zero
        : AppMotion.quickSwitch;
    final Color fg = selected ? theme.controlActiveFg : theme.textPrimary;
    final Color metaFg = selected
        ? theme.controlActiveFg.withValues(alpha: 0.78)
        : theme.textSecondary;

    return Semantics(
      button: true,
      selected: selected,
      label: count != null ? '$label，$count 张' : label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.switchCurve,
            padding: const EdgeInsets.symmetric(horizontal: 10.5, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: selected ? theme.controlActiveBg : theme.surfaceSecondary,
              border: Border.all(
                color: selected ? theme.controlActiveBg : theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (selected) ...<Widget>[
                  Icon(Icons.check_rounded, size: 12.5, color: fg),
                  const SizedBox(width: 4),
                ] else if (icon != null) ...<Widget>[
                  Icon(icon, size: 12.5, color: theme.textSecondary),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: useMonoLabel
                        ? ThemeTypography.monoMetaStyle(
                            color: fg,
                            fontSize: 12.0,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          )
                        : ThemeTypography.metaStyle(
                            color: fg,
                            fontSize: 12.0,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                  ),
                ),
                if (count != null) ...<Widget>[
                  const SizedBox(width: 5),
                  Text(
                    '$count',
                    style: ThemeTypography.monoMetaStyle(
                      color: metaFg,
                      fontSize: 10.8,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
