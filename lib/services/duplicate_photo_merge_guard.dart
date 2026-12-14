import 'dart:async';

import '../models/duplicate_storage_models.dart';
import 'album_library_store.dart';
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
    this.extraProtectedPathsProvider,
    this.isMigrationOrStarProtected,
    this.isAlbumStarred,
    this.unifiedAuthorizer,
  });

  final AlbumLibraryStore libraryStore;
  final RitualsStore? ritualsStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final ExternalProtectedPathsProvider? extraProtectedPathsProvider;
  final bool Function(String path)? isMigrationOrStarProtected;
  final bool Function(String albumId)? isAlbumStarred;
  final UnifiedMediaDeletionAuthorizer? unifiedAuthorizer;

  bool get hasUnifiedAuthorizer => unifiedAuthorizer != null;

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
  Future<Set<String>> collectAllProtectedMediaPaths() async {
    final protected = <String>{};

    // 1. 公开相册与 30 天回收站全部活跃路径（主图、实况伴生视频、专属 BGM）
    for (final p in libraryStore.collectAllActiveMediaPaths()) {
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
        precomputedProtectedPaths ?? await collectAllProtectedMediaPaths();
    if (protectedPaths.contains(normalized)) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'cross_module_referenced',
      );
    }

    // R5 硬红线：物理删除必须强制走统一授权，缺失即拒绝，绝不默认放行。
    final authorizer = unifiedAuthorizer;
    if (authorizer == null) {
      return const MediaDeletionProtectionDecision(
        canDelete: false,
        reason: 'missing_unified_authorizer',
      );
    }
    final allowed = await authorizer(trimmed);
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
