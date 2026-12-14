import 'package:material_ui/material_ui.dart';

import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../models/trash_item_model.dart';
import '../models/vision_cluster_model.dart';

/// 全库照片时间流条目，附带所属相册引用以便看图页与操作面板复用。
class LibraryPhotoEntry {
  const LibraryPhotoEntry({required this.album, required this.photo});

  final AlbumModel album;
  final PhotoItem photo;
}

/// V10 端侧 7 枚莫兰迪/自然主色调色票枚举：
/// 直接复用 [PhotoItem] 已持久化的自适应调色板，零额外图像解码算力。
enum PhotoColorTone {
  sunsetOrange(
    storageKey: 'sunset_orange',
    label: '日落暖橙',
    swatchColor: Color(0xFFD68C59),
  ),
  coastalBlue(
    storageKey: 'coastal_blue',
    label: '海岸湛蓝',
    swatchColor: Color(0xFF5D8AA8),
  ),
  forestGreen(
    storageKey: 'forest_green',
    label: '林间青绿',
    swatchColor: Color(0xFF5E8B6E),
  ),
  nightIndigo(
    storageKey: 'night_indigo',
    label: '夜色深蓝',
    swatchColor: Color(0xFF334366),
  ),
  snowWhite(
    storageKey: 'snow_white',
    label: '雪地纯白',
    swatchColor: Color(0xFFEAE7E0),
  ),
  sakuraPink(
    storageKey: 'sakura_pink',
    label: '樱花粉红',
    swatchColor: Color(0xFFD693A3),
  ),
  filmBrown(
    storageKey: 'film_brown',
    label: '胶片暖棕',
    swatchColor: Color(0xFF8C6952),
  );

  const PhotoColorTone({
    required this.storageKey,
    required this.label,
    required this.swatchColor,
  });

  final String storageKey;
  final String label;
  final Color swatchColor;

  static final RegExp _hex6Pattern = RegExp(r'^#?([0-9A-Fa-f]{6})$');
  static final RegExp _hex8Pattern = RegExp(r'^(?:#|0x)?([0-9A-Fa-f]{8})$');

  /// 解析色票键、中文名或 `#RRGGBB` Hex 色值到最贴近的 [PhotoColorTone]。
  static PhotoColorTone? fromKey(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
    for (final tone in PhotoColorTone.values) {
      if (tone.storageKey == lower ||
          tone.name.toLowerCase() == lower ||
          tone.label == trimmed) {
        return tone;
      }
    }
    final hex6 = _hex6Pattern.firstMatch(trimmed);
    if (hex6 != null) {
      final value = int.tryParse('FF${hex6.group(1)!}', radix: 16);
      if (value != null) {
        return classifyColor(Color(value));
      }
    }
    final hex8 = _hex8Pattern.firstMatch(trimmed);
    if (hex8 != null) {
      final value = int.tryParse(hex8.group(1)!, radix: 16);
      if (value != null) {
        return classifyColor(Color(value));
      }
    }
    return null;
  }

