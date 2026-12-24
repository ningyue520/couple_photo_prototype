import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../models/vision_cluster_model.dart';
import 'album_library_store.dart';

/// F-03 本机离线「智能出游 / 聚会一键成册」轻建议模型。
@immutable
class SmartAlbumSuggestion {
  const SmartAlbumSuggestion({
    required this.clusterId,
    required this.title,
    required this.headline,
    required this.subtitle,
    required this.suggestedCategory,
    required this.cityName,
    required this.locationLabel,
    required this.visionTopicLabel,
    required this.isWeekend,
    required this.isGathering,
    required this.entries,
    required this.photoIds,
    required this.coverPhoto,
    required this.startAtMs,
    required this.endAtMs,
  });

  final String clusterId;
  final String title;
  final String headline;
  final String subtitle;
  final String suggestedCategory;
  final String cityName;
  final String locationLabel;
  final String visionTopicLabel;
  final bool isWeekend;
  final bool isGathering;
  final List<LibraryPhotoEntry> entries;
  final List<String> photoIds;
  final PhotoItem coverPhoto;
  final int startAtMs;
  final int endAtMs;

  int get photoCount => entries.length;
}

class _ClusterAnnotatedEntry {
  const _ClusterAnnotatedEntry({
    required this.entry,
    required this.takenAtMs,
    required this.geo,
    required this.meaningfulLocation,
  });

  final LibraryPhotoEntry entry;
  final int takenAtMs;
  final ResolvedPhotoGeo? geo;
  final String meaningfulLocation;
}

/// 100% 本机离线时空 + 视觉智能聚类引擎（复用 [OfflineGeoCatalog] 与 [OfflineVisionIndexController] 产物）。
class SmartTripClusterService {
  SmartTripClusterService._();

  static const Set<String> _genericLocationTokens = <String>{
    '',
    '此刻',
    '当下',
    '本地',
    '相册',
    '未知',
    '未知地点',
    '日常',
    '家里',
    '路上',
    '随拍',
    '回忆',
  };

  static const Set<String> _gatheringKeywords = <String>{
    '聚会',
    '朋友',
    '派对',
    '晚餐',
    '火锅',
    '烧烤',
    '露营',
    '合照',
    '合影',
    'party',
    'gathering',
    'dinner',
  };

