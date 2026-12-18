import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/cross_timezone_formatter.dart';
import '../utils/image_providers.dart';
import 'app_responsive_stage.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 照片墙按月聚合组（V9.0-M3 `S1`）。
@immutable
class TimelineMonthGroup {
  const TimelineMonthGroup({
    required this.year,
    required this.month,
    required this.monthKey,
    required this.displayMonth,
    required this.entries,
    required this.topLocations,
  });

  final int year;
  final int month;

  /// `'YYYY.MM'`
  final String monthKey;

  /// `'YYYY · MM'`
  final String displayMonth;

  final List<LibraryPhotoEntry> entries;
  final List<String> topLocations;

  String get locationSummary => topLocations.join(' · ');
}

/// 照片墙按年聚合组（V9.0-M3 `S1`）。
@immutable
class TimelineYearGroup {
  const TimelineYearGroup({
    required this.year,
    required this.entries,
    required this.months,
    required this.cityNames,
    required this.coverEntry,
  });

  final int year;
  final List<LibraryPhotoEntry> entries;
  final List<TimelineMonthGroup> months;
  final List<String> cityNames;
  final LibraryPhotoEntry coverEntry;

  String get yearLabel => year.toString().padLeft(4, '0');
  int get cityCount => cityNames.length;
}

/// 离线纯函数年月分组器：解析照片拍摄日期、聚合月度/年度组并提炼当月/当年足迹地名。
class TimelinePeriodAggregator {
  TimelinePeriodAggregator._();

  static final RegExp _ymdPattern = RegExp(
    r'(\d{4})[./-](\d{1,2})(?:[./-](\d{1,2}))?',
  );

  static const Set<String> _genericLocations = <String>{
    '',
    '此刻',
    '当下',
    '本地',
    '相册',
    '未知',
    '未知地点',
    '日常',
    '随拍',
    '回忆',
  };

  /// 严格解析单张照片的拍摄地 `(year, month)`（O-32：沿用现有日期分组与拍摄地时间规则，未知日期返回 `null` 绝不伪造）。
  static ({int year, int month})? resolveStrictYearMonth(PhotoItem photo) {
    final fromLabel = _parseYearMonthString(photo.dateLabel);
    if (fromLabel != null) return fromLabel;

    final ts = photo.takenAtMs ?? photo.capturedAtEpochMs;
    if (ts != null && ts > 0 && ts <= 8640000000000000) {
      final offset = CrossTimezoneFormatter.captureOffset(photo);
      final DateTime dt;
      if (offset != null && offset >= -720 && offset <= 840) {
        final shifted = ts + offset * 60000;
        if (shifted > 0 && shifted <= 8640000000000000) {
          dt = DateTime.fromMillisecondsSinceEpoch(shifted, isUtc: true);
        } else {
          dt = DateTime.fromMillisecondsSinceEpoch(ts);
        }
      } else {
        dt = DateTime.fromMillisecondsSinceEpoch(ts);
      }
      if (dt.year >= 1970 && dt.year <= 2100) {
        return (year: dt.year, month: dt.month);
      }
    }

    return null;
  }

  /// 解析照片的 `(year, month)`；优先严格拍摄地日期，次选时间戳，兜底相册日期。
  static ({int year, int month}) resolveYearMonth(LibraryPhotoEntry entry) {
    final strict = resolveStrictYearMonth(entry.photo);
    if (strict != null) return strict;

    final ts = entry.photo.effectiveTakenAtMs;
    if (ts > 0 && ts <= 8640000000000000) {
      final dt = DateTime.fromMillisecondsSinceEpoch(ts);
      if (dt.year >= 1970 && dt.year <= 2100) {
        return (year: dt.year, month: dt.month);
      }
    }

    final fromAlbum = _parseYearMonthString(entry.album.date);
    if (fromAlbum != null) return fromAlbum;

    return (year: 2025, month: 1);
  }

