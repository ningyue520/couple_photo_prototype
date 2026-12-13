import 'package:flutter/foundation.dart';

import '../models/album_model.dart';

/// 单日章节数据模型（用于相册「按天分章」与精装目录跳转）。
@immutable
class AlbumDayChapter {
  const AlbumDayChapter({
    required this.dayIndex,
    required this.dateKey,
    required this.shortDateLabel,
    required this.defaultLocation,
    this.customTitle,
    required this.photos,
    required this.originalIndices,
  });

  /// 从 1 开始的章节序数（用于渲染 `DAY 01`、`DAY 02`...）。
  final int dayIndex;

  /// 自然日键（`YYYY-MM-DD`，无有效拍摄/创建日期时为 `'未标注日期'`）。
  final String dateKey;

  /// 紧凑月日标签（如 `10.01`，无日期时为 `'未标注'`）。
  final String shortDateLabel;

  /// 当日自动提取的频次最高非默认地名（若当日无有效地点则为空串）。
  final String defaultLocation;

  /// 用户自定义当日小标题（可空）。
  final String? customTitle;

  /// 属于该天的照片列表（保持原相册/过滤列表中的相对顺序）。
  final List<PhotoItem> photos;

  /// 每张照片在输入列表中的原始下标。
  final List<int> originalIndices;

  bool get isUndated => dateKey == AlbumDayChapterBuilder.undatedDateKey;

  String get displayTag => 'DAY ${dayIndex.toString().padLeft(2, '0')}';

  String get headerTitle =>
      (customTitle != null && customTitle!.trim().isNotEmpty)
      ? customTitle!.trim()
      : defaultLocation;
}

/// 纯离线按天分章构建器。
///
/// 按 `takenAtMs` > `capturedAtEpochMs` > `dateLabel` > `createdAtMs` 优先级解析自然日，
/// 无有效日期照片归入 `'未标注日期'` 并排在末尾；每日自动提取频次最高的非默认地名作为 [AlbumDayChapter.defaultLocation]。
class AlbumDayChapterBuilder {
  const AlbumDayChapterBuilder._();

  static const String undatedDateKey = '未标注日期';

  static const Set<String> _defaultPlaceholderLocations = <String>{
    '',
    '此刻',
    '此刻所在',
    '未知',
    '未知地点',
    '未标注',
    '未标注地点',
    '默认地点',
    '拍摄地',
  };

  static final RegExp _ymdPattern = RegExp(
    r'(\d{4})[.\-/年](\d{1,2})[.\-/月](\d{1,2})',
  );

  /// 将 [album]（或筛选后的 [photosOverride]）按自然日升序聚合为 [AlbumDayChapter] 列表。
  static List<AlbumDayChapter> build(
    AlbumModel album, {
    List<PhotoItem>? photosOverride,
  }) {
    final source = photosOverride ?? album.photos;
    if (source.isEmpty) return const <AlbumDayChapter>[];

    final groupedPhotos = <String, List<PhotoItem>>{};
    final groupedIndices = <String, List<int>>{};

    for (var i = 0; i < source.length; i++) {
      final photo = source[i];
      final key = resolvePhotoDateKey(photo);
      groupedPhotos.putIfAbsent(key, () => <PhotoItem>[]).add(photo);
      groupedIndices.putIfAbsent(key, () => <int>[]).add(i);
    }

    final sortedKeys = groupedPhotos.keys.toList(growable: false)
      ..sort((a, b) {
        if (a == b) return 0;
        if (a == undatedDateKey) return 1;
        if (b == undatedDateKey) return -1;
        return a.compareTo(b);
      });

    final chapters = <AlbumDayChapter>[];
    for (var i = 0; i < sortedKeys.length; i++) {
      final key = sortedKeys[i];
      final dayPhotos = groupedPhotos[key]!;
      final dayIndices = groupedIndices[key]!;
      final shortDate = _formatShortDateLabel(key);
      final defaultLoc = _resolveDominantLocation(dayPhotos);
      final custom = _lookupCustomTitle(album.dayChapterTitles, key);
      chapters.add(
        AlbumDayChapter(
          dayIndex: i + 1,
          dateKey: key,
          shortDateLabel: shortDate,
          defaultLocation: defaultLoc,
          customTitle: custom,
          photos: List<PhotoItem>.unmodifiable(dayPhotos),
          originalIndices: List<int>.unmodifiable(dayIndices),
        ),
      );
    }

    return List<AlbumDayChapter>.unmodifiable(chapters);
  }