  /// 纯数学 HSL 颜色归类为 7 枚莫兰迪/自然主色调之一。
  static PhotoColorTone classifyColor(Color color) {
    final hsl = HSLColor.fromColor(color.withValues(alpha: 1.0));
    final h = hsl.hue;
    final s = hsl.saturation;
    final l = hsl.lightness;

    // 极高亮度 + 低饱和 -> 雪地纯白
    if (l >= 0.78 && s <= 0.20) {
      return PhotoColorTone.snowWhite;
    }
    if (l >= 0.68 && s < 0.14) {
      return PhotoColorTone.snowWhite;
    }

    // 极暗低饱和或冷夜暗调 -> 夜色深蓝 / 胶片暖棕
    if (l < 0.24) {
      if (h >= 175.0 && h <= 305.0 && s >= 0.08) {
        return PhotoColorTone.nightIndigo;
      }
      if (s < 0.12) {
        return PhotoColorTone.nightIndigo;
      }
      if (h >= 12.0 && h <= 55.0) {
        return PhotoColorTone.filmBrown;
      }
    }

    // 樱花粉红（紫红 / 粉红 / 玫瑰红）
    if ((h >= 312.0 || h <= 12.0) && s >= 0.15) {
      if (l >= 0.38 || h >= 325.0) {
        return PhotoColorTone.sakuraPink;
      }
      return PhotoColorTone.filmBrown;
    }

    // 日落暖橙 vs 胶片暖棕（橙黄暖色带）
    if (h > 12.0 && h <= 54.0) {
      if (s >= 0.34 && l >= 0.38) {
        return PhotoColorTone.sunsetOrange;
      }
      return PhotoColorTone.filmBrown;
    }

    // 林间青绿（黄绿 / 森绿 / 青绿）
    if (h > 54.0 && h <= 168.0) {
      if (s < 0.12 && l >= 0.65) {
        return PhotoColorTone.snowWhite;
      }
      return PhotoColorTone.forestGreen;
    }

    // 海岸湛蓝 vs 夜色深蓝（青蓝 / 蔚蓝 / 暮蓝 / 靛紫）
    if (h > 168.0 && h < 312.0) {
      if (h <= 248.0 && l >= 0.30) {
        return PhotoColorTone.coastalBlue;
      }
      return PhotoColorTone.nightIndigo;
    }

    if (l >= 0.68) return PhotoColorTone.snowWhite;
    if (l < 0.30) return PhotoColorTone.nightIndigo;
    return PhotoColorTone.filmBrown;
  }

  /// 基于照片已有的自适应调色板（零额外解码）提取主色调。
  static PhotoColorTone classifyPhoto(PhotoItem photo) {
    final tones = tonesForPhoto(photo);
    return tones.first;
  }

  /// 提取照片命中的主色调色票集合（主色优先，并兼容有区分度的高光点缀色）。
  static Set<PhotoColorTone> tonesForPhoto(PhotoItem photo) {
    const defaultAmbient = '#F4EFE8';
    const defaultPrimary = '#1F1C19';
    const defaultSecondary = '#26201E';
    const defaultHighlight = '#DDA8B3';

    final primaryNorm = photo.primaryAuraHex.trim().toUpperCase();
    final secondaryNorm = photo.secondaryAuraHex.trim().toUpperCase();
    final highlightNorm = photo.highlightAuraHex.trim().toUpperCase();
    final ambientNorm = photo.ambientHex.trim().toUpperCase();

    final hasCustomPrimary = primaryNorm != defaultPrimary;
    final hasCustomSecondary = secondaryNorm != defaultSecondary;
    final hasCustomHighlight = highlightNorm != defaultHighlight;
    final hasCustomAmbient = ambientNorm != defaultAmbient;

    final result = <PhotoColorTone>{};

    // 优先使用非默认主色与高光点缀色
    if (hasCustomPrimary) {
      final primaryColor = photo.primaryAuraColor;
      final primaryHsl = HSLColor.fromColor(primaryColor);
      // 若提取出的 primary 是为暗色丝绒层压暗的色值，优先结合高亮或环境色避免全部落入暗棕/夜蓝
      if (primaryHsl.lightness < 0.26 && hasCustomHighlight) {
        result.add(classifyColor(photo.highlightAuraColor));
      }
      result.add(classifyColor(primaryColor));
    }

    if (hasCustomHighlight) {
      result.add(classifyColor(photo.highlightAuraColor));
    }

    if (hasCustomAmbient) {
      result.add(classifyColor(photo.ambientColor));
    }

    if (hasCustomSecondary && result.isEmpty) {
      result.add(classifyColor(photo.secondaryAuraColor));
    }

    // 若为浅色调雪景/高调人像（isLightTone == true）且尚未归入雪地纯白，检查亮度特征
    if (photo.isLightTone == true) {
      final ambientHsl = HSLColor.fromColor(photo.ambientColor);
      if (ambientHsl.lightness >= 0.78 && ambientHsl.saturation <= 0.18) {
        result.add(PhotoColorTone.snowWhite);
      }
    }

    // 若携带明确端侧场景标签，补充对应语义色票以提高搜图召回
    if (photo.matchesVisionCategory(VisionCategory.night)) {
      result.add(PhotoColorTone.nightIndigo);
    }

    if (result.isEmpty) {
      // 全默认占位图按明确亮暗兜底，不误污染鲜艳色票
      if (photo.isLightTone == true) {
        result.add(PhotoColorTone.snowWhite);
      } else {
        result.add(PhotoColorTone.filmBrown);
      }
    }
    return Set<PhotoColorTone>.unmodifiable(result);
  }

