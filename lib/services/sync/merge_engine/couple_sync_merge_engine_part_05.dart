part of '../couple_sync_merge_engine.dart';

extension CoupleSyncMergeEnginePart05 on CoupleSyncMergeEngine {

  MergeApplyResult _applyDiaryAppend(SyncOp op) {
    final entryId = op.entityId.trim();
    if (_diaryById.containsKey(entryId)) {
      // 不可变 Append-Only：同一 entryId 正文与语音绝不覆写，只合并附带回执。
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.duplicateIgnored,
        canonicalEntityId: entryId,
      );
    }

    final rawPhotoId = (op.payload['photoId'] as String?)?.trim() ?? '';
    final canonicalPhotoId = resolveCanonicalPhotoId(rawPhotoId);
    final rawBars = op.payload['waveformBars'];
    final bars = <double>[];
    if (rawBars is List) {
      for (final b in rawBars) {
        if (b is num && b.isFinite) {
          bars.add(b.toDouble().clamp(0.0, 1.0));
        }
      }
    }

    final pending = _pendingDiaryReceipts.remove(entryId);
    final readReceipts = <String, int>{...?pending?.read};
    final listenedReceipts = <String, int>{...?pending?.listened};
    final parsedText = (op.payload['text'] as String?) ?? '';

    final photoForLayer = _photos[canonicalPhotoId];
    final albumIdFromPayload = (op.payload['albumId'] as String?)?.trim() ?? '';
    final resolvedAlbumId = photoForLayer?.albumId.isNotEmpty == true
        ? photoForLayer!.albumId
        : albumIdFromPayload;
    final albumForLayer = resolvedAlbumId.isNotEmpty
        ? _albums[resolvedAlbumId]
        : null;
    final effectiveLayer = _resolveDiaryEffectiveLayer(
      opLayer: op.layer,
      photo: photoForLayer,
      album: albumForLayer,
    );
    _diaryLayers[entryId] = effectiveLayer;

    final pendingHighlight = _pendingDiaryHighlights.remove(entryId);
    var initialHighlights = const <TextHighlightSpan>[];
    var initialHighlightUpdatedAtMs = 0;
    var initialHighlightHlcRaw = '';
    if (pendingHighlight != null && pendingHighlight.memberSlots.isNotEmpty) {
      // 将乱序先到的成员槽位纳入成员状态表，并过滤跨层越权成员槽位后按真实正文统一字素对齐合并。
      final allowedSlots = <String, _DiaryMemberHighlightSlot>{};
      for (final slotEntry in pendingHighlight.memberSlots.entries) {
        final slot = slotEntry.value;
        final isCrossLayerBlocked =
            effectiveLayer != SpaceIsolationLayer.shared &&
            slot.memberId != op.authorMemberId &&
            slot.memberId != '_legacy';
        if (isCrossLayerBlocked) continue;
        allowedSlots[slotEntry.key] = slot;
      }
      if (allowedSlots.isNotEmpty) {
        _diaryHighlightMemberSlots[entryId] = allowedSlots;
        final resolved = _computeMergedDiaryHighlights(
          allowedSlots,
          text: parsedText,
        );
        initialHighlights = resolved.spans;
        initialHighlightUpdatedAtMs = resolved.latestHlc.physicalMs;
        initialHighlightHlcRaw = resolved.latestHlc.serialize();
        _diaryHighlightClocks[entryId] = resolved.latestHlc;
      }
    }

    final rawVoiceCipherSha =
        (op.payload['voiceCipherSha256'] as String?)?.trim().toLowerCase() ??
        '';
    final validVoiceCipherSha = CoupleSyncMergeEngine._isValidSha256Hex64(rawVoiceCipherSha)
        ? rawVoiceCipherSha
        : '';

