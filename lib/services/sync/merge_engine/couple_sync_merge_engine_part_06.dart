part of '../couple_sync_merge_engine.dart';

extension CoupleSyncMergeEnginePart06 on CoupleSyncMergeEngine {

  bool _applyPhotoLwwField({
    required String canonicalId,
    required String fieldName,
    required String newValue,
    required HlcTimestamp hlc,
    required String actorMemberId,
  }) {
    if (fieldName == 'timeLabel' &&
        (newValue.isEmpty ||
            SyncPhotoRecord.normalizeTimeLabel(newValue) != newValue)) {
      return false;
    }
    final record = _photos[canonicalId];
    if (record == null) return false;

    final fieldMap = _photoFieldClocks.putIfAbsent(
      canonicalId,
      () => <String, HlcTimestamp>{},
    );
    final prevClock = fieldMap[fieldName];
    final currentValue = _readPhotoField(record, fieldName);

    if (prevClock != null && hlc <= prevClock) {
      // 乱序到达的较旧值：不覆盖当前值，但若它比当前已记录的前值更新，可补记 1 步可撤回前值。
      if (hlc < prevClock) {
        final undoMap = _photoFieldUndo.putIfAbsent(
          canonicalId,
          () => <String, FieldUndoSnapshot>{},
        );
        final existingUndo = undoMap[fieldName];
        if (existingUndo == null ||
            (existingUndo.previousHlcRaw.isNotEmpty &&
                hlc > HlcTimestamp.parse(existingUndo.previousHlcRaw))) {
          undoMap[fieldName] = FieldUndoSnapshot(
            fieldName: fieldName,
            previousValue: newValue,
            previousHlcRaw: hlc.serialize(),
            currentValue: currentValue,
            currentHlcRaw: prevClock.serialize(),
            updatedByMemberId: actorMemberId,
            updatedAtMs: prevClock.physicalMs,
          );
        }
      }
      return false;
    }

    if (prevClock != null) {
      final undoMap = _photoFieldUndo.putIfAbsent(
        canonicalId,
        () => <String, FieldUndoSnapshot>{},
      );
      undoMap[fieldName] = FieldUndoSnapshot(
        fieldName: fieldName,
        previousValue: currentValue,
        previousHlcRaw: prevClock.serialize(),
        currentValue: newValue,
        currentHlcRaw: hlc.serialize(),
        updatedByMemberId: actorMemberId,
        updatedAtMs: hlc.physicalMs,
      );
    }

    fieldMap[fieldName] = hlc;
    _photos[canonicalId] = _writePhotoField(record, fieldName, newValue, fieldMap);
    return true;
  }

