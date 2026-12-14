import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../models/album_model.dart';
import '../models/duplicate_storage_models.dart';
import 'album_library_store.dart';
import 'media_import_service.dart';
import 'memory_interaction_store.dart';
import 'rituals_store.dart';
import 'sync/couple_space_store.dart';

export '../models/duplicate_storage_models.dart';

/// 统一引用保护查询回调：在任何物理删盘前返回当前全系统受保护路径快照。
///
/// 当 GPT 线的统一引用保护（覆盖相册、回收站、百事志、时光胶囊、共享记录、星标常驻与换机保护）
/// 就绪后，可直接通过此接口挂载为唯一权威保护源。
typedef ExternalProtectedPathsProvider = FutureOr<Set<String>> Function();

/// 统一物理删除校验回调：返回 `true` 才允许执行物理文件删除。
typedef UnifiedMediaDeletionAuthorizer =
    FutureOr<bool> Function(String candidatePath);

/// 图库原子重写与落盘委托：将 [DuplicateAlbumRewritePlan] 写入相册并确认落盘，返回是否已提交。
typedef DuplicateLibraryCommitCallback =
    Future<DuplicateLibraryCommitOutcome> Function(
      DuplicateAlbumRewritePlan plan,
    );

/// 单条多余物理文件删除委托（默认接入 `MediaImportService.instance.deleteLocalFile`）。
typedef LocalMediaFileDeleter = Future<bool> Function(String path);

/// 统一媒体文件删除引用守卫。
///
/// 严格执行 MEMORY.md 引用计数与防误删铁律：
/// - 只要还有任何公开相册、30 天回收站、百事志、时光胶囊、共享记录、星标/换机保护
///   或外部统一保护源引用该物理路径，绝不误删底层文件；
/// - 幸存主副本（`canonicalAssetPath` / `canonicalMotionVideoPath`）永久硬豁免；
/// - `assets/`、`sync://` 及任何含暗室/非私有路径特征的文件一律拒绝物理删除。
class DuplicateMediaReferenceGuard {
  const DuplicateMediaReferenceGuard({
    required this.libraryStore,
    this.ritualsStore,
    this.coupleSpaceStore,
    this.extraProtectedPathsProvider,
    this.isMigrationOrStarProtected,
    this.unifiedAuthorizer,
  });

  final AlbumLibraryStore libraryStore;
  final RitualsStore? ritualsStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final ExternalProtectedPathsProvider? extraProtectedPathsProvider;
  final bool Function(String path)? isMigrationOrStarProtected;
  final UnifiedMediaDeletionAuthorizer? unifiedAuthorizer;

  /// 采集当前全部仍被引用的公开本地媒体路径（相册、回收站、百事志、时光胶囊、共享记录与外部保护源）。
  Future<Set<String>> collectAllProtectedMediaPaths() async {
    final protected = <String>{};

    // 1. 公开相册与 30 天回收站全部活跃路径（主图、实况伴生视频、专属 BGM）
    for (final p in libraryStore.collectAllActiveMediaPaths()) {
      final norm = _normalizePathKey(p);
      if (norm.isNotEmpty) protected.add(norm);
    }

    // 2. 百事志已完成记录的 photoPathSnapshot + 时光胶囊全部附图路径
    final rituals = ritualsStore;
    if (rituals != null) {
      for (final p in rituals.collectAllReferencedMediaPaths()) {
        final norm = _normalizePathKey(p);
        if (norm.isNotEmpty) protected.add(norm);
      }
      for (final rec in rituals.bucketList.completions.values) {
        final snapshotPath = rec.photoPathSnapshot?.trim() ?? '';
        if (snapshotPath.isNotEmpty) {
          protected.add(_normalizePathKey(snapshotPath));
        }
      }
    }

    // 3. 双人共享记录（所有未彻底销毁的共享照片若仍映射到本地路径，纳入保护）
    final couple = coupleSpaceStore;
    if (couple != null) {
      final sharedPhotoIds = <String>{};
      for (final syncPhoto in couple.mergeEngine.photos.values) {
        sharedPhotoIds.add(syncPhoto.photoId);
        sharedPhotoIds.addAll(syncPhoto.aliasPhotoIds);
      }
      if (sharedPhotoIds.isNotEmpty) {
        for (final album in libraryStore.albums) {
          for (final photo in album.photos) {
            if (!sharedPhotoIds.contains(photo.id)) continue;
            if (photo.isLocalFile) {
              protected.add(_normalizePathKey(photo.assetPath));
            }
            if (photo.hasLocalMotionVideo) {
              protected.add(_normalizePathKey(photo.motionVideoPath!));
            }
          }
        }
      }
    }

    // 4. 外部统一引用保护提供者（如 GPT 线 N-11 统一后的引用保护表/换机租约保护集）
    final extra = extraProtectedPathsProvider;
    if (extra != null) {
      final extraPaths = await extra();
      for (final p in extraPaths) {
        final norm = _normalizePathKey(p);
        if (norm.isNotEmpty) protected.add(norm);
      }
    }

    return Set<String>.unmodifiable(protected);
  }

  /// 对单条候选删除路径进行全量复查，仅当全部引用严格归零且未命中任何保护规则时放行。
  Future<MediaDeletionProtectionDecision> evaluateCandidateDeletion({
    required String candidatePath,
    required Set<String> canonicalProtectedPaths,
    Set<String>? precomputedProtectedPaths,
  }) async {
    final trimmed = candidatePath.trim();
    if (trimmed.isEmpty) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'empty_path',
      );
    }
    if (trimmed.startsWith('assets/') || trimmed.startsWith('sync://')) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'virtual_or_asset_path',
      );
    }
    if (DuplicatePhotoMergeService.isVaultLikePath(trimmed)) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'vault_isolated_path',
      );
    }
    if (libraryStore.isStorageFrozen) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'storage_frozen',
      );
    }

    final normalized = _normalizePathKey(trimmed);
    for (final keep in canonicalProtectedPaths) {
      if (_normalizePathKey(keep) == normalized) {
        return const MediaDeletionProtectionDecision(
          canDelete: false,
          reason: 'canonical_survivor_original',
        );
      }
    }

    if (isMigrationOrStarProtected != null &&
        isMigrationOrStarProtected!(trimmed)) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'migration_or_star_protected',
      );
    }

    if (libraryStore.containsMediaPath(trimmed)) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'library_or_trash_referenced',
      );
    }

    final protectedPaths =
        precomputedProtectedPaths ?? await collectAllProtectedMediaPaths();
    if (protectedPaths.contains(normalized)) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'cross_module_referenced',
      );
    }

    if (unifiedAuthorizer != null) {
      final allowed = await unifiedAuthorizer!(trimmed);
      if (!allowed) {
        return const MediaDeletionProtectionDecision(
          canDelete: false,
          reason: 'unified_guard_denied',
        );
      }
    }

    return const MediaDeletionProtectionDecision(
      canDelete: true,
      reason: 'unreferenced_redundant_copy',
    );
  }
}

