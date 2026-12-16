import 'package:material_ui/material_ui.dart';

/// 离线端侧智能识图 8 大情侣高频中文视觉聚落。
enum VisionCategory {
  couple(
    storageKey: 'couple',
    label: '双人合照',
    subtitle: '两人并肩同框瞬间',
    icon: Icons.people_outline_rounded,
    keywords: <String>['双人', '合照', '情侣', '合影', '同框', '人像'],
  ),
  scenery(
    storageKey: 'scenery',
    label: '山海风景',
    subtitle: '海边日落与远山云海',
    icon: Icons.landscape_outlined,
    keywords: <String>['山海', '风景', '海边', '大海', '山', '日落', '晚霞', '天空', '湖', '自然'],
  ),
  food(
    storageKey: 'food',
    label: '美食甜点',
    subtitle: '探店咖啡与烟火三餐',
    icon: Icons.restaurant_outlined,
    keywords: <String>['美食', '甜点', '咖啡', '蛋糕', '火锅', '奶茶', '餐厅', '吃饭', '晚饭', '早餐'],
  ),
  night(
    storageKey: 'night',
    label: '夜景星光',
    subtitle: '夜色霓虹与微光星河',
    icon: Icons.nights_stay_outlined,
    keywords: <String>['夜景', '星光', '夜晚', '烟花', '灯光', '霓虹', '月亮', '夜'],
  ),
  pet(
    storageKey: 'pet',
    label: '萌宠时刻',
    subtitle: '猫狗陪伴的治愈瞬间',
    icon: Icons.pets_outlined,
    keywords: <String>['萌宠', '猫', '狗', '宠物', '小猫', '小狗', '猫咪', '狗狗'],
  ),
  flower(
    storageKey: 'flower',
    label: '鲜花植物',
    subtitle: '花束绿植与四季草木',
    icon: Icons.local_florist_outlined,
    keywords: <String>['鲜花', '植物', '花', '花束', '樱花', '玫瑰', '向日葵', '绿植', '草木', '公园'],
  ),
  city(
    storageKey: 'city',
    label: '建筑街拍',
    subtitle: '街角漫步与城市光影',
    icon: Icons.location_city_outlined,
    keywords: <String>['建筑', '街拍', '街头', '城市', '书店', '展馆', '博物馆', '咖啡馆', '街角'],
  ),
  travel(
    storageKey: 'travel',
    label: '旅途雪景',
    subtitle: '车窗在路上与冬日雪季',
    icon: Icons.flight_takeoff_outlined,
    keywords: <String>['旅途', '雪景', '旅行', '下雪', '雪', '火车', '飞机', '自驾', '露营', '在路上'],
  );

  const VisionCategory({
    required this.storageKey,
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.keywords,
  });

  final String storageKey;
  final String label;
  final String subtitle;
  final IconData icon;
  final List<String> keywords;

  /// 将存储标签或中文名称解析为 [VisionCategory]；未命中返回 `null`。
  static VisionCategory? fromTag(String? raw) {
    final cleaned = raw?.trim().toLowerCase();
    if (cleaned == null || cleaned.isEmpty) return null;
    if (cleaned == '萌宠') return VisionCategory.pet;
    for (final cat in VisionCategory.values) {
      if (cat.storageKey == cleaned || cat.label == raw?.trim()) {
        return cat;
      }
    }
    return null;
  }

  /// 将搜索词映射为可能命中的视觉聚落列表（支持中英文关键词）。
  static List<VisionCategory> matchQueryKeywords(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const <VisionCategory>[];
    final matched = <VisionCategory>[];
    for (final cat in VisionCategory.values) {
      if (cat.storageKey == q ||
          cat.label.toLowerCase().contains(q) ||
          cat.keywords.any(
            (kw) => q.contains(kw.toLowerCase()) || kw.toLowerCase().contains(q),
          )) {
        matched.add(cat);
      }
    }
    return List<VisionCategory>.unmodifiable(matched);
  }
}

/// 离线智能识图后台索引进度快照。
@immutable
class VisionIndexProgress {
  const VisionIndexProgress({
    this.indexedCount = 0,
    this.totalCount = 0,
    this.isPaused = false,
    this.isSupported = true,
    this.searchEngine = 'fts5',
  });

  static const VisionIndexProgress idle = VisionIndexProgress();

  final int indexedCount;
  final int totalCount;
  final bool isPaused;
  final bool isSupported;
  final String searchEngine;