  static ({int year, int month})? _parseYearMonthString(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return null;
    final match = _ymdPattern.firstMatch(cleaned);
    if (match == null) return null;
    final y = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    if (y == null || m == null || y < 1970 || y > 2100 || m < 1 || m > 12) {
      return null;
    }
    final dRaw = match.group(3);
    if (dRaw != null) {
      final d = int.tryParse(dRaw);
      if (d == null || d < 1 || d > 31) return null;
      final check = DateTime.utc(y, m, d);
      if (check.year != y || check.month != m || check.day != d) {
        return null;
      }
    }
    return (year: y, month: m);
  }

  static String monthKeyOf(int year, int month) =>
      '${year.toString().padLeft(4, '0')}.${month.toString().padLeft(2, '0')}';

  static String displayMonthOf(int year, int month) =>
      '${year.toString().padLeft(4, '0')} · ${month.toString().padLeft(2, '0')}';

  static String? resolveLocationLabel(PhotoItem photo) {
    final manualCity = photo.resolvedCity?.trim();
    if (manualCity != null &&
        manualCity.isNotEmpty &&
        !_genericLocations.contains(manualCity)) {
      return manualCity;
    }
    final resolved = OfflineGeoCatalog.resolvePhoto(photo);
    if (resolved != null && resolved.city.trim().isNotEmpty) {
      return resolved.city.trim();
    }
    final loc = photo.location.trim();
    if (loc.isNotEmpty && !_genericLocations.contains(loc)) {
      return loc;
    }
    return null;
  }

  static List<({TimelineMonthGroup group, Map<String, int> locationCounts})>
      _groupByMonthWithLocationCounts(List<LibraryPhotoEntry> entries) {
    if (entries.isEmpty) {
      return const <({TimelineMonthGroup group, Map<String, int> locationCounts})>[];
    }
    final grouped = <String, List<LibraryPhotoEntry>>{};
    final meta = <String, ({int year, int month})>{};

    for (final entry in entries) {
      final ym = resolveYearMonth(entry);
      final key = monthKeyOf(ym.year, ym.month);
      meta.putIfAbsent(key, () => ym);
      grouped.putIfAbsent(key, () => <LibraryPhotoEntry>[]).add(entry);
    }

    final keys = grouped.keys.toList(growable: false)
      ..sort((a, b) => b.compareTo(a));

    return keys
        .map((key) {
          final ym = meta[key]!;
          final list = grouped[key]!;
          final freq = <String, int>{};
          for (final item in list) {
            final loc = resolveLocationLabel(item.photo);
            if (loc != null) {
              freq[loc] = (freq[loc] ?? 0) + 1;
            }
          }
          final topLocs = freq.entries.toList(growable: false)
            ..sort((a, b) => b.value.compareTo(a.value));
          return (
            group: TimelineMonthGroup(
              year: ym.year,
              month: ym.month,
              monthKey: key,
              displayMonth: displayMonthOf(ym.year, ym.month),
              entries: List<LibraryPhotoEntry>.unmodifiable(list),
              topLocations: topLocs
                  .take(2)
                  .map((e) => e.key)
                  .toList(growable: false),
            ),
            locationCounts: freq,
          );
        })
        .toList(growable: false);
  }

  static List<TimelineMonthGroup> groupByMonth(
    List<LibraryPhotoEntry> entries,
  ) {
    if (entries.isEmpty) return const <TimelineMonthGroup>[];
    return _groupByMonthWithLocationCounts(entries)
        .map((e) => e.group)
        .toList(growable: false);
  }

