import 'dart:async';

import '../models/duplicate_storage_models.dart';
import 'album_library_store.dart';
import 'duplicate_photo_merge_verifier.dart';
import 'media_import_service.dart';
import 'rituals_store.dart';
import 'sync/couple_space_store.dart';
import 'sync/media_reference_guard.dart';

/// 统一引用保护查询回调：在任何物理删盘前返回当前全系统受保护路径快照。
typedef ExternalProtectedPathsProvider = FutureOr<Set<String>> Function();

/// 统一物理删除校验回调：返回 `true` 才允许执行物理文件删除（R5 硬要求：缺失即拒绝）。
typedef UnifiedMediaDeletionAuthorizer =
    FutureOr<bool> Function(String candidatePath);

/// 图库原子重写与落盘委托：将 [DuplicateAlbumRewritePlan] 写入相册并确认落盘，返回是否已提交。
typedef DuplicateLibraryCommitCallback =
    Future<DuplicateLibraryCommitOutcome> Function(
      DuplicateAlbumRewritePlan plan,
    );

/// 单条多余物理文件删除委托（默认接入 `MediaImportService.instance.deleteLocalFile`）。
typedef LocalMediaFileDeleter = Future<bool> Function(String path);

/// 单条多余物理文件细粒度删除委托（R7：区分真正删除与已不存在，精确上报真实释放字节数）。
typedef LocalMediaFileDetailedDeleter =
    Future<LocalFileDeleteOutcome> Function(String path);

/// 进程级媒体删除与孤儿清理共用异步互斥锁（R1）：
/// 串行化重复原图删前复验/物理删盘、启动租约恢复与孤儿媒体回收，配合原生 `mediaDeletionLock` 杜绝并发竞态。
class DuplicateMediaMaintenanceLock {
  DuplicateMediaMaintenanceLock._();

  static bool _locked = false;
  static final List<Completer<void>> _waiters = <Completer<void>>[];

  static Future<T> synchronized<T>(Future<T> Function() action) async {
    if (_locked) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    }
    _locked = true;
    try {
      return await action();
    } finally {
      if (_waiters.isNotEmpty) {
        final next = _waiters.removeAt(0);
        if (!next.isCompleted) {
          next.complete();
        }
      } else {
        _locked = false;
      }
    }
  }
}

/// 统一媒体文件删除引用守卫。
///
/// 严格执行引用计数、暗室隔离与强制统一授权铁律：
/// - 物理删除必须挂载 [unifiedAuthorizer]（对接 [MediaReferenceGuard.canDeleteLocal]），缺失一律拒绝；
/// - 只要还有任何公开相册、30 天回收站、百事志、时光胶囊、共享记录、星标常驻、换机保护、
///   活跃读者锁（[MediaReferenceGuard.activeReaders]）或改写前已采集的保护路径，绝不删盘；
/// - 幸存主副本（`canonicalAssetPath` / `canonicalMotionVideoPath` / 异内容实况视频）永久硬豁免；
/// - `assets/`、`sync://` 及任何不符合 [LibraryQuerySelector.isPublicSafeAssetPath] 的暗室/非法路径一律拒绝。
class DuplicateMediaReferenceGuard {
  const DuplicateMediaReferenceGuard({
    required this.libraryStore,
    this.ritualsStore,
    this.coupleSpaceStore,
    this.unifiedGuard,
    this.extraProtectedPathsProvider,
    this.isMigrationOrStarProtected,
    this.isAlbumStarred,
    this.unifiedAuthorizer,
  });

  final AlbumLibraryStore libraryStore;
  final RitualsStore? ritualsStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final MediaReferenceGuard? unifiedGuard;
  final ExternalProtectedPathsProvider? extraProtectedPathsProvider;
  final bool Function(String path)? isMigrationOrStarProtected;
  final bool Function(String albumId)? isAlbumStarred;
  final UnifiedMediaDeletionAuthorizer? unifiedAuthorizer;

  bool get hasUnifiedAuthorizer => unifiedGuard != null || unifiedAuthorizer != null;