    _diaryById[entryId] = ExchangeDiaryEntry(
      entryId: entryId,
      photoId: canonicalPhotoId,
      authorMemberId: op.authorMemberId,
      authorDeviceId: op.deviceId,
      createdAtMs:
          (op.payload['createdAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs,
      text: parsedText,
      widgetDelivery: op.payload['widgetDelivery'] == true &&
          effectiveLayer == SpaceIsolationLayer.shared &&
          parsedText == SyncTextSanitizer.sanitizeSingleLine(
            parsedText,
            maxGraphemes: ExchangeDiaryEntry.maxWidgetNoteLength,
          ),
      voiceBlobHash: (op.payload['voiceBlobHash'] as String?)?.trim() ?? '',
      voiceCipherSha256: validVoiceCipherSha,
      voiceDurationMs: (op.payload['voiceDurationMs'] as num?)?.toInt() ?? 0,
      waveformBars: List<double>.unmodifiable(bars),
      readReceipts: Map<String, int>.unmodifiable(readReceipts),
      listenedReceipts: Map<String, int>.unmodifiable(listenedReceipts),
      highlights: initialHighlights,
      highlightsUpdatedAtMs: initialHighlightUpdatedAtMs,
      highlightsHlcRaw: initialHighlightHlcRaw,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: entryId,
    );
  }

  SpaceIsolationLayer _resolveDiaryEffectiveLayer({
    required SpaceIsolationLayer opLayer,
    SyncPhotoRecord? photo,
    SharedAlbumMeta? album,
  }) {
    if (opLayer == SpaceIsolationLayer.personal ||
        photo?.layer == SpaceIsolationLayer.personal ||
        album?.layer == SpaceIsolationLayer.personal) {
      return SpaceIsolationLayer.personal;
    }
    if (opLayer == SpaceIsolationLayer.surpriseDraft ||
        photo?.layer == SpaceIsolationLayer.surpriseDraft ||
        (album != null && album.isSealedSurprise)) {
      return SpaceIsolationLayer.surpriseDraft;
    }
    return SpaceIsolationLayer.shared;
  }

  /// 校验入站/本地 `diaryHighlightUpdate` 是否跨越私享层或未揭晓惊喜盲盒隔离边界。
  bool _isDiaryHighlightCrossLayerBlocked(
    SyncOp op, {
    ExchangeDiaryEntry? existing,
  }) {
    final cleanPhotoId = existing != null && existing.photoId.isNotEmpty
        ? resolveCanonicalPhotoId(existing.photoId)
        : resolveCanonicalPhotoId(
            (op.payload['photoId'] as String?)?.trim() ?? '',
          );
    final photo = cleanPhotoId.isNotEmpty ? _photos[cleanPhotoId] : null;
    final payloadAlbumId = (op.payload['albumId'] as String?)?.trim() ?? '';
    final targetAlbumId = photo != null && photo.albumId.isNotEmpty
        ? photo.albumId
        : payloadAlbumId;
    final album = targetAlbumId.isNotEmpty ? _albums[targetAlbumId] : null;
    final recordedLayer = _diaryLayers[op.entityId.trim()];

    final isNonSharedPhoto =
        photo != null && photo.layer != SpaceIsolationLayer.shared;
    if (isNonSharedPhoto &&
        photo.addedByMemberId.isNotEmpty &&
        op.authorMemberId != photo.addedByMemberId) {
      return true;
    }

    final isNonSharedAlbum =
        album != null &&
        (album.layer == SpaceIsolationLayer.personal || album.isSealedSurprise);
    if (isNonSharedAlbum &&
        album.curatorMemberId.isNotEmpty &&
        op.authorMemberId != album.curatorMemberId) {
      return true;
    }

    if (recordedLayer != null &&
        recordedLayer != SpaceIsolationLayer.shared &&
        existing != null &&
        existing.authorMemberId.isNotEmpty &&
        op.authorMemberId != existing.authorMemberId) {
      return true;
    }

    return false;
  }

  /// 纯确定性合并函数：基于各成员最新槽位计算最终高亮列表与最新 HLC（100% 满足交换律、结合律与字素簇对齐）。
  ({List<TextHighlightSpan> spans, HlcTimestamp latestHlc})
  _computeMergedDiaryHighlights(
    Map<String, _DiaryMemberHighlightSlot> memberSlots, {
    String? text,
  }) {
    final sortedMemberKeys = memberSlots.keys.toList()..sort();
    HlcTimestamp? latestHlc;
    for (final k in sortedMemberKeys) {
      final slot = memberSlots[k]!;
      if (latestHlc == null || slot.hlc > latestHlc) {
        latestHlc = slot.hlc;
      }
    }
    final effectiveLatest =
        latestHlc ??
        const HlcTimestamp(physicalMs: 0, logicalCounter: 0, deviceId: 'none');

    // 过滤被更新的因果后继（baseHlc）或更新的显式全空清空所取代的旧槽位
    final survivingSlots = <_DiaryMemberHighlightSlot>[];
    for (final k in sortedMemberKeys) {
      final slot = memberSlots[k]!;
      var superseded = false;
      for (final ok in sortedMemberKeys) {
        if (ok == k) continue;
        final other = memberSlots[ok]!;
        if (other.baseHlc != null && slot.hlc <= other.baseHlc!) {
          superseded = true;
          break;
        }
        if (other.spans.isEmpty && slot.hlc < other.hlc) {
          superseded = true;
          break;
        }
      }
      if (!superseded && slot.spans.isNotEmpty) {
        survivingSlots.add(slot);
      }
    }

    if (survivingSlots.isEmpty) {
      return (spans: const <TextHighlightSpan>[], latestHlc: effectiveLatest);
    }

    survivingSlots.sort((a, b) => a.hlc.compareTo(b.hlc));

    final entries =
        <({TextHighlightSpan span, HlcTimestamp slotHlc, int order})>[];
    var orderCounter = 0;
    for (final slot in survivingSlots) {
      for (final s in slot.spans) {
        entries.add((span: s, slotHlc: slot.hlc, order: orderCounter++));
      }
    }

    final merged = CoupleSyncMergeEngine._mergeSlotsSweepLine(
      entries,
      text: text,
      maxCount: TextHighlightSpan.maxSpansPerEntry,
    );
    return (spans: merged, latestHlc: effectiveLatest);
  }

  void _evictOldestPendingDiaryHighlightIfNeeded(String incomingEntryId) {
    if (_pendingDiaryHighlights.containsKey(incomingEntryId) ||
        _pendingDiaryHighlights.length < CoupleSyncMergeEngine.maxPendingDiaryHighlightEntries) {
      return;
    }
    String? oldestKey;
    HlcTimestamp? oldestHlc;
    for (final entry in _pendingDiaryHighlights.entries) {
      if (oldestHlc == null || entry.value.latestHlc < oldestHlc) {
        oldestHlc = entry.value.latestHlc;
        oldestKey = entry.key;
      }
    }
    if (oldestKey != null) {
      _pendingDiaryHighlights.remove(oldestKey);
      if (!_diaryById.containsKey(oldestKey)) {
        _diaryHighlightClocks.remove(oldestKey);
        _diaryHighlightMemberSlots.remove(oldestKey);
      }
    }
  }

  /// 合入双人交换日记的莫兰迪选字高亮：
  /// 1. 强拦截已吊销设备与非 `shared` 隔离层跨层越权操作；
  /// 2. 乱序先到时仅暂存未预合并的原始合法 spans（有界容量 256），待正文落位再统一字素对齐，严守 CRDT 交换律；
  /// 3. 按成员分槽支持离线并发无冲突并集 + 重叠按 `(HLC, updatedAtMs)` 裁决 + `baseHlc`/显式清空精确取代。
  MergeApplyResult _applyDiaryHighlightUpdate(SyncOp op) {
    final entryId = op.entityId.trim();
    if (entryId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: entryId,
      );
    }

    if (isDeviceRevoked(op.deviceId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: entryId,
        message: '已拦截来自已吊销设备的交换日记高亮更新',
      );
    }

    final existing = _diaryById[entryId];
    if (_isDiaryHighlightCrossLayerBlocked(op, existing: existing)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: entryId,
        message: '严禁跨私享或未揭晓惊喜盲盒隔离层修改交换日记高亮',
      );
    }

