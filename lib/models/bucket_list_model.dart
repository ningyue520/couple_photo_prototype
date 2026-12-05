import 'package:flutter/foundation.dart';

/// 《恋爱百事志》三卷体系。
enum BucketVolume {
  volume1(1, '第一卷', '初见与烟火', 'NO.001–NO.100'),
  volume2(2, '第二卷', '深海与共鸣', 'NO.101–NO.200'),
  volume3(3, '第三卷', '我们的续篇', '无限自定义');

  const BucketVolume(
    this.volumeNumber,
    this.shortLabel,
    this.title,
    this.rangeLabel,
  );

  final int volumeNumber;
  final String shortLabel;
  final String title;
  final String rangeLabel;

  String get fullTitle => '$shortLabel《$title》';
}

/// 《恋爱百事志》篇章分类：
/// - 第一卷《初见与烟火》五大篇章（NO.001–NO.100）
/// - 第二卷《深海与共鸣》五大进阶篇章（NO.101–NO.200）
enum BucketChapter {
  // 第一卷：初见与烟火
  seasons('seasons', '四季烟火', '一起把春夏秋冬过成诗', volume: BucketVolume.volume1),
  travel('travel', '远行看世界', '把脚步印在山海与远方', volume: BucketVolume.volume1),
  dining('dining', '两人三餐', '一屋两人，三餐四季的烟火气', volume: BucketVolume.volume1),
  midnight('midnight', '深夜仪式', '只在夜色里分享的温柔时刻', volume: BucketVolume.volume1),
  milestones('milestones', '成长里程碑', '一起变好的每一个珍贵节点', volume: BucketVolume.volume1),

  // 第二卷：深海与共鸣（进阶 100 件）
  soulResonance(
    'soul_resonance',
    '灵魂对话与情绪同频',
    '向内心深处探索，接住彼此的脆弱与光',
    volume: BucketVolume.volume2,
  ),
  sharedSkills(
    'shared_skills',
    '携手挑战与共同技能',
    '走出舒适圈，一起解锁双人进阶成就',
    volume: BucketVolume.volume2,
  ),
  coCreationHome(
    'co_creation_home',
    '共同创造与家的模样',
    '用双手一点点把理想生活变成现实',
    volume: BucketVolume.volume2,
  ),
  contrastRomance(
    'contrast_romance',
    '反差浪漫与惊喜策划',
    '跳出惯性日常，给平淡日子造一场心动',
    volume: BucketVolume.volume2,
  ),
  longTermVow(
    'long_term_vow',
    '长远盟约与岁月见证',
    '跨越时间尺度，把爱写进更漫长的未来',
    volume: BucketVolume.volume2,
  );

  const BucketChapter(
    this.storageKey,
    this.label,
    this.subtitle, {
    required this.volume,
  });

  final String storageKey;
  final String label;
  final String subtitle;
  final BucketVolume volume;

  static const List<BucketChapter> volume1Chapters = <BucketChapter>[
    seasons,
    travel,
    dining,
    midnight,
    milestones,
  ];

  static const List<BucketChapter> volume2Chapters = <BucketChapter>[
    soulResonance,
    sharedSkills,
    coCreationHome,
    contrastRomance,
    longTermVow,
  ];

  static List<BucketChapter> chaptersFor(BucketVolume volume) {
    return switch (volume) {
      BucketVolume.volume1 => volume1Chapters,
      BucketVolume.volume2 => volume2Chapters,
      BucketVolume.volume3 => volume1Chapters,
    };
  }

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

/// 将任意本地 [DateTime] 规范化为 `YYYY-MM-DD` 自然日键。
String formatBucketDayKey(DateTime date) {
  final y = date.year.toString().padLeft(4, '0');
  final m = date.month.toString().padLeft(2, '0');
  final d = date.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// 尝试解析 `YYYY-MM-DD` 或 `YYYY.MM.DD` 为本地日期键值。
String? normalizeBucketDayKey(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final parts = trimmed.split(RegExp(r'[./-]'));
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  if (y < 1900 || y > 2200 || m < 1 || m > 12 || d < 1 || d > 31) return null;
  final dt = DateTime(y, m, d);
  if (dt.year != y || dt.month != m || dt.day != d) return null;
  return formatBucketDayKey(dt);
}

/// 单条恋爱小事条目定义（统一第一卷 `NO.001–NO.100`、第二卷 `NO.101–NO.200` 与第三卷自定义条目）。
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
    this.volumeOverride,
  });

  final String id;
  final int number;
  final String title;
  final String subtitle;
  final BucketChapter chapter;
  final List<String> suggestedVisionTags;
  final List<String> suggestedKeywords;
  final bool isCustom;
  final BucketVolume? volumeOverride;

  BucketVolume get volume =>
      volumeOverride ?? (isCustom ? BucketVolume.volume3 : chapter.volume);

  /// 等宽编号标签，如 `NO.001`、`NO.200`；自定义条目标为 `MY.01`。
  String get codeLabel => isCustom
      ? 'MY.${number.toString().padLeft(2, '0')}'
      : 'NO.${number.toString().padLeft(3, '0')}';
}