  /// 在改写图库前采集星标常驻相册、换机/星标回调保护的原始路径（防止改写后丢失改写前的星标路径归属）。
  Set<String> collectPreRewriteProtectedPaths(Iterable<String> candidatePaths) {
    final protected = <String>{};
    for (final raw in candidatePaths) {
      final norm = normalizeDuplicatePathKey(raw);
      if (norm.isEmpty) continue;
      if (isMigrationOrStarProtected != null &&
          isMigrationOrStarProtected!(raw)) {
        protected.add(norm);
      }
    }
    final starChecker = isAlbumStarred;
    if (starChecker != null) {
      for (final album in libraryStore.albums) {
        if (!starChecker(album.albumId)) continue;
        for (final photo in album.photos) {
          if (photo.isLocalFile) {
            final norm = normalizeDuplicatePathKey(photo.assetPath);
            if (norm.isNotEmpty) protected.add(norm);
          }
          if (photo.hasLocalMotionVideo && photo.motionVideoPath != null) {
            final norm = normalizeDuplicatePathKey(photo.motionVideoPath!);
            if (norm.isNotEmpty) protected.add(norm);
          }
        }
      }
    }
    return Set<String>.unmodifiable(protected);
  }

  /// 采集当前全部仍被引用的公开本地媒体路径（相册、回收站、百事志、时光胶囊、共享记录、星标常驻与外部保护源）。
  Future<Set<String>> collectAllProtectedMediaPaths({
    String? evaluatingMergeOpId,
    String? candidatePath,
  }) async {
    final protected = <String>{};

    // 1. 公开相册与 30 天回收站全部活跃路径（主图、实况伴生视频、专属 BGM）
    for (final p in libraryStore.collectAllActiveMediaPaths(
      excludingMergeOpId: evaluatingMergeOpId,
      excludingFallbackPath: candidatePath,
    )) {
      final norm = normalizeDuplicatePathKey(p);
      if (norm.isNotEmpty) protected.add(norm);
    }

    // 2. 星标常驻相册的全部路径
    final starChecker = isAlbumStarred;
    if (starChecker != null) {
      for (final album in libraryStore.albums) {
        if (!starChecker(album.albumId)) continue;
        for (final photo in album.photos) {
          if (photo.isLocalFile) {
            final norm = normalizeDuplicatePathKey(photo.assetPath);
            if (norm.isNotEmpty) protected.add(norm);
          }
          if (photo.hasLocalMotionVideo && photo.motionVideoPath != null) {
            final norm = normalizeDuplicatePathKey(photo.motionVideoPath!);
            if (norm.isNotEmpty) protected.add(norm);
          }
        }
      }
    }

    // 3. 百事志已完成记录的 photoPathSnapshot + 时光胶囊全部附图路径
    final rituals = ritualsStore;
    if (rituals != null) {
      for (final p in rituals.collectAllReferencedMediaPaths()) {
        final norm = normalizeDuplicatePathKey(p);
        if (norm.isNotEmpty) protected.add(norm);
      }
      for (final rec in rituals.bucketList.completions.values) {
        final snapshotPath = rec.photoPathSnapshot?.trim() ?? '';
        if (snapshotPath.isNotEmpty) {
          protected.add(normalizeDuplicatePathKey(snapshotPath));
        }
      }
    }

    // 4. 双人共享记录（所有未彻底销毁的共享照片若仍映射到本地路径，纳入保护）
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
              protected.add(normalizeDuplicatePathKey(photo.assetPath));
            }
            if (photo.hasLocalMotionVideo) {
              protected.add(normalizeDuplicatePathKey(photo.motionVideoPath!));
            }
          }
        }
      }
    }

    // 5. 外部统一引用保护提供者（MediaReferenceGuard.protectedPaths）
    final guard = unifiedGuard;
    if (guard != null) {
      protected.addAll(libraryStore.queryDuplicateGuard(
        evaluatingMergeOpId, candidatePath, guard.protectedPaths,
      ));
    }
    final extra = extraProtectedPathsProvider;
    if (extra != null) {
      final extraPaths = await extra();
      for (final p in extraPaths) {
        final norm = normalizeDuplicatePathKey(p);
        if (norm.isNotEmpty) protected.add(norm);
      }
    }

    return Set<String>.unmodifiable(protected);
  }

  /// 对单条候选删除路径进行全量复查，仅当全部引用严格归零、通过统一授权且未命中任何保护规则时放行。
  Future<MediaDeletionProtectionDecision> evaluateCandidateDeletion({
    required String candidatePath,
    required Set<String> canonicalProtectedPaths,
    String? evaluatingMergeOpId,
    Set<String>? precomputedProtectedPaths,
    Set<String> preRewriteProtectedPaths = const <String>{},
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
    if (!LibraryQuerySelector.isPublicSafeAssetPath(trimmed)) {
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
    if (MediaReferenceGuard.activeReaders.value != 0) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'active_reader_protected',
      );
    }

    final normalized = normalizeDuplicatePathKey(trimmed);
    for (final keep in canonicalProtectedPaths) {
      if (normalizeDuplicatePathKey(keep) == normalized) {
        return const MediaDeletionProtectionDecision(
          canDelete: false,
          reason: 'canonical_survivor_original',
        );
      }
    }

    if (preRewriteProtectedPaths.contains(normalized)) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'pre_rewrite_star_or_migration_protected',
      );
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
        precomputedProtectedPaths ?? await collectAllProtectedMediaPaths(
          evaluatingMergeOpId: evaluatingMergeOpId,
          candidatePath: trimmed,
        );
    if (protectedPaths.contains(normalized)) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'cross_module_referenced',
      );
    }

    // R5 硬红线：物理删除必须强制走统一授权，缺失即拒绝，绝不默认放行。
    final authorizer = unifiedAuthorizer;
    final guard = unifiedGuard;
    if (!hasUnifiedAuthorizer) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'missing_unified_authorizer',
      );
    }
    final allowed =
        (guard == null ||
            libraryStore.queryDuplicateGuard(
              evaluatingMergeOpId,
              trimmed,
              () => guard.canDeleteLocal(trimmed),
            )) &&
        (authorizer == null || await authorizer(trimmed));
    if (!allowed) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'unified_guard_denied',
      );
    }

    return const MediaDeletionProtectionDecision(
      canDelete: true,
      reason: 'unreferenced_redundant_copy',
    );
  }
}