    final memberKey = op.authorMemberId.trim().isNotEmpty
        ? op.authorMemberId.trim()
        : op.deviceId.trim();

    HlcTimestamp? prevGlobalClock = _diaryHighlightClocks[entryId];
    if (prevGlobalClock == null && existing != null) {
      if (existing.highlightsHlcRaw.isNotEmpty) {
        try {
          prevGlobalClock = HlcTimestamp.parse(existing.highlightsHlcRaw);
        } catch (_) {}
      }
      if (prevGlobalClock == null && existing.highlightsUpdatedAtMs > 0) {
        if (op.hlc.physicalMs < existing.highlightsUpdatedAtMs) {
          return MergeApplyResult(
            opId: op.opId,
            outcome: MergeApplyOutcome.staleIgnored,
            canonicalEntityId: entryId,
          );
        }
      }
    }

    final rawSpans = TextHighlightSpan.parseUnmergedRaw(
      op.payload['highlights'],
    );
    HlcTimestamp? parsedBaseHlc;
    final rawBaseHlc = op.payload['baseHlc'];
    if (rawBaseHlc != null) {
      try {
        parsedBaseHlc = HlcTimestamp.fromJson(rawBaseHlc);
      } catch (_) {
        parsedBaseHlc = null;
      }
    }

    final incomingSlot = _DiaryMemberHighlightSlot(
      memberId: memberKey,
      spans: rawSpans,
      hlc: op.hlc,
      baseHlc: parsedBaseHlc,
    );

