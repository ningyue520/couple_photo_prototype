import 'package:flutter/foundation.dart';

/// 「恋爱 100 件小事」五大篇章分类。
enum BucketChapter {
  seasons('seasons', '四季烟火', '一起把春夏秋冬过成诗'),
  travel('travel', '远行看世界', '把脚步印在山海与远方'),
  dining('dining', '两人三餐', '一屋两人，三餐四季的烟火气'),
  midnight('midnight', '深夜仪式', '只在夜色里分享的温柔时刻'),
  milestones('milestones', '成长里程碑', '一起变好的每一个珍贵节点');

  const BucketChapter(this.storageKey, this.label, this.subtitle);

  final String storageKey;
  final String label;
  final String subtitle;

  static BucketChapter fromStorage(String? raw) {
    final cleaned = raw?.trim().toLowerCase();
    for (final chapter in BucketChapter.values) {
      if (chapter.storageKey == cleaned || chapter.label == raw?.trim()) {
        return chapter;
      }
    }
    return BucketChapter.milestones;
  }
}

/// 单条恋爱小事条目定义（统一内置 `NO.001–NO.100` 与用户自定义条目）。
@immutable
class BucketListItemDef {
  const BucketListItemDef({
    required this.id,
    required this.number,
    required this.title,
    required this.subtitle,
    required this.chapter,
    this.suggestedVisionTags = const <String>[],
    this.suggestedKeywords = const <String>[],
    this.isCustom = false,
  });

  final String id;
  final int number;
  final String title;
  final String subtitle;
  final BucketChapter chapter;
  final List<String> suggestedVisionTags;
  final List<String> suggestedKeywords;
  final bool isCustom;

  /// 等宽编号标签，如 `NO.001`、`NO.100`；自定义条目标为 `MY.01`。
  String get codeLabel => isCustom
      ? 'MY.${number.toString().padLeft(2, '0')}'
      : 'NO.${number.toString().padLeft(3, '0')}';
}

/// 单条恋爱小事的点亮完成记录（支持绑定照片、随笔与删图/暗室退化快照）。
@immutable
class BucketCompletionRecord {
  const BucketCompletionRecord({
    required this.itemId,
    required this.completedAtMs,
    this.photoId,
    this.albumId,
    this.photoPathSnapshot,
    this.note = '',
  });

  final String itemId;
  final int completedAtMs;
  final String? photoId;
  final String? albumId;
  final String? photoPathSnapshot;
  final String note;

  bool get hasPhotoReference =>
      (photoId != null && photoId!.trim().isNotEmpty) ||
      (photoPathSnapshot != null && photoPathSnapshot!.trim().isNotEmpty);

  BucketCompletionRecord copyWith({
    int? completedAtMs,
    String? photoId,
    String? albumId,
    String? photoPathSnapshot,
    String? note,
    bool clearPhoto = false,
  }) {
    return BucketCompletionRecord(
      itemId: itemId,
      completedAtMs: completedAtMs ?? this.completedAtMs,
      photoId: clearPhoto ? null : (photoId ?? this.photoId),
      albumId: clearPhoto ? null : (albumId ?? this.albumId),
      photoPathSnapshot: clearPhoto
          ? null
          : (photoPathSnapshot ?? this.photoPathSnapshot),
      note: note ?? this.note,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'itemId': itemId,
    'completedAtMs': completedAtMs,
    if (photoId != null && photoId!.trim().isNotEmpty) 'photoId': photoId,
    if (albumId != null && albumId!.trim().isNotEmpty) 'albumId': albumId,
    if (photoPathSnapshot != null && photoPathSnapshot!.trim().isNotEmpty)
      'photoPathSnapshot': photoPathSnapshot,
    if (note.trim().isNotEmpty) 'note': note.trim(),
  };

  static BucketCompletionRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final itemId = raw['itemId']?.toString().trim() ?? '';
    if (itemId.isEmpty) return null;
    final rawMs = raw['completedAtMs'];
    final completedAtMs = rawMs is num && rawMs.isFinite && rawMs >= 0
        ? rawMs.toInt()
        : 0;
    final photoId = raw['photoId']?.toString().trim();
    final albumId = raw['albumId']?.toString().trim();
    final photoPath = raw['photoPathSnapshot']?.toString().trim();
    final note = raw['note']?.toString().trim() ?? '';
    return BucketCompletionRecord(
      itemId: itemId,
      completedAtMs: completedAtMs,
      photoId: photoId != null && photoId.isNotEmpty ? photoId : null,
      albumId: albumId != null && albumId.isNotEmpty ? albumId : null,
      photoPathSnapshot: photoPath != null && photoPath.isNotEmpty
          ? photoPath
          : null,
      note: note,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is BucketCompletionRecord &&
            other.itemId == itemId &&
            other.completedAtMs == completedAtMs &&
            other.photoId == photoId &&
            other.albumId == albumId &&
            other.photoPathSnapshot == photoPathSnapshot &&
            other.note == note;
  }

  @override
  int get hashCode => Object.hash(
    itemId,
    completedAtMs,
    photoId,
    albumId,
    photoPathSnapshot,
    note,
  );
}

/// 用户自定义新增的恋爱小事条目。
@immutable
class CustomBucketItem {
  const CustomBucketItem({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.chapter = BucketChapter.milestones,
    required this.createdAtMs,
  });

  final String id;
  final String title;
  final String subtitle;
  final BucketChapter chapter;
  final int createdAtMs;

