part of '../couple_sync_merge_engine.dart';

extension CoupleSyncMergeEnginePart03 on CoupleSyncMergeEngine {


  void _mergeFilteredSnapshotSecondary(
    Map<String, Object?> snapshot,
    _FilteredSnapshotMergeCtx ctx,
  ) {
    // ==================== 9. 合并交换日记、回执与莫兰迪高亮 ====================
    final rejectedDiaryIds = <String>{};
    final rawDiaryLayers = snapshot['diaryLayers'];
    if (rawDiaryLayers is Map) {
      for (final e in rawDiaryLayers.entries) {
        final eid = e.key.toString().trim();
        final layer = SpaceIsolationLayer.fromStorage(e.value?.toString());
        if (layer != SpaceIsolationLayer.shared) {
          rejectedDiaryIds.add(eid);
        }
      }
    }

    final incomingDiarySlots =
        <String, Map<String, _DiaryMemberHighlightSlot>>{};
    final rawDiaryMemberSlots = snapshot['diaryHighlightMemberSlots'];
    if (rawDiaryMemberSlots is Map) {
      for (final e in rawDiaryMemberSlots.entries) {
        final eid = e.key.toString().trim();
        if (eid.isEmpty ||
            rejectedDiaryIds.contains(eid) ||
            e.value is! Map) {
          continue;
        }
        final inner = <String, _DiaryMemberHighlightSlot>{};
        for (final me in (e.value as Map).entries) {
          final mKey = me.key.toString().trim();
          final slot = _DiaryMemberHighlightSlot.tryFromJson(
            me.value,
            fallbackMemberId: mKey,
            clampHlc: ctx.clampIncomingHlc,
          );
          if (slot == null || ctx.isClockRevoked(slot.hlc)) continue;
          if (slot.memberId != '_legacy' && !ctx.isAllowedMember(slot.memberId)) {
            continue;
          }
          inner[mKey] = slot;
        }
        if (inner.isNotEmpty) {
          incomingDiarySlots[eid] = inner;
        }
      }
    }

    final rawDiaries = snapshot['diaryById'];
    if (rawDiaries is Map) {
      for (final e in rawDiaries.entries) {
        final keyId = e.key.toString().trim();
        if (e.value is! Map) continue;
        ExchangeDiaryEntry incoming;
        try {
          incoming = ExchangeDiaryEntry.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        } catch (_) {
          if (keyId.isNotEmpty) rejectedDiaryIds.add(keyId);
          continue;
        }
        final entryId = incoming.entryId.isNotEmpty ? incoming.entryId : keyId;
        if (entryId.isEmpty ||
            rejectedDiaryIds.contains(entryId) ||
            !ctx.isAllowedMember(incoming.authorMemberId) ||
            ctx.isRevokedDev(incoming.authorDeviceId) ||
            !CoupleSyncMergeEngine._isSafeDiaryEntry(incoming)) {
          rejectedDiaryIds.add(entryId);
          continue;
        }
        final localLayer = _diaryLayers[entryId];
        if (localLayer != null && localLayer != SpaceIsolationLayer.shared) {
          rejectedDiaryIds.add(entryId);
          continue;
        }
        if (incoming.photoId.isNotEmpty &&
            ctx.rejectedIncomingPhotoIds.contains(incoming.photoId)) {
          rejectedDiaryIds.add(entryId);
          continue;
        }
        final canonicalPhotoId = incoming.photoId.isNotEmpty
            ? (ctx.incomingToCanonicalPhotoId[incoming.photoId] ??
                  resolveCanonicalPhotoId(incoming.photoId))
            : '';
        if (canonicalPhotoId.isNotEmpty) {
          final linkedPhoto = _photos[canonicalPhotoId];
          if (linkedPhoto != null) {
            if (linkedPhoto.layer != SpaceIsolationLayer.shared) {
              rejectedDiaryIds.add(entryId);
              continue;
            }
            final linkedAlbum = _albums[linkedPhoto.albumId];
            if (linkedAlbum != null &&
                (linkedAlbum.layer != SpaceIsolationLayer.shared ||
                    linkedAlbum.isSealedSurprise)) {
              rejectedDiaryIds.add(entryId);
              continue;
            }
          }
        }

        final existing = _diaryById[entryId];
        if (existing == null) {
          final pendingReceipts = _pendingDiaryReceipts.remove(entryId);
          final mergedReads = <String, int>{...?pendingReceipts?.read};
          final mergedListened = <String, int>{...?pendingReceipts?.listened};
          for (final re in incoming.readReceipts.entries) {
            if (!ctx.isAllowedMember(re.key)) continue;
            final prev = mergedReads[re.key] ?? 0;
            if (re.value > prev) mergedReads[re.key] = re.value;
          }
          for (final le in incoming.listenedReceipts.entries) {
            if (!ctx.isAllowedMember(le.key)) continue;
            final prev = mergedListened[le.key] ?? 0;
            if (le.value > prev) mergedListened[le.key] = le.value;
          }

          final pendingHl = _pendingDiaryHighlights.remove(entryId);
          final mergedSlots = <String, _DiaryMemberHighlightSlot>{
            ...?pendingHl?.memberSlots,
          };
          final remoteSlots = incomingDiarySlots[entryId];
          if (remoteSlots != null) {
            for (final se in remoteSlots.entries) {
              final cur = mergedSlots[se.key];
              if (cur == null || se.value.hlc > cur.hlc) {
                mergedSlots[se.key] = se.value;
              }
            }
          }
          if (mergedSlots.isEmpty && incoming.highlights.isNotEmpty) {
            final parsedHlc = ctx.tryParseHlc(
              incoming.highlightsHlcRaw.isNotEmpty
                  ? incoming.highlightsHlcRaw
                  : null,
            );
            final seedHlc =
                parsedHlc ??
                ctx.clampClock(
                  HlcTimestamp(
                    physicalMs: incoming.highlightsUpdatedAtMs,
                    logicalCounter: 0,
                    deviceId: incoming.authorDeviceId.isNotEmpty
                        ? incoming.authorDeviceId
                        : 'legacy',
                  ),
                );
            if (!ctx.isClockRevoked(seedHlc)) {
              mergedSlots['_legacy'] = _DiaryMemberHighlightSlot(
                memberId: '_legacy',
                spans: incoming.highlights,
                hlc: seedHlc,
              );
            }
          }

          var resolvedSpans = const <TextHighlightSpan>[];
          var resolvedUpdatedMs = 0;
          var resolvedHlcRaw = '';
          if (mergedSlots.isNotEmpty) {
            _diaryHighlightMemberSlots[entryId] = mergedSlots;
            final computed = _computeMergedDiaryHighlights(
              mergedSlots,
              text: incoming.text,
            );
            resolvedSpans = computed.spans;
            resolvedUpdatedMs = computed.latestHlc.physicalMs;
            resolvedHlcRaw = computed.latestHlc.serialize();
            _diaryHighlightClocks[entryId] = computed.latestHlc;
          }

          final validVoiceSha = CoupleSyncMergeEngine._isValidSha256Hex64(incoming.voiceCipherSha256)
              ? incoming.voiceCipherSha256
              : '';
          _diaryLayers[entryId] = SpaceIsolationLayer.shared;
          _diaryById[entryId] = ExchangeDiaryEntry(
            entryId: entryId,
            photoId: canonicalPhotoId,
            authorMemberId: incoming.authorMemberId,
            authorDeviceId: incoming.authorDeviceId,
            createdAtMs: incoming.createdAtMs,
            text: incoming.text,
            widgetDelivery: incoming.widgetDelivery,
            voiceBlobHash: incoming.voiceBlobHash,
            voiceCipherSha256: validVoiceSha,
            voiceDurationMs: incoming.voiceDurationMs,
            waveformBars: incoming.waveformBars,
            readReceipts: Map<String, int>.unmodifiable(mergedReads),
            listenedReceipts: Map<String, int>.unmodifiable(mergedListened),
            highlights: resolvedSpans,
            highlightsUpdatedAtMs: resolvedUpdatedMs,
            highlightsHlcRaw: resolvedHlcRaw,
          );
          ctx.didMutate = true;
          ctx.affectedDiaryIds.add(entryId);
        } else {
          // 既有不可变日记：绝不覆写正文与语音，只合入回执、缺失语音哈希与莫兰迪高亮槽位。
          var diaryChanged = false;
          final nextReads = Map<String, int>.from(existing.readReceipts);
          for (final re in incoming.readReceipts.entries) {
            if (!ctx.isAllowedMember(re.key)) continue;
            final prev = nextReads[re.key] ?? 0;
            if (re.value > prev) {
              nextReads[re.key] = re.value;
              diaryChanged = true;
            }
          }
          final nextListened = Map<String, int>.from(existing.listenedReceipts);
          for (final le in incoming.listenedReceipts.entries) {
            if (!ctx.isAllowedMember(le.key)) continue;
            final prev = nextListened[le.key] ?? 0;
            if (le.value > prev) {
              nextListened[le.key] = le.value;
              diaryChanged = true;
            }
          }
          var nextVoiceSha = existing.voiceCipherSha256;
          if (nextVoiceSha.isEmpty &&
              CoupleSyncMergeEngine._isValidSha256Hex64(incoming.voiceCipherSha256)) {
            nextVoiceSha = incoming.voiceCipherSha256;
            diaryChanged = true;
          }

          var nextHighlights = existing.highlights;
          var nextHlUpdatedMs = existing.highlightsUpdatedAtMs;
          var nextHlHlcRaw = existing.highlightsHlcRaw;
          final remoteSlots = incomingDiarySlots[entryId];
          if (remoteSlots != null && remoteSlots.isNotEmpty) {
            final localSlots = _diaryHighlightMemberSlots.putIfAbsent(
              entryId,
              () => <String, _DiaryMemberHighlightSlot>{},
            );
            var slotChanged = false;
            for (final se in remoteSlots.entries) {
              final cur = localSlots[se.key];
              if (!ctx.isFromSelf && ctx.cleanMy.isNotEmpty && se.key == ctx.cleanMy) {
                if (cur != null) continue;
                localSlots[se.key] = se.value;
                slotChanged = true;
                continue;
              }
              if (cur == null || se.value.hlc > cur.hlc) {
                localSlots[se.key] = se.value;
                slotChanged = true;
              }
            }
            if (slotChanged) {
              final computed = _computeMergedDiaryHighlights(
                localSlots,
                text: existing.text,
              );
              _diaryHighlightClocks[entryId] = computed.latestHlc;
              nextHighlights = computed.spans;
              nextHlUpdatedMs = computed.latestHlc.physicalMs;
              nextHlHlcRaw = computed.latestHlc.serialize();
              diaryChanged = true;
            }
          }

          if (diaryChanged) {
            _diaryById[entryId] = existing.copyWith(
              voiceCipherSha256: nextVoiceSha,
              readReceipts: nextReads,
              listenedReceipts: nextListened,
              highlights: nextHighlights,
              highlightsUpdatedAtMs: nextHlUpdatedMs,
              highlightsHlcRaw: nextHlHlcRaw,
            );
            ctx.didMutate = true;
            ctx.affectedDiaryIds.add(entryId);
          }
        }
      }
    }

    final rawPendingReceipts = snapshot['pendingDiaryReceipts'];
    if (rawPendingReceipts is Map) {
      for (final e in rawPendingReceipts.entries) {
        final eid = e.key.toString().trim();
        if (eid.isEmpty ||
            rejectedDiaryIds.contains(eid) ||
            !CoupleSyncMergeEngine._isSafeText(eid, 'diary.entryId') ||
            e.value is! Map) {
          continue;
        }
        final localLayer = _diaryLayers[eid];
        if (localLayer != null && localLayer != SpaceIsolationLayer.shared) {
          continue;
        }
        final parsed = _PendingDiaryReceipts.fromJson(
          Map<String, dynamic>.from(e.value as Map),
        );
        final existingDiary = _diaryById[eid];
        if (existingDiary != null) {
          var changed = false;
          final nextReads = Map<String, int>.from(existingDiary.readReceipts);
          final nextListened = Map<String, int>.from(
            existingDiary.listenedReceipts,
          );
          for (final re in parsed.read.entries) {
            if (!ctx.isAllowedMember(re.key)) continue;
            if (re.value > (nextReads[re.key] ?? 0)) {
              nextReads[re.key] = re.value;
              changed = true;
            }
          }
          for (final le in parsed.listened.entries) {
            if (!ctx.isAllowedMember(le.key)) continue;
            if (le.value > (nextListened[le.key] ?? 0)) {
              nextListened[le.key] = le.value;
              changed = true;
            }
          }
          if (changed) {
            _diaryById[eid] = existingDiary.copyWith(
              readReceipts: nextReads,
              listenedReceipts: nextListened,
            );
            ctx.didMutate = true;
            ctx.affectedDiaryIds.add(eid);
          }
        } else {
          final target = _pendingDiaryReceipts.putIfAbsent(
            eid,
            _PendingDiaryReceipts.new,
          );
          var changed = false;
          for (final re in parsed.read.entries) {
            if (!ctx.isAllowedMember(re.key)) continue;
            if (re.value > (target.read[re.key] ?? 0)) {
              target.read[re.key] = re.value;
              changed = true;
            }
          }
          for (final le in parsed.listened.entries) {
            if (!ctx.isAllowedMember(le.key)) continue;
            if (le.value > (target.listened[le.key] ?? 0)) {
              target.listened[le.key] = le.value;
              changed = true;
            }
          }
          if (changed) {
            ctx.didMutate = true;
          } else if (target.read.isEmpty && target.listened.isEmpty) {
            _pendingDiaryReceipts.remove(eid);
          }
        }
      }
    }

    final rawPendingHighlights = snapshot['pendingDiaryHighlights'];
    if (rawPendingHighlights is Map) {
      for (final e in rawPendingHighlights.entries) {
        final eid = e.key.toString().trim();
        if (eid.isEmpty ||
            rejectedDiaryIds.contains(eid) ||
            !CoupleSyncMergeEngine._isSafeText(eid, 'diary.entryId')) {
          continue;
        }
        final localLayer = _diaryLayers[eid];
        if (localLayer != null && localLayer != SpaceIsolationLayer.shared) {
          continue;
        }
        final parsed = _PendingDiaryHighlightSlot.tryFromJson(
          e.value,
          clampHlc: ctx.clampIncomingHlc,
        );
        if (parsed == null) continue;
        final validSlots = <String, _DiaryMemberHighlightSlot>{};
        for (final se in parsed.memberSlots.entries) {
          if (ctx.isClockRevoked(se.value.hlc)) continue;
          if (se.value.memberId != '_legacy' &&
              !ctx.isAllowedMember(se.value.memberId)) {
            continue;
          }
          validSlots[se.key] = se.value;
        }
        if (validSlots.isEmpty) continue;

        final existingDiary = _diaryById[eid];
        if (existingDiary != null) {
          final localSlots = _diaryHighlightMemberSlots.putIfAbsent(
            eid,
            () => <String, _DiaryMemberHighlightSlot>{},
          );
          var changed = false;
          for (final se in validSlots.entries) {
            final cur = localSlots[se.key];
            if (!ctx.isFromSelf && ctx.cleanMy.isNotEmpty && se.key == ctx.cleanMy) {
              if (cur != null) continue;
              localSlots[se.key] = se.value;
              changed = true;
              continue;
            }
            if (cur == null || se.value.hlc > cur.hlc) {
              localSlots[se.key] = se.value;
              changed = true;
            }
          }
          if (changed) {
            final computed = _computeMergedDiaryHighlights(
              localSlots,
              text: existingDiary.text,
            );
            _diaryHighlightClocks[eid] = computed.latestHlc;
            _diaryById[eid] = existingDiary.copyWith(
              highlights: computed.spans,
              highlightsUpdatedAtMs: computed.latestHlc.physicalMs,
              highlightsHlcRaw: computed.latestHlc.serialize(),
            );
            ctx.didMutate = true;
            ctx.affectedDiaryIds.add(eid);
          }
        } else {
          _evictOldestPendingDiaryHighlightIfNeeded(eid);
          final prevPending = _pendingDiaryHighlights[eid];
          final nextSlots = Map<String, _DiaryMemberHighlightSlot>.from(
            prevPending?.memberSlots ??
                const <String, _DiaryMemberHighlightSlot>{},
          );
          var changed = false;
          for (final se in validSlots.entries) {
            final cur = nextSlots[se.key];
            if (!ctx.isFromSelf && ctx.cleanMy.isNotEmpty && se.key == ctx.cleanMy) {
              if (cur != null) continue;
              nextSlots[se.key] = se.value;
              changed = true;
              continue;
            }
            if (cur == null || se.value.hlc > cur.hlc) {
              nextSlots[se.key] = se.value;
              changed = true;
            }
          }
          if (changed) {
            final computed = _computeMergedDiaryHighlights(nextSlots);
            _pendingDiaryHighlights[eid] = _PendingDiaryHighlightSlot(
              memberSlots: nextSlots,
              latestHlc: computed.latestHlc,
            );
            _diaryHighlightClocks[eid] = computed.latestHlc;
            ctx.didMutate = true;
          }
        }
      }
    }

    // ==================== 10. 合并照片角落图钉（含删除墓碑 + 本人署名防篡改） ====================
    final incomingPinClocks = <String, HlcTimestamp>{};
    final rawPinClocks = snapshot['pinNoteClocks'];
    if (rawPinClocks is Map) {
      for (final e in rawPinClocks.entries) {
        final clock = ctx.tryParseHlc(e.value);
        if (clock != null) {
          incomingPinClocks[e.key.toString().trim()] = clock;
        }
      }
    }

    final rawPins = snapshot['pinNotes'];
    if (rawPins is Map) {
      for (final e in rawPins.entries) {
        final keyId = e.key.toString().trim();
        if (e.value is! Map) continue;
        PhotoPinNote incoming;
        try {
          incoming = PhotoPinNote.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        } catch (_) {
          continue;
        }
        final noteId = incoming.noteId.isNotEmpty ? incoming.noteId : keyId;
        if (noteId.isEmpty ||
            !ctx.isAllowedMember(incoming.authorMemberId) ||
            !CoupleSyncMergeEngine._isSafePinNote(incoming)) {
          continue;
        }
        final remoteClock = incomingPinClocks[noteId];
        if (remoteClock != null && ctx.isClockRevoked(remoteClock)) continue;
        if (ctx.rejectedIncomingPhotoIds.contains(incoming.photoId)) continue;
        final canonicalPhotoId =
            ctx.incomingToCanonicalPhotoId[incoming.photoId] ??
            resolveCanonicalPhotoId(incoming.photoId);
        final linkedPhoto = _photos[canonicalPhotoId];
        if (linkedPhoto != null) {
          if (linkedPhoto.layer != SpaceIsolationLayer.shared) continue;
          final linkedAlbum = _albums[linkedPhoto.albumId];
          if (linkedAlbum != null &&
              (linkedAlbum.layer != SpaceIsolationLayer.shared ||
                  linkedAlbum.isSealedSurprise)) {
            continue;
          }
        }

        final incomingReaders = incoming.readByMemberIds
            .where(ctx.isAllowedMember)
            .toSet();
        final existing = _pinNotes[noteId];
        final localClock = _pinNoteClocks[noteId];

        // 严防跨作者覆盖同一 noteId 正文，仅放行已阅并集。
        if (existing != null &&
            existing.authorMemberId.isNotEmpty &&
            existing.authorMemberId != incoming.authorMemberId) {
          final mergedReaders = <String>{
            ...existing.readByMemberIds,
            ...incomingReaders,
          };
          if (mergedReaders.length > existing.readByMemberIds.length) {
            _pinNotes[noteId] = existing.copyWith(
              readByMemberIds: mergedReaders,
            );
            ctx.didMutate = true;
            ctx.affectedPhotoIds.add(canonicalPhotoId);
          }
          continue;
        }

        // 单成员归属槽位防篡改：来自伴侣的本人署名图钉，本地已有时绝不覆写，仅合并已阅回执；本地缺失时允许冷启回填。
        if (!ctx.isFromSelf &&
            ctx.cleanMy.isNotEmpty &&
            incoming.authorMemberId == ctx.cleanMy) {
          if (existing != null) {
            final mergedReaders = <String>{
              ...existing.readByMemberIds,
              ...incomingReaders,
            };
            if (mergedReaders.length > existing.readByMemberIds.length) {
              _pinNotes[noteId] = existing.copyWith(
                readByMemberIds: mergedReaders,
              );
              ctx.didMutate = true;
              ctx.affectedPhotoIds.add(canonicalPhotoId);
            }
            continue;
          }
          if (!incoming.isDeleted &&
              _activePinNoteCountForPhoto(canonicalPhotoId) >=
                  CoupleSyncMergeEngine.maxPinNotesPerPhoto) {
            continue;
          }
          _pinNotes[noteId] = PhotoPinNote(
            noteId: noteId,
            photoId: canonicalPhotoId,
            authorMemberId: incoming.authorMemberId,
            normalizedX: incoming.clampedX,
            normalizedY: incoming.clampedY,
            text: incoming.text,
            createdAtMs: incoming.createdAtMs,
            updatedAtMs: incoming.updatedAtMs,
            colorTag: incoming.colorTag,
            isDeleted: incoming.isDeleted,
            readByMemberIds: Set<String>.unmodifiable(incomingReaders),
          );
          if (remoteClock != null) {
            _pinNoteClocks[noteId] = remoteClock;
          }
          ctx.didMutate = true;
          ctx.affectedPhotoIds.add(canonicalPhotoId);
          continue;
        }

        if (existing == null) {
          if (!incoming.isDeleted &&
              _activePinNoteCountForPhoto(canonicalPhotoId) >=
                  CoupleSyncMergeEngine.maxPinNotesPerPhoto) {
            continue;
          }
          _pinNotes[noteId] = PhotoPinNote(
            noteId: noteId,
            photoId: canonicalPhotoId,
            authorMemberId: incoming.authorMemberId,
            normalizedX: incoming.clampedX,
            normalizedY: incoming.clampedY,
            text: incoming.text,
            createdAtMs: incoming.createdAtMs,
            updatedAtMs: incoming.updatedAtMs,
            colorTag: incoming.colorTag,
            isDeleted: incoming.isDeleted,
            readByMemberIds: Set<String>.unmodifiable(incomingReaders),
          );
          if (remoteClock != null) {
            _pinNoteClocks[noteId] = remoteClock;
          }
          ctx.didMutate = true;
          ctx.affectedPhotoIds.add(canonicalPhotoId);
        } else {
          final mergedReaders = <String>{
            ...existing.readByMemberIds,
            ...incomingReaders,
          };
          final remoteWins = remoteClock != null
              ? (localClock == null || remoteClock > localClock)
              : (localClock == null &&
                    incoming.updatedAtMs > existing.updatedAtMs);
          if (remoteWins) {
            if (existing.isDeleted &&
                !incoming.isDeleted &&
                _activePinNoteCountForPhoto(canonicalPhotoId) >=
                    CoupleSyncMergeEngine.maxPinNotesPerPhoto) {
              continue;
            }
            _pinNotes[noteId] = PhotoPinNote(
              noteId: noteId,
              photoId: canonicalPhotoId,
              authorMemberId: existing.authorMemberId.isNotEmpty
                  ? existing.authorMemberId
                  : incoming.authorMemberId,
              normalizedX: incoming.clampedX,
              normalizedY: incoming.clampedY,
              text: incoming.text,
              createdAtMs: CoupleSyncMergeEngine._minNonZero(existing.createdAtMs, incoming.createdAtMs),
              updatedAtMs: incoming.updatedAtMs,
              colorTag: incoming.colorTag,
              isDeleted: incoming.isDeleted,
              readByMemberIds: Set<String>.unmodifiable(mergedReaders),
            );
            if (remoteClock != null) {
              _pinNoteClocks[noteId] = remoteClock;
            }
            ctx.didMutate = true;
            ctx.affectedPhotoIds.add(canonicalPhotoId);
          } else if (mergedReaders.length > existing.readByMemberIds.length) {
            _pinNotes[noteId] = existing.copyWith(
              readByMemberIds: mergedReaders,
            );
            ctx.didMutate = true;
            ctx.affectedPhotoIds.add(canonicalPhotoId);
          }
        }
      }
    }

    // ==================== 11. 合并百事志双视角感言（单成员归属槽位防篡改） ====================
    final incomingBucketClocks = <String, Map<String, HlcTimestamp>>{};
    final rawBucketClocks = snapshot['bucketNoteClocks'];
    if (rawBucketClocks is Map) {
      for (final e in rawBucketClocks.entries) {
        if (e.value is! Map) continue;
        final inner = <String, HlcTimestamp>{};
        for (final be in (e.value as Map).entries) {
          final mId = be.key.toString().trim();
          final clock = ctx.tryParseHlc(be.value);
          if (ctx.isAllowedMember(mId) && clock != null && !ctx.isClockRevoked(clock)) {
            inner[mId] = clock;
          }
        }
        incomingBucketClocks[e.key.toString().trim()] = inner;
      }
    }

    final rawBuckets = snapshot['bucketRecords'];
    if (rawBuckets is Map) {
      for (final e in rawBuckets.entries) {
        final keyId = e.key.toString().trim();
        if (e.value is! Map) continue;
        BucketDualPerspectiveRecord incoming;
        try {
          incoming = BucketDualPerspectiveRecord.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        } catch (_) {
          continue;
        }
        final bucketId = incoming.bucketItemId.isNotEmpty
            ? incoming.bucketItemId
            : keyId;
        if (bucketId.isEmpty || !CoupleSyncMergeEngine._isSafeText(bucketId, 'bucket.id')) continue;

        final existing = _bucketRecords[bucketId];
        final localClocks = _bucketNoteClocks[bucketId];
        final remoteClocks = incomingBucketClocks[bucketId];

        final nextNotes = Map<String, BucketMemberNote>.from(
          existing?.notesByMember ?? const <String, BucketMemberNote>{},
        );
        final nextClocks = Map<String, HlcTimestamp>.from(
          localClocks ?? const <String, HlcTimestamp>{},
        );
        var clocksChanged = false;

        for (final ne in incoming.notesByMember.entries) {
          final memberId = ne.key.trim();
          final note = ne.value;
          if (!ctx.isAllowedMember(memberId)) continue;
          if (!CoupleSyncMergeEngine._isSafeText(note.note, 'bucket.note') ||
              !CoupleSyncMergeEngine._isSafeText(note.moodTag, 'bucket.moodTag')) {
            continue;
          }
          final rClock = remoteClocks?[memberId];
          final lClock = nextClocks[memberId];
          final lNote = nextNotes[memberId];

          // 单成员归属槽位防篡改：来自伴侣时，本人感言仅在本地槽位完全不存在时允许冷启回填。
          if (!ctx.isFromSelf && ctx.cleanMy.isNotEmpty && memberId == ctx.cleanMy) {
            if (lNote != null || lClock != null) continue;
            nextNotes[memberId] = note;
            if (rClock != null) {
              nextClocks[memberId] = rClock;
              clocksChanged = true;
            }
            continue;
          }

          if (rClock != null) {
            if (lClock == null || rClock > lClock) {
              nextNotes[memberId] = note;
              nextClocks[memberId] = rClock;
              clocksChanged = true;
            }
          } else if (lClock == null &&
              (lNote == null || note.updatedAtMs > lNote.updatedAtMs)) {
            nextNotes[memberId] = note;
          }
        }

        if (remoteClocks != null) {
          for (final ce in remoteClocks.entries) {
            final memberId = ce.key;
            if (!ctx.isAllowedMember(memberId)) continue;
            if (!ctx.isFromSelf && ctx.cleanMy.isNotEmpty && memberId == ctx.cleanMy) {
              if (nextClocks.containsKey(memberId) ||
                  nextNotes.containsKey(memberId)) {
                continue;
              }
            }
            final cur = nextClocks[memberId];
            if (cur == null || ce.value > cur) {
              nextClocks[memberId] = ce.value;
              clocksChanged = true;
            }
          }
        }

        final nextCompleted = <String>{
          ...?existing?.completedByMemberIds,
          for (final m in incoming.completedByMemberIds)
            if (ctx.isAllowedMember(m)) m,
        };
        final nextLinked = <String>{...?existing?.linkedPhotoIds};
        for (final rawPid in incoming.linkedPhotoIds) {
          if (ctx.rejectedIncomingPhotoIds.contains(rawPid) ||
              !CoupleSyncMergeEngine._isSafeText(rawPid, 'bucket.linkedPhotoId')) {
            continue;
          }
          final cp =
              ctx.incomingToCanonicalPhotoId[rawPid] ??
              resolveCanonicalPhotoId(rawPid);
          final linkedPhoto = _photos[cp];
          if (linkedPhoto != null &&
              linkedPhoto.layer != SpaceIsolationLayer.shared) {
            continue;
          }
          if (cp.isNotEmpty) nextLinked.add(cp);
        }

        int? mergedCompletedAt = existing?.completedAtMs;
        final incAt = incoming.completedAtMs;
        if (incAt != null && incAt > 0) {
          if (mergedCompletedAt == null || incAt < mergedCompletedAt) {
            mergedCompletedAt = incAt;
          }
        }

        final mergedBucket = BucketDualPerspectiveRecord(
          bucketItemId: bucketId,
          completedByMemberIds: Set<String>.unmodifiable(nextCompleted),
          completedAtMs: mergedCompletedAt,
          notesByMember: Map<String, BucketMemberNote>.unmodifiable(nextNotes),
          linkedPhotoIds: Set<String>.unmodifiable(nextLinked),
        );

        final isEmptyNew =
            existing == null &&
            mergedBucket.completedByMemberIds.isEmpty &&
            mergedBucket.notesByMember.isEmpty &&
            mergedBucket.linkedPhotoIds.isEmpty;
        if (isEmptyNew) continue;

        if (existing == null ||
            clocksChanged ||
            !CoupleSyncMergeEngine._bucketRecordEquals(existing, mergedBucket)) {
          _bucketRecords[bucketId] = mergedBucket;
          if (nextClocks.isNotEmpty) {
            _bucketNoteClocks[bucketId] = nextClocks;
          }
          ctx.didMutate = true;
          ctx.affectedBucketIds.add(bucketId);
        }
      }
    }

    // ==================== 12. 合并远程火漆时间胶囊（保留密文，单调拆封） ====================
    final rawCapsules = snapshot['capsules'];
    if (rawCapsules is Map) {
      for (final e in rawCapsules.entries) {
        final keyId = e.key.toString().trim();
        if (e.value is! Map) continue;
        RemoteTimeCapsuleNotice incoming;
        try {
          incoming = RemoteTimeCapsuleNotice.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        } catch (_) {
          continue;
        }
        final capsuleId = incoming.capsuleId.isNotEmpty
            ? incoming.capsuleId
            : keyId;
        if (capsuleId.isEmpty || !CoupleSyncMergeEngine._isSafeCapsule(incoming)) continue;
        if (incoming.senderMemberId.isNotEmpty &&
            !ctx.isAllowedMember(incoming.senderMemberId)) {
          continue;
        }
        if (incoming.openedByMemberId != null &&
            incoming.openedByMemberId!.isNotEmpty &&
            !ctx.isAllowedMember(incoming.openedByMemberId!)) {
          continue;
        }

        final existing = _capsules[capsuleId];
        if (existing == null) {
          _capsules[capsuleId] = incoming;
          ctx.didMutate = true;
          ctx.affectedCapsuleIds.add(capsuleId);
        } else {
          final nextOpened = existing.isOpened || incoming.isOpened;
          int? nextOpenedAt = existing.openedAtMs;
          if (incoming.openedAtMs != null) {
            if (nextOpenedAt == null || incoming.openedAtMs! < nextOpenedAt) {
              nextOpenedAt = incoming.openedAtMs;
            }
          }
          final nextOpenedBy =
              (existing.openedByMemberId != null &&
                  existing.openedByMemberId!.isNotEmpty)
              ? existing.openedByMemberId
              : incoming.openedByMemberId;
          final nextSender = existing.senderMemberId.isNotEmpty
              ? existing.senderMemberId
              : incoming.senderMemberId;
          final nextTitle = existing.title.isNotEmpty
              ? existing.title
              : incoming.title;
          final nextUnlockAt = existing.unlockAtMs > 0
              ? existing.unlockAtMs
              : incoming.unlockAtMs;
          final nextCreatedAt = CoupleSyncMergeEngine._minNonZero(
            existing.createdAtMs,
            incoming.createdAtMs,
          );
          final nextCipher = existing.sealedCiphertextB64.isNotEmpty
              ? existing.sealedCiphertextB64
              : incoming.sealedCiphertextB64;

          final changed =
              nextOpened != existing.isOpened ||
              nextOpenedAt != existing.openedAtMs ||
              nextOpenedBy != existing.openedByMemberId ||
              nextSender != existing.senderMemberId ||
              nextTitle != existing.title ||
              nextUnlockAt != existing.unlockAtMs ||
              nextCreatedAt != existing.createdAtMs ||
              nextCipher != existing.sealedCiphertextB64;
          if (changed) {
            _capsules[capsuleId] = RemoteTimeCapsuleNotice(
              capsuleId: capsuleId,
              senderMemberId: nextSender,
              title: nextTitle,
              unlockAtMs: nextUnlockAt,
              createdAtMs: nextCreatedAt,
              sealedCiphertextB64: nextCipher,
              isOpened: nextOpened,
              openedAtMs: nextOpenedAt,
              openedByMemberId: nextOpenedBy,
            );
            ctx.didMutate = true;
            ctx.affectedCapsuleIds.add(capsuleId);
          }
        }
      }
    }

    // ==================== 13. 合并背靠背默契挑图会话 ====================
    final incomingTriageClocks = <String, Map<String, HlcTimestamp>>{};
    final rawTriageClocks = snapshot['coTriageVoteClocks'];
    if (rawTriageClocks is Map) {
      for (final e in rawTriageClocks.entries) {
        if (e.value is! Map) continue;
        final inner = <String, HlcTimestamp>{};
        for (final ve in (e.value as Map).entries) {
          final clock = ctx.tryParseHlc(ve.value);
          if (clock != null && !ctx.isClockRevoked(clock)) {
            inner[ve.key.toString().trim()] = clock;
          }
        }
        incomingTriageClocks[e.key.toString().trim()] = inner;
      }
    }

    final rawTriages = snapshot['coTriageSessions'];
    if (rawTriages is Map) {
      for (final e in rawTriages.entries) {
        final keyId = e.key.toString().trim();
        if (e.value is! Map) continue;
        CoTriageSession incoming;
        try {
          incoming = CoTriageSession.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        } catch (_) {
          continue;
        }
        final sid = incoming.sessionId.isNotEmpty ? incoming.sessionId : keyId;
        if (sid.isEmpty ||
            !CoupleSyncMergeEngine._isSafeCoTriageSession(incoming) ||
            (incoming.createdByMemberId.isNotEmpty &&
                !ctx.isAllowedMember(incoming.createdByMemberId)) ||
            ctx.rejectedAlbumIds.contains(incoming.albumId)) {
          continue;
        }
        final albumMeta = _albums[incoming.albumId];
        if (albumMeta != null &&
            (albumMeta.layer != SpaceIsolationLayer.shared ||
                albumMeta.isSealedSurprise)) {
          continue;
        }

        final existing = _coTriageSessions[sid];
        final localClocks = _coTriageVoteClocks[sid];
        final remoteClocks = incomingTriageClocks[sid];
        final nextClocks = Map<String, HlcTimestamp>.from(
          localClocks ?? const <String, HlcTimestamp>{},
        );

        final mergedPhotoIdSet = <String>{...?existing?.photoIds};
        for (final rawPid in incoming.photoIds) {
          if (ctx.rejectedIncomingPhotoIds.contains(rawPid)) continue;
          final cp =
              ctx.incomingToCanonicalPhotoId[rawPid] ??
              resolveCanonicalPhotoId(rawPid);
          final lp = _photos[cp];
          if (lp != null && lp.layer != SpaceIsolationLayer.shared) continue;
          if (cp.isNotEmpty) mergedPhotoIdSet.add(cp);
        }

        final nextVotes = <String, Map<String, CoTriageVote>>{
          if (existing != null)
            for (final ve in existing.votes.entries)
              ve.key: Map<String, CoTriageVote>.from(ve.value),
        };
        var votesOrClocksChanged = false;

        for (final ve in incoming.votes.entries) {
          final rawPid = ve.key;
          if (ctx.rejectedIncomingPhotoIds.contains(rawPid)) continue;
          final cp =
              ctx.incomingToCanonicalPhotoId[rawPid] ??
              resolveCanonicalPhotoId(rawPid);
          final lp = _photos[cp];
          if (lp != null && lp.layer != SpaceIsolationLayer.shared) continue;
          if (cp.isEmpty) continue;
          for (final mv in ve.value.entries) {
            final memberId = mv.key.trim();
            if (!ctx.isAllowedMember(memberId)) continue;
            final slotKey = '$cp|$memberId';
            final rawSlotKey = '$rawPid|$memberId';
            final rClock = remoteClocks?[rawSlotKey] ?? remoteClocks?[slotKey];
            final lClock = nextClocks[slotKey];
            final curVote = nextVotes[cp]?[memberId];
            if (!ctx.isFromSelf && ctx.cleanMy.isNotEmpty && memberId == ctx.cleanMy) {
              if (curVote != null || lClock != null) continue;
            }
            if (rClock != null) {
              if (lClock == null || rClock > lClock) {
                nextVotes.putIfAbsent(
                  cp,
                  () => <String, CoTriageVote>{},
                )[memberId] = mv.value;
                nextClocks[slotKey] = rClock;
                mergedPhotoIdSet.add(cp);
                votesOrClocksChanged = true;
              }
            } else if (lClock == null && curVote == null) {
              nextVotes.putIfAbsent(
                cp,
                () => <String, CoTriageVote>{},
              )[memberId] = mv.value;
              mergedPhotoIdSet.add(cp);
              votesOrClocksChanged = true;
            }
          }
        }
        if (remoteClocks != null && remoteClocks.isNotEmpty) {
          for (final rc in remoteClocks.entries) {
            final int sep = rc.key.lastIndexOf('|');
            if (sep <= 0 || sep >= rc.key.length - 1) continue;
            final String rawPid = rc.key.substring(0, sep).trim();
            final String memberId = rc.key.substring(sep + 1).trim();
            if (!ctx.isAllowedMember(memberId)) continue;
            final String cp =
                ctx.incomingToCanonicalPhotoId[rawPid] ??
                resolveCanonicalPhotoId(rawPid);
            if (cp.isEmpty || ctx.rejectedIncomingPhotoIds.contains(rawPid)) {
              continue;
            }
            if (!ctx.isFromSelf && ctx.cleanMy.isNotEmpty && memberId == ctx.cleanMy) {
              continue;
            }
            if (incoming.votes[rawPid]?.containsKey(memberId) == true ||
                incoming.votes[cp]?.containsKey(memberId) == true) {
              continue;
            }
            final String slotKey = '$cp|$memberId';
            final HlcTimestamp? lClock = nextClocks[slotKey];
            if (lClock == null || rc.value > lClock) {
              final existingPhotoVotes = nextVotes[cp];
              if (existingPhotoVotes != null &&
                  existingPhotoVotes.remove(memberId) != null) {
                if (existingPhotoVotes.isEmpty) {
                  nextVotes.remove(cp);
                }
                votesOrClocksChanged = true;
              }
              nextClocks[slotKey] = rc.value;
              votesOrClocksChanged = true;
            }
          }
        }

        final sortedPhotoIds = mergedPhotoIdSet.toList()..sort();
        int? mergedClosedAt = existing?.closedAtMs;
        if (incoming.closedAtMs != null) {
          if (mergedClosedAt == null || incoming.closedAtMs! > mergedClosedAt) {
            mergedClosedAt = incoming.closedAtMs;
          }
        }

        final mergedSession = CoTriageSession(
          sessionId: sid,
          albumId: existing?.albumId.isNotEmpty == true
              ? existing!.albumId
              : incoming.albumId,
          photoIds: List<String>.unmodifiable(sortedPhotoIds),
          createdByMemberId: existing?.createdByMemberId.isNotEmpty == true
              ? existing!.createdByMemberId
              : incoming.createdByMemberId,
          createdAtMs: CoupleSyncMergeEngine._minNonZero(
            existing?.createdAtMs ?? 0,
            incoming.createdAtMs,
          ),
          closedAtMs: mergedClosedAt,
          revealOnlyWhenBothVoted:
              existing?.revealOnlyWhenBothVoted ??
              incoming.revealOnlyWhenBothVoted,
          votes: Map<String, Map<String, CoTriageVote>>.unmodifiable(
            nextVotes.map(
              (k, v) => MapEntry<String, Map<String, CoTriageVote>>(
                k,
                Map<String, CoTriageVote>.unmodifiable(v),
              ),
            ),
          ),
        );

        if (existing == null ||
            votesOrClocksChanged ||
            !CoupleSyncMergeEngine._coTriageSessionEquals(existing, mergedSession)) {
          _coTriageSessions[sid] = mergedSession;
          if (nextClocks.isNotEmpty) {
            _coTriageVoteClocks[sid] = nextClocks;
          }
          ctx.didMutate = true;
        }
      }
    }

    // ==================== 14. 合并空间元信息、成员昵称与纪念日快照 ====================
    final incomingSpaceFieldClocks = <String, HlcTimestamp>{};
    final rawSpaceFieldClocks = snapshot['spaceMetaFieldClocks'];
    if (rawSpaceFieldClocks is Map) {
      for (final e in rawSpaceFieldClocks.entries) {
        final key = e.key.toString().trim();
        final clock = ctx.tryParseHlc(e.value);
        if (key.isNotEmpty &&
            clock != null &&
            !ctx.isClockRevoked(clock) &&
            CoupleSyncMergeEngine._isSafeText(key, 'spaceMetaFieldClock')) {
          incomingSpaceFieldClocks[key] = clock;
        }
      }
    }

    final rawDisplayNames = snapshot['memberDisplayNames'];
    if (rawDisplayNames is Map) {
      for (final e in rawDisplayNames.entries) {
        final memberId = e.key.toString().trim();
        final name = e.value?.toString().trim() ?? '';
        if (!ctx.isAllowedMember(memberId) ||
            name.isEmpty ||
            !CoupleSyncMergeEngine._isSafeText(name, 'memberDisplayName')) {
          continue;
        }
        final clockKey = 'memberDisplayName:$memberId';
        final rClock = incomingSpaceFieldClocks[clockKey];
        final lClock = _spaceMetaFieldClocks[clockKey];
        final lName = _memberDisplayNames[memberId];
        if (!ctx.isFromSelf &&
            ctx.cleanMy.isNotEmpty &&
            memberId == ctx.cleanMy &&
            lName != null &&
            lName.isNotEmpty) {
          continue;
        }
        final shouldWrite = rClock != null
            ? (lClock == null || rClock > lClock)
            : (lClock == null && (lName == null || lName.isEmpty));
        if (shouldWrite) {
          _memberDisplayNames[memberId] = name;
          if (rClock != null) {
            _spaceMetaFieldClocks[clockKey] = rClock;
          }
          ctx.didMutate = true;
          ctx.spaceMetaUpdated = true;
        }
      }
    }

    var annivFieldClockAdvanced = false;
    for (final e in incomingSpaceFieldClocks.entries) {
      if (e.key.startsWith('memberDisplayName:')) continue;
      final prev = _spaceMetaFieldClocks[e.key];
      if (prev == null || e.value > prev) {
        _spaceMetaFieldClocks[e.key] = e.value;
        ctx.didMutate = true;
        ctx.spaceMetaUpdated = true;
        if (e.key == 'field:anniversaries' ||
            e.key == 'field:primaryAnniversaryDate') {
          annivFieldClockAdvanced = true;
        }
      }
    }

    final rawSpaceMetaClock = ctx.tryParseHlc(snapshot['spaceMetaClock']);
    final validSpaceMetaClock =
        rawSpaceMetaClock != null && !ctx.isClockRevoked(rawSpaceMetaClock)
        ? rawSpaceMetaClock
        : null;
    final spaceMetaClockAdvanced =
        validSpaceMetaClock != null &&
        (_spaceMetaClock == null || validSpaceMetaClock > _spaceMetaClock!);

    final rawAnnivs = snapshot['anniversariesSnapshot'];
    List<Map<String, Object?>>? safeIncomingAnnivs;
    if (rawAnnivs is List) {
      final normalized = CoupleSyncMergeEngine._normalizeAnniversariesList(rawAnnivs);
      if (normalized != null &&
          normalized.every((item) => CoupleSyncMergeEngine._isSafeJsonObject(item, 'anniversary'))) {
        safeIncomingAnnivs = normalized;
      }
    }
    final rawPrimaryAnniv = snapshot['primaryAnniversaryDateSnapshot'];
    final safeIncomingPrimary =
        rawPrimaryAnniv is String &&
            CoupleSyncMergeEngine._isSafeText(rawPrimaryAnniv.trim(), 'primaryAnniversaryDate')
        ? rawPrimaryAnniv.trim()
        : null;

    if (spaceMetaClockAdvanced) {
      _spaceMetaClock = validSpaceMetaClock;
      ctx.didMutate = true;
      ctx.spaceMetaUpdated = true;
    }

    final shouldColdFillAnniv =
        validSpaceMetaClock == null &&
        _spaceMetaClock == null &&
        _anniversariesSnapshot.isEmpty &&
        _primaryAnniversaryDateSnapshot == null &&
        ((safeIncomingAnnivs != null && safeIncomingAnnivs.isNotEmpty) ||
            (safeIncomingPrimary != null && safeIncomingPrimary.isNotEmpty));

    if (spaceMetaClockAdvanced || annivFieldClockAdvanced || shouldColdFillAnniv) {
      var annivChanged = false;
      if (safeIncomingAnnivs != null) {
        _anniversariesSnapshot = safeIncomingAnnivs;
        annivChanged = true;
      }
      if (safeIncomingPrimary != null) {
        _primaryAnniversaryDateSnapshot = safeIncomingPrimary;
        annivChanged = true;
      }
      if (annivChanged) {
        ctx.anniversariesUpdated = true;
        ctx.spaceMetaUpdated = true;
        ctx.didMutate = true;
      }
    }

  }
}