  double get fraction => totalCount <= 0
      ? 0.0
      : (indexedCount / totalCount).clamp(0.0, 1.0);

  bool get isComplete => totalCount > 0 && indexedCount >= totalCount;

  VisionIndexProgress copyWith({
    int? indexedCount,
    int? totalCount,
    bool? isPaused,
    bool? isSupported,
    String? searchEngine,
  }) {
    return VisionIndexProgress(
      indexedCount: indexedCount ?? this.indexedCount,
      totalCount: totalCount ?? this.totalCount,
      isPaused: isPaused ?? this.isPaused,
      isSupported: isSupported ?? this.isSupported,
      searchEngine: searchEngine ?? this.searchEngine,
    );
  }
}

/// 单张照片端侧离线识别结果。
@immutable
class PhotoVisionResult {
  const PhotoVisionResult({
    required this.photoId,
    required this.autoTags,
    this.fineTags = const [],
    required this.faceCount,
    this.skipped = false,
    this.focusX,
    this.focusY,
  });

  final String photoId;
  final List<String> autoTags;
  final List<String> fineTags;
  final int faceCount;
  final bool skipped;
  final double? focusX;
  final double? focusY;

  bool get hasFaceFocus =>
      focusX != null &&
      focusY != null &&
      focusX!.isFinite &&
      focusY!.isFinite;

  static double? _parseNormalizedFocus(Object? raw) {
    if (raw is! num || !raw.isFinite) return null;
    return raw.toDouble().clamp(-1.0, 1.0).toDouble();
  }

  static PhotoVisionResult? fromRaw(Object? raw) {
    if (raw is! Map) return null;
    final photoId = raw['photoId']?.toString().trim() ?? '';
    if (photoId.isEmpty) return null;
    final rawTags = raw['autoTags'];
    final tags = <String>{};
    if (rawTags is List) {
      for (final item in rawTags) {
        final t = item?.toString().trim();
        if (t != null && t.isNotEmpty) {
          final resolved = VisionCategory.fromTag(t);
          tags.add(resolved?.storageKey ?? t.toLowerCase());
        }
      }
    }
    final rawFace = raw['faceCount'];
    final faceCount = rawFace is num && rawFace.isFinite && rawFace >= 0
        ? rawFace.toInt()
        : 0;
    if (faceCount >= 2) {
      tags.add(VisionCategory.couple.storageKey);
    }
    final focusX = _parseNormalizedFocus(raw['focusX']);
    final focusY = _parseNormalizedFocus(raw['focusY']);
    return PhotoVisionResult(
      photoId: photoId,
      autoTags: List<String>.unmodifiable(tags),
      fineTags: raw['fineTags'] is List
          ? List.unmodifiable((raw['fineTags'] as List).whereType<String>().toSet())
          : const [],
      faceCount: faceCount,
      skipped: raw['skipped'] == true,
      focusX: focusX,
      focusY: focusY,
    );
  }
}

/// 原生 SQLite WAL/FTS 检索命中项。
@immutable
class SearchIndexMatch {
  const SearchIndexMatch({
    required this.photoId,
    required this.albumId,
    required this.matchedField,
    this.ocrMatchedTermIndexes = const <int>[],
    this.indexedSha256 = '',
    this.hasOcrTermMetadata = false,
  });

  final String photoId;
  final String albumId;
  final String matchedField;
  final List<int> ocrMatchedTermIndexes;
  final String indexedSha256;
  final bool hasOcrTermMetadata;

  static SearchIndexMatch? fromRaw(Object? raw) {
    if (raw is! Map) return null;
    final photoId = raw['photoId']?.toString().trim() ?? '';
    final albumId = raw['albumId']?.toString().trim() ?? '';
    if (photoId.isEmpty) return null;
    final matchedField = raw['matchedField']?.toString().trim() ?? 'caption';
    return SearchIndexMatch(
      photoId: photoId,
      albumId: albumId,
      matchedField: matchedField.isEmpty ? 'caption' : matchedField,
      ocrMatchedTermIndexes: raw['ocrMatchedTermIndexes'] is List
          ? (raw['ocrMatchedTermIndexes'] as List).whereType<int>().where((i) => i >= 0 && i < 8).toList(growable: false)
          : const <int>[],
      indexedSha256: raw['indexedSha256']?.toString() ?? '',
      hasOcrTermMetadata: raw.containsKey('ocrMatchedTermIndexes'),
    );
  }
}
