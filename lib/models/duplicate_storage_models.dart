import 'package:flutter/foundation.dart';

/// 空间瘦身管家的初始聚焦视图（从设置「存储空间 5 舱明细」点击原图或实况行进入）。
enum StorageSlimFocusMode {
  /// 从「原图」行展开：默认聚焦重复原图合并，排行涵盖全部原图与实况。
  allPhotos,

  /// 从「实况」行展开：优先聚焦含实况的重复组与最大实况文件排行。
  motionOnly,
}

/// 供后台 Isolate 无锁扫描的轻量照片元数据记录（严禁携带任何暗室条目）。
@immutable
class DuplicateScanRecord {
  const DuplicateScanRecord({
    required this.albumId,
    required this.albumTitle,
    required this.albumCategory,
    required this.photoId,
    required this.assetPath,
    required this.caption,
    required this.dateLabel,
    required this.timeLabel,
    required this.createdAtMs,
    required this.effectiveTakenAtMs,
    required this.photoBytes,
    required this.motionBytes,
    required this.isEstimatedSize,
    required this.isLocalFile,
    required this.isSyncedRemoteBlob,
    required this.isMotion,
    required this.isLivePhoto,
    required this.hasLocalMotionVideo,
    this.motionVideoPath,
    this.sha256,
    this.interactionScore = 0,
    this.hasVoiceNote = false,
    this.isSharedAlbum = false,
    this.isPhotoSizeEstimated = false,
    this.isMotionSizeEstimated = false,
  });

  final String albumId;
  final String albumTitle;
  final String albumCategory;
  final String photoId;
  final String assetPath;
  final String? motionVideoPath;
  final String caption;
  final String dateLabel;
  final String timeLabel;
  final int createdAtMs;
  final int effectiveTakenAtMs;
  final String? sha256;
  final int photoBytes;
  final int motionBytes;
  final bool isEstimatedSize;
  final bool isLocalFile;
  final bool isSyncedRemoteBlob;
  final bool isMotion;
  final bool isLivePhoto;
  final bool hasLocalMotionVideo;
  final int interactionScore;
  final bool hasVoiceNote;
  final bool isSharedAlbum;
  final bool isPhotoSizeEstimated;
  final bool isMotionSizeEstimated;

  int get measuredPhotoBytes => isPhotoSizeEstimated ? 0 : photoBytes;
  int get estimatedPhotoBytes => isPhotoSizeEstimated ? photoBytes : 0;
  int get measuredMotionBytes => isMotionSizeEstimated ? 0 : motionBytes;
  int get estimatedMotionBytes => isMotionSizeEstimated ? motionBytes : 0;
  int get measuredTotalBytes => measuredPhotoBytes + measuredMotionBytes;
  int get estimatedTotalBytes => estimatedPhotoBytes + estimatedMotionBytes;
  int get totalBytes => photoBytes + motionBytes;
}

/// 一组字节完全一致（同 SHA-256）的重复原图/实况簇。
@immutable
class DuplicatePhotoGroup {
  const DuplicatePhotoGroup({
    required this.sha256,
    required this.canonicalItem,
    required this.items,
    required this.albumIds,
    required this.albumTitles,
    required this.distinctLocalAssetPaths,
    required this.distinctLocalMotionPaths,
    required this.sameAlbumDuplicateCount,
    required this.redundantFileCount,
    required this.reclaimableBytes,
    required this.hasMotion,
    required this.deterministicMergeOpId,
    this.measuredReclaimableBytes = 0,
    this.estimatedReclaimableBytes = 0,
    this.capturedLibraryRevision,
  });

  final String sha256;
  final DuplicateScanRecord canonicalItem;
  final List<DuplicateScanRecord> items;
  final List<String> albumIds;
  final List<String> albumTitles;
  final List<String> distinctLocalAssetPaths;
  final List<String> distinctLocalMotionPaths;
  final int sameAlbumDuplicateCount;
  final int redundantFileCount;
  final int reclaimableBytes;
  final int measuredReclaimableBytes;
  final int estimatedReclaimableBytes;
  final bool hasMotion;
  final String deterministicMergeOpId;
  final int? capturedLibraryRevision;