/// 统一规范化路径比较键（热循环零分配快路径：已 trim、无反斜杠、无大写字母时原样返回）。
String normalizeDuplicatePathKey(String raw) {
  final len = raw.length;
  if (len == 0) return '';
  final needsTrim =
      raw.codeUnitAt(0) <= 0x20 || raw.codeUnitAt(len - 1) <= 0x20;
  final s = needsTrim ? raw.trim() : raw;
  final sLen = s.length;
  if (sLen == 0) return '';
  var hasBackslash = false;
  var hasUpper = false;
  for (var i = 0; i < sLen; i++) {
    final c = s.codeUnitAt(i);
    if (c == 0x5C) {
      hasBackslash = true;
    } else if (c >= 0x41 && c <= 0x5A) {
      hasUpper = true;
    }
  }
  if (!hasBackslash && !hasUpper) return s;
  final slash = hasBackslash ? s.replaceAll('\\', '/') : s;
  return hasUpper ? slash.toLowerCase() : slash;
}

/// R1/R2 启动恢复实现：在共用互斥锁内核验所有持久化租约，失效主图/主实况自动修复图库回退到健康副本并落盘。
Future<int> recoverPendingDuplicateMergeLeasesImpl({
  required AlbumLibraryStore libraryStore,
  LocalMediaFileVerifier? fileVerifier,
}) async {
  if (libraryStore.isStorageFrozen ||
      libraryStore.pendingDuplicateMergeLeases.isEmpty) {
    return 0;
  }
  return DuplicateMediaMaintenanceLock.synchronized(
    () => _recoverPendingDuplicateMergeLeasesUnlocked(
      libraryStore: libraryStore,
      fileVerifier: fileVerifier,
    ),
  );
}

/// Keep recovery, reference collection and purge atomic against physical deletion.
Future<int> runStartupDuplicateMaintenanceLocked({
  required AlbumLibraryStore libraryStore,
  required Set<String> Function() collectActiveMediaPaths,
  required Future<void> Function(Set<String> activeMediaPaths) purgeOrphanMedia,
  bool Function()? shouldContinue,
  LocalMediaFileVerifier? fileVerifier,
}) {
  return runLockedDuplicateMaintenanceAndOrphanPurge<void>(
    libraryStore: libraryStore,
    collectActiveMediaPaths: () async => collectActiveMediaPaths(),
    purgeOrphanMedia: purgeOrphanMedia,
    shouldContinue: shouldContinue,
    fileVerifier: fileVerifier,
  ).then((result) => result.repaired);
}

