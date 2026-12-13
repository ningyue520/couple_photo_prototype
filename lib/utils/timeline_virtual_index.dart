import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../widgets/timeline_fast_scrubber.dart';

/// 单个时间轴章节的几何描述。
@immutable
class TimelineSectionSpec {
  const TimelineSectionSpec({
    required this.monthKey,
    required this.displayMonthLabel,
    required this.itemCount,
  });

  final String monthKey;
  final String displayMonthLabel;
  final int itemCount;
}

/// V12.0 M2 (`P-07`) 万张图库 O(1) 定高虚拟化时间轴索引：
/// - 在分组变动或列数变化时线性（O(N)）一次预计算全部章节前缀偏移；
/// - 滚动条跳转与章节查询严格 O(1)（按索引或按月 key），给定滚动偏移反查章节严格 O(log N) 二分查找；
/// - 确保 10,000+ 张照片时间轴快速拖动月份滑块精准落位不跳变。
class TimelineSectionOffsetIndex {
  TimelineSectionOffsetIndex({
    required this.sections,
    required this.columns,
    required this.itemHeight,
    required this.headerHeight,
    required this.spacing,
  }) {
    final int count = sections.length;
    _sectionOffsets = List<double>.filled(count + 1, 0.0, growable: false);
    final monthStops = <TimelineScrubberStop>[];
    final monthFirstOffset = <String, double>{};
    double cursor = 0.0;

    for (var i = 0; i < count; i++) {
      _sectionOffsets[i] = cursor;
      final section = sections[i];
      if (!monthFirstOffset.containsKey(section.monthKey)) {
        monthFirstOffset[section.monthKey] = cursor;
        monthStops.add(
          TimelineScrubberStop(
            monthKey: section.monthKey,
            displayLabel: section.displayMonthLabel,
            estimatedOffset: cursor,
            fraction: 0.0,
          ),
        );
      }
      final int safeCols = math.max(1, columns);
      final int rows = section.itemCount <= 0
          ? 0
          : (section.itemCount + safeCols - 1) ~/ safeCols;
      cursor += headerHeight + rows * itemHeight + math.max(0, rows - 1) * spacing;
    }
    _sectionOffsets[count] = cursor;
    _totalExtent = cursor;
    _monthFirstOffset = Map<String, double>.unmodifiable(monthFirstOffset);

    final double safeTotal = math.max(1.0, cursor);
    _scrubberStops = List<TimelineScrubberStop>.generate(monthStops.length, (i) {
      final raw = monthStops[i];
      final double frac = monthStops.length == 1
          ? 0.0
          : (raw.estimatedOffset / safeTotal).clamp(0.0, 1.0);
      return TimelineScrubberStop(
        monthKey: raw.monthKey,
        displayLabel: raw.displayLabel,
        estimatedOffset: raw.estimatedOffset,
        fraction: frac,
      );
    }, growable: false);
  }

  final List<TimelineSectionSpec> sections;
  final int columns;
  final double itemHeight;
  final double headerHeight;
  final double spacing;

  late final List<double> _sectionOffsets;
  late final double _totalExtent;
  late final Map<String, double> _monthFirstOffset;
  late final List<TimelineScrubberStop> _scrubberStops;

  double get totalExtent => _totalExtent;

  int get sectionCount => sections.length;

  /// O(1) 返回指定章节起始像素偏移。
  double offsetForSection(int sectionIndex) {
    if (sections.isEmpty) return 0.0;
    final clamped = sectionIndex.clamp(0, sections.length - 1);
    return _sectionOffsets[clamped];
  }

  /// O(1) 返回指定月份键（如 `'2026.05'`）的首章节起始像素偏移。
  double? offsetForMonthKey(String monthKey) => _monthFirstOffset[monthKey];

  /// O(log N) 二分查找给定纵向滚动像素偏移所属章节索引。
  int sectionIndexForOffset(double scrollOffset) {
    if (sections.isEmpty) return 0;
    if (scrollOffset <= 0.0) return 0;
    if (scrollOffset >= _totalExtent) return sections.length - 1;
    var low = 0;
    var high = sections.length - 1;
    var best = 0;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (_sectionOffsets[mid] <= scrollOffset) {
        best = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return best;
  }

  List<TimelineScrubberStop> buildScrubberStops() => _scrubberStops;
}