  /// 解析单张照片用于「全选当天」的归属日期键（`YYYY-MM-DD`，无有效日期返回 [undatedDateKey]）。
  ///
  /// 优先采用显式合法的 `dateLabel`（兼顾用户批量修订后的显示日期）；
  /// 若 `dateLabel` 为空或非日期文本，则按真实拍摄/创建时间（`takenAtMs > capturedAtEpochMs > createdAtMs`）回退，
  /// 避免空日期误匹配全部日期照片。
  static String resolvePhotoSelectionDateKey(PhotoItem photo) {
    final fromLabel = _parseDateLabelKey(photo.dateLabel);
    if (fromLabel != null) {
      return fromLabel;
    }
    return resolvePhotoDateKey(photo);
  }

  /// 解析单张照片所属自然日键（`YYYY-MM-DD`，无有效日期返回 [undatedDateKey]）。
  static String resolvePhotoDateKey(PhotoItem photo) {
    final taken = photo.takenAtMs;
    if (taken != null && taken > 0) {
      return _formatEpochDateKey(taken);
    }
    final captured = photo.capturedAtEpochMs;
    if (captured != null && captured > 0) {
      return _formatEpochDateKey(captured);
    }
    final fromLabel = _parseDateLabelKey(photo.dateLabel);
    if (fromLabel != null) {
      return fromLabel;
    }
    if (photo.createdAtMs > 0) {
      return _formatEpochDateKey(photo.createdAtMs);
    }
    return undatedDateKey;
  }

  static String _formatEpochDateKey(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    return '${dt.year.toString().padLeft(4, '0')}-'
        '${dt.month.toString().padLeft(2, '0')}-'
        '${dt.day.toString().padLeft(2, '0')}';
  }

  static String? _parseDateLabelKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final match = _ymdPattern.firstMatch(trimmed);
    if (match == null) return null;
    final y = int.tryParse(match.group(1) ?? '');
    final m = int.tryParse(match.group(2) ?? '');
    final d = int.tryParse(match.group(3) ?? '');
    if (y == null || m == null || d == null) return null;
    if (y < 1900 || y > 9999 || m < 1 || m > 12 || d < 1 || d > 31) {
      return null;
    }
    final check = DateTime.utc(y, m, d);
    if (check.year != y || check.month != m || check.day != d) {
      return null;
    }
    return '${y.toString().padLeft(4, '0')}-'
        '${m.toString().padLeft(2, '0')}-'
        '${d.toString().padLeft(2, '0')}';
  }

  static String _formatShortDateLabel(String dateKey) {
    if (dateKey == undatedDateKey) return '未标注';
    final parts = dateKey.split('-');
    if (parts.length == 3) {
      return '${parts[1]}.${parts[2]}';
    }
    return dateKey;
  }

  static String? _lookupCustomTitle(
    Map<String, String> titles,
    String dateKey,
  ) {
    if (titles.isEmpty) return null;
    final direct = titles[dateKey]?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final dotKey = dateKey.replaceAll('-', '.');
    final byDot = titles[dotKey]?.trim();
    if (byDot != null && byDot.isNotEmpty) return byDot;
    return null;
  }

  static String _resolveDominantLocation(List<PhotoItem> photos) {
    final counts = <String, int>{};
    final firstSeen = <String, int>{};
    for (var i = 0; i < photos.length; i++) {
      final candidate = _extractMeaningfulLocation(photos[i]);
      if (candidate == null) continue;
      counts[candidate] = (counts[candidate] ?? 0) + 1;
      firstSeen.putIfAbsent(candidate, () => i);
    }
    if (counts.isEmpty) return '';

    String best = counts.keys.first;
    var bestCount = counts[best]!;
    var bestOrder = firstSeen[best]!;
    for (final entry in counts.entries) {
      final order = firstSeen[entry.key]!;
      if (entry.value > bestCount ||
          (entry.value == bestCount && order < bestOrder)) {
        best = entry.key;
        bestCount = entry.value;
        bestOrder = order;
      }
    }
    return best;
  }

  static String? _extractMeaningfulLocation(PhotoItem photo) {
    final rawLoc = photo.location.trim();
    if (rawLoc.isNotEmpty && !_defaultPlaceholderLocations.contains(rawLoc)) {
      return rawLoc;
    }
    final city = photo.resolvedCity?.trim();
    if (city != null &&
        city.isNotEmpty &&
        !_defaultPlaceholderLocations.contains(city)) {
      return city;
    }
    return null;
  }
}