/// A missing or uncommitted reference source cannot authorize orphan removal.
Future<Set<String>> collectOrphanProtectionPaths(
  AlbumLibraryStore library,
  RitualsStore? rituals,
) async {
  if (rituals == null) throw StateError('Missing ritual references');
  if (!rituals.isLoaded) await rituals.load();
  if (!library.isLoaded ||
      library.hasUnpersistedChanges ||
      rituals.hasUnpersistedChanges) {
    throw StateError('Media references are unavailable');
  }
  return {
    ...library.collectAllActiveMediaPaths(),
    ...rituals.collectAllReferencedMediaPaths(),
  };
}

Future<({int repaired, T? report})> runLockedDuplicateMaintenanceAndOrphanPurge<T>({
  required AlbumLibraryStore libraryStore,
  required Future<Set<String>> Function() collectActiveMediaPaths,
  required Future<T> Function(Set<String> activeMediaPaths) purgeOrphanMedia,
  bool Function()? shouldContinue,
  LocalMediaFileVerifier? fileVerifier,
}) {
  return DuplicateMediaMaintenanceLock.synchronized(() async {
    bool cancelled() =>
        libraryStore.isStorageFrozen || shouldContinue?.call() == false;
    if (cancelled()) return (repaired: 0, report: null);
    final repaired = await _recoverPendingDuplicateMergeLeasesUnlocked(
      libraryStore: libraryStore,
      fileVerifier: fileVerifier,
    );
    if (cancelled()) return (repaired: repaired, report: null);
    final activePaths = await collectActiveMediaPaths();
    if (cancelled()) return (repaired: repaired, report: null);
    if (MediaReferenceGuard.activeReaders.value != 0) {
      return (repaired: repaired, report: null);
    }
    final finished = Completer<void>();
    Future<void> waitForPurge() => finished.future;
    MediaReferenceGuard.registerTrimBarrier(waitForPurge);
    try {
      return (repaired: repaired, report: await purgeOrphanMedia(activePaths));
    } finally {
      MediaReferenceGuard.unregisterTrimBarrier(waitForPurge);
      finished.complete();
    }
  });
}

bool _confirmedAbsent(VerifiedMediaFile file) =>
    !file.exists &&
    file.confirmedAbsent &&
    file.failureReason == 'file_confirmed_absent';

// The caller must already hold the non-reentrant maintenance lock.
Future<int> _recoverPendingDuplicateMergeLeasesUnlocked({
  required AlbumLibraryStore libraryStore,
  LocalMediaFileVerifier? fileVerifier,
}) async {
  if (libraryStore.isStorageFrozen ||
      libraryStore.pendingDuplicateMergeLeases.isEmpty) {
    return 0;
  }
  final verifier = fileVerifier ?? defaultLocalMediaFileVerifier;
  var repairedCount = 0;

  final leases = libraryStore.pendingDuplicateMergeLeases.values.toList(
    growable: false,
  );
  for (final lease in leases) {
    if (lease.pendingDeletionPaths.isEmpty &&
        lease.retainedProtectedPaths.isNotEmpty &&
        lease.fallbackAssetPaths.isEmpty &&
        lease.fallbackMotionPathsBySha.isEmpty) {
      continue;
    }
    var assetHealthy = false;
    final liveAsset = await verifier(lease.canonicalAssetPath);
    if (liveAsset.isHealthy && liveAsset.sha256 == lease.sha256) {
      assetHealthy = true;
    } else {
      for (final fallback in lease.fallbackAssetPaths) {
        final cand = await verifier(fallback);
        if (cand.isHealthy && cand.sha256 == lease.sha256) {
          final repaired = await libraryStore.repairDuplicateMergeMediaPath(
            mergeOpId: lease.mergeOpId,
            brokenPath: lease.canonicalAssetPath,
            healthyReplacementPath: fallback,
            isMotion: false,
          );
          if (repaired) repairedCount += 1;
          assetHealthy = true;
          break;
        }
      }
    }

    var allMotionsHealthy = true;
    for (final entry in lease.canonicalMotionBySha.entries) {
      final vSha = entry.key;
      final canonicalMotion = entry.value;
      final liveMotion = await verifier(canonicalMotion);
      if (liveMotion.isHealthy && liveMotion.sha256 == vSha) continue;

      var motionRepaired = false;
      final fallbacks =
          lease.fallbackMotionPathsBySha[vSha] ?? const <String>[];
      for (final fallback in fallbacks) {
        final cand = await verifier(fallback);
        if (cand.isHealthy && cand.sha256 == vSha) {
          final repaired = await libraryStore.repairDuplicateMergeMediaPath(
            mergeOpId: lease.mergeOpId,
            brokenPath: canonicalMotion,
            healthyReplacementPath: fallback,
            isMotion: true,
            motionSha256: vSha,
          );
          if (repaired) repairedCount += 1;
          motionRepaired = true;
          break;
        }
      }
      if (!motionRepaired) allMotionsHealthy = false;
    }

    if (assetHealthy && allMotionsHealthy) {
      // Deletion may have succeeded just before the process lost its last write.
      final current = libraryStore.pendingDuplicateMergeLeases[lease.mergeOpId];
      for (final path in current?.pendingDeletionPaths ?? const <String>[]) {
        if (_confirmedAbsent(await verifier(path))) {
          await libraryStore.releaseDuplicateMergeFallbackPath(
            mergeOpId: lease.mergeOpId,
            fallbackPath: path,
          );
        }
      }
      await libraryStore.releaseDuplicateMergeLease(lease.mergeOpId);
    }
  }
  return repairedCount;
}

