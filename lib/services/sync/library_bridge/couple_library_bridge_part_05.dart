part of '../couple_library_bridge.dart';

extension CoupleLibraryBridgePart05 on CoupleLibraryBridge {
  Future<bool> _deliverSealedTimeCapsuleToPartnerInternal({
    required String capsuleId,
    required String title,
    required String body,
    required DateTime unlockAt,
    required String senderLabel,
    required WaxSealStyle sealStyle,
    required String? linkedAnniversaryTitle,
    required List<String> safePhotos,
    required VoiceNoteAttachment? safeVoice,
  }) async {
    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final sourceTransport = coupleSpaceStore.activeTransport;
    bool authorized() =>
        _isCurrentSpace(sourceSpaceId) &&
        identical(sourceTransport, coupleSpaceStore.activeTransport);
    final cleanAnniv = linkedAnniversaryTitle?.trim() ?? '';
    final photoRefs = _collectSafeCapsulePhotoRefs(safePhotos);
    // 同步胶囊载荷只携带白名单安全逻辑路径（assets/ 或 sync://blob/<64-hex>），
    // 本机文件系统绝对路径不通过 attachedPhotoPaths 外泄，仅由 attachedPhotoRefs 传递公开照片 ID/SHA。
    final remoteSafePhotoPaths = safePhotos
        .where(CoupleLibraryBridge._isAllowedPortableCapsulePhotoPath)
        .toList(growable: false);

    // R2-NS-08: 时间胶囊附带语音同步加密并计算 voiceCipherSha256 写入胶囊密文载荷，
    String capsuleVoiceCipherSha256 = '';
    Uint8List? encryptedCapsuleVoice;
    String capsuleVoiceLogicalHash = '';
    if (safeVoice != null) {
      capsuleVoiceLogicalHash =
          CoupleLibraryBridge.voiceRemoteBlobHashForFileName(
            safeVoice.voiceFileName,
          );
      _voiceFileNameByBlobHash[capsuleVoiceLogicalHash] =
          safeVoice.voiceFileName;
      final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
        safeVoice.voiceFileName,
      );
      if (!authorized()) return false;
      if (voiceBytes != null && voiceBytes.isNotEmpty) {
        encryptedCapsuleVoice = await coupleSpaceStore.encryptMediaBlob(
          blobHash: capsuleVoiceLogicalHash,
          plainBytes: voiceBytes,
        );
        if (!authorized()) return false;
        if (encryptedCapsuleVoice != null &&
            encryptedCapsuleVoice.length >= 28) {
          capsuleVoiceCipherSha256 = SyncCryptoHelper.sha256BytesHex(
            encryptedCapsuleVoice,
          );
          _voiceCipherShaByFileName[safeVoice.voiceFileName] =
              capsuleVoiceCipherSha256;
          _voiceFileNameByBlobHash[capsuleVoiceCipherSha256] =
              safeVoice.voiceFileName;
        }
      }
    }