/// 单条恋爱小事的点亮完成记录（支持绑定照片、见证语、自然日键、现场打卡徽章、地点与删图/暗室退化快照）。
@immutable
class BucketCompletionRecord {
  const BucketCompletionRecord({
    required this.itemId,
    required this.completedAtMs,
    this.photoId,
    this.albumId,
    this.photoPathSnapshot,
    this.note = '',
    this.completedDayKey,
    this.isLiveOnSite = false,
    this.locationLabel,
  });

  final String itemId;
  final int completedAtMs;
  final String? photoId;
  final String? albumId;
  final String? photoPathSnapshot;
  final String note;

  /// 本地自然日 `YYYY-MM-DD`，用于每日最多正式点亮 1 件校验。
  final String? completedDayKey;

  /// 是否在「本周约定」当日现拍点亮（叠加「现场打卡 ✨」金色徽章）。
  final bool isLiveOnSite;

  /// EXIF 或手动记录的地点标签。
  final String? locationLabel;

  bool get hasPhotoReference =>
      (photoId != null && photoId!.trim().isNotEmpty) ||
      (photoPathSnapshot != null && photoPathSnapshot!.trim().isNotEmpty);

  /// 优先返回显式 `completedDayKey`，否则按 `completedAtMs` 推导本地自然日键。
  String? get effectiveDayKey {
    final normalized = normalizeBucketDayKey(completedDayKey);
    if (normalized != null) return normalized;
    if (completedAtMs > 0 && completedAtMs <= 4102444800000) {
      return formatBucketDayKey(
        DateTime.fromMillisecondsSinceEpoch(completedAtMs),
      );
    }
    return null;
  }

