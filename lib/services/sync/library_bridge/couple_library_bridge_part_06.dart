part of '../couple_library_bridge.dart';

extension CoupleLibraryBridgePart06 on CoupleLibraryBridge {
  /// R8：远端过滤检查点合入合并引擎后的增量物化入口。
  ///
  /// 复用 R1 确定性单源物化 [_reconcileSyncedPhotoState] 统一处理活跃照与回收站墓碑，
  /// 并幂等同步共享相册、微语/日记/语音/莫兰迪高亮、双心收藏、100 事、火漆胶囊与纪念日。
  Future<void> _onRemoteFilteredCheckpointMerged(
    FilteredSnapshotMergeResult diff,
  ) async {
    final hasAnyAffected =
        diff.didMutate ||
        diff.affectedAlbumIds.isNotEmpty ||
        diff.affectedPhotoIds.isNotEmpty ||
        diff.affectedDiaryIds.isNotEmpty ||
        diff.affectedHeartPhotoIds.isNotEmpty ||
        diff.affectedBucketIds.isNotEmpty ||
        diff.affectedCapsuleIds.isNotEmpty ||
        diff.anniversariesUpdated;
    if (_disposed || !hasAnyAffected) return;

    var bridgeStateDirty = false;
    final photoIdsToReconcile = <String>{};
    final albumsNeedingReorder = <String>{};
    final bucketIdsToMaterialize = <String>[];
    final capsuleIdsToMaterialize = <String>[];

    _applyingRemoteDepth += 1;
    try {
      // 1. 共享相册元信息（仅放行 shared 且非未揭晓惊喜）
      final sortedAlbumIds = diff.affectedAlbumIds.toList()..sort();
      for (final albumId in sortedAlbumIds) {
        if (albumId.trim().isEmpty ||
            CoupleLibraryBridge._isUnsafeText(albumId)) {
          if (albumId.trim().isNotEmpty) _blockedVaultMutationCount += 1;
          continue;
        }
        final meta = coupleSpaceStore.mergeEngine.albums[albumId];
        if (meta == null) continue;
        if (meta.layer != SpaceIsolationLayer.shared || meta.isSealedSurprise) {
          continue;
        }
        if (_albumLayers[meta.albumId] != meta.layer) {
          _albumLayers[meta.albumId] = meta.layer;
          bridgeStateDirty = true;
        }
        libraryStore.applySyncedAlbumMutation(
          SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.upsertAlbum,
            albumId: meta.albumId,
            albumTitle: meta.title,
          ),
        );
        for (final rec in coupleSpaceStore.mergeEngine.photos.values) {
          if (rec.albumId == meta.albumId) {
            photoIdsToReconcile.add(rec.photoId);
          }
        }
      }

      // 2. 照片与共同回收站墓碑（经 R1 合并终态统一物化，活跃照进相册、已删进回收站且绝不复活）
      for (final rawId in diff.affectedPhotoIds) {
        final canonical = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
          rawId,
        );
        if (canonical.isNotEmpty) {
          photoIdsToReconcile.add(canonical);
        }
      }
      final sortedPhotoIds = photoIdsToReconcile.toList()..sort();
      final myMemberId = coupleSpaceStore.myMemberId;
      for (final canonicalId in sortedPhotoIds) {
        final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
        if (record != null && record.hiddenByMemberIds.contains(myMemberId)) {
          if (_hiddenForMePhotoIds.add(record.photoId)) {
            bridgeStateDirty = true;
          }
          for (final alias in record.aliasPhotoIds) {
            if (_hiddenForMePhotoIds.add(alias)) {
              bridgeStateDirty = true;
            }
          }
        }
        _reconcileSyncedPhotoState(canonicalId, albumsNeedingReorder);
      }
      // Revoke search visibility before yielding to storage or indexing work.
      libraryStore.setHiddenSearchIds(hiddenForMePhotoIds);
      _applySyncedAlbumReorders(albumsNeedingReorder);

      // 3. 微语 / 交换日记 / 语音留声 / 莫兰迪选字高亮
      if (interactionStore != null && diff.affectedDiaryIds.isNotEmpty) {
        final sortedDiaryIds = diff.affectedDiaryIds.toList()..sort();
        for (final entryId in sortedDiaryIds) {
          final entry = coupleSpaceStore.mergeEngine.diaryEntryById(entryId);
          if (entry == null) continue;
          if (_materializeRemoteDiaryEntry(entry)) {
            bridgeStateDirty = true;
          }
        }
      }

      // 4. 双心收藏态同步至本地 MemoryInteractionStore
      if (interactionStore != null && diff.affectedHeartPhotoIds.isNotEmpty) {
        final sortedHeartIds = diff.affectedHeartPhotoIds.toList()..sort();
        for (final rawId in sortedHeartIds) {
          final canonicalId = coupleSpaceStore.mergeEngine
              .resolveCanonicalPhotoId(rawId);
          if (canonicalId.isEmpty ||
              CoupleLibraryBridge._isUnsafeText(canonicalId)) {
            continue;
          }
          final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
          if (record != null && record.layer != SpaceIsolationLayer.shared) {
            continue;
          }
          final mineLiked = coupleSpaceStore.mergeEngine
              .likedMemberIdsFor(canonicalId)
              .contains(myMemberId);
          interactionStore!.setFavorite(canonicalId, mineLiked);
        }
      }

      // 5. 纪念日与主纪念日快照
      if (diff.anniversariesUpdated) {
        _materializeRemoteAnniversaries(
          rawAnniversaries: coupleSpaceStore.mergeEngine.anniversariesSnapshot,
          primaryAnniversaryDate:
              coupleSpaceStore.mergeEngine.primaryAnniversaryDateSnapshot,
        );
      }