  /// 零算力提取 5 枚协调主色色票（供看图页 EXIF 暗房卡与同色调搜图联动）。
  static List<Color> extractFiveSwatches(PhotoItem photo) {
    final c1 = photo.primaryAuraColor;
    final c2 = photo.secondaryAuraColor;
    final c3 = photo.highlightAuraColor;
    final c4 = photo.ambientColor;
    final c5 = Color.lerp(c1, c3, 0.52) ?? c3;
    return List<Color>.unmodifiable(<Color>[c1, c2, c3, c4, c5]);
  }
}

/// 搜索多维轻胶囊与主色调组合筛选条件。
@immutable
class PhotoSearchFilter {
  const PhotoSearchFilter({
    this.onlyCouple = false,
    this.onlyMotion = false,
    this.onlyWithVoice = false,
    this.onlyWithWhisper = false,
    this.onlyFeatured = false,
    this.onlyMutualHeart = false,
    this.city,
    this.colorTone,
  });

  static const PhotoSearchFilter empty = PhotoSearchFilter();

  final bool onlyCouple;
  final bool onlyMotion;
  final bool onlyWithVoice;
  final bool onlyWithWhisper;
  final bool onlyFeatured;
  final bool onlyMutualHeart;
  final String? city;
  final PhotoColorTone? colorTone;

  String? get normalizedCity {
    final trimmed = city?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  bool get isEmpty =>
      !onlyCouple &&
      !onlyMotion &&
      !onlyWithVoice &&
      !onlyWithWhisper &&
      !onlyFeatured &&
      !onlyMutualHeart &&
      normalizedCity == null &&
      colorTone == null;

  bool get isNotEmpty => !isEmpty;

  int get activeCount {
    var count = 0;
    if (onlyCouple) count++;
    if (onlyMotion) count++;
    if (onlyWithVoice) count++;
    if (onlyWithWhisper) count++;
    if (onlyFeatured) count++;
    if (onlyMutualHeart) count++;
    if (normalizedCity != null) count++;
    if (colorTone != null) count++;
    return count;
  }

  PhotoSearchFilter copyWith({
    bool? onlyCouple,
    bool? onlyMotion,
    bool? onlyWithVoice,
    bool? onlyWithWhisper,
    bool? onlyFeatured,
    bool? onlyMutualHeart,
    String? city,
    bool clearCity = false,
    PhotoColorTone? colorTone,
    bool clearColorTone = false,
  }) {
    final nextCity = clearCity ? null : (city ?? this.city);
    final normalizedNextCity =
        (nextCity == null || nextCity.trim().isEmpty) ? null : nextCity.trim();
    return PhotoSearchFilter(
      onlyCouple: onlyCouple ?? this.onlyCouple,
      onlyMotion: onlyMotion ?? this.onlyMotion,
      onlyWithVoice: onlyWithVoice ?? this.onlyWithVoice,
      onlyWithWhisper: onlyWithWhisper ?? this.onlyWithWhisper,
      onlyFeatured: onlyFeatured ?? this.onlyFeatured,
      onlyMutualHeart: onlyMutualHeart ?? this.onlyMutualHeart,
      city: normalizedNextCity,
      colorTone: clearColorTone ? null : (colorTone ?? this.colorTone),
    );
  }
}

/// 图库多维统计与健康快照（单遍 O(N) 构建，供仪表盘、搜索与统计使用）。
@immutable
class LibraryHealthSnapshot {
  const LibraryHealthSnapshot({
    required this.albumCount,
    required this.photoCount,
    required this.motionCount,
    required this.couplePhotoCount,
    required this.faceFocusCount,
    required this.geoTaggedCount,
    required this.visitedCityCount,
    required this.trashCount,
    required this.estimatedPhotoBytes,
    required this.colorToneCounts,
  });

