import 'package:flutter/foundation.dart';

import '../theme/gallery_theme_pack.dart';
import 'bucket_list_model.dart';
import 'time_capsule_model.dart';

/// 桌面杂志小组件的用户偏好配置。
@immutable
class WidgetPreference {
  const WidgetPreference({
    this.sourceMode = sourceModeRecent,
    this.specificAlbumId,
    this.themeOverride,
    this.refreshHours = 6,
    this.privacyTextOnly = false,
    this.showTogetherDays = true,
  });

  static const String sourceModeRecent = 'recent';
  static const String sourceModeAll = 'all';
  static const String sourceModeAlbum = 'album';

  static const List<int> supportedRefreshHours = <int>[1, 3, 6, 12, 24];

  /// 轮播图源模式：`'recent'`（最近收录）、`'all'`（全部公开相册）、`'album'`（指定相册）。
  final String sourceMode;

  /// 当 [sourceMode] 为 `'album'` 时的指定相册 ID。
  final String? specificAlbumId;

  /// 小组件皮肤覆盖：`null` 表示跟随 App 当前阳光桌面主题；
  /// 否则为 `GalleryThemeId.storageValue`（`warm_paper` / `sea_salt` / `tea_herb` / `evening_cinema` / `porcelain` / `graphite_slate`）。
  final String? themeOverride;

  /// 桌面自动刷新间隔（小时），默认 6 小时。
  final int refreshHours;

  /// 防偷窥纯文字模式：开启后桌面小组件不展示任何照片，仅展示情侣署名、相伴天数与纪念日倒数。
  final bool privacyTextOnly;

  /// 是否在桌面小组件展示「相伴 N 天」。
  final bool showTogetherDays;