    if (existing == null) {
      _evictOldestPendingDiaryHighlightIfNeeded(entryId);
      final prevPending = _pendingDiaryHighlights[entryId];
      final nextSlots = Map<String, _DiaryMemberHighlightSlot>.from(
        prevPending?.memberSlots ?? const <String, _DiaryMemberHighlightSlot>{},
      );
      final prevMemberSlot = nextSlots[memberKey];
      if (prevMemberSlot != null && op.hlc <= prevMemberSlot.hlc) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.staleIgnored,
          canonicalEntityId: entryId,
        );
      }
      final beforeEffective = prevPending != null
          ? _computeMergedDiaryHighlights(prevPending.memberSlots)
          : null;
      nextSlots[memberKey] = incomingSlot;
      final afterEffective = _computeMergedDiaryHighlights(nextSlots);

      _pendingDiaryHighlights[entryId] = _PendingDiaryHighlightSlot(
        memberSlots: nextSlots,
        latestHlc: afterEffective.latestHlc,
      );
      _diaryHighlightClocks[entryId] = afterEffective.latestHlc;

      final unchangedOldOp =
          prevGlobalClock != null &&
          op.hlc <= prevGlobalClock &&
          beforeEffective != null &&
          listEquals(beforeEffective.spans, afterEffective.spans);
      return MergeApplyResult(
        opId: op.opId,
        outcome: unchangedOldOp
            ? MergeApplyOutcome.staleIgnored
            : MergeApplyOutcome.applied,
        canonicalEntityId: entryId,
      );
    }

    final memberSlots = _diaryHighlightMemberSlots.putIfAbsent(
      entryId,
      () => <String, _DiaryMemberHighlightSlot>{},
    );
    if (memberSlots.isEmpty && existing.highlights.isNotEmpty) {
      final seedHlc =
          prevGlobalClock ??
          HlcTimestamp(
            physicalMs: existing.highlightsUpdatedAtMs,
            logicalCounter: 0,
            deviceId: existing.authorDeviceId.isNotEmpty
                ? existing.authorDeviceId
                : 'legacy',
          );
      memberSlots['_legacy'] = _DiaryMemberHighlightSlot(
        memberId: '_legacy',
        spans: existing.highlights,
        hlc: seedHlc,
      );
    }

    final prevMemberSlot = memberSlots[memberKey];
    if (prevMemberSlot != null && op.hlc <= prevMemberSlot.hlc) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: entryId,
      );
    }

    final beforeSpans = existing.highlights;
    memberSlots[memberKey] = incomingSlot;
    final merged = _computeMergedDiaryHighlights(
      memberSlots,
      text: existing.text,
    );

    _diaryHighlightClocks[entryId] = merged.latestHlc;
    final nextUpdatedMs = merged.latestHlc.physicalMs;
    final nextHlcRaw = merged.latestHlc.serialize();
    final spansChanged = !listEquals(beforeSpans, merged.spans);
    final clockAdvanced =
        prevGlobalClock == null || merged.latestHlc > prevGlobalClock;

    _diaryById[entryId] = existing.copyWith(
      highlights: merged.spans,
      highlightsUpdatedAtMs: nextUpdatedMs,
      highlightsHlcRaw: nextHlcRaw,
    );

    if (!spansChanged && !clockAdvanced) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: entryId,
      );
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: entryId,
    );
  }

  MergeApplyResult _applyDiaryReceiptAck(SyncOp op) {
    final entryId = op.entityId.trim();
    final kind = (op.payload['receiptKind'] as String?)?.trim() ?? 'read';
    final ackedAtMs =
        (op.payload['ackedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final memberId = op.authorMemberId;

    final existing = _diaryById[entryId];
    if (existing == null) {
      // 乱序保护：回执比日记正文先到，先缓存在 pending 池中待日记到达后合入。
      final pending = _pendingDiaryReceipts.putIfAbsent(
        entryId,
        _PendingDiaryReceipts.new,
      );
      if (kind == 'listened') {
        final prev = pending.listened[memberId] ?? 0;
        if (ackedAtMs > prev) pending.listened[memberId] = ackedAtMs;
      } else {
        final prev = pending.read[memberId] ?? 0;
        if (ackedAtMs > prev) pending.read[memberId] = ackedAtMs;
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.applied,
        canonicalEntityId: entryId,
      );
    }

    if (kind == 'listened') {
      final next = Map<String, int>.from(existing.listenedReceipts);
      final prev = next[memberId] ?? 0;
      if (ackedAtMs > prev) {
        next[memberId] = ackedAtMs;
        _diaryById[entryId] = existing.copyWith(listenedReceipts: next);
      }
    } else {
      final next = Map<String, int>.from(existing.readReceipts);
      final prev = next[memberId] ?? 0;
      if (ackedAtMs > prev) {
        next[memberId] = ackedAtMs;
        _diaryById[entryId] = existing.copyWith(readReceipts: next);
      }
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: entryId,
    );
  }

  MergeApplyResult _applyPinNoteUpsert(SyncOp op) {
    final noteId = op.entityId.trim();
    if (noteId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }
    if (isDeviceRevoked(op.deviceId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: noteId,
        message: '已拦截来自已吊销设备的图钉批注操作',
      );
    }

    final prevClock = _pinNoteClocks[noteId];
    final existing = _pinNotes[noteId];

    // 已阅集合始终做并集（即使文本更新较旧也不丢已阅状态）。
    final mergedReaders = <String>{
      ...?existing?.readByMemberIds,
      if (op.payload['readByMemberId'] is String)
        (op.payload['readByMemberId'] as String).trim(),
    }..removeWhere((s) => s.isEmpty);

    // R1-S-10：强校验作者归属，严禁跨作者篡改已有图钉正文或位置（仅放行纯已阅回执并集）。
    if (existing != null &&
        existing.authorMemberId.isNotEmpty &&
        op.authorMemberId.trim() != existing.authorMemberId) {
      final hasReadReceipt =
          op.payload['readByMemberId'] is String &&
          (op.payload['readByMemberId'] as String).trim().isNotEmpty;
      final incomingRawText = op.payload['text'] as String?;
      final sanitizedIncoming = incomingRawText == null
          ? null
          : SyncTextSanitizer.sanitizeSingleLine(
              incomingRawText,
              maxGraphemes: PhotoPinNote.maxTextLength,
            );
      final triesToMutateText =
          sanitizedIncoming != null && sanitizedIncoming != existing.text;
      final triesToMutatePos =
          (op.payload['normalizedX'] is num &&
              ((op.payload['normalizedX'] as num).toDouble().clamp(0.0, 1.0) -
                          existing.clampedX)
                      .abs() >
                  1e-6) ||
          (op.payload['normalizedY'] is num &&
              ((op.payload['normalizedY'] as num).toDouble().clamp(0.0, 1.0) -
                          existing.clampedY)
                      .abs() >
                  1e-6);
      if (triesToMutateText || triesToMutatePos || !hasReadReceipt) {
        _securityBlockedCount += 1;
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedBySecurityGuard,
          canonicalEntityId: noteId,
          message: '严禁跨作者篡改伴侣署名的图钉批注',
        );
      }
      if (mergedReaders.length != existing.readByMemberIds.length) {
        _pinNotes[noteId] = existing.copyWith(readByMemberIds: mergedReaders);
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.applied,
          canonicalEntityId: noteId,
        );
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }

    if (prevClock != null && op.hlc <= prevClock) {
      if (existing != null &&
          mergedReaders.length != existing.readByMemberIds.length) {
        _pinNotes[noteId] = existing.copyWith(readByMemberIds: mergedReaders);
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }

    final rawPhotoId =
        (op.payload['photoId'] as String?)?.trim() ?? existing?.photoId ?? '';
    final canonicalPhotoId = resolveCanonicalPhotoId(rawPhotoId);

    // R1-S-10：单张照片活跃图钉硬上限 32 枚，防止远端无限刷屏 DoS。
    if (existing == null || existing.isDeleted) {
      var activeCount = 0;
      for (final n in _pinNotes.values) {
        if (!n.isDeleted &&
            resolveCanonicalPhotoId(n.photoId) == canonicalPhotoId) {
          activeCount += 1;
        }
      }
      if (activeCount >= CoupleSyncMergeEngine.maxPinNotesPerPhoto) {
        _securityBlockedCount += 1;
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedBySecurityGuard,
          canonicalEntityId: noteId,
          message: '单张照片图钉批注已达 ${CoupleSyncMergeEngine.maxPinNotesPerPhoto} 枚安全上限',
        );
      }
    }

    final rawText = (op.payload['text'] as String?) ?? existing?.text ?? '';
    final sanitizedText = SyncTextSanitizer.sanitizeSingleLine(
      rawText,
      maxGraphemes: PhotoPinNote.maxTextLength,
    );
    if (existing == null && sanitizedText.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }

    final nx = (op.payload['normalizedX'] as num?)?.toDouble() ??
        existing?.normalizedX ??
        0.5;
    final ny = (op.payload['normalizedY'] as num?)?.toDouble() ??
        existing?.normalizedY ??
        0.5;

    _pinNotes[noteId] = PhotoPinNote(
      noteId: noteId,
      photoId: canonicalPhotoId,
      authorMemberId: existing?.authorMemberId.isNotEmpty == true
          ? existing!.authorMemberId
          : op.authorMemberId,
      normalizedX: nx.isFinite ? nx.clamp(0.0, 1.0).toDouble() : 0.5,
      normalizedY: ny.isFinite ? ny.clamp(0.0, 1.0).toDouble() : 0.5,
      text: sanitizedText,
      createdAtMs:
          existing?.createdAtMs ??
          ((op.payload['createdAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs),
      updatedAtMs: op.hlc.physicalMs,
      colorTag:
          (op.payload['colorTag'] as String?) ??
          existing?.colorTag ??
          'warm_gold',
      isDeleted: false,
      readByMemberIds: mergedReaders,
    );
    _pinNoteClocks[noteId] = op.hlc;

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: noteId,
    );
  }

  MergeApplyResult _applyPinNoteDelete(SyncOp op) {
    final noteId = op.entityId.trim();
    if (noteId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }
    if (isDeviceRevoked(op.deviceId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: noteId,
        message: '已拦截来自已吊销设备的图钉删除操作',
      );
    }
    final existing = _pinNotes[noteId];
    // R1-S-10：禁止跨作者擅自删除伴侣署名的图钉批注。
    if (existing != null &&
        existing.authorMemberId.isNotEmpty &&
        op.authorMemberId.trim().isNotEmpty &&
        op.authorMemberId.trim() != existing.authorMemberId) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: noteId,
        message: '严禁跨作者删除伴侣署名的图钉批注',
      );
    }
    final prevClock = _pinNoteClocks[noteId];
    if (prevClock != null && op.hlc <= prevClock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }

    _pinNotes[noteId] = PhotoPinNote(
      noteId: noteId,
      photoId: existing?.photoId ??
          resolveCanonicalPhotoId((op.payload['photoId'] as String?) ?? ''),
      authorMemberId: existing?.authorMemberId ?? op.authorMemberId,
      normalizedX: existing?.normalizedX ?? 0.5,
      normalizedY: existing?.normalizedY ?? 0.5,
      text: existing?.text ?? '',
      createdAtMs: existing?.createdAtMs ?? op.hlc.physicalMs,
      updatedAtMs: op.hlc.physicalMs,
      colorTag: existing?.colorTag ?? 'warm_gold',
      isDeleted: true,
      readByMemberIds: existing?.readByMemberIds ?? const <String>{},
    );
    _pinNoteClocks[noteId] = op.hlc;

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: noteId,
    );
  }

  MergeApplyResult _applyCoTriageCreate(SyncOp op) {
    final sessionId = op.entityId.trim();
    final albumId = (op.payload['albumId'] as String?)?.trim() ?? '';
    final rawIds = op.payload['photoIds'];
    final incomingIds = <String>[];
    if (rawIds is List) {
      for (final item in rawIds) {
        final s = resolveCanonicalPhotoId(item?.toString() ?? '');
        if (s.isNotEmpty) incomingIds.add(s);
      }
    }

    final existing = _coTriageSessions[sessionId];
    final mergedPhotoIds = <String>{
      ...?existing?.photoIds,
      ...incomingIds,
    }.toList()
      ..sort();

    _coTriageSessions[sessionId] = CoTriageSession(
      sessionId: sessionId,
      albumId: albumId.isNotEmpty ? albumId : (existing?.albumId ?? ''),
      photoIds: List<String>.unmodifiable(mergedPhotoIds),
      createdByMemberId: existing?.createdByMemberId.isNotEmpty == true
          ? existing!.createdByMemberId
          : op.authorMemberId,
      createdAtMs: CoupleSyncMergeEngine._minNonZero(
        existing?.createdAtMs ?? 0,
        (op.payload['createdAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs,
      ),
      closedAtMs: existing?.closedAtMs,
      revealOnlyWhenBothVoted:
          (op.payload['revealOnlyWhenBothVoted'] as bool?) ??
          existing?.revealOnlyWhenBothVoted ??
          true,
      votes: existing?.votes ?? const <String, Map<String, CoTriageVote>>{},
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: sessionId,
    );
  }

  MergeApplyResult _applyCoTriageVote(SyncOp op) {
    final sessionId = op.entityId.trim();
    final photoId = resolveCanonicalPhotoId(
      (op.payload['photoId'] as String?)?.trim() ?? '',
    );
    if (photoId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: sessionId,
      );
    }

    final memberId = op.authorMemberId;
    final bool isRetract =
        op.payload['retract'] == true ||
        (op.payload['vote']?.toString().trim() ?? '') == 'retract';
    final slotKey = '$photoId|$memberId';
    final clocks = _coTriageVoteClocks.putIfAbsent(
      sessionId,
      () => <String, HlcTimestamp>{},
    );
    final prevClock = clocks[slotKey];
    if (prevClock != null && op.hlc <= prevClock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: sessionId,
      );
    }
    clocks[slotKey] = op.hlc;

    final existing =
        _coTriageSessions[sessionId] ??
        CoTriageSession(
          sessionId: sessionId,
          albumId: (op.payload['albumId'] as String?)?.trim() ?? '',
          photoIds: <String>[photoId],
          createdByMemberId: memberId,
          createdAtMs: op.hlc.physicalMs,
        );

    final nextPhotoIds = <String>{...existing.photoIds, photoId}.toList()
      ..sort();
    final nextVotes = <String, Map<String, CoTriageVote>>{
      for (final e in existing.votes.entries)
        e.key: Map<String, CoTriageVote>.from(e.value),
    };
    if (isRetract) {
      final existingPhotoVotes = nextVotes[photoId];
      if (existingPhotoVotes != null) {
        existingPhotoVotes.remove(memberId);
        if (existingPhotoVotes.isEmpty) {
          nextVotes.remove(photoId);
        }
      }
    } else {
      final vote = CoTriageVote.fromStorage(op.payload['vote']?.toString());
      final photoVotes = nextVotes.putIfAbsent(
        photoId,
        () => <String, CoTriageVote>{},
      );
      photoVotes[memberId] = vote;
    }

    _coTriageSessions[sessionId] = existing.copyWith(
      photoIds: nextPhotoIds,
      votes: nextVotes,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: sessionId,
    );
  }

  MergeApplyResult _applyCoTriageClose(SyncOp op) {
    final sessionId = op.entityId.trim();
    final closedAt =
        (op.payload['closedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final existing = _coTriageSessions[sessionId];
    if (existing == null) {
      _coTriageSessions[sessionId] = CoTriageSession(
        sessionId: sessionId,
        albumId: (op.payload['albumId'] as String?)?.trim() ?? '',
        photoIds: const <String>[],
        createdByMemberId: op.authorMemberId,
        createdAtMs: closedAt,
        closedAtMs: closedAt,
      );
    } else {
      final mergedClosed = existing.closedAtMs == null
          ? closedAt
          : (closedAt > existing.closedAtMs! ? closedAt : existing.closedAtMs);
      _coTriageSessions[sessionId] = existing.copyWith(
        closedAtMs: mergedClosed,
      );
    }
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: sessionId,
    );
  }

  MergeApplyResult _applyBucketPerspectiveUpsert(SyncOp op) {
    final bucketItemId = op.entityId.trim();
    final memberId = op.authorMemberId;
    final noteText = (op.payload['note'] as String?) ?? '';
    final moodTag = (op.payload['moodTag'] as String?) ?? '';
    final completed = (op.payload['completed'] as bool?) ?? true;
    final linkedPhoto = resolveCanonicalPhotoId(
      (op.payload['linkedPhotoId'] as String?)?.trim() ?? '',
    );

    final existing =
        _bucketRecords[bucketItemId] ??
        BucketDualPerspectiveRecord(bucketItemId: bucketItemId);

    final clocks = _bucketNoteClocks.putIfAbsent(
      bucketItemId,
      () => <String, HlcTimestamp>{},
    );
    final prevClock = clocks[memberId];

    final nextNotes = Map<String, BucketMemberNote>.from(
      existing.notesByMember,
    );
    if (prevClock == null || op.hlc > prevClock) {
      clocks[memberId] = op.hlc;
      if (noteText.isNotEmpty || moodTag.isNotEmpty) {
        final rawNoteUpdatedAt =
            (op.payload['noteUpdatedAtMs'] as num?)?.toInt();
        final noteUpdatedAtMs =
            (rawNoteUpdatedAt != null && rawNoteUpdatedAt > 0)
            ? rawNoteUpdatedAt
            : op.hlc.physicalMs;
        nextNotes[memberId] = BucketMemberNote(
          memberId: memberId,
          note: noteText,
          updatedAtMs: noteUpdatedAtMs,
          moodTag: moodTag,
        );
      }
    }

    final nextCompletedBy = <String>{
      ...existing.completedByMemberIds,
      if (completed) memberId,
    };
    final nextLinkedPhotos = <String>{
      ...existing.linkedPhotoIds,
      if (linkedPhoto.isNotEmpty) linkedPhoto,
    };
    final incomingCompletedAt = completed
        ? ((op.payload['completedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs)
        : 0;
    final mergedCompletedAt = existing.completedAtMs == null
        ? (incomingCompletedAt > 0 ? incomingCompletedAt : null)
        : (incomingCompletedAt > 0 &&
                  incomingCompletedAt < existing.completedAtMs!
              ? incomingCompletedAt
              : existing.completedAtMs);

    _bucketRecords[bucketItemId] = BucketDualPerspectiveRecord(
      bucketItemId: bucketItemId,
      completedByMemberIds: Set<String>.unmodifiable(nextCompletedBy),
      completedAtMs: mergedCompletedAt,
      notesByMember: Map<String, BucketMemberNote>.unmodifiable(nextNotes),
      linkedPhotoIds: Set<String>.unmodifiable(nextLinkedPhotos),
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: bucketItemId,
    );
  }

  MergeApplyResult _applyCapsuleDeliver(SyncOp op) {
    final capsuleId = op.entityId.trim();
    final existing = _capsules[capsuleId];
    final incomingTitle = (op.payload['title'] as String?) ?? '一封未拆封的火漆来信';
    final incomingUnlockAt = (op.payload['unlockAtMs'] as num?)?.toInt() ?? 0;
    final incomingCreatedAt =
        (op.payload['createdAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final incomingSealed =
        (op.payload['sealedCiphertextB64'] as String?) ?? '';
    if (existing != null) {
      // 乱序容错：若 capsuleOpen 早于 capsuleDeliver 到达并建了空壳占位，则补全密文与元数据并保留已拆封态。
      final needsHydrate =
          existing.sealedCiphertextB64.isEmpty &&
          (incomingSealed.isNotEmpty ||
              existing.senderMemberId.isEmpty ||
              existing.title.isEmpty);
      if (!needsHydrate) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.duplicateIgnored,
          canonicalEntityId: capsuleId,
        );
      }
      _capsules[capsuleId] = RemoteTimeCapsuleNotice(
        capsuleId: capsuleId,
        senderMemberId: existing.senderMemberId.isNotEmpty
            ? existing.senderMemberId
            : op.authorMemberId,
        title: existing.title.isNotEmpty ? existing.title : incomingTitle,
        unlockAtMs: existing.unlockAtMs > 0
            ? existing.unlockAtMs
            : incomingUnlockAt,
        createdAtMs: incomingCreatedAt > 0
            ? incomingCreatedAt
            : existing.createdAtMs,
        sealedCiphertextB64: incomingSealed,
        isOpened: existing.isOpened,
        openedAtMs: existing.openedAtMs,
        openedByMemberId: existing.openedByMemberId,
      );
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.applied,
        canonicalEntityId: capsuleId,
      );
    }
    _capsules[capsuleId] = RemoteTimeCapsuleNotice(
      capsuleId: capsuleId,
      senderMemberId: op.authorMemberId,
      title: incomingTitle,
      unlockAtMs: incomingUnlockAt,
      createdAtMs: incomingCreatedAt,
      sealedCiphertextB64: incomingSealed,
    );
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: capsuleId,
    );
  }

  MergeApplyResult _applyCapsuleOpen(SyncOp op) {
    final capsuleId = op.entityId.trim();
    final existing = _capsules[capsuleId];
    if (existing != null && existing.isOpened) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.duplicateIgnored,
        canonicalEntityId: capsuleId,
      );
    }
    final openedAt =
        (op.payload['openedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    if (existing == null) {
      _capsules[capsuleId] = RemoteTimeCapsuleNotice(
        capsuleId: capsuleId,
        senderMemberId: (op.payload['senderMemberId'] as String?) ?? '',
        title: (op.payload['title'] as String?) ?? '',
        unlockAtMs: 0,
        createdAtMs: openedAt,
        isOpened: true,
        openedAtMs: openedAt,
        openedByMemberId: op.authorMemberId,
      );
    } else {
      final mergedOpenedAt = existing.openedAtMs == null
          ? openedAt
          : (openedAt < existing.openedAtMs! ? openedAt : existing.openedAtMs);
      _capsules[capsuleId] = existing.copyWith(
        isOpened: true,
        openedAtMs: mergedOpenedAt,
        openedByMemberId: existing.openedByMemberId ?? op.authorMemberId,
      );
    }
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: capsuleId,
    );
  }

  /// V11.2 合并同成员多设备公告（强制归属 authorMemberId 且单成员严格 <= 5 台设备）。
  MergeApplyResult _applyDeviceAnnounce(SyncOp op) {
    final memberId = op.authorMemberId.trim();
    final payloadMemberId = (op.payload['memberId'] as String?)?.trim() ?? '';
    if (memberId.isEmpty ||
        (payloadMemberId.isNotEmpty && payloadMemberId != memberId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: op.entityId,
        message: '设备公告归属成员与操作作者不匹配',
      );
    }
    final deviceId = op.entityId.trim().isNotEmpty
        ? op.entityId.trim()
        : ((op.payload['deviceId'] as String?)?.trim() ?? '');
    if (deviceId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
      );
    }

    // V11.2 吊销永久不可逆墓碑：禁止已吊销设备借递增 HLC 重新 deviceAnnounce 复活。
    if (isDeviceRevoked(deviceId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: deviceId,
        message: '该设备已被永久吊销，禁止重新公告复活',
      );
    }

    // 防止跨成员 deviceId 冲突抢注。
    for (final entry in _memberDevices.entries) {
      if (entry.key != memberId && entry.value.containsKey(deviceId)) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedBySecurityGuard,
          canonicalEntityId: deviceId,
          message: '设备标识已归属其他成员，禁止跨成员抢注',
        );
      }
    }

    final devClocks = _memberDeviceClocks.putIfAbsent(
      memberId,
      () => <String, HlcTimestamp>{},
    );
    final prevClock = devClocks[deviceId];
    if (prevClock != null && op.hlc <= prevClock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
      );
    }

    final devicesMap = _memberDevices.putIfAbsent(
      memberId,
      () => <String, SyncDevice>{},
    );
    final seededIds = _seededMemberDeviceIds[memberId] ?? const <String>{};
    final activeDeviceIds = <String>{
      ...devicesMap.keys,
      for (final id in seededIds)
        if (!isDeviceRevoked(id)) id,
    };
    if (!activeDeviceIds.contains(deviceId) &&
        activeDeviceIds.length >= CoupleMember.maxDevicesPerMember) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
        message: '单成员最多授权 ${CoupleMember.maxDevicesPerMember} 台设备',
      );
    }

    final deviceName = (op.payload['deviceName'] as String?)?.trim() ?? '';
    final formFactor = DeviceFormFactor.fromStorage(
      op.payload['formFactor'] as String?,
    );
    final pubKey = (op.payload['publicKeyB64'] as String?)?.trim() ?? '';
    final addedAtMs =
        (op.payload['addedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final appVersion =
        (op.payload['appVersion'] as String?)?.trim().isNotEmpty == true
        ? (op.payload['appVersion'] as String).trim()
        : '11.2.0';

    devicesMap[deviceId] = SyncDevice(
      deviceId: deviceId,
      memberId: memberId,
      deviceName: deviceName.isNotEmpty ? deviceName : 'Ta 的${formFactor.label}',
      formFactor: formFactor,
      publicKeyB64: pubKey,
      addedAtMs: addedAtMs,
      lastSeenAtMs: op.hlc.physicalMs,
      isCurrentDevice: false,
      isOnline: true,
      appVersion: appVersion,
    );
    devClocks[deviceId] = op.hlc;

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: deviceId,
    );
  }

  /// V11.2 合并同成员移除/吊销授权设备操作。
  MergeApplyResult _applyDeviceRevoke(SyncOp op) {
    final memberId = op.authorMemberId.trim();
    final payloadMemberId = (op.payload['memberId'] as String?)?.trim() ?? '';
    if (memberId.isEmpty ||
        (payloadMemberId.isNotEmpty && payloadMemberId != memberId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: op.entityId,
        message: '设备吊销归属成员与操作作者不匹配',
      );
    }
    final deviceId = op.entityId.trim().isNotEmpty
        ? op.entityId.trim()
        : ((op.payload['deviceId'] as String?)?.trim() ?? '');
    if (deviceId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
      );
    }

    final revokeClocks = _revokedDeviceClocks.putIfAbsent(
      memberId,
      () => <String, HlcTimestamp>{},
    );
    final prevRevoke = revokeClocks[deviceId];
    if (prevRevoke != null && op.hlc <= prevRevoke) {
      // 确保已被移除且不因失窃设备时钟超前而失效。
      _memberDevices[memberId]?.remove(deviceId);
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
      );
    }

    // 安全优先：合法吊销永久胜过任何时钟超前的 deviceAnnounce。
    revokeClocks[deviceId] = op.hlc;
    _memberDevices[memberId]?.remove(deviceId);

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: deviceId,
    );
  }
}