  final int albumCount;
  final int photoCount;
  final int motionCount;
  final int couplePhotoCount;
  final int faceFocusCount;
  final int geoTaggedCount;
  final int visitedCityCount;
  final int trashCount;
  final int estimatedPhotoBytes;
  final Map<PhotoColorTone, int> colorToneCounts;
}

/// 图库纯查询选择器：那年今日静默回忆、7 色主色调筛选、多维胶囊筛选与图库健康统计。
class LibraryQuerySelector {
  const LibraryQuerySelector._();

  static const Set<String> _untrustedSources = <String>{'unknown'};

  /// 校验资源路径是否属于公开安全画廊（严格排除暗室路径、暂存/诱饵目录、`..` 路径穿越与 `.wyv`/`.wyvm`/`.wyvault`/`.vault` 密文）。
  static bool isPublicSafeAssetPath(String path) {
    final normalized = path.trim().replaceAll('\\', '/').toLowerCase();
    if (normalized.isEmpty) return false;
    if (normalized.endsWith('.wyv') ||
        normalized.endsWith('.wyvm') ||
        normalized.endsWith('.wyvault') ||
        normalized.endsWith('.vault')) {
      return false;
    }
    final segments = normalized.split('/');
    for (final segment in segments) {
      if (segment == '..' ||
          segment == 'vault' ||
          segment == 'user_vault' ||
          segment == 'private_vault' ||
          segment == 'vault_media' ||
          segment == 'vault_thumbs' ||
          segment == 'vault_staging' ||
          segment == 'decoy_vault') {
        return false;
      }
    }
    return !normalized.contains('/vault/') &&
        !normalized.contains('/user_vault/') &&
        !normalized.contains('/private_vault/') &&
        !normalized.contains('/vault_media/') &&
        !normalized.contains('/vault_thumbs/') &&
        !normalized.contains('/vault_staging/') &&
        !normalized.contains('/decoy_vault/');
  }

  static bool _isLeapYear(int year) =>
      (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);

