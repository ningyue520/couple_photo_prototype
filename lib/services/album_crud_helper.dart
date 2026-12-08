import 'package:flutter/foundation.dart';

import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../models/anniversary_item.dart';
import '../models/trash_item_model.dart';
import '../utils/lunar_calendar.dart';
import 'library_query_selector.dart';
import 'media_import_service.dart';

/// 首页「往年今日 / 相爱里程碑」时光胶囊类型。
enum MemoriesCapsuleKind { onThisDay, milestone, combined }

/// 首页时光胶囊聚合结果（支持跨多年往年今日、闰年回退、整天数与精确日历周年里程碑）。
class MemoriesCapsulePayload {
  const MemoriesCapsulePayload({
    required this.kind,
    required this.badgeLabel,
    required this.title,
    required this.subtitle,
    required this.entries,
    required this.yearsSpanned,
    required this.isLeapDayFallback,
    required this.milestoneDays,
    required this.anniversaryYears,
    required this.dateKey,
  });

  final MemoriesCapsuleKind kind;
  final String badgeLabel;
  final String title;
  final String subtitle;
  final List<LibraryPhotoEntry> entries;
  final List<int> yearsSpanned;
  final bool isLeapDayFallback;
  final int? milestoneDays;
  final int? anniversaryYears;
  final String dateKey;
}

/// 本地相册库轻量变更事件类型（供 `CoupleLibraryBridge` 按需监听，单人态零开销）。
enum LocalLibraryMutationKind {
  albumCreated,
  albumUpdated,
  albumDeleted,
  albumSoftDeleted,
  photosAdded,
  photoMetaUpdated,
  photosReordered,
  photosMoved,
  photosSoftDeleted,
  photosDeleted,
  trashRestored,
  anniversaryUpdated,
  coupleProfileUpdated,
}

/// 本地相册库单次变更事件快照。
@immutable
class LocalLibraryMutationEvent {
  const LocalLibraryMutationEvent({
    required this.kind,
    this.albumId = '',
    this.secondaryAlbumId = '',
    this.photoIds = const <String>[],
    this.photos = const <PhotoItem>[],
    this.album,
    this.payload = const <String, Object?>{},
  });

  final LocalLibraryMutationKind kind;
  final String albumId;
  final String secondaryAlbumId;
  final List<String> photoIds;
  final List<PhotoItem> photos;
  final AlbumModel? album;
  final Map<String, Object?> payload;
}

/// 本地相册库变更监听回调签名。
typedef LocalLibraryMutationListener =
    void Function(LocalLibraryMutationEvent event);

/// 远端双人同步回放到 `AlbumLibraryStore` 的操作类型。
enum SyncedAlbumMutationKind {
  upsertAlbum,
  upsertPhoto,
  updatePhotoFields,
  reorderAlbumByPhotoIds,
  softTrashPhoto,
  restoreTrashedPhoto,
  syncAnniversaries,
}

/// 远端同步回放描述（执行时自动抑制本地 `onLocalLibraryMutation` 以杜绝回放死循环）。
@immutable
class SyncedAlbumMutation {
  const SyncedAlbumMutation({
    required this.kind,
    this.albumId = '',
    this.albumTitle,
    this.albumSubtitle,
    this.albumCategory,
    this.albumCoverPhotoId,
    this.photo,
    this.photoId = '',
    this.aliasPhotoIds = const <String>[],
    this.photoFields = const <String, String>{},
    this.orderedPhotoIds = const <String>[],
    this.trashedAtMs,
    this.anniversaries,
    this.primaryAnniversaryDate,
  });

  final SyncedAlbumMutationKind kind;
  final String albumId;
  final String? albumTitle;
  final String? albumSubtitle;
  final String? albumCategory;
  final String? albumCoverPhotoId;
  final PhotoItem? photo;
  final String photoId;
  final List<String> aliasPhotoIds;
  final Map<String, String> photoFields;
  final List<String> orderedPhotoIds;
  final int? trashedAtMs;
  final List<AnniversaryItem>? anniversaries;
  final String? primaryAnniversaryDate;
}

/// 跨相册批量软删除单本相册的精准差异记录（用于持久化失败时局部无损回滚）。
@immutable
class AlbumSoftDeleteDiff {
  const AlbumSoftDeleteDiff({
    required this.albumId,
    required this.removed,
    required this.previousCoverPhotoId,
    required this.mutatedCoverPhotoId,
    required this.previousCoverAlignmentX,
    required this.previousCoverAlignmentY,
    required this.previousCoverScale,
    required this.previousClosingLine,
    required this.mutatedClosingLine,
  });

  final String albumId;
  final List<({int index, PhotoItem photo})> removed;
  final String previousCoverPhotoId;
  final String mutatedCoverPhotoId;
  final double previousCoverAlignmentX;
  final double previousCoverAlignmentY;
  final double previousCoverScale;
  final String previousClosingLine;
  final String mutatedClosingLine;
}

/// 批量软删除规划结果（纯函数产出更新后的相册列表、回收站条目与回滚 Diff）。
@immutable
class SoftDeletePhotoBatchPlan {
  const SoftDeletePhotoBatchPlan({
    required this.updatedAlbumsByIndex,
    required this.createdTrashItems,
    required this.albumDiffs,
  });

  final Map<int, AlbumModel> updatedAlbumsByIndex;
  final List<TrashItemModel> createdTrashItems;
  final List<AlbumSoftDeleteDiff> albumDiffs;

  bool get isEmpty => createdTrashItems.isEmpty;
}

/// 相册间照片迁移规划结果。
@immutable
class PhotoMovePlan {
  const PhotoMovePlan({
    required this.updatedFromAlbum,
    required this.updatedToAlbum,
    required this.movedPhotos,
  });