  static List<TimelineYearGroup> groupByYear(
    List<LibraryPhotoEntry> entries, {
    List<TimelineMonthGroup>? precomputedMonths,
  }) {
    if (entries.isEmpty) return const <TimelineYearGroup>[];
    final List<({TimelineMonthGroup group, Map<String, int>? locationCounts})>
        monthRecords;
    if (precomputedMonths != null && precomputedMonths.isNotEmpty) {
      monthRecords = precomputedMonths
          .map((m) => (group: m, locationCounts: null))
          .toList(growable: false);
    } else {
      monthRecords = _groupByMonthWithLocationCounts(entries)
          .map(
            (r) => (
              group: r.group,
              locationCounts: r.locationCounts as Map<String, int>?,
            ),
          )
          .toList(growable: false);
    }

    final byYear =
        <int, List<({TimelineMonthGroup group, Map<String, int>? locationCounts})>>{};
    for (final record in monthRecords) {
      byYear
          .putIfAbsent(
            record.group.year,
            () => <({TimelineMonthGroup group, Map<String, int>? locationCounts})>[],
          )
          .add(record);
    }
    final years = byYear.keys.toList(growable: false)
      ..sort((a, b) => b.compareTo(a));

    return years
        .map((year) {
          final yearRecords = byYear[year]!;
          final yearMonths = <TimelineMonthGroup>[];
          final yearEntries = <LibraryPhotoEntry>[];
          final cityFreq = <String, int>{};
          LibraryPhotoEntry? bestCover;
          int bestScore = -1;

          for (final rec in yearRecords) {
            final m = rec.group;
            yearMonths.add(m);
            final locCounts = rec.locationCounts;
            if (locCounts != null) {
              // 直接复用按月已聚合的城市频次，彻底消灭二次地理全库扫描。
              locCounts.forEach((loc, count) {
                cityFreq[loc] = (cityFreq[loc] ?? 0) + count;
              });
            } else {
              for (final loc in m.topLocations) {
                cityFreq[loc] = (cityFreq[loc] ?? 0) + 1;
              }
            }
            for (final entry in m.entries) {
              yearEntries.add(entry);
              final score =
                  entry.photo.initialHearts * 10 +
                  (entry.photo.isCouplePhoto ? 8 : 0) +
                  (entry.photo.isLandscape ? 3 : 0);
              if (score > bestScore) {
                bestScore = score;
                bestCover = entry;
              }
            }
          }

          final sortedCities = cityFreq.entries.toList(growable: false)
            ..sort((a, b) => b.value.compareTo(a.value));

          return TimelineYearGroup(
            year: year,
            entries: List<LibraryPhotoEntry>.unmodifiable(yearEntries),
            months: List<TimelineMonthGroup>.unmodifiable(yearMonths),
            cityNames: sortedCities.map((e) => e.key).toList(growable: false),
            coverEntry: bestCover ?? yearEntries.first,
          );
        })
        .toList(growable: false);
  }
}

/// 照片墙「按月」高定月度画册组视图（零 `shrinkWrap`，纯 `CustomScrollView` + `Sliver*`）。
class TimelineMonthGalleryView extends StatelessWidget {
  const TimelineMonthGalleryView({
    super.key,
    required this.theme,
    required this.months,
    required this.safeBottom,
    required this.onSelectMonth,
    required this.emptyStateSliver,
    this.scrollController,
    this.physics,
    this.onScrollMetricsChanged,
  });