  CustomBucketItem copyWith({
    String? title,
    String? subtitle,
    BucketChapter? chapter,
  }) {
    return CustomBucketItem(
      id: id,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      chapter: chapter ?? this.chapter,
      createdAtMs: createdAtMs,
    );
  }

  BucketListItemDef toDef(int index) => BucketListItemDef(
    id: id,
    number: index + 1,
    title: title,
    subtitle: subtitle.isNotEmpty ? subtitle : '我们专属的心愿清单',
    chapter: chapter,
    isCustom: true,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    if (subtitle.trim().isNotEmpty) 'subtitle': subtitle.trim(),
    'chapter': chapter.storageKey,
    'createdAtMs': createdAtMs,
  };

  static CustomBucketItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    final title = raw['title']?.toString().trim() ?? '';
    if (id.isEmpty || title.isEmpty) return null;
    final subtitle = raw['subtitle']?.toString().trim() ?? '';
    final chapter = BucketChapter.fromStorage(raw['chapter']?.toString());
    final rawMs = raw['createdAtMs'];
    final createdAtMs = rawMs is num && rawMs.isFinite && rawMs >= 0
        ? rawMs.toInt()
        : 0;
    return CustomBucketItem(
      id: id,
      title: title,
      subtitle: subtitle,
      chapter: chapter,
      createdAtMs: createdAtMs,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CustomBucketItem &&
            other.id == id &&
            other.title == title &&
            other.subtitle == subtitle &&
            other.chapter == chapter &&
            other.createdAtMs == createdAtMs;
  }

  @override
  int get hashCode => Object.hash(id, title, subtitle, chapter, createdAtMs);
}

/// 持久化于 `rituals_state.json['bucketList']` 的恋爱 100 件小事完整状态。
@immutable
class BucketListState {
  const BucketListState({
    this.completions = const <String, BucketCompletionRecord>{},
    this.customItems = const <CustomBucketItem>[],
    this.hiddenIds = const <String>{},
  });

  static const BucketListState empty = BucketListState();

  final Map<String, BucketCompletionRecord> completions;
  final List<CustomBucketItem> customItems;
  final Set<String> hiddenIds;

  bool isCompleted(String itemId) => completions.containsKey(itemId);
  bool isHidden(String itemId) => hiddenIds.contains(itemId);
  BucketCompletionRecord? completionOf(String itemId) => completions[itemId];

  int get completedCount =>
      completions.keys.where((id) => !hiddenIds.contains(id)).length;

  BucketListState copyWith({
    Map<String, BucketCompletionRecord>? completions,
    List<CustomBucketItem>? customItems,
    Set<String>? hiddenIds,
  }) {
    return BucketListState(
      completions: completions == null
          ? this.completions
          : Map<String, BucketCompletionRecord>.unmodifiable(completions),
      customItems: customItems == null
          ? this.customItems
          : List<CustomBucketItem>.unmodifiable(customItems),
      hiddenIds: hiddenIds == null
          ? this.hiddenIds
          : Set<String>.unmodifiable(hiddenIds),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'completions': completions.map((k, v) => MapEntry(k, v.toJson())),
    if (customItems.isNotEmpty)
      'customItems': customItems.map((e) => e.toJson()).toList(growable: false),
    if (hiddenIds.isNotEmpty) 'hiddenIds': hiddenIds.toList(growable: false),
  };

  factory BucketListState.fromJson(Object? raw) {
    if (raw is! Map) return empty;
    final completions = <String, BucketCompletionRecord>{};
    final rawCompletions = raw['completions'];
    if (rawCompletions is Map) {
      for (final entry in rawCompletions.entries) {
        final parsed = BucketCompletionRecord.fromJson(entry.value);
        if (parsed != null) {
          completions[parsed.itemId] = parsed;
        }
      }
    } else if (rawCompletions is List) {
      for (final item in rawCompletions) {
        final parsed = BucketCompletionRecord.fromJson(item);
        if (parsed != null) {
          completions[parsed.itemId] = parsed;
        }
      }
    }
    // 兼容早期测试占位格式 `{'completed': ['NO.001']}`
    final legacyCompleted = raw['completed'];
    if (legacyCompleted is List) {
      for (final item in legacyCompleted) {
        final id = item?.toString().trim() ?? '';
        if (id.isNotEmpty && !completions.containsKey(id)) {
          completions[id] = BucketCompletionRecord(
            itemId: id,
            completedAtMs: 0,
          );
        }
      }
    }

    final customItems = <CustomBucketItem>[];
    final seenCustom = <String>{};
    final rawCustom = raw['customItems'];
    if (rawCustom is List) {
      for (final item in rawCustom) {
        final parsed = CustomBucketItem.fromJson(item);
        if (parsed != null && seenCustom.add(parsed.id)) {
          customItems.add(parsed);
        }
      }
    }

    final hiddenIds = <String>{};
    final rawHidden = raw['hiddenIds'];
    if (rawHidden is List) {
      for (final item in rawHidden) {
        final id = item?.toString().trim() ?? '';
        if (id.isNotEmpty) hiddenIds.add(id);
      }
    }

    return BucketListState(
      completions: Map<String, BucketCompletionRecord>.unmodifiable(
        completions,
      ),
      customItems: List<CustomBucketItem>.unmodifiable(customItems),
      hiddenIds: Set<String>.unmodifiable(hiddenIds),
    );
  }
}
