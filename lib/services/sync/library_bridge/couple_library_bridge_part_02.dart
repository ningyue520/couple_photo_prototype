part of '../couple_library_bridge.dart';

extension CoupleLibraryBridgePart02 on CoupleLibraryBridge {
  Set<String> _collectProtectedExternalVoiceFileNames() {
    final result = <String>{
      ...coupleSpaceStore.allReferencedExchangeVoiceFileNames,
    };
    final rStore = ritualsStore;
    if (rStore != null) {
      result.addAll(rStore.allCapsuleVoiceFileNames);
    }
    return result;
  }

  String? _extractDeliverableExchangeDiaryVoiceFileName(
    ExchangeDiaryEntry entry,
  ) {
    final raw = entry.voiceBlobHash.trim();
    if (raw.isEmpty) return null;
    if (!VoiceNoteAttachment.isValidFileName(raw) ||
        CoupleLibraryBridge._isVaultPath(raw) ||
        CoupleLibraryBridge._isUnsafeText(raw)) {
      return null;
    }
    final layer = coupleSpaceStore.mergeEngine.diaryLayerById(entry.entryId);
    if (layer == SpaceIsolationLayer.personal ||
        layer == SpaceIsolationLayer.surpriseDraft) {
      return null;
    }
    if (!coupleSpaceStore.isPhotoDeliverableToPartner(photoId: entry.photoId)) {
      return null;
    }
    return raw;
  }

  Future<void> _handleMissingSyncBlobWithTier(
    String blobKey,
    bool preferOriginal,
  ) async {
    if (_disposed) return;
    if (!coupleSpaceStore.isLoaded) await pendingCoupleStateLoad?.call();
    if (_disposed || !coupleSpaceStore.isPaired) return;
    final cleanKey = blobKey.trim().toLowerCase();
    if (cleanKey.isEmpty || CoupleLibraryBridge._isUnsafeText(cleanKey)) return;
    final tier = preferOriginal
        ? SyncBlobTier.original
        : SyncBlobTier.thumbnail;
    final dedupKey = '$cleanKey:${tier.storageValue}';
    final pending = _inFlightPhotoBlobDownloads.putIfAbsent(dedupKey, () async {
      await ensureSyncedPhotoBlobLocal(blobKey: cleanKey, tier: tier);
    });
    try {
      await pending;
    } catch (_) {
      // The image remains unavailable and can be requested again.
    } finally {
      if (identical(_inFlightPhotoBlobDownloads[dedupKey], pending)) {
        _inFlightPhotoBlobDownloads.remove(dedupKey);
      }
    }
  }

  ({int keyVersion, String? photoHash})? _authorizeStagedCommit(
    String space,
    String hash,
    SyncBlobTier tier, {
    int? expectedKeyVersion,
  }) {
    if (!_isCurrentSpace(space) || !coupleSpaceStore.isPaired) return null;
    if (expectedKeyVersion != null &&
        coupleSpaceStore.space.spaceKeyVersion != expectedKeyVersion) {
      return null;
    }
    final normalized = hash.trim().toLowerCase();
    final myId = coupleSpaceStore.myMemberId.trim();
    for (final record in coupleSpaceStore.mergeEngine.mediaRecords) {
      final matches = tier == SyncBlobTier.motion
          ? record.motionBlobHash == normalized && _pendingMotion.containsKey(
              '$space:${record.photoId}:${record.sha256}:$normalized')
          : record.sha256 == normalized ||
              CoupleSpaceStore.canonicalChunkBlobHash(record.photoId) ==
                  normalized ||
              record.aliasPhotoIds.any(
                (alias) =>
                    CoupleSpaceStore.canonicalChunkBlobHash(alias) ==
                    normalized,
              ) ||
              (tier == SyncBlobTier.thumbnail &&
                  record.thumbBlobHash == normalized) ||
              (tier == SyncBlobTier.original &&
                  record.originalBlobHash == normalized);
      if (matches && _visibleMotionRecord(record) && record.isVisibleTo(myId)) {
        return (
          keyVersion: coupleSpaceStore.space.spaceKeyVersion,
          photoHash: tier == SyncBlobTier.motion ? record.sha256 : null,
        );
      }
    }
    return null;
  }

  void _registerStagedPhoto(String hash, SyncBlobTier tier, String path) {
    if (_disposed || tier == SyncBlobTier.motion) return;
    PhotoImageProviders.registerSyncBlobFile(hash, path, isOriginal: tier == SyncBlobTier.original);
    libraryStore.notifySyncedMediaUpdated();
    if (tier == SyncBlobTier.original) _originalReady(hash);
  }