      if (ritualsStore != null) {
        bucketIdsToMaterialize.addAll(diff.affectedBucketIds.toList()..sort());
        capsuleIdsToMaterialize.addAll(
          diff.affectedCapsuleIds.toList()..sort(),
        );
      }
    } finally {
      _applyingRemoteDepth -= 1;
    }

    if (bridgeStateDirty && !_disposed) {
      coupleSpaceStore.requestPersist();
    }

    // 6. 100 件恋爱小事与火漆时间胶囊（RitualsStore 异步持久化）
    if (!_disposed && ritualsStore != null) {
      for (final itemId in bucketIdsToMaterialize) {
        if (_disposed) break;
        await _materializeRemoteBucketRecord(itemId);
      }
      for (final capsuleId in capsuleIdsToMaterialize) {
        if (_disposed) break;
        await _materializeRemoteCapsuleNotice(capsuleId);
      }
    }

    // 7. 安全刷新图库持久化（非阻塞阻断，存储冻结或无盘测试环境安全降级，真实落盘异常记录脱敏诊断）
    if (!_disposed && !libraryStore.isStorageFrozen) {
      try {
        await libraryStore.flushChanges();
      } on MissingPluginException {
        // 无原生存储插件测试环境忽略
      } on PlatformException catch (e) {
        DiagnosticLogService.instance.record(
          module: 'sync_bridge',
          action: 'flush_library',
          code: e.code,
        );
      } catch (e) {
        DiagnosticLogService.instance.record(
          module: 'sync_bridge',
          action: 'flush_library',
          code: e.runtimeType.toString(),
        );
      }
    }

    if (!_disposed &&
        pendingPhotoMediaUploadCount > 0 &&
        _isTransportReadyForMediaUpload(coupleSpaceStore.activeTransport)) {
      unawaited(retryPendingPhotoMediaUploads(scanMissingShared: false));
    }
  }

  void _applySyncedAlbumReorders(Set<String> albumsNeedingReorder) {
    if (albumsNeedingReorder.isEmpty) return;
    final sortedAlbumIds = albumsNeedingReorder.toList()..sort();
    for (final albumId in sortedAlbumIds) {
      final orderedRecords = coupleSpaceStore.visiblePhotosInAlbum(albumId);
      if (orderedRecords.length >= 2) {
        libraryStore.applySyncedAlbumMutation(
          SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.reorderAlbumByPhotoIds,
            albumId: albumId,
            orderedPhotoIds: orderedRecords
                .map((r) => r.photoId)
                .toList(growable: false),
          ),
        );
      }
    }
  }

  PhotoItem? _findExistingLocalPhotoAnywhere({
    required String albumId,
    required Set<String> candidateIds,
    required String normalizedSha256,
  }) {
    PhotoItem? fallbackRemote;
    bool matchesPhoto(PhotoItem p, String photoAlbumId) {
      if (candidateIds.contains(p.id)) return true;
      if (normalizedSha256.isNotEmpty &&
          albumId.isNotEmpty &&
          photoAlbumId == albumId &&
          (p.sha256?.trim().toLowerCase() ?? '') == normalizedSha256) {
        return true;
      }
      return false;
    }

    // 优先检查目标相册活跃照片
    final targetAlbum = albumId.isNotEmpty
        ? libraryStore.albumById(albumId)
        : null;
    if (targetAlbum != null) {
      for (final p in targetAlbum.photos) {
        if (!matchesPhoto(p, targetAlbum.albumId)) continue;
        if (!p.assetPath.trim().startsWith(
              PhotoImageProviders.syncBlobScheme,
            ) &&
            !CoupleLibraryBridge._isVaultPath(p.assetPath)) {
          return p;
        }
        fallbackRemote ??= p;
      }
    }

    // 再扫描全部相册活跃照片
    for (final album in libraryStore.albums) {
      if (album.albumId == albumId) continue;
      for (final p in album.photos) {
        if (!matchesPhoto(p, album.albumId)) continue;
        if (!p.assetPath.trim().startsWith(
              PhotoImageProviders.syncBlobScheme,
            ) &&
            !CoupleLibraryBridge._isVaultPath(p.assetPath)) {
          return p;
        }
        fallbackRemote ??= p;
      }
    }

    // 最后检查本地回收站照片（保留已知本地原图路径）
    for (final item in libraryStore.trashItems) {
      if (item.kind != TrashItemKind.photo || item.photo == null) continue;
      final p = item.photo!;
      if (!matchesPhoto(p, item.originalAlbumId.trim())) continue;
      if (!p.assetPath.trim().startsWith(PhotoImageProviders.syncBlobScheme) &&
          !CoupleLibraryBridge._isVaultPath(p.assetPath)) {
        return p;
      }
      fallbackRemote ??= p;
    }

    return fallbackRemote;
  }

  /// R1：确定性单源照片终态物化器。
  ///
  /// 以 `coupleSpaceStore.mergeEngine` 合并后的最终状态作为唯一权威源：
  /// - `record.isTrashed == true`：确保活跃相册 0 份、回收站恰好 1 份可恢复条目并保留权威 `deletedAtMs`，不触发下载；
  /// - `record.isTrashed == false`：回收站有旧条目时一次性 `restoreTrashedPhoto` 恢复 1 份并清旧 trash，
  ///   否则 `upsertPhoto` + 字段终态对齐并按需触发展示图下载。
  void _reconcileSyncedPhotoState(
    String canonicalId,
    Set<String> albumsNeedingReorder,
  ) {
    final resolvedId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
      canonicalId,
    );
    if (resolvedId.isEmpty || CoupleLibraryBridge._isUnsafeText(resolvedId)) {
      if (resolvedId.isNotEmpty) _blockedVaultMutationCount += 1;
      return;
    }

    final record = coupleSpaceStore.mergeEngine.photos[resolvedId];
    if (record == null) {
      // 乱序删除先于 upsert 到达时，若本地活跃相册已存在该照片，先安全移入共同回收站；
      // 若本地尚无此照片，等待后续 upsert 到达后结合引擎 isTrashed 墓碑一次性物化进回收站。
      final trashEntry = coupleSpaceStore.mergeEngine.trashBin[resolvedId];
      if (trashEntry != null && !trashEntry.isRestored) {
        final curSpaceId = coupleSpaceStore.space.spaceId.trim();
        if (curSpaceId.isNotEmpty) {
          _purgePendingPhotoMediaForPhoto(
            spaceId: curSpaceId,
            photoId: resolvedId,
          );
        }
        for (final album in libraryStore.albums) {
          if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
            continue;
          }
          final hit = album.photos.any((p) => p.id == resolvedId);
          if (!hit) continue;
          libraryStore.applySyncedAlbumMutation(
            SyncedAlbumMutation(
              kind: SyncedAlbumMutationKind.softTrashPhoto,
              albumId: album.albumId,
              albumTitle: album.title,
              photoId: resolvedId,
              trashedAtMs: trashEntry.deletedAtMs > 0
                  ? trashEntry.deletedAtMs
                  : coupleSpaceStore.currentNowMs(),
            ),
          );
          break;
        }
      }
      return;
    }

    if (record.albumId.trim().isEmpty) return;

    // 安全与三层隔离红线检查：严禁物化私享相册、未揭晓惊喜盲盒或暗室/非法路径内容。
    if (record.layer != SpaceIsolationLayer.shared) {
      final curSpaceId = coupleSpaceStore.space.spaceId.trim();
      if (curSpaceId.isNotEmpty) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: curSpaceId,
          photoId: record.photoId,
        );
      }
      return;
    }
    final albumMeta = coupleSpaceStore.mergeEngine.albums[record.albumId];
    if (albumMeta != null) {
      if (albumMeta.layer != SpaceIsolationLayer.shared ||
          albumMeta.isSealedSurprise) {
        final curSpaceId = coupleSpaceStore.space.spaceId.trim();
        if (curSpaceId.isNotEmpty) {
          _purgePendingPhotoMediaForPhoto(
            spaceId: curSpaceId,
            photoId: record.photoId,
          );
        }
        return;
      }
    } else {
      final localLayer = _albumLayers[record.albumId];
      if (localLayer == SpaceIsolationLayer.personal ||
          localLayer == SpaceIsolationLayer.surpriseDraft) {
        return;
      }
    }

    final effectiveSha = record.sha256.trim().toLowerCase();
    if (CoupleLibraryBridge._isUnsafeText(record.photoId) ||
        CoupleLibraryBridge._isUnsafeText(record.albumId) ||
        CoupleLibraryBridge._isUnsafeText(record.caption) ||
        CoupleLibraryBridge._isUnsafeText(record.location) ||
        CoupleLibraryBridge._isUnsafeText(record.dateLabel) ||
        CoupleLibraryBridge._isUnsafeText(record.weatherTag) ||
        CoupleLibraryBridge._isUnsafeText(effectiveSha) ||
        CoupleLibraryBridge._isVaultPath(record.photoId) ||
        CoupleLibraryBridge._isVaultPath(record.albumId) ||
        CoupleLibraryBridge._isVaultPath(effectiveSha)) {
      _blockedVaultMutationCount += 1;
      return;
    }

    final aliasIds = record.aliasPhotoIds
        .map((id) => id.trim())
        .where(
          (id) =>
              id.isNotEmpty &&
              !CoupleLibraryBridge._isUnsafeText(id) &&
              !CoupleLibraryBridge._isVaultPath(id),
        )
        .toList(growable: false);
    final candidateIds = <String>{record.photoId, ...aliasIds};

    final existingLocal = _findExistingLocalPhotoAnywhere(
      albumId: record.albumId,
      candidateIds: candidateIds,
      normalizedSha256: effectiveSha,
    );
    final existingPath = existingLocal?.assetPath.trim() ?? '';
    final blobKey = CoupleLibraryBridge._thumbBlobTrackingKey(
      effectiveSha,
      record.photoId,
    );
    final resolvedAssetPath =
        (existingPath.isNotEmpty &&
            !existingPath.startsWith(PhotoImageProviders.syncBlobScheme) &&
            !CoupleLibraryBridge._isVaultPath(existingPath))
        ? existingPath
        : '${PhotoImageProviders.syncBlobScheme}$blobKey';

    final resolvedDateLabel = record.dateLabel.isNotEmpty
        ? record.dateLabel
        : AlbumCrudHelper.formatDate(
            DateTime.fromMillisecondsSinceEpoch(
              record.takenAtMs > 0 ? record.takenAtMs : record.createdAtMs,
            ),
          );
    final existingTimeLabel = existingLocal?.timeLabel ?? '';
    final isRemotePhoto = resolvedAssetPath.startsWith(
      PhotoImageProviders.syncBlobScheme,
    );
    final sourceTimeLabel = record.timeLabel;
    final String resolvedTimeLabel;
    if (sourceTimeLabel.isNotEmpty) {
      resolvedTimeLabel = sourceTimeLabel;
    } else if (isRemotePhoto && existingLocal?.takenTimeSource == null) {
      resolvedTimeLabel = PhotoItem.resolveSyncedTimeLabel(
        storedLabel: existingTimeLabel,
        takenAtMs: record.takenAtMs,
        createdAtMs: record.createdAtMs,
      );
    } else {
      resolvedTimeLabel = existingTimeLabel.isNotEmpty
          ? existingTimeLabel
          : '00:00';
    }

    final syncPhoto = PhotoItem(
      mediaType: existingLocal?.mediaType,
      motionVideoPath: existingLocal?.motionVideoPath,
      motionDurationMs: existingLocal?.motionDurationMs,
      hasMotionAudio: existingLocal?.hasMotionAudio,
      motionWidth: existingLocal?.motionWidth,
      motionHeight: existingLocal?.motionHeight,
      motionRotation: existingLocal?.motionRotation,

      id: record.photoId,
      assetPath: resolvedAssetPath,
      timeLabel: resolvedTimeLabel,
      takenTimeSource: isRemotePhoto && sourceTimeLabel.isNotEmpty
          ? PhotoItem.takenTimeSourceSynced
          : existingLocal?.takenTimeSource,
      dateLabel: resolvedDateLabel,
      caption: record.caption,
      aspectHint: (existingLocal != null && existingLocal.aspectHint.isNotEmpty)
          ? existingLocal.aspectHint
          : 'portrait',
      location: record.location,
      weatherTag: record.weatherTag,
      createdAtMs: record.createdAtMs,
      takenAtMs: record.takenAtMs > 0 ? record.takenAtMs : null,
      sha256: effectiveSha.isNotEmpty ? effectiveSha : null,
      fileSizeBytes: record.fileSizeBytes > 0
          ? record.fileSizeBytes
          : existingLocal?.fileSizeBytes,
    );
    if (!_isSafePhotoForSync(syncPhoto)) {
      _blockedVaultMutationCount += 1;
      return;
    }

    if (record.isTrashed) {
      final curSpaceId = coupleSpaceStore.space.spaceId.trim();
      if (curSpaceId.isNotEmpty) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: curSpaceId,
          photoId: record.photoId,
        );
      }
      final trashEntry = coupleSpaceStore.mergeEngine.trashBin[resolvedId];
      final effectiveDeletedAtMs =
          (trashEntry != null && trashEntry.deletedAtMs > 0)
          ? trashEntry.deletedAtMs
          : (record.createdAtMs > 0
                ? record.createdAtMs
                : (record.takenAtMs > 0
                      ? record.takenAtMs
                      : coupleSpaceStore.currentNowMs()));
      libraryStore.applySyncedAlbumMutation(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.softTrashPhoto,
          albumId: record.albumId,
          albumTitle: albumMeta?.title,
          photoId: record.photoId,
          photo: syncPhoto,
          aliasPhotoIds: aliasIds,
          trashedAtMs: effectiveDeletedAtMs,
        ),
      );
      return;
    }

    final hasMatchingTrash = libraryStore.trashItems.any((item) {
      if (item.kind != TrashItemKind.photo || item.photo == null) return false;
      final tp = item.photo!;
      if (candidateIds.contains(tp.id)) return true;
      if (effectiveSha.isNotEmpty &&
          item.originalAlbumId.trim() == record.albumId &&
          (tp.sha256?.trim().toLowerCase() ?? '') == effectiveSha) {
        return true;
      }
      return false;
    });

    if (hasMatchingTrash) {
      libraryStore.applySyncedAlbumMutation(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.restoreTrashedPhoto,
          albumId: record.albumId,
          albumTitle: albumMeta?.title,
          photoId: record.photoId,
          photo: syncPhoto,
          aliasPhotoIds: aliasIds,
        ),
      );
    } else {
      libraryStore.applySyncedAlbumMutation(
        SyncedAlbumMutation(
          kind: SyncedAlbumMutationKind.upsertPhoto,
          albumId: record.albumId,
          albumTitle: albumMeta?.title,
          photoId: record.photoId,
          photo: syncPhoto,
          aliasPhotoIds: aliasIds,
        ),
      );
    }

    // 同步可被清空的文本字段终态，确保与合并引擎 100% 收敛一致。
    libraryStore.applySyncedAlbumMutation(
      SyncedAlbumMutation(
        kind: SyncedAlbumMutationKind.updatePhotoFields,
        albumId: record.albumId,
        photoId: record.photoId,
        photo: syncPhoto,
        aliasPhotoIds: aliasIds,
        photoFields: <String, String>{
          ...record.editFields,
          'caption': record.caption,
          'location': record.location,
          'dateLabel': resolvedDateLabel,
          if (isRemotePhoto || sourceTimeLabel.isNotEmpty)
            'timeLabel': resolvedTimeLabel,
          if (isRemotePhoto && sourceTimeLabel.isNotEmpty)
            'takenTimeSource': PhotoItem.takenTimeSourceSynced,
          'weatherTag': record.weatherTag,
        },
      ),
    );

    albumsNeedingReorder.add(record.albumId);

    // 仅当照片未删且本地无直接本地文件，且远端具备有效下载键时才触发展示图拉取。
    if (resolvedAssetPath.startsWith(PhotoImageProviders.syncBlobScheme) &&
        blobKey.isNotEmpty) {
      unawaited(ensureSyncedPhotoBlobLocal(blobKey: blobKey));
      unawaited(_hydrateMotion(record));
    }
  }

  void _syncRemoteDiaryHighlights(ExchangeDiaryEntry entry) {
    final store = interactionStore;
    if (store == null || entry.text.trim().isEmpty) return;
    final canonicalPhotoId = coupleSpaceStore.mergeEngine
        .resolveCanonicalPhotoId(entry.photoId);
    if (canonicalPhotoId.isEmpty) return;
    final updatedById = store.updateWhisperHighlightsByNoteId(
      photoId: canonicalPhotoId,
      noteId: entry.entryId,
      highlights: entry.highlights,
    );
    if (!updatedById) {
      final trimmedText = entry.text.trim();
      final authorName =
          coupleSpaceStore.space
              .findMember(entry.authorMemberId)
              ?.displayName ??
          '';
      for (final note in store.userWhispersFor(canonicalPhotoId)) {
        if (note.text.trim() == trimmedText &&
            (authorName.isEmpty || note.author == authorName)) {
          store.updateWhisperHighlights(
            photoId: canonicalPhotoId,
            note: note,
            highlights: entry.highlights,
          );
          break;
        }
      }
    }
  }

  bool _materializeRemoteDiaryEntry(ExchangeDiaryEntry entry) {
    final store = interactionStore;
    if (store == null) return false;
    final entryId = entry.entryId.trim();
    if (entryId.isEmpty || CoupleLibraryBridge._isUnsafeText(entryId)) {
      return false;
    }

    final diaryLayer = coupleSpaceStore.mergeEngine.diaryLayerById(entryId);
    if (diaryLayer != null && diaryLayer != SpaceIsolationLayer.shared) {
      return false;
    }
    final canonicalPhotoId = coupleSpaceStore.mergeEngine
        .resolveCanonicalPhotoId(entry.photoId);
    if (canonicalPhotoId.isEmpty ||
        CoupleLibraryBridge._isUnsafeText(canonicalPhotoId)) {
      return false;
    }
    final photoRec = coupleSpaceStore.mergeEngine.photos[canonicalPhotoId];
    if (photoRec != null) {
      if (photoRec.layer != SpaceIsolationLayer.shared) return false;
      final albumMeta = coupleSpaceStore.mergeEngine.albums[photoRec.albumId];
      if (albumMeta != null &&
          (albumMeta.layer != SpaceIsolationLayer.shared ||
              albumMeta.isSealedSurprise)) {
        return false;
      }
    }

    final text = entry.text.trim();
    final voiceHash = entry.voiceBlobHash.trim();
    if ((text.isNotEmpty && CoupleLibraryBridge._isUnsafeText(text)) ||
        (voiceHash.isNotEmpty &&
            (CoupleLibraryBridge._isUnsafeText(voiceHash) ||
                CoupleLibraryBridge._isVaultPath(voiceHash)))) {
      _blockedVaultMutationCount += 1;
      return false;
    }

    final partnerName =
        coupleSpaceStore.space.findMember(entry.authorMemberId)?.displayName ??
        'Ta';
    final isFirstApply = _appliedRemoteDiaryIds.add(entryId);

    if (isFirstApply) {
      if (text.isNotEmpty) {
        final alreadyPresent = store
            .userWhispersFor(canonicalPhotoId)
            .any((n) => n.noteId == entryId);
        if (alreadyPresent) {
          _syncRemoteDiaryHighlights(entry);
        } else {
          store.addWhisper(
            photoId: canonicalPhotoId,
            author: partnerName,
            text: text,
            noteId: entryId,
            highlights: entry.highlights,
          );
        }
      }
      if (voiceHash.isNotEmpty &&
          entry.voiceDurationMs > 0 &&
          VoiceNoteAttachment.isValidFileName(voiceHash)) {
        store.setVoiceNote(
          canonicalPhotoId,
          VoiceNoteAttachment(
            voiceFileName: voiceHash,
            durationMs: entry.voiceDurationMs,
            waveformBars: VoiceNoteAttachment.normalizeWaveform(
              entry.waveformBars,
            ),
            recordedAtMs: entry.createdAtMs,
            authorLabel: partnerName,
          ),
        );
        final voiceCipherSha = entry.voiceCipherSha256.trim();
        unawaited(
          ensureSyncedVoiceNoteLocal(
            voiceFileName: voiceHash,
            voiceCipherSha256: voiceCipherSha.isNotEmpty
                ? voiceCipherSha
                : null,
          ),
        );
      }
      return true;
    }

    // 已物化条目收到检查点更新时，幂等同步高亮（含清空高亮）与缺失语音。
    if (text.isNotEmpty) {
      _syncRemoteDiaryHighlights(entry);
    }
    if (voiceHash.isNotEmpty &&
        entry.voiceDurationMs > 0 &&
        VoiceNoteAttachment.isValidFileName(voiceHash) &&
        store.voiceNoteFor(canonicalPhotoId) == null) {
      store.setVoiceNote(
        canonicalPhotoId,
        VoiceNoteAttachment(
          voiceFileName: voiceHash,
          durationMs: entry.voiceDurationMs,
          waveformBars: VoiceNoteAttachment.normalizeWaveform(
            entry.waveformBars,
          ),
          recordedAtMs: entry.createdAtMs,
          authorLabel: partnerName,
        ),
      );
      final voiceCipherSha = entry.voiceCipherSha256.trim();
      unawaited(
        ensureSyncedVoiceNoteLocal(
          voiceFileName: voiceHash,
          voiceCipherSha256: voiceCipherSha.isNotEmpty ? voiceCipherSha : null,
        ),
      );
    }
    return false;
  }

  Future<void> _materializeRemoteBucketRecord(String itemId) async {
    final store = ritualsStore;
    if (_disposed || store == null || itemId.trim().isEmpty) return;
    if (CoupleLibraryBridge._isUnsafeText(itemId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final rec = coupleSpaceStore.mergeEngine.bucketRecords[itemId];
    if (rec == null || !rec.isCompleted) return;

    final existing = store.bucketList.completions[itemId];
    var remoteNote = rec.notesByMember[coupleSpaceStore.myMemberId]?.note ?? '';
    if (remoteNote.trim().isEmpty && rec.notesByMember.isNotEmpty) {
      final sortedMembers = rec.notesByMember.keys.toList()..sort();
      for (final memberId in sortedMembers) {
        final candidate = rec.notesByMember[memberId]?.note ?? '';
        if (candidate.trim().isNotEmpty) {
          remoteNote = candidate;
          break;
        }
      }
    }
    final effectiveNote = (existing != null && existing.note.trim().isNotEmpty)
        ? existing.note
        : remoteNote;
    String? remoteLinkedPhoto;
    if (rec.linkedPhotoIds.isNotEmpty) {
      final sortedLinked = rec.linkedPhotoIds.toList()..sort();
      for (final pid in sortedLinked) {
        if (pid.trim().isNotEmpty && !CoupleLibraryBridge._isUnsafeText(pid)) {
          remoteLinkedPhoto = pid.trim();
          break;
        }
      }
    }
    final effectivePhotoId =
        (existing != null && (existing.photoId?.trim().isNotEmpty ?? false))
        ? existing.photoId
        : remoteLinkedPhoto;
    final effectiveCompletedAtMs =
        existing?.completedAtMs ??
        rec.completedAtMs ??
        coupleSpaceStore.currentNowMs();
    if (existing != null &&
        existing.note == effectiveNote &&
        existing.photoId == effectivePhotoId) {
      return;
    }
    await store.completeBucketItem(
      itemId: itemId,
      photoId: effectivePhotoId,
      albumId: existing?.albumId,
      photoPathSnapshot: existing?.photoPathSnapshot,
      note: effectiveNote,
      completedAtMs: effectiveCompletedAtMs,
    );
  }

  Future<void> _materializeRemoteCapsuleNotice(String capsuleId) async {
    final store = ritualsStore;
    if (_disposed || store == null || capsuleId.trim().isEmpty) return;
    if (CoupleLibraryBridge._isUnsafeText(capsuleId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final notice = coupleSpaceStore.mergeEngine.capsules[capsuleId];
    if (notice == null) return;
    if (CoupleLibraryBridge._isUnsafeText(notice.capsuleId) ||
        CoupleLibraryBridge._isUnsafeText(notice.title)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final rawSealed = notice.sealedCiphertextB64.trim();
    final validSealed =
        rawSealed.startsWith(CoupleLibraryBridge._sealedCapsuleV2Prefix)
        ? rawSealed
        : '';

    var existing = store.timeCapsuleById(notice.capsuleId);
    if (existing == null) {
      final senderLabel =
          coupleSpaceStore.space
              .findMember(notice.senderMemberId)
              ?.displayName ??
          'Ta';
      final isFromPartner =
          notice.senderMemberId != coupleSpaceStore.myMemberId;
      // 安全红线：未启封火漆胶囊仅落密文封装，绝不提前解密明文正文落盘。
      await store.importPartnerCapsule(
        TimeCapsuleEntry(
          id: notice.capsuleId,
          title: notice.title.isNotEmpty ? notice.title : '来自 Ta 的火漆信',
          body: '',
          senderLabel: senderLabel,
          sealStyle: WaxSealStyle.amberHearts,
          createdAtMs: notice.createdAtMs,
          unlockAtMs: notice.unlockAtMs,
          isFromPartner: isFromPartner,
          sealedCiphertextB64: validSealed.isNotEmpty ? validSealed : null,
        ),
        libraryStore: libraryStore,
      );
      if (_disposed) return;
      existing = store.timeCapsuleById(notice.capsuleId);
    }

    if (notice.isOpened && existing != null && !existing.isOpened) {
      final openedAtMs = (notice.openedAtMs != null && notice.openedAtMs! > 0)
          ? notice.openedAtMs!
          : coupleSpaceStore.currentNowMs();
      final openedAt = DateTime.fromMillisecondsSinceEpoch(openedAtMs);
      final openedEarly =
          existing.unlockAtMs > 0 &&
          openedAt.millisecondsSinceEpoch < existing.unlockAtMs;
      final sourceSpaceId = coupleSpaceStore.space.spaceId;
      final decrypted = await _resolveAndHydratePartnerCapsuleBeforeOpen(
        existing,
      );
      if (_disposed || ritualsStore == null) return;
      final opened = await ritualsStore!.openTimeCapsule(
        existing.id,
        early: openedEarly,
        now: openedAt,
        libraryStore: libraryStore,
        resolvedBody: decrypted?.body,
      );
      if (opened == null &&
          (!existing.hasSealedCiphertext ||
              decrypted?.body.trim().isNotEmpty == true) &&
          (!openedEarly || existing.canEarlyOpen)) {
        throw const CapsulePersistenceException();
      }
      if (opened != null &&
          _isCurrentSpace(sourceSpaceId) &&
          opened.voiceNote != null) {
        unawaited(
          ensureSyncedVoiceNoteLocal(
            voiceFileName: opened.voiceNote!.voiceFileName,
            voiceCipherSha256: decrypted?.voiceCipherSha256,
          ),
        );
      }
    }
  }

  void _materializeRemoteAnniversaries({
    required List<Object?> rawAnniversaries,
    required String? primaryAnniversaryDate,
  }) {
    if (rawAnniversaries.isEmpty && primaryAnniversaryDate == null) return;
    final items = <AnniversaryItem>[];
    for (final item in rawAnniversaries) {
      final parsed = AnniversaryItem.tryFromJson(
        item,
        normalizeDate: AlbumCrudHelper.normalizeAnniversaryDate,
      );
      if (parsed != null) {
        items.add(parsed);
      }
    }
    libraryStore.applySyncedAlbumMutation(
      SyncedAlbumMutation(
        kind: SyncedAlbumMutationKind.syncAnniversaries,
        anniversaries: rawAnniversaries.isNotEmpty ? items : null,
        primaryAnniversaryDate: primaryAnniversaryDate,
      ),
    );
  }

  void _replaySingleRemoteOp(
    SyncOp op,
    Set<String> albumsNeedingReorder,
    Set<String> affectedPhotoIds,
  ) {
    // 二次红线检查：暗室与私享绝不进入本地共管回放。
    if (!SyncSecurityGuard.validateOp(op).isAllowed) {
      _blockedVaultMutationCount += 1;
      return;
    }

    _inboundReplayCount += 1;
    switch (op.type) {
      case SyncOpType.albumMetaUpdate:
      case SyncOpType.albumSurpriseReveal:
        final meta = coupleSpaceStore.mergeEngine.albums[op.entityId];
        if (meta == null) return;
        if (meta.isSealedSurprise &&
            op.authorMemberId != coupleSpaceStore.myMemberId) {
          return;
        }
        if (meta.layer == SpaceIsolationLayer.personal &&
            op.authorMemberId != coupleSpaceStore.myMemberId) {
          return;
        }
        _albumLayers[meta.albumId] = meta.layer;
        if (meta.layer != SpaceIsolationLayer.shared || meta.isSealedSurprise) {
          _purgePendingPhotoMediaForAlbum(meta.albumId);
        }
        coupleSpaceStore.requestPersist();
        if (meta.layer == SpaceIsolationLayer.shared &&
            !meta.isSealedSurprise) {
          libraryStore.applySyncedAlbumMutation(
            SyncedAlbumMutation(
              kind: SyncedAlbumMutationKind.upsertAlbum,
              albumId: meta.albumId,
              albumTitle: meta.title,
            ),
          );
          for (final rec in coupleSpaceStore.mergeEngine.photos.values) {
            if (rec.albumId == meta.albumId) {
              affectedPhotoIds.add(rec.photoId);
            }
          }
        }

      case SyncOpType.photoUpsert:
      case SyncOpType.photoFieldUpdate:
      case SyncOpType.photoReorder:
      case SyncOpType.photoSoftTrash:
      case SyncOpType.photoRestore:
        final canonicalId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(op.entityId);
        if (canonicalId.isNotEmpty) {
          affectedPhotoIds.add(canonicalId);
        }

      case SyncOpType.photoHideForMe:
        // 温情铁律：伴侣侧「仅在 Ta 那里隐藏」绝不改动当前设备的本地相册！
        if (op.authorMemberId == coupleSpaceStore.myMemberId) {
          final canonicalId = coupleSpaceStore.mergeEngine
              .resolveCanonicalPhotoId(op.entityId);
          final hidden = (op.payload['hidden'] as bool?) ?? true;
          if (hidden) {
            _hiddenForMePhotoIds.add(canonicalId);
            final curSpaceId = coupleSpaceStore.space.spaceId.trim();
            if (curSpaceId.isNotEmpty) {
              _purgePendingPhotoMediaForPhoto(
                spaceId: curSpaceId,
                photoId: canonicalId,
              );
            }
          } else {
            _hiddenForMePhotoIds.remove(canonicalId);
          }
          libraryStore.setHiddenSearchIds(hiddenForMePhotoIds);
          coupleSpaceStore.requestPersist();
        }

      case SyncOpType.dualHeartToggle:
        final canonicalId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(op.entityId);
        if (canonicalId.isNotEmpty) {
          affectedPhotoIds.add(canonicalId);
        }
        // 绝不再用 likedByMemberIds.length 暴力覆盖 extraHearts 光尘计数；
        // 仅同步本人名下多设备（同 memberId）的本地布尔收藏态，伴侣点赞由 dualHeartStateOf 独立体现，尊重本人当前收藏状态。
        if (interactionStore != null) {
          final likedMembers = coupleSpaceStore.mergeEngine.likedMemberIdsFor(
            canonicalId,
          );
          final mineLiked = likedMembers.contains(coupleSpaceStore.myMemberId);
          if (op.authorMemberId == coupleSpaceStore.myMemberId) {
            interactionStore!.setFavorite(canonicalId, mineLiked);
          }
        }

      case SyncOpType.diaryAppend:
        final entryId = op.entityId;
        final mergedDiaryEntry = coupleSpaceStore.mergeEngine.diaryEntryById(
          entryId,
        );
        if (mergedDiaryEntry != null) {
          if (_materializeRemoteDiaryEntry(mergedDiaryEntry)) {
            coupleSpaceStore.requestPersist();
          }
          return;
        }
        if (!_appliedRemoteDiaryIds.add(entryId)) return;
        coupleSpaceStore.requestPersist();
        final rawPhotoId = (op.payload['photoId'] as String?) ?? '';
        final canonicalPhotoId = coupleSpaceStore.mergeEngine
            .resolveCanonicalPhotoId(rawPhotoId);
        final text = (op.payload['text'] as String?)?.trim() ?? '';
        final voiceHash =
            (op.payload['voiceBlobHash'] as String?)?.trim() ?? '';
        final voiceMs = (op.payload['voiceDurationMs'] as num?)?.toInt() ?? 0;
        final partnerName =
            coupleSpaceStore.space.findMember(op.authorMemberId)?.displayName ??
            'Ta';

        if (text.isNotEmpty && interactionStore != null) {
          interactionStore!.addWhisper(
            photoId: canonicalPhotoId,
            author: partnerName,
            text: text,
            noteId: entryId,
          );
        }
        if (voiceHash.isNotEmpty &&
            voiceMs > 0 &&
            VoiceNoteAttachment.isValidFileName(voiceHash) &&
            interactionStore != null) {
          final rawBars = op.payload['waveformBars'];
          final bars = rawBars is List
              ? rawBars
                    .whereType<num>()
                    .map((n) => n.toDouble())
                    .toList(growable: false)
              : const <double>[];
          interactionStore!.setVoiceNote(
            canonicalPhotoId,
            VoiceNoteAttachment(
              voiceFileName: voiceHash,
              durationMs: voiceMs,
              waveformBars: VoiceNoteAttachment.normalizeWaveform(bars),
              recordedAtMs: op.hlc.physicalMs,
              authorLabel: partnerName,
            ),
          );
          final voiceCipherSha =
              (op.payload['voiceCipherSha256'] as String?)?.trim() ?? '';
          unawaited(
            ensureSyncedVoiceNoteLocal(
              voiceFileName: voiceHash,
              voiceCipherSha256: voiceCipherSha.isNotEmpty
                  ? voiceCipherSha
                  : null,
            ),
          );
        }

      case SyncOpType.diaryHighlightUpdate:
        coupleSpaceStore.requestPersist();
        if (interactionStore == null) return;
        final entryId = op.entityId.trim();
        if (entryId.isEmpty) return;
        final entry = coupleSpaceStore.mergeEngine.diaryEntryById(entryId);
        if (entry == null || entry.text.trim().isEmpty) return;
        _syncRemoteDiaryHighlights(entry);

      case SyncOpType.bucketPerspectiveUpsert:
        if (ritualsStore != null) {
          final itemId = op.entityId;
          final note = (op.payload['note'] as String?) ?? '';
          final linkedPhoto = (op.payload['linkedPhotoId'] as String?) ?? '';
          final existing = ritualsStore!.bucketList.completions[itemId];
          // 保护双视角独立感言：若本机已记录自己的感言，绝不被伴侣感言覆盖，仅保留各自独立视角。
          final effectiveNote =
              (existing != null && existing.note.trim().isNotEmpty)
              ? existing.note
              : note;
          final effectivePhotoId =
              (existing != null &&
                  (existing.photoId?.trim().isNotEmpty ?? false))
              ? existing.photoId
              : (linkedPhoto.isEmpty ? null : linkedPhoto);
          unawaited(
            ritualsStore!.completeBucketItem(
              itemId: itemId,
              photoId: effectivePhotoId,
              albumId: existing?.albumId,
              photoPathSnapshot: existing?.photoPathSnapshot,
              note: effectiveNote,
              completedAtMs: existing?.completedAtMs ?? op.hlc.physicalMs,
            ),
          );
        }

      case SyncOpType.capsuleDeliver:
        if (ritualsStore != null) {
          final title = (op.payload['title'] as String?) ?? '来自 Ta 的火漆信';
          final unlockAtMs =
              (op.payload['unlockAtMs'] as num?)?.toInt() ??
              (op.hlc.physicalMs + 86400000);
          final senderLabel =
              coupleSpaceStore.space
                  .findMember(op.authorMemberId)
                  ?.displayName ??
              'Ta';
          final rawSealed =
              (op.payload['sealedCiphertextB64'] as String?)?.trim() ?? '';
          // 安全红线：伴侣远程火漆胶囊仅接受 v2_enc: 端到端加密封装，严禁无前缀明文胶囊。
          final validSealed =
              rawSealed.startsWith(CoupleLibraryBridge._sealedCapsuleV2Prefix)
              ? rawSealed
              : '';
          final sealStyle = WaxSealStyle.fromStorage(
            op.payload['sealStyle'] as String?,
          );
          final rawLinkedAnniv =
              (op.payload['linkedAnniversaryTitle'] as String?)?.trim();
          final safeLinkedAnniv =
              rawLinkedAnniv != null &&
                  rawLinkedAnniv.isNotEmpty &&
                  !CoupleLibraryBridge._isUnsafeText(rawLinkedAnniv)
              ? rawLinkedAnniv
              : null;
          // 安全红线：伴侣远程火漆胶囊在正式破蜡启封前严禁解密明文 `body` 落盘，
          // 仅落密文封装 `sealedCiphertextB64`，待 `openPartnerTimeCapsuleAndSync` 启封瞬间再解密。
          _runLegacyCapsuleProjection(
            () => ritualsStore!.importPartnerCapsule(
              TimeCapsuleEntry(
                id: op.entityId,
                title: title,
                body: '',
                senderLabel: senderLabel,
                sealStyle: sealStyle,
                createdAtMs: op.hlc.physicalMs,
                unlockAtMs: unlockAtMs,
                isFromPartner: true,
                linkedAnniversaryTitle: safeLinkedAnniv,
                sealedCiphertextB64: validSealed.isNotEmpty
                    ? validSealed
                    : null,
              ),
              libraryStore: libraryStore,
            ),
          );
        }

      case SyncOpType.capsuleOpen:
        if (ritualsStore != null) {
          final targetId = op.entityId.trim();
          final existing = ritualsStore!.timeCapsuleById(targetId);
          if (existing != null && !existing.isOpened) {
            final openedAtMs =
                (op.payload['openedAtMs'] as num?)?.toInt() ??
                op.hlc.physicalMs;
            final openedAt = DateTime.fromMillisecondsSinceEpoch(
              openedAtMs > 0 ? openedAtMs : op.hlc.physicalMs,
            );
            final openedEarly =
                existing.unlockAtMs > 0 &&
                openedAt.millisecondsSinceEpoch < existing.unlockAtMs;
            _runLegacyCapsuleProjection(() async {
              final decrypted =
                  await _resolveAndHydratePartnerCapsuleBeforeOpen(existing);
              if (_disposed || ritualsStore == null) return;
              await ritualsStore!.openTimeCapsule(
                existing.id,
                early: openedEarly,
                now: openedAt,
                libraryStore: libraryStore,
                resolvedBody: decrypted?.body,
              );
            });
          }
        }

      case SyncOpType.spaceMetaUpdate:
        final rawList = op.payload['anniversaries'];
        if (rawList is List) {
          _materializeRemoteAnniversaries(
            rawAnniversaries: rawList,
            primaryAnniversaryDate:
                op.payload['primaryAnniversaryDate'] as String?,
          );
        }

      default:
        break;
    }
  }

  void _runLegacyCapsuleProjection(Future<void> Function() project) {
    unawaited(
      project().onError<CapsulePersistenceException>((error, stack) {
        DiagnosticLogService.instance.record(
          module: 'sync_bridge',
          action: 'persist_capsule_projection',
          code: 'io_error',
        );
      }),
    );
  }

  // ==================== 内部工具与安全检查 ====================

  Future<void> _enqueueOutbound(Future<void> Function(String) task) {
    final spaceId = coupleSpaceStore.space.spaceId;
    final next = _outboundTaskQueue.then((_) async {
      if (!_isCurrentSpace(spaceId)) return;
      await task(spaceId);
    });
    _outboundTaskQueue = next.catchError((Object _) {});
    return next;
  }

  bool _isCurrentSpace(String spaceId) =>
      !_disposed &&
      coupleSpaceStore.isPaired &&
      coupleSpaceStore.space.spaceId == spaceId;

  bool _canSendPhoto(String spaceId, String albumId) =>
      _isCurrentSpace(spaceId) &&
      layerForAlbum(albumId) == SpaceIsolationLayer.shared;

  bool _isAlbumDeliverable(String albumId) =>
      layerForAlbum(albumId) != SpaceIsolationLayer.personal;

  bool _isSafePhotoForSync(PhotoItem photo) {
    if (CoupleLibraryBridge._isUnsafeText(photo.id)) return false;
    if (CoupleLibraryBridge._isUnsafeText(photo.caption)) return false;
    if (CoupleLibraryBridge._isUnsafeText(photo.location)) return false;
    // 对本地文件路径专门校验暗室与路径穿越（正常公开应用私有路径不以绝对路径外发，但含 vault/.wyvm/.. 必拦）。
    if (CoupleLibraryBridge._isVaultPath(photo.assetPath)) return false;
    final motion = photo.motionVideoPath;
    if (motion != null &&
        motion.isNotEmpty &&
        CoupleLibraryBridge._isVaultPath(motion)) {
      return false;
    }
    return true;
  }
}
