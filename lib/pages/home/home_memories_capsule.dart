import 'package:material_ui/material_ui.dart';

import '../../services/album_library_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';
import '../../widgets/timeline_year_month_views.dart';

/// 首页「往年今日 / 相爱里程碑」单行紧凑液态玻璃时光胶囊（V12.3 F-09 增强）：
/// - 展开态：1–3 张静帧叠层小缩略图（0 照片里程碑态为纪念日星芒微徽章）+ 文案 + 制作明信片钮 + 放映钮 + 收起钮；
/// - 多年份回忆时在现有胶囊内部提供平滑横向年份切换条（无新增首页栏目、无强提醒）；
/// - 折叠态：极简微型单行胶囊条，支持随时重新展开；
/// - 严守 320dp / 360dp + 1.4x–1.5x 大字体零 `RenderFlex` 溢出。
class HomeMemoriesCapsule extends StatefulWidget {
  const HomeMemoriesCapsule({
    super.key,
    required this.payload,
    required this.dismissed,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTapCard,
    required this.onPlayTap,
    required this.onDismissTap,
    required this.onExpandTap,
    this.onCreatePostcardTap,
    this.entriesOverride,
  });

  final MemoriesCapsulePayload payload;
  final bool dismissed;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTapCard;
  final VoidCallback onPlayTap;
  final VoidCallback onDismissTap;
  final VoidCallback onExpandTap;

  /// F-09：选定当前（或所选年份的）往年今日照片，直达现有明信片编辑器。
  final ValueChanged<LibraryPhotoEntry>? onCreatePostcardTap;

  /// 可选隐私过滤后的可见条目（已排除隐藏/暗室/回收站/撤回照片）。
  final List<LibraryPhotoEntry>? entriesOverride;

  @override
  State<HomeMemoriesCapsule> createState() => _HomeMemoriesCapsuleState();
}

class _HomeMemoriesCapsuleState extends State<HomeMemoriesCapsule> {
  int? _selectedYear;

  IconData get _badgeIcon => switch (widget.payload.kind) {
    MemoriesCapsuleKind.onThisDay => Icons.history_rounded,
    MemoriesCapsuleKind.milestone => Icons.auto_awesome_rounded,
    MemoriesCapsuleKind.combined => Icons.auto_awesome_rounded,
  };

  List<LibraryPhotoEntry> get _effectiveEntries =>
      widget.entriesOverride ?? widget.payload.entries;

  List<({int year, List<LibraryPhotoEntry> entries})> _groupEntriesByYear(
    List<LibraryPhotoEntry> entries,
  ) {
    if (entries.isEmpty) {
      return const <({int year, List<LibraryPhotoEntry> entries})>[];
    }
    final byYear = <int, List<LibraryPhotoEntry>>{};
    for (final entry in entries) {
      final ym = TimelinePeriodAggregator.resolveStrictYearMonth(entry.photo);
      if (ym == null) continue;
      byYear.putIfAbsent(ym.year, () => <LibraryPhotoEntry>[]).add(entry);
    }
    final years = byYear.keys.toList(growable: false)
      ..sort((a, b) => b.compareTo(a));
    return years
        .map((y) => (year: y, entries: byYear[y]!))
        .toList(growable: false);
  }

  @override
  void didUpdateWidget(covariant HomeMemoriesCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    final groups = _groupEntriesByYear(_effectiveEntries);
    if (_selectedYear != null &&
        !groups.any((g) => g.year == _selectedYear)) {
      _selectedYear = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.dismissed) {
      return _buildCollapsedBar();
    }
    return _buildExpandedCard(context);
  }

