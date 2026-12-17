import '../models/album_model.dart';

/// 首页相册视图排序模式（仅本机视图偏好持久化，不随双人空间同步）。
enum AlbumSortMode {
  recentlyUpdated('recently_updated', '按最近更新'),
  capturedYear('captured_year', '按拍摄年份'),
  custom('custom', '自定义排序');

  const AlbumSortMode(this.wireName, this.label);

  final String wireName;
  final String label;

  static AlbumSortMode fromWireName(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    for (final mode in AlbumSortMode.values) {
      if (mode.wireName == normalized || mode.name.toLowerCase() == normalized) {
        return mode;
      }
    }
    return AlbumSortMode.recentlyUpdated;
  }
}

/// N-19 首页相册排序与拖拽重排纯逻辑协作者（零 I/O、零副作用）。
///
/// 排序不变量：
/// - 置顶相册（`isPinned == true`）在全部三种模式下始终稳居最前排；
/// - 置顶组内部与非置顶组内部各自遵循 `AlbumSortMode`；
/// - 自定义排序使用稳定的一维 `albumId` 序列，天然兼容手机双列与平板 3–4 列切换；
/// - 分类 Tab 内拖排通过原地槽位回填更新，绝不破坏其他分类相册的相对顺序。
abstract final class AlbumOrderHelper {
  static final RegExp _yearPattern = RegExp(r'(19\d{2}|20\d{2})');
  static final RegExp _datePattern = RegExp(
    r'(\d{4})[./-](\d{1,2})[./-](\d{1,2})',
  );

  /// 按指定模式与自定义序列对相册排序。
  ///
  /// 置顶相册始终排在最前排；同分项严格保留输入相对序（稳定排序）。
  static List<AlbumModel> sortAlbums(
    Iterable<AlbumModel> albums, {
    AlbumSortMode mode = AlbumSortMode.recentlyUpdated,
    List<String> customOrderIds = const <String>[],
  }) {
    final source = List<AlbumModel>.from(albums, growable: false);
    if (source.length <= 1) {
      return List<AlbumModel>.unmodifiable(source);
    }

    final originalIndex = <String, int>{};
    for (var i = 0; i < source.length; i++) {
      originalIndex.putIfAbsent(source[i].albumId, () => i);
    }

    final customRank = <String, int>{};
    if (mode == AlbumSortMode.custom && customOrderIds.isNotEmpty) {
      var rank = 0;
      for (final rawId in customOrderIds) {
        final id = rawId.trim();
        if (id.isEmpty || customRank.containsKey(id)) continue;
        customRank[id] = rank++;
      }
    }

    final sorted = List<AlbumModel>.from(source);
    sorted.sort((a, b) {
      if (a.isPinned != b.isPinned) {
        return a.isPinned ? -1 : 1;
      }
      final int cmp;
      switch (mode) {
        case AlbumSortMode.recentlyUpdated:
          cmp = _compareRecentlyUpdated(a, b);
        case AlbumSortMode.capturedYear:
          cmp = _compareCapturedYear(a, b);
        case AlbumSortMode.custom:
          cmp = _compareCustom(a, b, customRank);
      }
      if (cmp != 0) return cmp;
      return (originalIndex[a.albumId] ?? 0).compareTo(
        originalIndex[b.albumId] ?? 0,
      );
    });
    return List<AlbumModel>.unmodifiable(sorted);
  }

  /// 规范化全局自定义排序 ID 列表：去重、剔除无效 ID，并将未列出的现有相册稳定追加。
  static List<String> normalizeCustomOrderIds(
    Iterable<AlbumModel> allAlbums,
    Iterable<String> customOrderIds,
  ) {
    final existingIds = <String>{};
    final orderedExisting = <String>[];
    for (final album in allAlbums) {
      final id = album.albumId.trim();
      if (id.isEmpty || !existingIds.add(id)) continue;
      orderedExisting.add(id);
    }
    if (orderedExisting.isEmpty) {
      return const <String>[];
    }

    final result = <String>[];
    final seen = <String>{};
    for (final raw in customOrderIds) {
      final id = raw.trim();
      if (id.isEmpty || !existingIds.contains(id) || !seen.add(id)) continue;
      result.add(id);
    }
    for (final id in orderedExisting) {
      if (seen.add(id)) {
        result.add(id);
      }
    }
    return List<String>.unmodifiable(result);
  }

