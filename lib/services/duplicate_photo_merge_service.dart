import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../models/album_model.dart';
import '../models/duplicate_storage_models.dart';
import 'album_library_store.dart';
import 'duplicate_photo_merge_guard.dart';
import 'duplicate_photo_merge_verifier.dart';
import 'memory_interaction_store.dart';
import 'rituals_store.dart';
import 'sync/couple_space_store.dart';

export '../models/duplicate_storage_models.dart';
export 'duplicate_photo_merge_guard.dart';
export 'duplicate_photo_merge_verifier.dart';

part 'duplicate_photo_merge_analyzer.dart';

/// N-33 完全重复原图一键无损合并 & 相册/Top 50 空间排行核心服务。
///
/// 职责边界：
/// 1. 后台 `Isolate.run` 单趟 `O(N)` 聚合：按入库 `SHA-256` 分组、统计各册实测/估值占用、最小堆求 Top 50；
/// 2. 隐私硬隔离：扫描、建计划与删前统一复用 [LibraryQuerySelector.isPublicSafeAssetPath]，原图与实况伴生均校验；
/// 3. 四阶段原子安全合并：
///    Phase 0 固定成员漂移检查 + 流式 SHA-256 核验主图与实况视频健康度 + 改写前采集星标/换机保护 →
///    Phase 1 互动合并并 `flush(forceFullCheckpoint: true)` 落盘确认（幂等 `mergeOpId` 防重复计心）→
///    Phase 2 百事志绑定迁移并落盘确认 →
///    Phase 3 图库快照原子改写并落盘确认（提交前二次核对幸存者与成员未漂移）→
///    Phase 4 强制统一授权 + 删前复验幸存者与候选摘要 + 逐文件实测字节累加。
class DuplicatePhotoMergeService {
  DuplicatePhotoMergeService._();

  static final DuplicatePhotoMergeService instance =
      DuplicatePhotoMergeService._();

  static const int maxLargestFilesCount = 50;
  static const int defaultIsolateThreshold = 400;
  static const int _fallbackEstimatedPhotoBytes = 1600 * 1024;

  /// 判断路径是否属于公开安全媒体路径（统一复用 [LibraryQuerySelector.isPublicSafeAssetPath]，带热循环零分配快路径）。
  static bool isPublicSafeMediaPath(String rawPath) {
    final len = rawPath.length;
    if (len == 0) return false;
    // 快速短路：暗室/密文特征均含字母 v/V（vault/vault_media/vault_thumbs/vault_staging/decoy_vault/.wyv/.wyvm/.wyvault/.vault），
    // 路径穿越含 ".."，空白路径需 trim 校验。命中任一特征即委托 LibraryQuerySelector 完整判定。
    var needsFullCheck =
        rawPath.codeUnitAt(0) <= 0x20 || rawPath.codeUnitAt(len - 1) <= 0x20;
    if (!needsFullCheck) {
      for (var i = 0; i < len; i++) {
        final c = rawPath.codeUnitAt(i);
        if (c == 0x76 || c == 0x56) {
          needsFullCheck = true;
          break;
        }
        if (c == 0x2E && i + 1 < len && rawPath.codeUnitAt(i + 1) == 0x2E) {
          needsFullCheck = true;
          break;
        }
      }
    }
    if (!needsFullCheck) return true;
    return LibraryQuerySelector.isPublicSafeAssetPath(rawPath);
  }

  /// 判断路径是否带有隐私暗室或非公开路径特征（与 [LibraryQuerySelector.isPublicSafeAssetPath] 100% 统一）。
  static bool isVaultLikePath(String rawPath) {
    if (rawPath.trim().isEmpty) return false;
    return !isPublicSafeMediaPath(rawPath);
  }

  /// 校验单张照片的主图与实况伴生路径是否全部属于公开安全路径。
  static bool isPhotoPublicSafe(PhotoItem photo) {
    if (!isPublicSafeMediaPath(photo.assetPath)) return false;
    final motionPath = photo.motionVideoPath?.trim();
    if (motionPath != null &&
        motionPath.isNotEmpty &&
        !isPublicSafeMediaPath(motionPath)) {
      return false;
    }
    return true;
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

  /// 计算单张照片的主图与实况伴生体积，并明确区分实测值与估值（R7）。
  static ({
    int photoBytes,
    int motionBytes,
    bool isEstimated,
    bool isPhotoEstimated,
    bool isMotionEstimated,
  })
  estimatePhotoBytes(
    PhotoItem photo, {
    Map<String, int>? fileSizeOverrides,
  }) {
    var isPhotoEstimated = false;
    int photoBytes;
    final overridePhoto = fileSizeOverrides?[photo.assetPath];
    if (overridePhoto != null && overridePhoto > 0) {
      photoBytes = overridePhoto;
    } else if (photo.fileSizeBytes != null && photo.fileSizeBytes! > 0) {
      photoBytes = photo.fileSizeBytes!;
    } else if (photo.isLocalFile) {
      photoBytes = _fallbackEstimatedPhotoBytes;
      isPhotoEstimated = true;
    } else {
      photoBytes = 0;
    }

    var motionBytes = 0;
    var isMotionEstimated = false;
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
        isMotionEstimated = true;
      }
    }

