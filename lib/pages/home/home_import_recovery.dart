part of '../home_shell_page.dart';

extension _HomeImportRecovery on _HomeShellPageState {
  static final Expando<bool> _pendingImportActionBusy = Expando<bool>(
    'homePendingImportActionBusy',
  );

  bool _hasVerifiedBatchOwnership(MediaImportResult batch) {
    final batchOpId = batch.operationId?.trim();
    if (batchOpId == null || batchOpId.isEmpty) return false;
    for (final photo in batch.photos) {
      final photoOpId = photo.operationId?.trim();
      if (photoOpId == null || photoOpId.isEmpty || photoOpId != batchOpId) {
        return false;
      }
    }
    return true;
  }

  bool _hasCompatibleCommittedOwnership(
    AlbumLibraryStore store,
    ImportedPhotoRecord record,
    String batchOpId,
  ) {
    final path = record.path.trim();
    if (path.isEmpty) return false;
    if (store.isPhotoPathDeletedOrPending(path)) return true;

    final matchedIds = <String>[];
    for (final entry in store.allPhotoEntries()) {
      if (entry.photo.assetPath.trim() == path) {
        matchedIds.add(entry.photo.id);
      }
    }
    for (final item in store.trashItems) {
      for (final photo in item.allPhotos) {
        if (photo.assetPath.trim() == path) {
          matchedIds.add(photo.id);
        }
      }
    }
    if (matchedIds.isEmpty) return false;

    for (final id in matchedIds) {
      if (id.startsWith('import:')) {
        final parts = id.split(':');
        if (parts.length >= 3 && parts[1] != batchOpId) {
          return false;
        }
      }
    }
    return true;
  }

  bool _isSharedRecoveryAlbum(String albumId) {
    final space = _activeCoupleSpaceStore;
    if (space == null) return false;
    return widget.coupleLibraryBridge?.layerForAlbum(albumId) ==
        SpaceIsolationLayer.shared;
  }

  bool _hasSharedRecoveryAuthorization(String albumId) {
    if (!_isSharedRecoveryAlbum(albumId)) return true;
    final space = _activeCoupleSpaceStore;
    if (space == null) return false;
    return space.isLoaded &&
        !space.loadFailed &&
        !space.isStorageFrozen &&
        !space.isCurrentDeviceRevoked &&
        !space.isAuthorizationUnverified &&
        // An unpaired local album may inherit the default shared layer.
        (space.isPaired ||
            (space.space.partner == null &&
                space.mergeEngine.albumForMedia(albumId) == null));
  }

  List<String> _attachedPhotoIdsForRecoveryBatch(
    AlbumLibraryStore store,
    MediaImportResult batch,
  ) {
    final paths = batch.photos
        .map((photo) => photo.path.trim())
        .where((path) => path.isNotEmpty)
        .toSet();
    final ids = <String>[];
    final seen = <String>{};
    for (final entry in store.allPhotoEntries()) {
      final path = entry.photo.assetPath.trim();
      if (paths.contains(path) && seen.add(entry.photo.id)) {
        ids.add(entry.photo.id);
      }
    }
    return ids;
  }

  Future<bool> _ensureLibraryCleanlyPersisted(AlbumLibraryStore store) async {
    if (!store.isLoaded || store.loadFailed || store.isStorageFrozen) {
      return false;
    }
    if (store.hasUnpersistedChanges ||
        store.lastPersistenceErrorNotifier.value != null) {
      try {
        await store.flushChanges();
      } catch (_) {
        return false;
      }
    }
    return store.isLoaded &&
        !store.loadFailed &&
        !store.isStorageFrozen &&
        !store.hasUnpersistedChanges &&
        store.lastPersistenceErrorNotifier.value == null;
  }