  int get itemCount => items.length;
  int get albumCount => albumIds.length;
  bool get hasCrossAlbumDuplicates => albumIds.length > 1;
}

/// 按相册统计的空间占用排行条目。
@immutable
class AlbumStorageUsage {
  const AlbumStorageUsage({
    required this.albumId,
    required this.albumTitle,
    required this.category,
    required this.photoCount,
    required this.motionCount,
    required this.photoBytes,
    required this.motionBytes,
    required this.ratio,
    required this.isSharedAlbum,
    this.measuredBytes = 0,
    this.estimatedBytes = 0,
  });

  final String albumId;
  final String albumTitle;
  final String category;
  final int photoCount;
  final int motionCount;
  final int photoBytes;
  final int motionBytes;
  final int measuredBytes;
  final int estimatedBytes;
  final double ratio;
  final bool isSharedAlbum;

  int get totalBytes => photoBytes + motionBytes;
}

/// Top 50 超大照片/实况单文件排行条目（同物理路径跨相册聚合展示）。
@immutable
class LargeMediaFileEntry {
  const LargeMediaFileEntry({
    required this.photoId,
    required this.albumId,
    required this.albumTitle,
    required this.assetPath,
    required this.caption,
    required this.dateLabel,
    required this.photoBytes,
    required this.motionBytes,
    required this.isMotion,
    required this.isLivePhoto,
    required this.isEstimatedSize,
    required this.referencedAlbumCount,
    required this.referencedAlbumTitles,
    this.motionVideoPath,
    this.sha256,
    this.measuredBytes = 0,
    this.estimatedBytes = 0,
  });

  final String photoId;
  final String albumId;
  final String albumTitle;
  final String assetPath;
  final String? motionVideoPath;
  final String caption;
  final String dateLabel;
  final String? sha256;
  final int photoBytes;
  final int motionBytes;
  final int measuredBytes;
  final int estimatedBytes;
  final bool isMotion;
  final bool isLivePhoto;
  final bool isEstimatedSize;
  final int referencedAlbumCount;
  final List<String> referencedAlbumTitles;

  int get totalBytes => photoBytes + motionBytes;
}

/// N-33 空间分析完整快照（纯公开图库，100% 物理隔离隐私暗室）。
@immutable
class StorageSlimAnalysisSnapshot {
  const StorageSlimAnalysisSnapshot({
    required this.duplicateGroups,
    required this.albumRankings,
    required this.largestFiles,
    required this.largestMotionFiles,
    required this.totalScannedPhotos,
    required this.totalScannedAlbums,
    required this.totalVisibleMediaBytes,
    required this.totalReclaimableBytes,
    required this.totalRedundantFiles,
    required this.analysisDurationMicros,
    this.totalMeasuredMediaBytes = 0,
    this.totalEstimatedMediaBytes = 0,
    this.measuredReclaimableBytes = 0,
    this.estimatedReclaimableBytes = 0,
    this.isDarkVaultExcluded = true,
  });

  static const StorageSlimAnalysisSnapshot empty = StorageSlimAnalysisSnapshot(
    duplicateGroups: <DuplicatePhotoGroup>[],
    albumRankings: <AlbumStorageUsage>[],
    largestFiles: <LargeMediaFileEntry>[],
    largestMotionFiles: <LargeMediaFileEntry>[],
    totalScannedPhotos: 0,
    totalScannedAlbums: 0,
    totalVisibleMediaBytes: 0,
    totalReclaimableBytes: 0,
    totalRedundantFiles: 0,
    analysisDurationMicros: 0,
  );