/// N-33 完全重复原图一键无损合并 & 相册/Top 50 空间排行核心服务。
///
/// 职责边界：
/// 1. 后台 `Isolate.run` 单趟 `O(N)` 聚合：按入库 `SHA-256` 分组、统计各册占用、最小堆求 Top 50 最大原图/实况；
/// 2. 隐私硬隔离：仅扫描公开可见 `AlbumLibraryStore.albums`，绝不触碰暗室或泄露暗室同哈希信息；
/// 3. 四阶段原子安全合并：
///    Phase 1 互动合并并 `flush(forceFullCheckpoint: true)` 落盘确认（幂等 `mergeOpId` 防重复计心）→
///    Phase 2 百事志绑定迁移并落盘确认 →
///    Phase 3 图库快照原子改写并落盘确认 →
///    Phase 4 统一引用保护全量复查后才删多余物理副本（严守 0 误删唯一原件/星标/换机/胶囊/百事志/共享引用）。
class DuplicatePhotoMergeService {
  DuplicatePhotoMergeService._();

  static final DuplicatePhotoMergeService instance =
      DuplicatePhotoMergeService._();

  static const int maxLargestFilesCount = 50;
  static const int defaultIsolateThreshold = 400;
  static const int _fallbackEstimatedPhotoBytes = 1600 * 1024;

  /// 判断路径是否带有隐私暗室特征（双重硬隔离，绝不扫描或删除任何暗室文件；热循环零分配快路径）。
  static bool isVaultLikePath(String rawPath) {
    final len = rawPath.length;
    if (len == 0) return false;
    // 快速短路：绝大多数公开路径不含 'v'/'V' 后接 'ault'，避免无意义的 trim/replaceAll/toLowerCase 分配。
    var maybeVault = false;
    for (var i = 0; i <= len - 5; i++) {
      final c = rawPath.codeUnitAt(i);
      if (c == 0x76 || c == 0x56) {
        final c1 = rawPath.codeUnitAt(i + 1) | 0x20;
        final c2 = rawPath.codeUnitAt(i + 2) | 0x20;
        final c3 = rawPath.codeUnitAt(i + 3) | 0x20;
        final c4 = rawPath.codeUnitAt(i + 4) | 0x20;
        if (c1 == 0x61 && c2 == 0x75 && c3 == 0x6c && c4 == 0x74) {
          maybeVault = true;
          break;
        }
      }
    }
    if (!maybeVault) return false;
    final normalized = rawPath.trim().replaceAll('\\', '/').toLowerCase();
    return normalized.contains('/vault/') ||
        normalized.contains('/private_vault/') ||
        normalized.contains('/user_vault/') ||
        normalized.endsWith('.wyvault') ||
        normalized.endsWith('.vault');
  }

  /// 规范化入库 `SHA-256` 哈希（纯整数零 RegExp 校验：合法 64 位小写 hex 零分配原样返回）。
  static String? normalizeSha256(String? raw) {
    if (raw == null) return null;
    final len = raw.length;
    if (len < 64) return null;
    var start = 0;
    var end = len;
    while (start < end && raw.codeUnitAt(start) <= 0x20) {
      start++;
    }
    while (end > start && raw.codeUnitAt(end - 1) <= 0x20) {
      end--;
    }
    if (end - start != 64) return null;
    var hasUpper = false;
    for (var i = start; i < end; i++) {
      final c = raw.codeUnitAt(i);
      if ((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66)) {
        continue;
      }
      if (c >= 0x41 && c <= 0x46) {
        hasUpper = true;
        continue;
      }
      return null;
    }
    final slice = (start == 0 && end == len) ? raw : raw.substring(start, end);
    return hasUpper ? slice.toLowerCase() : slice;
  }

  /// 估算单张照片的主图体积与实况伴生视频体积（零磁盘 I/O，支持测试或实机注入真实文件字节表）。
  static ({int photoBytes, int motionBytes, bool isEstimated})
  estimatePhotoBytes(
    PhotoItem photo, {
    Map<String, int>? fileSizeOverrides,
  }) {
    var isEstimated = false;
    int photoBytes;
    final overridePhoto = fileSizeOverrides?[photo.assetPath];
    if (overridePhoto != null && overridePhoto > 0) {
      photoBytes = overridePhoto;
    } else if (photo.fileSizeBytes != null && photo.fileSizeBytes! > 0) {
      photoBytes = photo.fileSizeBytes!;
    } else if (photo.isLocalFile) {
      photoBytes = _fallbackEstimatedPhotoBytes;
      isEstimated = true;
    } else {
      photoBytes = 0;
    }

    var motionBytes = 0;
    if (photo.isMotion) {
      final motionPath = photo.motionVideoPath?.trim();
      final int? overrideMotion =
          (motionPath != null &&
                  motionPath.isNotEmpty &&
                  fileSizeOverrides != null)
              ? fileSizeOverrides[motionPath]
              : null;
      if (overrideMotion != null && overrideMotion > 0) {
        motionBytes = overrideMotion;
      } else {
        final durationSec = ((photo.motionDurationMs ?? 2000) / 1000.0)
            .clamp(0.5, 10.0);
        motionBytes = (durationSec * 650 * 1024).round();
      }
    }

    return (
      photoBytes: photoBytes,
      motionBytes: motionBytes,
      isEstimated: isEstimated,
    );
  }

  /// 从公开可见图库提取轻量纯值记录（自动排除暗室与虚拟异常项）。
  static List<DuplicateScanRecord> collectPublicScanRecords({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    CoupleSpaceStore? coupleSpaceStore,
    Map<String, int>? fileSizeOverrides,
  }) {
    final sharedAlbumIds = coupleSpaceStore?.mergeEngine.albums.keys.toSet() ??
        const <String>{};
    final records = <DuplicateScanRecord>[];

    for (final album in libraryStore.albums) {
      final isShared = sharedAlbumIds.contains(album.albumId);
      for (final photo in album.photos) {
        // 隐私硬红线：任何疑似暗室路径的照片绝不纳入扫描、重复簇或空间排行。
        if (isVaultLikePath(photo.assetPath)) continue;
        final motionPath = photo.motionVideoPath?.trim();
        if (motionPath != null &&
            motionPath.isNotEmpty &&
            isVaultLikePath(motionPath)) {
          continue;
        }

        final sizes = estimatePhotoBytes(
          photo,
          fileSizeOverrides: fileSizeOverrides,
        );
        final hasVoice = interactionStore.hasVoiceNote(photo.id);
        final hearts = interactionStore.extraHeartsFor(photo.id);
        final whisperCount = interactionStore.userWhispersFor(photo.id).length;
        final favoriteBonus = interactionStore.isFavorite(photo.id) ? 10 : 0;
        final voiceBonus = hasVoice ? 25 : 0;
        final interactionScore =
            hearts + whisperCount * 5 + favoriteBonus + voiceBonus;

        records.add(
          DuplicateScanRecord(
            albumId: album.albumId,
            albumTitle: album.title,
            albumCategory: album.category,
            photoId: photo.id,
            assetPath: photo.assetPath,
            motionVideoPath:
                (motionPath != null && motionPath.isNotEmpty) ? motionPath : null,
            caption: photo.caption,
            dateLabel: photo.dateLabel,
            timeLabel: photo.timeLabel,
            createdAtMs: photo.createdAtMs,
            effectiveTakenAtMs: photo.effectiveTakenAtMs,
            sha256: normalizeSha256(photo.sha256),
            photoBytes: sizes.photoBytes,
            motionBytes: sizes.motionBytes,
            isEstimatedSize: sizes.isEstimated,
            isLocalFile: photo.isLocalFile,
            isSyncedRemoteBlob: photo.isSyncedRemoteBlob,
            isMotion: photo.isMotion,
            isLivePhoto: photo.isLivePhoto,
            hasLocalMotionVideo: photo.hasLocalMotionVideo,
            interactionScore: interactionScore,
            hasVoiceNote: hasVoice,
            isSharedAlbum: isShared,
          ),
        );
      }
    }
    return records;
  }

