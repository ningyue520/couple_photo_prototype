part of '../couple_sync_merge_engine.dart';

extension CoupleSyncMergeEnginePart02 on CoupleSyncMergeEngine {

  /// 按 CRDT 法则逐实体安全合入对端发来的过滤检查点，绝不覆盖本地状态，严格防越权与防篡改。
  FilteredSnapshotMergeResult mergeFilteredSnapshot(
    Map<String, Object?> snapshot, {
    required String senderMemberId,
    required String myMemberId,
    required Set<String> allowedMemberIds,
    Set<String> revokedDeviceIds = const <String>{},
    HlcTimestamp Function(HlcTimestamp)? clampIncomingHlc,
  }) {
    final cleanSender = senderMemberId.trim();
    final cleanMy = myMemberId.trim();
    final cleanAllowed = allowedMemberIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    if (cleanSender.isEmpty || !cleanAllowed.contains(cleanSender)) {
      return const FilteredSnapshotMergeResult();
    }
    final isFromSelf = cleanMy.isNotEmpty && cleanSender == cleanMy;

    final effectiveRevokedDevices = <String>{
      for (final d in revokedDeviceIds)
        if (d.trim().isNotEmpty) d.trim(),
      ...allRevokedDeviceIds,
    };

    bool isAllowedMember(String memberId) {
      final clean = memberId.trim();
      return clean.isNotEmpty && cleanAllowed.contains(clean);
    }

    bool isRevokedDev(String deviceId) {
      final clean = deviceId.trim();
      if (clean.isEmpty) return false;
      return effectiveRevokedDevices.contains(clean) || isDeviceRevoked(clean);
    }

    bool isClockRevoked(HlcTimestamp hlc) => isRevokedDev(hlc.deviceId);

    HlcTimestamp clampClock(HlcTimestamp hlc) =>
        clampIncomingHlc != null ? clampIncomingHlc(hlc) : hlc;

    HlcTimestamp? tryParseHlc(Object? raw) {
      if (raw == null) return null;
      try {
        return clampClock(HlcTimestamp.fromJson(raw));
      } catch (_) {
        return null;
      }
    }

    var didMutate = false;
    final affectedAlbumIds = <String>{};
    final affectedPhotoIds = <String>{};
    final affectedDiaryIds = <String>{};
    final affectedHeartPhotoIds = <String>{};
    final affectedBucketIds = <String>{};
    final affectedCapsuleIds = <String>{};
    var anniversariesUpdated = false;
    var spaceMetaUpdated = false;
    final revokedDeviceIdsAdded = <String>{};
    final photosToRecompute = <String>{};

    // ==================== 1. 优先合并永久吊销设备墓碑 ====================
    final rawRevokedClocks = snapshot['revokedDeviceClocks'];
    if (rawRevokedClocks is Map) {
      for (final me in rawRevokedClocks.entries) {
        final memberId = me.key.toString().trim();
        if (!isAllowedMember(memberId) || !CoupleSyncMergeEngine._isSafeText(memberId, 'memberId')) {
          continue;
        }
        if (me.value is! Map) continue;
        for (final de in (me.value as Map).entries) {
          final deviceId = de.key.toString().trim();
          if (deviceId.isEmpty || !CoupleSyncMergeEngine._isSafeText(deviceId, 'deviceId')) continue;
          final remoteClock = tryParseHlc(de.value);
          if (remoteClock == null) continue;
          final wasRevoked = isDeviceRevoked(deviceId);
          final revokeMap = _revokedDeviceClocks.putIfAbsent(
            memberId,
            () => <String, HlcTimestamp>{},
          );
          final prev = revokeMap[deviceId];
          if (prev == null || remoteClock > prev) {
            revokeMap[deviceId] = remoteClock;
            didMutate = true;
          }
          if (_memberDevices[memberId]?.remove(deviceId) != null) {
            didMutate = true;
          }
          effectiveRevokedDevices.add(deviceId);
          if (!wasRevoked) {
            revokedDeviceIdsAdded.add(deviceId);
            didMutate = true;
          }
        }
      }
    }

    // ==================== 2. 合并成员多设备注册表 ====================
    final incomingMemberDevClocks = <String, Map<String, HlcTimestamp>>{};
    final rawMemberDevClocks = snapshot['memberDeviceClocks'];
    if (rawMemberDevClocks is Map) {
      for (final me in rawMemberDevClocks.entries) {
        final memberId = me.key.toString().trim();
        if (!isAllowedMember(memberId) || me.value is! Map) continue;
        final inner = <String, HlcTimestamp>{};
        for (final de in (me.value as Map).entries) {
          final deviceId = de.key.toString().trim();
          final clock = tryParseHlc(de.value);
          if (deviceId.isNotEmpty && clock != null && !isClockRevoked(clock)) {
            inner[deviceId] = clock;
          }
        }
        incomingMemberDevClocks[memberId] = inner;
      }
    }

    final rawMemberDevices = snapshot['memberDevices'];
    if (rawMemberDevices is Map) {
      for (final me in rawMemberDevices.entries) {
        final memberId = me.key.toString().trim();
        if (!isAllowedMember(memberId) ||
            !CoupleSyncMergeEngine._isSafeText(memberId, 'memberId') ||
            me.value is! Map) {
          continue;
        }
        for (final de in (me.value as Map).entries) {
          if (de.value is! Map) continue;
          SyncDevice incoming;
          try {
            incoming = SyncDevice.fromJson(
              Map<String, dynamic>.from(de.value as Map),
            );
          } catch (_) {
            continue;
          }
          final deviceId = incoming.deviceId.isNotEmpty
              ? incoming.deviceId
              : de.key.toString().trim();
          if (deviceId.isEmpty ||
              incoming.memberId != memberId ||
              isRevokedDev(deviceId) ||
              !CoupleSyncMergeEngine._isSafeSyncDevice(incoming)) {
            continue;
          }
          var ownedByOther = false;
          for (final other in _memberDevices.entries) {
            if (other.key != memberId && other.value.containsKey(deviceId)) {
              ownedByOther = true;
              break;
            }
          }
          if (ownedByOther) continue;

          final remoteClock = incomingMemberDevClocks[memberId]?[deviceId];
          final localClock = _memberDeviceClocks[memberId]?[deviceId];
          final devicesMap = _memberDevices.putIfAbsent(
            memberId,
            () => <String, SyncDevice>{},
          );
          final existingDev = devicesMap[deviceId];
          if (existingDev != null) {
            if (remoteClock == null ||
                (localClock != null && remoteClock <= localClock)) {
              continue;
            }
          } else {
            final seededIds = _seededMemberDeviceIds[memberId] ?? const <String>{};
            final activeIds = <String>{
              ...devicesMap.keys,
              for (final id in seededIds)
                if (!isRevokedDev(id)) id,
            };
            if (!activeIds.contains(deviceId) &&
                activeIds.length >= CoupleMember.maxDevicesPerMember) {
              continue;
            }
          }
          devicesMap[deviceId] = incoming.copyWith(isCurrentDevice: false);
          if (remoteClock != null) {
            _memberDeviceClocks.putIfAbsent(
              memberId,
              () => <String, HlcTimestamp>{},
            )[deviceId] = remoteClock;
          }
          didMutate = true;
        }
      }
    }

    // ==================== 3. 合并共享相册元数据 ====================
    final incomingAlbumClocks = <String, HlcTimestamp>{};
    final rawAlbumClocks = snapshot['albumClocks'];
    if (rawAlbumClocks is Map) {
      for (final e in rawAlbumClocks.entries) {
        final clock = tryParseHlc(e.value);
        if (clock != null) {
          incomingAlbumClocks[e.key.toString().trim()] = clock;
        }
      }
    }

    final incomingRevealClocks = <String, HlcTimestamp>{};
    final rawRevealClocks = snapshot['albumRevealClocks'];
    if (rawRevealClocks is Map) {
      for (final e in rawRevealClocks.entries) {
        final clock = tryParseHlc(e.value);
        if (clock != null && !isClockRevoked(clock)) {
          incomingRevealClocks[e.key.toString().trim()] = clock;
        }
      }
    }

    final rejectedAlbumIds = <String>{};
    final rawAlbums = snapshot['albums'];
    if (rawAlbums is Map) {
      for (final e in rawAlbums.entries) {
        final mapKey = e.key.toString().trim();
        if (e.value is! Map) continue;
        SharedAlbumMeta incoming;
        try {
          incoming = SharedAlbumMeta.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        } catch (_) {
          if (mapKey.isNotEmpty) rejectedAlbumIds.add(mapKey);
          continue;
        }
        final albumId = incoming.albumId.isNotEmpty ? incoming.albumId : mapKey;
        if (albumId.isEmpty) continue;
        if (incoming.layer != SpaceIsolationLayer.shared ||
            incoming.isSealedSurprise ||
            !CoupleSyncMergeEngine._isSafeAlbumMeta(incoming) ||
            (incoming.curatorMemberId.isNotEmpty &&
                !isAllowedMember(incoming.curatorMemberId))) {
          rejectedAlbumIds.add(albumId);
          continue;
        }
        final remoteClock = incomingAlbumClocks[albumId];
        if (remoteClock != null && isClockRevoked(remoteClock)) {
          continue;
        }

        final existing = _albums[albumId];
        if (existing != null && existing.layer == SpaceIsolationLayer.personal) {
          rejectedAlbumIds.add(albumId);
          continue;
        }
        if (existing != null &&
            existing.collabMode == AlbumCollabMode.curatorGuarded &&
            !existing.canMutateStructure(cleanSender)) {
          continue;
        }

        final remoteReveal = incomingRevealClocks[albumId];
        if (remoteReveal != null) {
          final prevReveal = _albumRevealClocks[albumId];
          if (prevReveal == null || remoteReveal > prevReveal) {
            _albumRevealClocks[albumId] = remoteReveal;
            didMutate = true;
            affectedAlbumIds.add(albumId);
          }
        }

        final alreadyRevealed = _albumRevealClocks.containsKey(albumId);
        final normalizedIncoming = SharedAlbumMeta(
          albumId: albumId,
          title: incoming.title,
          layer: SpaceIsolationLayer.shared,
          collabMode:
              (alreadyRevealed &&
                  incoming.collabMode == AlbumCollabMode.surpriseBox)
              ? AlbumCollabMode.equal
              : incoming.collabMode,
          curatorMemberId: incoming.curatorMemberId,
          isSurpriseRevealed: alreadyRevealed ? true : incoming.isSurpriseRevealed,
          surpriseRevealAtMs:
              existing?.surpriseRevealAtMs ?? incoming.surpriseRevealAtMs,
          surpriseTeaserTitle: incoming.surpriseTeaserTitle,
          updatedAtMs: incoming.updatedAtMs,
        );

        final localClock = _albumClocks[albumId];
        final shouldAccept = existing == null
            ? true
            : (remoteClock != null
                  ? (localClock == null || remoteClock > localClock)
                  : (localClock == null &&
                        normalizedIncoming.updatedAtMs > existing.updatedAtMs));
        if (shouldAccept) {
          _albums[albumId] = normalizedIncoming;
          if (remoteClock != null) {
            _albumClocks[albumId] = remoteClock;
          }
          didMutate = true;
          affectedAlbumIds.add(albumId);
        }
      }
    }

    // ==================== 4. 合并照片、起源时钟、字段时钟与别名 ====================
    final incomingOriginClocks = <String, HlcTimestamp>{};
    final rawOriginClocks = snapshot['photoOriginClocks'];
    if (rawOriginClocks is Map) {
      for (final e in rawOriginClocks.entries) {
        final clock = tryParseHlc(e.value);
        if (clock != null) {
          incomingOriginClocks[e.key.toString().trim()] = clock;
        }
      }
    }

    final incomingFieldClocks = <String, Map<String, HlcTimestamp>>{};
    final rawFieldClocks = snapshot['photoFieldClocks'];
    if (rawFieldClocks is Map) {
      for (final e in rawFieldClocks.entries) {
        if (e.value is! Map) continue;
        final inner = <String, HlcTimestamp>{};
        for (final fe in (e.value as Map).entries) {
          final clock = tryParseHlc(fe.value);
          if (clock != null) {
            inner[fe.key.toString().trim()] = clock;
          }
        }
        incomingFieldClocks[e.key.toString().trim()] = inner;
      }
    }

    final incomingThumbBlobEpochs = <String, int>{};
    final rawThumbEpochs = snapshot['thumbBlobEpochs'];
    if (rawThumbEpochs is Map) {
      for (final e in rawThumbEpochs.entries) {
        final pid = e.key.toString().trim();
        final epoch = CoupleSyncMergeEngine._parseNonNegativeInt(e.value);
        if (pid.isNotEmpty && epoch > 0) {
          incomingThumbBlobEpochs[pid] = epoch;
        }
      }
    }

    final incomingOriginalBlobEpochs = <String, int>{};
    final rawOrigEpochs = snapshot['originalBlobEpochs'];
    if (rawOrigEpochs is Map) {
      for (final e in rawOrigEpochs.entries) {
        final pid = e.key.toString().trim();
        final epoch = CoupleSyncMergeEngine._parseNonNegativeInt(e.value);
        if (pid.isNotEmpty && epoch > 0) {
          incomingOriginalBlobEpochs[pid] = epoch;
        }
      }
    }

    final incomingInvalidatedThumbBlobHashes = <String, Set<String>>{};
    final rawInvalidThumb = snapshot['invalidatedThumbBlobHashes'];
    if (rawInvalidThumb is Map) {
      for (final e in rawInvalidThumb.entries) {
        final pid = e.key.toString().trim();
        if (pid.isEmpty) continue;
        final safe = <String>{
          for (final h in CoupleSyncMergeEngine._parseStringOrStringList(e.value))
            if (CoupleSyncMergeEngine._isSafeText(h, 'photo.invalidatedThumbBlobHash')) h,
        };
        if (safe.isNotEmpty) {
          incomingInvalidatedThumbBlobHashes[pid] = safe;
        }
      }
    }

    final incomingInvalidatedOriginalBlobHashes = <String, Set<String>>{};
    final rawInvalidOrig = snapshot['invalidatedOriginalBlobHashes'];
    if (rawInvalidOrig is Map) {
      for (final e in rawInvalidOrig.entries) {
        final pid = e.key.toString().trim();
        if (pid.isEmpty) continue;
        final safe = <String>{
          for (final h in CoupleSyncMergeEngine._parseStringOrStringList(e.value))
            if (CoupleSyncMergeEngine._isSafeText(h, 'photo.invalidatedOriginalBlobHash')) h,
        };
        if (safe.isNotEmpty) {
          incomingInvalidatedOriginalBlobHashes[pid] = safe;
        }
      }
    }

    final incomingToCanonicalPhotoId = <String, String>{};
    final acceptedIncomingPhotoIds = <String>{};
    final rejectedIncomingPhotoIds = <String>{};

    final rawPhotos = snapshot['photos'];
    if (rawPhotos is Map) {
      for (final e in rawPhotos.entries) {
        final rawKey = e.key.toString().trim();
        if (e.value is! Map) continue;
        SyncPhotoRecord incoming;
        try {
          incoming = SyncPhotoRecord.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        } catch (_) {
          if (rawKey.isNotEmpty) rejectedIncomingPhotoIds.add(rawKey);
          continue;
        }
        final incomingId = incoming.photoId.isNotEmpty ? incoming.photoId : rawKey;
        if (incomingId.isEmpty) continue;
        if (incoming.layer != SpaceIsolationLayer.shared ||
            !CoupleSyncMergeEngine._isSafePhotoRecord(incoming) ||
            (incoming.addedByMemberId.isNotEmpty &&
                !isAllowedMember(incoming.addedByMemberId)) ||
            rejectedAlbumIds.contains(incoming.albumId)) {
          rejectedIncomingPhotoIds.add(incomingId);
          continue;
        }
        final localAlbum = _albums[incoming.albumId];
        if (localAlbum != null &&
            (localAlbum.layer != SpaceIsolationLayer.shared ||
                localAlbum.isSealedSurprise)) {
          rejectedIncomingPhotoIds.add(incomingId);
          continue;
        }
        final remoteOriginClock = incomingOriginClocks[incomingId];
        if (remoteOriginClock != null && isClockRevoked(remoteOriginClock)) {
          rejectedIncomingPhotoIds.add(incomingId);
          continue;
        }

        // 规范化 canonicalId（沿用同册 sha256 字典序最小确定性法则）。
        var canonicalId = resolveCanonicalPhotoId(incomingId);
        final normalizedSha = incoming.sha256.trim().toLowerCase();
        if (normalizedSha.isNotEmpty && incoming.albumId.isNotEmpty) {
          final shaKey = CoupleSyncMergeEngine._shaKeyFor(incoming.albumId, normalizedSha);
          final existingBySha = _sha256ToCanonicalId[shaKey];
          if (existingBySha != null && existingBySha != canonicalId) {
            if (canonicalId.compareTo(existingBySha) < 0) {
              _relocateCanonicalPhotoId(
                oldId: existingBySha,
                newId: canonicalId,
              );
              _photoIdAliases[existingBySha] = canonicalId;
              didMutate = true;
            } else {
              _photoIdAliases[canonicalId] = existingBySha;
              canonicalId = existingBySha;
            }
          }
          _sha256ToCanonicalId[shaKey] = canonicalId;
        }

        incomingToCanonicalPhotoId[incomingId] = canonicalId;
        acceptedIncomingPhotoIds.add(incomingId);
        acceptedIncomingPhotoIds.add(canonicalId);

        final safeAliases = <String>{
          for (final a in incoming.aliasPhotoIds)
            if (a.trim().isNotEmpty &&
                a.trim() != canonicalId &&
                CoupleSyncMergeEngine._isSafeText(a.trim(), 'photo.alias'))
              a.trim(),
          if (incomingId != canonicalId) incomingId,
        };
        for (final alias in safeAliases) {
          if (alias != canonicalId && !_photoIdAliases.containsKey(alias)) {
            _photoIdAliases[alias] = canonicalId;
          }
          incomingToCanonicalPhotoId[alias] = canonicalId;
        }

        final existing = _photos[canonicalId];
        final prevOrigin = _photoOriginClocks[canonicalId];
        var originUpdated = false;
        var isEarlierOrigin = false;
        if (remoteOriginClock != null &&
            (prevOrigin == null || remoteOriginClock < prevOrigin)) {
          _photoOriginClocks[canonicalId] = remoteOriginClock;
          originUpdated = true;
          isEarlierOrigin = true;
        }

        final remoteFields = incomingFieldClocks[incomingId] ??
            const <String, HlcTimestamp>{};
        final localFields = _photoFieldClocks.putIfAbsent(
          canonicalId,
          () => <String, HlcTimestamp>{},
        );

        final incomingThumbEpoch = math.max(
          incomingThumbBlobEpochs[incomingId] ?? 0,
          rawKey != incomingId ? (incomingThumbBlobEpochs[rawKey] ?? 0) : 0,
        );
        final incomingOrigEpoch = math.max(
          incomingOriginalBlobEpochs[incomingId] ?? 0,
          rawKey != incomingId
              ? (incomingOriginalBlobEpochs[rawKey] ?? 0)
              : 0,
        );
        final incomingInvalidThumb = <String>{
          ...?incomingInvalidatedThumbBlobHashes[incomingId],
          if (rawKey != incomingId)
            ...?incomingInvalidatedThumbBlobHashes[rawKey],
        };
        final incomingInvalidOrig = <String>{
          ...?incomingInvalidatedOriginalBlobHashes[incomingId],
          if (rawKey != incomingId)
            ...?incomingInvalidatedOriginalBlobHashes[rawKey],
        };

        final prevThumbEpoch = _thumbBlobEpochs[canonicalId] ?? 0;
        final prevOrigEpoch = _originalBlobEpochs[canonicalId] ?? 0;
        final prevInvalidThumb =
            _invalidatedThumbBlobHashes[canonicalId] ?? const <String>{};
        final prevInvalidOrig =
            _invalidatedOriginalBlobHashes[canonicalId] ?? const <String>{};

        final mergedThumb = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
          existingHash: existing?.thumbBlobHash ?? '',
          existingEpoch: prevThumbEpoch,
          incomingHash: incoming.thumbBlobHash,
          incomingEpoch: incomingThumbEpoch,
          existingInvalidated: prevInvalidThumb,
          incomingInvalidated: incomingInvalidThumb,
        );
        final mergedOrig = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
          existingHash: existing?.originalBlobHash ?? '',
          existingEpoch: prevOrigEpoch,
          incomingHash: incoming.originalBlobHash,
          incomingEpoch: incomingOrigEpoch,
          existingInvalidated: prevInvalidOrig,
          incomingInvalidated: incomingInvalidOrig,
        );
        final blobMetaChanged =
            mergedThumb.epoch != prevThumbEpoch ||
            mergedOrig.epoch != prevOrigEpoch ||
            mergedThumb.invalidatedHashes.length != prevInvalidThumb.length ||
            !prevInvalidThumb.containsAll(mergedThumb.invalidatedHashes) ||
            mergedOrig.invalidatedHashes.length != prevInvalidOrig.length ||
            !prevInvalidOrig.containsAll(mergedOrig.invalidatedHashes);
        if (blobMetaChanged) {
          _storePhotoBlobMeta(
            canonicalId: canonicalId,
            thumbEpoch: mergedThumb.epoch,
            originalEpoch: mergedOrig.epoch,
            invalidatedThumb: mergedThumb.invalidatedHashes,
            invalidatedOriginal: mergedOrig.invalidatedHashes,
          );
        }

        if (existing == null) {
          // 新建记录：派生标志 (liked/hidden/isTrashed) 全部置默认，待下方时钟合入后统一重算。
          var created = SyncPhotoRecord(
            photoId: canonicalId,
            albumId: incoming.albumId,
            sha256: normalizedSha,
            caption: '',
            location: '',
            dateLabel: '',
            weatherTag: '',
            orderKey: 'V',
            takenAtMs: incoming.takenAtMs,
            createdAtMs: incoming.createdAtMs,
            addedByMemberId: incoming.addedByMemberId,
            layer: SpaceIsolationLayer.shared,
            thumbBlobHash: mergedThumb.hash,
            originalBlobHash: mergedOrig.hash,
            isMotionPhoto: incoming.isMotionPhoto,
            motionBlobHash: incoming.motionBlobHash,
            motionDurationMs: incoming.motionDurationMs,
            fileSizeBytes: incoming.fileSizeBytes,
            aliasPhotoIds: Set<String>.unmodifiable(safeAliases),
          );
          for (final field in <String>[
            'albumId',
            'caption',
            'location',
            'dateLabel',
            'timeLabel',
            'weatherTag',
            'orderKey',
            ...incoming.editFields.keys.where(remoteFields.containsKey),
          ]) {
            final rClock = remoteFields[field];
            if (rClock != null && isClockRevoked(rClock)) continue;
            final val = _readPhotoField(incoming, field);
            if (field == 'timeLabel' && val.isEmpty) continue;
            if (rClock != null) {
              localFields[field] = rClock;
            }
            if (val.isNotEmpty) {
              created = _writePhotoField(created, field, val, localFields);
            }
          }
          _photos[canonicalId] = created;
          didMutate = true;
          affectedPhotoIds.add(canonicalId);
          photosToRecompute.add(canonicalId);
          if (created.albumId.isNotEmpty) {
            affectedAlbumIds.add(created.albumId);
          }
        } else {
          final mergedAliases = <String>{
            ...existing.aliasPhotoIds,
            ...safeAliases,
          }..remove(canonicalId);
          final resolvedAddedBy =
              (isEarlierOrigin && incoming.addedByMemberId.isNotEmpty) ||
                  existing.addedByMemberId.isEmpty
              ? incoming.addedByMemberId
              : existing.addedByMemberId;

          var merged = existing.copyWith(
            sha256: CoupleSyncMergeEngine._minNonEmptyString(existing.sha256, normalizedSha),
            takenAtMs: existing.editFields.containsKey('captureDate') ? existing.takenAtMs : CoupleSyncMergeEngine._minNonZero(existing.takenAtMs, incoming.takenAtMs),
            createdAtMs: CoupleSyncMergeEngine._minNonZero(existing.createdAtMs, incoming.createdAtMs),
            addedByMemberId: resolvedAddedBy,
            layer: CoupleSyncMergeEngine._mergeLayer(existing.layer, SpaceIsolationLayer.shared),
            thumbBlobHash: mergedThumb.hash,
            originalBlobHash: mergedOrig.hash,
            isMotionPhoto: existing.isMotionPhoto || incoming.isMotionPhoto,
            motionBlobHash: CoupleSyncMergeEngine._minNonEmptyString(existing.motionBlobHash, incoming.motionBlobHash),
            motionDurationMs: existing.motionDurationMs > incoming.motionDurationMs ? existing.motionDurationMs : incoming.motionDurationMs,
            fileSizeBytes: incoming.fileSizeBytes > existing.fileSizeBytes
                ? incoming.fileSizeBytes
                : existing.fileSizeBytes,
            aliasPhotoIds: Set<String>.unmodifiable(mergedAliases),
          );

          final albumGuard = _albums[existing.albumId];
          final curatorBlocksStructure =
              albumGuard != null && !albumGuard.canMutateStructure(cleanSender);

          var fieldClockAdvanced = false;
          for (final field in <String>[
            'albumId',
            'caption',
            'location',
            'dateLabel',
            'timeLabel',
            'weatherTag',
            'orderKey',
            ...incoming.editFields.keys.where(remoteFields.containsKey),
          ]) {
            if (curatorBlocksStructure &&
                (field == 'orderKey' || field == 'albumId')) {
              continue;
            }
            final rClock = remoteFields[field];
            if (rClock != null && isClockRevoked(rClock)) continue;
            final lClock = localFields[field];
            final rVal = _readPhotoField(incoming, field);
            if (field == 'timeLabel' && rVal.isEmpty) continue;
            final lVal = _readPhotoField(merged, field);
            if (rClock != null) {
              if (lClock == null || rClock > lClock) {
                localFields[field] = rClock;
                merged = _writePhotoField(merged, field, rVal, localFields);
                fieldClockAdvanced = true;
              }
            } else if (lClock == null && lVal.isEmpty && rVal.isNotEmpty) {
              merged = _writePhotoField(merged, field, rVal, localFields);
            }
          }

          final recordChanged =
              originUpdated ||
              fieldClockAdvanced ||
              blobMetaChanged ||
              !CoupleSyncMergeEngine._photoRecordEquals(existing, merged);
          if (recordChanged) {
            _photos[canonicalId] = merged;
            didMutate = true;
            affectedPhotoIds.add(canonicalId);
            photosToRecompute.add(canonicalId);
            if (merged.albumId.isNotEmpty) {
              affectedAlbumIds.add(merged.albumId);
            }
          }
        }
      }
    }

    final rawAliases = snapshot['photoIdAliases'];
    if (rawAliases is Map) {
      for (final e in rawAliases.entries) {
        final alias = e.key.toString().trim();
        final target = e.value.toString().trim();
        if (alias.isEmpty ||
            target.isEmpty ||
            alias == target ||
            !CoupleSyncMergeEngine._isSafeText(alias, 'photoIdAlias.key') ||
            !CoupleSyncMergeEngine._isSafeText(target, 'photoIdAlias.value')) {
          continue;
        }
        final canonical =
            incomingToCanonicalPhotoId[target] ??
            resolveCanonicalPhotoId(target);
        if (!acceptedIncomingPhotoIds.contains(canonical) &&
            !_photos.containsKey(canonical)) {
          continue;
        }
        if (alias != canonical &&
            resolveCanonicalPhotoId(canonical) != alias &&
            _photoIdAliases[alias] != canonical) {
          _photoIdAliases[alias] = canonical;
          didMutate = true;
        }
      }
    }

    // ==================== 5. 合并软删除时钟与回收站墓碑 ====================
    final rawTrashClocks = snapshot['trashClocks'];
    if (rawTrashClocks is Map) {
      for (final e in rawTrashClocks.entries) {
        final rawPid = e.key.toString().trim();
        if (rawPid.isEmpty ||
            rejectedIncomingPhotoIds.contains(rawPid) ||
            !CoupleSyncMergeEngine._isSafeText(rawPid, 'trash.photoId') ||
            e.value is! Map) {
          continue;
        }
        _TrashClockSlot slot;
        try {
          slot = _TrashClockSlot.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
          slot.hlc = clampClock(slot.hlc);
        } catch (_) {
          continue;
        }
        if (!isAllowedMember(slot.actorMemberId) ||
            isClockRevoked(slot.hlc) ||
            !CoupleSyncMergeEngine._isSafeText(slot.reason, 'trash.reason')) {
          continue;
        }
        final canonicalId =
            incomingToCanonicalPhotoId[rawPid] ??
            resolveCanonicalPhotoId(rawPid);
        final localPhoto = _photos[canonicalId];
        if (localPhoto != null) {
          if (localPhoto.layer != SpaceIsolationLayer.shared) continue;
          final albumMeta = _albums[localPhoto.albumId];
          if (albumMeta != null) {
            if (albumMeta.layer != SpaceIsolationLayer.shared ||
                albumMeta.isSealedSurprise) {
              continue;
            }
            if (slot.isTrashed &&
                !albumMeta.canMutateStructure(slot.actorMemberId)) {
              continue;
            }
          }
        }
        final prev = _trashClocks[canonicalId];
        if (prev == null || slot.hlc > prev.hlc) {
          _trashClocks[canonicalId] = slot;
          didMutate = true;
          affectedPhotoIds.add(canonicalId);
          photosToRecompute.add(canonicalId);
        }
      }
    }

    final rawTrashBin = snapshot['trashBin'];
    if (rawTrashBin is Map) {
      for (final e in rawTrashBin.entries) {
        final rawPid = e.key.toString().trim();
        if (rawPid.isEmpty ||
            rejectedIncomingPhotoIds.contains(rawPid) ||
            !CoupleSyncMergeEngine._isSafeText(rawPid, 'trash.photoId') ||
            e.value is! Map) {
          continue;
        }
        SharedTrashEntry entry;
        try {
          entry = SharedTrashEntry.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        } catch (_) {
          continue;
        }
        if (!entry.isRestored) continue;
        if (entry.restoredByMemberId != null &&
            entry.restoredByMemberId!.isNotEmpty &&
            !isAllowedMember(entry.restoredByMemberId!)) {
          continue;
        }
        final canonicalId =
            incomingToCanonicalPhotoId[rawPid] ??
            resolveCanonicalPhotoId(rawPid);
        final trashSlot = _trashClocks[canonicalId];
        if (trashSlot != null && !trashSlot.isTrashed) {
          final localBin = _trashBin[canonicalId];
          if (localBin != null && !localBin.isRestored) {
            _trashBin[canonicalId] = localBin.copyWith(
              restoredAtMs: entry.restoredAtMs,
              restoredByMemberId: entry.restoredByMemberId,
            );
            didMutate = true;
          }
        }
      }
    }

    // ==================== 6. 合并双心点赞时钟（单成员归属槽位防篡改） ====================
    final rawHeartClocks = snapshot['heartClocks'];
    if (rawHeartClocks is Map) {
      for (final pe in rawHeartClocks.entries) {
        final rawPid = pe.key.toString().trim();
        if (rawPid.isEmpty ||
            rejectedIncomingPhotoIds.contains(rawPid) ||
            !CoupleSyncMergeEngine._isSafeText(rawPid, 'heart.photoId') ||
            pe.value is! Map) {
          continue;
        }
        final canonicalId =
            incomingToCanonicalPhotoId[rawPid] ??
            resolveCanonicalPhotoId(rawPid);
        final localPhoto = _photos[canonicalId];
        if (localPhoto != null) {
          if (localPhoto.layer != SpaceIsolationLayer.shared) continue;
          final albumMeta = _albums[localPhoto.albumId];
          if (albumMeta != null &&
              (albumMeta.layer != SpaceIsolationLayer.shared ||
                  albumMeta.isSealedSurprise)) {
            continue;
          }
        }
        for (final me in (pe.value as Map).entries) {
          final memberId = me.key.toString().trim();
          if (!isAllowedMember(memberId) || me.value is! Map) continue;
          _LwwBoolSlot slot;
          try {
            slot = _LwwBoolSlot.fromJson(
              Map<String, dynamic>.from(me.value as Map),
            );
            slot.hlc = clampClock(slot.hlc);
          } catch (_) {
            continue;
          }
          if (isClockRevoked(slot.hlc)) continue;
          final localMap = _heartClocks.putIfAbsent(
            canonicalId,
            () => <String, _LwwBoolSlot>{},
          );
          final localSlot = localMap[memberId];
          // 单成员归属槽位防篡改：来自伴侣时，归属 myMemberId 的槽位仅在本地完全缺失时允许冷启回填。
          if (!isFromSelf && cleanMy.isNotEmpty && memberId == cleanMy) {
            if (localSlot != null) continue;
            localMap[memberId] = slot;
            didMutate = true;
            affectedHeartPhotoIds.add(canonicalId);
            affectedPhotoIds.add(canonicalId);
            photosToRecompute.add(canonicalId);
            continue;
          }
          if (localSlot == null || slot.hlc > localSlot.hlc) {
            localMap[memberId] = slot;
            didMutate = true;
            affectedHeartPhotoIds.add(canonicalId);
            affectedPhotoIds.add(canonicalId);
            photosToRecompute.add(canonicalId);
          }
        }
      }
    }

    // ==================== 7. 合并仅我隐藏时钟（仅同成员设备允许） ====================
    if (isFromSelf && cleanMy.isNotEmpty) {
      final rawHideClocks = snapshot['hideClocks'];
      if (rawHideClocks is Map) {
        for (final pe in rawHideClocks.entries) {
          final rawPid = pe.key.toString().trim();
          if (rawPid.isEmpty ||
              rejectedIncomingPhotoIds.contains(rawPid) ||
              !CoupleSyncMergeEngine._isSafeText(rawPid, 'hide.photoId') ||
              pe.value is! Map) {
            continue;
          }
          final canonicalId =
              incomingToCanonicalPhotoId[rawPid] ??
              resolveCanonicalPhotoId(rawPid);
          final rawMySlot = (pe.value as Map)[cleanMy];
          if (rawMySlot is! Map) continue;
          _LwwBoolSlot slot;
          try {
            slot = _LwwBoolSlot.fromJson(Map<String, dynamic>.from(rawMySlot));
            slot.hlc = clampClock(slot.hlc);
          } catch (_) {
            continue;
          }
          if (isClockRevoked(slot.hlc)) continue;
          final localMap = _hideClocks.putIfAbsent(
            canonicalId,
            () => <String, _LwwBoolSlot>{},
          );
          final localSlot = localMap[cleanMy];
          if (localSlot == null || slot.hlc > localSlot.hlc) {
            localMap[cleanMy] = slot;
            didMutate = true;
            affectedPhotoIds.add(canonicalId);
            photosToRecompute.add(canonicalId);
          }
        }
      }
    }

    // ==================== 8. 统一重跑受影响照片的派生状态（含策展人锁 + 挚爱锁 + 回收站） ====================
    if (affectedAlbumIds.isNotEmpty) {
      for (final entry in _photos.entries) {
        if (affectedAlbumIds.contains(entry.value.albumId)) {
          photosToRecompute.add(entry.key);
        }
      }
    }
    for (final pid in photosToRecompute) {
      final before = _photos[pid];
      if (before == null) continue;
      _recomputePhotoDerivedFlags(pid);
      final after = _photos[pid];
      if (after != null && !CoupleSyncMergeEngine._photoRecordEquals(before, after)) {
        didMutate = true;
        affectedPhotoIds.add(pid);
      }
    }

    final ctx = _FilteredSnapshotMergeCtx(
      senderMemberId: senderMemberId,
      cleanMy: cleanMy,
      isFromSelf: isFromSelf,
      clampIncomingHlc: clampIncomingHlc,
      isAllowedMember: isAllowedMember,
      isRevokedDev: isRevokedDev,
      isClockRevoked: isClockRevoked,
      clampClock: clampClock,
      tryParseHlc: tryParseHlc,
      rejectedAlbumIds: rejectedAlbumIds,
      incomingToCanonicalPhotoId: incomingToCanonicalPhotoId,
      rejectedIncomingPhotoIds: rejectedIncomingPhotoIds,
      affectedPhotoIds: affectedPhotoIds,
      affectedDiaryIds: affectedDiaryIds,
      affectedBucketIds: affectedBucketIds,
      affectedCapsuleIds: affectedCapsuleIds,
      didMutate: didMutate,
      anniversariesUpdated: anniversariesUpdated,
      spaceMetaUpdated: spaceMetaUpdated,
    );
    _mergeFilteredSnapshotSecondary(snapshot, ctx);
    didMutate = ctx.didMutate;
    anniversariesUpdated = ctx.anniversariesUpdated;
    spaceMetaUpdated = ctx.spaceMetaUpdated;

    if (didMutate) {
      _markStateMutated();
    }

    return FilteredSnapshotMergeResult(
      didMutate: didMutate,
      affectedAlbumIds: Set<String>.unmodifiable(affectedAlbumIds),
      affectedPhotoIds: Set<String>.unmodifiable(affectedPhotoIds),
      affectedDiaryIds: Set<String>.unmodifiable(affectedDiaryIds),
      affectedHeartPhotoIds: Set<String>.unmodifiable(affectedHeartPhotoIds),
      affectedBucketIds: Set<String>.unmodifiable(affectedBucketIds),
      affectedCapsuleIds: Set<String>.unmodifiable(affectedCapsuleIds),
      anniversariesUpdated: anniversariesUpdated,
      spaceMetaUpdated: spaceMetaUpdated,
      revokedDeviceIdsAdded: Set<String>.unmodifiable(revokedDeviceIdsAdded),
    );
  }
}