  /// 从公开活跃图库中发现尚未单独成册的出游 / 聚会 / 周末记忆簇。
  ///
  /// 严格排除回收站、本机隐藏与任何私密暗室路径（`.wyv` / `.wyvm` / `private_vault`）。
  static List<SmartAlbumSuggestion> detectSuggestions({
    required AlbumLibraryStore libraryStore,
    Set<String> dismissedClusterIds = const <String>{},
    Set<String> hiddenPhotoIds = const <String>{},
    int minPhotos = 6,
    Duration maxTimeGap = const Duration(hours: 36),
    double maxDistanceKm = 60.0,
    DateTime? now,
  }) {
    final safeMinPhotos = math.max(2, minPhotos);
    final today = now ?? DateTime.now();
    final oldestRecentMs = today.subtract(const Duration(days: 30)).millisecondsSinceEpoch;
    final latestMs = today.add(const Duration(days: 1)).millisecondsSinceEpoch;
    final trashedIds = libraryStore.trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();

    final annotated = <_ClusterAnnotatedEntry>[];
    final seenPaths = <String>{};
    for (final entry in libraryStore.orderedPhotoEntries) {
      final photo = entry.photo;
      if (trashedIds.contains(photo.id)) continue;
      if (hiddenPhotoIds.contains(photo.id)) continue;
      if (!LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
        continue;
      }
      final takenMs = _resolveValidTakenAtMs(photo);
      if (takenMs <= 0 || takenMs > latestMs ||
          math.max(takenMs, photo.createdAtMs) < oldestRecentMs ||
          photo.id.startsWith('smart_') ||
          photo.assetPath.startsWith('sync://') ||
          !seenPaths.add(photo.assetPath)) {
        continue;
      }
      final geo = OfflineGeoCatalog.resolvePhoto(photo);
      final loc = _cleanLocationLabel(photo.location);
      annotated.add(
        _ClusterAnnotatedEntry(
          entry: entry,
          takenAtMs: takenMs,
          geo: geo,
          meaningfulLocation: loc,
        ),
      );
    }

    if (annotated.length < safeMinPhotos) {
      return const <SmartAlbumSuggestion>[];
    }

    // 按拍摄时间升序聚合连续出游/聚会区间，再按相同时间顺序稳定生成 clusterId。
    annotated.sort((a, b) {
      final byTime = a.takenAtMs.compareTo(b.takenAtMs);
      return byTime != 0 ? byTime : a.entry.photo.id.compareTo(b.entry.photo.id);
    });

    final clusters = <List<_ClusterAnnotatedEntry>>[];
    var current = <_ClusterAnnotatedEntry>[annotated.first];
    for (var i = 1; i < annotated.length; i++) {
      final prev = current.last;
      final next = annotated[i];
      if (next.takenAtMs - current.first.takenAtMs <= const Duration(days: 4).inMilliseconds &&
          _shouldMergeIntoCluster(
        prev: prev,
        next: next,
        maxTimeGap: maxTimeGap,
        maxDistanceKm: maxDistanceKm,
      )) {
        current.add(next);
      } else {
        clusters.add(current);
        current = <_ClusterAnnotatedEntry>[next];
      }
    }
    clusters.add(current);

    final suggestions = <SmartAlbumSuggestion>[];
    final maxGapMs = maxTimeGap.inMilliseconds;
    for (final cluster in clusters) {
      if (cluster.length < safeMinPhotos) continue;
      if (_isAlreadyOrganizedIntoDedicatedAlbum(cluster, libraryStore)) {
        continue;
      }
      final built = _buildSuggestionFromCluster(
        cluster,
        maxGapMs: maxGapMs,
      );
      if (dismissedClusterIds.contains(built.clusterId)) {
        continue;
      }
      suggestions.add(built);
    }

    suggestions.sort((a, b) {
      final timeCmp = b.endAtMs.compareTo(a.endAtMs);
      if (timeCmp != 0) return timeCmp;
      return b.photoCount.compareTo(a.photoCount);
    });
    return List<SmartAlbumSuggestion>.unmodifiable(suggestions);
  }

  static ({
    int storeId,
    int libraryRevision,
    String dismissedKey,
    String hiddenKey,
    String dateKey,
    List<SmartAlbumSuggestion> result,
  })? _recentSuggestionsCache;

  static List<SmartAlbumSuggestion> recentSuggestions(
    AlbumLibraryStore store, {
    required Set<String> hiddenPhotoIds,
  }) {
    final now = DateTime.now();
    final dateKey = '${now.year}-${now.month}-${now.day}';
    final dismissed = store.dismissedSmartClusterIds;
    final dismissedKey = dismissed.isEmpty
        ? ''
        : ((dismissed.toList()..sort()).join('\u0001'));
    final hiddenKey = hiddenPhotoIds.isEmpty
        ? ''
        : ((hiddenPhotoIds.toList()..sort()).join('\u0001'));
    final storeId = identityHashCode(store);
    final rev = store.libraryRevision;
    final cached = _recentSuggestionsCache;
    if (cached != null &&
        cached.storeId == storeId &&
        cached.libraryRevision == rev &&
        cached.dismissedKey == dismissedKey &&
        cached.hiddenKey == hiddenKey &&
        cached.dateKey == dateKey) {
      return cached.result;
    }
    final computed = List<SmartAlbumSuggestion>.unmodifiable(
      detectSuggestions(
        libraryStore: store,
        dismissedClusterIds: dismissed,
        hiddenPhotoIds: hiddenPhotoIds,
        now: now,
      ).take(3),
    );
    _recentSuggestionsCache = (
      storeId: storeId,
      libraryRevision: rev,
      dismissedKey: dismissedKey,
      hiddenKey: hiddenKey,
      dateKey: dateKey,
      result: computed,
    );
    return computed;
  }