  final AdaptivePhotoTheme theme;
  final List<TimelineMonthGroup> months;
  final double safeBottom;
  final ValueChanged<TimelineMonthGroup> onSelectMonth;
  final Widget emptyStateSliver;
  final ScrollController? scrollController;
  final ScrollPhysics? physics;
  final void Function(double delta, double pixels)? onScrollMetricsChanged;

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);
    final screenWidth = spec.width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool narrow = screenWidth <= 345;
    final bool compactLandscape =
        spec.isPhoneLandscape || (spec.isCompactHeight && screenWidth >= 560.0);
    final int monthPhotoCols = compactLandscape
        ? spec.gridColumnsForWidth(
            screenWidth - 32.0,
            targetTileWidth: 124.0,
            minCols: 5,
            maxCols: 6,
          )
        : 4;

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.vertical && onScrollMetricsChanged != null) {
          onScrollMetricsChanged!(n.scrollDelta ?? 0.0, n.metrics.pixels);
        }
        return false;
      },
      child: CustomScrollView(
        key: const Key('timeline_month_scroll_view'),
        controller: scrollController,
        scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
        physics: physics ??
            const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
        slivers: <Widget>[
          if (months.isEmpty)
            emptyStateSliver
          else ...<Widget>[
            for (final group in months) ...<Widget>[
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    narrow ? 16 : 20,
                    compactLandscape ? 10 : 16,
                    narrow ? 16 : 20,
                    compactLandscape ? 6 : 9,
                  ),
                  child: _MonthGroupHeader(
                    group: group,
                    theme: theme,
                    narrow: narrow,
                    onTap: () {
                      HapticsService.instance.trigger(HapticCue.lightTap);
                      onSelectMonth(group);
                    },
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: narrow ? 14 : 16),
                sliver: SliverGrid(
                  delegate: SliverChildBuilderDelegate(
                    (context, idx) {
                      final entry = group.entries[idx];
                      final provider = PhotoImageProviders.stillForTier(
                        entry.photo.assetPath,
                        tier: PhotoDecodeTier.microGrid,
                        logicalScreenWidth: screenWidth / monthPhotoCols,
                        devicePixelRatio: dpr,
                        isAnimated: entry.photo.isAnimatedImage,
                        sha256: entry.photo.sha256,
                      );
                      return GestureDetector(
                        key: idx == 0
                            ? Key('timeline_month_card_${group.monthKey}')
                            : null,
                        onTap: () {
                          HapticsService.instance.trigger(HapticCue.lightTap);
                          onSelectMonth(group);
                        },
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: theme.surfaceSecondary,
                            ),
                            child: Image(
                              image: provider,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (_, _, _) => ColoredBox(
                                color: theme.surfaceSecondary,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                    childCount: group.entries.length,
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: monthPhotoCols,
                    crossAxisSpacing: 4,
                    mainAxisSpacing: 4,
                    childAspectRatio: 1.0,
                  ),
                ),
              ),
            ],
            SliverToBoxAdapter(child: SizedBox(height: safeBottom + 108)),
          ],
        ],
      ),
    );
  }
}

class _MonthGroupHeader extends StatelessWidget {
  const _MonthGroupHeader({
    required this.group,
    required this.theme,
    required this.narrow,
    required this.onTap,
  });

  final TimelineMonthGroup group;
  final AdaptivePhotoTheme theme;
  final bool narrow;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final locSummary = group.locationSummary;
    final metaText = locSummary.isNotEmpty
        ? '${group.entries.length} 帧 · $locSummary'
        : '${group.entries.length} 帧';

    return Semantics(
      button: true,
      label: '${group.monthKey}，$metaText，轻触展开按日视图',
      child: GestureDetector(
        key: Key('timeline_month_header_${group.monthKey}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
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
                  group.monthKey,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.numeralStyle(
                    color: theme.textPrimary,
                    fontSize: narrow ? 16.5 : 18.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    metaText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.monoMetaStyle(
                      color: theme.textSecondary,
                      fontSize: narrow ? 11.0 : 11.5,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '按日',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 15,
                      color: theme.textSecondary,
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              height: 0.6,
              color: theme.dividerColor.withValues(alpha: 0.72),
            ),
          ],
        ),
      ),
    );
  }
}

/// 照片墙「按年」极净年度封面卡视图（零 `shrinkWrap`，纯 `CustomScrollView` + `SliverList.builder`）。
class TimelineYearGalleryView extends StatelessWidget {
  const TimelineYearGalleryView({
    super.key,
    required this.theme,
    required this.years,
    required this.safeBottom,
    required this.onSelectYear,
    required this.emptyStateSliver,
    this.physics,
    this.onScrollMetricsChanged,
  });