  /// 异步分析公开图库：大库自动切后台 `Isolate.run`，小库直接同步免去线程启动抖动。
  Future<StorageSlimAnalysisSnapshot> analyzeLibrary({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    CoupleSpaceStore? coupleSpaceStore,
    Map<String, int>? fileSizeOverrides,
    bool forceIsolate = false,
    int isolateThreshold = defaultIsolateThreshold,
  }) async {
    final records = collectPublicScanRecords(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      coupleSpaceStore: coupleSpaceStore,
      fileSizeOverrides: fileSizeOverrides,
    );
    if (records.isEmpty) {
      return StorageSlimAnalysisSnapshot.empty;
    }
    if (forceIsolate || (!kIsWeb && records.length >= isolateThreshold)) {
      try {
        return await Isolate.run(
          () => analyzeFromRecordsSync(records),
        );
      } catch (_) {
        // 极端受限测试环境下优雅回退同步单趟聚合
      }
    }
    return analyzeFromRecordsSync(records);
  }

  /// 单趟 `O(N)` 重复分组、相册空间排行与 Top 50 最大文件（最小堆，与全排序 100% 严格等价）。
  static StorageSlimAnalysisSnapshot analyzeFromRecordsSync(
    List<DuplicateScanRecord> records, {
    int topLimit = maxLargestFilesCount,
  }) {
    final stopwatch = Stopwatch()..start();
    if (records.isEmpty) {
      stopwatch.stop();
      return StorageSlimAnalysisSnapshot.empty;
    }

    final firstBySha = <String, DuplicateScanRecord>{};
    final multiBySha = <String, List<DuplicateScanRecord>>{};
    final albumAgg = <String, _MutableAlbumUsage>{};
    final physicalFileAgg = <String, _MutableLargeFile>{};
    var totalVisibleMediaBytes = 0;
    final seenMotionBytes = <String, int>{};

    for (var i = 0; i < records.length; i++) {
      final rec = records[i];
      // 1. 隐私防线兜底（零分配快路径）
      if (isVaultLikePath(rec.assetPath)) continue;

      // 2. 按 SHA-256 延迟分配分组（唯一哈希零 List 分配）
      final sha = normalizeSha256(rec.sha256);
      if (sha != null) {
        final existingMulti = multiBySha[sha];
        if (existingMulti != null) {
          existingMulti.add(rec);
        } else {
          final first = firstBySha[sha];
          if (first == null) {
            firstBySha[sha] = rec;
          } else {
            multiBySha[sha] = <DuplicateScanRecord>[first, rec];
          }
        }
      }

      // 3. 按相册统计占用（同册内相同物理路径不重复计字节）
      var agg = albumAgg[rec.albumId];
      if (agg == null) {
        agg = _MutableAlbumUsage(
          albumId: rec.albumId,
          albumTitle: rec.albumTitle,
          category: rec.albumCategory,
          isSharedAlbum: rec.isSharedAlbum,
        );
        albumAgg[rec.albumId] = agg;
      }
      agg.photoCount += 1;
      if (rec.isMotion) {
        agg.motionCount += 1;
      }
      final assetKey = _normalizePathKey(rec.assetPath);
      if (assetKey.isNotEmpty) {
        if (agg.seenAssetKeys.add(assetKey)) {
          agg.photoBytes += rec.photoBytes;
        }
      } else {
        agg.photoBytes += rec.photoBytes;
      }
      final rawMotionPath = rec.motionVideoPath;
      final motionKey = rawMotionPath != null
          ? _normalizePathKey(rawMotionPath)
          : '';
      if (rec.isMotion) {
        if (motionKey.isNotEmpty) {
          if (agg.seenMotionKeys.add(motionKey)) {
            agg.motionBytes += rec.motionBytes;
          }
        } else {
          agg.motionBytes += rec.motionBytes;
        }
      }

      // 4. 聚合全库独立物理文件（仅当同一路径被跨册复用时才懒建 Set/List，99% 独立文件零额外集合分配）
      final fileKey = assetKey.isNotEmpty
          ? assetKey
          : 'id|${rec.albumId}|${rec.photoId}';
      final existingLarge = physicalFileAgg[fileKey];
      if (existingLarge == null) {
        physicalFileAgg[fileKey] = _MutableLargeFile(
          representative: rec,
          photoBytes: rec.photoBytes,
          motionBytes: rec.motionBytes,
          isMotion: rec.isMotion,
          isLivePhoto: rec.isLivePhoto,
          isEstimatedSize: rec.isEstimatedSize,
        );
        if (assetKey.isNotEmpty) {
          totalVisibleMediaBytes += rec.photoBytes;
        }
      } else {
        if (rec.photoBytes > existingLarge.photoBytes) {
          if (assetKey.isNotEmpty) {
            totalVisibleMediaBytes += rec.photoBytes - existingLarge.photoBytes;
          }
          existingLarge.photoBytes = rec.photoBytes;
        }
        if (rec.motionBytes > existingLarge.motionBytes) {
          existingLarge.motionBytes = rec.motionBytes;
        }
        if (rec.isMotion) existingLarge.isMotion = true;
        if (rec.isLivePhoto) existingLarge.isLivePhoto = true;
        if (!rec.isEstimatedSize) existingLarge.isEstimatedSize = false;
        existingLarge.addAlbumReference(rec.albumId, rec.albumTitle);
        if (_compareRecordIdentity(rec, existingLarge.representative) < 0) {
          existingLarge.representative = rec;
        }
      }

      if (motionKey.isNotEmpty) {
        final prevM = seenMotionBytes[motionKey];
        if (prevM == null) {
          seenMotionBytes[motionKey] = rec.motionBytes;
          totalVisibleMediaBytes += rec.motionBytes;
        } else if (rec.motionBytes > prevM) {
          seenMotionBytes[motionKey] = rec.motionBytes;
          totalVisibleMediaBytes += rec.motionBytes - prevM;
        }
      }
    }

    // 构建重复组列表（仅遍历实际存在 >=2 条记录的 multiBySha）
    final duplicateGroups = <DuplicatePhotoGroup>[];
    var totalReclaimableBytes = 0;
    var totalRedundantFiles = 0;

    for (final entry in multiBySha.entries) {
      final sha = entry.key;
      final groupItems = entry.value;

      final distinctLocalAssets = <String, int>{};
      final distinctLocalMotions = <String, int>{};
      final albumCounts = <String, int>{};
      final albumIdOrder = <String>[];
      final albumTitleOrder = <String>[];
      final seenAlbumIds = <String>{};
      var hasMotion = false;

      for (final item in groupItems) {
        if (item.isMotion) hasMotion = true;
        albumCounts[item.albumId] = (albumCounts[item.albumId] ?? 0) + 1;
        if (seenAlbumIds.add(item.albumId)) {
          albumIdOrder.add(item.albumId);
          albumTitleOrder.add(item.albumTitle);
        }
        if (item.isLocalFile) {
          final key = _normalizePathKey(item.assetPath);
          if (key.isNotEmpty) {
            final prev = distinctLocalAssets[key] ?? 0;
            if (item.photoBytes > prev) {
              distinctLocalAssets[key] = item.photoBytes;
            }
          }
        }
        if (item.hasLocalMotionVideo && item.motionVideoPath != null) {
          final mKey = _normalizePathKey(item.motionVideoPath!);
          if (mKey.isNotEmpty) {
            final prevM = distinctLocalMotions[mKey] ?? 0;
            if (item.motionBytes > prevM) {
              distinctLocalMotions[mKey] = item.motionBytes;
            }
          }
        }
      }

      var sameAlbumDupCount = 0;
      for (final count in albumCounts.values) {
        if (count > 1) sameAlbumDupCount += count - 1;
      }
      final redundantAssetFiles = distinctLocalAssets.length > 1
          ? distinctLocalAssets.length - 1
          : 0;
      final redundantMotionFiles = distinctLocalMotions.length > 1
          ? distinctLocalMotions.length - 1
          : 0;
      final redundantFiles = redundantAssetFiles + redundantMotionFiles;

      // 若各册已共享同一份物理路径且任意单册内无冗余记录，说明已完成去重收敛，不再重复展示。
      if (sameAlbumDupCount == 0 && redundantFiles == 0) {
        continue;
      }

      final sortedItems = List<DuplicateScanRecord>.of(groupItems)
        ..sort(_compareCanonicalPreference);
      final canonical = sortedItems.first;

      var reclaimable = 0;
      if (distinctLocalAssets.length > 1) {
        final keepKey = _normalizePathKey(canonical.assetPath);
        var skippedOne = false;
        for (final kv in distinctLocalAssets.entries) {
          if (!skippedOne && kv.key == keepKey) {
            skippedOne = true;
            continue;
          }
          reclaimable += kv.value;
        }
        if (!skippedOne && distinctLocalAssets.isNotEmpty) {
          reclaimable -= distinctLocalAssets.values.first;
          if (reclaimable < 0) reclaimable = 0;
        }
      }
      if (distinctLocalMotions.length > 1) {
        final keepMotionKey = canonical.motionVideoPath != null
            ? _normalizePathKey(canonical.motionVideoPath!)
            : '';
        var skippedMotion = false;
        for (final kv in distinctLocalMotions.entries) {
          if (!skippedMotion &&
              keepMotionKey.isNotEmpty &&
              kv.key == keepMotionKey) {
            skippedMotion = true;
            continue;
          }
          reclaimable += kv.value;
        }
        if (!skippedMotion && distinctLocalMotions.isNotEmpty) {
          reclaimable -= distinctLocalMotions.values.first;
          if (reclaimable < 0) reclaimable = 0;
        }
      }

      final mergeOpId = buildDeterministicMergeOpId(sha, sortedItems);
      totalReclaimableBytes += reclaimable;
      totalRedundantFiles += redundantFiles;

      duplicateGroups.add(
        DuplicatePhotoGroup(
          sha256: sha,
          canonicalItem: canonical,
          items: List<DuplicateScanRecord>.unmodifiable(sortedItems),
          albumIds: List<String>.unmodifiable(albumIdOrder),
          albumTitles: List<String>.unmodifiable(albumTitleOrder),
          distinctLocalAssetPaths: List<String>.unmodifiable(
            _collectDistinctOriginalPaths(sortedItems, motion: false),
          ),
          distinctLocalMotionPaths: List<String>.unmodifiable(
            _collectDistinctOriginalPaths(sortedItems, motion: true),
          ),
          sameAlbumDuplicateCount: sameAlbumDupCount,
          redundantFileCount: redundantFiles,
          reclaimableBytes: reclaimable,
          hasMotion: hasMotion,
          deterministicMergeOpId: mergeOpId,
        ),
      );
    }

    duplicateGroups.sort((a, b) {
      final byBytes = b.reclaimableBytes.compareTo(a.reclaimableBytes);
      if (byBytes != 0) return byBytes;
      final byCount = b.itemCount.compareTo(a.itemCount);
      if (byCount != 0) return byCount;
      return a.sha256.compareTo(b.sha256);
    });

    // 相册占用排行
    var totalAlbumNominalBytes = 0;
    for (final a in albumAgg.values) {
      totalAlbumNominalBytes += a.photoBytes + a.motionBytes;
    }
    final albumRankings = albumAgg.values
        .map((a) {
          final total = a.photoBytes + a.motionBytes;
          final ratio = totalAlbumNominalBytes > 0
              ? (total / totalAlbumNominalBytes).clamp(0.0, 1.0)
              : 0.0;
          return AlbumStorageUsage(
            albumId: a.albumId,
            albumTitle: a.albumTitle,
            category: a.category,
            photoCount: a.photoCount,
            motionCount: a.motionCount,
            photoBytes: a.photoBytes,
            motionBytes: a.motionBytes,
            ratio: ratio,
            isSharedAlbum: a.isSharedAlbum,
          );
        })
        .toList(growable: false)
      ..sort((a, b) {
        final byBytes = b.totalBytes.compareTo(a.totalBytes);
        if (byBytes != 0) return byBytes;
        final byCount = b.photoCount.compareTo(a.photoCount);
        if (byCount != 0) return byCount;
        return a.albumId.compareTo(b.albumId);
      });

    // Top 50 最小堆（直接比较轻量聚合节点，仅对最终入围的 <=50 项实例化不可变视图模型）
    final allTopHeap = _TopKHeap<_MutableLargeFile>(
      capacity: topLimit,
      compareBestFirst: _compareMutableLargeFile,
    );
    final motionTopHeap = _TopKHeap<_MutableLargeFile>(
      capacity: topLimit,
      compareBestFirst: _compareMutableLargeFile,
    );

    for (final item in physicalFileAgg.values) {
      allTopHeap.offer(item);
      if (item.isMotion) {
        motionTopHeap.offer(item);
      }
    }

    LargeMediaFileEntry toLargeEntry(_MutableLargeFile item) {
      final rep = item.representative;
      final titles = item.extraAlbumTitles == null
          ? <String>[rep.albumTitle]
          : List<String>.unmodifiable(item.extraAlbumTitles!);
      return LargeMediaFileEntry(
        photoId: rep.photoId,
        albumId: rep.albumId,
        albumTitle: rep.albumTitle,
        assetPath: rep.assetPath,
        motionVideoPath: rep.motionVideoPath,
        caption: rep.caption,
        dateLabel: rep.dateLabel,
        sha256: rep.sha256,
        photoBytes: item.photoBytes,
        motionBytes: item.motionBytes,
        isMotion: item.isMotion,
        isLivePhoto: item.isLivePhoto,
        isEstimatedSize: item.isEstimatedSize,
        referencedAlbumCount: titles.length,
        referencedAlbumTitles: titles,
      );
    }

    stopwatch.stop();
    return StorageSlimAnalysisSnapshot(
      duplicateGroups: List<DuplicatePhotoGroup>.unmodifiable(duplicateGroups),
      albumRankings: List<AlbumStorageUsage>.unmodifiable(albumRankings),
      largestFiles: List<LargeMediaFileEntry>.unmodifiable(
        allTopHeap.extractSorted().map(toLargeEntry),
      ),
      largestMotionFiles: List<LargeMediaFileEntry>.unmodifiable(
        motionTopHeap.extractSorted().map(toLargeEntry),
      ),
      totalScannedPhotos: records.length,
      totalScannedAlbums: albumAgg.length,
      totalVisibleMediaBytes: totalVisibleMediaBytes,
      totalReclaimableBytes: totalReclaimableBytes,
      totalRedundantFiles: totalRedundantFiles,
      analysisDurationMicros: stopwatch.elapsedMicroseconds,
      isDarkVaultExcluded: true,
    );
  }