  /// 基于心标、隐藏标与回收站时钟重算照片派生状态（确保挚爱保护锁与乱序并发严格满足交换律）。
  void _recomputePhotoDerivedFlags(String canonicalId) {
    final record = _photos[canonicalId];
    if (record == null) return;

    final likes = <String>{};
    final heartSlots = _heartClocks[canonicalId];
    if (heartSlots != null) {
      for (final e in heartSlots.entries) {
        if (e.value.value) likes.add(e.key);
      }
    }

    final hidden = <String>{};
    final hideSlots = _hideClocks[canonicalId];
    if (hideSlots != null) {
      for (final e in hideSlots.entries) {
        if (e.value.value) hidden.add(e.key);
      }
    }

    final trashSlot = _trashClocks[canonicalId];
    var effectiveTrashed = false;
    var blockedByCurator = false;
    if (trashSlot != null && trashSlot.isTrashed) {
      // 策展人守护锁优先级最高（高于 confirmedByBoth 与挚爱保护锁），确保乱序软删绝不绕过。
      final albumMeta = _albums[record.albumId];
      blockedByCurator =
          albumMeta != null &&
          !albumMeta.canMutateStructure(trashSlot.actorMemberId);
      if (!blockedByCurator) {
        // 并发保护律与严格交换律：
        // 1. 当前仍受双人挚爱或伴侣点赞保护时，单方软删不可生效；
        // 2. 若伴侣在该单方软删之后更新了点赞态（hlc > trashSlot.hlc），则旧单方软删被永久中和，
        //    防止先前被保护锁挡住的旧软删在后续取消点赞时“僵尸复活”拖图入回收站。
        // 本规则仅依赖 LWW 寄存器 (_trashClocks, _heartClocks) 的最终值，对任意到达顺序 100% 交换收敛。
        final blockedByMutual = protectMutualFavorites && likes.length >= 2;
        final blockedByPartner =
            protectPartnerLiked &&
            likes.any((id) => id != trashSlot.actorMemberId);
        final neutralizedByLaterPartnerHeart =
            !trashSlot.confirmedByBoth &&
            heartSlots != null &&
            heartSlots.entries.any(
              (e) =>
                  e.key != trashSlot.actorMemberId &&
                  e.value.hlc > trashSlot.hlc,
            );
        if (trashSlot.confirmedByBoth ||
            (!blockedByMutual &&
                !blockedByPartner &&
                !neutralizedByLaterPartnerHeart)) {
          effectiveTrashed = true;
        }
      }
    }

    _photos[canonicalId] = record.copyWith(
      likedByMemberIds: likes,
      hiddenByMemberIds: hidden,
      isTrashed: effectiveTrashed,
    );

    if (effectiveTrashed && trashSlot != null) {
      _trashBin[canonicalId] = SharedTrashEntry(
        photoId: canonicalId,
        albumId: record.albumId,
        deletedByMemberId: trashSlot.actorMemberId,
        deletedAtMs: trashSlot.atMs,
        expiresAtMs: trashSlot.atMs + SharedTrashEntry.retentionMs,
        wasMutualFavorite: likes.length >= 2,
        reason: trashSlot.reason,
      );
    } else if (blockedByCurator) {
      _trashBin.remove(canonicalId);
    } else if (_trashBin.containsKey(canonicalId) &&
        !_trashBin[canonicalId]!.isRestored) {
      // 保护锁守护复活或被还原时移出活跃回收站。
      _trashBin.remove(canonicalId);
    }
  }