  BucketCompletionRecord copyWith({
    int? completedAtMs,
    String? photoId,
    String? albumId,
    String? photoPathSnapshot,
    String? note,
    String? completedDayKey,
    bool? isLiveOnSite,
    String? locationLabel,
    bool clearPhoto = false,
    bool clearLocation = false,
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
      completedDayKey: completedDayKey ?? this.completedDayKey,
      isLiveOnSite: isLiveOnSite ?? this.isLiveOnSite,
      locationLabel: clearLocation
          ? null
          : (locationLabel ?? this.locationLabel),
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
    if (completedDayKey != null && completedDayKey!.trim().isNotEmpty)
      'completedDayKey': completedDayKey!.trim(),
    if (isLiveOnSite) 'isLiveOnSite': true,
    if (locationLabel != null && locationLabel!.trim().isNotEmpty)
      'locationLabel': locationLabel!.trim(),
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
    final dayKey = normalizeBucketDayKey(raw['completedDayKey']?.toString());
    final isLiveOnSite = raw['isLiveOnSite'] == true;
    final location = raw['locationLabel']?.toString().trim();
    return BucketCompletionRecord(
      itemId: itemId,
      completedAtMs: completedAtMs,
      photoId: photoId != null && photoId.isNotEmpty ? photoId : null,
      albumId: albumId != null && albumId.isNotEmpty ? albumId : null,
      photoPathSnapshot: photoPath != null && photoPath.isNotEmpty
          ? photoPath
          : null,
      note: note,
      completedDayKey: dayKey,
      isLiveOnSite: isLiveOnSite,
      locationLabel: location != null && location.isNotEmpty ? location : null,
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
            other.note == note &&
            other.completedDayKey == completedDayKey &&
            other.isLiveOnSite == isLiveOnSite &&
            other.locationLabel == locationLabel;
  }

  @override
  int get hashCode => Object.hash(
    itemId,
    completedAtMs,
    photoId,
    albumId,
    photoPathSnapshot,
    note,
    completedDayKey,
    isLiveOnSite,
    locationLabel,
  );
}

/// 用户自定义新增的恋爱小事条目（归属第三卷《我们的续篇》）。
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
    volumeOverride: BucketVolume.volume3,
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

/// 持久化于 `rituals_state.json['bucketList']` 的《恋爱百事志》完整状态。
@immutable
class BucketListState {
  const BucketListState({
    this.completions = const <String, BucketCompletionRecord>{},
    this.customItems = const <CustomBucketItem>[],
    this.hiddenIds = const <String>{},
    this.tomorrowPromiseItemId,
    this.weeklyPromiseItemId,
    this.weeklyPromiseDayKey,
    this.volume2Unlocked = false,
  });

  static const BucketListState empty = BucketListState();

  final Map<String, BucketCompletionRecord> completions;
  final List<CustomBucketItem> customItems;
  final Set<String> hiddenIds;

  /// 明日约定小事 ID（当日已点亮 1 件后引导种草）。
  final String? tomorrowPromiseItemId;

  /// 本周约定小事 ID（今日灵感抽签设为本周约定）。
  final String? weeklyPromiseItemId;

  /// 本周约定的计划日期键（`YYYY-MM-DD`），在约定当日现拍点亮叠加「现场打卡 ✨」。
  final String? weeklyPromiseDayKey;

  /// 第二卷《深海与共鸣》是否已完成启封解锁仪式（需第一卷 100 / 100）。
  final bool volume2Unlocked;

  bool isCompleted(String itemId) => completions.containsKey(itemId);
  bool isHidden(String itemId) => hiddenIds.contains(itemId);
  BucketCompletionRecord? completionOf(String itemId) => completions[itemId];

  int get completedCount =>
      completions.keys.where((id) => !hiddenIds.contains(id)).length;

  BucketListState copyWith({
    Map<String, BucketCompletionRecord>? completions,
    List<CustomBucketItem>? customItems,
    Set<String>? hiddenIds,
    String? tomorrowPromiseItemId,
    bool clearTomorrowPromise = false,
    String? weeklyPromiseItemId,
    String? weeklyPromiseDayKey,
    bool clearWeeklyPromise = false,
    bool? volume2Unlocked,
  }) {
    final nextTomorrow = clearTomorrowPromise
        ? null
        : (tomorrowPromiseItemId ?? this.tomorrowPromiseItemId);
    final nextWeeklyId = clearWeeklyPromise
        ? null
        : (weeklyPromiseItemId ?? this.weeklyPromiseItemId);
    final nextWeeklyDay = clearWeeklyPromise
        ? null
        : (weeklyPromiseDayKey ?? this.weeklyPromiseDayKey);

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
      tomorrowPromiseItemId: nextTomorrow?.trim().isEmpty == true
          ? null
          : nextTomorrow?.trim(),
      weeklyPromiseItemId: nextWeeklyId?.trim().isEmpty == true
          ? null
          : nextWeeklyId?.trim(),
      weeklyPromiseDayKey: normalizeBucketDayKey(nextWeeklyDay),
      volume2Unlocked: volume2Unlocked ?? this.volume2Unlocked,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'completions': completions.map((k, v) => MapEntry(k, v.toJson())),
    if (customItems.isNotEmpty)
      'customItems': customItems.map((e) => e.toJson()).toList(growable: false),
    if (hiddenIds.isNotEmpty) 'hiddenIds': hiddenIds.toList(growable: false),
    if (tomorrowPromiseItemId != null && tomorrowPromiseItemId!.isNotEmpty)
      'tomorrowPromiseItemId': tomorrowPromiseItemId,
    if (weeklyPromiseItemId != null && weeklyPromiseItemId!.isNotEmpty)
      'weeklyPromiseItemId': weeklyPromiseItemId,
    if (weeklyPromiseDayKey != null && weeklyPromiseDayKey!.isNotEmpty)
      'weeklyPromiseDayKey': weeklyPromiseDayKey,
    if (volume2Unlocked) 'volume2Unlocked': true,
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

    final rawTomorrow = raw['tomorrowPromiseItemId']?.toString().trim();
    final rawWeekly = raw['weeklyPromiseItemId']?.toString().trim();
    final rawWeeklyDay = normalizeBucketDayKey(
      raw['weeklyPromiseDayKey']?.toString(),
    );

    return BucketListState(
      completions: Map<String, BucketCompletionRecord>.unmodifiable(
        completions,
      ),
      customItems: List<CustomBucketItem>.unmodifiable(customItems),
      hiddenIds: Set<String>.unmodifiable(hiddenIds),
      tomorrowPromiseItemId: rawTomorrow != null && rawTomorrow.isNotEmpty
          ? rawTomorrow
          : null,
      weeklyPromiseItemId: rawWeekly != null && rawWeekly.isNotEmpty
          ? rawWeekly
          : null,
      weeklyPromiseDayKey: rawWeeklyDay,
      volume2Unlocked: raw['volume2Unlocked'] == true,
    );
  }
}