  /// 生成跨重启 100% 确定性的重复合并操作 ID（用于断电重跑幂等防护，杜绝重复计心）。
  static String buildDeterministicMergeOpId(
    String sha256,
    List<DuplicateScanRecord> items,
  ) {
    final keys = items
        .map((e) => '${e.albumId}:${e.photoId}')
        .toList(growable: false)
      ..sort();
    final fingerprint = _fnv1a64Hex('${sha256.toLowerCase()}|${keys.join(",")}');
    final prefix = sha256.length >= 12 ? sha256.substring(0, 12) : sha256;
    return 'dupmerge_v1_${prefix}_$fingerprint';
  }

  /// 基于重复组构建完整的合并计划（拆分为互动合并计划、百事志重绑计划、图库原子改写计划）。
  static ({
    List<DuplicateInteractionMergePlan> interactionPlans,
    DuplicateAlbumRewritePlan albumPlan,
    Map<String, String> removedToSurvivorPhotoId,
    Map<String, String> removedToAlbumId,
    Set<String> canonicalProtectedPaths,
  })
  buildMergePlan({
    required DuplicatePhotoGroup group,
    required AlbumLibraryStore libraryStore,
  }) {
    final liveByAlbum = <String, List<PhotoItem>>{};
    final targetSha = group.sha256.toLowerCase();

    for (final album in libraryStore.albums) {
      for (final photo in album.photos) {
        if (isVaultLikePath(photo.assetPath)) continue;
        if (normalizeSha256(photo.sha256) == targetSha) {
          (liveByAlbum[album.albumId] ??= <PhotoItem>[]).add(photo);
        }
      }
    }

    // 优先采用组内 canonicalItem 的有效本地路径；若已被变更则从当前活跃照片择优。
    PhotoItem? canonicalLive;
    for (final albumPhotos in liveByAlbum.values) {
      for (final p in albumPhotos) {
        if (p.id == group.canonicalItem.photoId) {
          canonicalLive = p;
          break;
        }
      }
      if (canonicalLive != null) break;
    }
    if (canonicalLive == null) {
      for (final albumPhotos in liveByAlbum.values) {
        for (final p in albumPhotos) {
          if (canonicalLive == null ||
              (p.isLocalFile && !canonicalLive.isLocalFile) ||
              (p.hasLocalMotionVideo && !canonicalLive.hasLocalMotionVideo)) {
            canonicalLive = p;
          }
        }
      }
    }

    final canonicalAssetPath =
        canonicalLive?.assetPath ?? group.canonicalItem.assetPath;

    // 保留最完整的实况伴生视频（绝不把含实况的重复组合并成静态图）
    PhotoItem? bestMotionPhoto;
    if (canonicalLive != null && canonicalLive.hasLocalMotionVideo) {
      bestMotionPhoto = canonicalLive;
    } else {
      for (final albumPhotos in liveByAlbum.values) {
        for (final p in albumPhotos) {
          if (p.hasLocalMotionVideo) {
            bestMotionPhoto = p;
            break;
          }
        }
        if (bestMotionPhoto != null) break;
      }
    }
    final canonicalMotionPath =
        bestMotionPhoto?.motionVideoPath ?? group.canonicalItem.motionVideoPath;

    final albumRewrites = <DuplicatePerAlbumRewrite>[];
    final survivorPhotoIds = <String>[];
    final perSurvivorAbsorbed = <String, List<String>>{};
    final perSurvivorExtraWhispers = <String, List<WhisperNote>>{};
    final removedToSurvivor = <String, String>{};
    final removedToAlbum = <String, String>{};
    final candidateRedundantPaths = <String>{};

    final canonicalAssetKey = _normalizePathKey(canonicalAssetPath);
    final canonicalMotionKey = canonicalMotionPath != null
        ? _normalizePathKey(canonicalMotionPath)
        : '';

    final sortedAlbumIds = liveByAlbum.keys.toList(growable: false)..sort();
    for (final albumId in sortedAlbumIds) {
      final photos = liveByAlbum[albumId]!;
      if (photos.isEmpty) continue;

      // 选择本册幸存者：若组内全局主副本在本册则优先它，否则优先本地文件 / 带实况 / 最早创建。
      PhotoItem survivor = photos.first;
      for (final candidate in photos.skip(1)) {
        if (candidate.id == canonicalLive?.id) {
          survivor = candidate;
          break;
        }
        if (survivor.id == canonicalLive?.id) continue;
        final candidateLocal = candidate.isLocalFile ? 1 : 0;
        final survivorLocal = survivor.isLocalFile ? 1 : 0;
        if (candidateLocal != survivorLocal) {
          if (candidateLocal > survivorLocal) survivor = candidate;
          continue;
        }
        final candidateMotion = candidate.hasLocalMotionVideo ? 1 : 0;
        final survivorMotion = survivor.hasLocalMotionVideo ? 1 : 0;
        if (candidateMotion != survivorMotion) {
          if (candidateMotion > survivorMotion) survivor = candidate;
          continue;
        }
        if (candidate.createdAtMs != survivor.createdAtMs) {
          if (candidate.createdAtMs < survivor.createdAtMs) survivor = candidate;
          continue;
        }
        if (candidate.id.compareTo(survivor.id) < 0) {
          survivor = candidate;
        }
      }

      survivorPhotoIds.add(survivor.id);
      final removedIds = <String>[];
      final extraWhispers = <WhisperNote>[];

      for (final photo in photos) {
        if (photo.isLocalFile &&
            _normalizePathKey(photo.assetPath) != canonicalAssetKey) {
          candidateRedundantPaths.add(photo.assetPath);
        }
        if (photo.hasLocalMotionVideo &&
            photo.motionVideoPath != null &&
            canonicalMotionKey.isNotEmpty &&
            _normalizePathKey(photo.motionVideoPath!) != canonicalMotionKey) {
          candidateRedundantPaths.add(photo.motionVideoPath!);
        }
        if (photo.id != survivor.id) {
          removedIds.add(photo.id);
          removedToSurvivor[photo.id] = survivor.id;
          removedToAlbum[photo.id] = albumId;
          if (photo.presetWhispers.isNotEmpty) {
            extraWhispers.addAll(photo.presetWhispers);
          }
        }
      }

      perSurvivorAbsorbed[survivor.id] = removedIds;
      perSurvivorExtraWhispers[survivor.id] = extraWhispers;
      albumRewrites.add(
        DuplicatePerAlbumRewrite(
          albumId: albumId,
          survivorPhotoId: survivor.id,
          removedPhotoIds: List<String>.unmodifiable(removedIds),
        ),
      );
    }

    final allGroupPhotoIds = <String>[
      for (final albumId in sortedAlbumIds)
        for (final photo in liveByAlbum[albumId]!) photo.id,
    ];
    final allGroupExtraWhispers = <WhisperNote>[
      for (final list in perSurvivorExtraWhispers.values) ...list,
    ];
    final interactionPlans = <DuplicateInteractionMergePlan>[
      for (final survivorId in survivorPhotoIds)
        () {
          final absorbed =
              perSurvivorAbsorbed[survivorId] ?? const <String>[];
          final absorbedSet = absorbed.toSet();
          final peers = allGroupPhotoIds
              .where((id) => id != survivorId && !absorbedSet.contains(id))
              .toList(growable: false);
          return DuplicateInteractionMergePlan(
            targetPhotoId: survivorId,
            absorbedPhotoIds: List<String>.unmodifiable(absorbed),
            peerPhotoIds: List<String>.unmodifiable(peers),
            extraWhispers: List<WhisperNote>.unmodifiable(allGroupExtraWhispers),
          );
        }(),
    ];

    final canonicalProtected = <String>{
      canonicalAssetPath,
      if (canonicalMotionPath != null && canonicalMotionPath.isNotEmpty)
        canonicalMotionPath,
    };

    final albumPlan = DuplicateAlbumRewritePlan(
      mergeOpId: group.deterministicMergeOpId,
      sha256: group.sha256,
      canonicalAssetPath: canonicalAssetPath,
      canonicalMotionVideoPath: canonicalMotionPath,
      canonicalMediaType: bestMotionPhoto?.mediaType,
      canonicalMotionDurationMs: bestMotionPhoto?.motionDurationMs,
      canonicalHasMotionAudio: bestMotionPhoto?.hasMotionAudio,
      canonicalMotionWidth: bestMotionPhoto?.motionWidth,
      canonicalMotionHeight: bestMotionPhoto?.motionHeight,
      canonicalMotionRotation: bestMotionPhoto?.motionRotation,
      albumRewrites: List<DuplicatePerAlbumRewrite>.unmodifiable(albumRewrites),
      candidateRedundantPaths: Set<String>.unmodifiable(
        candidateRedundantPaths,
      ),
    );

    return (
      interactionPlans: List<DuplicateInteractionMergePlan>.unmodifiable(
        interactionPlans,
      ),
      albumPlan: albumPlan,
      removedToSurvivorPhotoId: Map<String, String>.unmodifiable(
        removedToSurvivor,
      ),
      removedToAlbumId: Map<String, String>.unmodifiable(removedToAlbum),
      canonicalProtectedPaths: Set<String>.unmodifiable(canonicalProtected),
    );
  }