  final AlbumModel updatedFromAlbum;
  final AlbumModel updatedToAlbum;
  final List<PhotoItem> movedPhotos;
}

/// 按 `sha256` 与 ID 去重后的编年合册合并结果。
@immutable
class PhotoDedupeResult {
  const PhotoDedupeResult({
    required this.mergedPhotos,
    required this.addedPhotos,
    required this.duplicatePhotoIds,
    required this.canonicalIdByIncomingId,
    this.metadataMerged = false,
    this.sha256Backfilled = false,
  });

  final List<PhotoItem> mergedPhotos;
  final List<PhotoItem> addedPhotos;
  final Set<String> duplicatePhotoIds;
  final Map<String, String> canonicalIdByIncomingId;

  /// 是否有既有重复照片在合并过程中补全了元数据（例如 `sha256`）。
  final bool metadataMerged;

  /// 是否有既有重复照片在合并过程中补全了缺失的 `sha256` 指纹。
  final bool sha256Backfilled;
}

/// `AlbumLibraryStore` 可纯测领域逻辑助手（零 I/O、零通道、零副作用）。
///
/// 集中承载相册/照片排序、编年合册去重、分类统计、公/农历纪念日解析、
/// 往年今日时光胶囊计算、元数据规范化与 30 天回收站组装/回滚逻辑。
abstract final class AlbumCrudHelper {
  static const Set<String> trustedTakenTimeSources = <String>{
    'exif',
    'media_store',
    'manual',
  };

  static const Set<int> fixedMilestoneDays = <int>{100, 200, 520, 1000, 1314};

  static bool isLeapYear(int year) =>
      (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);