  /// 返回最值得建议成册的顶部推荐卡片（若无返回 `null`）。
  static SmartAlbumSuggestion? detectTopSuggestion({
    required AlbumLibraryStore libraryStore,
    Set<String> dismissedClusterIds = const <String>{},
    Set<String> hiddenPhotoIds = const <String>{},
    int minPhotos = 6,
    Duration maxTimeGap = const Duration(hours: 36),
    double maxDistanceKm = 60.0,
    DateTime? now,
  }) {
    final all = detectSuggestions(
      libraryStore: libraryStore,
      dismissedClusterIds: dismissedClusterIds,
      hiddenPhotoIds: hiddenPhotoIds,
      minPhotos: minPhotos,
      maxTimeGap: maxTimeGap,
      maxDistanceKm: maxDistanceKm,
      now: now,
    );
    return all.isEmpty ? null : all.first;
  }

  /// 为新相册克隆独立 [PhotoItem]（保留拍摄时间、地理、实况视频与 AI 标签等完整元数据）。
  static List<PhotoItem> buildClonedPhotosForNewAlbum(
    List<LibraryPhotoEntry> entries, {
    String? albumSeed,
  }) {
    final seed = (albumSeed == null || albumSeed.trim().isEmpty)
        ? DateTime.now().millisecondsSinceEpoch.toString()
        : albumSeed.trim();
    final out = <PhotoItem>[];
    for (var i = 0; i < entries.length; i++) {
      final source = entries[i].photo;
      out.add(
        source.copyWith(
          id: 'smart_${seed}_${i + 1}_${_fnv1aHex(source.id)}',
        ),
      );
    }
    return List<PhotoItem>.unmodifiable(out);
  }

  static int _resolveValidTakenAtMs(PhotoItem photo) {
    final direct = photo.takenAtMs ?? photo.capturedAtEpochMs;
    if (direct != null && direct > 0) return direct;
    final parsed = LibraryQuerySelector.parseDateString(photo.dateLabel);
    if (parsed != null) return parsed.millisecondsSinceEpoch;
    return photo.createdAtMs > 0 ? photo.createdAtMs : 0;
  }

  static String _cleanLocationLabel(String raw) {
    final trimmed = raw.trim();
    if (_genericLocationTokens.contains(trimmed)) return '';
    return trimmed;
  }

  static bool _shouldMergeIntoCluster({
    required _ClusterAnnotatedEntry prev,
    required _ClusterAnnotatedEntry next,
    required Duration maxTimeGap,
    required double maxDistanceKm,
  }) {
    final deltaMs = next.takenAtMs - prev.takenAtMs;
    if (deltaMs < 0 || deltaMs > maxTimeGap.inMilliseconds) {
      return false;
    }

    final geoA = prev.geo;
    final geoB = next.geo;
    if (geoA != null && geoB != null) {
      if (geoA.city == geoB.city) return true;
      final km = _haversineKm(
        geoA.latitude,
        geoA.longitude,
        geoB.latitude,
        geoB.longitude,
      );
      return km <= maxDistanceKm;
    }

    if (prev.meaningfulLocation.isNotEmpty &&
        next.meaningfulLocation.isNotEmpty) {
      final a = prev.meaningfulLocation.toLowerCase();
      final b = next.meaningfulLocation.toLowerCase();
      if (a == b || a.contains(b) || b.contains(a)) {
        return true;
      }
      if (geoA == null && geoB == null) {
        return false;
      }
    }

    // 缺少精确定位但属于同一半天（<= 12h）的聚会或连续记录，仍允许归入同一记忆簇。
    return deltaMs <= const Duration(hours: 12).inMilliseconds;
  }