  /// 执行单组重复原图的四阶段原子无损合并。
  ///
  /// 必须传入 [commitLibraryRewrite] 将 [DuplicateAlbumRewritePlan] 原子持久化至 [AlbumLibraryStore]；
  /// 仅当 Phase 1（互动落盘）、Phase 2（百事志迁移落盘）、Phase 3（图库落盘）全部成功后，
  /// 若 [enablePhysicalDeletion] 为 `true`，才经 [referenceGuard] 全量复查全部引用后删除多余副本。
  Future<DuplicateMergeResult> mergeGroup({
    required DuplicatePhotoGroup group,
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required DuplicateLibraryCommitCallback commitLibraryRewrite,
    RitualsStore? ritualsStore,
    CoupleSpaceStore? coupleSpaceStore,
    DuplicateMediaReferenceGuard? referenceGuard,
    LocalMediaFileDeleter? fileDeleter,
    bool enablePhysicalDeletion = true,
  }) async {
    if (libraryStore.isStorageFrozen || interactionStore.isStorageFrozen) {
      throw StateError('Storage is frozen; duplicate merge is deferred.');
    }

    final built = buildMergePlan(group: group, libraryStore: libraryStore);
    if (built.albumPlan.albumRewrites.isEmpty) {
      return const DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 1,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        deletionExecuted: false,
      );
    }