  static DateTime? parseDateString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(RegExp(r'[./-]'));
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || y < 1 || y > 9999 || m == null || d == null) return null;
    if (m < 1 || m > 12 || d < 1 || d > 31) return null;
    final dt = DateTime.utc(y, m, d);
    if (dt.year != y || dt.month != m || dt.day != d) return null;
    return dt;
  }

  /// 解析照片用于「那年今日」静默回忆的拍摄年月日：
  /// 严格跳过明确标注 `takenTimeSource == 'unknown'` 且无显式 `takenAtMs` 的条目，
  /// 优先使用 `takenAtMs`，次选有效 `dateLabel`。
  static ({int year, int month, int day})? resolveMemoryDate(PhotoItem photo) {
    final source = photo.takenTimeSource?.trim().toLowerCase();
    if (source != null && _untrustedSources.contains(source)) {
      return null;
    }
    final parsedLabel = parseDateString(photo.dateLabel);
    if (parsedLabel != null) {
      return (
        year: parsedLabel.year,
        month: parsedLabel.month,
        day: parsedLabel.day,
      );
    }
    final takenAtMs = photo.takenAtMs ?? photo.capturedAtEpochMs;
    if (takenAtMs != null && takenAtMs > 0) {
      final local = DateTime.fromMillisecondsSinceEpoch(takenAtMs);
      return (year: local.year, month: local.month, day: local.day);
    }
    return null;
  }

  /// 「那年今日」静默回忆发现（严格排除回收站与暗室，支持平年 2/28 承接 2/29，按年份与拍摄时间倒序）。
  static List<LibraryPhotoEntry> findOnThisDayMemories(
    List<LibraryPhotoEntry> orderedEntries, {
    Set<String> trashedPhotoIds = const <String>{},
    DateTime? now,
  }) {
    if (orderedEntries.isEmpty) return const <LibraryPhotoEntry>[];
    final today = now ?? DateTime.now();
    final isCommonFeb28 =
        !_isLeapYear(today.year) && today.month == 2 && today.day == 28;

    final matched = <({int year, int ts, LibraryPhotoEntry entry})>[];
    for (final entry in orderedEntries) {
      final photo = entry.photo;
      if (trashedPhotoIds.contains(photo.id)) continue;
      if (!isPublicSafeAssetPath(photo.assetPath)) continue;
      final date = resolveMemoryDate(photo);
      if (date == null || date.year >= today.year) continue;
      final exactMatch = date.month == today.month && date.day == today.day;
      final leapFallback =
          isCommonFeb28 && date.month == 2 && date.day == 29;
      if (!exactMatch && !leapFallback) continue;
      matched.add((
        year: date.year,
        ts: photo.effectiveTakenAtMs,
        entry: entry,
      ));
    }
    if (matched.isEmpty) return const <LibraryPhotoEntry>[];
    matched.sort((a, b) {
      final yearCmp = b.year.compareTo(a.year);
      if (yearCmp != 0) return yearCmp;
      return b.ts.compareTo(a.ts);
    });
    return List<LibraryPhotoEntry>.unmodifiable(
      matched.map((item) => item.entry),
    );
  }

  /// 按指定莫兰迪/自然主色调筛选公开活跃照片（排除回收站与暗室）。
  static List<LibraryPhotoEntry> filterByColorTone(
    List<LibraryPhotoEntry> orderedEntries,
    PhotoColorTone tone, {
    Set<String> trashedPhotoIds = const <String>{},
  }) {
    if (orderedEntries.isEmpty) return const <LibraryPhotoEntry>[];
    final matched = <LibraryPhotoEntry>[];
    for (final entry in orderedEntries) {
      final photo = entry.photo;
      if (trashedPhotoIds.contains(photo.id)) continue;
      if (!isPublicSafeAssetPath(photo.assetPath)) continue;
      if (PhotoColorTone.tonesForPhoto(photo).contains(tone)) {
        matched.add(entry);
      }
    }
    return List<LibraryPhotoEntry>.unmodifiable(matched);
  }

  /// 单遍 O(N) 统计 7 枚主色调各自命中的公开照片数量。
  static Map<PhotoColorTone, int> countByColorTone(
    List<LibraryPhotoEntry> orderedEntries, {
    Set<String> trashedPhotoIds = const <String>{},
  }) {
    final counts = <PhotoColorTone, int>{
      for (final tone in PhotoColorTone.values) tone: 0,
    };
    for (final entry in orderedEntries) {
      final photo = entry.photo;
      if (trashedPhotoIds.contains(photo.id)) continue;
      if (!isPublicSafeAssetPath(photo.assetPath)) continue;
      for (final tone in PhotoColorTone.tonesForPhoto(photo)) {
        counts[tone] = (counts[tone] ?? 0) + 1;
      }
    }
    return Map<PhotoColorTone, int>.unmodifiable(counts);
  }

  /// 按多维轻胶囊与主色调组合过滤照片条目。
  static List<LibraryPhotoEntry> filterByFacets(
    List<LibraryPhotoEntry> entries,
    PhotoSearchFilter filter, {
    required bool Function(PhotoItem photo) hasVoice,
    required bool Function(PhotoItem photo) hasWhisper,
    required bool Function(PhotoItem photo) isFeatured,
    bool Function(PhotoItem photo)? isMutualHeart,
    Set<String> trashedPhotoIds = const <String>{},
  }) {
    if (entries.isEmpty) return const <LibraryPhotoEntry>[];
    final targetCity = filter.normalizedCity;
    final matched = <LibraryPhotoEntry>[];
    for (final entry in entries) {
      final photo = entry.photo;
      if (trashedPhotoIds.contains(photo.id)) continue;
      if (!isPublicSafeAssetPath(photo.assetPath)) continue;
      if (filter.onlyCouple && !photo.isCouplePhoto) continue;
      if (filter.onlyMotion && !photo.isMotion) continue;
      if (filter.onlyWithVoice && !hasVoice(photo)) continue;
      if (filter.onlyWithWhisper && !hasWhisper(photo)) continue;
      if (filter.onlyFeatured && !isFeatured(photo)) continue;
      if (filter.onlyMutualHeart &&
          !(isMutualHeart ?? isFeatured)(photo)) {
        continue;
      }
      if (targetCity != null) {
        final resolved = OfflineGeoCatalog.resolvePhoto(photo)?.city.trim() ?? '';
        final rawCity = photo.resolvedCity?.trim() ?? '';
        final rawLoc = photo.location.trim();
        if (resolved != targetCity &&
            rawCity != targetCity &&
            !rawLoc.contains(targetCity)) {
          continue;
        }
      }
      if (filter.colorTone != null &&
          !PhotoColorTone.tonesForPhoto(photo).contains(filter.colorTone)) {
        continue;
      }
      matched.add(entry);
    }
    return List<LibraryPhotoEntry>.unmodifiable(matched);
  }

  /// 单遍 O(N) 构建图库多维统计与健康快照。
  static LibraryHealthSnapshot buildHealthSnapshot({
    required List<AlbumModel> albums,
    required List<TrashItemModel> trashItems,
  }) {
    final trashedIds = trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();
    final cities = <String>{};
    final colorCounts = <PhotoColorTone, int>{
      for (final tone in PhotoColorTone.values) tone: 0,
    };
    var photoCount = 0;
    var motionCount = 0;
    var coupleCount = 0;
    var faceFocusCount = 0;
    var geoCount = 0;
    var estimatedBytes = 0;

    for (final album in albums) {
      for (final photo in album.photos) {
        if (trashedIds.contains(photo.id)) continue;
        if (!isPublicSafeAssetPath(photo.assetPath)) continue;
        photoCount++;
        if (photo.isMotion) motionCount++;
        if (photo.isCouplePhoto) coupleCount++;
        if (photo.hasFaceFocus) faceFocusCount++;
        if (photo.fileSizeBytes != null && photo.fileSizeBytes! > 0) {
          estimatedBytes += photo.fileSizeBytes!;
        }
        final geo = OfflineGeoCatalog.resolvePhoto(photo);
        if (geo != null && geo.city.trim().isNotEmpty) {
          geoCount++;
          cities.add(geo.city.trim());
        } else if (photo.hasGpsCoordinates) {
          geoCount++;
        }
        for (final tone in PhotoColorTone.tonesForPhoto(photo)) {
          colorCounts[tone] = (colorCounts[tone] ?? 0) + 1;
        }
      }
    }

    final trashCount = trashItems.fold<int>(
      0,
      (sum, item) => sum + item.totalPhotoCount,
    );

    return LibraryHealthSnapshot(
      albumCount: albums.length,
      photoCount: photoCount,
      motionCount: motionCount,
      couplePhotoCount: coupleCount,
      faceFocusCount: faceFocusCount,
      geoTaggedCount: geoCount,
      visitedCityCount: cities.length,
      trashCount: trashCount,
      estimatedPhotoBytes: estimatedBytes,
      colorToneCounts: Map<PhotoColorTone, int>.unmodifiable(colorCounts),
    );
  }
}