  final List<DuplicatePhotoGroup> duplicateGroups;
  final List<AlbumStorageUsage> albumRankings;
  final List<LargeMediaFileEntry> largestFiles;
  final List<LargeMediaFileEntry> largestMotionFiles;
  final int totalScannedPhotos;
  final int totalScannedAlbums;
  final int totalVisibleMediaBytes;
  final int totalMeasuredMediaBytes;
  final int totalEstimatedMediaBytes;
  final int totalReclaimableBytes;
  final int measuredReclaimableBytes;
  final int estimatedReclaimableBytes;
  final int totalRedundantFiles;
  final int analysisDurationMicros;
  final bool isDarkVaultExcluded;

  double get analysisDurationMs => analysisDurationMicros / 1000.0;

  List<DuplicatePhotoGroup> duplicateGroupsForFocus(StorageSlimFocusMode mode) {
    if (mode == StorageSlimFocusMode.allPhotos) return duplicateGroups;
    return duplicateGroups
        .where((g) => g.hasMotion)
        .toList(growable: false);
  }

  List<LargeMediaFileEntry> largestFilesForFocus(StorageSlimFocusMode mode) {
    return mode == StorageSlimFocusMode.motionOnly
        ? largestMotionFiles
        : largestFiles;
  }
}

/// 单个重复组的图库原子改写指令（描述保留册关系、同册合并与物理路径收敛目标）。
@immutable
class DuplicateAlbumRewritePlan {
  const DuplicateAlbumRewritePlan({
    required this.mergeOpId,
    required this.sha256,
    required this.canonicalAssetPath,
    required this.albumRewrites,
    required this.candidateRedundantPaths,
    this.canonicalMotionVideoPath,
    this.canonicalMediaType,
    this.canonicalMotionDurationMs,
    this.canonicalHasMotionAudio,
    this.canonicalMotionWidth,
    this.canonicalMotionHeight,
    this.canonicalMotionRotation,
    this.expectedLibraryRevision,
    this.canonicalAssetSha256,
    this.canonicalMotionSha256,
    this.canonicalMotionPathsBySha = const <String, String>{},
    this.candidateExpectedDigests = const <String, String>{},
    this.preRewriteProtectedPaths = const <String>[],
    this.candidateMotionPathKeys = const <String>{},
    this.fallbackAssetPaths = const <String>[],
    this.fallbackMotionPathsBySha = const <String, List<String>>{},
  });

  final String mergeOpId;
  final String sha256;
  final String canonicalAssetPath;
  final String? canonicalMotionVideoPath;
  final String? canonicalMediaType;
  final int? canonicalMotionDurationMs;
  final bool? canonicalHasMotionAudio;
  final int? canonicalMotionWidth;
  final int? canonicalMotionHeight;
  final int? canonicalMotionRotation;
  final int? expectedLibraryRevision;
  final String? canonicalAssetSha256;
  final String? canonicalMotionSha256;
  final Map<String, String> canonicalMotionPathsBySha;
  final Map<String, String> candidateExpectedDigests;
  final Set<String> candidateMotionPathKeys;
  final List<String> fallbackAssetPaths;
  final Map<String, List<String>> fallbackMotionPathsBySha;
  final List<DuplicatePerAlbumRewrite> albumRewrites;
  final Set<String> candidateRedundantPaths;
  final List<String> preRewriteProtectedPaths;

  DuplicateAlbumRewritePlan withProtectedPaths(
    Map<String, String> memberPaths,
    Set<String> protectedKeys,
  ) =>
      DuplicateAlbumRewritePlan(
        mergeOpId: mergeOpId,
        sha256: sha256,
        canonicalAssetPath: canonicalAssetPath,
        canonicalMotionVideoPath: canonicalMotionVideoPath,
        canonicalMediaType: canonicalMediaType,
        canonicalMotionDurationMs: canonicalMotionDurationMs,
        canonicalHasMotionAudio: canonicalHasMotionAudio,
        canonicalMotionWidth: canonicalMotionWidth,
        canonicalMotionHeight: canonicalMotionHeight,
        canonicalMotionRotation: canonicalMotionRotation,
        expectedLibraryRevision: expectedLibraryRevision,
        canonicalAssetSha256: canonicalAssetSha256,
        canonicalMotionSha256: canonicalMotionSha256,
        canonicalMotionPathsBySha: canonicalMotionPathsBySha,
        candidateExpectedDigests: candidateExpectedDigests,
        candidateMotionPathKeys: candidateMotionPathKeys,
        fallbackAssetPaths: fallbackAssetPaths,
        fallbackMotionPathsBySha: fallbackMotionPathsBySha,
        albumRewrites: albumRewrites,
        candidateRedundantPaths: candidateRedundantPaths,
        // Preserve original spelling for the native, case-sensitive GC whitelist.
        preRewriteProtectedPaths: List<String>.unmodifiable(
          memberPaths.entries
              .where((entry) => protectedKeys.contains(entry.key))
              .map((entry) => entry.value),
        ),
      );
}