    final alreadyAppliedInteractions = interactionStore
        .hasAppliedDuplicateMergeOp(group.deterministicMergeOpId);

    // Phase 1: 互动无损合并并强一致落盘确认（断电重试幂等，0 重复计心）。
    if (!alreadyAppliedInteractions) {
      await interactionStore.applyDuplicatePhotoInteractionMerge(
        mergeOpId: group.deterministicMergeOpId,
        plans: built.interactionPlans,
      );
    }

    // Phase 2: 百事志绑定迁移并落盘确认（若同册被移除照片绑定了恋爱小事，平滑重指到幸存项）。
    if (ritualsStore != null && built.removedToSurvivorPhotoId.isNotEmpty) {
      await _migrateBucketBindings(
        ritualsStore: ritualsStore,
        removedToSurvivorPhotoId: built.removedToSurvivorPhotoId,
        removedToAlbumId: built.removedToAlbumId,
        canonicalAssetPath: built.albumPlan.canonicalAssetPath,
      );
    }

    // Phase 3: 图库快照原子改写并落盘确认（未落盘成功前绝不进入删盘阶段）。
    final commitOutcome = await commitLibraryRewrite(built.albumPlan);
    if (!commitOutcome.committed) {
      throw StateError(
        'Library snapshot did not commit for mergeOpId=${group.deterministicMergeOpId}',
      );
    }

    // Phase 4: 统一引用保护全量复查后再安全删盘（仅在显式允许物理删除时执行）。
    var deletedFiles = 0;
    var protectedSkipped = 0;
    var failedDeletes = 0;
    final protectionReasons = <String, String>{};