  /// 将 `DateTime` 格式化为标准 `YYYY.MM.DD`（年份统一四位补零）。
  static String formatDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }

  /// 解析 `YYYY.MM.DD` / `YYYY-MM-DD` / `YYYY/MM/DD` 为严格有效的 UTC 日期。
  static DateTime? parseDate(String raw) {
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

  /// 校验并格式化纪念日日期为 `YYYY.MM.DD`；非法日期（如 `2023.02.29`）返回 `null`。
  static String? normalizeAnniversaryDate(String raw) {
    final parsed = parseDate(raw);
    if (parsed == null) return null;
    final y = parsed.year.toString().padLeft(4, '0');
    final m = parsed.month.toString().padLeft(2, '0');
    final d = parsed.day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }

  /// 计算从纪念日起至今的相伴天数（含当天，至少 1 天）；若未设置或格式无效则返回 `null`。
  static int? civilDayCount(String date, DateTime now) {
    final parsed = parseDate(date);
    if (parsed == null) return null;
    final today = DateTime.utc(now.year, now.month, now.day);
    final diff = today.difference(parsed).inDays;
    if (diff < 0) return null;
    return diff + 1;
  }

  /// 计算距离下一个百天或周年纪念日的友好摘要。
  static String? nextMilestoneSummaryOn(String anniversaryDate, DateTime now) {
    final days = civilDayCount(anniversaryDate, now);
    final start = parseDate(anniversaryDate);
    if (days == null || start == null) return null;
    final today = DateTime.utc(now.year, now.month, now.day);

    final nextHundred = ((days ~/ 100) + 1) * 100;
    final hundredLeft = nextHundred - days;

    int nextYearNum = today.year - start.year;
    if (nextYearNum < 1) nextYearNum = 1;
    DateTime anniversary(int year) {
      final lastDay = DateTime.utc(year, start.month + 1, 0).day;
      return DateTime.utc(year, start.month, start.day.clamp(1, lastDay));
    }

    DateTime nextAnniv = anniversary(start.year + nextYearNum);
    if (!nextAnniv.isAfter(today)) {
      nextYearNum += 1;
      nextAnniv = anniversary(start.year + nextYearNum);
    }
    final annivLeft = nextAnniv.difference(today).inDays;

    if (annivLeft <= hundredLeft) {
      return '距 $nextYearNum 周年还有 $annivLeft 天';
    }
    return '距 $nextHundred 天还有 $hundredLeft 天';
  }

  /// 将 `yyyy.MM.dd` 与 `HH:mm` 合成毫秒级本地拍摄时间戳；日期无效时返回 null。
  static int? composeTakenAtMs(String dateLabel, String timeLabel) {
    final date = parseDate(dateLabel);
    if (date == null) return null;
    var hour = 0;
    var minute = 0;
    final parts = timeLabel.trim().split(':');
    if (parts.length == 2) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h != null && h >= 0 && h <= 23 && m != null && m >= 0 && m <= 59) {
        hour = h;
        minute = m;
      }
    }
    return DateTime(
      date.year,
      date.month,
      date.day,
      hour,
      minute,
    ).millisecondsSinceEpoch;
  }

  /// 计算照片用于时间线/编年排序的有效毫秒时间戳。
  static int sortTimestampFor(PhotoItem photo) {
    if (photo.effectiveTakenAtMs > 0) return photo.effectiveTakenAtMs;
    return composeTakenAtMs(photo.dateLabel, photo.timeLabel) ?? 0;
  }

  /// 规范化相册标题与分类名。
  static String sanitizeAlbumTitle(String raw) =>
      raw.trim().isEmpty ? '新的回忆相册' : raw.trim();

  static String sanitizeCategory(String raw) {
    final trimmed = raw.trim();
    return (trimmed.isEmpty || trimmed == '全部') ? '' : trimmed;
  }

  /// 统计各分类下的相册数与照片数（含「全部」与未分类）。
  static Map<String, ({int albumCount, int photoCount})> computeCategoryStats(
    List<AlbumModel> albums,
    List<String> categories,
  ) {
    final result = <String, ({int albumCount, int photoCount})>{};
    var totalPhotos = 0;
    for (final album in albums) {
      totalPhotos += album.photos.length;
    }
    result['全部'] = (albumCount: albums.length, photoCount: totalPhotos);

    final knownCategories = <String>{...categories};
    for (final album in albums) {
      if (album.category.isNotEmpty) {
        knownCategories.add(album.category);
      }
    }

    for (final cat in knownCategories) {
      var aCount = 0;
      var pCount = 0;
      for (final album in albums) {
        if (album.category == cat) {
          aCount += 1;
          pCount += album.photos.length;
        }
      }
      result[cat] = (albumCount: aCount, photoCount: pCount);
    }
    return Map<String, ({int albumCount, int photoCount})>.unmodifiable(result);
  }

  /// 相册展示排序：置顶优先，同级按 `createdAtMs` 降序。
  static List<AlbumModel> sortAlbums(Iterable<AlbumModel> albums) {
    final sorted = List<AlbumModel>.from(albums);
    sorted.sort((a, b) {
      if (a.isPinned != b.isPinned) {
        return a.isPinned ? -1 : 1;
      }
      return b.createdAtMs.compareTo(a.createdAtMs);
    });
    return List<AlbumModel>.unmodifiable(sorted);
  }

  /// 构建全局时间线有序照片流（按拍摄时间降序）。
  static List<LibraryPhotoEntry> buildOrderedPhotoEntries(
    List<AlbumModel> sortedAlbums,
  ) {
    final list = <LibraryPhotoEntry>[];
    for (final album in sortedAlbums) {
      for (final photo in album.photos) {
        list.add(LibraryPhotoEntry(album: album, photo: photo));
      }
    }
    list.sort((a, b) {
      final tsCmp = sortTimestampFor(
        b.photo,
      ).compareTo(sortTimestampFor(a.photo));
      if (tsCmp != 0) return tsCmp;
      final dateCmp = b.photo.dateLabel.compareTo(a.photo.dateLabel);
      if (dateCmp != 0) return dateCmp;
      return b.photo.timeLabel.compareTo(a.photo.timeLabel);
    });
    return List<LibraryPhotoEntry>.unmodifiable(list);
  }

  /// 将有序照片流按 `dateLabel` 自然日分组。
  static List<({String dateLabel, List<LibraryPhotoEntry> entries})>
  groupEntriesByDate(List<LibraryPhotoEntry> entries) {
    final map = <String, List<LibraryPhotoEntry>>{};
    for (final entry in entries) {
      map
          .putIfAbsent(entry.photo.dateLabel, () => <LibraryPhotoEntry>[])
          .add(entry);
    }
    return map.entries
        .map((e) => (dateLabel: e.key, entries: e.value))
        .toList(growable: false);
  }

  /// 对相册内照片执行拖拽重排，自动钳位目标索引并返回新列表。
  static List<PhotoItem>? reorderPhotoList(
    List<PhotoItem> photos,
    int oldIndex,
    int newIndex, {
    required bool alreadyCustomOrdered,
  }) {
    final count = photos.length;
    if (count < 2 || oldIndex < 0 || oldIndex >= count) return null;
    final targetIndex = newIndex.clamp(0, count - 1);
    if (oldIndex == targetIndex && alreadyCustomOrdered) return null;
    final next = List<PhotoItem>.of(photos);
    final moved = next.removeAt(oldIndex);
    next.insert(targetIndex, moved);
    return List<PhotoItem>.unmodifiable(next);
  }

  /// 按拍摄时间重排单本相册内照片（默认正序讲述完整画册故事线）。
  static ({List<PhotoItem> sorted, bool orderChanged})
  sortAlbumPhotosChronologically(
    List<PhotoItem> photos, {
    bool ascending = true,
  }) {
    final sorted = List<PhotoItem>.of(photos)
      ..sort((a, b) {
        final tsA = sortTimestampFor(a);
        final tsB = sortTimestampFor(b);
        var cmp = tsA.compareTo(tsB);
        if (cmp == 0) cmp = a.dateLabel.compareTo(b.dateLabel);
        if (cmp == 0) cmp = a.timeLabel.compareTo(b.timeLabel);
        if (cmp == 0) cmp = a.id.compareTo(b.id);
        return ascending ? cmp : -cmp;
      });
    var orderChanged = false;
    for (var i = 0; i < sorted.length; i++) {
      if (sorted[i].id != photos[i].id) {
        orderChanged = true;
        break;
      }
    }
    return (
      sorted: List<PhotoItem>.unmodifiable(sorted),
      orderChanged: orderChanged,
    );
  }

  /// 基于照片 `id` 与非空 `sha256` 做编年合册去重合并，避免双人/重复导入产生双份照片。
  static PhotoDedupeResult deduplicatePhotosBySha256AndId({
    required List<PhotoItem> existing,
    required List<PhotoItem> incoming,
  }) {
    final merged = List<PhotoItem>.of(existing);
    final byId = <String, int>{};
    final bySha = <String, int>{};
    for (var i = 0; i < merged.length; i++) {
      final p = merged[i];
      byId[p.id] = i;
      final sha = p.sha256?.trim().toLowerCase();
      if (sha != null && sha.isNotEmpty) {
        bySha[sha] = i;
      }
    }

    final added = <PhotoItem>[];
    final duplicates = <String>{};
    final canonicalMap = <String, String>{};
    var sha256Backfilled = false;

    for (final item in incoming) {
      final sha = item.sha256?.trim().toLowerCase();
      final existingIdxById = byId[item.id];
      final existingIdxBySha =
          (sha != null && sha.isNotEmpty) ? bySha[sha] : null;
      final hitIdx = existingIdxById ?? existingIdxBySha;

      if (hitIdx != null) {
        final current = merged[hitIdx];
        duplicates.add(item.id);
        canonicalMap[item.id] = current.id;
        // 保留既有条目；若既有条目缺失 sha256 且入站条目携带有效指纹，则就地补全 sha256。
        final shouldBackfillSha256 =
            (current.sha256 == null || current.sha256!.trim().isEmpty) &&
            sha != null &&
            sha.isNotEmpty;
        if (shouldBackfillSha256) {
          merged[hitIdx] = current.copyWith(sha256: sha);
          bySha[sha] = hitIdx;
          sha256Backfilled = true;
        }
        continue;
      }

      final newIndex = merged.length;
      merged.add(item);
      added.add(item);
      byId[item.id] = newIndex;
      if (sha != null && sha.isNotEmpty) {
        bySha[sha] = newIndex;
      }
      canonicalMap[item.id] = item.id;
    }

    return PhotoDedupeResult(
      mergedPhotos: List<PhotoItem>.unmodifiable(merged),
      addedPhotos: List<PhotoItem>.unmodifiable(added),
      duplicatePhotoIds: Set<String>.unmodifiable(duplicates),
      canonicalIdByIncomingId: Map<String, String>.unmodifiable(canonicalMap),
      metadataMerged: sha256Backfilled,
      sha256Backfilled: sha256Backfilled,
    );
  }

  /// 将导入记录批量转换为规范化 [PhotoItem]（含离线 GPS 城市反查与批次路径去重）。
  static List<PhotoItem> buildPhotoItemsFromImportedRecords({
    required List<ImportedPhotoRecord> records,
    required int baseTs,
    required bool Function(String path) containsPhotoPath,
  }) {
    final items = <PhotoItem>[];
    final batchPaths = <String>{};
    for (var i = 0; i < records.length; i++) {
      final r = records[i];
      if (!batchPaths.add(r.path) ||
          (r.operationId != null && containsPhotoPath(r.path))) {
        continue;
      }
      final geoFromGps = r.latitude != null && r.longitude != null
          ? OfflineGeoCatalog.resolveFromLatLng(r.latitude!, r.longitude!)
          : null;
      items.add(
        PhotoItem(
          id: r.stablePhotoId ?? 'u_${baseTs}_$i',
          assetPath: r.path,
          timeLabel: r.timeLabel,
          dateLabel: r.dateLabel,
          caption: '此刻的光影碎片',
          aspectHint: r.aspectHint,
          location: geoFromGps != null ? geoFromGps.displayLabel : '此刻所在',
          weatherTag: '日常记录',
          exifTag: '${r.width}×${r.height} · Digital',
          initialHearts: 1,
          createdAtMs: r.createdAtMs,
          takenAtMs: r.takenAtMs,
          capturedAtEpochMs: r.takenAtMs,
          takenTimeSource: r.takenTimeSource ?? 'unknown',
          exifSummary: r.exifSummary,
          mediaType: r.mediaType,
          motionVideoPath: r.motionVideoPath,
          motionDurationMs: r.motionDurationMs,
          hasMotionAudio: r.hasMotionAudio,
          sha256: r.sha256,
          dHash: r.dHash,
          fileSizeBytes: r.fileSizeBytes,
          motionWidth: r.motionWidth,
          motionHeight: r.motionHeight,
          motionRotation: r.motionRotation,
          latitude: r.latitude,
          longitude: r.longitude,
          resolvedCity: geoFromGps?.name,
          resolvedProvince: geoFromGps?.province,
        ),
      );
    }
    return List<PhotoItem>.unmodifiable(items);
  }

  /// 计算将照片从源相册搬迁至目标相册的新快照（含封面切换与构图重置）。
  static PhotoMovePlan? planMovePhotos({
    required AlbumModel fromAlbum,
    required AlbumModel toAlbum,
    required Set<String> photoIds,
  }) {
    if (fromAlbum.albumId == toAlbum.albumId || photoIds.isEmpty) return null;
    final moved = fromAlbum.photos
        .where((p) => photoIds.contains(p.id))
        .toList(growable: false);
    if (moved.isEmpty) return null;

    final remaining = fromAlbum.photos
        .where((p) => !photoIds.contains(p.id))
        .toList(growable: false);
    final nextFromCover = remaining.any((p) => p.id == fromAlbum.coverPhotoId)
        ? fromAlbum.coverPhotoId
        : (remaining.isNotEmpty ? remaining.first.id : '');

    final existingTargetIds = toAlbum.photos.map((p) => p.id).toSet();
    final mergedTarget = List<PhotoItem>.unmodifiable(<PhotoItem>[
      ...toAlbum.photos,
      ...moved.where((p) => !existingTargetIds.contains(p.id)),
    ]);
    final nextToCover =
        (toAlbum.coverPhotoId.isNotEmpty &&
            mergedTarget.any((p) => p.id == toAlbum.coverPhotoId))
        ? toAlbum.coverPhotoId
        : (mergedTarget.isNotEmpty ? mergedTarget.first.id : '');

    final resetFromCrop =
        remaining.isEmpty || nextFromCover != fromAlbum.coverPhotoId;
    final resetToCrop =
        mergedTarget.isEmpty || nextToCover != toAlbum.coverPhotoId;

    return PhotoMovePlan(
      updatedFromAlbum: fromAlbum.copyWith(
        photos: remaining,
        coverPhotoId: nextFromCover,
        coverAlignmentX: resetFromCrop ? 0.0 : null,
        coverAlignmentY: resetFromCrop ? 0.0 : null,
        coverScale: resetFromCrop ? 1.0 : null,
        closingLine: '那天一共 ${remaining.length} 张，下一次去哪呢',
      ),
      updatedToAlbum: toAlbum.copyWith(
        photos: mergedTarget,
        coverPhotoId: nextToCover,
        coverAlignmentX: resetToCrop ? 0.0 : null,
        coverAlignmentY: resetToCrop ? 0.0 : null,
        coverScale: resetToCrop ? 1.0 : null,
        closingLine: '那天一共 ${mergedTarget.length} 张，下一次去哪呢',
      ),
      movedPhotos: List<PhotoItem>.unmodifiable(moved),
    );
  }

  /// 纯函数组装跨相册批量软删除的更新计划、30 天回收站条目与精准回滚 Diff。
  static SoftDeletePhotoBatchPlan planSoftDeletePhotoBatch({
    required List<AlbumModel> albums,
    required Map<String, List<String>> groups,
    required int nowMs,
    required String batchId,
    required String Function() nextTrashId,
  }) {
    final expiresAtMs = nowMs + TrashItemModel.defaultRetentionMs;
    final updatedByIndex = <int, AlbumModel>{};
    final createdTrash = <TrashItemModel>[];
    final diffs = <AlbumSoftDeleteDiff>[];

    for (final entry in groups.entries) {
      if (entry.value.isEmpty) continue;
      final ai = albums.indexWhere((a) => a.albumId == entry.key);
      if (ai < 0) continue;
      final album = albums[ai];
      final idSet = entry.value.toSet();
      final removedWithIndices = <({int index, PhotoItem photo})>[];
      final remaining = <PhotoItem>[];
      for (var i = 0; i < album.photos.length; i++) {
        final photo = album.photos[i];
        if (idSet.contains(photo.id)) {
          removedWithIndices.add((index: i, photo: photo));
        } else {
          remaining.add(photo);
        }
      }
      if (removedWithIndices.isEmpty) continue;
      final nextCover = remaining.any((p) => p.id == album.coverPhotoId)
          ? album.coverPhotoId
          : (remaining.isEmpty ? '' : remaining.first.id);
      final resetCrop = remaining.isEmpty || nextCover != album.coverPhotoId;
      final nextClosingLine = '那天一共 ${remaining.length} 张，下一次去哪呢';

      diffs.add(
        AlbumSoftDeleteDiff(
          albumId: album.albumId,
          removed: List<({int index, PhotoItem photo})>.unmodifiable(
            removedWithIndices,
          ),
          previousCoverPhotoId: album.coverPhotoId,
          mutatedCoverPhotoId: nextCover,
          previousCoverAlignmentX: album.coverAlignmentX,
          previousCoverAlignmentY: album.coverAlignmentY,
          previousCoverScale: album.coverScale,
          previousClosingLine: album.closingLine,
          mutatedClosingLine: nextClosingLine,
        ),
      );
      updatedByIndex[ai] = album.copyWith(
        photos: List<PhotoItem>.unmodifiable(remaining),
        coverPhotoId: nextCover,
        coverAlignmentX: resetCrop ? 0.0 : null,
        coverAlignmentY: resetCrop ? 0.0 : null,
        coverScale: resetCrop ? 1.0 : null,
        closingLine: nextClosingLine,
      );
      for (final item in removedWithIndices) {
        createdTrash.add(
          TrashItemModel(
            id: nextTrashId(),
            kind: TrashItemKind.photo,
            deletedAtEpochMs: nowMs,
            expiresAtEpochMs: expiresAtMs,
            originalAlbumId: album.albumId,
            originalAlbumTitle: album.title,
            originalAlbumCategory: album.category,
            photo: item.photo,
            batchId: batchId,
          ),
        );
      }
    }

    return SoftDeletePhotoBatchPlan(
      updatedAlbumsByIndex: Map<int, AlbumModel>.unmodifiable(updatedByIndex),
      createdTrashItems: List<TrashItemModel>.unmodifiable(createdTrash),
      albumDiffs: List<AlbumSoftDeleteDiff>.unmodifiable(diffs),
    );
  }

  /// 持久化失败时精准回滚单本相册的软删除变更（保留期间发生的无关并发更新）。
  static AlbumModel rollbackSoftDeleteAlbumDiff(
    AlbumModel currentAlbum,
    AlbumSoftDeleteDiff diff,
  ) {
    final restoredPhotos = List<PhotoItem>.of(currentAlbum.photos);
    final existingIds = restoredPhotos.map((p) => p.id).toSet();
    for (final removedItem in diff.removed) {
      if (existingIds.contains(removedItem.photo.id)) continue;
      final insertAt = removedItem.index.clamp(0, restoredPhotos.length);
      restoredPhotos.insert(insertAt, removedItem.photo);
      existingIds.add(removedItem.photo.id);
    }
    final restoredCover =
        (currentAlbum.coverPhotoId == diff.mutatedCoverPhotoId &&
            (diff.previousCoverPhotoId.isEmpty ||
                existingIds.contains(diff.previousCoverPhotoId)))
        ? diff.previousCoverPhotoId
        : (currentAlbum.coverPhotoId.isNotEmpty
              ? currentAlbum.coverPhotoId
              : (restoredPhotos.isNotEmpty ? restoredPhotos.first.id : ''));
    final restoredClosingLine =
        currentAlbum.closingLine == diff.mutatedClosingLine
        ? (restoredPhotos.length ==
                  currentAlbum.photos.length + diff.removed.length
              ? diff.previousClosingLine
              : '那天一共 ${restoredPhotos.length} 张，下一次去哪呢')
        : currentAlbum.closingLine;
    final restoreOriginalCrop =
        restoredCover == diff.previousCoverPhotoId &&
        currentAlbum.coverPhotoId == diff.mutatedCoverPhotoId;
    return currentAlbum.copyWith(
      photos: restoredPhotos,
      coverPhotoId: restoredCover,
      coverAlignmentX: restoreOriginalCrop
          ? diff.previousCoverAlignmentX
          : null,
      coverAlignmentY: restoreOriginalCrop
          ? diff.previousCoverAlignmentY
          : null,
      coverScale: restoreOriginalCrop ? diff.previousCoverScale : null,
      closingLine: restoredClosingLine,
    );
  }

  /// 构建整本相册软删除对应的 30 天回收站条目。
  static TrashItemModel buildTrashItemForAlbum({
    required AlbumModel album,
    required int nowMs,
    required String batchId,
    required String trashId,
  }) {
    return TrashItemModel(
      id: trashId,
      kind: TrashItemKind.album,
      deletedAtEpochMs: nowMs,
      expiresAtEpochMs: nowMs + TrashItemModel.defaultRetentionMs,
      originalAlbumId: album.albumId,
      originalAlbumTitle: album.title,
      originalAlbumCategory: album.category,
      originalBgmPath: album.bgmPath,
      album: album,
      batchId: batchId,
    );
  }

  // ==================== 公/农历纪念日纯解析引擎 ====================

  static String resolvePrimarySolarDateString(AnniversaryItem item) {
    if (item.isSolar) return item.date;
    final lunar = item.parsedLunarDate;
    if (lunar == null) return '';
    final solar = LunarCalendar.lunarToSolar(
      lunar.year,
      lunar.month,
      lunar.day,
      isLeapMonth: lunar.isLeapMonth,
    );
    if (solar == null) return '';
    return '${solar.year.toString().padLeft(4, '0')}.'
        '${solar.month.toString().padLeft(2, '0')}.'
        '${solar.day.toString().padLeft(2, '0')}';
  }

  static ResolvedAnniversary? resolveSingleAnniversary(
    AnniversaryItem item,
    DateTime today,
    DateTime todayUtc,
  ) {
    if (item.isLunar) {
      return resolveSingleLunarAnniversary(item, today, todayUtc);
    }
    final originUtc = parseDate(item.date);
    if (originUtc == null) return null;

    final elapsedDiff = todayUtc.difference(originUtc).inDays;
    final int? elapsedDays = elapsedDiff >= 0 ? elapsedDiff + 1 : null;

    DateTime nextOccurrence;
    int daysUntil;
    int? anniversaryNumber;

    if (item.repeatYearly) {
      if (originUtc.isAfter(todayUtc)) {
        nextOccurrence = DateTime(
          originUtc.year,
          originUtc.month,
          originUtc.day,
        );
        daysUntil = originUtc.difference(todayUtc).inDays;
        anniversaryNumber = null;
      } else {
        DateTime occurrenceForYear(int year) {
          final lastDay = DateTime.utc(year, originUtc.month + 1, 0).day;
          return DateTime(
            year,
            originUtc.month,
            originUtc.day.clamp(1, lastDay),
          );
        }

        var candidate = occurrenceForYear(today.year);
        var candidateUtc = DateTime.utc(
          candidate.year,
          candidate.month,
          candidate.day,
        );
        if (candidateUtc.isBefore(todayUtc)) {
          candidate = occurrenceForYear(today.year + 1);
          candidateUtc = DateTime.utc(
            candidate.year,
            candidate.month,
            candidate.day,
          );
        }
        nextOccurrence = candidate;
        daysUntil = candidateUtc.difference(todayUtc).inDays;
        anniversaryNumber = nextOccurrence.year > originUtc.year
            ? (nextOccurrence.year - originUtc.year)
            : null;
      }
    } else {
      nextOccurrence = DateTime(
        originUtc.year,
        originUtc.month,
        originUtc.day,
      );
      daysUntil = originUtc.difference(todayUtc).inDays;
      anniversaryNumber = null;
    }

    return ResolvedAnniversary(
      item: item,
      nextOccurrence: nextOccurrence,
      daysUntil: daysUntil,
      anniversaryNumber: anniversaryNumber,
      elapsedDays: elapsedDays,
    );
  }

  static ResolvedAnniversary? resolveSingleLunarAnniversary(
    AnniversaryItem item,
    DateTime today,
    DateTime todayUtc,
  ) {
    final originLunar = item.parsedLunarDate;
    if (originLunar == null) return null;
    final originSolar = LunarCalendar.lunarToSolar(
      originLunar.year,
      originLunar.month,
      originLunar.day,
      isLeapMonth: originLunar.isLeapMonth,
    );
    if (originSolar == null) return null;

    final originUtc = DateTime.utc(
      originSolar.year,
      originSolar.month,
      originSolar.day,
    );
    final elapsedDiff = todayUtc.difference(originUtc).inDays;
    final int? elapsedDays = elapsedDiff >= 0 ? elapsedDiff + 1 : null;

    if (!item.repeatYearly || originUtc.isAfter(todayUtc)) {
      return ResolvedAnniversary(
        item: item,
        nextOccurrence: originSolar,
        daysUntil: originUtc.difference(todayUtc).inDays,
        anniversaryNumber: null,
        elapsedDays: elapsedDays,
        effectiveLunarDate: originLunar,
      );
    }

    final todayLunar = LunarCalendar.solarToLunar(today);
    if (todayLunar == null) return null;

    ResolvedLunarOccurrence? chosen;
    for (var yearOffset = 0; yearOffset <= 2; yearOffset++) {
      final candidateYear = todayLunar.year + yearOffset;
      final resolved = LunarCalendar.resolveOccurrenceInLunarYear(
        lunarYear: candidateYear,
        targetMonth: originLunar.month,
        targetDay: originLunar.day,
        targetIsLeapMonth: originLunar.isLeapMonth,
      );
      if (resolved == null) continue;
      final candidateUtc = DateTime.utc(
        resolved.solarDate.year,
        resolved.solarDate.month,
        resolved.solarDate.day,
      );
      if (!candidateUtc.isBefore(todayUtc)) {
        chosen = resolved;
        break;
      }
    }
    if (chosen == null) return null;

    final nextUtc = DateTime.utc(
      chosen.solarDate.year,
      chosen.solarDate.month,
      chosen.solarDate.day,
    );
    final years = chosen.actualLunarDate.year > originLunar.year
        ? (chosen.actualLunarDate.year - originLunar.year)
        : null;

    return ResolvedAnniversary(
      item: item,
      nextOccurrence: chosen.solarDate,
      daysUntil: nextUtc.difference(todayUtc).inDays,
      anniversaryNumber: years,
      elapsedDays: elapsedDays,
      isLeapMonthFallback: chosen.isLeapMonthFallback,
      isLunarDayClamped: chosen.isDayClamped,
      effectiveLunarDate: chosen.actualLunarDate,
    );
  }

  static int compareResolvedAnniversary(
    ResolvedAnniversary a,
    int aIndex,
    ResolvedAnniversary b,
    int bIndex,
  ) {
    final aUpcoming = a.daysUntil >= 0;
    final bUpcoming = b.daysUntil >= 0;
    if (aUpcoming != bUpcoming) {
      return aUpcoming ? -1 : 1;
    }
    final daysCmp = aUpcoming
        ? a.daysUntil.compareTo(b.daysUntil)
        : b.daysUntil.compareTo(a.daysUntil);
    if (daysCmp != 0) return daysCmp;
    if (a.item.isPrimary != b.item.isPrimary) {
      return a.item.isPrimary ? -1 : 1;
    }
    return aIndex.compareTo(bIndex);
  }

  static Map<int, List<ResolvedAnniversary>> resolveAnniversariesInMonth(
    List<AnniversaryItem> anniversaries,
    int year,
    int month,
  ) {
    if (anniversaries.isEmpty || month < 1 || month > 12) {
      return const <int, List<ResolvedAnniversary>>{};
    }
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final byDay = <int, List<ResolvedAnniversary>>{};
    for (var day = 1; day <= daysInMonth; day++) {
      final probe = DateTime(year, month, day);
      final probeUtc = DateTime.utc(year, month, day);
      for (final item in anniversaries) {
        final resolved = resolveSingleAnniversary(item, probe, probeUtc);
        if (resolved != null && resolved.daysUntil == 0) {
          byDay.putIfAbsent(day, () => <ResolvedAnniversary>[]).add(resolved);
        }
      }
    }
    return byDay;
  }

  static List<ResolvedAnniversary> resolveAnniversariesOn(
    List<AnniversaryItem> anniversaries,
    DateTime now,
  ) {
    if (anniversaries.isEmpty) return const <ResolvedAnniversary>[];
    final today = DateTime(now.year, now.month, now.day);
    final todayUtc = DateTime.utc(today.year, today.month, today.day);

    final scored = <({ResolvedAnniversary resolved, int originalIndex})>[];
    for (var i = 0; i < anniversaries.length; i++) {
      final resolved = resolveSingleAnniversary(
        anniversaries[i],
        today,
        todayUtc,
      );
      if (resolved != null) {
        scored.add((resolved: resolved, originalIndex: i));
      }
    }
    scored.sort(
      (a, b) => compareResolvedAnniversary(
        a.resolved,
        a.originalIndex,
        b.resolved,
        b.originalIndex,
      ),
    );
    return List<ResolvedAnniversary>.unmodifiable(
      scored.map((e) => e.resolved),
    );
  }

  static ResolvedAnniversary? resolveNearestAnniversaryOn(
    List<AnniversaryItem> anniversaries,
    DateTime now,
  ) {
    if (anniversaries.isEmpty) return null;
    final today = DateTime(now.year, now.month, now.day);
    final todayUtc = DateTime.utc(today.year, today.month, today.day);

    ResolvedAnniversary? best;
    var bestIndex = -1;
    for (var i = 0; i < anniversaries.length; i++) {
      final resolved = resolveSingleAnniversary(
        anniversaries[i],
        today,
        todayUtc,
      );
      if (resolved == null) continue;
      if (best == null ||
          compareResolvedAnniversary(resolved, i, best, bestIndex) < 0) {
        best = resolved;
        bestIndex = i;
      }
    }
    return best;
  }

  // ==================== 往年今日 & 里程碑时光胶囊纯计算引擎 ====================

  static ({int year, int month, int day})? resolveTrustedPhotoDate(
    PhotoItem photo,
  ) {
    final source = photo.takenTimeSource?.trim();
    if (source == null || !trustedTakenTimeSources.contains(source)) {
      return null;
    }
    final parsed = parseDate(photo.dateLabel);
    if (parsed != null) {
      return (year: parsed.year, month: parsed.month, day: parsed.day);
    }
    final takenAtMs = photo.takenAtMs;
    if (takenAtMs != null && takenAtMs > 0) {
      final local = DateTime.fromMillisecondsSinceEpoch(takenAtMs);
      return (year: local.year, month: local.month, day: local.day);
    }
    return null;
  }

  static MemoriesCapsulePayload? computeTodayCapsule({
    required List<LibraryPhotoEntry> orderedEntries,
    required String anniversaryDate,
    required DateTime today,
    required String dateKey,
    int Function(PhotoItem photo)? heartCountFor,
    int Function(PhotoItem photo)? whisperCountFor,
  }) {
    final isCommonFeb28 =
        !isLeapYear(today.year) && today.month == 2 && today.day == 28;

    final matchedWithYear = <({int year, LibraryPhotoEntry entry})>[];
    final yearsSet = <int>{};
    var isLeapDayFallback = false;

    for (final entry in orderedEntries) {
      final date = resolveTrustedPhotoDate(entry.photo);
      if (date == null || date.year >= today.year) continue;
      final isExactMatch = date.month == today.month && date.day == today.day;
      final isLeapFallbackMatch =
          isCommonFeb28 && date.month == 2 && date.day == 29;
      if (!isExactMatch && !isLeapFallbackMatch) continue;
      if (isLeapFallbackMatch) {
        isLeapDayFallback = true;
      }
      yearsSet.add(date.year);
      matchedWithYear.add((year: date.year, entry: entry));
    }

    matchedWithYear.sort((a, b) {
      final yearCmp = b.year.compareTo(a.year);
      if (yearCmp != 0) return yearCmp;
      return sortTimestampFor(
        b.entry.photo,
      ).compareTo(sortTimestampFor(a.entry.photo));
    });
    final onThisDayEntries = List<LibraryPhotoEntry>.unmodifiable(
      matchedWithYear.map((item) => item.entry),
    );
    final yearsSpanned = List<int>.unmodifiable(
      yearsSet.toList()..sort((a, b) => b.compareTo(a)),
    );

    int? milestoneDays;
    int? anniversaryYears;
    final start = parseDate(anniversaryDate);
    if (start != null) {
      final days = civilDayCount(anniversaryDate, today);
      if (days != null &&
          (fixedMilestoneDays.contains(days) ||
              (days >= 2000 && days % 1000 == 0))) {
        milestoneDays = days;
      }
      if (today.year > start.year) {
        final anniversaryDay =
            (!isLeapYear(today.year) && start.month == 2 && start.day == 29)
            ? 28
            : start.day;
        if (today.month == start.month && today.day == anniversaryDay) {
          anniversaryYears = today.year - start.year;
        }
      }
    }

    final hasOnThisDay = onThisDayEntries.isNotEmpty;
    final hasMilestone = milestoneDays != null || anniversaryYears != null;
    if (!hasOnThisDay && !hasMilestone) return null;

    String buildMilestoneBadge() {
      if (anniversaryYears != null && milestoneDays != null) {
        return '相爱 $anniversaryYears 周年 · 相伴 $milestoneDays 天';
      }
      if (anniversaryYears != null) {
        return '相爱 $anniversaryYears 周年';
      }
      return '相伴 $milestoneDays 天';
    }

    String buildMilestoneTitle() {
      if (anniversaryYears != null) {
        return '相爱 $anniversaryYears 周年纪念';
      }
      return '相伴 $milestoneDays 天纪念';
    }

    String buildOnThisDaySummary() {
      final count = onThisDayEntries.length;
      final base = yearsSpanned.length > 1
          ? '跨越 ${yearsSpanned.length} 年 · $count 帧回忆'
          : '${today.year - yearsSpanned.first} 年前的今天 · $count 帧回忆';
      return isLeapDayFallback ? '$base · 2.29 · 闰年记忆' : base;
    }

    if (hasOnThisDay && hasMilestone) {
      final milestoneBadge = buildMilestoneBadge();
      return MemoriesCapsulePayload(
        kind: MemoriesCapsuleKind.combined,
        badgeLabel: '$milestoneBadge · 往年今日',
        title: buildMilestoneTitle(),
        subtitle: buildOnThisDaySummary(),
        entries: onThisDayEntries,
        yearsSpanned: yearsSpanned,
        isLeapDayFallback: isLeapDayFallback,
        milestoneDays: milestoneDays,
        anniversaryYears: anniversaryYears,
        dateKey: dateKey,
      );
    }

    if (hasOnThisDay) {
      final title = isLeapDayFallback
          ? '2.29 · 闰年记忆'
          : (yearsSpanned.length > 1
                ? '跨越 ${yearsSpanned.length} 年的今天'
                : '${today.year - yearsSpanned.first} 年前的今天');
      return MemoriesCapsulePayload(
        kind: MemoriesCapsuleKind.onThisDay,
        badgeLabel: '往年今日',
        title: title,
        subtitle: buildOnThisDaySummary(),
        entries: onThisDayEntries,
        yearsSpanned: yearsSpanned,
        isLeapDayFallback: isLeapDayFallback,
        milestoneDays: null,
        anniversaryYears: null,
        dateKey: dateKey,
      );
    }

    int scoreHearts(PhotoItem photo) =>
        heartCountFor?.call(photo) ?? photo.initialHearts;

    int scoreWhispers(PhotoItem photo) =>
        whisperCountFor?.call(photo) ?? photo.presetWhispers.length;

    final ranked = List<LibraryPhotoEntry>.of(orderedEntries)
      ..sort((a, b) {
        final hasWhisperA = scoreWhispers(a.photo) > 0 ? 1 : 0;
        final hasWhisperB = scoreWhispers(b.photo) > 0 ? 1 : 0;
        if (hasWhisperA != hasWhisperB) {
          return hasWhisperB.compareTo(hasWhisperA);
        }
        final heartsCmp = scoreHearts(b.photo).compareTo(scoreHearts(a.photo));
        if (heartsCmp != 0) return heartsCmp;
        final whispersCmp = scoreWhispers(
          b.photo,
        ).compareTo(scoreWhispers(a.photo));
        if (whispersCmp != 0) return whispersCmp;
        return sortTimestampFor(b.photo).compareTo(sortTimestampFor(a.photo));
      });
    final selected = List<LibraryPhotoEntry>.unmodifiable(ranked.take(16));
    return MemoriesCapsulePayload(
      kind: MemoriesCapsuleKind.milestone,
      badgeLabel: buildMilestoneBadge(),
      title: buildMilestoneTitle(),
      subtitle: selected.isEmpty
          ? '今天是属于你们的特别纪念日'
          : '为你精选 ${selected.length} 帧高光回忆',
      entries: selected,
      yearsSpanned: const <int>[],
      isLeapDayFallback: false,
      milestoneDays: milestoneDays,
      anniversaryYears: anniversaryYears,
      dateKey: dateKey,
    );
  }
}