/// 单本相册内的照片合并与路径收敛计划。
@immutable
class DuplicatePerAlbumRewrite {
  const DuplicatePerAlbumRewrite({
    required this.albumId,
    required this.survivorPhotoId,
    required this.removedPhotoIds,
    this.expectedSurvivorAssetPath,
    this.expectedMemberPhotoIds = const <String>[],
    this.expectedAssetPathByPhotoId = const <String, String>{},
    this.expectedMotionPathByPhotoId = const <String, String?>{},
    this.targetMotionVideoPath,
    this.targetMediaType,
    this.targetMotionDurationMs,
    this.targetHasMotionAudio,
    this.targetMotionWidth,
    this.targetMotionHeight,
    this.targetMotionRotation,
  });

  final String albumId;
  final String survivorPhotoId;
  final List<String> removedPhotoIds;
  final String? expectedSurvivorAssetPath;
  final List<String> expectedMemberPhotoIds;
  final Map<String, String> expectedAssetPathByPhotoId;
  final Map<String, String?> expectedMotionPathByPhotoId;

  /// 若非空，则将该册幸存者实况伴生收敛至此路径；若为空，则保留幸存者原有实况绑定（防跨册异实况互相覆盖）。
  final String? targetMotionVideoPath;
  final String? targetMediaType;
  final int? targetMotionDurationMs;
  final bool? targetHasMotionAudio;
  final int? targetMotionWidth;
  final int? targetMotionHeight;
  final int? targetMotionRotation;
}

/// 持久化保护的重复合并待确认租约（R1/R2）：
/// 随图库快照同一事务落盘，在幸存主件确认健康前持续保护回退路径不被孤儿清理误删，
/// 并在幸存主件失效或重启恢复时支持自动将图库路径修复回健康副本。
@immutable
class DuplicateMergePendingLease {
  const DuplicateMergePendingLease({
    required this.mergeOpId,
    required this.sha256,
    required this.canonicalAssetPath,
    this.canonicalMotionBySha = const <String, String>{},
    this.fallbackAssetPaths = const <String>[],
    this.fallbackMotionPathsBySha = const <String, List<String>>{},
    this.pendingDeletionPaths = const <String>[],
    this.retainedProtectedPaths = const <String>[],
    this.affectedAlbumIds = const <String>[],
    this.affectedPhotoIds = const <String>[],
    this.createdAtMs = 0,
  });

  final String mergeOpId;
  final String sha256;
  final String canonicalAssetPath;
  final Map<String, String> canonicalMotionBySha;
  final List<String> fallbackAssetPaths;
  final Map<String, List<String>> fallbackMotionPathsBySha;
  /// Committed before authorization. Recovery cannot infer deletion from a healthy survivor.
  final List<String> pendingDeletionPaths;
  final List<String> retainedProtectedPaths;

  final List<String> affectedAlbumIds;
  final List<String> affectedPhotoIds;
  final int createdAtMs;

  List<String> pendingWithout(String path) => List<String>.unmodifiable(
    pendingDeletionPaths.where((p) => p != path),
  );

  Iterable<String> get allProtectedPaths => protectedPaths();