  static bool _isAlreadyOrganizedIntoDedicatedAlbum(
    List<_ClusterAnnotatedEntry> cluster,
    AlbumLibraryStore libraryStore,
  ) {
    final countsByAlbum = <String, int>{};
    for (final item in cluster) {
      final id = item.entry.album.albumId;
      countsByAlbum[id] = (countsByAlbum[id] ?? 0) + 1;
    }
    if (countsByAlbum.isEmpty) return false;
    String? dominantAlbumId;
    var dominantCount = 0;
    for (final entry in countsByAlbum.entries) {
      if (entry.value > dominantCount) {
        dominantCount = entry.value;
        dominantAlbumId = entry.key;
      }
    }
    if (dominantAlbumId == null) return false;
    final dominantRatio = dominantCount / cluster.length;
    if (dominantRatio < 0.75) return false;

    final album = libraryStore.albumById(dominantAlbumId);
    if (album == null) return false;
    final maxDedicatedAlbumSize = (cluster.length * 1.35).ceil();
    return album.photos.length <= maxDedicatedAlbumSize;
  }

  static SmartAlbumSuggestion _buildSuggestionFromCluster(
    List<_ClusterAnnotatedEntry> cluster, {
    required int maxGapMs,
  }) {
    final cityCounts = <String, int>{};
    final locationCounts = <String, int>{};
    final categoryCounts = <VisionCategory, int>{};
    var weekendCount = 0;
    var gatheringSignalCount = 0;

    for (final item in cluster) {
      final photo = item.entry.photo;
      final dt = DateTime.fromMillisecondsSinceEpoch(item.takenAtMs);
      if (dt.weekday == DateTime.saturday || dt.weekday == DateTime.sunday) {
        weekendCount++;
      }
      final city = item.geo?.city.trim() ?? '';
      if (city.isNotEmpty) {
        cityCounts[city] = (cityCounts[city] ?? 0) + 1;
      }
      if (item.meaningfulLocation.isNotEmpty) {
        locationCounts[item.meaningfulLocation] =
            (locationCounts[item.meaningfulLocation] ?? 0) + 1;
      }
      for (final cat in VisionCategory.values) {
        if (photo.matchesVisionCategory(cat)) {
          categoryCounts[cat] = (categoryCounts[cat] ?? 0) + 1;
        }
      }
      if (_isGatheringPhoto(photo)) {
        gatheringSignalCount++;
      }
    }

    final topCity = _topKeyByCount(cityCounts);
    final topLoc = _topKeyByCount(locationCounts);
    final placeLabel = _pickPlaceLabel(city: topCity, location: topLoc);
    final topVision = _topVisionCategory(categoryCounts);
    final isWeekend = weekendCount * 2 >= cluster.length;
    final isGathering = gatheringSignalCount * 3 >= cluster.length;

    final String prefix;
    final String topicLabel;
    final String suggestedCategory;
    if (isGathering) {
      prefix = isWeekend ? '周末聚会' : '欢聚';
      topicLabel = '聚会合影';
      suggestedCategory = topVision == VisionCategory.food ? '美食' : '日常';
    } else if (placeLabel.isNotEmpty) {
      prefix = isWeekend ? '周末' : '出游';
      topicLabel = topVision?.label ?? '旅途回忆';
      suggestedCategory = '旅行';
    } else if (topVision != null) {
      prefix = isWeekend ? '周末' : '美好时光';
      topicLabel = topVision.label;
      suggestedCategory = switch (topVision) {
        VisionCategory.food => '美食',
        VisionCategory.scenery || VisionCategory.travel => '旅行',
        _ => '日常',
      };
    } else {
      prefix = isWeekend ? '周末时光' : '出游时光';
      topicLabel = '新回忆';
      suggestedCategory = '日常';
    }

    final String title;
    if (placeLabel.isNotEmpty) {
      title = '$prefix·$placeLabel';
    } else if (topVision != null) {
      title = '$prefix·${topVision.label}';
    } else {
      title = prefix;
    }

    final headline = '发现$title ${cluster.length} 张新回忆，一键建册？';

    final startAtMs = cluster.first.takenAtMs;
    final endAtMs = cluster.last.takenAtMs;
    final dateSpan = _formatDateSpan(startAtMs, endAtMs);
    final subtitleParts = <String>[
      dateSpan,
      if (placeLabel.isNotEmpty) placeLabel,
      if (topicLabel.isNotEmpty) topicLabel,
    ];
    final subtitle = subtitleParts.join(' · ');

    // 最新照片排在前作为新相册封面，其余保留时序。
    final orderedEntries = cluster.map((e) => e.entry).toList(growable: false);
    final coverPhoto = _pickBestCover(orderedEntries);
    final photoIds = orderedEntries
        .map((e) => e.photo.id)
        .toList(growable: false);

    final bucketHours = math.max(1, maxGapMs ~/ 3600000);
    final startDayBucket = startAtMs ~/ 86400000;
    final endDayBucket = endAtMs ~/ 86400000;
    final sigInput =
        '${startDayBucket}_${endDayBucket}_${bucketHours}_${photoIds.join('|')}';
    final clusterId = 'cluster_${_fnv1aHex(sigInput)}';

    return SmartAlbumSuggestion(
      clusterId: clusterId,
      title: title,
      headline: headline,
      subtitle: subtitle,
      suggestedCategory: suggestedCategory,
      cityName: topCity,
      locationLabel: placeLabel,
      visionTopicLabel: topicLabel,
      isWeekend: isWeekend,
      isGathering: isGathering,
      entries: List<LibraryPhotoEntry>.unmodifiable(orderedEntries),
      photoIds: List<String>.unmodifiable(photoIds),
      coverPhoto: coverPhoto,
      startAtMs: startAtMs,
      endAtMs: endAtMs,
    );
  }