    if (enablePhysicalDeletion &&
        built.albumPlan.candidateRedundantPaths.isNotEmpty) {
      final guard =
          referenceGuard ??
          DuplicateMediaReferenceGuard(
            libraryStore: libraryStore,
            ritualsStore: ritualsStore,
            coupleSpaceStore: coupleSpaceStore,
          );
      final protectedSnapshot = await guard.collectAllProtectedMediaPaths();
      final deleteFn =
          fileDeleter ?? MediaImportService.instance.deleteLocalFile;

      for (final path in built.albumPlan.candidateRedundantPaths) {
        final decision = await guard.evaluateCandidateDeletion(
          candidatePath: path,
          canonicalProtectedPaths: built.canonicalProtectedPaths,
          precomputedProtectedPaths: protectedSnapshot,
        );
        if (!decision.canDelete) {
          protectedSkipped += 1;
          protectionReasons[path] = decision.reason;
          continue;
        }
        bool deleted = false;
        try {
          deleted = await deleteFn(path);
        } catch (_) {
          deleted = false;
        }
        if (deleted) {
          deletedFiles += 1;
        } else {
          failedDeletes += 1;
        }
      }
    } else if (!enablePhysicalDeletion &&
        built.albumPlan.candidateRedundantPaths.isNotEmpty) {
      protectedSkipped = built.albumPlan.candidateRedundantPaths.length;
      for (final path in built.albumPlan.candidateRedundantPaths) {
        protectionReasons[path] = 'physical_deletion_deferred_pending_guard';
      }
    }