  final AdaptivePhotoTheme theme;
  final List<TimelineYearGroup> years;
  final double safeBottom;
  final ValueChanged<TimelineYearGroup> onSelectYear;
  final Widget emptyStateSliver;
  final ScrollPhysics? physics;
  final void Function(double delta, double pixels)? onScrollMetricsChanged;

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);
    final screenWidth = spec.width;
    final screenHeight = spec.height;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool narrow = screenWidth <= 345;
    final bool compactLandscape = spec.isCompactHeight || spec.isPhoneLandscape;
    final double hPad = narrow ? 16.0 : 20.0;
    final int compactCols = compactLandscape
        ? resolveAdaptiveGridColumns(
            maxColumns: screenWidth >= 560.0 ? 2 : 1,
            itemCount: years.length,
            minColumns: 1,
          )
        : 1;
    final double? maxCoverHeight = compactLandscape
        ? math.min(180.0, math.max(108.0, screenHeight * 0.42))
        : null;

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.vertical && onScrollMetricsChanged != null) {
          onScrollMetricsChanged!(n.scrollDelta ?? 0.0, n.metrics.pixels);
        }
        return false;
      },
      child: CustomScrollView(
        key: const Key('timeline_year_scroll_view'),
        scrollCacheExtent: const ScrollCacheExtent.viewport(1.0),
        physics: physics ??
            const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
        slivers: <Widget>[
          if (years.isEmpty)
            emptyStateSliver
          else if (compactLandscape && compactCols >= 2) ...<Widget>[
            buildResponsiveStageSliverWrapper(
              spec: spec,
              maxWidth: math.min(screenWidth, 820.0),
              horizontalPadding: hPad,
              topPadding: 8.0,
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final group = years[index];
                    return RepaintBoundary(
                      child: _YearCoverCard(
                        group: group,
                        theme: theme,
                        screenWidth: screenWidth * 0.5,
                        dpr: dpr,
                        narrow: true,
                        compactLandscape: true,
                        expandCover: true,
                        maxCoverHeight: maxCoverHeight,
                        onTap: () {
                          HapticsService.instance.trigger(HapticCue.glassSwitch);
                          onSelectYear(group);
                        },
                      ),
                    );
                  },
                  childCount: years.length,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: compactCols,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 14,
                  mainAxisExtent: math.min(
                    260.0,
                    math.max(208.0, screenHeight * 0.64),
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(child: SizedBox(height: safeBottom + 96)),
          ] else ...<Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                hPad,
                compactLandscape ? 8 : 12,
                hPad,
                0,
              ),
              sliver: SliverList.builder(
                itemCount: years.length,
                itemBuilder: (context, index) {
                  final group = years[index];
                  final Widget card = _YearCoverCard(
                    group: group,
                    theme: theme,
                    screenWidth: compactLandscape
                        ? math.min(screenWidth, 460.0)
                        : screenWidth,
                    dpr: dpr,
                    narrow: narrow || compactLandscape,
                    compactLandscape: compactLandscape,
                    maxCoverHeight: maxCoverHeight,
                    onTap: () {
                      HapticsService.instance.trigger(HapticCue.glassSwitch);
                      onSelectYear(group);
                    },
                  );
                  return Padding(
                    padding: EdgeInsets.only(
                      bottom: compactLandscape ? 12 : 18,
                    ),
                    child: RepaintBoundary(
                      child: compactLandscape
                          ? Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 460.0,
                                ),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: card,
                                ),
                              ),
                            )
                          : card,
                    ),
                  );
                },
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: safeBottom + (compactLandscape ? 92 : 108),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _YearCoverCard extends StatelessWidget {
  const _YearCoverCard({
    required this.group,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.narrow,
    this.compactLandscape = false,
    this.expandCover = false,
    this.maxCoverHeight,
    required this.onTap,
  });

  final TimelineYearGroup group;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final bool narrow;
  final bool compactLandscape;
  final bool expandCover;
  final double? maxCoverHeight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cardRadius = theme.cardRadius.clamp(18.0, 24.0);
    final photoRadius = theme.pack.photoRadius.clamp(12.0, 16.0);
    final cover = group.coverEntry.photo;
    final provider = PhotoImageProviders.stillForTier(
      cover.assetPath,
      tier: PhotoDecodeTier.editorialCard,
      logicalScreenWidth: screenWidth,
      devicePixelRatio: dpr,
      isAnimated: cover.isAnimatedImage,
      sha256: cover.sha256,
    );

    final statsText = group.cityCount > 0
        ? '${group.entries.length} 帧 · ${group.cityCount} 城'
        : '${group.entries.length} 帧 · ${group.months.length} 月';

    final int earliestMonth = group.months.last.month;
    final int latestMonth = group.months.first.month;
    final String monthSpan = earliestMonth == latestMonth
        ? '${latestMonth.toString().padLeft(2, '0')}月'
        : '${earliestMonth.toString().padLeft(2, '0')}月 – ${latestMonth.toString().padLeft(2, '0')}月';
    final String cityLine = group.cityNames.isEmpty
        ? monthSpan
        : '$monthSpan · ${group.cityNames.take(3).join(' · ')}';

    return Semantics(
      button: true,
      label: '${group.yearLabel}年，$statsText，轻触查看按月画册',
      child: SpringPressable(
        key: Key('timeline_year_card_${group.year}'),
        onTap: onTap,
        borderRadius: cardRadius,
        pressedScale: 0.982,
        rippleColor: theme.accent,
        child: OpticalRimOverlay(
          theme: theme,
          borderRadius: cardRadius,
          inset: theme.cardBorderWidth,
          child: Container(
            padding: EdgeInsets.fromLTRB(
              narrow ? 14 : 18,
              compactLandscape ? 11 : (narrow ? 14 : 18),
              narrow ? 14 : 18,
              compactLandscape ? 11 : (narrow ? 14 : 16),
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(cardRadius),
              color: theme.paperFrameBg,
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
              boxShadow: theme.opticalCardShadows(),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: expandCover ? MainAxisSize.max : MainAxisSize.min,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: <Widget>[
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            group.yearLabel,
                            maxLines: 1,
                            softWrap: false,
                            style: ThemeTypography.displayNumeralStyle(
                              color: theme.textPrimary,
                              fontSize: compactLandscape
                                  ? 24.0
                                  : (narrow ? 32.0 : 38.0),
                              letterSpacing: -0.8,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: narrow ? 136 : 172,
                      ),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary.withValues(
                            alpha: theme.isLight ? 0.78 : 0.64,
                          ),
                        ),
                        child: Text(
                          statsText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.monoMetaStyle(
                            color: theme.textSecondary,
                            fontSize: narrow ? 10.8 : 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: compactLandscape ? 8 : (narrow ? 12 : 14)),
                if (expandCover)
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(photoRadius),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.surfaceSecondary,
                        ),
                        child: Image(
                          image: provider,
                          fit: BoxFit.cover,
                          alignment: const Alignment(0, -0.18),
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => ColoredBox(
                            color: theme.surfaceSecondary,
                          ),
                        ),
                      ),
                    ),
                  )
                else if (compactLandscape && maxCoverHeight != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxCoverHeight!),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(photoRadius),
                      child: AspectRatio(
                        aspectRatio: 2.15,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: theme.surfaceSecondary,
                          ),
                          child: Image(
                            image: provider,
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -0.18),
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => ColoredBox(
                              color: theme.surfaceSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  ClipRRect(
                    borderRadius: BorderRadius.circular(photoRadius),
                    child: AspectRatio(
                      aspectRatio: 1.56,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.surfaceSecondary,
                        ),
                        child: Image(
                          image: provider,
                          fit: BoxFit.cover,
                          alignment: const Alignment(0, -0.18),
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => ColoredBox(
                            color: theme.surfaceSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                SizedBox(height: compactLandscape ? 8 : 12),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        cityLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: theme.textSecondary,
                          fontSize: narrow ? 11.5 : 12.2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 17,
                      color: theme.textSecondary.withValues(alpha: 0.72),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