  static bool _isGatheringPhoto(PhotoItem photo) {
    if ((photo.faceCount ?? 0) >= 3) return true;
    final combined = '${photo.caption} ${photo.effectiveAutoTags.join(' ')}'
        .toLowerCase();
    for (final kw in _gatheringKeywords) {
      if (combined.contains(kw)) return true;
    }
    return false;
  }

  static String _pickPlaceLabel({
    required String city,
    required String location,
  }) {
    if (location.isNotEmpty) {
      if (city.isNotEmpty &&
          !location.contains(city) &&
          location.length <= 6) {
        return '$city$location';
      }
      return location;
    }
    return city;
  }

  static String _topKeyByCount(Map<String, int> counts) {
    var bestKey = '';
    var bestVal = 0;
    for (final entry in counts.entries) {
      if (entry.value > bestVal) {
        bestVal = entry.value;
        bestKey = entry.key;
      }
    }
    return bestKey;
  }

  static VisionCategory? _topVisionCategory(Map<VisionCategory, int> counts) {
    VisionCategory? best;
    var bestVal = 0;
    for (final entry in counts.entries) {
      if (entry.value > bestVal) {
        bestVal = entry.value;
        best = entry.key;
      }
    }
    return best;
  }

  static PhotoItem _pickBestCover(List<LibraryPhotoEntry> entries) {
    for (final e in entries.reversed) {
      if (e.photo.hasFaceFocus) return e.photo;
    }
    return entries.last.photo;
  }

  static String _formatDateSpan(int startMs, int endMs) {
    final s = DateTime.fromMillisecondsSinceEpoch(startMs);
    final e = DateTime.fromMillisecondsSinceEpoch(endMs);
    String fmt(DateTime d) =>
        '${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}';
    if (s.year == e.year && s.month == e.month && s.day == e.day) {
      return '${s.year}.${fmt(s)}';
    }
    return '${fmt(s)}–${fmt(e)}';
  }

  static String _fnv1aHex(String input) {
    var hash = 0x811c9dc5;
    for (final code in input.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static double _haversineKm(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const earthRadiusKm = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLng = (lng2 - lng1) * math.pi / 180.0;
    final a =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusKm * c;
  }
}