    final plainBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'title': title,
          'body': body,
          'senderLabel': senderLabel,
          'sealStyle': sealStyle.storageKey,
          if (cleanAnniv.isNotEmpty) 'linkedAnniversaryTitle': cleanAnniv,
          if (remoteSafePhotoPaths.isNotEmpty)
            'attachedPhotoPaths': remoteSafePhotoPaths,
          if (photoRefs.isNotEmpty) 'attachedPhotoRefs': photoRefs,
          if (safeVoice != null) 'voiceNote': safeVoice.toJson(),
          if (capsuleVoiceCipherSha256.isNotEmpty)
            'voiceCipherSha256': capsuleVoiceCipherSha256,
        }),
      ),
    );
    final encrypted = await coupleSpaceStore.encryptMediaBlob(
      blobHash: 'capsule:$capsuleId',
      plainBytes: plainBytes,
    );
    if (!authorized()) return false;
    if (encrypted == null || encrypted.length < 28) {
      // 严禁在端到端加密不可用时回退明文 Base64 外发。
      return false;
    }
    final sealedPayload =
        '${CoupleLibraryBridge._sealedCapsuleV2Prefix}${base64UrlEncode(encrypted)}';
    var queued = false;
    await _enqueueOutbound((spaceId) async {
      if (!authorized() || spaceId != sourceSpaceId) return;
      _outboundMutationCount += 1;
      final result = await coupleSpaceStore.deliverRemoteTimeCapsule(
        capsuleId: capsuleId,
        title: title,
        unlockAtMs: unlockAt.millisecondsSinceEpoch,
        sealedCiphertextB64: sealedPayload,
        sealStyle: sealStyle.storageKey,
        linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
      );
      queued = result.didMutateState && _isCurrentSpace(spaceId);
      if (!queued || !authorized()) return;
      if (safeVoice != null) {
        if (encryptedCapsuleVoice != null &&
            encryptedCapsuleVoice.length >= 28) {
          await _uploadOrQueueSharedVoiceBlob(
            voiceFileName: safeVoice.voiceFileName,
            logicalHash: capsuleVoiceLogicalHash,
            voiceCipherSha256: capsuleVoiceCipherSha256,
            encryptedVoice: encryptedCapsuleVoice,
          );
        } else {
          _pendingVoiceUploadFileNames.add(safeVoice.voiceFileName);
          coupleSpaceStore.requestPersist();
        }
      }
    });
    return queued;
  }

  List<Map<String, String>> _collectSafeCapsulePhotoRefs(
    List<String> safePhotoPaths,
  ) {
    if (safePhotoPaths.isEmpty) return const <Map<String, String>>[];
    final refs = <Map<String, String>>[];
    for (final path in safePhotoPaths) {
      PhotoItem? matched;
      for (final album in libraryStore.albums) {
        if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
          continue;
        }
        for (final photo in album.photos) {
          if (photo.assetPath.trim() == path) {
            matched = photo;
            break;
          }
        }
        if (matched != null) break;
      }
      if (matched != null && _isSafePhotoForSync(matched)) {
        final sha = matched.sha256?.trim().toLowerCase() ?? '';
        refs.add(<String, String>{
          'photoId': matched.id,
          if (LanAddressGuard.isValidBlobHash(sha)) 'sha256': sha,
        });
      } else if (path.startsWith(PhotoImageProviders.syncBlobScheme)) {
        final hash = path
            .substring(PhotoImageProviders.syncBlobScheme.length)
            .trim()
            .toLowerCase();
        if (LanAddressGuard.isValidBlobHash(hash)) {
          refs.add(<String, String>{'sha256': hash});
        }
      }
    }
    return refs;
  }

  /// 启封伴侣远程投递的火漆时间胶囊：在破蜡启封瞬间才端到端解密完整载荷（正文/署名/印章/纪念日/附图/留声）
  /// 并写入本地 `RitualsStore`，同时向伴侣单次幂等同步已启封回执。
  Future<TimeCapsuleEntry?> openPartnerTimeCapsuleAndSync(
    String capsuleId, {
    bool early = false,
    DateTime? now,
  }) async {
    final store = ritualsStore;
    if (_disposed ||
        store == null ||
        CoupleLibraryBridge._isUnsafeText(capsuleId)) {
      return null;
    }
    final target = store.timeCapsuleById(capsuleId);
    if (target == null) return null;
    if (target.isOpened) return target;

    // R2-NS-10: 在解密密文与回写 RitualsStore 之前前置校验到期时间与提前启封权限，
    // 杜绝被拒提前破封的伴侣加密胶囊提前解密并将明文署名/印章/附图/语音落盘泄密。
    final effectiveNow = now ?? DateTime.now();
    if (!target.isDueAt(effectiveNow) && (!early || !target.canEarlyOpen)) {
      return null;
    }

    final sourceSpaceId = coupleSpaceStore.space.spaceId;
    final decrypted = await _resolveAndHydratePartnerCapsuleBeforeOpen(target);
    final opened = await store.openTimeCapsule(
      target.id,
      early: early,
      now: effectiveNow,
      libraryStore: libraryStore,
      resolvedBody: decrypted?.body,
    );
    if (opened != null) {
      if (_isCurrentSpace(sourceSpaceId) && opened.voiceNote != null) {
        unawaited(
          ensureSyncedVoiceNoteLocal(
            voiceFileName: opened.voiceNote!.voiceFileName,
            voiceCipherSha256: decrypted?.voiceCipherSha256,
          ),
        );
      }
      if (_isCurrentSpace(sourceSpaceId) &&
          coupleSpaceStore.mergeEngine.capsules[target.id]?.isOpened != true) {
        await _enqueueOutbound((spaceId) async {
          _outboundMutationCount += 1;
          await coupleSpaceStore.openRemoteTimeCapsule(target.id);
        });
      }
    }
    return opened;
  }

  Future<
    ({
      String body,
      String? senderLabel,
      WaxSealStyle? sealStyle,
      String? linkedAnniversaryTitle,
      List<String> attachedPhotoPaths,
      VoiceNoteAttachment? voiceNote,
      String? voiceCipherSha256,
    })?
  >
  _resolveAndHydratePartnerCapsuleBeforeOpen(TimeCapsuleEntry target) async {
    final store = ritualsStore;
    final rawSealed = target.sealedCiphertextB64?.trim() ?? '';
    if (rawSealed.isEmpty) return null;
    final payload = await _decryptSealedCapsulePayload(
      capsuleId: target.id,
      rawSealed: rawSealed,
    );
    if (payload == null) return null;

    if (store != null && !target.isOpened) {
      final mergedSender =
          (payload.senderLabel != null &&
              payload.senderLabel!.trim().isNotEmpty)
          ? payload.senderLabel!.trim()
          : target.senderLabel;
      final mergedSeal = payload.sealStyle ?? target.sealStyle;
      final mergedAnniv =
          (payload.linkedAnniversaryTitle != null &&
              payload.linkedAnniversaryTitle!.trim().isNotEmpty)
          ? payload.linkedAnniversaryTitle!.trim()
          : target.linkedAnniversaryTitle;
      final mergedPhotos = payload.attachedPhotoPaths.isNotEmpty
          ? payload.attachedPhotoPaths
          : target.attachedPhotoPaths;
      final mergedVoice = payload.voiceNote ?? target.voiceNote;
      final needsHydrate =
          mergedSender != target.senderLabel ||
          mergedSeal != target.sealStyle ||
          mergedAnniv != target.linkedAnniversaryTitle ||
          !listEquals(mergedPhotos, target.attachedPhotoPaths) ||
          mergedVoice != target.voiceNote;
      if (needsHydrate) {
        await store.importPartnerCapsule(
          target.copyWith(
            senderLabel: mergedSender,
            sealStyle: mergedSeal,
            linkedAnniversaryTitle: mergedAnniv,
            attachedPhotoPaths: mergedPhotos,
            voiceNote: mergedVoice,
          ),
          libraryStore: libraryStore,
        );
      }
    }
    return payload;
  }

  Future<
    ({
      String body,
      String? senderLabel,
      WaxSealStyle? sealStyle,
      String? linkedAnniversaryTitle,
      List<String> attachedPhotoPaths,
      VoiceNoteAttachment? voiceNote,
      String? voiceCipherSha256,
    })?
  >
  _decryptSealedCapsulePayload({
    required String capsuleId,
    required String rawSealed,
  }) async {
    Map<String, dynamic>? decodedMap;
    try {
      // 安全铁律：伴侣同步时间胶囊严格强制 v2_enc: AEAD 密文格式，严禁对无前缀 Base64 走明文降级解析！
      if (!rawSealed.startsWith(CoupleLibraryBridge._sealedCapsuleV2Prefix)) {
        return null;
      }
      final b64 = rawSealed.substring(
        CoupleLibraryBridge._sealedCapsuleV2Prefix.length,
      );
      final encrypted = Uint8List.fromList(base64Url.decode(b64));
      if (encrypted.length < 28) return null;
      final plain = await coupleSpaceStore.decryptMediaBlob(
        blobHash: 'capsule:$capsuleId',
        encryptedBytes: encrypted,
      );
      if (plain == null || plain.isEmpty) return null;
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is Map) {
        decodedMap = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      return null;
    }
    if (decodedMap == null) return null;

    final body = (decodedMap['body'] as String?) ?? '';
    final rawSender = (decodedMap['senderLabel'] as String?)?.trim();
    final safeSender =
        rawSender != null &&
            rawSender.isNotEmpty &&
            !CoupleLibraryBridge._isUnsafeText(rawSender)
        ? rawSender
        : null;
    final rawSeal = (decodedMap['sealStyle'] as String?)?.trim();
    final sealStyle = rawSeal != null && rawSeal.isNotEmpty
        ? WaxSealStyle.fromStorage(rawSeal)
        : null;
    final rawAnniv = (decodedMap['linkedAnniversaryTitle'] as String?)?.trim();
    final safeAnniv =
        rawAnniv != null &&
            rawAnniv.isNotEmpty &&
            !CoupleLibraryBridge._isUnsafeText(rawAnniv)
        ? rawAnniv
        : null;

    // 严格白名单解析远端胶囊附图：仅允许匹配本机公开共享图库已有照片、内置 assets/ 或合法 sync://blob/<64-hex>，
    // 一律丢弃远端任意外部本地文件路径（fallbackPath / 任意绝对路径）。
    final resolvedPhotos = <String>[];
    final rawRefs = decodedMap['attachedPhotoRefs'];
    if (rawRefs is List) {
      for (final item in rawRefs) {
        if (item is! Map) continue;
        final sha = (item['sha256'] as String?)?.trim().toLowerCase() ?? '';
        final photoId = (item['photoId'] as String?)?.trim() ?? '';
        String? localMatch;
        if (sha.isNotEmpty || photoId.isNotEmpty) {
          for (final album in libraryStore.albums) {
            if (layerForAlbum(album.albumId) != SpaceIsolationLayer.shared) {
              continue;
            }
            for (final photo in album.photos) {
              if (!_isSafePhotoForSync(photo)) continue;
              final pSha = photo.sha256?.trim().toLowerCase() ?? '';
              if ((sha.isNotEmpty && pSha == sha) ||
                  (photoId.isNotEmpty && photo.id == photoId)) {
                localMatch = photo.assetPath.trim();
                break;
              }
            }
            if (localMatch != null && localMatch.isNotEmpty) break;
          }
        }
        if (localMatch != null &&
            localMatch.isNotEmpty &&
            !CoupleLibraryBridge._isVaultPath(localMatch)) {
          if (!resolvedPhotos.contains(localMatch)) {
            resolvedPhotos.add(localMatch);
          }
        } else if (LanAddressGuard.isValidBlobHash(sha)) {
          final syncUri = '${PhotoImageProviders.syncBlobScheme}$sha';
          if (!resolvedPhotos.contains(syncUri)) {
            resolvedPhotos.add(syncUri);
          }
        }
      }
    }
    final rawPaths = decodedMap['attachedPhotoPaths'];
    if (rawPaths is List) {
      for (final item in rawPaths) {
        final p = item?.toString().trim() ?? '';
        if (p.isEmpty) continue;
        if (CoupleLibraryBridge._isAllowedPortableCapsulePhotoPath(p)) {
          final normalized = p.startsWith(PhotoImageProviders.syncBlobScheme)
              ? '${PhotoImageProviders.syncBlobScheme}${p.substring(PhotoImageProviders.syncBlobScheme.length).trim().toLowerCase()}'
              : p;
          if (!resolvedPhotos.contains(normalized)) {
            resolvedPhotos.add(normalized);
          }
        }
      }
    }

    VoiceNoteAttachment? safeVoice;
    String? safeVoiceCipherSha256;
    final parsedVoice = VoiceNoteAttachment.fromJson(decodedMap['voiceNote']);
    if (parsedVoice != null &&
        VoiceNoteAttachment.isValidFileName(parsedVoice.voiceFileName) &&
        !CoupleLibraryBridge._isVaultPath(parsedVoice.voiceFileName) &&
        !CoupleLibraryBridge._isUnsafeText(parsedVoice.voiceFileName)) {
      safeVoice = parsedVoice;
      final logicalHash = CoupleLibraryBridge.voiceRemoteBlobHashForFileName(
        parsedVoice.voiceFileName,
      );
      _voiceFileNameByBlobHash[logicalHash] = parsedVoice.voiceFileName;
      final rawVoiceCipherSha =
          (decodedMap['voiceCipherSha256'] as String?)?.trim().toLowerCase() ??
          '';
      if (LanAddressGuard.isValidBlobHash(rawVoiceCipherSha)) {
        safeVoiceCipherSha256 = rawVoiceCipherSha;
        final changed =
            _voiceCipherShaByFileName[parsedVoice.voiceFileName] !=
            rawVoiceCipherSha;
        _voiceCipherShaByFileName[parsedVoice.voiceFileName] =
            rawVoiceCipherSha;
        _voiceFileNameByBlobHash[rawVoiceCipherSha] = parsedVoice.voiceFileName;
        if (changed) {
          coupleSpaceStore.requestPersist();
        }
      }
    }

    return (
      body: body,
      senderLabel: safeSender,
      sealStyle: sealStyle,
      linkedAnniversaryTitle: safeAnniv,
      attachedPhotoPaths: List<String>.unmodifiable(resolvedPhotos),
      voiceNote: safeVoice,
      voiceCipherSha256: safeVoiceCipherSha256,
    );
  }

  // ==================== 本地 AlbumLibraryStore -> CoupleSpaceStore 监听 ====================

  void _onLocalLibraryMutation(LocalLibraryMutationEvent event) {
    // 单人未配对或正在回放远端变更时绝对 0 触发、0 额外开销！
    if (_disposed || _isApplyingRemote || !coupleSpaceStore.isPaired) {
      return;
    }

    switch (event.kind) {
      case LocalLibraryMutationKind.albumCreated:
        _handleLocalAlbumCreated(event);
      case LocalLibraryMutationKind.albumUpdated:
        _handleLocalAlbumUpdated(event);
      case LocalLibraryMutationKind.photosAdded:
        _handleLocalPhotosAdded(event);
      case LocalLibraryMutationKind.photoMetaUpdated:
        _handleLocalPhotoMetaUpdated(event);
      case LocalLibraryMutationKind.photosReordered:
        _handleLocalPhotosReordered(event);
      case LocalLibraryMutationKind.photosSoftDeleted:
      case LocalLibraryMutationKind.photosDeleted:
        _handleLocalPhotosTrashed(event);
      case LocalLibraryMutationKind.trashRestored:
        _handleLocalTrashRestored(event);
      case LocalLibraryMutationKind.anniversaryUpdated:
        _handleLocalAnniversaryUpdated(event);
      case LocalLibraryMutationKind.albumDeleted:
      case LocalLibraryMutationKind.albumSoftDeleted:
        _handleLocalAlbumRemoved(event);
      case LocalLibraryMutationKind.photosMoved:
        _handleLocalPhotosMoved(event);
      case LocalLibraryMutationKind.coupleProfileUpdated:
        _handleLocalCoupleProfileUpdated(event);
    }
  }

  void _handleLocalAlbumRemoved(LocalLibraryMutationEvent event) {
    final albumId = event.albumId.trim();
    if (albumId.isEmpty || CoupleLibraryBridge._isUnsafeText(albumId)) return;
    final layer = layerForAlbum(albumId);
    _albumLayers.remove(albumId);
    _purgePendingPhotoMediaForAlbum(albumId);
    coupleSpaceStore.requestPersist();
    if (layer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final idsToTrash = event.photoIds.isNotEmpty
        ? event.photoIds
        : (event.album?.photos.map((p) => p.id).toList(growable: false) ??
              const <String>[]);
    if (idsToTrash.isEmpty) return;
    _enqueueOutbound((spaceId) async {
      for (final pid in idsToTrash) {
        if (!_isCurrentSpace(spaceId)) return;
        if (CoupleLibraryBridge._isUnsafeText(pid)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.requestTrashPhoto(
          photoId: pid,
          confirmedByBoth: false,
        );
      }
    });
  }

  void _handleLocalPhotosMoved(LocalLibraryMutationEvent event) {
    // albumId is the source. Never infer the destination from it.
    final legacyTarget = event.payload['targetAlbumId'];
    final targetAlbumId = event.secondaryAlbumId.trim().isNotEmpty
        ? event.secondaryAlbumId.trim()
        : legacyTarget is String ? legacyTarget.trim() : '';
    if (targetAlbumId.isEmpty ||
        CoupleLibraryBridge._isUnsafeText(targetAlbumId)) {
      return;
    }
    final targetLayer = layerForAlbum(targetAlbumId);
    if (targetLayer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final targetAlbum = libraryStore.albumById(targetAlbumId);
    if (targetAlbum == null) return;
    final movedIds = event.photoIds.isNotEmpty
        ? event.photoIds.toSet()
        : event.photos.map((p) => p.id).toSet();
    final movedPhotos = targetAlbum.photos.where((p) => movedIds.contains(p.id));
    if (movedPhotos.isEmpty) return;
    _enqueueOutbound((spaceId) async {
      for (final photo in movedPhotos) {
        if (!_isSafePhotoForSync(photo)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        final effectiveSha = (photo.sha256 ?? '').trim();
        final preserved = _preserveExistingHealthyHashes(
          _canonicalPhotoIdForMedia(photo.id),
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(targetAlbumId) != targetLayer) {
          return;
        }
        _outboundMutationCount += 1;
        final motion = await _motionDescriptor(photo, targetAlbumId);
        if (!_isCurrentSpace(spaceId) || layerForAlbum(targetAlbumId) != targetLayer) return;
        // A second move can happen while the first is queued or reading motion data.
        final current = libraryStore.albumById(targetAlbumId);
        if (current == null ||
            (!identical(current, targetAlbum) &&
                !current.photos.any((p) =>
                    p.id == photo.id &&
                    p.assetPath == photo.assetPath &&
                    p.sha256 == photo.sha256))) {
          continue;
        }
        await coupleSpaceStore.addPhoto(
          photoId: photo.id,
          editFields: photoEditDelta(null, photo),
          albumId: targetAlbumId,
          motion: motion,
          sha256: effectiveSha,
          caption: photo.caption,
          location: photo.location,
          dateLabel: photo.dateLabel,
          timeLabel: CoupleLibraryBridge._sourcePhotoTimeLabel(photo),
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          thumbBlobHash: preserved.thumbBlobHash,
          originalBlobHash: preserved.originalBlobHash,
          thumbBlobEpoch: preserved.thumbBlobEpoch,
          originalBlobEpoch: preserved.originalBlobEpoch,
          replacesThumbBlobHashes: preserved.replacesThumbBlobHashes,
          replacesOriginalBlobHashes: preserved.replacesOriginalBlobHashes,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: targetLayer,
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(targetAlbumId) != targetLayer) {
          return;
        }
        if (targetLayer == SpaceIsolationLayer.shared &&
            coupleSpaceStore.activeTransport == null) {
          _registerPendingPhotoMediaTiersIfEligible(
            spaceId: spaceId,
            albumId: targetAlbumId,
            photo: photo,
          );
        }
        _scheduleBackgroundSha256BackfillAndUpload(
          albumId: targetAlbumId,
          photo: photo,
          layer: targetLayer,
          allowMediaUpload: true,
        );
      }
    });
  }

  void _handleLocalCoupleProfileUpdated(LocalLibraryMutationEvent event) {
    final selfName = (event.payload['selfName'] as String?)?.trim() ?? '';
    if (selfName.isEmpty || CoupleLibraryBridge._isUnsafeText(selfName)) return;
    coupleSpaceStore.updateMyDisplayName(selfName);
  }

  void _handleLocalAlbumCreated(LocalLibraryMutationEvent event) {
    final album = event.album;
    if (album == null) return;
    if (CoupleLibraryBridge._isUnsafeText(album.albumId) ||
        CoupleLibraryBridge._isUnsafeText(album.title) ||
        CoupleLibraryBridge._isUnsafeText(album.subtitle)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final layer = layerForAlbum(album.albumId);
    if (layer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }

    _enqueueOutbound((spaceId) async {
      if (layerForAlbum(album.albumId) != layer) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.configureAlbumCollab(
        albumId: album.albumId,
        title: album.title,
        mode: layer == SpaceIsolationLayer.surpriseDraft
            ? AlbumCollabMode.surpriseBox
            : AlbumCollabMode.equal,
        layer: layer,
      );
      for (final photo in album.photos) {
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(album.albumId) != layer) {
          return;
        }
        if (!_isSafePhotoForSync(photo)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        final effectiveSha = (photo.sha256 ?? '').trim();
        final preserved = _preserveExistingHealthyHashes(
          _canonicalPhotoIdForMedia(photo.id),
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(album.albumId) != layer) {
          return;
        }
        _outboundMutationCount += 1;
        final motion = await _motionDescriptor(photo, album.albumId);
        if (!_isCurrentSpace(spaceId) || layerForAlbum(album.albumId) != layer) return;
        await coupleSpaceStore.addPhoto(
          photoId: photo.id,
          editFields: photoEditDelta(null, photo),
          albumId: album.albumId,
          motion: motion,
          sha256: effectiveSha,
          caption: photo.caption,
          location: photo.location,
          dateLabel: photo.dateLabel,
          timeLabel: CoupleLibraryBridge._sourcePhotoTimeLabel(photo),
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          thumbBlobHash: preserved.thumbBlobHash,
          originalBlobHash: preserved.originalBlobHash,
          thumbBlobEpoch: preserved.thumbBlobEpoch,
          originalBlobEpoch: preserved.originalBlobEpoch,
          replacesThumbBlobHashes: preserved.replacesThumbBlobHashes,
          replacesOriginalBlobHashes: preserved.replacesOriginalBlobHashes,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: layer,
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(album.albumId) != layer) {
          return;
        }
        if (layer == SpaceIsolationLayer.shared &&
            coupleSpaceStore.activeTransport == null) {
          _registerPendingPhotoMediaTiersIfEligible(
            spaceId: spaceId,
            albumId: album.albumId,
            photo: photo,
          );
        }
        _scheduleBackgroundSha256BackfillAndUpload(
          albumId: album.albumId,
          photo: photo,
          layer: layer,
          allowMediaUpload: true,
        );
      }
    });
  }

  void _handleLocalAlbumUpdated(LocalLibraryMutationEvent event) {
    final album = event.album;
    if (album == null) return;
    if (CoupleLibraryBridge._isUnsafeText(album.albumId) ||
        CoupleLibraryBridge._isUnsafeText(album.title)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final layer = layerForAlbum(album.albumId);
    if (layer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final existingMeta = coupleSpaceStore.mergeEngine.albums[album.albumId];
    _enqueueOutbound((spaceId) async {
      if (layerForAlbum(album.albumId) != layer) return;
      _outboundMutationCount += 1;
      await coupleSpaceStore.configureAlbumCollab(
        albumId: album.albumId,
        title: album.title,
        mode: existingMeta?.collabMode ?? AlbumCollabMode.equal,
        layer: layer,
        curatorMemberId: existingMeta?.curatorMemberId.isNotEmpty == true
            ? existingMeta!.curatorMemberId
            : coupleSpaceStore.myMemberId,
      );
    });
  }

  void _handleLocalPhotosAdded(LocalLibraryMutationEvent event) {
    if (CoupleLibraryBridge._isUnsafeText(event.albumId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    final layer = layerForAlbum(event.albumId);
    if (layer == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final safePhotos = <PhotoItem>[];
    for (final p in event.photos) {
      if (!_isSafePhotoForSync(p)) {
        _blockedVaultMutationCount += 1;
        continue;
      }
      safePhotos.add(p);
    }
    if (safePhotos.isEmpty) return;

    _enqueueOutbound((spaceId) async {
      for (final photo in safePhotos) {
        final effectiveSha = (photo.sha256 ?? '').trim();
        final preserved = _preserveExistingHealthyHashes(
          _canonicalPhotoIdForMedia(photo.id),
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(event.albumId) != layer) {
          return;
        }
        _outboundMutationCount += 1;
        final motion = await _motionDescriptor(photo, event.albumId);
        if (!_isCurrentSpace(spaceId) || layerForAlbum(event.albumId) != layer) return;
        await coupleSpaceStore.addPhoto(
          photoId: photo.id,
          editFields: photoEditDelta(null, photo),
          albumId: event.albumId,
          motion: motion,
          sha256: effectiveSha,
          caption: photo.caption,
          location: photo.location,
          dateLabel: photo.dateLabel,
          timeLabel: CoupleLibraryBridge._sourcePhotoTimeLabel(photo),
          weatherTag: photo.weatherTag,
          takenAtMs: photo.effectiveTakenAtMs,
          thumbBlobHash: preserved.thumbBlobHash,
          originalBlobHash: preserved.originalBlobHash,
          thumbBlobEpoch: preserved.thumbBlobEpoch,
          originalBlobEpoch: preserved.originalBlobEpoch,
          replacesThumbBlobHashes: preserved.replacesThumbBlobHashes,
          replacesOriginalBlobHashes: preserved.replacesOriginalBlobHashes,
          fileSizeBytes: photo.fileSizeBytes ?? 0,
          layerOverride: layer,
        );
        if (!_isCurrentSpace(spaceId) ||
            layerForAlbum(event.albumId) != layer) {
          return;
        }
        if (layer == SpaceIsolationLayer.shared &&
            coupleSpaceStore.activeTransport == null) {
          _registerPendingPhotoMediaTiersIfEligible(
            spaceId: spaceId,
            albumId: event.albumId,
            photo: photo,
          );
        }
        _scheduleBackgroundSha256BackfillAndUpload(
          albumId: event.albumId,
          photo: photo,
          layer: layer,
          allowMediaUpload: true,
        );
      }
    });
  }

  void _handleLocalPhotoMetaUpdated(LocalLibraryMutationEvent event) {
    final edits = event.payload['edits'];
    final owners = event.payload['owners'];
    if (edits is Map<String, Map<String, String>>) {
      _enqueueOutbound((spaceId) async {
        for (final e in edits.entries) {
          final albumId = owners is Map<String, String> ? owners[e.key] : event.albumId;
          if (albumId == null || CoupleLibraryBridge._isUnsafeText(albumId) ||
              CoupleLibraryBridge._isUnsafeText(e.key)) {continue;}
          await _sendPhotoEdits(spaceId, albumId, e.key, e.value);
        }
      });
      if (!event.payload.containsKey('caption')) return;
    }
    if (CoupleLibraryBridge._isUnsafeText(event.albumId) ||
        event.photoIds.isEmpty) {
      return;
    }
    if (layerForAlbum(event.albumId) == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final safePhotoIds = <String>[];
    for (final pid in event.photoIds) {
      if (CoupleLibraryBridge._isUnsafeText(pid)) {
        _blockedVaultMutationCount += 1;
        continue;
      }
      if (pid.trim().isNotEmpty) {
        safePhotoIds.add(pid.trim());
      }
    }
    if (safePhotoIds.isEmpty) return;
    final updates = <String, String>{};
    for (final field in const <String>[
      'caption',
      'location',
      'dateLabel',
      'timeLabel',
      'weatherTag',
    ]) {
      if (edits != null && field != 'caption') continue;
      final raw = event.payload[field];
      if (raw is String) {
        if (CoupleLibraryBridge._isUnsafeText(raw)) {
          _blockedVaultMutationCount += 1;
          return;
        }
        updates[field] = raw;
      }
    }
    if (updates.isEmpty) return;

    _enqueueOutbound((spaceId) async {
      for (final photoId in safePhotoIds) {
        for (final entry in updates.entries) {
          if (!_isCurrentSpace(spaceId) ||
              !_isAlbumDeliverable(event.albumId)) {
            return;
          }
          _outboundMutationCount += 1;
          await coupleSpaceStore.updatePhotoField(
            photoId: photoId,
            field: entry.key,
            value: entry.value,
          );
        }
      }
    });
  }

  Future<void> _sendPhotoEdits(String spaceId, String albumId, String id, Map<String,String> changes) async {
    for (final field in changes.entries) {
      if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(albumId) || isPhotoHiddenForMe(id)) return;
      if (CoupleLibraryBridge._isUnsafeText(field.key) || CoupleLibraryBridge._isUnsafeText(field.value) ||
          !validEditField(field.key, field.value)) {continue;}
      _outboundMutationCount++;
      await coupleSpaceStore.updatePhotoField(photoId:id, field:field.key, value:field.value);
    }
  }

  void _handleLocalPhotosReordered(LocalLibraryMutationEvent event) {
    if (CoupleLibraryBridge._isUnsafeText(event.albumId)) {
      _blockedVaultMutationCount += 1;
      return;
    }
    if (layerForAlbum(event.albumId) == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final rawOrdered = event.payload['orderedPhotoIds'];
    final orderedIds = rawOrdered is List
        ? rawOrdered.map((e) => e.toString()).toList(growable: false)
        : const <String>[];
    if (orderedIds.isEmpty) return;

    final movedId = event.payload['movedPhotoId'] as String?;
    final newIndex = event.payload['newIndex'] as int?;

    _enqueueOutbound((spaceId) async {
      if (!_isAlbumDeliverable(event.albumId)) return;
      if (movedId != null &&
          newIndex != null &&
          newIndex >= 0 &&
          newIndex < orderedIds.length) {
        String? beforeKey;
        String? afterKey;
        if (newIndex > 0) {
          final prevId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
            orderedIds[newIndex - 1],
          );
          beforeKey = coupleSpaceStore.mergeEngine.photos[prevId]?.orderKey;
        }
        if (newIndex + 1 < orderedIds.length) {
          final nextId = coupleSpaceStore.mergeEngine.resolveCanonicalPhotoId(
            orderedIds[newIndex + 1],
          );
          afterKey = coupleSpaceStore.mergeEngine.photos[nextId]?.orderKey;
        }
        // 若边界键已冲突或逆序，回退整本有序分配以确保严格单调。
        if (beforeKey != null &&
            afterKey != null &&
            FractionalIndex.compare(beforeKey, afterKey) >= 0) {
          final freshKeys = FractionalIndex.generateNBetween(
            null,
            null,
            orderedIds.length,
            jitterSeed: coupleSpaceStore.myDeviceId,
          );
          for (var i = 0; i < orderedIds.length; i++) {
            if (!_isCurrentSpace(spaceId) ||
                !_isAlbumDeliverable(event.albumId)) {
              return;
            }
            _outboundMutationCount += 1;
            await coupleSpaceStore.reorderPhoto(
              photoId: orderedIds[i],
              explicitOrderKey: freshKeys[i],
            );
          }
        } else {
          _outboundMutationCount += 1;
          await coupleSpaceStore.reorderPhoto(
            photoId: movedId,
            beforeOrderKey: beforeKey,
            afterOrderKey: afterKey,
          );
        }
      } else {
        final freshKeys = FractionalIndex.generateNBetween(
          null,
          null,
          orderedIds.length,
          jitterSeed: coupleSpaceStore.myDeviceId,
        );
        for (var i = 0; i < orderedIds.length; i++) {
          if (!_isCurrentSpace(spaceId) ||
              !_isAlbumDeliverable(event.albumId)) {
            return;
          }
          _outboundMutationCount += 1;
          await coupleSpaceStore.reorderPhoto(
            photoId: orderedIds[i],
            explicitOrderKey: freshKeys[i],
          );
        }
      }
    });
  }

  void _handleLocalPhotosTrashed(LocalLibraryMutationEvent event) {
    if (CoupleLibraryBridge._isUnsafeText(event.albumId) ||
        event.photoIds.isEmpty) {
      return;
    }
    final curSpaceId = coupleSpaceStore.space.spaceId.trim();
    if (curSpaceId.isNotEmpty) {
      for (final pid in event.photoIds) {
        _purgePendingPhotoMediaForPhoto(spaceId: curSpaceId, photoId: pid);
      }
    }
    if (layerForAlbum(event.albumId) == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    final confirmedSnapshot = Set<String>.of(_pendingConfirmedTrashIds);
    _enqueueOutbound((spaceId) async {
      for (final pid in event.photoIds) {
        if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(event.albumId)) {
          return;
        }
        if (CoupleLibraryBridge._isUnsafeText(pid)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.requestTrashPhoto(
          photoId: pid,
          confirmedByBoth: confirmedSnapshot.contains(pid),
        );
      }
    });
  }

  void _handleLocalTrashRestored(LocalLibraryMutationEvent event) {
    if (CoupleLibraryBridge._isUnsafeText(event.albumId) ||
        event.photoIds.isEmpty) {
      return;
    }
    if (layerForAlbum(event.albumId) == SpaceIsolationLayer.personal) {
      _skippedPrivateMutationCount += 1;
      return;
    }
    _enqueueOutbound((spaceId) async {
      for (final pid in event.photoIds) {
        if (!_isCurrentSpace(spaceId) || !_isAlbumDeliverable(event.albumId)) {
          return;
        }
        if (CoupleLibraryBridge._isUnsafeText(pid)) {
          _blockedVaultMutationCount += 1;
          continue;
        }
        _outboundMutationCount += 1;
        await coupleSpaceStore.restoreTrashedPhoto(pid);
      }
    });
  }

  void _handleLocalAnniversaryUpdated(LocalLibraryMutationEvent event) {
    final rawList = event.payload['anniversaries'];
    final primaryDate =
        (event.payload['primaryAnniversaryDate'] as String?) ?? '';
    if (rawList is! List) return;
    _enqueueOutbound((spaceId) async {
      final op = SyncOp(
        opId:
            'op_anniv_${coupleSpaceStore.myDeviceId}_${DateTime.now().microsecondsSinceEpoch}',
        spaceId: coupleSpaceStore.space.spaceId,
        authorMemberId: coupleSpaceStore.myMemberId,
        deviceId: coupleSpaceStore.myDeviceId,
        hlc: HlcTimestamp(
          physicalMs: DateTime.now().millisecondsSinceEpoch,
          logicalCounter: _outboundMutationCount + 1,
          deviceId: coupleSpaceStore.myDeviceId,
        ),
        type: SyncOpType.spaceMetaUpdate,
        entityId: coupleSpaceStore.space.spaceId,
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'anniversaries': rawList,
          'primaryAnniversaryDate': primaryDate,
        },
      );
      if (!SyncSecurityGuard.validateOp(op).isAllowed) {
        _blockedVaultMutationCount += 1;
        return;
      }
      _outboundMutationCount += 1;
      await coupleSpaceStore.submitCustomOp(op);
    });
  }

  // ==================== 远端 CoupleSpaceStore -> 本地三大 Store 确定性回放 ====================

  void _onRemoteOpsApplied(List<SyncOp> remoteOps) {
    if (_disposed || remoteOps.isEmpty) return;
    _applyingRemoteDepth += 1;
    try {
      libraryStore.runBatchSyncedMutations(() {
        final albumsNeedingReorder = <String>{};
        final affectedPhotoIds = <String>{};
        for (final op in remoteOps) {
          _replaySingleRemoteOp(op, albumsNeedingReorder, affectedPhotoIds);
        }
        final sortedPhotoIds = affectedPhotoIds.toList()..sort();
        for (final canonicalId in sortedPhotoIds) {
          _reconcileSyncedPhotoState(canonicalId, albumsNeedingReorder);
        }
        _applySyncedAlbumReorders(albumsNeedingReorder);
      });
    } finally {
      _applyingRemoteDepth -= 1;
    }
    if (!_disposed &&
        pendingPhotoMediaUploadCount > 0 &&
        _isTransportReadyForMediaUpload(coupleSpaceStore.activeTransport)) {
      unawaited(retryPendingPhotoMediaUploads(scanMissingShared: false));
    }
  }
}
