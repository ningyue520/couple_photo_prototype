part of '../couple_space_store.dart';

extension CoupleSpaceStorePart08 on CoupleSpaceStore {
  /// 更新照片单个文本字段（字段级 LWW，自动保留 1 步可撤回前值）。
  Future<MergeApplyResult> updatePhotoField({
    required String photoId,
    required String field,
    required String value,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.photoFieldUpdate,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'field': field,
        'value': value,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.photoUpdated,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: '更新了照片$field',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 一键撤回某照片字段最近 1 步覆盖修改，并将撤回结果同步给伴侣。
  Future<MergeApplyResult?> undoPhotoField({
    required String photoId,
    required String field,
  }) async {
    final snapshot = _mergeEngine.undoSnapshotFor(photoId, field);
    if (snapshot == null) return null;
    return updatePhotoField(
      photoId: photoId,
      field: field,
      value: (snapshot.previousValue ?? '').toString(),
    );
  }

  /// 并发无冲突拖拽重排照片（自动生成严格介于 `beforeOrderKey` 与 `afterOrderKey` 之间的短键）。
  Future<MergeApplyResult> reorderPhoto({
    required String photoId,
    String? beforeOrderKey,
    String? afterOrderKey,
    String? explicitOrderKey,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final nextKey =
        (explicitOrderKey != null &&
            FractionalIndex.isValidKey(explicitOrderKey))
        ? explicitOrderKey
        : FractionalIndex.between(
            beforeOrderKey,
            afterOrderKey,
            jitterSeed: '$_myDeviceId:$canonical:${_localSeq + 1}',
          );

    final op = _buildLocalOp(
      type: SyncOpType.photoReorder,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'orderKey': nextKey,
      },
    );
    return _commitLocalOp(op);
  }

  /// 切换三态双心收藏（单人点心 / Ta 偷偷喜欢 / 金色双人挚爱）。
  Future<MergeApplyResult> toggleDualHeart({
    required String photoId,
    required bool liked,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.dualHeartToggle,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'memberId': _myMemberId,
        'liked': liked,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState && liked) {
      _recordActivity(
        kind: CoupleActivityKind.dualHeartUpdated,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: dualHeartStateOf(canonical).isMutual
            ? '点亮了金色双人挚爱'
            : '悄悄点亮了一颗心',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 申请将照片移入 30 天共同回收站（自动触发挚爱保护锁与策展人守护校验）。
  Future<MergeApplyResult> requestTrashPhoto({
    required String photoId,
    bool confirmedByBoth = false,
    String reason = '',
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.photoSoftTrash,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'confirmedByBoth': confirmedByBoth,
        'reason': reason,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.photoTrashed,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: '将照片移入 30 天共同回收站',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 温情出口：「仅在我这里隐藏」照片（对伴侣 100% 无感，不影响伴侣珍藏）。
  Future<MergeApplyResult> hidePhotoForMeOnly({
    required String photoId,
    bool hidden = true,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.photoHideForMe,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': photo?.albumId ?? '',
        'memberId': _myMemberId,
        'hidden': hidden,
      },
    );
    return _commitLocalOp(op);
  }

  /// 从 30 天共同回收站还原照片。
  Future<MergeApplyResult> restoreTrashedPhoto(String photoId) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final op = _buildLocalOp(
      type: SyncOpType.photoRestore,
      entityId: canonical,
      layer: photo?.layer ?? SpaceIsolationLayer.shared,
      payload: <String, Object?>{'albumId': photo?.albumId ?? ''},
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.photoRestored,
        actorMemberId: _myMemberId,
        albumId: photo?.albumId ?? '',
        photoIds: <String>[canonical],
        summaryText: '从共同回收站还原了照片',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 追加一条不可变双人交换日记或语音留声。
  Future<MergeApplyResult> appendExchangeDiary({
    required String photoId,
    String? entryId,
    String? albumId,
    SpaceIsolationLayer? layerOverride,
    String text = '',
    String voiceBlobHash = '',
    String voiceCipherSha256 = '',
    int voiceDurationMs = 0,
    List<double> waveformBars = const <double>[],
    bool widgetDelivery = false,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final resolvedCtx = _resolveDiaryOutboundContext(
      photoId: canonical,
      explicitAlbumId: albumId,
      layerOverride: layerOverride,
      requireExistingOrKnownWhenUnbound: false,
    );
    final now = _nowMsProvider();
    if (widgetDelivery &&
        (!isPaired ||
            resolvedCtx.layer != SpaceIsolationLayer.shared ||
            !isPhotoDeliverableToPartner(
              photoId: canonical,
              albumId: albumId,
            ))) {
      throw StateError('Photo is not available for widget delivery');
    }
    final resolvedEntryId = (entryId != null && entryId.trim().isNotEmpty)
        ? entryId.trim()
        : 'dia_${_myDeviceId}_${now}_${++_localSeq}';

    final op = _buildLocalOp(
      type: SyncOpType.diaryAppend,
      entityId: resolvedEntryId,
      layer: resolvedCtx.layer,
      payload: <String, Object?>{
        'albumId': resolvedCtx.albumId,
        'photoId': canonical,
        'createdAtMs': now,
        'text': widgetDelivery
            ? SyncTextSanitizer.sanitizeSingleLine(
                text,
                maxGraphemes: ExchangeDiaryEntry.maxWidgetNoteLength,
              )
            : text,
        if (widgetDelivery) 'widgetDelivery': true,
        'voiceBlobHash': voiceBlobHash,
        if (voiceCipherSha256.trim().isNotEmpty)
          'voiceCipherSha256': voiceCipherSha256.trim().toLowerCase(),
        'voiceDurationMs': voiceDurationMs,
        'waveformBars': waveformBars,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      final hasVoice = voiceBlobHash.isNotEmpty && voiceDurationMs > 0;
      _recordActivity(
        kind: hasVoice
            ? CoupleActivityKind.voiceNoteAdded
            : CoupleActivityKind.diaryEntryAdded,
        actorMemberId: _myMemberId,
        albumId: resolvedCtx.albumId,
        photoIds: <String>[canonical],
        summaryText: hasVoice ? '留下了一段语音留声' : '写下了一条交换日记',
        atMs: now,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 发送温柔「已阅」或语音「已听」回执。
  Future<MergeApplyResult> acknowledgeDiaryReceipt({
    required String entryId,
    required bool isListened,
  }) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.diaryReceiptAck,
      entityId: entryId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'receiptKind': isListened ? 'listened' : 'read',
        'ackedAtMs': now,
      },
    );
    return _commitLocalOp(op);
  }

  /// 更新双人交换日记的莫兰迪选字高亮：
  /// - 严格执行 Fail-Closed 隔离层校验：私享层、未揭晓惊喜盲盒或未知归属照片绝不默认回落 `shared` 外发；
  /// - 本地立即可见更新，已配对公开共享态经 E2EE 加密信封与离线队列同步伴侣（单人未配对严守物理 0 字节外联）。
  Future<CoupleSyncOp?> updateExchangeDiaryHighlights({
    required String photoId,
    required String entryId,
    required List<TextHighlightSpan> highlights,
    String? albumId,
    SpaceIsolationLayer? layerOverride,
  }) async {
    final cleanEntryId = entryId.trim();
    if (cleanEntryId.isEmpty) return null;
    final canonicalPhotoId = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final existing = _mergeEngine.diaryEntryById(cleanEntryId);
    final resolvedCtx = _resolveDiaryOutboundContext(
      photoId: canonicalPhotoId,
      explicitAlbumId: albumId,
      layerOverride: layerOverride,
      entryId: cleanEntryId,
      requireExistingOrKnownWhenUnbound: true,
    );
    final now = _nowMsProvider();
    final normalized = existing != null
        ? TextHighlightSpan.normalizeForText(
            highlights,
            existing.text,
            maxCount: TextHighlightSpan.maxSpansPerEntry,
          )
        : TextHighlightSpan.parseList(
            highlights,
            maxCount: TextHighlightSpan.maxSpansPerEntry,
          );
    final baseHlc = _mergeEngine.latestDiaryHighlightClock(cleanEntryId);

    final op = _buildLocalOp(
      type: SyncOpType.diaryHighlightUpdate,
      entityId: cleanEntryId,
      layer: resolvedCtx.layer,
      payload: <String, Object?>{
        'albumId': resolvedCtx.albumId,
        'photoId': canonicalPhotoId,
        'highlights': normalized.map((s) => s.toJson()).toList(growable: false),
        if (baseHlc != null) 'baseHlc': baseHlc.serialize(),
        'updatedAtMs': now,
      },
    );
    final res = await _commitLocalOp(op);
    return res.didMutateState ? op : null;
  }

  /// 贴上或编辑照片角落归一化微光批注（Pin Note）。
  ///
  /// 严格执行 Fail-Closed 隔离层校验（私享/暗室/隐藏照不外发伴侣）、文本单行净化 + 20 字限长与单照滑窗频控。
  Future<MergeApplyResult> upsertPinNote({
    required String noteId,
    required String photoId,
    required double normalizedX,
    required double normalizedY,
    required String text,
    String colorTag = 'warm_gold',
    String? albumId,
    SpaceIsolationLayer? layerOverride,
  }) async {
    // 净化前先过安全护栏，防止暗室路径被截断逃逸。
    SyncSecurityGuard.assertSafeText(text, fieldPath: 'pinNote.text');
    SyncSecurityGuard.assertSafeText(colorTag, fieldPath: 'pinNote.colorTag');
    final sanitizedText = SyncTextSanitizer.sanitizeSingleLine(
      text,
      maxGraphemes: PhotoPinNote.maxTextLength,
    );
    if (sanitizedText.isEmpty) {
      return MergeApplyResult(
        opId: '',
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
        message: 'empty_pin_text',
      );
    }

    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final now = _nowMsProvider();

    final existingNote = _mergeEngine.pinNotes[noteId];
    // 单照维度轻量滑窗频控：同一照片 10 秒内最多 12 次本地写入（不影响跨照片批处理）。
    final rateBucket = _recentPinTimestampsByPhoto.putIfAbsent(
      canonical,
      () => <int>[],
    );
    rateBucket.removeWhere(
      (ts) => ts > now || now - ts >= CoupleSpaceStore._pinRateWindowMs,
    );
    if (rateBucket.length >= CoupleSpaceStore._pinRateMaxPerPhoto) {
      return MergeApplyResult(
        opId: '',
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: noteId,
        message: 'pin_rate_limited',
      );
    }

    final resolvedCtx = _resolveDiaryOutboundContext(
      photoId: canonical,
      explicitAlbumId: albumId,
      layerOverride: layerOverride,
      requireExistingOrKnownWhenUnbound: false,
    );
    final effectiveLayer =
        (photo != null && photo.hiddenByMemberIds.contains(_myMemberId))
        ? SpaceIsolationLayer.personal
        : resolvedCtx.layer;
    final cleanColor = colorTag.trim().isEmpty ? 'warm_gold' : colorTag.trim();

    final op = _buildLocalOp(
      type: SyncOpType.pinNoteUpsert,
      entityId: noteId,
      layer: effectiveLayer,
      payload: <String, Object?>{
        'albumId': resolvedCtx.albumId,
        'photoId': canonical,
        'normalizedX': normalizedX.isFinite ? normalizedX.clamp(0.0, 1.0) : 0.5,
        'normalizedY': normalizedY.isFinite ? normalizedY.clamp(0.0, 1.0) : 0.5,
        'text': sanitizedText,
        'colorTag': cleanColor,
        'createdAtMs': now,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      rateBucket.add(now);
      if (effectiveLayer == SpaceIsolationLayer.shared) {
        final state = _coViewState;
        if (state != null && state.activePhotoId == canonical) {
          unawaited(sendBackCue(CoViewBackCue.pin(canonical, noteId: noteId,
            x: normalizedX.isFinite ? normalizedX.clamp(0.0, 1.0) : 0.5,
            y: normalizedY.isFinite ? normalizedY.clamp(0.0, 1.0) : 0.5,
            text: sanitizedText, colorTag: cleanColor)));
        }
        if (existingNote == null) {
          _recordActivity(
            kind: CoupleActivityKind.pinNoteAdded,
            actorMemberId: _myMemberId,
            albumId: resolvedCtx.albumId,
            photoIds: <String>[canonical],
            summaryText: '在照片角落贴了一条微光批注',
            atMs: now,
            opId: op.opId,
          );
        }
      }
    }
    return res;
  }

  Future<MergeApplyResult> deletePinNote({
    required String noteId,
    required String photoId,
    String? albumId,
    SpaceIsolationLayer? layerOverride,
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = _mergeEngine.photos[canonical];
    final resolvedCtx = _resolveDiaryOutboundContext(
      photoId: canonical,
      explicitAlbumId: albumId,
      layerOverride: layerOverride,
      requireExistingOrKnownWhenUnbound: false,
    );
    final effectiveLayer =
        (photo != null && photo.hiddenByMemberIds.contains(_myMemberId))
        ? SpaceIsolationLayer.personal
        : resolvedCtx.layer;
    final op = _buildLocalOp(
      type: SyncOpType.pinNoteDelete,
      entityId: noteId,
      layer: effectiveLayer,
      payload: <String, Object?>{
        'albumId': resolvedCtx.albumId,
        'photoId': canonical,
      },
    );
    return _commitLocalOp(op);
  }

  /// 发起双人背靠背默契挑图会话。
  Future<MergeApplyResult> createCoTriageSession({
    required String sessionId,
    required String albumId,
    required List<String> photoIds,
    bool revealOnlyWhenBothVoted = true,
  }) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.coTriageSessionCreate,
      entityId: sessionId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': albumId,
        'photoIds': photoIds,
        'createdAtMs': now,
        'revealOnlyWhenBothVoted': revealOnlyWhenBothVoted,
      },
    );
    return _commitLocalOp(op);
  }

  /// 对默契挑图中的某张照片投出「留 / 弃 / 超爱」。
  Future<MergeApplyResult> castCoTriageVote({
    required String sessionId,
    required String photoId,
    required CoTriageVote vote,
    String albumId = '',
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final op = _buildLocalOp(
      type: SyncOpType.coTriageVote,
      entityId: sessionId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': albumId,
        'photoId': canonical,
        'vote': vote.storageValue,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.coTriageVoted,
        actorMemberId: _myMemberId,
        albumId: albumId,
        photoIds: <String>[canonical],
        summaryText: '参与了双人默契挑图',
        atMs: op.hlc.physicalMs,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 撤回默契挑图会话中我方对某张照片已投的选择。
  Future<MergeApplyResult> retractCoTriageVote({
    required String sessionId,
    required String photoId,
    String albumId = '',
  }) async {
    final canonical = _mergeEngine.resolveCanonicalPhotoId(photoId);
    final op = _buildLocalOp(
      type: SyncOpType.coTriageVote,
      entityId: sessionId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'albumId': albumId,
        'photoId': canonical,
        'vote': 'retract',
        'retract': true,
      },
    );
    return _commitLocalOp(op);
  }

  Future<MergeApplyResult> closeCoTriageSession(String sessionId) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.coTriageClose,
      entityId: sessionId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{'closedAtMs': now},
    );
    return _commitLocalOp(op);
  }

  /// 100 件恋爱小事写入当前成员独立视角感言（与伴侣感言并集保留，绝不覆盖）。
  Future<MergeApplyResult> upsertBucketPerspective({
    required String bucketItemId,
    required String note,
    String moodTag = '',
    bool completed = true,
    String linkedPhotoId = '',
  }) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.bucketPerspectiveUpsert,
      entityId: bucketItemId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'note': note,
        'moodTag': moodTag,
        'completed': completed,
        'completedAtMs': now,
        'linkedPhotoId': linkedPhotoId,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _recordActivity(
        kind: CoupleActivityKind.bucketNoteAdded,
        actorMemberId: _myMemberId,
        summaryText: '在恋爱百事志写下了自己的视角感言',
        atMs: now,
        opId: op.opId,
      );
    }
    return res;
  }

  /// 远程投递未拆封火漆时间胶囊。
  ///
  /// 完成后可通过 [lastRemoteCapsuleDeliveredLive] 与 [isOpPendingOutbound]
  /// 精确区分「已实时加密送达伴侣」还是「已安全暂存离线队列，连线后自动送达」。
  Future<MergeApplyResult> deliverRemoteTimeCapsule({
    required String capsuleId,
    required String title,
    required int unlockAtMs,
    required String sealedCiphertextB64,
    String? sealStyle,
    String? linkedAnniversaryTitle,
  }) async {
    _lastRemoteCapsuleDeliveredLive = false;
    final now = _nowMsProvider();
    final cleanSealStyle = sealStyle?.trim() ?? '';
    final cleanLinkedTitle = linkedAnniversaryTitle?.trim() ?? '';
    final op = _buildLocalOp(
      type: SyncOpType.capsuleDeliver,
      entityId: capsuleId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{
        'title': title,
        'unlockAtMs': unlockAtMs,
        'createdAtMs': now,
        'sealedCiphertextB64': sealedCiphertextB64,
        if (cleanSealStyle.isNotEmpty) 'sealStyle': cleanSealStyle,
        if (cleanLinkedTitle.isNotEmpty)
          'linkedAnniversaryTitle': cleanLinkedTitle,
      },
    );
    final res = await _commitLocalOp(op);
    if (res.didMutateState) {
      _lastRemoteCapsuleDeliveredLive =
          isPaired && hasLiveConnectedPeer && !isOpPendingOutbound(op.opId);
      _recordActivity(
        kind: CoupleActivityKind.capsuleDelivered,
        actorMemberId: _myMemberId,
        summaryText: '远程投递了一封未拆封火漆时间胶囊《$title》',
        atMs: now,
        opId: op.opId,
      );
    }
    return res;
  }

  Future<MergeApplyResult> openRemoteTimeCapsule(String capsuleId) async {
    final now = _nowMsProvider();
    final op = _buildLocalOp(
      type: SyncOpType.capsuleOpen,
      entityId: capsuleId,
      layer: SpaceIsolationLayer.shared,
      payload: <String, Object?>{'openedAtMs': now},
    );
    return _commitLocalOp(op);
  }

  // ==================== 跨手机/平板归一化坐标同屏与指尖涟漪 ====================

  Future<bool> sendBackCue(CoViewBackCue cue) async {
    final state=_coViewState;
    final transport=_transport;
    if (_disposed || state==null || !state.isFollowing ||
        (!cue.isReaction && state.leaderDeviceId!=_myDeviceId) ||
        state.activePhotoId!=cue.photoId || transport is! LanRealtimeTransport ||
        !_canSendRealtimeCoViewSignal(transport) ||
        !_isPhotoSafeForCoViewBroadcast(photoId:cue.photoId,albumId:state.activeAlbumId)) { return false; }
    final validated = CoViewBackCue.decode(cue.encode(), activePhotoId: cue.photoId,
        signalId: 'local', ageMs: 0);
    if (validated == null || (cue.isReaction && cue.noteId.isNotEmpty &&
        (!SyncSecurityGuard.validateTextValue(cue.text, fieldPath:'pinNote.text').isAllowed ||
         !SyncSecurityGuard.validateTextValue(cue.noteId, fieldPath:'pinNote.noteId').isAllowed))) {
      return false;
    }
    try {
      return await transport.sendCoViewSignal(state.copyWith(
        updatedAtMs:_nowMsProvider(), signalSenderDeviceId:_myDeviceId, backCue:cue));
    } catch (_) { return false; }
  }

  /// 广播当前同屏翻相册视口焦点（单人未配对态严格 0 外联；私享/暗室/未揭晓盲盒/仅我隐藏照严格 Fail-Closed 禁发）。
  Future<bool> broadcastCoViewState({
    required String sessionId,
    required String activeAlbumId,
    required String activePhotoId,
    double normalizedFocusX = 0.5,
    double normalizedFocusY = 0.5,
    double zoomScale = 1.0,
    bool isFollowing = true,
  }) async {
    if (_disposed) return false;
    final cleanAlbumId = activeAlbumId.trim();
    final canonicalPhotoId = activePhotoId.trim().isEmpty
        ? ''
        : _mergeEngine.resolveCanonicalPhotoId(activePhotoId);
    if (!_isPhotoSafeForCoViewBroadcast(
      photoId: canonicalPhotoId,
      albumId: cleanAlbumId,
    )) {
      return false;
    }

    final now = _nowMsProvider();
    final liveRipples =
        _coViewState?.liveRipplesAt(now) ?? const <CoViewRipple>[];
    final liveDanmaku = _mergeLiveDanmaku(
      existing: _coViewState?.activeDanmaku ?? const <CoViewDanmaku>[],
      incoming: const <CoViewDanmaku>[],
      nowMs: now,
    );
    final nextState = CoViewState(
      sessionId: sessionId,
      activeAlbumId: cleanAlbumId,
      activePhotoId: canonicalPhotoId,
      leaderMemberId: _myMemberId,
      leaderDeviceId: _myDeviceId,
      updatedAtMs: now,
      isFollowing: isFollowing,
      normalizedFocusX: normalizedFocusX,
      normalizedFocusY: normalizedFocusY,
      zoomScale: zoomScale,
      activeRipples: liveRipples,
      participantDeviceIds: <String>{
        ...?_coViewState?.participantDeviceIds,
        _myDeviceId,
      },
      activeDanmaku: liveDanmaku,
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = nextState;
    _notifyTransient();

    if (!_canSendRealtimeCoViewSignal(_transport)) {
      return false;
    }
    return _transport!.sendCoViewSignal(nextState);
  }

  /// P1-6: 同屏跟随者（Follower）加入伴侣发起的同屏会话时主动回发加入/参与信号，
  /// 严守不篡改 Leader 身份与焦点的原则，使 Leader 端实时感知并正确展示 `2 人同屏`。
  Future<bool> joinCoViewAsFollower(CoViewState remoteState) async {
    if (_disposed || !isPaired) return false;
    final leaderDev = remoteState.leaderDeviceId.trim();
    if (leaderDev.isEmpty || leaderDev == _myDeviceId) {
      return false;
    }
    final now = _nowMsProvider();
    final participants = <String>{
      ...remoteState.participantDeviceIds,
      leaderDev,
      _myDeviceId,
    };
    final ackState = remoteState.copyWith(
      updatedAtMs: now > remoteState.updatedAtMs
          ? now
          : remoteState.updatedAtMs,
      isFollowing: true,
      participantDeviceIds: participants,
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = ackState;
    _notifyTransient();
    final transport = _transport;
    if (!_canSendRealtimeCoViewSignal(transport)) return false;
    return transport!.sendCoViewSignal(ackState);
  }

  /// R2-P1-APP-04: 同屏跟随者（Follower）主动退出跟随或关闭看图页时，
  /// 严格保持原 Leader 身份不变，仅将本机移出 `participantDeviceIds` 后通知 Leader（绝不篡改解散对方会话）。
  Future<bool> leaveCoViewAsFollower() async {
    if (_disposed || !isPaired) return false;
    final current = _coViewState;
    if (current == null) return false;
    final leaderDev = current.leaderDeviceId.trim();
    if (leaderDev.isEmpty || leaderDev == _myDeviceId) {
      return false;
    }
    final now = _nowMsProvider();
    final remaining = Set<String>.from(current.participantDeviceIds)
      ..remove(_myDeviceId);
    if (remaining.isEmpty) {
      remaining.add(leaderDev);
    }
    final leaveSignal = current.copyWith(
      updatedAtMs: now > current.updatedAtMs ? now : current.updatedAtMs,
      isFollowing: false,
      participantDeviceIds: remaining,
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = current.copyWith(
      updatedAtMs: leaveSignal.updatedAtMs,
      participantDeviceIds: remaining,
      signalSenderDeviceId: _myDeviceId,
    );
    _notifyTransient();
    final transport = _transport;
    if (!_canSendRealtimeCoViewSignal(transport)) return false;
    return transport!.sendCoViewSignal(leaveSignal);
  }

  /// 跨机时钟免疫：首次见到某条远端/本机 `danmakuId` 时锚定本机当前时间 `nowMs`，
  /// 避免跨机时钟差导致远端弹幕一收到就过期或因后续同屏心跳被重复触发飘屏。
  int danmakuLocalAnchorMs(String danmakuId, int fallbackEmittedAtMs) {
    final cleanId = danmakuId.trim();
    if (cleanId.isEmpty) return fallbackEmittedAtMs;
    final existing = _danmakuLocalAnchors[cleanId];
    if (existing != null) return existing;
    final anchor = _nowMsProvider();
    _recordDanmakuAnchor(cleanId, anchor);
    return anchor;
  }

  /// 发射一条同屏实时飘屏弹幕（内置 800ms 冷却 + 10 秒滑窗最多 6 条 + 暗室路径检查）。
  ///
  /// 校验通过后本机 0ms 立即合入 `_coViewState` 并 `_notify()`，若处于已配对且已连线态，
  /// 复用 `sendCoViewSignal` 加密推送给伴侣（单人未配对态严格 0 外联）。
  Future<bool> emitCoViewDanmaku({
    required String text,
    required String photoId,
    String albumId = '',
    String styleTag = 'soft_glass',
  }) async {
    if (_disposed) return false;
    final cleanText = CoViewDanmaku.sanitizeText(text);
    if (cleanText.isEmpty) return false;

    final cleanPhotoId = photoId.trim();
    final cleanAlbumId = albumId.trim();
    final cleanStyleTag = styleTag.trim().isEmpty
        ? CoViewDanmaku.defaultStyleTag
        : styleTag.trim();

    if (!_isSafeCoViewDanmakuPayload(
      text: cleanText,
      photoId: cleanPhotoId,
      albumId: cleanAlbumId,
      styleTag: cleanStyleTag,
    )) {
      return false;
    }
    if (!_isPhotoSafeForCoViewBroadcast(
      photoId: cleanPhotoId.isEmpty
          ? (_coViewState?.activePhotoId ?? '')
          : cleanPhotoId,
      albumId: cleanAlbumId.isEmpty
          ? (_coViewState?.activeAlbumId ?? '')
          : cleanAlbumId,
    )) {
      return false;
    }

    final now = _nowMsProvider();
    final lastEmitted = _lastLocalDanmakuEmittedAtMs;
    if (lastEmitted != null &&
        now >= lastEmitted &&
        now - lastEmitted < CoupleSpaceStore._danmakuCooldownMs) {
      return false;
    }
    _recentLocalDanmakuTimestamps.removeWhere(
      (ts) => ts > now || now - ts >= CoupleSpaceStore._danmakuRateWindowMs,
    );
    if (_recentLocalDanmakuTimestamps.length >=
        CoupleSpaceStore._danmakuRateWindowMax) {
      return false;
    }

    _lastLocalDanmakuEmittedAtMs = now;
    _recentLocalDanmakuTimestamps.add(now);

    final canonicalPhotoId = cleanPhotoId.isEmpty
        ? (_coViewState?.activePhotoId ?? '')
        : _mergeEngine.resolveCanonicalPhotoId(cleanPhotoId);
    final base =
        _coViewState ??
        CoViewState(
          sessionId: 'cv_${_space.spaceId}',
          activeAlbumId: cleanAlbumId,
          activePhotoId: canonicalPhotoId,
          leaderMemberId: _myMemberId,
          leaderDeviceId: _myDeviceId,
          updatedAtMs: now,
          signalSenderDeviceId: _myDeviceId,
        );
    final resolvedAlbumId = cleanAlbumId.isNotEmpty
        ? cleanAlbumId
        : base.activeAlbumId;
    final resolvedPhotoId = canonicalPhotoId.isNotEmpty
        ? canonicalPhotoId
        : base.activePhotoId;
    final senderName = (_space.me?.displayName.trim().isNotEmpty ?? false)
        ? _space.me!.displayName.trim()
        : '我';

    final danmakuId = 'dmk_${_myDeviceId}_${now}_${++_localSeq}';
    _recordDanmakuAnchor(danmakuId, now);
    final item = CoViewDanmaku(
      danmakuId: danmakuId,
      senderMemberId: _myMemberId,
      senderDeviceId: _myDeviceId,
      senderName: senderName,
      photoId: resolvedPhotoId,
      text: cleanText,
      emittedAtMs: now,
      ttlMs: CoViewDanmaku.defaultTtlMs,
      styleTag: cleanStyleTag,
    );

    final mergedDanmaku = _mergeLiveDanmaku(
      existing: base.activeDanmaku,
      incoming: <CoViewDanmaku>[item],
      nowMs: now,
    );
    final next = base.copyWith(
      activeAlbumId: base.activeAlbumId.isEmpty
          ? resolvedAlbumId
          : base.activeAlbumId,
      activePhotoId: base.activePhotoId.isEmpty
          ? resolvedPhotoId
          : base.activePhotoId,
      updatedAtMs: now,
      activeRipples: base.liveRipplesAt(now),
      activeDanmaku: mergedDanmaku,
      participantDeviceIds: <String>{...base.participantDeviceIds, _myDeviceId},
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = next;
    _notifyTransient();

    if (_canSendRealtimeCoViewSignal(_transport)) {
      await _transport!.sendCoViewSignal(next);
    }
    return true;
  }

  /// 从任意设备（手机竖屏或平板横屏）照片内容区局部像素点发射归一化指尖涟漪。
  Future<bool> emitCoViewRippleFromScreenPoint({
    required double localX,
    required double localY,
    required double contentLeft,
    required double contentTop,
    required double contentWidth,
    required double contentHeight,
    String label = '',
    int ttlMs = CoViewRipple.defaultTtlMs,
  }) async {
    final normalized = CoViewState.screenToNormalized(
      localX: localX,
      localY: localY,
      contentLeft: contentLeft,
      contentTop: contentTop,
      contentWidth: contentWidth,
      contentHeight: contentHeight,
    );
    return emitCoViewRipple(
      normalizedX: normalized.nx,
      normalizedY: normalized.ny,
      label: label,
      ttlMs: ttlMs,
    );
  }

  /// 发射归一化指尖涟漪信令。
  Future<bool> emitCoViewRipple({
    required double normalizedX,
    required double normalizedY,
    String label = '',
    int ttlMs = CoViewRipple.defaultTtlMs,
  }) async {
    if (_disposed) return false;
    if (LanAddressGuard.containsVaultOrTraversal(label) ||
        !SyncSecurityGuard.validateTextValue(
          label,
          fieldPath: 'coView.ripple.label',
        ).isAllowed) {
      return false;
    }
    final cleanLabel = SyncTextSanitizer.sanitizeSingleLine(
      label,
      maxGraphemes: 24,
    );
    final now = _nowMsProvider();
    final base =
        _coViewState ??
        CoViewState(
          sessionId: 'cv_${_space.spaceId}',
          activeAlbumId: '',
          activePhotoId: '',
          leaderMemberId: _myMemberId,
          leaderDeviceId: _myDeviceId,
          updatedAtMs: now,
          signalSenderDeviceId: _myDeviceId,
        );
    if (base.activePhotoId.isNotEmpty &&
        !_isPhotoSafeForCoViewBroadcast(
          photoId: base.activePhotoId,
          albumId: base.activeAlbumId,
        )) {
      return false;
    }
    final ripple = CoViewRipple(
      rippleId: 'rip_${_myDeviceId}_${now}_${++_localSeq}',
      senderMemberId: _myMemberId,
      senderDeviceId: _myDeviceId,
      normalizedX: normalizedX,
      normalizedY: normalizedY,
      emittedAtMs: now,
      ttlMs: ttlMs,
      label: cleanLabel,
    );
    final mergedRipples = <CoViewRipple>[...base.liveRipplesAt(now), ripple];
    final liveDanmaku = _mergeLiveDanmaku(
      existing: base.activeDanmaku,
      incoming: const <CoViewDanmaku>[],
      nowMs: now,
    );
    final next = base.copyWith(
      updatedAtMs: now,
      normalizedFocusX: normalizedX,
      normalizedFocusY: normalizedY,
      activeRipples: mergedRipples,
      activeDanmaku: liveDanmaku,
      participantDeviceIds: <String>{...base.participantDeviceIds, _myDeviceId},
      signalSenderDeviceId: _myDeviceId,
    );
    _coViewState = next;
    _notifyTransient();

    if (!_canSendRealtimeCoViewSignal(_transport)) {
      return false;
    }
    return _transport!.sendCoViewSignal(next);
  }

  bool _canSendRealtimeCoViewSignal(CoupleSyncTransport? transport) {
    if (!isPaired || isOutboundSyncBlocked || transport == null) return false;
    return true;
  }

  // ==================== 动态信箱与检查点压缩 ====================

  void markAllActivitiesRead() {
    var changed = false;
    for (var i = 0; i < _rawActivities.length; i++) {
      if (!_rawActivities[i].isRead) {
        _rawActivities[i] = _rawActivities[i].copyWith(isRead: true);
        changed = true;
      }
    }
    if (changed) {
      _activitiesRevision++;
      _notify();
    }
  }

  /// 当历史 Op 达到阈值（或 `force = true`）时生成检查点压缩快照，释放冗余 Op 记忆。
  SyncCheckpoint? compactCheckpoint({
    int minOpsThreshold = 50,
    bool force = false,
    int keepRecentOpIdCount = 256,
  }) {
    if (!force && _mergeEngine.appliedOpIds.length < minOpsThreshold) {
      return null;
    }
    final checkpoint = _mergeEngine.createCheckpoint(
      spaceId: _space.spaceId,
      nowMs: _nowMsProvider(),
      keepRecentOpIdCount: keepRecentOpIdCount,
    );
    _latestCheckpoint = checkpoint;
    _notify();
    return checkpoint;
  }

  /// 从检查点压缩快照恢复完整状态并同步相册元信息。
  void restoreFromCheckpoint(SyncCheckpoint checkpoint) {
    _mergeEngine.restoreFromCheckpoint(checkpoint);
    _latestCheckpoint = checkpoint;
    _rebaseLocalPoisonedClocksIfNeeded();
    _syncSpaceAlbumMetaFromEngine();
    _notify();
  }

  /// 外部或测试环境显式尝试投递一条自定义 [SyncOp]（严过 [SyncSecurityGuard]）。
  Future<MergeApplyResult> submitCustomOp(SyncOp op) => _commitLocalOp(op);

  // ==================== 内部管线 ====================

  SyncOp _buildLocalOp({
    required SyncOpType type,
    required String entityId,
    required SpaceIsolationLayer layer,
    required Map<String, Object?> payload,
  }) {
    final hlc = _hlcClock.nextLocal();
    final opId = 'op_${_myDeviceId}_${hlc.physicalMs}_${++_localSeq}';
    return SyncOp(
      opId: opId,
      spaceId: _space.spaceId,
      authorMemberId: _myMemberId,
      deviceId: _myDeviceId,
      hlc: hlc,
      type: type,
      entityId: entityId,
      layer: layer,
      payload: Map<String, Object?>.unmodifiable(payload),
    );
  }

  Future<MergeApplyResult> _commitLocalOp(
    SyncOp op, {
    bool skipImmediatePush = false,
  }) async {
    // 第一道门禁：严格阻断任何含 vault 或路径穿越的载荷（抛 SyncSecurityViolationException）。
    SyncSecurityGuard.assertSafeOp(op);

    final result = _mergeEngine.applyOp(op, throwOnSecurityViolation: true);
    if (!result.didMutateState &&
        result.outcome != MergeApplyOutcome.unknownOpPreserved) {
      _notify();
      return result;
    }

    _enqueueOutboundIfPaired(op);
    _notify();

    if (!skipImmediatePush) {
      await _tryImmediateFlush();
    }
    return result;
  }

  /// 计算幂等覆写类出站操作的 LWW 合并语义键；追加事件类或带关联照片的心愿返回 `null`（完整保留）。
  String? _outboundCoalesceKey(SyncOp op) {
    final entityId = op.entityId.trim();
    switch (op.type) {
      case SyncOpType.albumMetaUpdate:
        return 'album_meta|$entityId';
      case SyncOpType.photoUpsert:
        // 严禁按 resolveCanonicalPhotoId 折叠不同 photoId 别名，防止同 sha256 孤儿被吞；
        // 仅在相同原始 entityId 下配合语义级合并保留前一条非空元数据。
        // A media retry must not advance the original capture/tag clocks.
        if (op.payload.containsKey('editFields')) return null;
        return 'photo_upsert|$entityId';
      case SyncOpType.photoFieldUpdate:
        final field = (op.payload['field'] as String?)?.trim() ?? '';
        return 'photo_field|${_mergeEngine.resolveCanonicalPhotoId(entityId)}|$field';
      case SyncOpType.photoReorder:
        return 'photo_reorder|${_mergeEngine.resolveCanonicalPhotoId(entityId)}';
      case SyncOpType.dualHeartToggle:
        return 'dual_heart|${_mergeEngine.resolveCanonicalPhotoId(entityId)}|${op.authorMemberId.trim()}';
      case SyncOpType.photoHideForMe:
        return 'photo_hide|${_mergeEngine.resolveCanonicalPhotoId(entityId)}|${op.authorMemberId.trim()}';
      case SyncOpType.diaryHighlightUpdate:
        return 'diary_highlight|$entityId|${op.authorMemberId.trim()}';
      case SyncOpType.spaceMetaUpdate:
        final field = (op.payload['field'] as String?)?.trim() ?? '';
        return 'space_meta|$entityId|$field';
      case SyncOpType.bucketPerspectiveUpsert:
        // 带 linkedPhotoId 的心愿打卡属于 G-Set 并集增量，严禁合并覆盖！
        final linkedPhotoId =
            (op.payload['linkedPhotoId'] as String?)?.trim() ?? '';
        if (linkedPhotoId.isNotEmpty) {
          return null;
        }
        return 'bucket_perspective|$entityId|${op.authorMemberId.trim()}';
      case SyncOpType.capsuleOpen:
        return 'capsule_open|$entityId';
      default:
        return null;
    }
  }
}