  Future<bool> _confirmRecoveredImport(
    AlbumLibraryStore store,
    MediaImportResult batch,
    bool Function() active,
  ) async {
    final op = batch.operationId!;
    final history = ImportReportHistoryStore.instance;
    final service = MediaImportService.instance;
    if (!active()) return false;
    if (!store.usesDetailedStorage) {
      return service.acknowledgeImport(op).catchError((Object _) => false);
    }
    final epoch = history.libraryEpoch;
    bool valid() =>
        active() &&
        history.libraryEpoch == epoch &&
        !store.isStorageFrozen &&
        !store.hasUnpersistedChanges &&
        !GuestShowcaseLockController.instance.locked;
    await history.load();
    if (history.loadFailed || !valid()) return false;
    final id = batch.batchId ?? 'legacy_$op';
    ImportReport? current() =>
        history.reports.where((r) => r.batchId == id).firstOrNull;
    final local = <int, String>{}, photos = <int, String>{};
    final albumId = current()?.targetAlbumId;
    if (batch.batchId != null &&
        (albumId == null ||
            !_hasSharedRecoveryAuthorization(albumId) ||
            store.albumById(albumId) == null)) {
      return false;
    }
    final existing = current();
    if (batch.batchId != null &&
        (existing == null ||
            !existing.owns(op) ||
            !listEquals(existing.indicesFor(op), batch.sourceIndices))) {
      return false;
    }
    // A durable, resolved report remains valid after a later user deletion.
    if (existing != null && existing.owns(op) && existing.chunkResolved(op)) {
      if (!valid() ||
          !await history.finishBatch(
            batchId: id,
            remainingOutcomes: const {},
          ) ||
          !valid() ||
          !await service
              .acknowledgeImport(op)
              .catchError((Object _) => false)) {
        return false;
      }
      return valid() &&
          await history.markAcknowledged(batchId: id, operationId: op);
    }
    for (final photo in batch.photos) {
      final i = photo.itemIndex;
      if (i == null || i < 0 || local.containsKey(i)) return false;
      final attached = store
          .allPhotoEntries()
          .where((e) => e.photo.assetPath == photo.path)
          .firstOrNull;
      if (attached != null &&
          (albumId == null ||
              albumId == 'legacy' ||
              store
                  .albumById(albumId)!
                  .photos
                  .any((p) => p.id == attached.photo.id))) {
        local[i] = 'imported';
        photos[i] = attached.photo.id;
      } else {
        local[i] = 'needs_verification';
      }
    }
    for (final item in batch.skippedItems) {
      final photo = albumId == null
          ? null
          : store
                .albumById(albumId)
                ?.photos
                .where(
                  (p) =>
                      p.id == item.matchedPhotoId &&
                      !p.isMotion &&
                      p.motionVideoPath == null,
                )
                .firstOrNull;
      if (local.containsKey(item.index) ||
          photo == null ||
          !await item.verifyOriginal(
            currentPath: photo.assetPath,
            currentSha256: photo.sha256,
          ) ||
          !valid()) {
        return false;
      }
      local[item.index] = 'exact_skipped';
      photos[item.index] = item.matchedPhotoId;
    }
    for (final i in batch.failedItems.keys) {
      if (local.containsKey(i)) return false;
      local[i] = batch.failedItems[i] == 'interrupted'
          ? 'needs_verification'
          : 'failed';
    }
    if (batch.batchId == null) {
      if (local.isEmpty || local.keys.any((i) => i < 0 || i >= 10000)) {
        return false;
      }
      final total = local.keys.reduce((a, b) => a > b ? a : b) + 1;
      if (current() == null &&
          !await history.beginBatch(
            batchId: id,
            targetAlbumId: 'legacy',
            totalRequested: total,
          )) {
        return false;
      }
      if (!valid()) return false;
      if (!current()!.owns(op) &&
          !await history.planChunk(
            batchId: id,
            operationId: op,
            chunkIndex: 0,
            attemptId: 0,
            sourceIndices: List.generate(total, (i) => i),
          )) {
        return false;
      }
    }
    final report = current();
    if (!valid() || report == null || !report.owns(op)) return false;
    final indices = report.indicesFor(op);
    if (local.keys.any((i) => i < 0 || i >= indices.length) ||
        batch.batchId != null && !listEquals(indices, batch.sourceIndices)) {
      return false;
    }
    if (batch.batchId != null &&
        (local.length != indices.length ||
            local.containsValue('needs_verification'))) {
      return false;
    }
    if (report.committed(op)) {
      if (!await history.resolveChunk(
        batchId: id,
        operationId: op,
        outcomes: {for (final e in local.entries) indices[e.key]: e.value},
        photoIds: {for (final e in photos.entries) indices[e.key]: e.value},
        failureCodes: {
          for (final e in batch.failedItems.entries) indices[e.key]: e.value,
        },
      )) {
        return false;
      }
    } else {
      if (!await history.commitChunk(
        batchId: id,
        operationId: op,
        ackPending: true,
        outcomes: {for (final e in local.entries) indices[e.key]: e.value},
        photoIds: {for (final e in photos.entries) indices[e.key]: e.value},
        failureCodes: {
          for (final e in batch.failedItems.entries) indices[e.key]: e.value,
        },
      )) {
        return false;
      }
    }
    if (!valid() ||
        !await history.finishBatch(batchId: id, remainingOutcomes: const {}) ||
        !valid()) {
      return false;
    }
    // The library may change while the report snapshot is written.
    if (batch.batchId != null) {
      final target = store.albumById(report.targetAlbumId);
      if (target == null ||
          !_hasSharedRecoveryAuthorization(report.targetAlbumId) ||
          local.length != indices.length ||
          !batch.photos.every(
            (record) => target.photos.any(
              (p) => p.id == record.stablePhotoId && p.assetPath == record.path,
            ),
          ) ||
          !batch.skippedItems.every(
            (item) => target.photos.any(
              (p) =>
                  p.id == item.matchedPhotoId &&
                  !p.isMotion &&
                  p.motionVideoPath == null &&
                  p.assetPath == item.originalPath &&
                  p.sha256?.toLowerCase() == item.originalSha256,
            ),
          )) {
        return false;
      }
    }
    if (!await service.acknowledgeImport(op).catchError((Object _) => false)) {
      return false;
    }
    return valid() &&
        await history.markAcknowledged(batchId: id, operationId: op);
  }