/// Phase 4 共用锁内删前复验 + 幸存失效自动修复图库 + 逐视频摘要复验 + 真实释放字节累加。
Future<
  ({
    int deletedFiles,
    int alreadyAbsentFiles,
    int protectedSkipped,
    int failedDeletes,
    int actuallyReclaimedBytes,
    bool deletionExecuted,
    Map<String, String> protectionReasons,
  })
>
executeVerifiedDuplicatePhysicalDeletion({
  required DuplicateAlbumRewritePlan albumPlan,
  required AlbumLibraryStore libraryStore,
  required Set<String> canonicalProtectedPaths,
  required Set<String> preRewriteProtectedPaths,
  required VerifiedMediaFile? preCommitCanonicalAsset,
  required LocalMediaFileVerifier verifier,
  required bool enablePhysicalDeletion,
  DuplicateMediaReferenceGuard? referenceGuard,
  LocalMediaFileDeleter? fileDeleter,
  LocalMediaFileDetailedDeleter? detailedFileDeleter,
}) async {
  var deletedFiles = 0;
  var alreadyAbsentFiles = 0;
  var protectedSkipped = 0;
  var failedDeletes = 0;
  var actuallyReclaimedBytes = 0;
  var deletionExecuted = false;
  final protectionReasons = <String, String>{};

  await DuplicateMediaMaintenanceLock.synchronized(() async {
    Future<void> retain(String path) => libraryStore.retainDuplicateMergeProtectedPath(
      mergeOpId: albumPlan.mergeOpId,
      path: path,
      flushNow: true,
    );
    final targetSha = albumPlan.sha256.toLowerCase();
    var activeCanonicalAssetPath = albumPlan.canonicalAssetPath;
    final activeCanonicalMotionBySha = Map<String, String>.of(
      albumPlan.canonicalMotionPathsBySha,
    );
    final effectiveCanonicalProtected = Set<String>.of(canonicalProtectedPaths);
    var anyUnrepairedCanonicalFailure = false;

    if (enablePhysicalDeletion &&
        albumPlan.candidateRedundantPaths.isNotEmpty) {
      if (referenceGuard == null || !referenceGuard.hasUnifiedAuthorizer) {
        protectedSkipped = albumPlan.candidateRedundantPaths.length;
        for (final path in albumPlan.candidateRedundantPaths) {
          await retain(path);
          protectionReasons[path] = 'missing_unified_authorizer';
        }
      } else {
        deletionExecuted = true;
        final LocalMediaFileDetailedDeleter deleteDetailedFn =
            detailedFileDeleter ??
            (fileDeleter != null
                ? (String p) async {
                    final ok = await fileDeleter(p);
                    return LocalFileDeleteOutcome(
                      deleted: ok,
                      alreadyAbsent: false,
                      deletedBytes: ok ? null : 0,
                    );
                  }
                : MediaImportService.instance.deleteLocalFileDetailed);

        for (final path in albumPlan.candidateRedundantPaths) {
          final pathKey = normalizeDuplicatePathKey(path);
          final expectedDigest = albumPlan.candidateExpectedDigests[pathKey];
          final isMotionCandidate =
              albumPlan.candidateMotionPathKeys.contains(pathKey);

          // R1 删前硬复查静图主副本：若失效立即尝试用健康回退副本修复图库并落盘！
          final liveCanonical = await verifier(activeCanonicalAssetPath);
          final canonicalStillValid =
              liveCanonical.isHealthy &&
              liveCanonical.sha256 == targetSha &&
              (activeCanonicalAssetPath != albumPlan.canonicalAssetPath ||
                  preCommitCanonicalAsset == null ||
                  liveCanonical.byteLength ==
                      preCommitCanonicalAsset.byteLength);
          if (!canonicalStillValid) {
            String? repairedWith;
            final searchOrder = <String>[
              if (!isMotionCandidate) path,
              ...albumPlan.fallbackAssetPaths,
            ];
            final tried = <String>{};
            for (final fb in searchOrder) {
              final fbKey = normalizeDuplicatePathKey(fb);
              if (fbKey.isEmpty ||
                  fbKey ==
                      normalizeDuplicatePathKey(activeCanonicalAssetPath) ||
                  !tried.add(fbKey)) {
                continue;
              }
              final fbVerify = await verifier(fb);
              if (fbVerify.isHealthy && fbVerify.sha256 == targetSha) {
                await libraryStore.repairDuplicateMergeMediaPath(
                  mergeOpId: albumPlan.mergeOpId,
                  brokenPath: activeCanonicalAssetPath,
                  healthyReplacementPath: fb,
                  isMotion: false,
                );
                activeCanonicalAssetPath = fb;
                effectiveCanonicalProtected.add(fb);
                repairedWith = fb;
                break;
              }
            }
            if (repairedWith == null ||
                normalizeDuplicatePathKey(repairedWith) == pathKey) {
              if (repairedWith == null) anyUnrepairedCanonicalFailure = true;
              protectedSkipped += 1;
              protectionReasons[path] =
                  'canonical_survivor_unhealthy_before_delete';
              continue;
            }
          }

          // R1/R2 删前复查候选文件自身
          final liveCandidate = await verifier(path);
          if (_confirmedAbsent(liveCandidate)) {
            await libraryStore.releaseDuplicateMergeFallbackPath(
              mergeOpId: albumPlan.mergeOpId,
              fallbackPath: path,
            );
            alreadyAbsentFiles += 1;
            protectionReasons[path] = 'candidate_already_absent';
            continue;
          }
          if (expectedDigest == null ||
              !liveCandidate.isHealthy ||
              liveCandidate.sha256 != expectedDigest) {
            protectedSkipped += 1;
            await retain(path);
            protectionReasons[path] = 'candidate_digest_mismatch';
            continue;
          }

          // R2 逐摘要复验幸存主视频：缺证据即拒删，失效则自动修复图库并跳过删除！
          if (isMotionCandidate) {
            final canonicalMotionPath =
                activeCanonicalMotionBySha[expectedDigest];
            if (canonicalMotionPath == null || canonicalMotionPath.isEmpty) {
              anyUnrepairedCanonicalFailure = true;
              protectedSkipped += 1;
              protectionReasons[path] = 'missing_canonical_motion_evidence';
              continue;
            }
            final liveMotion = await verifier(canonicalMotionPath);
            if (!liveMotion.isHealthy || liveMotion.sha256 != expectedDigest) {
              String? repairedMotion;
              final motionSearch = <String>[
                path,
                ...(albumPlan.fallbackMotionPathsBySha[expectedDigest] ??
                    const <String>[]),
              ];
              final triedM = <String>{};
              for (final fb in motionSearch) {
                final fbKey = normalizeDuplicatePathKey(fb);
                if (fbKey.isEmpty ||
                    fbKey == normalizeDuplicatePathKey(canonicalMotionPath) ||
                    !triedM.add(fbKey)) {
                  continue;
                }
                final fbVerify = await verifier(fb);
                if (fbVerify.isHealthy && fbVerify.sha256 == expectedDigest) {
                  await libraryStore.repairDuplicateMergeMediaPath(
                    mergeOpId: albumPlan.mergeOpId,
                    brokenPath: canonicalMotionPath,
                    healthyReplacementPath: fb,
                    isMotion: true,
                    motionSha256: expectedDigest,
                  );
                  activeCanonicalMotionBySha[expectedDigest] = fb;
                  effectiveCanonicalProtected.add(fb);
                  repairedMotion = fb;
                  break;
                }
              }
              if (repairedMotion == null ||
                  normalizeDuplicatePathKey(repairedMotion) == pathKey) {
                if (repairedMotion == null) {
                  anyUnrepairedCanonicalFailure = true;
                }
                protectedSkipped += 1;
                protectionReasons[path] =
                    'canonical_motion_unhealthy_before_delete';
                continue;
              }
            }
          }

          final decision = await referenceGuard.evaluateCandidateDeletion(
            evaluatingMergeOpId: albumPlan.mergeOpId,
            candidatePath: path,
            canonicalProtectedPaths: effectiveCanonicalProtected,
            preRewriteProtectedPaths: preRewriteProtectedPaths,
          );
          // A reader can start while the asynchronous authorizer is resolving.
          if (!decision.canDelete || MediaReferenceGuard.activeReaders.value != 0) {
            await retain(path);
            protectedSkipped += 1;
            protectionReasons[path] = decision.canDelete
                ? 'active_reader_protected'
                : decision.reason;
            continue;
          }

          // Readers arriving after dispatch must wait for the native result.
          final finished = Completer<void>();
          Future<void> waitForDelete() => finished.future;
          MediaReferenceGuard.registerTrimBarrier(waitForDelete);
          LocalFileDeleteOutcome outcome;
          try {
            outcome = await deleteDetailedFn(path);
          } catch (_) {
            outcome = const LocalFileDeleteOutcome(
              deleted: false,
              alreadyAbsent: false,
              deletedBytes: 0,
            );
          } finally {
            MediaReferenceGuard.unregisterTrimBarrier(waitForDelete);
            finished.complete();
          }
          if (outcome.deleted ||
              (outcome.alreadyAbsent && _confirmedAbsent(await verifier(path)))) {
            await libraryStore.releaseDuplicateMergeFallbackPath(
              mergeOpId: albumPlan.mergeOpId,
              fallbackPath: path,
            );
          } else if (outcome.alreadyAbsent) {
            // Keep the native accounting result, but require independent absence evidence.
            await retain(path);
          }
          if (outcome.alreadyAbsent) {
            alreadyAbsentFiles += 1;
            protectionReasons[path] = 'candidate_already_absent';
          } else if (outcome.deleted) {
            deletedFiles += 1;
            actuallyReclaimedBytes +=
                outcome.deletedBytes ?? liveCandidate.byteLength;
          } else {
            await retain(path);
            failedDeletes += 1;
          }
        }
      }
    } else if (!enablePhysicalDeletion &&
        albumPlan.candidateRedundantPaths.isNotEmpty) {
      protectedSkipped = albumPlan.candidateRedundantPaths.length;
      for (final path in albumPlan.candidateRedundantPaths) {
        protectionReasons[path] = 'physical_deletion_deferred_pending_guard';
      }
    }

    // 仅当未发生无法修复的幸存件失效且已确认幸存主件健康时释放租约；否则保留保护直至重启恢复。
    if (!anyUnrepairedCanonicalFailure && enablePhysicalDeletion && deletionExecuted) {
      await libraryStore.releaseDuplicateMergeLeaseIfEmpty(
        albumPlan.mergeOpId,
        flushNow: false,
      );
    }
  });

  return (
    deletedFiles: deletedFiles,
    alreadyAbsentFiles: alreadyAbsentFiles,
    protectedSkipped: protectedSkipped,
    failedDeletes: failedDeletes,
    actuallyReclaimedBytes: actuallyReclaimedBytes,
    deletionExecuted: deletionExecuted,
    protectionReasons: protectionReasons,
  );
}