    return (
      photoBytes: photoBytes,
      motionBytes: motionBytes,
      isEstimated: isPhotoEstimated || isMotionEstimated,
      isPhotoEstimated: isPhotoEstimated,
      isMotionEstimated: isMotionEstimated,
    );
  }

  /// 从公开可见图库提取轻量纯值记录（原图与伴生均严格按统一公开路径规则过滤）。
  static List<DuplicateScanRecord> collectPublicScanRecords({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    CoupleSpaceStore? coupleSpaceStore,
    Map<String, int>? fileSizeOverrides,
  }) {
    final sharedAlbumIds = coupleSpaceStore?.mergeEngine.albums.keys.toSet() ??
        const <String>{};
    final hiddenIds = libraryStore.hiddenSearchIds;
    final records = <DuplicateScanRecord>[];

    for (final album in libraryStore.albums) {
      final isShared = sharedAlbumIds.contains(album.albumId);
      for (final photo in album.photos) {
        if (hiddenIds.contains(photo.id) || !isPhotoPublicSafe(photo)) continue;
        final motionPath = photo.motionVideoPath?.trim();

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
            isPhotoSizeEstimated: sizes.isPhotoEstimated,
            isMotionSizeEstimated: sizes.isMotionEstimated,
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
    final capturedRevision = libraryStore.libraryRevision;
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
          () => analyzeFromRecordsSync(
            records,
            capturedLibraryRevision: capturedRevision,
          ),
        );
      } catch (_) {
        // 受限测试环境下回退同步单趟聚合
      }
    }
    return analyzeFromRecordsSync(
      records,
      capturedLibraryRevision: capturedRevision,
    );
  }

  /// 单趟 `O(N)` 重复分组、相册空间排行与 Top 50 最大文件（实测字节与估值单列）。
  static StorageSlimAnalysisSnapshot analyzeFromRecordsSync(
    List<DuplicateScanRecord> records, {
    int topLimit = maxLargestFilesCount,
    int? capturedLibraryRevision,
  }) => _runAnalyzeFromRecordsSync(
    records,
    topLimit: topLimit,
    capturedLibraryRevision: capturedLibraryRevision,
  );

  /// 生成同一重复组的成员指纹键（不含幸存者，用于 R5 跨幸存者检测历史互动合并记录）。
  static String buildDuplicateGroupKey(
    String sha256,
    Iterable<DuplicateScanRecord> items,
  ) {
    final keys = items
        .map((e) => '${e.albumId}:${e.photoId}')
        .toList(growable: false)
      ..sort();
    final fingerprint = _fnv1a64Hex('${sha256.toLowerCase()}|${keys.join(",")}');
    final prefix = sha256.length >= 12 ? sha256.substring(0, 12) : sha256;
    return 'dupgroup_v1_${prefix}_$fingerprint';
  }

  /// 生成跨重启 100% 确定性的重复合并操作 ID（R5：必须包含本次各册幸存者，杜绝换幸存者误判幂等）。
  static String buildDeterministicMergeOpId(
    String sha256,
    List<DuplicateScanRecord> items, {
    Map<String, String>? survivorByAlbum,
  }) {
    final keys = List<String>.generate(
      items.length,
      (i) => '${items[i].albumId}:${items[i].photoId}',
      growable: false,
    );
    if (keys.length > 1) keys.sort();
    final resolvedSurvivors = survivorByAlbum ?? _inferDefaultSurvivors(items);
    final survivorPairs = <String>[
      for (final e in resolvedSurvivors.entries) '${e.key}=${e.value}',
    ];
    if (survivorPairs.length > 1) survivorPairs.sort();
    final fingerprint = _fnv1a64Hex(
      '${sha256.toLowerCase()}|${keys.join(",")}|${survivorPairs.join(",")}',
    );
    final prefix = sha256.length >= 12 ? sha256.substring(0, 12) : sha256;
    return 'dupmerge_v2_${prefix}_$fingerprint';
  }

  static Map<String, String> _inferDefaultSurvivors(
    List<DuplicateScanRecord> items,
  ) {
    final len = items.length;
    if (len == 0) return const <String, String>{};
    final canonicalId = items[0].photoId;
    final bestByAlbum = <String, DuplicateScanRecord>{};
    for (var i = 0; i < len; i++) {
      final c = items[i];
      final existing = bestByAlbum[c.albumId];
      if (existing == null) {
        bestByAlbum[c.albumId] = c;
        continue;
      }
      if (existing.photoId == canonicalId) continue;
      if (c.photoId == canonicalId) {
        bestByAlbum[c.albumId] = c;
        continue;
      }
      final cM = c.hasLocalMotionVideo ? 1 : 0;
      final sM = existing.hasLocalMotionVideo ? 1 : 0;
      if (cM != sM) {
        if (cM > sM) bestByAlbum[c.albumId] = c;
        continue;
      }
      if (c.createdAtMs != existing.createdAtMs) {
        if (c.createdAtMs < existing.createdAtMs) bestByAlbum[c.albumId] = c;
        continue;
      }
      if (c.photoId.compareTo(existing.photoId) < 0) {
        bestByAlbum[c.albumId] = c;
      }
    }
    return <String, String>{
      for (final e in bestByAlbum.entries) e.key: e.value.photoId,
    };
  }

  /// 基于本次确认的公开成员构建合并计划（限定于 [group.items] 成员，绝不盲扫全库引入暗室或漂移新成员）。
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
    final hiddenIds = libraryStore.hiddenSearchIds;
    if (group.items.any((photo) => hiddenIds.contains(photo.photoId))) {
      throw StateError('Photo visibility changed before merge.');
    }
    final targetSha = group.sha256.toLowerCase();
    final allowedIdsByAlbum = <String, Set<String>>{};
    for (final rec in group.items) {
      if (!isPublicSafeMediaPath(rec.assetPath)) continue;
      if (rec.motionVideoPath != null &&
          rec.motionVideoPath!.trim().isNotEmpty &&
          !isPublicSafeMediaPath(rec.motionVideoPath!)) {
        continue;
      }
      (allowedIdsByAlbum[rec.albumId] ??= <String>{}).add(rec.photoId);
    }

    final liveByAlbum = <String, List<PhotoItem>>{};
    for (final album in libraryStore.albums) {
      final allowedIds = allowedIdsByAlbum[album.albumId];
      if (allowedIds == null || allowedIds.isEmpty) continue;
      for (final photo in album.photos) {
        if (!allowedIds.contains(photo.id)) continue;
        if (!isPhotoPublicSafe(photo)) continue;
        if (normalizeSha256(photo.sha256) == targetSha) {
          (liveByAlbum[album.albumId] ??= <PhotoItem>[]).add(photo);
        }
      }
    }

    final assembled = _assemblePlansFromLiveMembers(
      group: group,
      liveByAlbum: liveByAlbum,
      expectedLibraryRevision: libraryStore.libraryRevision,
      verifiedAssets: const <String, VerifiedMediaFile>{},
      verifiedMotions: const <String, VerifiedMediaFile>{},
      requireVerifiedHealthy: false,
    );
    return (
      interactionPlans: assembled.interactionPlans,
      albumPlan: assembled.albumPlan,
      removedToSurvivorPhotoId: assembled.removedToSurvivorPhotoId,
      removedToAlbumId: assembled.removedToAlbumId,
      canonicalProtectedPaths: assembled.canonicalProtectedPaths,
    );
  }

  static bool _isMotionUnreadableOrUncertain(VerifiedMediaFile? mv) {
    if (mv == null) return true;
    if (mv.isHealthy && mv.sha256 != null) return false;
    return !(mv.confirmedAbsent &&
        !mv.exists &&
        mv.failureReason == 'file_confirmed_absent');
  }

  /// 异步流式核验并构建合并计划（R1 主图流式验真 + R2 实况视频独立摘要验真 + R3 公开路径 + R5 固定成员防漂移）。
  static Future<
    ({
      bool abortedDueToDrift,
      String? driftReason,
      bool skippedInvalidCanonical,
      bool skippedMotionConflict,
      String? skipReason,
      List<DuplicateInteractionMergePlan> interactionPlans,
      DuplicateAlbumRewritePlan? albumPlan,
      Map<String, String> survivorByAlbum,
      Map<String, String> removedToSurvivorPhotoId,
      Map<String, String> removedToAlbumId,
      Set<String> canonicalProtectedPaths,
      Map<String, VerifiedMediaFile> verifiedAssets,
      Map<String, VerifiedMediaFile> verifiedMotions,
      String? canonicalMotionVideoSha,
      Map<String, String> allMemberPaths,
    })
  >
  _buildVerifiedMergePlan({
    required DuplicatePhotoGroup group,
    required AlbumLibraryStore libraryStore,
    required LocalMediaFileVerifier fileVerifier,
    required bool hasPriorGroupInteractionRecord,
  }) async {
    final targetSha = group.sha256.toLowerCase();
    final hiddenIds = libraryStore.hiddenSearchIds;
    final expectedByAlbum = <String, Set<String>>{};
    for (final rec in group.items) {
      if (!isPublicSafeMediaPath(rec.assetPath)) continue;
      if (rec.motionVideoPath != null &&
          rec.motionVideoPath!.trim().isNotEmpty &&
          !isPublicSafeMediaPath(rec.motionVideoPath!)) {
        continue;
      }
      (expectedByAlbum[rec.albumId] ??= <String>{}).add(rec.photoId);
    }

    final liveByAlbum = <String, List<PhotoItem>>{};
    final allMemberPaths = <String, String>{};
    var hasUnexpectedNewMember = false;
    var missingExpectedMember = false;
    var canonicalStillPresent = false;

    for (final entry in expectedByAlbum.entries) {
      final album = libraryStore.albumById(entry.key);
      if (album == null) {
        missingExpectedMember = true;
        continue;
      }
      final expectedIds = entry.value;
      final matched = <PhotoItem>[];
      final foundIds = <String>{};

      for (final photo in album.photos) {
        if (hiddenIds.contains(photo.id)) continue;
        if (!isPhotoPublicSafe(photo)) continue;
        if (normalizeSha256(photo.sha256) != targetSha) continue;
        if (expectedIds.contains(photo.id)) {
          matched.add(photo);
          foundIds.add(photo.id);
          if (photo.id == group.canonicalItem.photoId) {
            canonicalStillPresent = true;
          }
          if (photo.isLocalFile) {
            allMemberPaths[normalizeDuplicatePathKey(photo.assetPath)] =
                photo.assetPath;
          }
          if (photo.hasLocalMotionVideo && photo.motionVideoPath != null) {
            allMemberPaths[normalizeDuplicatePathKey(photo.motionVideoPath!)] =
                photo.motionVideoPath!;
          }
        } else {
          // R5：受影响相册内出现了不在原固定成员中的同 SHA 新照片（成员漂移）
          hasUnexpectedNewMember = true;
        }
      }

      if (foundIds.length != expectedIds.length) {
        missingExpectedMember = true;
      }
      if (matched.isNotEmpty) {
        liveByAlbum[album.albumId] = matched;
      }
    }

    // 检查是否已完全收敛（重复调用幂等）
    final isAlreadyConverged =
        !hasUnexpectedNewMember &&
        liveByAlbum.values.every((list) => list.length <= 1) &&
        liveByAlbum.values
                .expand((list) => list)
                .map((p) => normalizeDuplicatePathKey(p.assetPath))
                .toSet()
                .length <=
            1;

    if (hasUnexpectedNewMember) {
      return (
        abortedDueToDrift: true,
        driftReason: 'unexpected_new_same_sha_member_detected',
        skippedInvalidCanonical: false,
        skippedMotionConflict: false,
        skipReason: 'unexpected_new_same_sha_member_detected',
        interactionPlans: const <DuplicateInteractionMergePlan>[],
        albumPlan: null,
        survivorByAlbum: const <String, String>{},
        removedToSurvivorPhotoId: const <String, String>{},
        removedToAlbumId: const <String, String>{},
        canonicalProtectedPaths: const <String>{},
        verifiedAssets: const <String, VerifiedMediaFile>{},
        verifiedMotions: const <String, VerifiedMediaFile>{},
        canonicalMotionVideoSha: null,
        allMemberPaths: allMemberPaths,
      );
    }

    if (missingExpectedMember &&
        !(hasPriorGroupInteractionRecord && isAlreadyConverged)) {
      return (
        abortedDueToDrift: true,
        driftReason: canonicalStillPresent
            ? 'expected_member_missing_or_moved'
            : 'expected_canonical_survivor_missing',
        skippedInvalidCanonical: false,
        skippedMotionConflict: false,
        skipReason: canonicalStillPresent
            ? 'expected_member_missing_or_moved'
            : 'expected_canonical_survivor_missing',
        interactionPlans: const <DuplicateInteractionMergePlan>[],
        albumPlan: null,
        survivorByAlbum: const <String, String>{},
        removedToSurvivorPhotoId: const <String, String>{},
        removedToAlbumId: const <String, String>{},
        canonicalProtectedPaths: const <String>{},
        verifiedAssets: const <String, VerifiedMediaFile>{},
        verifiedMotions: const <String, VerifiedMediaFile>{},
        canonicalMotionVideoSha: null,
        allMemberPaths: allMemberPaths,
      );
    }

    // R1：流式核验组内所有本地主图的真实存在性、可读性、长度与 SHA-256
    final verifiedAssets = <String, VerifiedMediaFile>{};
    final verifiedMotions = <String, VerifiedMediaFile>{};
    for (final photos in liveByAlbum.values) {
      for (final photo in photos) {
        if (photo.isLocalFile) {
          final key = normalizeDuplicatePathKey(photo.assetPath);
          if (key.isNotEmpty && !verifiedAssets.containsKey(key)) {
            verifiedAssets[key] = await fileVerifier(photo.assetPath);
          }
        }
        if (photo.hasLocalMotionVideo && photo.motionVideoPath != null) {
          final mPath = photo.motionVideoPath!.trim();
          final mKey = normalizeDuplicatePathKey(mPath);
          if (mKey.isNotEmpty && !verifiedMotions.containsKey(mKey)) {
            verifiedMotions[mKey] = await fileVerifier(mPath);
          }
        }
      }
    }

    // R1：核验组内是否至少存在一份健康且摘要严格等于 targetSha 的主图
    var hasHealthyCanonicalAsset = false;
    for (final photos in liveByAlbum.values) {
      for (final photo in photos) {
        if (!photo.isLocalFile) continue;
        final v = verifiedAssets[normalizeDuplicatePathKey(photo.assetPath)];
        if (v != null && v.isHealthy && v.sha256 == targetSha) {
          hasHealthyCanonicalAsset = true;
          break;
        }
      }
      if (hasHealthyCanonicalAsset) break;
    }

    if (!hasHealthyCanonicalAsset) {
      return (
        abortedDueToDrift: false,
        driftReason: null,
        skippedInvalidCanonical: true,
        skippedMotionConflict: false,
        skipReason: 'no_healthy_canonical_asset',
        interactionPlans: const <DuplicateInteractionMergePlan>[],
        albumPlan: null,
        survivorByAlbum: const <String, String>{},
        removedToSurvivorPhotoId: const <String, String>{},
        removedToAlbumId: const <String, String>{},
        canonicalProtectedPaths: const <String>{},
        verifiedAssets: verifiedAssets,
        verifiedMotions: verifiedMotions,
        canonicalMotionVideoSha: null,
        allMemberPaths: allMemberPaths,
      );
    }

    // R2：检查同册内是否存在两段不同内容的健康实况视频，或存在暂不可读/状态不明的本地实况视频；无法无损表达时整组拒绝合并。
    for (final photos in liveByAlbum.values) {
      if (photos.length <= 1) continue;
      final healthyVideoShasInAlbum = <String>{};
      var hasUnreadableLocalMotion = false;
      for (final photo in photos) {
        if (!photo.hasLocalMotionVideo || photo.motionVideoPath == null) {
          continue;
        }
        final mv =
            verifiedMotions[normalizeDuplicatePathKey(photo.motionVideoPath!)];
        if (mv != null && mv.isHealthy && mv.sha256 != null) {
          healthyVideoShasInAlbum.add(mv.sha256!);
        } else if (_isMotionUnreadableOrUncertain(mv)) {
          hasUnreadableLocalMotion = true;
        }
      }
      if (healthyVideoShasInAlbum.length > 1 || hasUnreadableLocalMotion) {
        return (
          abortedDueToDrift: false,
          driftReason: null,
          skippedInvalidCanonical: false,
          skippedMotionConflict: true,
          skipReason: healthyVideoShasInAlbum.length > 1
              ? 'distinct_motion_videos_in_same_album'
              : 'unreadable_motion_video_in_same_album',
          interactionPlans: const <DuplicateInteractionMergePlan>[],
          albumPlan: null,
          survivorByAlbum: const <String, String>{},
          removedToSurvivorPhotoId: const <String, String>{},
          removedToAlbumId: const <String, String>{},
          canonicalProtectedPaths: const <String>{},
          verifiedAssets: verifiedAssets,
          verifiedMotions: verifiedMotions,
          canonicalMotionVideoSha: null,
          allMemberPaths: allMemberPaths,
        );
      }
    }

    final assembled = _assemblePlansFromLiveMembers(
      group: group,
      liveByAlbum: liveByAlbum,
      expectedLibraryRevision: libraryStore.libraryRevision,
      verifiedAssets: verifiedAssets,
      verifiedMotions: verifiedMotions,
      requireVerifiedHealthy: true,
    );

    final canonicalMotionPath = assembled.albumPlan.canonicalMotionVideoPath;
    final canonicalMotionSha =
        (canonicalMotionPath != null && canonicalMotionPath.isNotEmpty)
            ? verifiedMotions[normalizeDuplicatePathKey(canonicalMotionPath)]
                ?.sha256
            : null;

    return (
      abortedDueToDrift: false,
      driftReason: null,
      skippedInvalidCanonical: false,
      skippedMotionConflict: false,
      skipReason: null,
      interactionPlans: assembled.interactionPlans,
      albumPlan: assembled.albumPlan,
      survivorByAlbum: assembled.survivorByAlbum,
      removedToSurvivorPhotoId: assembled.removedToSurvivorPhotoId,
      removedToAlbumId: assembled.removedToAlbumId,
      canonicalProtectedPaths: assembled.canonicalProtectedPaths,
      verifiedAssets: verifiedAssets,
      verifiedMotions: verifiedMotions,
      canonicalMotionVideoSha: canonicalMotionSha,
      allMemberPaths: allMemberPaths,
    );
  }

  static ({
    List<DuplicateInteractionMergePlan> interactionPlans,
    DuplicateAlbumRewritePlan albumPlan,
    Map<String, String> survivorByAlbum,
    Map<String, String> removedToSurvivorPhotoId,
    Map<String, String> removedToAlbumId,
    Set<String> canonicalProtectedPaths,
  })
  _assemblePlansFromLiveMembers({
    required DuplicatePhotoGroup group,
    required Map<String, List<PhotoItem>> liveByAlbum,
    required int expectedLibraryRevision,
    required Map<String, VerifiedMediaFile> verifiedAssets,
    required Map<String, VerifiedMediaFile> verifiedMotions,
    required bool requireVerifiedHealthy,
  }) {
    final targetSha = group.sha256.toLowerCase();

    bool isAssetHealthy(PhotoItem photo) {
      if (!photo.isLocalFile) return false;
      if (!requireVerifiedHealthy) return true;
      final v = verifiedAssets[normalizeDuplicatePathKey(photo.assetPath)];
      return v != null && v.isHealthy && v.sha256 == targetSha;
    }

    VerifiedMediaFile? healthyMotionOf(PhotoItem photo) {
      if (!photo.hasLocalMotionVideo || photo.motionVideoPath == null) {
        return null;
      }
      if (!requireVerifiedHealthy) {
        return VerifiedMediaFile(
          path: photo.motionVideoPath!,
          exists: true,
          readable: true,
          byteLength: 1,
          sha256: 'unverified_${normalizeDuplicatePathKey(photo.motionVideoPath!)}',
        );
      }
      final mv =
          verifiedMotions[normalizeDuplicatePathKey(photo.motionVideoPath!)];
      if (mv != null && mv.isHealthy && mv.sha256 != null) return mv;
      return null;
    }

    // 1. 选择健康主副本（优先 group.canonicalItem 且自身主图健康；若失效则自动重选其他健康副本）
    PhotoItem? canonicalLive;
    final rankByPhotoId = <String, int>{
      for (var i = 0; i < group.items.length; i++) group.items[i].photoId: i,
    };
    final allLivePhotos = <PhotoItem>[
      for (final photos in liveByAlbum.values) ...photos,
    ];
    allLivePhotos.sort((a, b) {
      final aHealthy = isAssetHealthy(a) ? 1 : 0;
      final bHealthy = isAssetHealthy(b) ? 1 : 0;
      if (aHealthy != bHealthy) return bHealthy.compareTo(aHealthy);
      final aMotion = healthyMotionOf(a) != null ? 1 : 0;
      final bMotion = healthyMotionOf(b) != null ? 1 : 0;
      if (aMotion != bMotion) return bMotion.compareTo(aMotion);
      final aRank = rankByPhotoId[a.id] ?? 1 << 30;
      final bRank = rankByPhotoId[b.id] ?? 1 << 30;
      if (aRank != bRank) return aRank.compareTo(bRank);
      return a.id.compareTo(b.id);
    });
    if (allLivePhotos.isNotEmpty) {
      canonicalLive = allLivePhotos.first;
    }

    final canonicalAssetPath =
        canonicalLive?.assetPath ?? group.canonicalItem.assetPath;
    final canonicalAssetKey = normalizeDuplicatePathKey(canonicalAssetPath);

    // 2. 按视频 SHA-256 分组选出每种独特实况内容的健康主视频（R2：同视频收敛、异视频独立保护）
    final canonicalPhotoByVideoSha = <String, PhotoItem>{};
    for (final photo in allLivePhotos) {
      final mv = healthyMotionOf(photo);
      if (mv == null || mv.sha256 == null) continue;
      canonicalPhotoByVideoSha.putIfAbsent(mv.sha256!, () => photo);
    }

    final hasSingleDistinctVideo = canonicalPhotoByVideoSha.length == 1;
    final singleVideoPhoto =
        hasSingleDistinctVideo ? canonicalPhotoByVideoSha.values.first : null;

    final canonicalMotionPathsBySha = <String, String>{
      for (final entry in canonicalPhotoByVideoSha.entries)
        if (entry.value.motionVideoPath != null &&
            entry.value.motionVideoPath!.trim().isNotEmpty)
          entry.key: entry.value.motionVideoPath!.trim(),
    };
    final canonicalProtected = <String>{
      canonicalAssetPath,
      ...canonicalMotionPathsBySha.values,
    };
    final canonicalMotionKeys = <String>{
      for (final path in canonicalMotionPathsBySha.values)
        normalizeDuplicatePathKey(path),
    };

    final albumRewrites = <DuplicatePerAlbumRewrite>[];
    final survivorPhotoIds = <String>[];
    final survivorByAlbum = <String, String>{};
    final perSurvivorAbsorbed = <String, List<String>>{};
    final perSurvivorExtraWhispers = <String, List<WhisperNote>>{};
    final removedToSurvivor = <String, String>{};
    final removedToAlbum = <String, String>{};
    final candidateRedundantPaths = <String>{};
    final candidateExpectedDigests = <String, String>{};
    final candidateMotionPathKeys = <String>{};
    final fallbackAssetPaths = <String>[];
    final fallbackMotionPathsBySha = <String, List<String>>{};

    final sortedAlbumIds = liveByAlbum.keys.toList(growable: false)..sort();
    for (final albumId in sortedAlbumIds) {
      final photos = liveByAlbum[albumId]!;
      if (photos.isEmpty) continue;

      PhotoItem survivor = photos.first;
      for (final candidate in photos.skip(1)) {
        if (candidate.id == canonicalLive?.id) {
          survivor = candidate;
          break;
        }
        if (survivor.id == canonicalLive?.id) continue;
        final cHealthy = isAssetHealthy(candidate) ? 1 : 0;
        final sHealthy = isAssetHealthy(survivor) ? 1 : 0;
        if (cHealthy != sHealthy) {
          if (cHealthy > sHealthy) survivor = candidate;
          continue;
        }
        final cMotion = healthyMotionOf(candidate) != null ? 1 : 0;
        final sMotion = healthyMotionOf(survivor) != null ? 1 : 0;
        if (cMotion != sMotion) {
          if (cMotion > sMotion) survivor = candidate;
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

      // 决定本册幸存者的目标实况视频（R2）：
      // - 若本册内有暂不可读/状态不明的本地实况视频，缺证据一律保留原绑定，绝不用唯一可读视频覆盖；
      // - 若本册内有健康视频（同册唯一摘要），采用该摘要对应的健康主视频；
      // - 若本册幸存者无本地视频或已确认缺失且全组恰好只有 1 种健康视频，才收敛指向该健康视频。
      var albumHasUnreadableMotion = false;
      if (requireVerifiedHealthy) {
        for (final p in photos) {
          if (p.hasLocalMotionVideo && p.motionVideoPath != null) {
            final mv =
                verifiedMotions[normalizeDuplicatePathKey(p.motionVideoPath!)];
            if (_isMotionUnreadableOrUncertain(mv)) {
              albumHasUnreadableMotion = true;
              break;
            }
          }
        }
      }
      PhotoItem? targetMotionSource;
      if (!albumHasUnreadableMotion) {
        for (final p in photos) {
          final mv = healthyMotionOf(p);
          if (mv != null && mv.sha256 != null) {
            targetMotionSource = canonicalPhotoByVideoSha[mv.sha256!];
            break;
          }
        }
        if (targetMotionSource == null && singleVideoPhoto != null) {
          targetMotionSource = singleVideoPhoto;
        }
      }

      survivorPhotoIds.add(survivor.id);
      survivorByAlbum[albumId] = survivor.id;
      final removedIds = <String>[];
      final extraWhispers = <WhisperNote>[];
      final expectedAssetPathByPhotoId = <String, String>{};
      final expectedMotionPathByPhotoId = <String, String?>{};

      for (final photo in photos) {
        expectedAssetPathByPhotoId[photo.id] = photo.assetPath;
        final trimmedMotion = photo.motionVideoPath?.trim();
        expectedMotionPathByPhotoId[photo.id] =
            (trimmedMotion == null || trimmedMotion.isEmpty)
                ? null
                : trimmedMotion;

        if (photo.isLocalFile) {
          final assetKey = normalizeDuplicatePathKey(photo.assetPath);
          if (assetKey != canonicalAssetKey) {
            final v = verifiedAssets[assetKey];
            if (!requireVerifiedHealthy ||
                (v != null && v.isHealthy && v.sha256 == targetSha)) {
              candidateRedundantPaths.add(photo.assetPath);
              candidateExpectedDigests[assetKey] = targetSha;
              if (!fallbackAssetPaths.contains(photo.assetPath)) {
                fallbackAssetPaths.add(photo.assetPath);
              }
            }
          }
        }
        if (photo.hasLocalMotionVideo && photo.motionVideoPath != null) {
          final mPath = photo.motionVideoPath!.trim();
          final mKey = normalizeDuplicatePathKey(mPath);
          if (mKey.isNotEmpty && !canonicalMotionKeys.contains(mKey)) {
            final mv = verifiedMotions[mKey];
            if (mv != null &&
                mv.isHealthy &&
                mv.sha256 != null &&
                canonicalPhotoByVideoSha.containsKey(mv.sha256!)) {
              candidateRedundantPaths.add(mPath);
              candidateExpectedDigests[mKey] = mv.sha256!;
              candidateMotionPathKeys.add(mKey);
              final list = fallbackMotionPathsBySha.putIfAbsent(
                mv.sha256!,
                () => <String>[],
              );
              if (!list.contains(mPath)) list.add(mPath);
            }
          }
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
          expectedSurvivorAssetPath: survivor.assetPath,
          expectedMemberPhotoIds: List<String>.unmodifiable(
            photos.map((p) => p.id),
          ),
          expectedAssetPathByPhotoId: Map<String, String>.unmodifiable(
            expectedAssetPathByPhotoId,
          ),
          expectedMotionPathByPhotoId: Map<String, String?>.unmodifiable(
            expectedMotionPathByPhotoId,
          ),
          targetMotionVideoPath: targetMotionSource?.motionVideoPath,
          targetMediaType: targetMotionSource?.mediaType,
          targetMotionDurationMs: targetMotionSource?.motionDurationMs,
          targetHasMotionAudio: targetMotionSource?.hasMotionAudio,
          targetMotionWidth: targetMotionSource?.motionWidth,
          targetMotionHeight: targetMotionSource?.motionHeight,
          targetMotionRotation: targetMotionSource?.motionRotation,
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

    final effectiveMergeOpId = buildDeterministicMergeOpId(
      group.sha256,
      group.items,
      survivorByAlbum: survivorByAlbum,
    );
    final albumPlan = DuplicateAlbumRewritePlan(
      mergeOpId: effectiveMergeOpId,
      sha256: group.sha256,
      canonicalAssetPath: canonicalAssetPath,
      canonicalMotionVideoPath: singleVideoPhoto?.motionVideoPath,
      canonicalMediaType: singleVideoPhoto?.mediaType,
      canonicalMotionDurationMs: singleVideoPhoto?.motionDurationMs,
      canonicalHasMotionAudio: singleVideoPhoto?.hasMotionAudio,
      canonicalMotionWidth: singleVideoPhoto?.motionWidth,
      canonicalMotionHeight: singleVideoPhoto?.motionHeight,
      canonicalMotionRotation: singleVideoPhoto?.motionRotation,
      expectedLibraryRevision: expectedLibraryRevision,
      canonicalAssetSha256: targetSha,
      canonicalMotionSha256: singleVideoPhoto?.motionVideoPath != null
          ? verifiedMotions[
                  normalizeDuplicatePathKey(singleVideoPhoto!.motionVideoPath!)]
              ?.sha256
          : null,
      canonicalMotionPathsBySha: Map<String, String>.unmodifiable(
        canonicalMotionPathsBySha,
      ),
      candidateExpectedDigests: Map<String, String>.unmodifiable(
        candidateExpectedDigests,
      ),
      candidateMotionPathKeys: Set<String>.unmodifiable(
        candidateMotionPathKeys,
      ),
      fallbackAssetPaths: List<String>.unmodifiable(fallbackAssetPaths),
      fallbackMotionPathsBySha: Map<String, List<String>>.unmodifiable(
        fallbackMotionPathsBySha.map(
          (k, v) => MapEntry(k, List<String>.unmodifiable(v)),
        ),
      ),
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
      survivorByAlbum: Map<String, String>.unmodifiable(survivorByAlbum),
      removedToSurvivorPhotoId: Map<String, String>.unmodifiable(
        removedToSurvivor,
      ),
      removedToAlbumId: Map<String, String>.unmodifiable(removedToAlbum),
      canonicalProtectedPaths: Set<String>.unmodifiable(canonicalProtected),
    );
  }

  /// R1/R2 启动恢复：在孤儿清理之前优先核验所有持久化未确认租约，若幸存主图或主实况失效则自动修复图库回退到健康副本并落盘。
  Future<int> recoverPendingLeases({
    required AlbumLibraryStore libraryStore,
    LocalMediaFileVerifier? fileVerifier,
  }) => recoverPendingDuplicateMergeLeasesImpl(
    libraryStore: libraryStore,
    fileVerifier: fileVerifier,
  );

  /// 执行单组重复原图的四阶段原子无损合并。
  ///
  /// 安全铁律：
  /// - R1：改写前流式校验主副本与候选摘要，失效则重选或整组跳过；删前再次验证幸存主副本仍健康可读；
  /// - R2：独立流式核验每段实况视频摘要，异内容保留原绑定，同册异视频拒绝合并；
  /// - R3：原图与伴生均严格按统一公开路径规则过滤，绝不碰暗室；
  /// - R5：物理删除强制要求挂载 [DuplicateMediaReferenceGuard.unifiedAuthorizer]，缺失直接拒绝；
  ///       改写前采集星标/换机保护，提交前校验成员/幸存者/版本防漂移；
  /// - R7：逐文件累计实测成功释放字节，估值单列。
  Future<DuplicateMergeResult> mergeGroup({
    required DuplicatePhotoGroup group,
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required DuplicateLibraryCommitCallback commitLibraryRewrite,
    RitualsStore? ritualsStore,
    CoupleSpaceStore? coupleSpaceStore,
    DuplicateMediaReferenceGuard? referenceGuard,
    LocalMediaFileDeleter? fileDeleter,
    LocalMediaFileDetailedDeleter? detailedFileDeleter,
    LocalMediaFileVerifier? fileVerifier,
    bool enablePhysicalDeletion = true,
  }) async {
    if (libraryStore.isStorageFrozen || interactionStore.isStorageFrozen) {
      throw StateError('Storage is frozen; duplicate merge is deferred.');
    }

    final hiddenIds = libraryStore.hiddenSearchIds;
    if (group.items.any((photo) => hiddenIds.contains(photo.photoId))) {
      return DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        abortedDriftCount: 1,
        deletionExecuted: false,
        protectionReasons: {group.sha256: 'photo_visibility_changed'},
      );
    }

    final verifier = fileVerifier ?? defaultLocalMediaFileVerifier;
    final groupKey = buildDuplicateGroupKey(group.sha256, group.items);
    final priorGroupRecords = interactionStore.duplicateMergeRecordsForGroupKey(
      groupKey,
    );
    final hasPriorGroupRecord =
        priorGroupRecords.isNotEmpty ||
        interactionStore.hasAppliedDuplicateMergeOp(
          group.deterministicMergeOpId,
        );

    // Phase 0: 固定成员漂移校验 + 流式核验主图与实况视频健康度 + 改写前采集星标/换机保护。
    final verified = await _buildVerifiedMergePlan(
      group: group,
      libraryStore: libraryStore,
      fileVerifier: verifier,
      hasPriorGroupInteractionRecord: hasPriorGroupRecord,
    );

    if (verified.abortedDueToDrift) {
      return DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        estimatedReclaimableBytes: group.estimatedReclaimableBytes,
        abortedDriftCount: 1,
        deletionExecuted: false,
        protectionReasons: <String, String>{
          group.sha256: verified.driftReason ?? 'member_drift_aborted',
        },
      );
    }

    if (verified.skippedInvalidCanonical) {
      return DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        estimatedReclaimableBytes: group.estimatedReclaimableBytes,
        skippedInvalidCanonicalCount: 1,
        deletionExecuted: false,
        protectionReasons: <String, String>{
          group.sha256: verified.skipReason ?? 'no_healthy_canonical_asset',
        },
      );
    }

    if (verified.skippedMotionConflict) {
      return DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        estimatedReclaimableBytes: group.estimatedReclaimableBytes,
        skippedMotionConflictCount: 1,
        deletionExecuted: false,
        protectionReasons: <String, String>{
          group.sha256:
              verified.skipReason ?? 'distinct_motion_videos_in_same_album',
        },
      );
    }

    final albumPlan = verified.albumPlan;
    if (albumPlan == null || albumPlan.albumRewrites.isEmpty) {
      return DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 1,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        estimatedReclaimableBytes: group.estimatedReclaimableBytes,
        deletionExecuted: false,
      );
    }

    // A retry must preserve the exact survivor and absorption mapping.
    if (priorGroupRecords.isNotEmpty) {
      final matched = priorGroupRecords.any(
        (rec) =>
            rec.mergeOpId == albumPlan.mergeOpId &&
            mapEquals(rec.survivorByAlbum, verified.survivorByAlbum) &&
            mapEquals(rec.sourceToTarget, verified.removedToSurvivorPhotoId),
      );
      if (!matched) {
        return DuplicateMergeResult(
          mergedGroupCount: 0,
          skippedAlreadyMergedCount: 0,
          convergedCrossAlbumPhotoCount: 0,
          removedSameAlbumPhotoCount: 0,
          deletedPhysicalFileCount: 0,
          protectedSkippedFileCount: 0,
          failedPhysicalDeleteCount: 0,
          reclaimedBytes: 0,
          estimatedReclaimableBytes: group.estimatedReclaimableBytes,
          abortedDriftCount: 1,
          deletionExecuted: false,
          protectionReasons: <String, String>{
            group.sha256: 'interaction_merge_survivor_mismatch',
          },
        );
      }
    }

    // R5：改写互动与百事志前先预检图库版本、成员及全部静图/实况路径，防止漂移前已提前改写互动。
    try {
      libraryStore.verifyDuplicatePhotoMergePlanReady(albumPlan);
      // Two different memories cannot share the single binding of a survivor.
      if (ritualsStore != null && verified.removedToSurvivorPhotoId.isNotEmpty) {
        if (ritualsStore.hasUnpersistedChanges) {
          throw const DuplicateMergeDriftException(
            'Bucket list is not ready',
            reason: 'bucket_state_unavailable',
          );
        }
        final targets = verified.removedToSurvivorPhotoId.values.toSet();
        final claimed = <String>{};
        for (final item in ritualsStore.bucketList.completions.values) {
          final id = item.photoId?.trim();
          if (id == null || id.isEmpty) continue;
          final target = verified.removedToSurvivorPhotoId[id] ?? id;
          if (targets.contains(target) && !claimed.add(target)) {
            throw const DuplicateMergeDriftException(
              'Multiple bucket items would share a photo',
              reason: 'bucket_binding_conflict',
            );
          }
        }
      }
    } on DuplicateMergeDriftException catch (e) {
      return DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        estimatedReclaimableBytes: group.estimatedReclaimableBytes,
        abortedDriftCount: 1,
        deletionExecuted: false,
        protectionReasons: <String, String>{group.sha256: e.reason},
      );
    }

    // R5：改写前先收集星标常驻与换机保护路径（改写后再查引用无法恢复改写前的星标归属）。
    final preRewriteProtectedPaths = referenceGuard != null
        ? referenceGuard.collectPreRewriteProtectedPaths(
            verified.allMemberPaths.values,
          )
        : const <String>{};

    final preCommitCanonicalAsset = verified
        .verifiedAssets[normalizeDuplicatePathKey(albumPlan.canonicalAssetPath)];

    // Phase 1: 互动无损合并并强一致落盘确认（持久记录幸存者、源目标映射与互动版本）。
    bool needsReconciliation() => interactionStore
        .hasUnreconciledDuplicateInteractions(verified.interactionPlans);
    Future<void> reconcile() async {
      await interactionStore.applyDuplicatePhotoInteractionMerge(
        mergeOpId: albumPlan.mergeOpId,
        plans: verified.interactionPlans,
        allowReconcileIfAlreadyApplied: true,
        groupKey: groupKey,
        survivorByAlbum: verified.survivorByAlbum,
        sourceToTarget: verified.removedToSurvivorPhotoId,
      );
    }

    final alreadyAppliedInteractions = priorGroupRecords.isNotEmpty ||
        interactionStore.hasAppliedDuplicateMergeOp(albumPlan.mergeOpId);
    if (!alreadyAppliedInteractions || needsReconciliation()) {
      await reconcile();
    }

    // Phase 2: 百事志绑定迁移并落盘确认。
    if (ritualsStore != null && verified.removedToSurvivorPhotoId.isNotEmpty) {
      await _migrateBucketBindings(
        ritualsStore: ritualsStore,
        removedToSurvivorPhotoId: verified.removedToSurvivorPhotoId,
        removedToAlbumId: verified.removedToAlbumId,
        canonicalAssetPath: albumPlan.canonicalAssetPath,
      );
    }

    // Phase 3: 图库快照原子改写并落盘确认（同事务持久化 DuplicateMergePendingLease 保护回退路径）。
    final DuplicateLibraryCommitOutcome commitOutcome;
    try {
      if (needsReconciliation()) await reconcile();
      void check() {
        if (ritualsStore != null && verified.removedToSurvivorPhotoId.isNotEmpty &&
            (ritualsStore.hasUnpersistedChanges ||
                ritualsStore.bucketList.completions.values.any(
                  (item) => verified.removedToSurvivorPhotoId.containsKey(item.photoId?.trim()),
                ))) {
          throw const DuplicateMergeDriftException(
            'Bucket bindings changed during merge',
            reason: 'bucket_binding_conflict',
          );
        }
        if (needsReconciliation()) {
          throw const DuplicateMergeDriftException(
            'Interactions changed before library commit',
            reason: 'interaction_mutated_before_library_commit',
          );
        }
      }

      check();
      final plan = albumPlan.withProtectedPaths(
        verified.allMemberPaths,
        preRewriteProtectedPaths,
      );
      VoidCallback redirect() => interactionStore
          .beginDuplicateMergeCommitRedirect(verified.removedToSurvivorPhotoId);
      // Preserve one-argument commit wrappers and scope hooks to this plan.
      commitOutcome = await runZoned(
        () => commitLibraryRewrite(plan),
        zoneValues: {plan: (check: check, redirect: redirect)},
      );
    } on DuplicateMergeDriftException catch (e) {
      return DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        estimatedReclaimableBytes: group.estimatedReclaimableBytes,
        abortedDriftCount: 1,
        deletionExecuted: false,
        protectionReasons: <String, String>{group.sha256: e.reason},
      );
    }
    if (!commitOutcome.committed) {
      throw StateError(
        'Library snapshot did not commit for mergeOpId=${albumPlan.mergeOpId}',
      );
    }

    // Phase 4: 共用锁内删前复验 + 幸存失效自动修复图库 + 逐视频摘要复验 + 真实释放字节累加。
    final phase4 = await executeVerifiedDuplicatePhysicalDeletion(
      albumPlan: albumPlan,
      libraryStore: libraryStore,
      canonicalProtectedPaths: verified.canonicalProtectedPaths,
      preRewriteProtectedPaths: preRewriteProtectedPaths,
      preCommitCanonicalAsset: preCommitCanonicalAsset,
      verifier: verifier,
      enablePhysicalDeletion: enablePhysicalDeletion,
      referenceGuard: referenceGuard,
      fileDeleter: fileDeleter,
      detailedFileDeleter: detailedFileDeleter,
    );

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
      deletedPhysicalFileCount: phase4.deletedFiles,
      alreadyAbsentFileCount: phase4.alreadyAbsentFiles,
      protectedSkippedFileCount: phase4.protectedSkipped,
      failedPhysicalDeleteCount: phase4.failedDeletes,
      reclaimedBytes: phase4.actuallyReclaimedBytes,
      estimatedReclaimableBytes: group.estimatedReclaimableBytes,
      deletionExecuted: phase4.deletionExecuted,
      protectionReasons: Map<String, String>.unmodifiable(
        phase4.protectionReasons,
      ),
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
    LocalMediaFileDetailedDeleter? detailedFileDeleter,
    LocalMediaFileVerifier? fileVerifier,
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
    var alreadyAbsent = 0;
    var protectedSkipped = 0;
    var failedDeletes = 0;
    var reclaimedBytes = 0;
    var estimatedReclaimableBytes = 0;
    var skippedInvalidCanonical = 0;
    var skippedMotionConflict = 0;
    var abortedDrift = 0;
    var anyDeletionExecuted = false;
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
        detailedFileDeleter: detailedFileDeleter,
        fileVerifier: fileVerifier,
        enablePhysicalDeletion: enablePhysicalDeletion,
      );
      mergedGroups += res.mergedGroupCount;
      skippedAlready += res.skippedAlreadyMergedCount;
      convergedPhotos += res.convergedCrossAlbumPhotoCount;
      removedSameAlbum += res.removedSameAlbumPhotoCount;
      deletedFiles += res.deletedPhysicalFileCount;
      alreadyAbsent += res.alreadyAbsentFileCount;
      protectedSkipped += res.protectedSkippedFileCount;
      failedDeletes += res.failedPhysicalDeleteCount;
      reclaimedBytes += res.reclaimedBytes;
      estimatedReclaimableBytes += res.estimatedReclaimableBytes;
      skippedInvalidCanonical += res.skippedInvalidCanonicalCount;
      skippedMotionConflict += res.skippedMotionConflictCount;
      abortedDrift += res.abortedDriftCount;
      if (res.deletionExecuted) anyDeletionExecuted = true;
      allReasons.addAll(res.protectionReasons);
      onProgress?.call(i + 1, total);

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
      alreadyAbsentFileCount: alreadyAbsent,
      protectedSkippedFileCount: protectedSkipped,
      failedPhysicalDeleteCount: failedDeletes,
      reclaimedBytes: reclaimedBytes,
      estimatedReclaimableBytes: estimatedReclaimableBytes,
      skippedInvalidCanonicalCount: skippedInvalidCanonical,
      skippedMotionConflictCount: skippedMotionConflict,
      abortedDriftCount: abortedDrift,
      deletionExecuted: anyDeletionExecuted,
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
      if (existingBinding != null) return;
      final nextAlbumId = removedToAlbumId[boundPhotoId] ?? rec.albumId;

      await ritualsStore.completeBucketItem(
        itemId: rec.itemId,
        photoId: survivorId,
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

  static String _fnv1a64Hex(String input) {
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