  Iterable<String> protectedPaths({bool Function(String)? excludeFallback}) sync* {
    yield* retainedProtectedPaths;
    for (final path in pendingDeletionPaths) {
      if (excludeFallback?.call(path) != true) yield path;
    }
    if (canonicalAssetPath.trim().isNotEmpty) yield canonicalAssetPath.trim();
    for (final p in fallbackAssetPaths) {
      if (excludeFallback?.call(p) == true) continue;
      final t = p.trim();
      if (t.isNotEmpty) yield t;
    }
    for (final p in canonicalMotionBySha.values) {
      final t = p.trim();
      if (t.isNotEmpty) yield t;
    }
    for (final list in fallbackMotionPathsBySha.values) {
      for (final p in list) {
        if (excludeFallback?.call(p) == true) continue;
        final t = p.trim();
        if (t.isNotEmpty) yield t;
      }
    }
  }

  DuplicateMergePendingLease copyWith({
    String? canonicalAssetPath,
    Map<String, String>? canonicalMotionBySha,
    List<String>? pendingDeletionPaths,
    List<String>? retainedProtectedPaths,
    List<String>? fallbackAssetPaths,
    Map<String, List<String>>? fallbackMotionPathsBySha,
  }) {
    return DuplicateMergePendingLease(
      mergeOpId: mergeOpId,
      sha256: sha256,
      canonicalAssetPath: canonicalAssetPath ?? this.canonicalAssetPath,
      canonicalMotionBySha: canonicalMotionBySha ?? this.canonicalMotionBySha,
      fallbackAssetPaths: fallbackAssetPaths ?? this.fallbackAssetPaths,
      fallbackMotionPathsBySha:
          fallbackMotionPathsBySha ?? this.fallbackMotionPathsBySha,
      pendingDeletionPaths: pendingDeletionPaths ?? this.pendingDeletionPaths,
      retainedProtectedPaths: retainedProtectedPaths ?? this.retainedProtectedPaths,
      affectedAlbumIds: affectedAlbumIds,
      affectedPhotoIds: affectedPhotoIds,
      createdAtMs: createdAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mergeOpId': mergeOpId,
        'sha256': sha256,
        'canonicalAssetPath': canonicalAssetPath,
        if (canonicalMotionBySha.isNotEmpty)
          'canonicalMotionBySha': Map<String, String>.of(canonicalMotionBySha),
        if (fallbackAssetPaths.isNotEmpty)
          'fallbackAssetPaths': List<String>.of(fallbackAssetPaths),
        if (fallbackMotionPathsBySha.isNotEmpty)
          'fallbackMotionPathsBySha': fallbackMotionPathsBySha.map(
            (k, v) => MapEntry(k, List<String>.of(v)),
          ),
        if (pendingDeletionPaths.isNotEmpty)
          'pendingDeletionPaths': List<String>.of(pendingDeletionPaths),
        if (retainedProtectedPaths.isNotEmpty)
          'retainedProtectedPaths': List<String>.of(retainedProtectedPaths),
        if (affectedAlbumIds.isNotEmpty)
          'affectedAlbumIds': List<String>.of(affectedAlbumIds),
        if (affectedPhotoIds.isNotEmpty)
          'affectedPhotoIds': List<String>.of(affectedPhotoIds),
        'createdAtMs': createdAtMs,
      };

  static DuplicateMergePendingLease? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final opId = raw['mergeOpId']?.toString().trim() ?? '';
    final sha = raw['sha256']?.toString().trim().toLowerCase() ?? '';
    final canonical = raw['canonicalAssetPath']?.toString().trim() ?? '';
    if (opId.isEmpty || sha.isEmpty || canonical.isEmpty) return null;

    final motionBySha = <String, String>{};
    final rawMotion = raw['canonicalMotionBySha'];
    if (rawMotion is Map) {
      for (final entry in rawMotion.entries) {
        final k = entry.key?.toString().trim().toLowerCase() ?? '';
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) motionBySha[k] = v;
      }
    }

