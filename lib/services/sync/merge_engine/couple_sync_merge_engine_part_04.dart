part of '../couple_sync_merge_engine.dart';

extension CoupleSyncMergeEnginePart04 on CoupleSyncMergeEngine {

  /// 导入由 [exportSnapshot] 生成的状态快照。
  void importSnapshot(Map<String, Object?> snapshot) {
    _albums.clear();
    _albumClocks.clear();
    _albumRevealClocks.clear();
    _photos.clear();
    _photoOriginClocks.clear();
    _sha256ToCanonicalId.clear();
    _photoIdAliases.clear();
    _invalidatedThumbBlobHashes.clear();
    _invalidatedOriginalBlobHashes.clear();
    _thumbBlobEpochs.clear();
    _originalBlobEpochs.clear();
    _photoFieldClocks.clear();
    _photoFieldUndo.clear();
    _heartClocks.clear();
    _hideClocks.clear();
    _trashClocks.clear();
    _trashBin.clear();
    _diaryById.clear();
    _pendingDiaryReceipts.clear();
    _diaryLayers.clear();
    _diaryHighlightClocks.clear();
    _diaryHighlightMemberSlots.clear();
    _pendingDiaryHighlights.clear();
    _pinNotes.clear();
    _pinNoteClocks.clear();
    _coTriageSessions.clear();
    _coTriageVoteClocks.clear();
    _bucketRecords.clear();
    _bucketNoteClocks.clear();
    _capsules.clear();
    _preservedUnknownOps.clear();
    _memberDevices.clear();
    _memberDeviceClocks.clear();
    _revokedDeviceClocks.clear();
    _seededMemberDeviceIds.clear();
    _recordedUnbindNotice = null;
    _unbindClock = null;
    _spaceMetaClock = null;
    _spaceMetaFieldClocks.clear();
    _memberDisplayNames.clear();
    _anniversariesSnapshot = const <Map<String, Object?>>[];
    _primaryAnniversaryDateSnapshot = null;
    _markStateMutated();

    final rawAlbums = snapshot['albums'];
    if (rawAlbums is Map) {
      for (final e in rawAlbums.entries) {
        if (e.value is Map) {
          _albums[e.key.toString()] = SharedAlbumMeta.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawAlbumClocks = snapshot['albumClocks'];
    if (rawAlbumClocks is Map) {
      for (final e in rawAlbumClocks.entries) {
        _albumClocks[e.key.toString()] = HlcTimestamp.fromJson(e.value);
      }
    }

    final rawRevealClocks = snapshot['albumRevealClocks'];
    if (rawRevealClocks is Map) {
      for (final e in rawRevealClocks.entries) {
        _albumRevealClocks[e.key.toString()] = HlcTimestamp.fromJson(e.value);
      }
    }

    final rawPhotos = snapshot['photos'];
    if (rawPhotos is Map) {
      for (final e in rawPhotos.entries) {
        if (e.value is Map) {
          final p = SyncPhotoRecord.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
          _photos[p.photoId] = p;
          if (p.sha256.isNotEmpty) {
            _sha256ToCanonicalId[CoupleSyncMergeEngine._shaKeyFor(p.albumId, p.sha256)] = p.photoId;
          }
          for (final alias in p.aliasPhotoIds) {
            if (alias != p.photoId) {
              _photoIdAliases[alias] = p.photoId;
            }
          }
        }
      }
    }

    final rawAliases = snapshot['photoIdAliases'];
    if (rawAliases is Map) {
      for (final e in rawAliases.entries) {
        _photoIdAliases[e.key.toString()] = e.value.toString();
      }
    }

    final rawOriginClocks = snapshot['photoOriginClocks'];
    if (rawOriginClocks is Map) {
      for (final e in rawOriginClocks.entries) {
        _photoOriginClocks[e.key.toString()] = HlcTimestamp.fromJson(e.value);
      }
    }

    final rawFieldClocks = snapshot['photoFieldClocks'];
    if (rawFieldClocks is Map) {
      for (final e in rawFieldClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final fe in (e.value as Map).entries) {
            inner[fe.key.toString()] = HlcTimestamp.fromJson(fe.value);
          }
          _photoFieldClocks[e.key.toString()] = inner;
        }
      }
    }

    final rawThumbEpochs = snapshot['thumbBlobEpochs'];
    if (rawThumbEpochs is Map) {
      for (final e in rawThumbEpochs.entries) {
        final pid = e.key.toString().trim();
        final epoch = CoupleSyncMergeEngine._parseNonNegativeInt(e.value);
        if (pid.isNotEmpty && epoch > 0) {
          _thumbBlobEpochs[pid] = epoch;
        }
      }
    }

    final rawOrigEpochs = snapshot['originalBlobEpochs'];
    if (rawOrigEpochs is Map) {
      for (final e in rawOrigEpochs.entries) {
        final pid = e.key.toString().trim();
        final epoch = CoupleSyncMergeEngine._parseNonNegativeInt(e.value);
        if (pid.isNotEmpty && epoch > 0) {
          _originalBlobEpochs[pid] = epoch;
        }
      }
    }

    final rawInvalidThumb = snapshot['invalidatedThumbBlobHashes'];
    if (rawInvalidThumb is Map) {
      for (final e in rawInvalidThumb.entries) {
        final pid = e.key.toString().trim();
        final hashes = CoupleSyncMergeEngine._parseStringOrStringList(e.value);
        if (pid.isNotEmpty && hashes.isNotEmpty) {
          _invalidatedThumbBlobHashes[pid] = hashes;
        }
      }
    }

    final rawInvalidOrig = snapshot['invalidatedOriginalBlobHashes'];
    if (rawInvalidOrig is Map) {
      for (final e in rawInvalidOrig.entries) {
        final pid = e.key.toString().trim();
        final hashes = CoupleSyncMergeEngine._parseStringOrStringList(e.value);
        if (pid.isNotEmpty && hashes.isNotEmpty) {
          _invalidatedOriginalBlobHashes[pid] = hashes;
        }
      }
    }

    final rawFieldUndo = snapshot['photoFieldUndo'];
    if (rawFieldUndo is Map) {
      for (final e in rawFieldUndo.entries) {
        if (e.value is Map) {
          final inner = <String, FieldUndoSnapshot>{};
          for (final ue in (e.value as Map).entries) {
            if (ue.value is Map) {
              inner[ue.key.toString()] = FieldUndoSnapshot.fromJson(
                Map<String, dynamic>.from(ue.value as Map),
              );
            }
          }
          _photoFieldUndo[e.key.toString()] = inner;
        }
      }
    }

    CoupleSyncMergeEngine._importBoolSlotMap(snapshot['heartClocks'], _heartClocks);
    CoupleSyncMergeEngine._importBoolSlotMap(snapshot['hideClocks'], _hideClocks);

    final rawTrashClocks = snapshot['trashClocks'];
    if (rawTrashClocks is Map) {
      for (final e in rawTrashClocks.entries) {
        if (e.value is Map) {
          _trashClocks[e.key.toString()] = _TrashClockSlot.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawTrash = snapshot['trashBin'];
    if (rawTrash is Map) {
      for (final e in rawTrash.entries) {
        if (e.value is Map) {
          _trashBin[e.key.toString()] = SharedTrashEntry.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawDiary = snapshot['diaryById'];
    if (rawDiary is Map) {
      for (final e in rawDiary.entries) {
        if (e.value is Map) {
          _diaryById[e.key.toString()] = ExchangeDiaryEntry.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawPendingReceipts = snapshot['pendingDiaryReceipts'];
    if (rawPendingReceipts is Map) {
      for (final e in rawPendingReceipts.entries) {
        if (e.value is Map) {
          _pendingDiaryReceipts[e.key.toString()] =
              _PendingDiaryReceipts.fromJson(
                Map<String, dynamic>.from(e.value as Map),
              );
        }
      }
    }

    final rawDiaryLayers = snapshot['diaryLayers'];
    if (rawDiaryLayers is Map) {
      for (final e in rawDiaryLayers.entries) {
        final rawLayer = e.value;
        if (rawLayer is String) {
          _diaryLayers[e.key.toString()] = SpaceIsolationLayer.fromStorage(
            rawLayer,
          );
        }
      }
    }

    final rawDiaryHighlightClocks = snapshot['diaryHighlightClocks'];
    if (rawDiaryHighlightClocks is Map) {
      for (final e in rawDiaryHighlightClocks.entries) {
        try {
          _diaryHighlightClocks[e.key.toString()] = HlcTimestamp.fromJson(
            e.value,
          );
        } catch (_) {}
      }
    }

    final rawMemberSlots = snapshot['diaryHighlightMemberSlots'];
    if (rawMemberSlots is Map) {
      for (final e in rawMemberSlots.entries) {
        if (e.value is Map) {
          final inner = <String, _DiaryMemberHighlightSlot>{};
          for (final me in (e.value as Map).entries) {
            final slot = _DiaryMemberHighlightSlot.tryFromJson(
              me.value,
              fallbackMemberId: me.key.toString(),
            );
            if (slot != null) {
              inner[me.key.toString()] = slot;
            }
          }
          if (inner.isNotEmpty) {
            _diaryHighlightMemberSlots[e.key.toString()] = inner;
          }
        }
      }
    }

    final rawPendingHighlights = snapshot['pendingDiaryHighlights'];
    if (rawPendingHighlights is Map) {
      for (final e in rawPendingHighlights.entries) {
        if (_pendingDiaryHighlights.length >= CoupleSyncMergeEngine.maxPendingDiaryHighlightEntries) {
          break;
        }
        final slot = _PendingDiaryHighlightSlot.tryFromJson(e.value);
        if (slot != null) {
          _pendingDiaryHighlights[e.key.toString()] = slot;
        }
      }
    }

    final rawPins = snapshot['pinNotes'];
    if (rawPins is Map) {
      for (final e in rawPins.entries) {
        if (e.value is Map) {
          _pinNotes[e.key.toString()] = PhotoPinNote.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawPinClocks = snapshot['pinNoteClocks'];
    if (rawPinClocks is Map) {
      for (final e in rawPinClocks.entries) {
        _pinNoteClocks[e.key.toString()] = HlcTimestamp.fromJson(e.value);
      }
    }

    final rawTriage = snapshot['coTriageSessions'];
    if (rawTriage is Map) {
      for (final e in rawTriage.entries) {
        if (e.value is Map) {
          _coTriageSessions[e.key.toString()] = CoTriageSession.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawTriageClocks = snapshot['coTriageVoteClocks'];
    if (rawTriageClocks is Map) {
      for (final e in rawTriageClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final ve in (e.value as Map).entries) {
            inner[ve.key.toString()] = HlcTimestamp.fromJson(ve.value);
          }
          _coTriageVoteClocks[e.key.toString()] = inner;
        }
      }
    }

    final rawBuckets = snapshot['bucketRecords'];
    if (rawBuckets is Map) {
      for (final e in rawBuckets.entries) {
        if (e.value is Map) {
          _bucketRecords[e.key.toString()] =
              BucketDualPerspectiveRecord.fromJson(
                Map<String, dynamic>.from(e.value as Map),
              );
        }
      }
    }

    final rawBucketClocks = snapshot['bucketNoteClocks'];
    if (rawBucketClocks is Map) {
      for (final e in rawBucketClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final be in (e.value as Map).entries) {
            inner[be.key.toString()] = HlcTimestamp.fromJson(be.value);
          }
          _bucketNoteClocks[e.key.toString()] = inner;
        }
      }
    }

    final rawCapsules = snapshot['capsules'];
    if (rawCapsules is Map) {
      for (final e in rawCapsules.entries) {
        if (e.value is Map) {
          _capsules[e.key.toString()] = RemoteTimeCapsuleNotice.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawUnbind = snapshot['recordedUnbindNotice'];
    if (rawUnbind is Map) {
      _recordedUnbindNotice = PartnerUnboundNotice.fromJson(
        Map<String, dynamic>.from(rawUnbind),
      );
    }
    if (snapshot['unbindClock'] != null) {
      _unbindClock = HlcTimestamp.fromJson(snapshot['unbindClock']);
    }
    if (snapshot['spaceMetaClock'] != null) {
      _spaceMetaClock = HlcTimestamp.fromJson(snapshot['spaceMetaClock']);
    }
    final rawSpaceMetaFieldClocks = snapshot['spaceMetaFieldClocks'];
    if (rawSpaceMetaFieldClocks is Map) {
      for (final e in rawSpaceMetaFieldClocks.entries) {
        if (e.value != null) {
          _spaceMetaFieldClocks[e.key.toString()] = HlcTimestamp.fromJson(
            e.value,
          );
        }
      }
    }
    final rawMemberDisplayNames = snapshot['memberDisplayNames'];
    if (rawMemberDisplayNames is Map) {
      for (final e in rawMemberDisplayNames.entries) {
        final memberId = e.key.toString().trim();
        final name = e.value?.toString().trim() ?? '';
        if (memberId.isNotEmpty && name.isNotEmpty) {
          _memberDisplayNames[memberId] = name;
        }
      }
    }
    final parsedAnniversaries = CoupleSyncMergeEngine._normalizeAnniversariesList(
      snapshot['anniversariesSnapshot'],
    );
    if (parsedAnniversaries != null) {
      _anniversariesSnapshot = parsedAnniversaries;
    }
    final rawPrimaryAnniv = snapshot['primaryAnniversaryDateSnapshot'];
    if (rawPrimaryAnniv is String) {
      _primaryAnniversaryDateSnapshot = rawPrimaryAnniv.trim();
    }
    final rawUnknownOps = snapshot['preservedUnknownOps'];
    if (rawUnknownOps is Map) {
      for (final e in rawUnknownOps.entries) {
        if (e.value is Map) {
          _preservedUnknownOps[e.key.toString()] = SyncOp.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }
    final rawMemberDevices = snapshot['memberDevices'];
    if (rawMemberDevices is Map) {
      for (final e in rawMemberDevices.entries) {
        if (e.value is Map) {
          final inner = <String, SyncDevice>{};
          for (final de in (e.value as Map).entries) {
            if (de.value is Map &&
                inner.length < CoupleMember.maxDevicesPerMember) {
              inner[de.key.toString()] = SyncDevice.fromJson(
                Map<String, dynamic>.from(de.value as Map),
              );
            }
          }
          if (inner.isNotEmpty) {
            _memberDevices[e.key.toString()] = inner;
          }
        }
      }
    }
    final rawMemberDevClocks = snapshot['memberDeviceClocks'];
    if (rawMemberDevClocks is Map) {
      for (final e in rawMemberDevClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final de in (e.value as Map).entries) {
            inner[de.key.toString()] = HlcTimestamp.fromJson(de.value);
          }
          _memberDeviceClocks[e.key.toString()] = inner;
        }
      }
    }
    final rawRevokedDevClocks = snapshot['revokedDeviceClocks'];
    if (rawRevokedDevClocks is Map) {
      for (final e in rawRevokedDevClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final de in (e.value as Map).entries) {
            inner[de.key.toString()] = HlcTimestamp.fromJson(de.value);
          }
          _revokedDeviceClocks[e.key.toString()] = inner;
        }
      }
    }
  }

  MergeApplyResult _dispatchOp(SyncOp op) {
    return switch (op.type) {
      SyncOpType.spaceUnbind => _applySpaceUnbind(op),
      SyncOpType.albumMetaUpdate => _applyAlbumMetaUpdate(op),
      SyncOpType.albumSurpriseReveal => _applyAlbumSurpriseReveal(op),
      SyncOpType.photoUpsert => _applyPhotoUpsert(op),
      SyncOpType.photoFieldUpdate => _applyPhotoFieldUpdate(op),
      SyncOpType.photoReorder => _applyPhotoReorder(op),
      SyncOpType.photoSoftTrash => _applyPhotoSoftTrash(op),
      SyncOpType.photoRestore => _applyPhotoRestore(op),
      SyncOpType.photoHideForMe => _applyPhotoHideForMe(op),
      SyncOpType.dualHeartToggle => _applyDualHeartToggle(op),
      SyncOpType.diaryAppend => _applyDiaryAppend(op),
      SyncOpType.diaryReceiptAck => _applyDiaryReceiptAck(op),
      SyncOpType.diaryHighlightUpdate => _applyDiaryHighlightUpdate(op),
      SyncOpType.pinNoteUpsert => _applyPinNoteUpsert(op),
      SyncOpType.pinNoteDelete => _applyPinNoteDelete(op),
      SyncOpType.coTriageSessionCreate => _applyCoTriageCreate(op),
      SyncOpType.coTriageVote => _applyCoTriageVote(op),
      SyncOpType.coTriageClose => _applyCoTriageClose(op),
      SyncOpType.bucketPerspectiveUpsert => _applyBucketPerspectiveUpsert(op),
      SyncOpType.capsuleDeliver => _applyCapsuleDeliver(op),
      SyncOpType.capsuleOpen => _applyCapsuleOpen(op),
      SyncOpType.deviceAnnounce => _applyDeviceAnnounce(op),
      SyncOpType.deviceRevoke => _applyDeviceRevoke(op),
      SyncOpType.spaceMetaUpdate => _applySpaceMetaUpdate(op),
      SyncOpType.coViewUpdate ||
      SyncOpType.coViewRipple ||
      SyncOpType.checkpointCompacted => MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.applied,
        canonicalEntityId: op.entityId,
      ),
      SyncOpType.unknown => _preserveUnknownOp(op),
    };
  }

  MergeApplyResult _applySpaceMetaUpdate(SyncOp op) {
    final field = (op.payload['field'] as String?)?.trim() ?? '';
    if (field.isNotEmpty) {
      final memberScope = field == 'memberDisplayName'
          ? op.authorMemberId.trim()
          : '';
      final clockKey = memberScope.isNotEmpty
          ? '$field:$memberScope'
          : 'field:$field';
      final prevClock = _spaceMetaFieldClocks[clockKey];
      if (prevClock != null && op.hlc <= prevClock) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.staleIgnored,
          canonicalEntityId: op.entityId,
        );
      }
      _spaceMetaFieldClocks[clockKey] = op.hlc;
      if (field == 'memberDisplayName' && memberScope.isNotEmpty) {
        final incomingName =
            (op.payload['memberDisplayName'] as String?)?.trim() ?? '';
        if (incomingName.isNotEmpty) {
          _memberDisplayNames[memberScope] = incomingName;
        }
      }
      _captureAnniversariesFromPayload(op.payload);
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.applied,
        canonicalEntityId: op.entityId,
      );
    }
    if (_spaceMetaClock != null && op.hlc <= _spaceMetaClock!) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: op.entityId,
      );
    }
    _spaceMetaClock = op.hlc;
    _captureAnniversariesFromPayload(op.payload);
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: op.entityId,
    );
  }

  void _captureAnniversariesFromPayload(Map<String, Object?> payload) {
    if (payload.containsKey('anniversaries')) {
      final normalized = CoupleSyncMergeEngine._normalizeAnniversariesList(payload['anniversaries']);
      if (normalized != null) {
        _anniversariesSnapshot = normalized;
      }
    }
    if (payload.containsKey('primaryAnniversaryDate')) {
      final rawPrimary = payload['primaryAnniversaryDate'];
      if (rawPrimary is String) {
        _primaryAnniversaryDateSnapshot = rawPrimary.trim();
      } else if (rawPrimary == null) {
        _primaryAnniversaryDateSnapshot = null;
      }
    }
  }

  MergeApplyResult _preserveUnknownOp(SyncOp op) {
    _preservedUnknownOps[op.opId] = op;
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.unknownOpPreserved,
      canonicalEntityId: op.entityId,
    );
  }

  /// 应用不可伪造的空间解绑操作：仅记录解绑通知元数据，绝不删除任何本地照片/日记/批注/百事志副本。
  MergeApplyResult _applySpaceUnbind(SyncOp op) {
    if (_unbindClock != null && op.hlc <= _unbindClock!) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: op.spaceId,
      );
    }
    final initiatorId =
        (op.payload['initiatorMemberId'] as String?)?.trim().isNotEmpty == true
        ? (op.payload['initiatorMemberId'] as String).trim()
        : op.authorMemberId;
    final initiatorName =
        (op.payload['initiatorDisplayName'] as String?)?.trim().isNotEmpty ==
            true
        ? (op.payload['initiatorDisplayName'] as String).trim()
        : 'Ta';
    final spaceTitle = (op.payload['spaceTitle'] as String?)?.trim() ?? '';
    final unboundAtMs =
        (op.payload['unboundAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final keepCopy = (op.payload['keepCompleteLocalCopy'] as bool?) ?? true;
    final reason = (op.payload['reason'] as String?) ?? '';

    _unbindClock = op.hlc;
    _recordedUnbindNotice = PartnerUnboundNotice(
      spaceId: op.spaceId,
      spaceTitle: spaceTitle,
      initiatorMemberId: initiatorId,
      initiatorDisplayName: initiatorName,
      unboundAtMs: unboundAtMs,
      viaOfflineTombstone: false,
      acknowledged: false,
      keepCompleteLocalCopy: keepCopy,
      reason: reason,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: op.spaceId,
    );
  }

  MergeApplyResult _applyAlbumMetaUpdate(SyncOp op) {
    final albumId = op.entityId;
    final existing = _albums[albumId];
    // 策展人守护全字段强制保护：非策展人严禁通过省略 title 来改写 collabMode/curatorMemberId/layer 等任何元数据。
    if (existing != null &&
        existing.collabMode == AlbumCollabMode.curatorGuarded &&
        !existing.canMutateStructure(op.authorMemberId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedByCuratorGuard,
        canonicalEntityId: albumId,
        deleteGuardDecision: DeleteGuardDecision.blockedByCuratorGuard,
        message: '该相册处于策展人守护模式，仅策展人可修改标题与协作规则',
      );
    }

    final lastClock = _albumClocks[albumId];
    if (lastClock != null && op.hlc <= lastClock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: albumId,
      );
    }

    final mode = op.payload['collabMode'] != null
        ? AlbumCollabMode.fromStorage(op.payload['collabMode']?.toString())
        : (existing?.collabMode ?? AlbumCollabMode.equal);

    final layer = op.payload['layer'] != null
        ? SpaceIsolationLayer.fromStorage(op.payload['layer']?.toString())
        : (existing?.layer ?? op.layer);

    final alreadyRevealed = _albumRevealClocks.containsKey(albumId);
    final nextRevealed = alreadyRevealed
        ? true
        : (op.payload['isSurpriseRevealed'] as bool?) ??
              (existing?.isSurpriseRevealed ??
                  (mode != AlbumCollabMode.surpriseBox &&
                      layer != SpaceIsolationLayer.surpriseDraft));

    _albums[albumId] = SharedAlbumMeta(
      albumId: albumId,
      title: (op.payload['title'] as String?) ?? existing?.title ?? '',
      layer: alreadyRevealed ? SpaceIsolationLayer.shared : layer,
      // R1-S-15：已揭晓的惊喜盲盒相册锁定协作模式，严禁被后续重放草稿 albumMetaUpdate 倒退覆写回 surpriseBox。
      collabMode: (alreadyRevealed && mode == AlbumCollabMode.surpriseBox)
          ? AlbumCollabMode.equal
          : mode,
      curatorMemberId:
          (op.payload['curatorMemberId'] as String?) ??
          existing?.curatorMemberId ??
          op.authorMemberId,
      isSurpriseRevealed: nextRevealed,
      surpriseRevealAtMs:
          existing?.surpriseRevealAtMs ??
          (op.payload['surpriseRevealAtMs'] as num?)?.toInt(),
      surpriseTeaserTitle:
          (op.payload['surpriseTeaserTitle'] as String?) ??
          existing?.surpriseTeaserTitle ??
          '',
      updatedAtMs: op.hlc.physicalMs,
    );
    _albumClocks[albumId] = op.hlc;

    // 重算归属该相册的全部照片派生状态（确保乱序到达的策展人守护锁立即拦截先到软删）。
    final affectedIds = <String>[
      for (final entry in _photos.entries)
        if (entry.value.albumId == albumId) entry.key,
    ];
    for (final photoId in affectedIds) {
      _recomputePhotoDerivedFlags(photoId);
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: albumId,
    );
  }

  MergeApplyResult _applyAlbumSurpriseReveal(SyncOp op) {
    final albumId = op.entityId;
    final existing = _albums[albumId];
    final prevReveal = _albumRevealClocks[albumId];
    final revealAtMs = (op.payload['revealedAtMs'] as num?)?.toInt() ??
        op.hlc.physicalMs;

    if (prevReveal == null || op.hlc > prevReveal) {
      _albumRevealClocks[albumId] = op.hlc;
    }

    _albums[albumId] = SharedAlbumMeta(
      albumId: albumId,
      title: (op.payload['title'] as String?) ?? existing?.title ?? '',
      layer: SpaceIsolationLayer.shared,
      collabMode: AlbumCollabMode.equal,
      curatorMemberId: existing?.curatorMemberId ?? op.authorMemberId,
      isSurpriseRevealed: true,
      surpriseRevealAtMs: existing?.surpriseRevealAtMs == null
          ? revealAtMs
          : (revealAtMs < existing!.surpriseRevealAtMs!
                ? revealAtMs
                : existing.surpriseRevealAtMs),
      surpriseTeaserTitle: existing?.surpriseTeaserTitle ?? '',
      updatedAtMs: op.hlc.physicalMs,
    );

    // 将该相册下原本处于 surpriseDraft 的照片同步升格为 shared 共管。
    for (final entry in _photos.entries.toList()) {
      if (entry.value.albumId == albumId &&
          entry.value.layer == SpaceIsolationLayer.surpriseDraft) {
        _photos[entry.key] = entry.value.copyWith(
          layer: SpaceIsolationLayer.shared,
        );
      }
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: albumId,
    );
  }

  MergeApplyResult _applyPhotoUpsert(SyncOp op) {
    final incomingId = op.entityId.trim();
    final albumId = (op.payload['albumId'] as String?)?.trim() ?? '';
    final sha256 = (op.payload['sha256'] as String?)?.trim().toLowerCase() ?? '';

    var canonicalId = resolveCanonicalPhotoId(incomingId);

    // 编年合册 sha256 同相册确定性去重：按 `(albumId, sha256)` 复合键定位，
    // 避免同一照片合法存在于两本不同共享相册时被跨册误并消失，同时同册内恒选字典序更小 ID 满足交换律。
    if (sha256.isNotEmpty) {
      final shaKey = CoupleSyncMergeEngine._shaKeyFor(albumId, sha256);
      final existingBySha = _sha256ToCanonicalId[shaKey];
      if (existingBySha != null && existingBySha != canonicalId) {
        if (canonicalId.compareTo(existingBySha) < 0) {
          _relocateCanonicalPhotoId(
            oldId: existingBySha,
            newId: canonicalId,
          );
          _photoIdAliases[existingBySha] = canonicalId;
        } else {
          _photoIdAliases[canonicalId] = existingBySha;
          canonicalId = existingBySha;
        }
      }
      _sha256ToCanonicalId[shaKey] = canonicalId;
    }

    final existing = _photos[canonicalId];
    final incomingTaken = (op.payload['takenAtMs'] as num?)?.toInt() ?? 0;
    final incomingCreated = (op.payload['createdAtMs'] as num?)?.toInt() ??
        op.hlc.physicalMs;
    final live = op.payload['isMotionPhoto'] == true;
    final track = SyncPhotoRecord.validMotionHash(op.payload['motionBlobHash']);
    final duration = op.payload['motionDurationMs'];
    final liveMs = duration is int && duration > 0 ? duration : 0;
    final incomingSize = (op.payload['fileSizeBytes'] as num?)?.toInt() ?? 0;
    final incomingThumb = (op.payload['thumbBlobHash'] as String?)?.trim() ?? '';
    final incomingOrig =
        (op.payload['originalBlobHash'] as String?)?.trim() ?? '';
    final incomingThumbEpoch = CoupleSyncMergeEngine._parseNonNegativeInt(
      op.payload['thumbBlobEpoch'],
    );
    final incomingOrigEpoch = CoupleSyncMergeEngine._parseNonNegativeInt(
      op.payload['originalBlobEpoch'],
    );
    final incomingInvalidThumb = CoupleSyncMergeEngine._parseStringOrStringList(
      op.payload['replacesThumbBlobHash'],
    );
    final incomingInvalidOrig = CoupleSyncMergeEngine._parseStringOrStringList(
      op.payload['replacesOriginalBlobHash'],
    );

    final mergedThumb = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
      existingHash: existing?.thumbBlobHash ?? '',
      existingEpoch: _thumbBlobEpochs[canonicalId] ?? 0,
      incomingHash: incomingThumb,
      incomingEpoch: incomingThumbEpoch,
      existingInvalidated:
          _invalidatedThumbBlobHashes[canonicalId] ?? const <String>{},
      incomingInvalidated: incomingInvalidThumb,
    );
    final mergedOrig = CoupleSyncMergeEngine.mergePhotoBlobHashReference(
      existingHash: existing?.originalBlobHash ?? '',
      existingEpoch: _originalBlobEpochs[canonicalId] ?? 0,
      incomingHash: incomingOrig,
      incomingEpoch: incomingOrigEpoch,
      existingInvalidated:
          _invalidatedOriginalBlobHashes[canonicalId] ?? const <String>{},
      incomingInvalidated: incomingInvalidOrig,
    );
    _storePhotoBlobMeta(
      canonicalId: canonicalId,
      thumbEpoch: mergedThumb.epoch,
      originalEpoch: mergedOrig.epoch,
      invalidatedThumb: mergedThumb.invalidatedHashes,
      invalidatedOriginal: mergedOrig.invalidatedHashes,
    );

    final prevOrigin = _photoOriginClocks[canonicalId];
    final isEarlierOrigin = prevOrigin == null || op.hlc < prevOrigin;
    if (isEarlierOrigin) {
      _photoOriginClocks[canonicalId] = op.hlc;
    }

    final mergedAliases = <String>{
      ...?existing?.aliasPhotoIds,
      if (incomingId.isNotEmpty && incomingId != canonicalId) incomingId,
    };

    final resolvedAddedBy = isEarlierOrigin || (existing?.addedByMemberId.isEmpty ?? true)
        ? op.authorMemberId
        : existing!.addedByMemberId;

    final record = existing == null
        ? SyncPhotoRecord(
            photoId: canonicalId,
            albumId: albumId,
            sha256: sha256,
            takenAtMs: incomingTaken,
            createdAtMs: incomingCreated,
            addedByMemberId: op.authorMemberId,
            layer: op.layer,
            thumbBlobHash: mergedThumb.hash,
            originalBlobHash: mergedOrig.hash,
            isMotionPhoto: live,
            motionBlobHash: track,
            motionDurationMs: liveMs,
            fileSizeBytes: incomingSize,
            aliasPhotoIds: mergedAliases,
          )
        : existing.copyWith(
            sha256: CoupleSyncMergeEngine._minNonEmptyString(existing.sha256, sha256),
            takenAtMs: existing.editFields.containsKey('captureDate') ? existing.takenAtMs : CoupleSyncMergeEngine._minNonZero(existing.takenAtMs, incomingTaken),
            createdAtMs: CoupleSyncMergeEngine._minNonZero(existing.createdAtMs, incomingCreated),
            addedByMemberId: resolvedAddedBy,
            layer: CoupleSyncMergeEngine._mergeLayer(existing.layer, op.layer),
            thumbBlobHash: mergedThumb.hash,
            originalBlobHash: mergedOrig.hash,
            isMotionPhoto: existing.isMotionPhoto || live,
            motionBlobHash: CoupleSyncMergeEngine._minNonEmptyString(existing.motionBlobHash, track),
            motionDurationMs: existing.motionDurationMs > liveMs ? existing.motionDurationMs : liveMs,
            fileSizeBytes: incomingSize > existing.fileSizeBytes
                ? incomingSize
                : existing.fileSizeBytes,
            aliasPhotoIds: mergedAliases,
          );

    _photos[canonicalId] = record;

    // 逐字段走 LWW 合并（仅非空初始字段参与 upsert LWW，避免空默认值抹掉对端已填元数据）。
    for (final field in const <String>[
      'albumId',
      'caption',
      'location',
      'dateLabel',
      'timeLabel',
      'weatherTag',
      'orderKey',
    ]) {
      final rawVal = op.payload[field];
      if (rawVal != null) {
        final strVal = rawVal.toString();
        if (strVal.isNotEmpty) {
          _applyPhotoLwwField(
            canonicalId: canonicalId,
            fieldName: field,
            newValue: strVal,
            hlc: op.hlc,
            actorMemberId: op.authorMemberId,
          );
        }
      }
    }

    for (final entry in parseEditFields(op.payload['editFields']).entries) {
      _applyPhotoLwwField(
        canonicalId: canonicalId,
        fieldName: entry.key,
        newValue: entry.value,
        hlc: op.hlc,
        actorMemberId: op.authorMemberId,
      );
    }

    // 重算已暂存的双心 / 隐藏 / 回收站状态（应对操作早于 photoUpsert 乱序到达的场景）。
    _recomputePhotoDerivedFlags(canonicalId);

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyPhotoFieldUpdate(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final field = (op.payload['field'] as String?)?.trim() ?? '';
    if (field.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }

    if ((field.startsWith('customTag:') || field == 'captureDate' || field == 'captureCity') &&
        !validEditField(field, (op.payload['value'] ?? '').toString())) {
      return MergeApplyResult(opId: op.opId, outcome: MergeApplyOutcome.staleIgnored, canonicalEntityId: canonicalId);
    }
    final existing = _photos[canonicalId];
    if (existing != null) {
      final meta = _albums[existing.albumId];
      if (meta != null &&
          !meta.canMutateStructure(op.authorMemberId) &&
          (field == 'orderKey' || field == 'albumId')) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedByCuratorGuard,
          canonicalEntityId: canonicalId,
          deleteGuardDecision: DeleteGuardDecision.blockedByCuratorGuard,
          message: '策展人守护相册禁止非策展人调整排序或迁移相册',
        );
      }
    } else {
      // 乱序容错：若字段更新先于 photoUpsert 到达，建立零值占位记录（不污染真实创建者与时间）。
      _photos[canonicalId] = SyncPhotoRecord(
        photoId: canonicalId,
        albumId: (op.payload['albumId'] as String?)?.trim() ?? '',
        createdAtMs: 0,
        addedByMemberId: '',
        layer: op.layer,
      );
    }

    final applied = _applyPhotoLwwField(
      canonicalId: canonicalId,
      fieldName: field,
      newValue: (op.payload['value'] ?? '').toString(),
      hlc: op.hlc,
      actorMemberId: op.authorMemberId,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: applied ? MergeApplyOutcome.applied : MergeApplyOutcome.staleIgnored,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyPhotoReorder(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final newOrderKey = (op.payload['orderKey'] as String?)?.trim() ?? '';
    if (!FractionalIndex.isValidKey(newOrderKey)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
        message: '非法的 FractionalIndex 排序键',
      );
    }

    final existing = _photos[canonicalId];
    if (existing != null) {
      final meta = _albums[existing.albumId];
      if (meta != null && !meta.canMutateStructure(op.authorMemberId)) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedByCuratorGuard,
          canonicalEntityId: canonicalId,
          deleteGuardDecision: DeleteGuardDecision.blockedByCuratorGuard,
          message: '策展人守护相册禁止非策展人拖拽重排',
        );
      }
    } else {
      _photos[canonicalId] = SyncPhotoRecord(
        photoId: canonicalId,
        albumId: (op.payload['albumId'] as String?)?.trim() ?? '',
        orderKey: newOrderKey,
        createdAtMs: 0,
        addedByMemberId: '',
        layer: op.layer,
      );
    }

    final applied = _applyPhotoLwwField(
      canonicalId: canonicalId,
      fieldName: 'orderKey',
      newValue: newOrderKey,
      hlc: op.hlc,
      actorMemberId: op.authorMemberId,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: applied ? MergeApplyOutcome.applied : MergeApplyOutcome.staleIgnored,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyPhotoSoftTrash(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final confirmedByBoth = (op.payload['confirmedByBoth'] as bool?) ?? false;
    final reason = (op.payload['reason'] as String?) ?? '';

    final decision = evaluateDeleteGuard(
      photoId: canonicalId,
      actorMemberId: op.authorMemberId,
      confirmedByBoth: confirmedByBoth,
      fallbackAlbumId: (op.payload['albumId'] as String?)?.trim(),
    );

    if (decision == DeleteGuardDecision.blockedByCuratorGuard) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedByCuratorGuard,
        canonicalEntityId: canonicalId,
        deleteGuardDecision: decision,
        message: '策展人守护模式下仅策展人可将照片移入共同回收站',
      );
    }

    final prev = _trashClocks[canonicalId];
    if (prev != null && op.hlc <= prev.hlc) {
      if (decision == DeleteGuardDecision.blockedByMutualFavoriteLock ||
          decision == DeleteGuardDecision.blockedByPartnerLikeLock) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedByFavoriteProtectionLock,
          canonicalEntityId: canonicalId,
          deleteGuardDecision: decision,
          message: '触发挚爱保护锁：该照片被对方/双方珍藏，建议改用「仅在我这里隐藏」',
        );
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }

    // 无论当前是否被挚爱保护锁阻挡，均按 LWW 记录该软删槽位并交由 `_recomputePhotoDerivedFlags`
    // 纯函数统一裁决，确保「删 + 赞 + 取消赞」在任意乱序到达下严格满足 CRDT 交换律。
    _trashClocks[canonicalId] = _TrashClockSlot(
      isTrashed: true,
      hlc: op.hlc,
      actorMemberId: op.authorMemberId,
      confirmedByBoth: confirmedByBoth,
      atMs: op.hlc.physicalMs,
      reason: reason,
    );
    _recomputePhotoDerivedFlags(canonicalId);

    if (decision == DeleteGuardDecision.blockedByMutualFavoriteLock ||
        decision == DeleteGuardDecision.blockedByPartnerLikeLock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedByFavoriteProtectionLock,
        canonicalEntityId: canonicalId,
        deleteGuardDecision: decision,
        message: '触发挚爱保护锁：该照片被对方/双方珍藏，建议改用「仅在我这里隐藏」',
      );
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
      deleteGuardDecision: DeleteGuardDecision.allowedSoftTrash,
    );
  }

  MergeApplyResult _applyPhotoRestore(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final prev = _trashClocks[canonicalId];
    if (prev != null && op.hlc <= prev.hlc) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }

    _trashClocks[canonicalId] = _TrashClockSlot(
      isTrashed: false,
      hlc: op.hlc,
      actorMemberId: op.authorMemberId,
      confirmedByBoth: true,
      atMs: op.hlc.physicalMs,
    );

    final oldEntry = _trashBin[canonicalId];
    if (oldEntry != null) {
      _trashBin[canonicalId] = oldEntry.copyWith(
        restoredAtMs: op.hlc.physicalMs,
        restoredByMemberId: op.authorMemberId,
      );
    }

    _recomputePhotoDerivedFlags(canonicalId);
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyPhotoHideForMe(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final authorMemberId = op.authorMemberId.trim();
    final payloadMemberId = (op.payload['memberId'] as String?)?.trim() ?? '';
    // 严格以权威 op.authorMemberId 为准，严禁通过 payload['memberId'] 冒充对方修改隐藏态。
    if (authorMemberId.isEmpty ||
        (payloadMemberId.isNotEmpty && payloadMemberId != authorMemberId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: canonicalId,
        message: '隐藏操作归属成员与操作作者不匹配',
      );
    }
    final memberId = authorMemberId;
    final hidden = (op.payload['hidden'] as bool?) ?? true;

    final memberMap = _hideClocks.putIfAbsent(
      canonicalId,
      () => <String, _LwwBoolSlot>{},
    );
    final prev = memberMap[memberId];
    if (prev != null && op.hlc <= prev.hlc) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }
    memberMap[memberId] = _LwwBoolSlot(value: hidden, hlc: op.hlc);
    _recomputePhotoDerivedFlags(canonicalId);

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyDualHeartToggle(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final authorMemberId = op.authorMemberId.trim();
    final payloadMemberId = (op.payload['memberId'] as String?)?.trim() ?? '';
    // 严格以权威 op.authorMemberId 为准，严禁通过 payload['memberId'] 冒充对方取消挚爱保护锁。
    if (authorMemberId.isEmpty ||
        (payloadMemberId.isNotEmpty && payloadMemberId != authorMemberId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: canonicalId,
        message: '双心操作归属成员与操作作者不匹配',
      );
    }
    final memberId = authorMemberId;
    final liked = (op.payload['liked'] as bool?) ?? true;

    final memberMap = _heartClocks.putIfAbsent(
      canonicalId,
      () => <String, _LwwBoolSlot>{},
    );
    final prev = memberMap[memberId];
    if (prev != null && op.hlc <= prev.hlc) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }
    memberMap[memberId] = _LwwBoolSlot(value: liked, hlc: op.hlc);
    _recomputePhotoDerivedFlags(canonicalId);

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
    );
  }
}