  Future<void> _persistInboundEncryptedBlob(InboundLanBlobPacket packet) async {
    if (_disposed || !coupleSpaceStore.isPaired) return;
    if (packet.tier == SyncBlobTier.motion || !_isCurrentSpace(packet.spaceId)) return;
    final cleanHash = packet.blobHash.trim();
    if (cleanHash.isEmpty ||
        packet.encryptedBytes.length < 28 ||
        packet.encryptedBytes.length >
            CoupleLibraryBridge._maxInboundBlobBytes) {
      return;
    }
    final bool validHash = packet.tier == SyncBlobTier.voiceNote
        ? (VoiceNoteAttachment.isValidFileName(cleanHash) ||
              LanAddressGuard.isValidBlobHash(cleanHash.toLowerCase()))
        : LanAddressGuard.isValidBlobHash(cleanHash);
    if (!validHash) return;

    if (packet.tier != SyncBlobTier.voiceNote) {
      final normalizedBlobHash = cleanHash.toLowerCase();
      final sourceSpace = coupleSpaceStore.space.spaceId.trim();
      final sourceKeyVersion = coupleSpaceStore.space.spaceKeyVersion;
      final linkedRecord = _findSyncedRecordByBlobKey(normalizedBlobHash);
      if (!_isDownloadedPhotoStillAuthorized(
        sourceSpace: sourceSpace,
        sourceKeyVersion: sourceKeyVersion,
        blobHash: normalizedBlobHash,
        tier: packet.tier,
        linkedPhotoId: linkedRecord?.photoId,
      )) {
        return;
      }
      final nativePersistedPath = await coupleSpaceStore
          .decryptAndPersistMediaBlob(
            blobHash: normalizedBlobHash,
            tier: CoupleLibraryBridge._nativeWireTier(packet.tier),
            encryptedBytes: packet.encryptedBytes,
            verifyOriginalSha256: packet.tier == SyncBlobTier.original,
          );
      if (nativePersistedPath != null && nativePersistedPath.isNotEmpty) {
        if (!_isDownloadedPhotoStillAuthorized(
          sourceSpace: sourceSpace,
          sourceKeyVersion: sourceKeyVersion,
          blobHash: normalizedBlobHash,
          tier: packet.tier,
          linkedPhotoId: linkedRecord?.photoId,
        )) {
          _deleteUnauthorizedPersistedFile(nativePersistedPath);
          return;
        }
        PhotoImageProviders.registerSyncBlobFile(
          normalizedBlobHash,
          nativePersistedPath,
          isOriginal: packet.tier == SyncBlobTier.original,
        );
        libraryStore.notifySyncedMediaUpdated();
        if (packet.tier == SyncBlobTier.original) _originalReady(normalizedBlobHash);
        return;
      }
    }

    final String effectiveDecryptHash =
        packet.tier == SyncBlobTier.voiceNote &&
            LanAddressGuard.isValidBlobHash(cleanHash.toLowerCase())
        ? cleanHash.toLowerCase()
        : cleanHash;
    var plain = await coupleSpaceStore.decryptMediaBlob(
      blobHash: effectiveDecryptHash,
      encryptedBytes: packet.encryptedBytes,
    );
    String? mappedVoiceFileName;
    if (packet.tier == SyncBlobTier.voiceNote) {
      if (VoiceNoteAttachment.isValidFileName(cleanHash)) {
        mappedVoiceFileName = cleanHash;
      } else {
        mappedVoiceFileName = _voiceFileNameByBlobHash[cleanHash.toLowerCase()];
        if (mappedVoiceFileName != null && (plain == null || plain.isEmpty)) {
          plain = await coupleSpaceStore.decryptMediaBlob(
            blobHash: mappedVoiceFileName,
            encryptedBytes: packet.encryptedBytes,
          );
        }
      }
    }
    Future<void> retryInvalid() async {
      final transport = coupleSpaceStore.activeTransport;
      if (!_disposed && transport is LanRealtimeTransport && packet.spaceId == coupleSpaceStore.space.spaceId) {
        await transport.retryInvalidStagedBlob(cleanHash, packet.tier);
      }
    }
    if (plain == null || plain.isEmpty) {
      await retryInvalid();
      return;
    }

    if (packet.tier == SyncBlobTier.voiceNote) {
      if (_isCurrentSpace(packet.spaceId) &&
          mappedVoiceFileName != null &&
          VoiceNoteAttachment.isValidFileName(mappedVoiceFileName)) {
        final saved = await VoiceNoteService.instance.writeVoiceFileBytes(
          mappedVoiceFileName,
          plain,
        );
        if (!saved) await retryInvalid();
      }
      return;
    }

    final normalizedBlobHash = cleanHash.toLowerCase();
    final contentSha256 = SyncCryptoHelper.sha256BytesHex(plain);
    if (packet.tier == SyncBlobTier.original &&
        contentSha256 != normalizedBlobHash) {
      await retryInvalid();
      return;
    }
    try {
      final raw = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>('writeSyncBlob', <String, Object?>{
            'spaceId': coupleSpaceStore.space.spaceId,
            'blobHash': normalizedBlobHash,
            'tier': CoupleLibraryBridge._nativeWireTier(packet.tier),
            'contentSha256': contentSha256,
            'bytes': plain,
          });
      final localPath = (raw?['path'] as String?)?.trim() ?? '';
      if (localPath.isNotEmpty) {
        PhotoImageProviders.registerSyncBlobFile(
          normalizedBlobHash,
          localPath,
          isOriginal: packet.tier == SyncBlobTier.original,
        );
        libraryStore.notifySyncedMediaUpdated();
        if (packet.tier == SyncBlobTier.original) _originalReady(normalizedBlobHash);
      }
    } on MissingPluginException {
      // 纯 Dart 无插件环境安全忽略
    } on PlatformException catch (e) {
      DiagnosticLogService.instance.record(
        module: 'sync_bridge',
        action: 'write_sync_blob',
        code: e.code,
      );
    } catch (e) {
      DiagnosticLogService.instance.record(
        module: 'sync_bridge',
        action: 'write_sync_blob',
        code: e.runtimeType.toString(),
      );
    }
  }

  /// 校验对端请求的 `blobHash` 是否属于当前活跃公开图库中已处于 `shared` 隔离层的资源，
  /// 严格拦截任何来自 `personal` 私享相册、未揭晓 `surpriseDraft` 盲盒、回收站或暗室的拉取请求。
  PhotoItem? _findSharedPhotoForPeerBlob(String cleanHash) {
    for (final entry in libraryStore.allPhotoEntries()) {
      if (layerForAlbum(entry.album.albumId) != SpaceIsolationLayer.shared) {
        continue;
      }
      final photo = entry.photo;
      if (!_isSafePhotoForSync(photo)) continue;
      final matchSha = (photo.sha256 ?? '').trim().toLowerCase() == cleanHash;
      final matchId = photo.id.trim().toLowerCase() == cleanHash;
      final matchTrackingKey =
          CoupleLibraryBridge._thumbBlobTrackingKey(
            photo.sha256 ?? '',
            photo.id,
          ) ==
          cleanHash;
      if (matchSha || matchId || matchTrackingKey) {
        return photo;
      }
    }
    return null;
  }