    final fallbackAssets = <String>[];
    final rawFallbackAssets = raw['fallbackAssetPaths'];
    if (rawFallbackAssets is List) {
      for (final item in rawFallbackAssets) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty && !fallbackAssets.contains(s)) fallbackAssets.add(s);
      }
    }

    final fallbackMotion = <String, List<String>>{};
    final rawFallbackMotion = raw['fallbackMotionPathsBySha'];
    if (rawFallbackMotion is Map) {
      for (final entry in rawFallbackMotion.entries) {
        final k = entry.key?.toString().trim().toLowerCase() ?? '';
        final list = entry.value;
        if (k.isEmpty || list is! List) continue;
        final cleaned = <String>[];
        for (final item in list) {
          final s = item?.toString().trim() ?? '';
          if (s.isNotEmpty && !cleaned.contains(s)) cleaned.add(s);
        }
        if (cleaned.isNotEmpty) fallbackMotion[k] = List<String>.unmodifiable(cleaned);
      }
    }

    List<String> paths(Object? value) => value is List
        ? List<String>.unmodifiable(value.whereType<String>()
            .map((p) => p.trim()).where((p) => p.isNotEmpty).toSet())
        : const <String>[];
    final albums = <String>[];
    if (raw['affectedAlbumIds'] is List) {
      for (final item in raw['affectedAlbumIds'] as List) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) albums.add(s);
      }
    }

    final photos = <String>[];
    if (raw['affectedPhotoIds'] is List) {
      for (final item in raw['affectedPhotoIds'] as List) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) photos.add(s);
      }
    }

    final createdAt = raw['createdAtMs'] is num
        ? (raw['createdAtMs'] as num).toInt()
        : 0;

    return DuplicateMergePendingLease(
      mergeOpId: opId,
      sha256: sha,
      canonicalAssetPath: canonical,
      canonicalMotionBySha: Map<String, String>.unmodifiable(motionBySha),
      fallbackAssetPaths: List<String>.unmodifiable(fallbackAssets),
      fallbackMotionPathsBySha:
          Map<String, List<String>>.unmodifiable(fallbackMotion),
      pendingDeletionPaths: paths(raw['pendingDeletionPaths']),
      retainedProtectedPaths: paths(raw['retainedProtectedPaths']),
      affectedAlbumIds: List<String>.unmodifiable(albums),
      affectedPhotoIds: List<String>.unmodifiable(photos),
      createdAtMs: createdAt,
    );
  }
}

/// 持久化记录的互动合并事务审计项（R5：绑定幸存者、源目标映射与落盘时互动版本，支持断电重试前精确对账）。
@immutable
class DuplicateMergeInteractionRecord {
  const DuplicateMergeInteractionRecord({
    required this.mergeOpId,
    required this.groupKey,
    required this.survivorByAlbum,
    required this.sourceToTarget,
    required this.appliedInteractionRevision,
    this.appliedAtMs = 0,
  });

  final String mergeOpId;
  final String groupKey;
  final Map<String, String> survivorByAlbum;
  final Map<String, String> sourceToTarget;
  final int appliedInteractionRevision;
  final int appliedAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mergeOpId': mergeOpId,
        'groupKey': groupKey,
        'survivorByAlbum': Map<String, String>.of(survivorByAlbum),
        'sourceToTarget': Map<String, String>.of(sourceToTarget),
        'appliedInteractionRevision': appliedInteractionRevision,
        'appliedAtMs': appliedAtMs,
      };

  static DuplicateMergeInteractionRecord? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final opId = raw['mergeOpId']?.toString().trim() ?? '';
    final groupKey = raw['groupKey']?.toString().trim() ?? '';
    if (opId.isEmpty || groupKey.isEmpty) return null;

    final survivorMap = <String, String>{};
    final rawSurvivors = raw['survivorByAlbum'];
    if (rawSurvivors is Map) {
      for (final entry in rawSurvivors.entries) {
        final k = entry.key?.toString().trim() ?? '';
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) survivorMap[k] = v;
      }
    }

    final srcToDst = <String, String>{};
    final rawMap = raw['sourceToTarget'];
    if (rawMap is Map) {
      for (final entry in rawMap.entries) {
        final k = entry.key?.toString().trim() ?? '';
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) srcToDst[k] = v;
      }
    }

    final rev = raw['appliedInteractionRevision'] is num
        ? (raw['appliedInteractionRevision'] as num).toInt()
        : -1;
    final atMs = raw['appliedAtMs'] is num
        ? (raw['appliedAtMs'] as num).toInt()
        : 0;

    return DuplicateMergeInteractionRecord(
      mergeOpId: opId,
      groupKey: groupKey,
      survivorByAlbum: Map<String, String>.unmodifiable(survivorMap),
      sourceToTarget: Map<String, String>.unmodifiable(srcToDst),
      appliedInteractionRevision: rev,
      appliedAtMs: atMs,
    );
  }
}