  /// 将拖动目标索引钳位在置顶 / 非置顶分界内，防止跨越分界破坏置顶优先不变量。
  static int clampTargetIndexForPinBoundary(
    List<AlbumModel> visibleAlbums,
    int fromIndex,
    int targetIndex,
  ) {
    final count = visibleAlbums.length;
    if (count <= 1 || fromIndex < 0 || fromIndex >= count) {
      return fromIndex;
    }
    final clamped = targetIndex.clamp(0, count - 1);
    final movingPinned = visibleAlbums[fromIndex].isPinned;
    var firstSameGroup = -1;
    var lastSameGroup = -1;
    for (var i = 0; i < count; i++) {
      if (visibleAlbums[i].isPinned == movingPinned) {
        if (firstSameGroup == -1) firstSameGroup = i;
        lastSameGroup = i;
      }
    }
    if (firstSameGroup == -1 || lastSameGroup == -1) {
      return clamped;
    }
    return clamped.clamp(firstSameGroup, lastSameGroup);
  }

  /// 计算拖拽换位后的全局有序 `albumId` 列表。
  ///
  /// - 仅在 [currentVisibleIds] 对应的槽位上原地重排，其他分类相册的位置与相对顺序 100% 不变；
  /// - 当传入 [pinnedAlbumIds] 时，自动将目标位置钳位在置顶组或非置顶组内部；
  /// - 越界或同位拖动返回归一化后的原序，不产生无意义变更。
  static List<String> computeReorderedIds({
    required List<String> currentVisibleIds,
    required List<String> customOrderIds,
    required int fromIndex,
    required int toIndex,
    Set<String> pinnedAlbumIds = const <String>{},
  }) {
    final visible = <String>[];
    final visibleSeen = <String>{};
    for (final raw in currentVisibleIds) {
      final id = raw.trim();
      if (id.isEmpty || !visibleSeen.add(id)) continue;
      visible.add(id);
    }

    final base = <String>[];
    final baseSeen = <String>{};
    for (final raw in customOrderIds) {
      final id = raw.trim();
      if (id.isEmpty || !baseSeen.add(id)) continue;
      base.add(id);
    }
    for (final id in visible) {
      if (baseSeen.add(id)) {
        base.add(id);
      }
    }

    if (visible.length < 2 || fromIndex < 0 || fromIndex >= visible.length) {
      return List<String>.unmodifiable(base);
    }

    var target = toIndex.clamp(0, visible.length - 1);
    if (pinnedAlbumIds.isNotEmpty) {
      final movingPinned = pinnedAlbumIds.contains(visible[fromIndex]);
      var firstSameGroup = -1;
      var lastSameGroup = -1;
      for (var i = 0; i < visible.length; i++) {
        if (pinnedAlbumIds.contains(visible[i]) == movingPinned) {
          if (firstSameGroup == -1) firstSameGroup = i;
          lastSameGroup = i;
        }
      }
      if (firstSameGroup != -1 && lastSameGroup != -1) {
        target = target.clamp(firstSameGroup, lastSameGroup);
      }
    }

    if (fromIndex == target) {
      return List<String>.unmodifiable(base);
    }

    final nextVisible = List<String>.of(visible);
    final moved = nextVisible.removeAt(fromIndex);
    nextVisible.insert(target, moved);

    // 将更新后的可见序列按原槽位投影回全局数组，其他分类相册绝对与相对顺序均不动。
    final visibleSlots = <int>[];
    for (var i = 0; i < base.length; i++) {
      if (visibleSeen.contains(base[i])) {
        visibleSlots.add(i);
      }
    }
    if (visibleSlots.length != nextVisible.length) {
      return List<String>.unmodifiable(base);
    }
    for (var i = 0; i < visibleSlots.length; i++) {
      base[visibleSlots[i]] = nextVisible[i];
    }
    return List<String>.unmodifiable(base);
  }