  Widget _buildCollapsedBar() {
    final theme = widget.theme;
    final payload = widget.payload;
    return Semantics(
      button: true,
      label: '展开${payload.badgeLabel}，${payload.title}',
      child: SpringPressable(
        key: const Key('home_memories_capsule_collapsed'),
        onTap: widget.onExpandTap,
        borderRadius: 999,
        pressedScale: 0.985,
        rippleColor: theme.accent,
        child: OpticalSurfaceCard(
          theme: theme,
          borderRadius: 999,
          compact: true,
          color: theme.cardSurfaceBg,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            children: <Widget>[
              Icon(_badgeIcon, size: 14, color: theme.accent),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '${payload.badgeLabel} · ${payload.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: theme.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '展开',
                    style: ThemeTypography.metaStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: theme.accent,
                    ),
                  ),
                  const SizedBox(width: 1),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: theme.accent,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExpandedCard(BuildContext context) {
    final theme = widget.theme;
    final payload = widget.payload;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final entries = _effectiveEntries;
    final hasPhotos = entries.isNotEmpty;
    final yearGroups = _groupEntriesByYear(entries);
    final bool hasMultipleYears = yearGroups.length >= 2;
    final int? activeYear = hasMultipleYears
        ? (yearGroups.any((g) => g.year == _selectedYear)
              ? _selectedYear
              : yearGroups.first.year)
        : (yearGroups.isNotEmpty ? yearGroups.first.year : null);
    final List<LibraryPhotoEntry> activeYearEntries = activeYear != null
        ? yearGroups
              .firstWhere(
                (g) => g.year == activeYear,
                orElse: () => (year: activeYear, entries: entries),
              )
              .entries
        : entries;
    final LibraryPhotoEntry? activePrimaryEntry =
        activeYearEntries.isNotEmpty ? activeYearEntries.first : null;

    final subtitleText =
        payload.isLeapDayFallback && !payload.subtitle.contains('闰年记忆')
        ? '${payload.subtitle} · 2.29 · 闰年记忆'
        : payload.subtitle;

    return Semantics(
      container: true,
      label: '${payload.badgeLabel}，${payload.title}，$subtitleText',
      child: AnimatedSize(
        duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
        curve: AppMotion.switchCurve,
        child: OpticalSurfaceCard(
          key: const Key('home_memories_capsule'),
          theme: theme,
          borderRadius: 20,
          compact: true,
          color: theme.cardSurfaceBg,
          padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: hasPhotos ? widget.onTapCard : null,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          hasPhotos
                              ? _buildThumbStack(
                                  activeYearEntries.take(3).toList(),
                                )
                              : _buildMilestoneEmblem(),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Row(
                                  children: <Widget>[
                                    Icon(
                                      _badgeIcon,
                                      size: 11.5,
                                      color: theme.accent,
                                    ),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        payload.badgeLabel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTheme.eyebrowStyle.copyWith(
                                          fontSize: 10.5,
                                          letterSpacing: 0.9,
                                          color: theme.accent,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2.5),
                                Text(
                                  payload.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.chapterQuoteStyle.copyWith(
                                    fontSize: 14.5,
                                    height: 1.24,
                                    fontWeight: FontWeight.w500,
                                    color: theme.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  subtitleText,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11.2,
                                    height: 1.3,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (hasPhotos &&
                          activePrimaryEntry != null &&
                          widget.onCreatePostcardTap != null) ...<Widget>[
                        Semantics(
                          button: true,
                          label: activeYear != null
                              ? '制作 $activeYear 年今日回忆明信片'
                              : '制作往年今日回忆明信片',
                          child: SpringPressable(
                            key: const Key('home_memories_capsule_postcard'),
                            onTap: () =>
                                widget.onCreatePostcardTap!(activePrimaryEntry),
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: SizedBox(
                              width: 38,
                              height: 40,
                              child: Center(
                                child: Container(
                                  width: 32,
                                  height: 32,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: theme.surfaceSecondary,
                                    border: Border.all(
                                      color: theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.mail_outline_rounded,
                                    size: 16,
                                    color: theme.accent,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      if (hasPhotos) ...<Widget>[
                        Semantics(
                          button: true,
                          label: '放映时光胶囊回忆',
                          child: SpringPressable(
                            key: const Key('home_memories_capsule_play'),
                            onTap: widget.onPlayTap,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            feedbackStyle: SpringFeedbackStyle.ritual,
                            child: SizedBox(
                              width: 40,
                              height: 40,
                              child: Center(
                                child: Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: theme.controlActiveBg,
                                    boxShadow: <BoxShadow>[
                                      BoxShadow(
                                        color: theme.accent.withValues(
                                          alpha: theme.isLight ? 0.22 : 0.30,
                                        ),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Icon(
                                    Icons.play_arrow_rounded,
                                    size: 18,
                                    color: theme.controlActiveFg,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      Semantics(
                        button: true,
                        label: '收起时光胶囊',
                        child: SpringPressable(
                          key: const Key('home_memories_capsule_dismiss'),
                          onTap: widget.onDismissTap,
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: SizedBox(
                            width: 36,
                            height: 40,
                            child: Center(
                              child: Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: theme.dividerColor.withValues(
                                    alpha: theme.isLight ? 0.55 : 0.38,
                                  ),
                                ),
                                child: Icon(
                                  Icons.keyboard_arrow_up_rounded,
                                  size: 16,
                                  color: theme.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (hasMultipleYears) ...<Widget>[
                const SizedBox(height: 8),
                SingleChildScrollView(
                  key: const Key('home_memories_capsule_year_picker'),
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: Row(
                    children: <Widget>[
                      for (final group in yearGroups) ...<Widget>[
                        Semantics(
                          button: true,
                          selected: group.year == activeYear,
                          label: '切换至 ${group.year} 年今日，共 ${group.entries.length} 张',
                          child: SpringPressable(
                            key: ValueKey<String>(
                              'home_memories_capsule_year_${group.year}',
                            ),
                            onTap: () {
                              if (_selectedYear != group.year) {
                                setState(() => _selectedYear = group.year);
                              }
                            },
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: group.year == activeYear
                                    ? theme.controlActiveBg
                                    : theme.surfaceSecondary,
                                border: Border.all(
                                  color: group.year == activeYear
                                      ? theme.controlActiveBg
                                      : theme.cardBorderColor,
                                  width: theme.cardBorderWidth,
                                ),
                              ),
                              child: Text(
                                '${group.year} · ${group.entries.length}帧',
                                maxLines: 1,
                                softWrap: false,
                                style: ThemeTypography.monoMetaStyle(
                                  fontSize: 11.0,
                                  fontWeight: group.year == activeYear
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: group.year == activeYear
                                      ? theme.controlActiveFg
                                      : theme.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMilestoneEmblem() {
    final theme = widget.theme;
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: theme.accent.withValues(alpha: theme.isLight ? 0.14 : 0.22),
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.38),
          width: 0.7,
        ),
      ),
      child: Icon(
        Icons.auto_awesome_rounded,
        size: 19,
        color: theme.accent,
      ),
    );
  }

  Widget _buildThumbStack(List<LibraryPhotoEntry> previews) {
    final theme = widget.theme;
    const double thumbWidth = 30.0;
    const double thumbHeight = 38.0;
    const double overlapStep = 12.0;
    final double stackWidth =
        thumbWidth + (previews.length - 1) * overlapStep;

    return SizedBox(
      width: stackWidth,
      height: thumbHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          for (int i = previews.length - 1; i >= 0; i--)
            Positioned(
              left: i * overlapStep,
              top: 0,
              width: thumbWidth,
              height: thumbHeight,
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: theme.paperFrameBg,
                  border: Border.all(color: theme.cardBorderColor, width: 0.6),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: (theme.isLight
                              ? const Color(0xFF2F2A26)
                              : const Color(0xFF0E0D0C))
                          .withValues(alpha: theme.isLight ? 0.08 : 0.28),
                      blurRadius: 4,
                      offset: const Offset(0, 1.5),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6.5),
                  child: Image(
                    image: PhotoImageProviders.stillForTier(
                      previews[i].photo.assetPath,
                      tier: PhotoDecodeTier.microGrid,
                      logicalScreenWidth: widget.screenWidth * 0.2,
                      devicePixelRatio: widget.dpr,
                      isAnimated: previews[i].photo.isAnimatedImage,
                    ),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (context, _, _) => ColoredBox(
                      color: theme.surfaceSecondary,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