    final actuallyReclaimed = deletedFiles > 0 ? group.reclaimableBytes : 0;
    return DuplicateMergeResult(
      mergedGroupCount: 1,
      skippedAlreadyMergedCount:
          (alreadyAppliedInteractions &&
                  commitOutcome.convergedPhotoCount == 0 &&
                  commitOutcome.removedSameAlbumCount == 0)
              ? 1
              : 0,
      convergedCrossAlbumPhotoCount: commitOutcome.convergedPhotoCount,
      removedSameAlbumPhotoCount: commitOutcome.removedSameAlbumCount,
      deletedPhysicalFileCount: deletedFiles,
      protectedSkippedFileCount: protectedSkipped,
      failedPhysicalDeleteCount: failedDeletes,
      reclaimedBytes: actuallyReclaimed,
      deletionExecuted: enablePhysicalDeletion,
      protectionReasons: Map<String, String>.unmodifiable(protectionReasons),
    );
  }

  /// 批量合并多组重复原图（支持百组合并分片让出事件循环，保持前台 120Hz 响应不卡死）。
  Future<DuplicateMergeResult> mergeGroups({
    required List<DuplicatePhotoGroup> groups,
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required DuplicateLibraryCommitCallback commitLibraryRewrite,
    RitualsStore? ritualsStore,
    CoupleSpaceStore? coupleSpaceStore,
    DuplicateMediaReferenceGuard? referenceGuard,
    LocalMediaFileDeleter? fileDeleter,
    bool enablePhysicalDeletion = true,
    void Function(int completed, int total)? onProgress,
    bool Function()? isCancelled,
    int yieldEvery = 4,
  }) async {
    var mergedGroups = 0;
    var skippedAlready = 0;
    var convergedPhotos = 0;
    var removedSameAlbum = 0;
    var deletedFiles = 0;
    var protectedSkipped = 0;
    var failedDeletes = 0;
    var reclaimedBytes = 0;
    final allReasons = <String, String>{};

    final total = groups.length;
    for (var i = 0; i < total; i++) {
      if (isCancelled?.call() == true) break;
      final res = await mergeGroup(
        group: groups[i],
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        commitLibraryRewrite: commitLibraryRewrite,
        ritualsStore: ritualsStore,
        coupleSpaceStore: coupleSpaceStore,
        referenceGuard: referenceGuard,
        fileDeleter: fileDeleter,
        enablePhysicalDeletion: enablePhysicalDeletion,
      );
      mergedGroups += res.mergedGroupCount;
      skippedAlready += res.skippedAlreadyMergedCount;
      convergedPhotos += res.convergedCrossAlbumPhotoCount;
      removedSameAlbum += res.removedSameAlbumPhotoCount;
      deletedFiles += res.deletedPhysicalFileCount;
      protectedSkipped += res.protectedSkippedFileCount;
      failedDeletes += res.failedPhysicalDeleteCount;
      reclaimedBytes += res.reclaimedBytes;
      allReasons.addAll(res.protectionReasons);
      onProgress?.call(i + 1, total);

      // 每批处理若干组后让出一次事件循环，防止百组合并期间主线程长帧卡顿。
      if (yieldEvery > 0 && (i + 1) % yieldEvery == 0 && i + 1 < total) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    return DuplicateMergeResult(
      mergedGroupCount: mergedGroups,
      skippedAlreadyMergedCount: skippedAlready,
      convergedCrossAlbumPhotoCount: convergedPhotos,
      removedSameAlbumPhotoCount: removedSameAlbum,
      deletedPhysicalFileCount: deletedFiles,
      protectedSkippedFileCount: protectedSkipped,
      failedPhysicalDeleteCount: failedDeletes,
      reclaimedBytes: reclaimedBytes,
      deletionExecuted: enablePhysicalDeletion,
      protectionReasons: Map<String, String>.unmodifiable(allReasons),
    );
  }

  Future<void> _migrateBucketBindings({
    required RitualsStore ritualsStore,
    required Map<String, String> removedToSurvivorPhotoId,
    required Map<String, String> removedToAlbumId,
    required String canonicalAssetPath,
  }) async {
    final completions = ritualsStore.bucketList.completions;
    if (completions.isEmpty) return;

    for (final rec in completions.values.toList(growable: false)) {
      final boundPhotoId = rec.photoId?.trim() ?? '';
      if (boundPhotoId.isEmpty) continue;
      final survivorId = removedToSurvivorPhotoId[boundPhotoId];
      if (survivorId == null) continue;

      final existingBinding = ritualsStore.findItemBoundToPhoto(
        survivorId,
        excludeItemId: rec.itemId,
      );
      final nextPhotoId = existingBinding == null ? survivorId : boundPhotoId;
      final nextAlbumId = removedToAlbumId[boundPhotoId] ?? rec.albumId;

      await ritualsStore.completeBucketItem(
        itemId: rec.itemId,
        photoId: nextPhotoId,
        albumId: nextAlbumId,
        photoPathSnapshot: canonicalAssetPath,
        note: rec.note,
        completedAtMs: rec.completedAtMs,
        completedDayKey: rec.completedDayKey,
        isLiveOnSite: rec.isLiveOnSite,
        locationLabel: rec.locationLabel,
      );
    }
  }

  static List<String> _collectDistinctOriginalPaths(
    List<DuplicateScanRecord> items, {
    required bool motion,
  }) {
    final seen = <String>{};
    final result = <String>[];
    for (final item in items) {
      final path = motion
          ? (item.hasLocalMotionVideo ? item.motionVideoPath?.trim() : null)
          : (item.isLocalFile ? item.assetPath.trim() : null);
      if (path == null || path.isEmpty) continue;
      final key = _normalizePathKey(path);
      if (key.isNotEmpty && seen.add(key)) {
        result.add(path);
      }
    }
    return result;
  }

  static int _compareCanonicalPreference(
    DuplicateScanRecord a,
    DuplicateScanRecord b,
  ) {
    // 1. 本地真实原件优先于远端 sync:// 或 assets/
    final localCmp = (b.isLocalFile ? 1 : 0).compareTo(a.isLocalFile ? 1 : 0);
    if (localCmp != 0) return localCmp;
    // 2. 带本地实况伴生视频优先
    final motionCmp = (b.hasLocalMotionVideo ? 1 : 0).compareTo(
      a.hasLocalMotionVideo ? 1 : 0,
    );
    if (motionCmp != 0) return motionCmp;
    // 3. 有留声 / 互动更丰富优先
    final voiceCmp = (b.hasVoiceNote ? 1 : 0).compareTo(a.hasVoiceNote ? 1 : 0);
    if (voiceCmp != 0) return voiceCmp;
    final scoreCmp = b.interactionScore.compareTo(a.interactionScore);
    if (scoreCmp != 0) return scoreCmp;
    // 4. 创建时间更早优先（保持稳定主副本）
    final createdCmp = a.createdAtMs.compareTo(b.createdAtMs);
    if (createdCmp != 0) return createdCmp;
    // 5. 确定性字典序兜底
    return _compareRecordIdentity(a, b);
  }

  static int _compareRecordIdentity(
    DuplicateScanRecord a,
    DuplicateScanRecord b,
  ) {
    final byAlbum = a.albumId.compareTo(b.albumId);
    if (byAlbum != 0) return byAlbum;
    final byPhoto = a.photoId.compareTo(b.photoId);
    if (byPhoto != 0) return byPhoto;
    return a.assetPath.compareTo(b.assetPath);
  }

  static int _compareMutableLargeFile(
    _MutableLargeFile a,
    _MutableLargeFile b,
  ) {
    final totalA = a.photoBytes + a.motionBytes;
    final totalB = b.photoBytes + b.motionBytes;
    final byTotal = totalB.compareTo(totalA);
    if (byTotal != 0) return byTotal;
    final byPhoto = a.representative.photoId.compareTo(
      b.representative.photoId,
    );
    if (byPhoto != 0) return byPhoto;
    final byAlbum = a.representative.albumId.compareTo(
      b.representative.albumId,
    );
    if (byAlbum != 0) return byAlbum;
    return a.representative.assetPath.compareTo(b.representative.assetPath);
  }

  static String _fnv1a64Hex(String input) {
    // 使用纯 32 位安全位运算构造双 32-bit FNV-1a 拼接，确保 Dart VM 与 Web 行为 100% 一致。
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (var i = 0; i < input.length; i++) {
      final unit = input.codeUnitAt(i);
      h1 ^= unit & 0xFF;
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 ^= (unit >> 8) ^ (i & 0xFF);
      h2 = (h2 * 0x01000193) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }
}

String _normalizePathKey(String raw) {
  final len = raw.length;
  if (len == 0) return '';
  final needsTrim =
      raw.codeUnitAt(0) <= 0x20 || raw.codeUnitAt(len - 1) <= 0x20;
  final s = needsTrim ? raw.trim() : raw;
  if (s.isEmpty) return '';
  return s.contains('\\') ? s.replaceAll('\\', '/') : s;
}

class _MutableAlbumUsage {
  _MutableAlbumUsage({
    required this.albumId,
    required this.albumTitle,
    required this.category,
    required this.isSharedAlbum,
  });

  final String albumId;
  final String albumTitle;
  final String category;
  final bool isSharedAlbum;
  final Set<String> seenAssetKeys = <String>{};
  final Set<String> seenMotionKeys = <String>{};
  int photoCount = 0;
  int motionCount = 0;
  int photoBytes = 0;
  int motionBytes = 0;
}

class _MutableLargeFile {
  _MutableLargeFile({
    required this.representative,
    required this.photoBytes,
    required this.motionBytes,
    required this.isMotion,
    required this.isLivePhoto,
    required this.isEstimatedSize,
  });

  DuplicateScanRecord representative;
  int photoBytes;
  int motionBytes;
  bool isMotion;
  bool isLivePhoto;
  bool isEstimatedSize;
  Set<String>? _extraAlbumIds;
  List<String>? extraAlbumTitles;

  void addAlbumReference(String albumId, String albumTitle) {
    if (_extraAlbumIds == null) {
      if (albumId == representative.albumId) return;
      _extraAlbumIds = <String>{representative.albumId, albumId};
      extraAlbumTitles = <String>[representative.albumTitle, albumTitle];
      return;
    }
    if (_extraAlbumIds!.add(albumId)) {
      extraAlbumTitles!.add(albumTitle);
    }
  }
}

/// 固定容量 Top-K 堆（堆顶维护当前已入选集合中的最末位，单趟 `O(N log K)`，结果与全排序前 K 项严格一致）。
class _TopKHeap<T> {
  _TopKHeap({required this.capacity, required this.compareBestFirst});

  final int capacity;

  /// 返回 `< 0` 表示 `a` 排在 `b` 前面（更优）。
  final int Function(T a, T b) compareBestFirst;
  final List<T> _heap = <T>[];

  void offer(T item) {
    if (capacity <= 0) return;
    if (_heap.length < capacity) {
      _heap.add(item);
      _siftUp(_heap.length - 1);
      return;
    }
    // 仅当新元素严格优于当前第 K 名（堆顶）时替换并下沉。
    if (compareBestFirst(item, _heap[0]) < 0) {
      _heap[0] = item;
      _siftDown(0);
    }
  }

  List<T> extractSorted() {
    final result = List<T>.of(_heap)..sort(compareBestFirst);
    return result;
  }

  // 堆序：更差的元素（compareBestFirst(a, b) > 0）浮在堆顶。
  void _siftUp(int index) {
    var i = index;
    while (i > 0) {
      final parent = (i - 1) >> 1;
      if (compareBestFirst(_heap[i], _heap[parent]) > 0) {
        final tmp = _heap[i];
        _heap[i] = _heap[parent];
        _heap[parent] = tmp;
        i = parent;
      } else {
        break;
      }
    }
  }

  void _siftDown(int index) {
    var i = index;
    final length = _heap.length;
    while (true) {
      final left = (i << 1) + 1;
      final right = left + 1;
      var worst = i;
      if (left < length && compareBestFirst(_heap[left], _heap[worst]) > 0) {
        worst = left;
      }
      if (right < length && compareBestFirst(_heap[right], _heap[worst]) > 0) {
        worst = right;
      }
      if (worst == i) break;
      final tmp = _heap[i];
      _heap[i] = _heap[worst];
      _heap[worst] = tmp;
      i = worst;
    }
  }
}
