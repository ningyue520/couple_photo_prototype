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
    this.candidateExpectedDigests = const <String, String>{},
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
  final Map<String, String> candidateExpectedDigests;
  final List<DuplicatePerAlbumRewrite> albumRewrites;
  final Set<String> candidateRedundantPaths;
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

  /// 若非空，则将该册幸存者实况伴生收敛至此路径；若为空，则保留幸存者原有实况绑定（防跨册异实况互相覆盖）。
  final String? targetMotionVideoPath;
  final String? targetMediaType;
  final int? targetMotionDurationMs;
  final bool? targetHasMotionAudio;
  final int? targetMotionWidth;
  final int? targetMotionHeight;
  final int? targetMotionRotation;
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