  Future<void> _handleResumePendingImports(AdaptivePhotoTheme theme) async {
    if (_pendingImportActionBusy[this] == true ||
        GuestShowcaseLockController.instance.locked) {
      return;
    }
    final store = widget.libraryStore;
    final coordinator = BackgroundImportCoordinator.instance;
    if (!store.isLoaded || store.loadFailed || store.isStorageFrozen) {
      GlassToast.show(
        context,
        '当前图库正在备份或暂不可写，已保留未完成的导入记录，请稍后重试',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    if (coordinator.hasActiveOrQueuedWork) {
      GlassToast.show(
        context,
        '当前有后台导入正在进行，已保留未完成的导入记录，请完成后重试',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    if (!coordinator.tryBeginPendingImportAction()) {
      GlassToast.show(
        context,
        '图库恢复中，请稍后重试',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    _pendingImportActionBusy[this] = true;
    var concurrentImportObserved = coordinator.hasActiveOrQueuedWork;
    void onCoordinatorChanged() {
      if (coordinator.hasActiveOrQueuedWork || coordinator.state.isActive) {
        concurrentImportObserved = true;
      }
    }

    var guestLockChanged = false;
    void onGuestLockChanged() => guestLockChanged = true;
    bool active() => mounted && !guestLockChanged &&
        !GuestShowcaseLockController.instance.locked;
    GuestShowcaseLockController.instance.addListener(onGuestLockChanged);
    coordinator.stateListenable.addListener(onCoordinatorChanged);
    try {
      final service = MediaImportService.instance;
      final scan = await service.listPendingImportsDetailed();
      if (!mounted || !active()) return;

      if (concurrentImportObserved || coordinator.hasActiveOrQueuedWork) {
        GlassToast.show(
          context,
          '检测到新的后台导入正在进行，已保留待恢复记录，请完成后重试',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }

      if (scan.readFailed) {
        GlassToast.show(
          context,
          '暂无法读取未完成的导入记录，已保留原文件，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      if (scan.batches.isEmpty) {
        if (scan.hasUnresolvedIssues) {
          GlassToast.show(
            context,
            '部分未完成导入记录暂不可读或格式异常，已保留原文件，请稍后重试',
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }
        if (scan.hasDeferredWork) {
          GlassToast.show(
            context,
            '仍有导入正在处理或等待完成，已保留暂存文件',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        if (scan.legacyResponse) {
          GlassToast.show(
            context,
            '未发现可自动恢复的记录，已保留暂存文件供稍后重试',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        // Verified clean on native journals: recheck staging files with explicit error handling.
        final remainingStaging = await service.getPendingImportFilesDetailed();
        if (!mounted || !active()) return;
        if (remainingStaging.readFailed ||
            concurrentImportObserved ||
            coordinator.hasActiveOrQueuedWork) {
          GlassToast.show(
            context,
            '暂无法核实暂存目录状态，已保留待恢复入口，请稍后重试',
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }
        if (remainingStaging.files.isEmpty) {
          store.clearPendingImportFiles();
          GlassToast.show(
            context,
            '未发现待恢复的导入记录',
            theme: theme,
            icon: Icons.check_circle_outline_rounded,
          );
        } else {
          store.setPendingImportBannerState(
            PendingImportBannerState(stagingFiles: remainingStaging.files),
          );
          GlassToast.show(
            context,
            '未发现待恢复照片，仍有孤立暂存可按需手动清理',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
        }
        return;
      }

      final activePaths = store.collectAllActiveMediaPaths();
      final seenPaths = <String>{};
      final unclaimedRecords = <ImportedPhotoRecord>[];
      final verifiedBatches = <MediaImportResult>[];
      var hasUnverifiedOwnership = false;

      final history = ImportReportHistoryStore.instance;
      final targets = <String>{};
      if (scan.batches.any((b) => b.batchId != null)) {
        await history.load();
        if (!mounted || !active()) return;
      }
      for (final batch in scan.batches) {
        if (!mounted || !active()) return;
        if (batch.batchId != null) {
          final report = history.reports
              .where(
                (r) =>
                    r.batchId == batch.batchId &&
                    r.owns(batch.operationId ?? ''),
              )
              .firstOrNull;
          if (history.loadFailed ||
              report == null ||
              store.albumById(report.targetAlbumId) == null ||
              !_hasSharedRecoveryAuthorization(report.targetAlbumId) ||
              !report.matches(
                batch.operationId!,
                batch.chunkIndex,
                batch.attemptId,
                batch.sourceIndices,
              )) {
            hasUnverifiedOwnership = true;
            continue;
          }
          if (batch.photos.any((p) => !activePaths.contains(p.path))) {
            if (targets.isNotEmpty && !targets.contains(report.targetAlbumId)) {
              hasUnverifiedOwnership = true;
              continue;
            }
            targets.add(report.targetAlbumId);
          }
        }
        if (!_hasVerifiedBatchOwnership(batch)) {
          hasUnverifiedOwnership = true;
          continue;
        }
        verifiedBatches.add(batch);
        for (final photo in batch.photos) {
          final path = photo.path.trim();
          if (path.isEmpty ||
              activePaths.contains(path) ||
              !seenPaths.add(path)) {
            continue;
          }
          unclaimedRecords.add(photo);
        }
      }

      final hasRetainedPending =
          scan.hasUnresolvedIssues ||
          scan.hasDeferredWork ||
          scan.legacyResponse ||
          hasUnverifiedOwnership;

      if (verifiedBatches.isEmpty) {
        GlassToast.show(
          context,
          '检测到归属不明的导入记录，已保留原文件且未确认清理，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      if (unclaimedRecords.isEmpty) {
        final cleanlyPersisted = await _ensureLibraryCleanlyPersisted(store);
        if (!mounted || !active()) return;
        if (!cleanlyPersisted ||
            concurrentImportObserved ||
            coordinator.hasActiveOrQueuedWork) {
          GlassToast.show(
            context,
            '当前图库尚有未落盘更改或状态异常，已保留待恢复记录，请稍后重试',
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }

        var allAcked = true;
        var ownershipConflict = false;
        var triageFailed = false;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        for (final batch in verifiedBatches) {
          if (!mounted || !active()) return;
          final batchOpId = batch.operationId!.trim();
          final compatible = batch.photos.every(
            (photo) =>
                _hasCompatibleCommittedOwnership(store, photo, batchOpId),
          );
          if (!compatible) {
            ownershipConflict = true;
            allAcked = false;
            continue;
          }
          if (store.isStorageFrozen ||
              store.hasUnpersistedChanges ||
              store.lastPersistenceErrorNotifier.value != null ||
              concurrentImportObserved ||
              coordinator.hasActiveOrQueuedWork) {
            allAcked = false;
            break;
          }
          if (store.usesDetailedStorage) {
            final attachedIds = _attachedPhotoIdsForRecoveryBatch(store, batch);
            if (attachedIds.isNotEmpty) {
              try {
                await ImportTriageStore.instance.recordOperationChunk(
                  operationId: batchOpId,
                  createdAtMs: nowMs,
                  photoIds: attachedIds,
                );
              } catch (_) {
                triageFailed = true;
                allAcked = false;
                continue;
              }
            }
          }
          final acked = await _confirmRecoveredImport(
            store,
            batch,
            () =>
                active() &&
                !concurrentImportObserved &&
                !coordinator.hasActiveOrQueuedWork,
          );
          if (!acked) {
            allAcked = false;
          }
        }
        if (!mounted || !active()) return;

        if (!allAcked ||
            ownershipConflict ||
            triageFailed ||
            hasRetainedPending) {
          GlassToast.show(
            context,
            triageFailed
                ? '待整理状态尚未保存，已保留待恢复入口，请稍后重试'
                : (ownershipConflict
                      ? '部分记录归属未核实，已保留待恢复入口，请稍后重试'
                      : (!allAcked
                            ? '部分导入记录尚未完成确认，已保留待恢复入口，请稍后重试'
                            : '已核对可读记录，仍有未核实或暂不可读的导入已保留，请稍后重试')),
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }

        final remainingStaging = await service.getPendingImportFilesDetailed();
        if (!mounted || !active()) return;
        if (remainingStaging.readFailed ||
            concurrentImportObserved ||
            coordinator.hasActiveOrQueuedWork) {
          GlassToast.show(
            context,
            '导入记录已核对，但暂存目录读取失败，已保留入口供重试',
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }
        if (remainingStaging.files.isEmpty) {
          store.clearPendingImportFiles();
        } else {
          store.setPendingImportBannerState(
            PendingImportBannerState(stagingFiles: remainingStaging.files),
          );
        }
        GlassToast.show(
          context,
          '已完成导入记录核对',
          theme: theme,
          icon: Icons.check_circle_outline_rounded,
        );
        return;
      }

      String? targetAlbumId;
      if (targets.isNotEmpty) {
        targetAlbumId = targets.single;
      } else if (store.albums.isEmpty) {
        final created = await showCreateOrEditAlbumSheet(
          context,
          libraryStore: store,
          theme: theme,
        );
        targetAlbumId = created?.albumId;
      } else if (store.albums.length == 1 &&
          !_isSharedRecoveryAlbum(store.albums.first.albumId)) {
        targetAlbumId = store.albums.first.albumId;
      } else {
        targetAlbumId = await showMovePhotosSheet(
          context,
          libraryStore: store,
          theme: theme,
        );
      }
      if (targetAlbumId == null ||
          !mounted || !active() ||
          GuestShowcaseLockController.instance.locked) {
        return;
      }

      if (!_hasSharedRecoveryAuthorization(targetAlbumId)) {
        GlassToast.show(
          context,
          '当前无法自动转入未经授权的共享相册，请先新建或选择本机相册',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      if (!store.isLoaded ||
          store.loadFailed ||
          store.isStorageFrozen ||
          concurrentImportObserved ||
          coordinator.hasActiveOrQueuedWork) {
        GlassToast.show(
          context,
          '当前图库暂不可写或有新导入进行中，已保留未完成的导入记录，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      await store.addPhotosToAlbum(targetAlbumId, unclaimedRecords);
      if (!mounted || !active()) return;

      var persisted = false;
      try {
        await store.flushChanges();
        if (!store.isLoaded ||
            store.loadFailed ||
            store.isStorageFrozen ||
            store.hasUnpersistedChanges ||
            store.lastPersistenceErrorNotifier.value != null) {
          throw StateError('Imported photos were not durably saved');
        }
        final activeRecords = unclaimedRecords
            .where((photo) => !store.isPhotoPathDeletedOrPending(photo.path))
            .toList(growable: false);
        if (activeRecords.isNotEmpty &&
            !activeRecords.every(
              (photo) => store.containsPhotoPath(photo.path),
            )) {
          throw StateError('Missing an imported photo reference');
        }
        persisted = true;
      } catch (_) {
        persisted = false;
      }
      if (!persisted) {
        if (mounted && active()) {
          GlassToast.show(
            context,
            '照片尚未保存，可从「继续上次导入」重试。',
            theme: theme,
            icon: Icons.warning_amber_rounded,
            duration: const Duration(milliseconds: 2200),
          );
        }
        return;
      }

      var allAcked = true;
      var triageFailed = false;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (final batch in verifiedBatches) {
        if (!mounted || !active()) return;
        final batchOpId = batch.operationId!.trim();
        final compatible = batch.photos.every(
          (photo) => _hasCompatibleCommittedOwnership(store, photo, batchOpId),
        );
        if (!compatible ||
            store.hasUnpersistedChanges ||
            store.isStorageFrozen ||
            store.lastPersistenceErrorNotifier.value != null ||
            concurrentImportObserved ||
            coordinator.hasActiveOrQueuedWork) {
          allAcked = false;
          continue;
        }
        if (store.usesDetailedStorage) {
          final attachedIds = _attachedPhotoIdsForRecoveryBatch(store, batch);
          if (attachedIds.isNotEmpty) {
            try {
              await ImportTriageStore.instance.recordOperationChunk(
                operationId: batchOpId,
                createdAtMs: nowMs,
                photoIds: attachedIds,
              );
            } catch (_) {
              triageFailed = true;
              allAcked = false;
              continue;
            }
          }
        }
        final acked = await _confirmRecoveredImport(
          store,
          batch,
          () =>
              active() &&
              !concurrentImportObserved &&
              !coordinator.hasActiveOrQueuedWork,
        );
        if (!acked) {
          allAcked = false;
        }
      }
      if (!mounted || !active()) return;

      if (!allAcked || triageFailed || hasRetainedPending) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          triageFailed
              ? '已恢复导入 ${unclaimedRecords.length} 张照片，但待整理未落盘，已保留待恢复入口'
              : (!allAcked
                    ? '已恢复导入 ${unclaimedRecords.length} 张照片，部分记录待确认可稍后重试'
                    : '已恢复导入 ${unclaimedRecords.length} 张照片，另有未核实记录已保留'),
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }

      final remainingStaging = await service.getPendingImportFilesDetailed();
      if (!mounted || !active()) return;
      if (remainingStaging.readFailed ||
          concurrentImportObserved ||
          coordinator.hasActiveOrQueuedWork) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已恢复导入 ${unclaimedRecords.length} 张照片，暂存目录待稍后复核',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      if (remainingStaging.files.isEmpty) {
        store.clearPendingImportFiles();
      } else {
        store.setPendingImportBannerState(
          PendingImportBannerState(stagingFiles: remainingStaging.files),
        );
      }
      V3HapticsBridge.trigger('heart_bloom');
      GlassToast.show(
        context,
        '已恢复导入 ${unclaimedRecords.length} 张照片',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
    } finally {
      GuestShowcaseLockController.instance.removeListener(onGuestLockChanged);
      coordinator.stateListenable.removeListener(onCoordinatorChanged);
      _pendingImportActionBusy[this] = false;
      coordinator.endPendingImportAction();
    }
  }

  Future<void> _handleDismissPendingImports(AdaptivePhotoTheme theme) async {
    if (_pendingImportActionBusy[this] == true ||
        GuestShowcaseLockController.instance.locked) {
      return;
    }
    final store = widget.libraryStore;
    final coordinator = BackgroundImportCoordinator.instance;
    if (!store.isLoaded ||
        store.loadFailed ||
        store.isStorageFrozen ||
        coordinator.hasActiveOrQueuedWork) {
      GlassToast.show(
        context,
        '当前有导入或存储维护进行中，暂不可清理暂存文件',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    if (!coordinator.tryBeginPendingImportAction()) {
      GlassToast.show(
        context,
        '图库恢复中，请稍后重试',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    _pendingImportActionBusy[this] = true;
    var concurrentImportObserved = coordinator.hasActiveOrQueuedWork;
    void onCoordinatorChanged() {
      if (coordinator.hasActiveOrQueuedWork || coordinator.state.isActive) {
        concurrentImportObserved = true;
      }
    }

    var guestLockChanged = false;
    void onGuestLockChanged() => guestLockChanged = true;
    bool active() => mounted && !guestLockChanged &&
        !GuestShowcaseLockController.instance.locked;
    GuestShowcaseLockController.instance.addListener(onGuestLockChanged);
    coordinator.stateListenable.addListener(onCoordinatorChanged);
    try {
      final service = MediaImportService.instance;
      final scan = await service.listPendingImportsDetailed();
      if (!mounted || !active()) return;

      if (!scan.isVerifiedClean) {
        GlassToast.show(
          context,
          '仍有待恢复、暂不可读或处理中的导入记录，已保留原文件，请先重试恢复',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      if (!store.isLoaded ||
          store.loadFailed ||
          store.isStorageFrozen ||
          concurrentImportObserved ||
          coordinator.hasActiveOrQueuedWork) {
        GlassToast.show(
          context,
          '当前有导入或存储维护进行中，暂不可清理暂存文件',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }

      final cleared = await service.clearPendingImportFiles().catchError(
        (Object _) => false,
      );
      if (!mounted || !active()) return;
      if (!cleared) {
        GlassToast.show(
          context,
          '暂存清理未完成，已保留待恢复入口，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      final remainingStaging = await service.getPendingImportFilesDetailed();
      if (!mounted || !active()) return;
      if (remainingStaging.readFailed ||
          concurrentImportObserved ||
          coordinator.hasActiveOrQueuedWork) {
        GlassToast.show(
          context,
          '暂无法核实清理结果，已保留待恢复入口，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }
      if (remainingStaging.files.isEmpty) {
        store.clearPendingImportFiles();
      } else {
        store.setPendingImportBannerState(
          PendingImportBannerState(stagingFiles: remainingStaging.files),
        );
      }
    } finally {
      GuestShowcaseLockController.instance.removeListener(onGuestLockChanged);
      coordinator.stateListenable.removeListener(onCoordinatorChanged);
      _pendingImportActionBusy[this] = false;
      coordinator.endPendingImportAction();
    }
  }
}