  /// 当同 `sha256` 并发导入出现字典序更小的 `photoId` 时，原子归并已有槽位到新规范主键。
  void _relocateCanonicalPhotoId({
    required String oldId,
    required String newId,
  }) {
    final oldPhoto = _photos.remove(oldId);
    final existingNew = _photos[newId];
    final oldFieldClocks = _photoFieldClocks.remove(oldId);
    final newFieldClocks = _photoFieldClocks.putIfAbsent(
      newId,
      () => <String, HlcTimestamp>{},
    );
    final oldOrigin = _photoOriginClocks.remove(oldId);
    final newOrigin = _photoOriginClocks[newId];
    final pickOldOrigin =
        oldOrigin != null && (newOrigin == null || oldOrigin < newOrigin);
    if (pickOldOrigin) {
      _photoOriginClocks[newId] = oldOrigin;
    }

    final oldThumbEpoch = _thumbBlobEpochs.remove(oldId) ?? 0;
    final newThumbEpoch = _thumbBlobEpochs[newId] ?? 0;
    final oldOrigEpoch = _originalBlobEpochs.remove(oldId) ?? 0;
    final newOrigEpoch = _originalBlobEpochs[newId] ?? 0;
    final oldInvalidThumb =
        _invalidatedThumbBlobHashes.remove(oldId) ?? const <String>{};
    final newInvalidThumb =
        _invalidatedThumbBlobHashes[newId] ?? const <String>{};
    final oldInvalidOrig =
        _invalidatedOriginalBlobHashes.remove(oldId) ?? const <String>{};
    final newInvalidOrig =
        _invalidatedOriginalBlobHashes[newId] ?? const <String>{};

    final mergedThumb = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
      existingHash: existingNew?.thumbBlobHash ?? '',
      existingEpoch: newThumbEpoch,
      incomingHash: oldPhoto?.thumbBlobHash ?? '',
      incomingEpoch: oldThumbEpoch,
      existingInvalidated: newInvalidThumb,
      incomingInvalidated: oldInvalidThumb,
    );
    final mergedOrig = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
      existingHash: existingNew?.originalBlobHash ?? '',
      existingEpoch: newOrigEpoch,
      incomingHash: oldPhoto?.originalBlobHash ?? '',
      incomingEpoch: oldOrigEpoch,
      existingInvalidated: newInvalidOrig,
      incomingInvalidated: oldInvalidOrig,
    );
    _storePhotoBlobMeta(
      canonicalId: newId,
      thumbEpoch: mergedThumb.epoch,
      originalEpoch: mergedOrig.epoch,
      invalidatedThumb: mergedThumb.invalidatedHashes,
      invalidatedOriginal: mergedOrig.invalidatedHashes,
    );

    if (oldPhoto != null) {
      if (existingNew == null) {
        final aliases = <String>{...oldPhoto.aliasPhotoIds, oldId}
          ..remove(newId);
        _photos[newId] = oldPhoto.copyWith(
          photoId: newId,
          thumbBlobHash: mergedThumb.hash,
          originalBlobHash: mergedOrig.hash,
          aliasPhotoIds: aliases,
        );
        if (oldFieldClocks != null) {
          newFieldClocks.addAll(oldFieldClocks);
        }
      } else {
        final mergedAliases = <String>{
          ...existingNew.aliasPhotoIds,
          ...oldPhoto.aliasPhotoIds,
          oldId,
        }..remove(newId);
        var merged = existingNew.copyWith(
          sha256: CoupleSyncMergeEngine._minNonEmptyString(existingNew.sha256, oldPhoto.sha256),
          takenAtMs: existingNew.editFields.containsKey('captureDate') ? existingNew.takenAtMs : CoupleSyncMergeEngine._minNonZero(existingNew.takenAtMs, oldPhoto.takenAtMs),
          createdAtMs: CoupleSyncMergeEngine._minNonZero(
            existingNew.createdAtMs,
            oldPhoto.createdAtMs,
          ),
          addedByMemberId: pickOldOrigin || existingNew.addedByMemberId.isEmpty
              ? oldPhoto.addedByMemberId
              : existingNew.addedByMemberId,
          layer: CoupleSyncMergeEngine._mergeLayer(existingNew.layer, oldPhoto.layer),
          thumbBlobHash: mergedThumb.hash,
          originalBlobHash: mergedOrig.hash,
          isMotionPhoto: existingNew.isMotionPhoto || oldPhoto.isMotionPhoto,
            motionBlobHash: CoupleSyncMergeEngine._minNonEmptyString(existingNew.motionBlobHash, oldPhoto.motionBlobHash),
            motionDurationMs: existingNew.motionDurationMs > oldPhoto.motionDurationMs ? existingNew.motionDurationMs : oldPhoto.motionDurationMs,
            fileSizeBytes: oldPhoto.fileSizeBytes > existingNew.fileSizeBytes
              ? oldPhoto.fileSizeBytes
              : existingNew.fileSizeBytes,
          aliasPhotoIds: mergedAliases,
        );
        if (oldFieldClocks != null) {
          for (final entry in oldFieldClocks.entries) {
            final curClock = newFieldClocks[entry.key];
            if (curClock == null || entry.value > curClock) {
              newFieldClocks[entry.key] = entry.value;
              merged = _writePhotoField(
                merged,
                entry.key,
                _readPhotoField(oldPhoto, entry.key),
                newFieldClocks,
              );
            }
          }
        }
        _photos[newId] = merged;
      }
    } else {
      if (existingNew != null &&
          (existingNew.thumbBlobHash != mergedThumb.hash ||
              existingNew.originalBlobHash != mergedOrig.hash)) {
        _photos[newId] = existingNew.copyWith(
          thumbBlobHash: mergedThumb.hash,
          originalBlobHash: mergedOrig.hash,
        );
      }
      if (oldFieldClocks != null) {
        for (final entry in oldFieldClocks.entries) {
          final cur = newFieldClocks[entry.key];
          if (cur == null || entry.value > cur) {
            newFieldClocks[entry.key] = entry.value;
          }
        }
      }
    }

    final oldUndo = _photoFieldUndo.remove(oldId);
    if (oldUndo != null) {
      final target = _photoFieldUndo.putIfAbsent(
        newId,
        () => <String, FieldUndoSnapshot>{},
      );
      for (final e in oldUndo.entries) {
        target.putIfAbsent(e.key, () => e.value);
      }
    }
    _mergeNestedMap(
      _heartClocks,
      oldId,
      newId,
      (a, b) => a.hlc >= b.hlc ? a : b,
    );
    _mergeNestedMap(
      _hideClocks,
      oldId,
      newId,
      (a, b) => a.hlc >= b.hlc ? a : b,
    );

    final oldTrashClock = _trashClocks.remove(oldId);
    if (oldTrashClock != null) {
      final existing = _trashClocks[newId];
      if (existing == null || oldTrashClock.hlc > existing.hlc) {
        _trashClocks[newId] = oldTrashClock;
      }
    }
    final oldTrash = _trashBin.remove(oldId);
    if (oldTrash != null) {
      _trashBin[newId] = oldTrash.copyWith(photoId: newId);
    }

    for (final entry in _diaryById.entries.toList()) {
      if (entry.value.photoId == oldId) {
        _diaryById[entry.key] = ExchangeDiaryEntry(
          entryId: entry.value.entryId,
          photoId: newId,
          authorMemberId: entry.value.authorMemberId,
          authorDeviceId: entry.value.authorDeviceId,
          createdAtMs: entry.value.createdAtMs,
          text: entry.value.text,
          widgetDelivery: entry.value.widgetDelivery,
          voiceBlobHash: entry.value.voiceBlobHash,
          voiceCipherSha256: entry.value.voiceCipherSha256,
          voiceDurationMs: entry.value.voiceDurationMs,
          waveformBars: entry.value.waveformBars,
          readReceipts: entry.value.readReceipts,
          listenedReceipts: entry.value.listenedReceipts,
          highlights: entry.value.highlights,
          highlightsUpdatedAtMs: entry.value.highlightsUpdatedAtMs,
          highlightsHlcRaw: entry.value.highlightsHlcRaw,
        );
      }
    }

    for (final entry in _pinNotes.entries.toList()) {
      if (entry.value.photoId == oldId) {
        _pinNotes[entry.key] = PhotoPinNote(
          noteId: entry.value.noteId,
          photoId: newId,
          authorMemberId: entry.value.authorMemberId,
          normalizedX: entry.value.normalizedX,
          normalizedY: entry.value.normalizedY,
          text: entry.value.text,
          createdAtMs: entry.value.createdAtMs,
          updatedAtMs: entry.value.updatedAtMs,
          colorTag: entry.value.colorTag,
          isDeleted: entry.value.isDeleted,
          readByMemberIds: entry.value.readByMemberIds,
        );
      }
    }

    for (final entry in _coTriageSessions.entries.toList()) {
      final session = entry.value;
      final hasOldInList = session.photoIds.contains(oldId);
      final hasOldInVotes = session.votes.containsKey(oldId);
      if (!hasOldInList && !hasOldInVotes) continue;
      final nextPhotoIds = <String>[];
      final seenIds = <String>{};
      for (final pid in session.photoIds) {
        final mapped = pid == oldId ? newId : pid;
        if (seenIds.add(mapped)) {
          nextPhotoIds.add(mapped);
        }
      }
      final nextVotes = <String, Map<String, CoTriageVote>>{
        for (final ve in session.votes.entries)
          if (ve.key != oldId)
            ve.key: Map<String, CoTriageVote>.from(ve.value),
      };
      final oldPhotoVotes = session.votes[oldId];
      final voteClocks = _coTriageVoteClocks[entry.key];
      if (oldPhotoVotes != null) {
        final targetVotes = nextVotes.putIfAbsent(
          newId,
          () => <String, CoTriageVote>{},
        );
        for (final mv in oldPhotoVotes.entries) {
          final oldKey = '$oldId|${mv.key}';
          final newKey = '$newId|${mv.key}';
          final oldClock = voteClocks?.remove(oldKey);
          final curClock = voteClocks?[newKey];
          if (!targetVotes.containsKey(mv.key) ||
              (oldClock != null &&
                  (curClock == null || oldClock > curClock))) {
            targetVotes[mv.key] = mv.value;
            if (oldClock != null && voteClocks != null) {
              voteClocks[newKey] = oldClock;
            }
          }
        }
      }
      _coTriageSessions[entry.key] = session.copyWith(
        photoIds: nextPhotoIds,
        votes: nextVotes,
      );
    }

    for (final entry in _bucketRecords.entries.toList()) {
      final rec = entry.value;
      if (!rec.linkedPhotoIds.contains(oldId)) continue;
      final nextLinked = <String>{
        for (final pid in rec.linkedPhotoIds) pid == oldId ? newId : pid,
      };
      _bucketRecords[entry.key] = rec.copyWith(linkedPhotoIds: nextLinked);
    }

    _recomputePhotoDerivedFlags(newId);
  }

  void _mergeNestedMap<T>(
    Map<String, Map<String, T>> container,
    String oldId,
    String newId,
    T Function(T a, T b) pickWinner,
  ) {
    final oldMap = container.remove(oldId);
    if (oldMap == null) return;
    final target = container.putIfAbsent(newId, () => <String, T>{});
    for (final e in oldMap.entries) {
      final cur = target[e.key];
      target[e.key] = cur == null ? e.value : pickWinner(cur, e.value);
    }
  }

  String _readPhotoField(SyncPhotoRecord record, String fieldName) {
    return switch (fieldName) {
      'albumId' => record.albumId,
      'caption' => record.caption,
      'location' => record.location,
      'dateLabel' => record.dateLabel,
      'timeLabel' => record.timeLabel,
      'weatherTag' => record.weatherTag,
      'orderKey' => record.orderKey,
      _ => record.editFields[fieldName] ?? '',
    };
  }

  SyncPhotoRecord _writePhotoField(
    SyncPhotoRecord record,
    String fieldName,
    String value,
    Map<String, HlcTimestamp> clocks,
  ) {
    if (validEditField(fieldName, value)) {
      final data = decodeCapture(fieldName, value);
      if (data != null) {
        final groupedClock = clocks[fieldName];
        bool scalarWins(String scalar) {
          final clock = clocks[scalar];
          return clock != null && (groupedClock == null || clock > groupedClock);
        }
        if (fieldName == 'captureCity' && scalarWins('location') &&
            data['location'] != record.location) {
          data['location'] = record.location;
          data['resolvedCity'] = null;
          data['resolvedProvince'] = null;
        }
        final newerDate = scalarWins('dateLabel') && data['dateLabel'] != record.dateLabel;
        final newerTime = scalarWins('timeLabel') && data['timeLabel'] != record.timeLabel;
        if (fieldName == 'captureDate' && (newerDate || newerTime)) {
          if (newerDate) data['dateLabel'] = record.dateLabel;
          if (newerTime) data['timeLabel'] = record.timeLabel;
          data['takenAtMs'] = null;
          data['takenTimeSource'] = null;
          data['capturedUtcOffsetMinutes'] = null;
        }
      }
      return record.copyWith(
        editFields: Map.unmodifiable({...record.editFields, fieldName: data == null ? value : jsonEncode(data)}),
        dateLabel: data?['dateLabel'] as String?,
        timeLabel: data?['timeLabel'] as String?,
        takenAtMs: fieldName == 'captureDate' ? (data?['takenAtMs'] as int? ?? 0) : null,
        location: data?['location'] as String?,
      );
    }
    final updated = switch (fieldName) {
      'albumId' => record.copyWith(albumId: value),
      'caption' => record.copyWith(caption: value),
      'location' => record.copyWith(location: value),
      'dateLabel' => record.copyWith(dateLabel: value),
      'timeLabel' => record.copyWith(timeLabel: value),
      'weatherTag' => record.copyWith(weatherTag: value),
      'orderKey' => record.copyWith(orderKey: value),
      _ => record,
    };
    final group = switch (fieldName) {
      'location' => 'captureCity',
      'dateLabel' || 'timeLabel' => 'captureDate',
      _ => null,
    };
    final groupedValue = group == null ? null : updated.editFields[group];
    if (groupedValue != null) {
      return _writePhotoField(updated, group!, groupedValue, clocks);
    }
    return updated;
  }

  void _storePhotoBlobMeta({
    required String canonicalId,
    required int thumbEpoch,
    required int originalEpoch,
    required Set<String> invalidatedThumb,
    required Set<String> invalidatedOriginal,
  }) {
    if (thumbEpoch > 0) {
      _thumbBlobEpochs[canonicalId] = thumbEpoch;
    } else {
      _thumbBlobEpochs.remove(canonicalId);
    }
    if (originalEpoch > 0) {
      _originalBlobEpochs[canonicalId] = originalEpoch;
    } else {
      _originalBlobEpochs.remove(canonicalId);
    }
    if (invalidatedThumb.isNotEmpty) {
      _invalidatedThumbBlobHashes[canonicalId] = <String>{...invalidatedThumb};
    } else {
      _invalidatedThumbBlobHashes.remove(canonicalId);
    }
    if (invalidatedOriginal.isNotEmpty) {
      _invalidatedOriginalBlobHashes[canonicalId] = <String>{
        ...invalidatedOriginal,
      };
    } else {
      _invalidatedOriginalBlobHashes.remove(canonicalId);
    }
  }

  Map<String, Object?> _buildCanonicalStateMap({
    required bool includeInternalClocks,
  }) {
    Map<String, dynamic> sortedMap<T>(
      Map<String, T> source,
      dynamic Function(T value) encode,
    ) {
      final keys = source.keys.toList()..sort();
      return <String, dynamic>{for (final k in keys) k: encode(source[k] as T)};
    }

    final result = <String, Object?>{
      'albums': sortedMap(_albums, (v) => v.toJson()),
      'photos': sortedMap(_photos, (v) => v.toJson()),
      'trashBin': sortedMap(_trashBin, (v) => v.toJson()),
      'diaryById': sortedMap(_diaryById, (v) => v.toJson()),
      'pinNotes': sortedMap(_pinNotes, (v) => v.toJson()),
      'coTriageSessions': sortedMap(_coTriageSessions, (v) => v.toJson()),
      'bucketRecords': sortedMap(_bucketRecords, (v) => v.toJson()),
      'capsules': sortedMap(_capsules, (v) => v.toJson()),
      if (_recordedUnbindNotice != null)
        'recordedUnbindNotice': _recordedUnbindNotice!.toJson(),
      if (_memberDevices.isNotEmpty)
        'memberDevices': sortedMap(
          _memberDevices,
          (inner) => sortedMap(inner, (v) => v.toJson()),
        ),
      if (_memberDisplayNames.isNotEmpty)
        'memberDisplayNames': sortedMap(_memberDisplayNames, (v) => v),
      if (_anniversariesSnapshot.isNotEmpty)
        'anniversariesSnapshot': _anniversariesSnapshot
            .map((item) => Map<String, Object?>.from(item))
            .toList(growable: false),
      if (_primaryAnniversaryDateSnapshot != null)
        'primaryAnniversaryDateSnapshot': _primaryAnniversaryDateSnapshot,
    };

    if (includeInternalClocks) {
      if (_unbindClock != null) {
        result['unbindClock'] = _unbindClock!.toJson();
      }
      if (_spaceMetaClock != null) {
        result['spaceMetaClock'] = _spaceMetaClock!.toJson();
      }
      if (_spaceMetaFieldClocks.isNotEmpty) {
        result['spaceMetaFieldClocks'] = sortedMap(
          _spaceMetaFieldClocks,
          (v) => v.toJson(),
        );
      }
      if (_preservedUnknownOps.isNotEmpty) {
        result['preservedUnknownOps'] = sortedMap(
          _preservedUnknownOps,
          (v) => v.toJson(),
        );
      }
      if (_memberDeviceClocks.isNotEmpty) {
        result['memberDeviceClocks'] = sortedMap(
          _memberDeviceClocks,
          (inner) => sortedMap(inner, (v) => v.toJson()),
        );
      }
      if (_revokedDeviceClocks.isNotEmpty) {
        result['revokedDeviceClocks'] = sortedMap(
          _revokedDeviceClocks,
          (inner) => sortedMap(inner, (v) => v.toJson()),
        );
      }
      result['albumClocks'] = sortedMap(_albumClocks, (v) => v.toJson());
      result['albumRevealClocks'] = sortedMap(
        _albumRevealClocks,
        (v) => v.toJson(),
      );
      result['photoIdAliases'] = sortedMap(_photoIdAliases, (v) => v);
      result['photoOriginClocks'] = sortedMap(
        _photoOriginClocks,
        (v) => v.toJson(),
      );
      result['photoFieldClocks'] = sortedMap(
        _photoFieldClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      if (_thumbBlobEpochs.isNotEmpty) {
        result['thumbBlobEpochs'] = sortedMap(_thumbBlobEpochs, (v) => v);
      }
      if (_originalBlobEpochs.isNotEmpty) {
        result['originalBlobEpochs'] = sortedMap(_originalBlobEpochs, (v) => v);
      }
      if (_invalidatedThumbBlobHashes.isNotEmpty) {
        result['invalidatedThumbBlobHashes'] = sortedMap(
          _invalidatedThumbBlobHashes,
          (set) => set.toList()..sort(),
        );
      }
      if (_invalidatedOriginalBlobHashes.isNotEmpty) {
        result['invalidatedOriginalBlobHashes'] = sortedMap(
          _invalidatedOriginalBlobHashes,
          (set) => set.toList()..sort(),
        );
      }
      result['photoFieldUndo'] = sortedMap(
        _photoFieldUndo,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['heartClocks'] = sortedMap(
        _heartClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['hideClocks'] = sortedMap(
        _hideClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['trashClocks'] = sortedMap(_trashClocks, (v) => v.toJson());
      result['pendingDiaryReceipts'] = sortedMap(
        _pendingDiaryReceipts,
        (v) => v.toJson(),
      );
      if (_diaryLayers.isNotEmpty) {
        result['diaryLayers'] = sortedMap(_diaryLayers, (v) => v.storageValue);
      }
      if (_diaryHighlightClocks.isNotEmpty) {
        result['diaryHighlightClocks'] = sortedMap(
          _diaryHighlightClocks,
          (v) => v.toJson(),
        );
      }
      if (_diaryHighlightMemberSlots.isNotEmpty) {
        result['diaryHighlightMemberSlots'] = sortedMap(
          _diaryHighlightMemberSlots,
          (inner) => sortedMap(inner, (v) => v.toJson()),
        );
      }
      if (_pendingDiaryHighlights.isNotEmpty) {
        result['pendingDiaryHighlights'] = sortedMap(
          _pendingDiaryHighlights,
          (v) => v.toJson(),
        );
      }
      result['pinNoteClocks'] = sortedMap(_pinNoteClocks, (v) => v.toJson());
      result['coTriageVoteClocks'] = sortedMap(
        _coTriageVoteClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['bucketNoteClocks'] = sortedMap(
        _bucketNoteClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
    }

    return result;
  }

  int _activePinNoteCountForPhoto(String canonicalPhotoId) {
    var count = 0;
    for (final n in _pinNotes.values) {
      if (!n.isDeleted &&
          resolveCanonicalPhotoId(n.photoId) == canonicalPhotoId) {
        count += 1;
      }
    }
    return count;
  }
}