/// 单次物理文件删除的细粒度结果（R7：区分真正删除与已不存在，精确上报真实释放字节数）。
@immutable
class LocalFileDeleteOutcome {
  const LocalFileDeleteOutcome({
    required this.deleted,
    required this.alreadyAbsent,
    this.deletedBytes = 0,
    this.reason,
  });

  /// 本次调用是否实际删除了磁盘文件（已不存在时必须为 `false`）。
  final bool deleted;

  /// 文件在删除前是否已经不存在（此时 `deletedBytes` 必为 0）。
  final bool alreadyAbsent;

  /// 本次调用实际释放的字节数；`null` 表示由仅返回 bool 的旧测试桩返回，需由调用方按实测字节回退。
  final int? deletedBytes;

  final String? reason;
}

/// 图库重写提交结果。
@immutable
class DuplicateLibraryCommitOutcome {
  const DuplicateLibraryCommitOutcome({
    required this.committed,
    this.convergedPhotoCount = 0,
    this.removedSameAlbumCount = 0,
    this.deferredCleanupQueued = false,
  });

  final bool committed;
  final int convergedPhotoCount;
  final int removedSameAlbumCount;
  final bool deferredCleanupQueued;
}

/// 统一引用保护检查结果（供审计日志与测试精确断言拦截原因）。
@immutable
class MediaDeletionProtectionDecision {
  const MediaDeletionProtectionDecision({
    required this.canDelete,
    required this.reason,
  });

  final bool canDelete;
  final String reason;
}

/// 单次或批量重复原图合并执行结果。
@immutable
class DuplicateMergeResult {
  const DuplicateMergeResult({
    required this.mergedGroupCount,
    required this.skippedAlreadyMergedCount,
    required this.convergedCrossAlbumPhotoCount,
    required this.removedSameAlbumPhotoCount,
    required this.deletedPhysicalFileCount,
    this.alreadyAbsentFileCount = 0,
    required this.protectedSkippedFileCount,
    required this.failedPhysicalDeleteCount,
    required this.reclaimedBytes,
    required this.deletionExecuted,
    this.estimatedReclaimableBytes = 0,
    this.skippedInvalidCanonicalCount = 0,
    this.skippedMotionConflictCount = 0,
    this.abortedDriftCount = 0,
    this.protectionReasons = const <String, String>{},
  });

  final int mergedGroupCount;
  final int skippedAlreadyMergedCount;
  final int convergedCrossAlbumPhotoCount;
  final int removedSameAlbumPhotoCount;
  final int deletedPhysicalFileCount;
  final int alreadyAbsentFileCount;
  final int protectedSkippedFileCount;
  final int failedPhysicalDeleteCount;

  /// 逐文件实测成功释放的真实磁盘字节数（不包含受保护、失败或估算字节）。
  final int reclaimedBytes;

  /// 单列的估值字节数（与 [reclaimedBytes] 实测释放量严格分离）。
  final int estimatedReclaimableBytes;

  final int skippedInvalidCanonicalCount;
  final int skippedMotionConflictCount;
  final int abortedDriftCount;

  /// 是否已挂载并实际执行物理删盘（当统一引用保护未放行删除时为 `false`，仅安全保留副本）。
  final bool deletionExecuted;

  /// 被引用保护拦截的路径及原因，便于审计与测试验证。
  final Map<String, String> protectionReasons;
}