  static String normalizeSourceMode(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      sourceModeAll => sourceModeAll,
      sourceModeAlbum => sourceModeAlbum,
      _ => sourceModeRecent,
    };
  }

  static String? normalizeThemeOverride(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    for (final id in GalleryThemeId.values) {
      if (id.storageValue == trimmed) return id.storageValue;
    }
    return null;
  }

  static int normalizeRefreshHours(Object? raw) {
    final value = raw is num && raw.isFinite ? raw.toInt() : 6;
    if (value <= 1) return 1;
    if (value >= 24) return 24;
    return value;
  }

  WidgetPreference copyWith({
    String? sourceMode,
    String? specificAlbumId,
    bool clearSpecificAlbumId = false,
    String? themeOverride,
    bool clearThemeOverride = false,
    int? refreshHours,
    bool? privacyTextOnly,
    bool? showTogetherDays,
  }) {
    final nextMode = sourceMode == null
        ? this.sourceMode
        : normalizeSourceMode(sourceMode);
    final nextAlbumId = clearSpecificAlbumId
        ? null
        : (specificAlbumId ?? this.specificAlbumId);
    final nextTheme = clearThemeOverride
        ? null
        : (themeOverride != null
              ? normalizeThemeOverride(themeOverride)
              : this.themeOverride);
    return WidgetPreference(
      sourceMode: nextMode,
      specificAlbumId: nextAlbumId?.trim().isEmpty == true
          ? null
          : nextAlbumId?.trim(),
      themeOverride: nextTheme,
      refreshHours: refreshHours == null
          ? this.refreshHours
          : normalizeRefreshHours(refreshHours),
      privacyTextOnly: privacyTextOnly ?? this.privacyTextOnly,
      showTogetherDays: showTogetherDays ?? this.showTogetherDays,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'sourceMode': sourceMode,
    if (specificAlbumId != null && specificAlbumId!.isNotEmpty)
      'specificAlbumId': specificAlbumId,
    if (themeOverride != null && themeOverride!.isNotEmpty)
      'themeOverride': themeOverride,
    'refreshHours': refreshHours,
    'privacyTextOnly': privacyTextOnly,
    'showTogetherDays': showTogetherDays,
  };

  factory WidgetPreference.fromJson(Object? raw) {
    if (raw is! Map) return const WidgetPreference();
    final rawAlbumId = raw['specificAlbumId'];
    final cleanAlbumId = rawAlbumId is String && rawAlbumId.trim().isNotEmpty
        ? rawAlbumId.trim()
        : null;
    return WidgetPreference(
      sourceMode: normalizeSourceMode(
        raw['sourceMode'] is String ? raw['sourceMode'] as String : null,
      ),
      specificAlbumId: cleanAlbumId,
      themeOverride: normalizeThemeOverride(
        raw['themeOverride'] is String ? raw['themeOverride'] as String : null,
      ),
      refreshHours: normalizeRefreshHours(raw['refreshHours']),
      privacyTextOnly: raw['privacyTextOnly'] == true,
      showTogetherDays: raw['showTogetherDays'] is bool
          ? raw['showTogetherDays'] as bool
          : true,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is WidgetPreference &&
            other.sourceMode == sourceMode &&
            other.specificAlbumId == specificAlbumId &&
            other.themeOverride == themeOverride &&
            other.refreshHours == refreshHours &&
            other.privacyTextOnly == privacyTextOnly &&
            other.showTogetherDays == showTogetherDays;
  }

  @override
  int get hashCode => Object.hash(
    sourceMode,
    specificAlbumId,
    themeOverride,
    refreshHours,
    privacyTextOnly,
    showTogetherDays,
  );
}

/// 独立持久化分舱 `rituals_state.json` 根模型。
/// 预留 [bucketList]（M3）与 [timeCapsules]（M4）可选扩展字段，保证跨版本无损透传。
@immutable
class RitualsState {
  const RitualsState({
    this.schemaVersion = currentSchemaVersion,
    this.widgetPreference = const WidgetPreference(),
    this.bucketList,
    this.timeCapsules = const <Map<String, dynamic>>[],
  });

  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final WidgetPreference widgetPreference;

  /// M3：恋爱 100 件小事原始字典（保持与旧版/扩展字段兼容）。
  final Map<String, dynamic>? bucketList;

  /// M3 强类型视图：恋爱 100 件小事状态。
  BucketListState get parsedBucketList => BucketListState.fromJson(bucketList);

  /// M4：离线时光胶囊信原始字典列表（保持跨版本无损透传）。
  final List<Map<String, dynamic>> timeCapsules;

  /// M4 强类型视图：解析后的离线时光胶囊信列表。
  List<TimeCapsuleEntry> get parsedTimeCapsules {
    final result = <TimeCapsuleEntry>[];
    final seenIds = <String>{};
    for (final raw in timeCapsules) {
      final parsed = TimeCapsuleEntry.fromJson(raw);
      if (parsed != null && seenIds.add(parsed.id)) {
        result.add(parsed);
      }
    }
    return List<TimeCapsuleEntry>.unmodifiable(result);
  }

  RitualsState copyWith({
    int? schemaVersion,
    WidgetPreference? widgetPreference,
    Map<String, dynamic>? bucketList,
    List<Map<String, dynamic>>? timeCapsules,
  }) {
    return RitualsState(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      widgetPreference: widgetPreference ?? this.widgetPreference,
      bucketList: bucketList ?? this.bucketList,
      timeCapsules: timeCapsules ?? this.timeCapsules,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'widgetPreference': widgetPreference.toJson(),
    if (bucketList != null) 'bucketList': bucketList,
    if (timeCapsules.isNotEmpty) 'timeCapsules': timeCapsules,
  };

  factory RitualsState.fromJson(Object? raw) {
    if (raw is! Map) return const RitualsState();
    final rawVersion = raw['schemaVersion'];
    final version =
        rawVersion is num && rawVersion.isFinite && rawVersion.toInt() > 0
        ? rawVersion.toInt()
        : currentSchemaVersion;
    final rawBucket = raw['bucketList'];
    Map<String, dynamic>? parsedBucket;
    if (rawBucket is Map) {
      parsedBucket = rawBucket.map(
        (key, value) => MapEntry<String, dynamic>(key.toString(), value),
      );
    }
    final rawCapsules = raw['timeCapsules'];
    final parsedCapsules = <Map<String, dynamic>>[];
    if (rawCapsules is List) {
      for (final item in rawCapsules) {
        if (item is Map) {
          parsedCapsules.add(
            item.map(
              (key, value) => MapEntry<String, dynamic>(key.toString(), value),
            ),
          );
        }
      }
    }
    return RitualsState(
      schemaVersion: version,
      widgetPreference: WidgetPreference.fromJson(raw['widgetPreference']),
      bucketList: parsedBucket,
      timeCapsules: List<Map<String, dynamic>>.unmodifiable(parsedCapsules),
    );
  }
}