  /// R3-P2-APP-02: 对原始语音文件名做大小写不敏感匹配并返回磁盘真实大小写文件名（对齐 LAN/原生小写规范化）。
  String? _resolveAllowedPeerVoiceFileName(String voiceFileName) {
    final cleanName = voiceFileName.trim();
    if (!VoiceNoteAttachment.isValidFileName(cleanName) ||
        CoupleLibraryBridge._isVaultPath(cleanName) ||
        CoupleLibraryBridge._isUnsafeText(cleanName)) {
      return null;
    }
    final cleanLower = cleanName.toLowerCase();
    final store = interactionStore;
    if (store != null) {
      for (final entry in libraryStore.allPhotoEntries()) {
        if (layerForAlbum(entry.album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        final note = store.voiceNoteFor(entry.photo.id);
        if (note != null &&
            (note.voiceFileName == cleanName ||
                note.voiceFileName.toLowerCase() == cleanLower)) {
          return note.voiceFileName;
        }
      }
    }
    final rStore = ritualsStore;
    if (rStore != null) {
      for (final capsule in rStore.timeCapsules) {
        final note = capsule.voiceNote;
        if (note != null &&
            (note.voiceFileName == cleanName ||
                note.voiceFileName.toLowerCase() == cleanLower) &&
            VoiceNoteAttachment.isValidFileName(note.voiceFileName) &&
            !CoupleLibraryBridge._isVaultPath(note.voiceFileName) &&
            !CoupleLibraryBridge._isUnsafeText(note.voiceFileName)) {
          return note.voiceFileName;
        }
      }
    }
    // R2-P1-APP-02: 覆盖所有共享层照片的交换日记历史/伴侣语音，支持 LAN 按需拉取非单槽语音。
    for (final diary in coupleSpaceStore.mergeEngine.allDiaryEntries) {
      final voiceName = _extractDeliverableExchangeDiaryVoiceFileName(diary);
      if (voiceName != null &&
          (voiceName == cleanName || voiceName.toLowerCase() == cleanLower)) {
        return voiceName;
      }
    }
    return null;
  }

  bool _isVoiceNoteAllowedForPeer(String voiceFileName) =>
      _resolveAllowedPeerVoiceFileName(voiceFileName) != null;

  String? _findSharedVoiceFileNameForPeer(String rawHash) {
    final trimmed = rawHash.trim();
    if (trimmed.isEmpty) return null;
    if (VoiceNoteAttachment.isValidFileName(trimmed)) {
      return _resolveAllowedPeerVoiceFileName(trimmed);
    }
    final lower = trimmed.toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(lower)) return null;
    final store = interactionStore;
    if (store != null) {
      for (final entry in libraryStore.allPhotoEntries()) {
        if (layerForAlbum(entry.album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        final note = store.voiceNoteFor(entry.photo.id);
        if (note == null ||
            !VoiceNoteAttachment.isValidFileName(note.voiceFileName) ||
            CoupleLibraryBridge._isVaultPath(note.voiceFileName) ||
            CoupleLibraryBridge._isUnsafeText(note.voiceFileName)) {
          continue;
        }
        if (CoupleLibraryBridge.voiceRemoteBlobHashForFileName(
                  note.voiceFileName,
                ) ==
                lower ||
            _voiceCipherShaByFileName[note.voiceFileName] == lower) {
          return note.voiceFileName;
        }
      }
    }
    final rStore = ritualsStore;
    if (rStore != null) {
      for (final capsule in rStore.timeCapsules) {
        final note = capsule.voiceNote;
        if (note == null ||
            !VoiceNoteAttachment.isValidFileName(note.voiceFileName) ||
            CoupleLibraryBridge._isVaultPath(note.voiceFileName) ||
            CoupleLibraryBridge._isUnsafeText(note.voiceFileName)) {
          continue;
        }
        if (CoupleLibraryBridge.voiceRemoteBlobHashForFileName(
                  note.voiceFileName,
                ) ==
                lower ||
            _voiceCipherShaByFileName[note.voiceFileName] == lower) {
          return note.voiceFileName;
        }
      }
    }
    // R2-P1-APP-02: 支持按 64-hex 逻辑键或密文 SHA-256 反查任意共享交换日记历史语音。
    for (final diary in coupleSpaceStore.mergeEngine.allDiaryEntries) {
      final voiceName = _extractDeliverableExchangeDiaryVoiceFileName(diary);
      if (voiceName == null) continue;
      final diaryCipherSha = diary.voiceCipherSha256.trim().toLowerCase();
      if (CoupleLibraryBridge.voiceRemoteBlobHashForFileName(voiceName) ==
              lower ||
          _voiceCipherShaByFileName[voiceName] == lower ||
          (diaryCipherSha.isNotEmpty && diaryCipherSha == lower)) {
        return voiceName;
      }
    }
    return null;
  }

  void _cachePendingEncryptedVoice(
    String voiceFileName,
    Uint8List encryptedBytes,
  ) {
    if (_pendingEncryptedVoiceBlobs.length >=
            CoupleLibraryBridge._maxPendingEncryptedVoiceCacheEntries &&
        !_pendingEncryptedVoiceBlobs.containsKey(voiceFileName)) {
      _pendingEncryptedVoiceBlobs.remove(
        _pendingEncryptedVoiceBlobs.keys.first,
      );
    }
    _pendingEncryptedVoiceBlobs[voiceFileName] = encryptedBytes;
  }

  Future<void> _uploadOrQueueSharedVoiceBlob({
    required String voiceFileName,
    required String logicalHash,
    required String voiceCipherSha256,
    required Uint8List encryptedVoice,
  }) async {
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final transport = coupleSpaceStore.activeTransport;
    final canUploadNow =
        transport != null &&
        (transport is! LanRealtimeTransport ||
            coupleSpaceStore.hasLiveConnectedPeer);
    if (!canUploadNow) {
      _pendingVoiceUploadFileNames.add(voiceFileName);
      _cachePendingEncryptedVoice(voiceFileName, encryptedVoice);
      coupleSpaceStore.requestPersist();
      return;
    }
    final uploadBlobHash = logicalHash;
    final res = await coupleSpaceStore.uploadEncryptedBlob(
      blobHash: uploadBlobHash,
      tier: SyncBlobTier.voiceNote,
      encryptedBytes: encryptedVoice,
    );
    if (!_isCurrentSpace(sourceSpaceId)) return;
    if (res.ok &&
        !res.skippedByPolicy &&
        identical(transport, coupleSpaceStore.activeTransport)) {
      _pendingVoiceUploadFileNames.remove(voiceFileName);
      _pendingEncryptedVoiceBlobs.remove(voiceFileName);
      _uploadedVoiceBlobKeys.add(voiceFileName);
      coupleSpaceStore.requestPersist();
    } else {
      _pendingVoiceUploadFileNames.add(voiceFileName);
      _cachePendingEncryptedVoice(voiceFileName, encryptedVoice);
      coupleSpaceStore.requestPersist();
      if (!res.skippedByPolicy) _scheduleMediaRetry();
    }
  }

  Future<void> _backfillPendingSharedVoiceBlobs({
    bool scanAllSharedVoices = false,
  }) {
    if (_disposed || !isSyncActive) return Future<void>.value();
    final existing = _voiceBackfillInFlight;
    if (existing != null) return existing;
    final transport = coupleSpaceStore.activeTransport;
    if (transport == null ||
        (transport is LanRealtimeTransport &&
            !coupleSpaceStore.hasLiveConnectedPeer)) {
      return Future<void>.value();
    }

    final future = _runPendingSharedVoiceBackfill(
      scanAllSharedVoices: scanAllSharedVoices,
    );
    _voiceBackfillInFlight = future;
    return future.whenComplete(() {
      if (identical(_voiceBackfillInFlight, future)) {
        _voiceBackfillInFlight = null;
      }
    });
  }

  Future<void> _runPendingSharedVoiceBackfill({
    required bool scanAllSharedVoices,
  }) async {
    if (_disposed || !isSyncActive) return;
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final candidates = <String>{..._pendingVoiceUploadFileNames};
    if (scanAllSharedVoices) {
      final store = interactionStore;
      if (store != null) {
        for (final entry in libraryStore.allPhotoEntries()) {
          if (layerForAlbum(entry.album.albumId) !=
              SpaceIsolationLayer.shared) {
            continue;
          }
          final note = store.voiceNoteFor(entry.photo.id);
          if (note != null &&
              VoiceNoteAttachment.isValidFileName(note.voiceFileName) &&
              !_uploadedVoiceBlobKeys.contains(note.voiceFileName)) {
            candidates.add(note.voiceFileName);
          }
        }
      }
      final rStore = ritualsStore;
      if (rStore != null) {
        for (final capsule in rStore.timeCapsules) {
          final note = capsule.voiceNote;
          if (note != null &&
              VoiceNoteAttachment.isValidFileName(note.voiceFileName) &&
              !CoupleLibraryBridge._isVaultPath(note.voiceFileName) &&
              !CoupleLibraryBridge._isUnsafeText(note.voiceFileName) &&
              !_uploadedVoiceBlobKeys.contains(note.voiceFileName)) {
            candidates.add(note.voiceFileName);
          }
        }
      }
      for (final diary in coupleSpaceStore.mergeEngine.allDiaryEntries) {
        final voiceName = _extractDeliverableExchangeDiaryVoiceFileName(diary);
        if (voiceName != null && !_uploadedVoiceBlobKeys.contains(voiceName)) {
          candidates.add(voiceName);
        }
      }
    }
    if (candidates.isEmpty) return;

    var persistedDirty = false;
    for (final voiceFileName in candidates) {
      if (!_isCurrentSpace(sourceSpaceId)) break;
      final transport = coupleSpaceStore.activeTransport;
      if (transport == null ||
          (transport is LanRealtimeTransport &&
              !coupleSpaceStore.hasLiveConnectedPeer)) {
        break;
      }
      if (!_isVoiceNoteAllowedForPeer(voiceFileName)) {
        if (_pendingVoiceUploadFileNames.remove(voiceFileName)) {
          persistedDirty = true;
        }
        _pendingEncryptedVoiceBlobs.remove(voiceFileName);
        continue;
      }
      final logicalHash = CoupleLibraryBridge.voiceRemoteBlobHashForFileName(
        voiceFileName,
      );
      _voiceFileNameByBlobHash[logicalHash] = voiceFileName;

      Uint8List? encryptedVoice = _pendingEncryptedVoiceBlobs[voiceFileName];
      if (encryptedVoice == null || encryptedVoice.length < 28) {
        final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
          voiceFileName,
        );
        if (!_isCurrentSpace(sourceSpaceId) ||
            !identical(transport, coupleSpaceStore.activeTransport) ||
            !_isVoiceNoteAllowedForPeer(voiceFileName)) {
          return;
        }
        if (voiceBytes == null || voiceBytes.isEmpty) {
          continue;
        }
        encryptedVoice = await coupleSpaceStore.encryptMediaBlob(
          blobHash: logicalHash,
          plainBytes: voiceBytes,
        );
      }
      if (!_isCurrentSpace(sourceSpaceId) ||
          !identical(transport, coupleSpaceStore.activeTransport) ||
          !_isVoiceNoteAllowedForPeer(voiceFileName)) {
        return;
      }
      if (encryptedVoice == null || encryptedVoice.length < 28) {
        continue;
      }
      final cipherSha = SyncCryptoHelper.sha256BytesHex(encryptedVoice);
      if (_voiceCipherShaByFileName[voiceFileName] != cipherSha) {
        _voiceCipherShaByFileName[voiceFileName] = cipherSha;
        persistedDirty = true;
      }
      _voiceFileNameByBlobHash[cipherSha] = voiceFileName;

      final uploadBlobHash = logicalHash;
      final res = await coupleSpaceStore.uploadEncryptedBlob(
        blobHash: uploadBlobHash,
        tier: SyncBlobTier.voiceNote,
        encryptedBytes: encryptedVoice,
      );
      if (res.ok &&
          !res.skippedByPolicy &&
          _isCurrentSpace(sourceSpaceId) &&
          identical(transport, coupleSpaceStore.activeTransport) &&
          _isVoiceNoteAllowedForPeer(voiceFileName)) {
        if (_pendingVoiceUploadFileNames.remove(voiceFileName)) {
          persistedDirty = true;
        }
        _pendingEncryptedVoiceBlobs.remove(voiceFileName);
        _uploadedVoiceBlobKeys.add(voiceFileName);
      } else {
        if (_pendingVoiceUploadFileNames.add(voiceFileName)) {
          persistedDirty = true;
        }
        _cachePendingEncryptedVoice(voiceFileName, encryptedVoice);
        if (!res.skippedByPolicy) _scheduleMediaRetry();
      }
    }
    if (persistedDirty && !_disposed) {
      coupleSpaceStore.requestPersist();
    }
  }

  Future<Uint8List?> _resolveLocalEncryptedBlobForPeer(
    String blobHash,
    SyncBlobTier tier,
  ) async {
    if (_disposed || !coupleSpaceStore.isPaired) return null;
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final sourceTransport = coupleSpaceStore.activeTransport;
    bool authorized() =>
        _isCurrentSpace(sourceSpaceId) &&
        identical(sourceTransport, coupleSpaceStore.activeTransport);
    final rawHash = blobHash.trim();
    if (rawHash.isEmpty || CoupleLibraryBridge._isUnsafeText(rawHash)) {
      return null;
    }

    if (tier == SyncBlobTier.voiceNote) {
      final voiceFileName = _findSharedVoiceFileNameForPeer(rawHash);
      if (voiceFileName == null) return null;
      final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
        voiceFileName,
      );
      if (!authorized() || !_isVoiceNoteAllowedForPeer(voiceFileName)) {
        return null;
      }
      if (voiceBytes != null && voiceBytes.isNotEmpty) {
        final effectiveKey =
            LanAddressGuard.isValidBlobHash(rawHash.toLowerCase())
            ? CoupleLibraryBridge.voiceRemoteBlobHashForFileName(voiceFileName)
            : voiceFileName;
        final encrypted = await coupleSpaceStore.encryptMediaBlob(
          blobHash: effectiveKey,
          plainBytes: voiceBytes,
        );
        if (!authorized() || !_isVoiceNoteAllowedForPeer(voiceFileName)) {
          return null;
        }
        return encrypted;
      }
      return null;
    }

    final cleanHash = rawHash.toLowerCase();
    if (!LanAddressGuard.isValidBlobHash(cleanHash)) return null;

    if (tier == SyncBlobTier.motion) return _serveMotion(cleanHash, authorized);
    // 三层隔离铁律：先确认该 Blob 属于当前活跃共管（shared）公开照片，绝不通过直读缓存泄露私享/未揭晓盲盒/暗室图！
    final sharedPhoto = _findSharedPhotoForPeerBlob(cleanHash);
    if (sharedPhoto == null) return null;

    // B-03 零明文往返快速通道：原生侧直接读缓存/公开源图 + Keystore 加密一步返回密文
    final assetCandidate = sharedPhoto.assetPath.trim();
    if (!assetCandidate.startsWith('assets/') &&
        !assetCandidate.startsWith(PhotoImageProviders.syncBlobScheme) &&
        !CoupleLibraryBridge._isVaultPath(assetCandidate)) {
      final fastEncrypted = await coupleSpaceStore.readAndEncryptMediaBlob(
        blobHash: cleanHash,
        tier: CoupleLibraryBridge._nativeWireTier(tier),
        assetPath: assetCandidate,
        maxEdge: tier == SyncBlobTier.thumbnail ? 256 : 0,
        quality: 78,
      );
      if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
        return null;
      }
      if (fastEncrypted != null && fastEncrypted.isNotEmpty) {
        return fastEncrypted;
      }
    }

    // 1. 先查同步缓存目录（兼容纯 Dart 单测 mock）
    try {
      final cached = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>('readSyncBlob', <String, Object?>{
            'blobHash': cleanHash,
            'tier': CoupleLibraryBridge._nativeWireTier(tier),
          });
      final rawBytes = cached?['bytes'];
      final plain = rawBytes is Uint8List
          ? rawBytes
          : (rawBytes is List
                ? Uint8List.fromList(rawBytes.cast<int>())
                : null);
      if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
        return null;
      }
      if (plain != null && plain.isNotEmpty) {
        final encrypted = await coupleSpaceStore.encryptMediaBlob(
          blobHash: cleanHash,
          plainBytes: plain,
        );
        if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
          return null;
        }
        return encrypted;
      }
    } catch (_) {}

    // 2. 回查本地公开共管图库对应真实图片文件
    final mediaBytes = await _readLocalMediaBytesForSync(
      sharedPhoto.assetPath,
      tier: tier,
    );
    if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
      return null;
    }
    if (mediaBytes != null && mediaBytes.isNotEmpty) {
      final encrypted = await coupleSpaceStore.encryptMediaBlob(
        blobHash: cleanHash,
        plainBytes: mediaBytes,
      );
      if (!authorized() || _findSharedPhotoForPeerBlob(cleanHash) == null) {
        return null;
      }
      return encrypted;
    }
    return null;
  }

  Future<Uint8List?> _readLocalMediaBytesForSync(
    String assetPath, {
    required SyncBlobTier tier,
  }) async {
    final cleanPath = assetPath.trim();
    // Android validates the canonical file against its public-media roots.
    if (cleanPath.isEmpty ||
        cleanPath.startsWith(PhotoImageProviders.syncBlobScheme) ||
        CoupleLibraryBridge._isVaultPath(cleanPath)) {
      return null;
    }
    if (cleanPath.startsWith('assets/')) {
      try {
        final data = await rootBundle.load(cleanPath);
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        if (bytes.isNotEmpty && bytes.length <= 8 * 1024 * 1024) {
          return bytes;
        }
      } catch (_) {}
      return null;
    }
    try {
      final raw = await coupleSpaceStore.syncChannel
          .invokeMapMethod<Object?, Object?>(
            'buildSyncMediaBytes',
            <String, Object?>{
              'path': cleanPath,
              'tier': CoupleLibraryBridge._nativeWireTier(tier),
              'maxEdge': tier == SyncBlobTier.thumbnail ? 256 : 0,
              'quality': 78,
            },
          );
      if ((raw?['ok'] as bool?) != true) return null;
      final bytesRaw = raw?['bytes'];
      if (bytesRaw is Uint8List && bytesRaw.isNotEmpty) return bytesRaw;
      if (bytesRaw is List && bytesRaw.isNotEmpty) {
        return Uint8List.fromList(bytesRaw.cast<int>());
      }
    } catch (_) {}
    return null;
  }

  /// R3：查询当前空间仍处于待传/待重试（`pending`）状态的照片媒体 tier 任务总数。
  int get pendingPhotoMediaUploadCount {
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return 0;
    var count = 0;
    for (final state in _photoMediaUploads.values) {
      if (state.spaceId == spaceId && state.isPending &&
          !_cancelledUploads.contains(CoupleLibraryBridge._photoMediaUploadKey(
            spaceId, state.photoId, state.tier,
          ))) {
        count += 1;
      }
    }
    return count;
  }

  /// R3：查询指定照片与层级在当前（或指定）传输通道下是否已获得真实上传确认（`uploaded`）。
  bool isPhotoMediaTierUploaded({
    required String photoId,
    required SyncBlobTier tier,
    SyncTransportKind? transportKind,
  }) {
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final state = _lookupPhotoTierState(
      spaceId: spaceId,
      photoId: photoId,
      tier: tier,
    );
    if (state == null || !state.isUploaded) return false;
    final repositoryId = coupleSpaceStore.activeSyncRepositoryId;
    if (repositoryId != null && state.repositoryId != repositoryId) {
      return false;
    }
    if (repositoryId == null &&
        (transportKind == null || state.repositoryId.isEmpty)) {
      return false;
    }
    final expectedTransport =
        (transportKind ?? coupleSpaceStore.activeTransport?.kind)?.storageValue;
    if (expectedTransport != null &&
        expectedTransport.isNotEmpty &&
        state.transportKind != expectedTransport) {
      return false;
    }
    return state.confirmedHash.isNotEmpty && state.failedPublishedHash.isEmpty;
  }

  /// R3：查询指定照片与层级当前是否处于待重试（`pending`）状态。
  bool hasPendingPhotoMediaUpload({
    required String photoId,
    required SyncBlobTier tier,
  }) {
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    if (spaceId.isEmpty) return false;
    final state = _lookupPhotoTierState(
      spaceId: spaceId,
      photoId: photoId,
      tier: tier,
    );
    return state != null && state.isPending;
  }

  void _cachePendingEncryptedPhotoBlob(String key, Uint8List bytes) {
    if (bytes.isEmpty) return;
    _removePendingEncryptedPhotoBlob(key);
    if (bytes.length > CoupleLibraryBridge._maxPendingEncryptedPhotoBlobBytes) {
      return;
    }
    while (_pendingEncryptedPhotoBlobs.length >=
            CoupleLibraryBridge._maxPendingEncryptedPhotoBlobEntries ||
        (_pendingEncryptedPhotoBlobsTotalBytes + bytes.length >
                CoupleLibraryBridge._maxPendingEncryptedPhotoBlobBytes &&
            _pendingEncryptedPhotoBlobs.isNotEmpty)) {
      final oldestKey = _pendingEncryptedPhotoBlobs.keys.first;
      final removed = _pendingEncryptedPhotoBlobs.remove(oldestKey);
      if (removed != null) {
        _pendingEncryptedPhotoBlobsTotalBytes = math.max(
          0,
          _pendingEncryptedPhotoBlobsTotalBytes - removed.length,
        );
      }
    }
    _pendingEncryptedPhotoBlobs[key] = bytes;
    _pendingEncryptedPhotoBlobsTotalBytes += bytes.length;
  }

  void _removePendingEncryptedPhotoBlob(String key) {
    final removed = _pendingEncryptedPhotoBlobs.remove(key);
    if (removed != null) {
      _pendingEncryptedPhotoBlobsTotalBytes = math.max(
        0,
        _pendingEncryptedPhotoBlobsTotalBytes - removed.length,
      );
    }
  }

  void _clearAllPendingEncryptedPhotoBlobs() {
    _pendingEncryptedPhotoBlobs.clear();
    _pendingEncryptedPhotoBlobsTotalBytes = 0;
  }

  bool _purgePendingPhotoMediaForPhoto({
    required String spaceId,
    required String photoId,
    bool requestPersist = true,
  }) {
    final cleanSpace = spaceId.trim();
    final cleanId = photoId.trim();
    if (cleanSpace.isEmpty || cleanId.isEmpty) return false;
    final canonicalId = _canonicalPhotoIdForMedia(cleanId);
    final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
    final targetIds = <String>{
      cleanId,
      if (canonicalId.isNotEmpty) canonicalId,
      if (record != null) ...record.aliasPhotoIds,
    };

    var removedAnyState = false;
    for (final pid in targetIds) {
      for (final tier in const <SyncBlobTier>[
        SyncBlobTier.thumbnail,
        SyncBlobTier.original,
      ]) {
        final key = CoupleLibraryBridge._photoMediaUploadKey(
          cleanSpace,
          pid,
          tier,
        );
        _removePendingEncryptedPhotoBlob(key);
        _heldUploads.remove(key);
        _cancelledUploads.remove(key);
        _activeUploadScopes.remove(key);
        _transferQueueTracker.removeItem(key);
        final existing = _photoMediaUploads[key];
        if (existing != null && existing.isPending) {
          _photoMediaUploads.remove(key);
          removedAnyState = true;
        }
      }
    }
    if (removedAnyState && requestPersist && !_disposed) {
      coupleSpaceStore.requestPersist();
    }
    return removedAnyState;
  }

  bool _purgePendingPhotoMediaForAlbum(String albumId) {
    final cleanAlbum = albumId.trim();
    if (cleanAlbum.isEmpty) return false;
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    final keysToRemove = <String>[];
    for (final entry in _photoMediaUploads.entries) {
      final state = entry.value;
      if (state.albumId == cleanAlbum && state.isPending) {
        keysToRemove.add(entry.key);
      }
    }
    final album = libraryStore.albumById(cleanAlbum);
    if (album != null && spaceId.isNotEmpty) {
      for (final photo in album.photos) {
        final canonicalId = _canonicalPhotoIdForMedia(photo.id);
        for (final pid in <String>{photo.id, canonicalId}) {
          for (final tier in const <SyncBlobTier>[
            SyncBlobTier.thumbnail,
            SyncBlobTier.original,
          ]) {
            final key = CoupleLibraryBridge._photoMediaUploadKey(
              spaceId,
              pid,
              tier,
            );
            _removePendingEncryptedPhotoBlob(key);
            final st = _photoMediaUploads[key];
            if (st != null && st.isPending && !keysToRemove.contains(key)) {
              keysToRemove.add(key);
            }
          }
        }
      }
    }
    for (final key in keysToRemove) {
      _heldUploads.remove(key);
      _cancelledUploads.remove(key);
      _activeUploadScopes.remove(key);
      _transferQueueTracker.removeItem(key);
      _photoMediaUploads.remove(key);
      _removePendingEncryptedPhotoBlob(key);
    }
    if (keysToRemove.isNotEmpty && !_disposed) {
      coupleSpaceStore.requestPersist();
    }
    return keysToRemove.isNotEmpty;
  }

  PhotoItem? _findActiveLocalPhoto({
    required String albumId,
    required String photoId,
  }) {
    final cleanAlbum = albumId.trim();
    final cleanId = photoId.trim();
    if (cleanAlbum.isEmpty || cleanId.isEmpty) return null;
    final album = libraryStore.albumById(cleanAlbum);
    if (album == null) return null;
    final canonicalId = _canonicalPhotoIdForMedia(cleanId);
    final record = coupleSpaceStore.mergeEngine.photoForMedia(canonicalId);
    final targetIds = <String>{
      cleanId,
      if (canonicalId.isNotEmpty) canonicalId,
      if (record != null) ...record.aliasPhotoIds,
    };
    for (final p in album.photos) {
      if (targetIds.contains(p.id)) {
        return p;
      }
    }
    final recSha = record?.sha256.trim().toLowerCase() ?? '';
    if (recSha.isNotEmpty) {
      for (final p in album.photos) {
        if ((p.sha256?.trim().toLowerCase() ?? '') == recSha) {
          return p;
        }
      }
    }
    return null;
  }

  /// R3：在读盘前、读盘后、加密后、上传前与回写 `addPhoto` 前严格复核共享可见性与空间归属。
  ///
  /// 一旦发现解绑、切空间、相册撤权为 `personal`/未揭晓 `surpriseDraft`、照片已删/暗室/仅我隐藏，
  /// 立即删除该 `(spaceId, photoId, *)` 全部 `pending` 任务与原密文缓存并请求持久化；
  /// 若仅因同一空间内更换传输通道（`transport` 切换），则中止本次旧通道发送但保留 `pending` 队列待新通道补传。
  bool _isPhotoTransferStillAuthorized({
    required String spaceId,
    required String albumId,
    required String photoId,
    required CoupleSyncTransport? transport,
    bool purgeOnFailure = true,
  }) {
    final cleanSpace = spaceId.trim();
    final cleanAlbum = albumId.trim();
    final cleanPhotoId = photoId.trim();

    bool checkVisibilityOnly() {
      if (_disposed || !coupleSpaceStore.isPaired) return false;
      if (cleanSpace.isEmpty || coupleSpaceStore.space.spaceId != cleanSpace) {
        return false;
      }
      if (cleanAlbum.isEmpty ||
          cleanPhotoId.isEmpty ||
          CoupleLibraryBridge._isUnsafeText(cleanAlbum) ||
          CoupleLibraryBridge._isUnsafeText(cleanPhotoId)) {
        return false;
      }
      if (layerForAlbum(cleanAlbum) != SpaceIsolationLayer.shared) {
        return false;
      }
      final albumMeta = coupleSpaceStore.mergeEngine.albums[cleanAlbum];
      if (albumMeta != null &&
          (albumMeta.layer == SpaceIsolationLayer.personal ||
              albumMeta.isSealedSurprise)) {
        return false;
      }
      final canonicalId = _canonicalPhotoIdForMedia(cleanPhotoId);
      final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
      if (record != null) {
        if (record.isTrashed || record.layer != SpaceIsolationLayer.shared) {
          return false;
        }
      }
      if (_hiddenForMePhotoIds.contains(cleanPhotoId) ||
          _hiddenForMePhotoIds.contains(canonicalId) ||
          isPhotoHiddenForMe(cleanPhotoId)) {
        return false;
      }
      final activePhoto = _findActiveLocalPhoto(
        albumId: cleanAlbum,
        photoId: cleanPhotoId,
      );
      if (activePhoto == null || !_isSafePhotoForSync(activePhoto)) {
        return false;
      }
      return true;
    }

    final visibilityOk = checkVisibilityOnly();
    if (!visibilityOk) {
      if (purgeOnFailure && cleanSpace.isNotEmpty && cleanPhotoId.isNotEmpty) {
        _purgePendingPhotoMediaForPhoto(
          spaceId: cleanSpace,
          photoId: cleanPhotoId,
        );
      }
      return false;
    }

    if (transport == null ||
        !identical(transport, coupleSpaceStore.activeTransport)) {
      return false;
    }
    return true;
  }

  void _registerPendingPhotoMediaTiersIfEligible({
    required String spaceId,
    required String albumId,
    required PhotoItem photo,
  }) {
    if (_disposed ||
        !coupleSpaceStore.isPaired ||
        coupleSpaceStore.space.spaceId != spaceId) {
      return;
    }
    if (layerForAlbum(albumId) != SpaceIsolationLayer.shared) return;
    if (!_isSafePhotoForSync(photo)) return;
    final cleanPath = photo.assetPath.trim();
    if (cleanPath.isEmpty ||
        cleanPath.startsWith(PhotoImageProviders.syncBlobScheme)) {
      return;
    }
    final canonicalId = _canonicalPhotoIdForMedia(photo.id);
    if (canonicalId.isEmpty) return;
    final tiers = _eligiblePhotoMediaTiersForPolicy(
      coupleSpaceStore.space.bandwidthPolicy,
    );
    if (tiers.isEmpty) return;
    final nowMs = coupleSpaceStore.currentNowMs();
    final transportKind =
        coupleSpaceStore.activeTransport?.kind.storageValue ?? '';
    var dirty = false;
    for (final tier in tiers) {
      final key = CoupleLibraryBridge._photoMediaUploadKey(
        spaceId,
        canonicalId,
        tier,
      );
      final existing = _photoMediaUploads[key];
      if (existing != null &&
          existing.isUploaded &&
          existing.transportKind == transportKind &&
          coupleSpaceStore.activeSyncRepositoryId != null &&
          existing.repositoryId == coupleSpaceStore.activeSyncRepositoryId &&
          existing.failedPublishedHash.isEmpty) {
        continue;
      }
      if (existing == null || !existing.isPending) {
        _photoMediaUploads[key] = _PhotoTierUploadState(
          spaceId: spaceId,
          photoId: canonicalId,
          albumId: albumId,
          tier: tier,
          status: _PhotoTierUploadState.statusPending,
          transportKind: transportKind,
          repositoryId: coupleSpaceStore.activeSyncRepositoryId ?? '',
          confirmedHash: '',
          pendingCipherHash: existing?.pendingCipherHash ?? '',
          failedPublishedHash: existing?.failedPublishedHash ?? '',
          updatedAtMs: nowMs,
        );
        dirty = true;
      }
    }
    if (dirty && !_disposed) {
      coupleSpaceStore.requestPersist();
    }
  }

  ({
    String thumbBlobHash,
    String originalBlobHash,
    int thumbBlobEpoch,
    int originalBlobEpoch,
    List<String> replacesThumbBlobHashes,
    List<String> replacesOriginalBlobHashes,
    bool hasConfirmedHashUpdate,
    bool abortedByPolicyOrVisibility,
    bool abortedByTransportChange,
  })
  _preserveExistingHealthyHashes(String canonicalId) {
    final record = coupleSpaceStore.mergeEngine.photos[canonicalId];
    final invalidThumb = coupleSpaceStore.mergeEngine
        .invalidatedThumbBlobHashesFor(canonicalId);
    final invalidOrig = coupleSpaceStore.mergeEngine
        .invalidatedOriginalBlobHashesFor(canonicalId);
    final rawThumb = record?.thumbBlobHash.trim().toLowerCase() ?? '';
    final rawOrig = record?.originalBlobHash.trim().toLowerCase() ?? '';
    final spaceId = coupleSpaceStore.space.spaceId.trim();
    final thumbState = spaceId.isEmpty
        ? null
        : _lookupPhotoTierState(
            spaceId: spaceId,
            photoId: canonicalId,
            tier: SyncBlobTier.thumbnail,
          );
    final origState = spaceId.isEmpty
        ? null
        : _lookupPhotoTierState(
            spaceId: spaceId,
            photoId: canonicalId,
            tier: SyncBlobTier.original,
          );
    final thumbFailed =
        thumbState?.failedPublishedHash.trim().toLowerCase() ?? '';
    final origFailed =
        origState?.failedPublishedHash.trim().toLowerCase() ?? '';

    final healthyThumb =
        rawThumb.isNotEmpty &&
            !invalidThumb.contains(rawThumb) &&
            rawThumb != thumbFailed
        ? rawThumb
        : '';
    final healthyOrig =
        rawOrig.isNotEmpty &&
            !invalidOrig.contains(rawOrig) &&
            rawOrig != origFailed
        ? rawOrig
        : '';

    return (
      thumbBlobHash: healthyThumb,
      originalBlobHash: healthyOrig,
      thumbBlobEpoch: coupleSpaceStore.mergeEngine.thumbBlobEpochFor(
        canonicalId,
      ),
      originalBlobEpoch: coupleSpaceStore.mergeEngine.originalBlobEpochFor(
        canonicalId,
      ),
      replacesThumbBlobHashes: const <String>[],
      replacesOriginalBlobHashes: const <String>[],
      hasConfirmedHashUpdate: false,
      abortedByPolicyOrVisibility: false,
      abortedByTransportChange: false,
    );
  }

  /// R3：执行单个 `(spaceId, canonicalPhotoId, tier)` 的安全读取、加密、上传与持久化状态更新。
  ///
  /// - 同进程重试优先重发内存缓存原密文（保持同一密文哈希）；
  /// - 仅当传输层返回 `res.ok && !res.skippedByPolicy` 时才置为 `uploaded`；
  /// - 若返回 `skippedByPolicy == true` 或失败，维持 `pending` 绝不伪标成功；
  /// - 在每个异步边界强制执行 [_isPhotoTransferStillAuthorized] 二次复核。
  Future<
    ({
      bool uploaded,
      bool newlyUploaded,
      bool skippedByPolicy,
      bool abortedByVisibility,
      bool abortedByTransportChange,
      String confirmedHash,
      String failedPublishedHash,
    })
  >
  _uploadSinglePhotoTierBlob({
    required String spaceId,
    required String albumId,
    required PhotoItem photo,
    required String logicalBlobKey,
    required SyncBlobTier tier,
    required CoupleSyncTransport transport,
    bool forceReupload = false,
  }) {
    assert(tier == SyncBlobTier.thumbnail || tier == SyncBlobTier.original);
    final canonicalId = _canonicalPhotoIdForMedia(photo.id);
    if (canonicalId.isEmpty) {
      return Future.value((
        uploaded: false,
        newlyUploaded: false,
        skippedByPolicy: false,
        abortedByVisibility: true,
        abortedByTransportChange: false,
        confirmedHash: '',
        failedPublishedHash: '',
      ));
    }
    final inFlightKey =
        '${CoupleLibraryBridge._photoMediaUploadKey(spaceId, canonicalId, tier)}|'
        '${identityHashCode(transport)}|${coupleSpaceStore.activeSyncRepositoryId}';
    final existingFuture = _inFlightPhotoTierUploads[inFlightKey];
    if (existingFuture != null) {
      return existingFuture;
    }
    final future = _uploadSinglePhotoTierBlobImpl(
      spaceId: spaceId,
      albumId: albumId,
      photo: photo,
      canonicalId: canonicalId,
      logicalBlobKey: logicalBlobKey,
      tier: tier,
      transport: transport,
      forceReupload: forceReupload,
    );
    _inFlightPhotoTierUploads[inFlightKey] = future;
    return future.whenComplete(() {
      if (identical(_inFlightPhotoTierUploads[inFlightKey], future)) {
        _inFlightPhotoTierUploads.remove(inFlightKey);
      }
    });
  }
}