  /// 提取相册最近更新时间戳（毫秒）：取 `createdAtMs` 与册内照片最新时间戳的最大值。
  static int latestUpdatedAtMs(AlbumModel album) {
    var best = album.createdAtMs;
    for (final photo in album.photos) {
      final ts = _photoTimestampMs(photo);
      if (ts > best) best = ts;
    }
    return best;
  }

  /// 提取相册拍摄年份（无有效年份时返回 `0`）。
  static int resolveCapturedYear(AlbumModel album) {
    final fromAlbumDate = _extractYear(album.date);
    if (fromAlbumDate > 0) return fromAlbumDate;
    var bestYear = 0;
    for (final photo in album.photos) {
      final date = _datePattern.firstMatch(photo.dateLabel.trim());
      if (date != null) {
        final year = int.parse(date[1]!);
        final month = int.parse(date[2]!);
        final day = int.parse(date[3]!);
        final wall = DateTime.utc(year, month, day);
        if (wall.year == year && wall.month == month && wall.day == day) {
          if (year > bestYear) bestYear = year;
          continue;
        }
      }
      final ts = _photoTimestampMs(photo);
      if (ts > 0 && ts <= 8640000000000000) {
        final offset = photo.capturedUtcOffsetMinutes;
        final local = offset != null && offset >= -720 && offset <= 840
            ? ts + offset * 60000
            : ts;
        if (local > 8640000000000000) continue;
        final year = DateTime.fromMillisecondsSinceEpoch(local, isUtc: true).year;
        if (year > bestYear) bestYear = year;
      } else {
        final y = _extractYear(photo.dateLabel);
        if (y > bestYear) bestYear = y;
      }
    }
    return bestYear;
  }

  static int _compareRecentlyUpdated(AlbumModel a, AlbumModel b) {
    final updatedCmp = latestUpdatedAtMs(b).compareTo(latestUpdatedAtMs(a));
    if (updatedCmp != 0) return updatedCmp;
    return b.createdAtMs.compareTo(a.createdAtMs);
  }

  static int _compareCapturedYear(AlbumModel a, AlbumModel b) {
    final yearA = resolveCapturedYear(a);
    final yearB = resolveCapturedYear(b);
    if (yearA != yearB) {
      return yearB.compareTo(yearA);
    }
    final dateKeyCmp = _extractDateSortKey(
      b.date,
    ).compareTo(_extractDateSortKey(a.date));
    if (dateKeyCmp != 0) return dateKeyCmp;
    return _compareRecentlyUpdated(a, b);
  }

  static int _compareCustom(
    AlbumModel a,
    AlbumModel b,
    Map<String, int> customRank,
  ) {
    final rankA = customRank[a.albumId];
    final rankB = customRank[b.albumId];
    if (rankA != null && rankB != null) {
      return rankA.compareTo(rankB);
    }
    if (rankA != null) return -1;
    if (rankB != null) return 1;
    return _compareRecentlyUpdated(a, b);
  }

  static int _photoTimestampMs(PhotoItem photo) {
    final taken = photo.takenAtMs;
    if (taken != null && taken > 0) return taken;
    final captured = photo.capturedAtEpochMs;
    if (captured != null && captured > 0) return captured;
    return 0;
  }

  static int _extractYear(String raw) {
    final match = _yearPattern.firstMatch(raw);
    if (match == null) return 0;
    return int.tryParse(match.group(1)!) ?? 0;
  }

  static int _extractDateSortKey(String raw) {
    final match = _datePattern.firstMatch(raw.trim());
    if (match != null) {
      final y = int.tryParse(match.group(1)!) ?? 0;
      final m = (int.tryParse(match.group(2)!) ?? 0).clamp(0, 12);
      final d = (int.tryParse(match.group(3)!) ?? 0).clamp(0, 31);
      return y * 10000 + m * 100 + d;
    }
    return _extractYear(raw) * 10000;
  }
}
