import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config/test_lab_flags.dart';
import '../models/couple_space_model.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import '../models/wax_envelope_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/voice_note_service.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/couple_postcard_exchange_panel.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/time_capsule_editor_sheet.dart';
import '../widgets/wax_delivery_glow_dialog.dart';
import '../widgets/wax_envelope_reveal_dialog.dart';

const String _kSealedCapsuleV2Prefix = 'v2_enc:';

/// 双人时光胶囊远端投递结果状态。
enum CoupleCapsuleDeliveryStatus {
  /// 单人本地模式，仅本地封存。
  localOnly,

  /// 已通过在线双人通道即时加密送达给伴侣。
  deliveredLive,

  /// 伴侣暂未连线，已加密安全封存进离线队列，连线后自动送达。
  queuedOffline,

  /// 加密或投递失败（本地胶囊已安全保留）。
  failed,
}

final RegExp _kCapsuleSyncBlobHex64Regex = RegExp(r'^[0-9a-f]{64}$');

bool _isSafeCapsulePublicPath(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return false;
  if (TimeCapsuleEntry.isForbiddenVaultPath(trimmed)) return false;
  final lower = trimmed.replaceAll('\\', '/').toLowerCase();
  if (lower.contains('..') || lower.contains('\u0000')) return false;
  return !lower.contains('/vault_staging/') &&
      !lower.contains('/restore_tx/') &&
      !lower.contains('/envelope_sessions/');
}

/// 统一解密时光胶囊密文载荷（新协议强制 `v2_enc:` AEAD 密文，默认禁止无前缀明文 Base64 降级）。
Future<Map<String, Object?>?> decodeSealedTimeCapsulePayload({
  required String capsuleId,
  required String rawSealed,
  CoupleSpaceStore? coupleSpaceStore,
  bool allowLegacyPlaintext = false,
}) async {
  final trimmed = rawSealed.trim();
  if (trimmed.isEmpty) return null;
  try {
    if (trimmed.startsWith(_kSealedCapsuleV2Prefix)) {
      if (coupleSpaceStore == null) return null;
      final b64 = trimmed.substring(_kSealedCapsuleV2Prefix.length);
      final encrypted = Uint8List.fromList(
        base64Url.decode(base64Url.normalize(b64)),
      );
      final plain = await coupleSpaceStore.decryptMediaBlob(
        blobHash: 'capsule:$capsuleId',
        encryptedBytes: encrypted,
      );
      if (plain == null || plain.isEmpty) return null;
      final parsed = jsonDecode(utf8.decode(plain));
      if (parsed is Map) {
        return parsed.map((k, v) => MapEntry(k.toString(), v));
      }
      return null;
    }
    if (!allowLegacyPlaintext) {
      return null;
    }
    final normalized = base64Url.normalize(trimmed);
    final decodedText = utf8.decode(base64Url.decode(normalized));
    final parsed = jsonDecode(decodedText);
    if (parsed is Map) {
      return parsed.map((k, v) => MapEntry(k.toString(), v));
    }
  } catch (_) {}
  return null;
}

String _normalizeSealedCiphertextForBridge(String rawSealed) {
  final trimmed = rawSealed.trim();
  if (trimmed.startsWith(_kSealedCapsuleV2Prefix)) {
    final body = trimmed.substring(_kSealedCapsuleV2Prefix.length);
    return '$_kSealedCapsuleV2Prefix${base64Url.normalize(body)}';
  }
  return trimmed;
}

List<String> _resolveDecodedCapsulePhotoPaths(
  Map<String, Object?> parsed, {
  AlbumLibraryStore? libraryStore,
  CoupleLibraryBridge? coupleLibraryBridge,
}) {
  final resolved = <String>[];
  final seen = <String>{};

  final publicById = <String, String>{};
  final publicBySha = <String, String>{};
  final publicAssetPaths = <String>{};
  if (libraryStore != null) {
    for (final entry in libraryStore.allPhotoEntries()) {
      final path = entry.photo.assetPath.trim();
      if (!_isSafeCapsulePublicPath(path)) continue;
      publicById[entry.photo.id] = path;
      publicAssetPaths.add(path);
      final sha = entry.photo.sha256?.trim().toLowerCase();
      if (sha != null && sha.isNotEmpty) {
        publicBySha[sha] = path;
      }
    }
  }

  void addWhitelistedPath(String? candidate) {
    final p = candidate?.trim() ?? '';
    if (p.isEmpty || !_isSafeCapsulePublicPath(p)) return;
    if (seen.add(p)) {
      resolved.add(p);
    }
  }

  String? tryResolveSafeSyncBlobUri(String rawUri) {
    final clean = rawUri.trim();
    if (!clean.startsWith(PhotoImageProviders.syncBlobScheme)) return null;
    final blobKey = PhotoImageProviders.extractSyncBlobKey(clean)?.toLowerCase();
    if (blobKey == null || !_kCapsuleSyncBlobHex64Regex.hasMatch(blobKey)) {
      return null;
    }
    if (publicBySha.containsKey(blobKey)) {
      return publicBySha[blobKey];
    }
    if (coupleLibraryBridge != null) {
      unawaited(
        coupleLibraryBridge
            .ensureSyncedPhotoBlobLocal(
              blobKey: blobKey,
              tier: SyncBlobTier.thumbnail,
            )
            .catchError((Object _) => null),
      );
    }
    return '${PhotoImageProviders.syncBlobScheme}$blobKey';
  }

  // 严格白名单：仅允许匹配本机公开库、内置 assets/ 资源或 sync://blob/<64-hex>，丢弃任意外部绝对本地路径。
  void tryAddRemoteCandidate(String rawPath) {
    final p = rawPath.trim();
    if (p.isEmpty || !_isSafeCapsulePublicPath(p)) return;
    final syncResolved = tryResolveSafeSyncBlobUri(p);
    if (syncResolved != null) {
      addWhitelistedPath(syncResolved);
      return;
    }
    if (p.startsWith('assets/') || publicAssetPaths.contains(p)) {
      addWhitelistedPath(p);
    }
  }

  final rawRefs = parsed['attachedPhotoRefs'];
  if (rawRefs is List) {
    for (final item in rawRefs) {
      if (item is! Map) continue;
      final photoId = item['photoId']?.toString().trim() ?? '';
      final sha = item['sha256']?.toString().trim().toLowerCase() ?? '';
      final syncUri = item['syncBlobUri']?.toString().trim() ?? '';
      final fallbackPath = item['assetPath']?.toString().trim() ?? '';
      if (photoId.isNotEmpty && publicById.containsKey(photoId)) {
        addWhitelistedPath(publicById[photoId]);
        continue;
      }
      if (sha.isNotEmpty && publicBySha.containsKey(sha)) {
        addWhitelistedPath(publicBySha[sha]);
        continue;
      }
      final resolvedSync = tryResolveSafeSyncBlobUri(syncUri);
      if (resolvedSync != null) {
        addWhitelistedPath(resolvedSync);
        continue;
      }
      if (sha.isNotEmpty && _kCapsuleSyncBlobHex64Regex.hasMatch(sha)) {
        final synthesized = tryResolveSafeSyncBlobUri(
          '${PhotoImageProviders.syncBlobScheme}$sha',
        );
        if (synthesized != null) {
          addWhitelistedPath(synthesized);
          continue;
        }
      }
      tryAddRemoteCandidate(fallbackPath);
    }
  }

  final rawPaths = parsed['attachedPhotoPaths'];
  if (rawPaths is List) {
    for (final item in rawPaths) {
      final p = item?.toString().trim() ?? '';
      tryAddRemoteCandidate(p);
    }
  }

  return List<String>.unmodifiable(resolved);
}

TimeCapsuleEntry _applyDecodedPayloadToCapsule(
  TimeCapsuleEntry base,
  Map<String, Object?> parsed, {
  AlbumLibraryStore? libraryStore,
  CoupleLibraryBridge? coupleLibraryBridge,
  bool clearSealedForReveal = false,
}) {
  final decodedBody = (parsed['body'] as String?)?.trim() ?? '';
  final decodedSender = (parsed['senderLabel'] as String?)?.trim() ?? '';
  final rawStyle = parsed['sealStyle']?.toString().trim() ?? '';
  final rawAnniv = parsed['linkedAnniversaryTitle']?.toString().trim() ?? '';
  final decodedPhotos = _resolveDecodedCapsulePhotoPaths(
    parsed,
    libraryStore: libraryStore,
    coupleLibraryBridge: coupleLibraryBridge,
  );
  final decodedVoice = VoiceNoteAttachment.fromJson(parsed['voiceNote']);
  final decodedVoiceCipherSha =
      parsed['voiceCipherSha256']?.toString().trim() ?? '';
  if (decodedVoice != null && coupleLibraryBridge != null) {
    unawaited(
      coupleLibraryBridge
          .ensureSyncedVoiceNoteLocal(
            voiceFileName: decodedVoice.voiceFileName,
            voiceCipherSha256: decodedVoiceCipherSha.isNotEmpty
                ? decodedVoiceCipherSha
                : null,
          )
          .catchError((Object _) => false),
    );
  }

  return base.copyWith(
    body: decodedBody.isNotEmpty ? decodedBody : base.body,
    senderLabel: decodedSender.isNotEmpty ? decodedSender : base.senderLabel,
    sealStyle: rawStyle.isNotEmpty
        ? WaxSealStyle.fromStorage(rawStyle)
        : base.sealStyle,
    linkedAnniversaryTitle: rawAnniv.isNotEmpty
        ? rawAnniv
        : base.linkedAnniversaryTitle,
    attachedPhotoPaths: base.attachedPhotoPaths.isEmpty &&
            decodedPhotos.isNotEmpty
        ? decodedPhotos
        : null,
    voiceNote: base.voiceNote == null && decodedVoice != null
        ? decodedVoice
        : null,
    clearSealedCiphertext: clearSealedForReveal && decodedBody.isNotEmpty,
  );
}

/// 将已创建的本地时光胶囊完整加密投递给已配对伴侣（完整携带正文、印章、署名、纪念日、附图公开标识与留声）。
///
/// 明确区分「实时送达在线伴侣（`deliveredLive`）」与「未连线离线入队（`queuedOffline`）」。
Future<CoupleCapsuleDeliveryStatus> deliverTimeCapsuleToCoupleSpace({
  required TimeCapsuleEntry capsule,
  required CoupleSpaceStore? coupleSpaceStore,
  AlbumLibraryStore? libraryStore,
  CoupleLibraryBridge? coupleLibraryBridge,
}) async {
  if (coupleSpaceStore == null || !coupleSpaceStore.isPaired) {
    return CoupleCapsuleDeliveryStatus.localOnly;
  }
  try {
    // R2-P1-APP-03: 优先统一经由 CoupleLibraryBridge（或 Store 注册的 Bridge 钩子）加密密封并投递，
    // 确保离线语音入补传队列、过滤本机绝对路径、完整透传 sealStyle/linkedAnniversaryTitle。
    final bool? bridgeOk = coupleLibraryBridge != null
        ? await coupleLibraryBridge.deliverExistingTimeCapsuleToPartner(capsule)
        : (coupleSpaceStore.onDeliverTimeCapsuleViaBridge != null
              ? await coupleSpaceStore.onDeliverTimeCapsuleViaBridge!(
                  capsuleId: capsule.id,
                  title: capsule.title,
                  body: capsule.body,
                  unlockAt: DateTime.fromMillisecondsSinceEpoch(
                    capsule.unlockAtMs,
                  ),
                  senderLabel: capsule.senderLabel,
                  sealStyleKey: capsule.sealStyle.storageKey,
                  linkedAnniversaryTitle: capsule.linkedAnniversaryTitle,
                  attachedPhotoPaths: capsule.attachedPhotoPaths,
                  voiceNoteJson: capsule.voiceNote?.toJson(),
                )
              : null);
    if (bridgeOk != null) {
      if (!bridgeOk &&
          !coupleSpaceStore.mergeEngine.capsules.containsKey(capsule.id)) {
        return CoupleCapsuleDeliveryStatus.failed;
      }
      final bool liveDelivered =
          coupleSpaceStore.hasLiveConnectedPeer &&
          !coupleSpaceStore.hasPendingOfflineQueue &&
          coupleSpaceStore.syncStatus != CoupleSyncStatus.pendingOfflineQueue;
      return liveDelivered
          ? CoupleCapsuleDeliveryStatus.deliveredLive
          : CoupleCapsuleDeliveryStatus.queuedOffline;
    }

    final safePhotos = capsule.attachedPhotoPaths
        .map((p) => p.trim())
        .where(_isSafeCapsulePublicPath)
        .toList(growable: false);
    // 同步胶囊载荷只携带白名单可移植逻辑路径（assets/ 或 sync://blob/<64-hex>），
    // 本机文件系统绝对路径绝不写入 attachedPhotoPaths，仅通过 attachedPhotoRefs 传递公开照片 ID/SHA。
    final remoteSafePhotoPaths = safePhotos
        .where(
          (p) =>
              p.startsWith('assets/') ||
              p.startsWith(PhotoImageProviders.syncBlobScheme),
        )
        .toList(growable: false);

    final photoRefs = <Map<String, Object?>>[];
    if (safePhotos.isNotEmpty) {
      final byPath = <String, ({String id, String? sha256})>{};
      if (libraryStore != null) {
        for (final entry in libraryStore.allPhotoEntries()) {
          final p = entry.photo.assetPath.trim();
          if (_isSafeCapsulePublicPath(p)) {
            byPath[p] = (
              id: entry.photo.id,
              sha256: entry.photo.sha256?.trim().toLowerCase(),
            );
          }
        }
      }
      for (final path in safePhotos) {
        final matched = byPath[path];
        final existingBlobKey = PhotoImageProviders.extractSyncBlobKey(path);
        final sha = matched?.sha256 ?? existingBlobKey;
        final syncUri = existingBlobKey != null
            ? path
            : ((sha != null && sha.isNotEmpty)
                  ? '${PhotoImageProviders.syncBlobScheme}$sha'
                  : null);
        photoRefs.add(<String, Object?>{
          if (matched != null) 'photoId': matched.id,
          if (sha != null && sha.isNotEmpty) 'sha256': sha,
          'syncBlobUri': ?syncUri,
          if (path.startsWith('assets/') ||
              path.startsWith(PhotoImageProviders.syncBlobScheme))
            'assetPath': path,
        });
      }
    }

    final voiceNote = capsule.voiceNote;
    String voiceCipherSha256 = '';
    if (voiceNote != null &&
        VoiceNoteAttachment.isValidFileName(voiceNote.voiceFileName)) {
      try {
        final voiceBytes = await VoiceNoteService.instance.readVoiceFileBytes(
          voiceNote.voiceFileName,
        );
        if (voiceBytes != null && voiceBytes.isNotEmpty) {
          final logicalHash = CoupleLibraryBridge.voiceRemoteBlobHashForFileName(
            voiceNote.voiceFileName,
          );
          final encryptedVoice = await coupleSpaceStore.encryptMediaBlob(
            blobHash: logicalHash,
            plainBytes: voiceBytes,
          );
          if (encryptedVoice != null && encryptedVoice.length >= 28) {
            voiceCipherSha256 = SyncCryptoHelper.sha256BytesHex(encryptedVoice);
            final activeTransport = coupleSpaceStore.activeTransport;
            if (activeTransport != null) {
              await coupleSpaceStore.uploadEncryptedBlob(
                blobHash: logicalHash,
                tier: SyncBlobTier.voiceNote,
                encryptedBytes: encryptedVoice,
              );
            }
          }
        }
      } catch (_) {}
    }

    final cleanAnniv = capsule.linkedAnniversaryTitle?.trim() ?? '';
    final plainBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(<String, Object?>{
          'title': capsule.title,
          'body': capsule.body,
          'senderLabel': capsule.senderLabel,
          'sealStyle': capsule.sealStyle.storageKey,
          if (cleanAnniv.isNotEmpty) 'linkedAnniversaryTitle': cleanAnniv,
          if (remoteSafePhotoPaths.isNotEmpty)
            'attachedPhotoPaths': remoteSafePhotoPaths,
          if (photoRefs.isNotEmpty) 'attachedPhotoRefs': photoRefs,
          if (voiceNote != null) 'voiceNote': voiceNote.toJson(),
          if (voiceCipherSha256.isNotEmpty)
            'voiceCipherSha256': voiceCipherSha256,
        }),
      ),
    );
    final encrypted = await coupleSpaceStore.encryptMediaBlob(
      blobHash: 'capsule:${capsule.id}',
      plainBytes: plainBytes,
    );
    if (encrypted == null || encrypted.length < 28) {
      return CoupleCapsuleDeliveryStatus.failed;
    }
    final sealedPayload =
        '$_kSealedCapsuleV2Prefix${base64UrlEncode(encrypted)}';
    final res = await coupleSpaceStore.deliverRemoteTimeCapsule(
      capsuleId: capsule.id,
      title: capsule.title,
      unlockAtMs: capsule.unlockAtMs,
      sealedCiphertextB64: sealedPayload,
      sealStyle: capsule.sealStyle.storageKey,
      linkedAnniversaryTitle: cleanAnniv.isEmpty ? null : cleanAnniv,
    );
    if (!res.didMutateState &&
        !coupleSpaceStore.mergeEngine.capsules.containsKey(capsule.id)) {
      return CoupleCapsuleDeliveryStatus.failed;
    }
    final bool liveDelivered =
        coupleSpaceStore.hasLiveConnectedPeer &&
        !coupleSpaceStore.hasPendingOfflineQueue &&
        coupleSpaceStore.syncStatus != CoupleSyncStatus.pendingOfflineQueue;
    return liveDelivered
        ? CoupleCapsuleDeliveryStatus.deliveredLive
        : CoupleCapsuleDeliveryStatus.queuedOffline;
  } catch (_) {
    return CoupleCapsuleDeliveryStatus.failed;
  }
}

/// 统一时光胶囊启封协调入口（供首页到期弹窗、拾光月历、胶囊珍藏馆全线共用）。
///
/// 核心保证：
/// 1. 破蜡前仅在内存中通过 `coupleLibraryBridge` / `coupleSpaceStore` 完整解密还原
///    `body`、`senderLabel`、`sealStyle`、`linkedAnniversaryTitle`、`attachedPhotoPaths`、`voiceNote`，
///    绝不提前修改 `ritualsStore` 状态或吞掉破蜡仪式；
/// 2. 用户点「稍后」或取消时 0 落盘、0 远端入队；
/// 3. 破蜡触发瞬间原子执行单次持久化落盘并单次回执 `openRemoteTimeCapsule`（绝不丢正文、绝不双写）。
Future<bool> openTimeCapsuleWithUnifiedReveal(
  BuildContext context, {
  required TimeCapsuleEntry capsule,
  required RitualsStore ritualsStore,
  required AdaptivePhotoTheme theme,
  AlbumLibraryStore? libraryStore,
  CoupleSpaceStore? coupleSpaceStore,
  CoupleLibraryBridge? coupleLibraryBridge,
  bool early = false,
  bool isReplay = false,
  bool? skipEnvelopeToLetter,
  DateTime? now,
  VoidCallback? onLater,
  bool? isPaired,
  String? pairedSelfName,
  String? pairedPartnerName,
}) async {
  final effectiveNow = now ?? DateTime.now();
  final effectiveSpaceStore =
      coupleSpaceStore ?? coupleLibraryBridge?.coupleSpaceStore;
  final effectiveIsPaired =
      isPaired ?? (effectiveSpaceStore?.isPaired == true);
  final effectiveSelfName =
      pairedSelfName ?? effectiveSpaceStore?.space.me?.displayName;
  final effectivePartnerName =
      pairedPartnerName ?? effectiveSpaceStore?.space.partner?.displayName;

  final existingLocal = ritualsStore.timeCapsuleById(capsule.id);
  final baseCapsule = existingLocal ?? capsule;
  final remoteNotice = effectiveSpaceStore?.mergeEngine.capsules[capsule.id];
  final rawSealed = baseCapsule.hasSealedCiphertext
      ? baseCapsule.sealedCiphertextB64!.trim()
      : (remoteNotice?.sealedCiphertextB64.trim() ?? '');

  Map<String, Object?>? decodedPayload;
  TimeCapsuleEntry displayCapsule = baseCapsule;
  if (rawSealed.isNotEmpty &&
      (baseCapsule.hasSealedCiphertext || baseCapsule.body.trim().isEmpty)) {
    decodedPayload = await decodeSealedTimeCapsulePayload(
      capsuleId: baseCapsule.id,
      rawSealed: rawSealed,
      coupleSpaceStore: effectiveSpaceStore,
    );
    if (decodedPayload != null) {
      displayCapsule = _applyDecodedPayloadToCapsule(
        baseCapsule,
        decodedPayload,
        libraryStore: libraryStore,
        coupleLibraryBridge: coupleLibraryBridge,
        clearSealedForReveal: true,
      );
    }
  }
  if (!context.mounted) return false;

  final bool alreadyOpenedLocal = baseCapsule.isOpened;
  final bool resolvedSkipEnvelope =
      skipEnvelopeToLetter ?? (alreadyOpenedLocal && !isReplay);

  final sourceSpaceId = effectiveSpaceStore?.space.spaceId;
  Future<void> commitOpenOnce() async {
    final String? decodedBody = (decodedPayload?['body'] as String?)?.trim();
    final bool hasDecodedBody = decodedBody != null && decodedBody.isNotEmpty;
    final bool remoteAlreadyOpened =
        effectiveSpaceStore?.mergeEngine.capsules[baseCapsule.id]?.isOpened ==
        true;

    // 1. 破蜡触发瞬间，若是伴侣胶囊或本地尚无记录，先在 sealed 态补齐解密得到的完整元数据
    //   （senderLabel / sealStyle / linkedAnniversaryTitle / 附图 / 留声）并规范化密文 padding，
    //    确保随后 openTimeCapsule / bridge.openPartnerTimeCapsuleAndSync 永久保留全部信息。
    if (baseCapsule.isFromPartner || existingLocal == null) {
      final normalizedSealed = rawSealed.isNotEmpty
          ? _normalizeSealedCiphertextForBridge(rawSealed)
          : baseCapsule.sealedCiphertextB64;
      final hydratedSealed = displayCapsule.copyWith(
        body: hasDecodedBody && !baseCapsule.hasSealedCiphertext
            ? decodedBody
            : baseCapsule.body,
        status: TimeCapsuleStatus.sealed,
        clearOpenedAt: true,
        sealedCiphertextB64: normalizedSealed,
      );
      await ritualsStore.importPartnerCapsule(
        hydratedSealed,
        libraryStore: libraryStore,
      );
    }

    // 2. 原子落盘启封 + 单次回执伴侣端（严禁 bridge 与宿主各调一次导致双写）
    var remoteSyncedByBridge = false;
    TimeCapsuleEntry? openedResult;
    final currentLocal = ritualsStore.timeCapsuleById(baseCapsule.id);
    if (coupleLibraryBridge != null &&
        currentLocal != null &&
        currentLocal.hasSealedCiphertext) {
      try {
        final bridgeSyncWillSend = coupleLibraryBridge.isSyncActive;
        openedResult = await coupleLibraryBridge.openPartnerTimeCapsuleAndSync(
          baseCapsule.id,
          early: early,
          now: effectiveNow,
        );
        if (openedResult != null && bridgeSyncWillSend) {
          remoteSyncedByBridge = true;
        }
      } catch (_) {
        openedResult = null;
      }
    }

    openedResult ??= await ritualsStore.openTimeCapsule(
      baseCapsule.id,
      early: early,
      now: effectiveNow,
      libraryStore: libraryStore,
      resolvedBody: hasDecodedBody
          ? decodedBody
          : (displayCapsule.body.trim().isNotEmpty
                ? displayCapsule.body.trim()
                : null),
    );

    if (openedResult == null) throw const CapsulePersistenceException();
    if (!remoteSyncedByBridge &&
        !remoteAlreadyOpened &&
        effectiveSpaceStore != null &&
        effectiveSpaceStore.isPaired &&
        effectiveSpaceStore.space.spaceId == sourceSpaceId &&
        effectiveSpaceStore.mergeEngine.capsules.containsKey(baseCapsule.id)) {
      try {
        await effectiveSpaceStore.openRemoteTimeCapsule(baseCapsule.id);
      } catch (_) {}
    }
  }

  Future<void>? openPersistenceFuture;
  Future<void> ensureOpenedPersisted() {
    if (alreadyOpenedLocal || isReplay) {
      return Future<void>.value();
    }
    return openPersistenceFuture ??= commitOpenOnce();
  }

  final opened = await showTimeCapsuleRevealExperience(
    context,
    theme: theme,
    capsule: displayCapsule,
    libraryStore: libraryStore,
    ritualsStore: ritualsStore,
    isReplay: isReplay,
    isEarlyOpen: early || displayCapsule.isOpenedEarly,
    skipEnvelopeToLetter: resolvedSkipEnvelope,
    openedAtOverride: effectiveNow,
    isPaired: effectiveIsPaired,
    pairedSelfName: effectiveSelfName,
    pairedPartnerName: effectivePartnerName,
    onLater: onLater,
    onOpenedAsync: ensureOpenedPersisted,
  );

  final persistence = openPersistenceFuture;
  if (persistence != null) {
    try {
      await persistence;
    } on CapsulePersistenceException {
      if (context.mounted) {
        GlassToast.show(
          context,
          '启封时光胶囊失败，请稍后重试',
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
      return false;
    }
  }
  return opened || persistence != null;
}

/// 打开「火漆时光胶囊信 · 主珍藏馆」独立二级页（双 Tab：待启封 / 已启封珍藏）。
Future<void> openTimeCapsulesPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  MemoryInteractionStore? interactionStore,
  int initialTabIndex = 0,
  String? highlightCapsuleId,
  WaxEnvelopeService? envelopeService,
  CoupleSpaceStore? coupleSpaceStore,
  CoupleLibraryBridge? coupleLibraryBridge,
}) {
  V3HapticsBridge.trigger('light_tap');
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => TimeCapsulesPage(
        theme: theme,
        libraryStore: libraryStore,
        ritualsStore: ritualsStore,
        interactionStore: interactionStore,
        initialTabIndex: initialTabIndex,
        highlightCapsuleId: highlightCapsuleId,
        envelopeService: envelopeService,
        coupleSpaceStore: coupleSpaceStore,
        coupleLibraryBridge: coupleLibraryBridge,
      ),
    ),
  );
}

class TimeCapsulesPage extends StatefulWidget {
  const TimeCapsulesPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.ritualsStore,
    this.interactionStore,
    this.initialTabIndex = 0,
    this.highlightCapsuleId,
    this.envelopeService,
    this.clock,
    this.coupleSpaceStore,
    this.coupleLibraryBridge,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final MemoryInteractionStore? interactionStore;
  final int initialTabIndex;
  final String? highlightCapsuleId;
  final WaxEnvelopeService? envelopeService;
  final DateTime Function()? clock;

  /// V11.0 可选双人实时共管仓库（已配对时嵌入远端投递未拆封火漆胶囊状态卡；单人态 0 变化）。
  final CoupleSpaceStore? coupleSpaceStore;

  /// V11.2 可选双人数据总线（用于破蜡瞬间端到端解密伴侣胶囊并同步启封回执）。
  final CoupleLibraryBridge? coupleLibraryBridge;

  /// 仅测试用：重置内存中的已删远端胶囊缓存以模拟应用重启后重新从持久化加载。
  @visibleForTesting
  static void resetDeletedRemoteCapsuleCacheForTesting() {
    _TimeCapsulesPageState._deletedRemoteIdsBySpace.clear();
    _TimeCapsulesPageState._deletedRemoteLoaded = false;
  }

  @override
  State<TimeCapsulesPage> createState() => _TimeCapsulesPageState();
}

void _safePopCapsuleRoute<T>(BuildContext ctx, [T? result]) {
  if (!ctx.mounted) return;
  if (ModalRoute.of(ctx)?.isCurrent == true) {
    Navigator.of(ctx).pop<T>(result);
  }
}

class _TimeCapsulesPageState extends State<TimeCapsulesPage>
    with WidgetsBindingObserver {
  static const MethodChannel _storageChannel = MethodChannel(
    'couple_photo_prototype/storage',
  );
  static const String _deletedRemoteStorageFile =
      'deleted_remote_capsules.json';
  static final Map<String, Set<String>> _deletedRemoteIdsBySpace =
      <String, Set<String>>{};
  static bool _deletedRemoteLoaded = false;

  late int _tabIndex; // 0 = 待启封, 1 = 已启封珍藏
  late Listenable _mergedListenable;
  late final ValueNotifier<DateTime> _countdownNowNotifier;
  Timer? _countdownTicker;
  Duration? _activeTickerInterval;
  bool _isAppForeground = true;
  bool _isTickerVisible = true;
  Set<String> _lastDueCapsuleIds = <String>{};
  bool _openingCapsule = false;
  bool _composingCapsule = false;
  bool _sendingCapsule = false;
  bool _deletingCapsule = false;
  bool _wasPaired = false;
  String? _lastSpaceId;

  DateTime get _now => (widget.clock ?? DateTime.now)();
  WaxEnvelopeService get _envelopeService =>
      widget.envelopeService ?? WaxEnvelopeService.instance;

  AdaptivePhotoTheme get _activeTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: widget.libraryStore.effectiveGalleryTheme(),
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

  String get _currentSpaceKey {
    final id = widget.coupleSpaceStore?.space.spaceId.trim() ?? '';
    return id.isEmpty ? '_default' : id;
  }

  Set<String> get _currentDeletedRemoteIds =>
      _deletedRemoteIdsBySpace[_currentSpaceKey] ?? const <String>{};

  Future<void> _loadDeletedRemoteCapsuleIds() async {
    if (_deletedRemoteLoaded) return;
    _deletedRemoteLoaded = true;
    try {
      String? raw;
      try {
        final detailed = await _storageChannel.invokeMapMethod<Object?, Object?>(
          'readDetailed',
          <String, Object?>{'fileName': _deletedRemoteStorageFile},
        );
        if (detailed != null && detailed['exists'] == true) {
          raw = detailed['content']?.toString();
        }
      } catch (_) {
        raw = await _storageChannel.invokeMethod<String>(
          'read',
          <String, Object?>{'fileName': _deletedRemoteStorageFile},
        );
      }
      if (raw != null && raw.trim().isNotEmpty) {
        final parsed = jsonDecode(raw);
        if (parsed is Map) {
          for (final entry in parsed.entries) {
            final key = entry.key.toString().trim();
            if (key.isEmpty || entry.value is! List) continue;
            final bucket = _deletedRemoteIdsBySpace.putIfAbsent(
              key,
              () => <String>{},
            );
            for (final id in entry.value as List) {
              final clean = id?.toString().trim() ?? '';
              if (clean.isNotEmpty) bucket.add(clean);
            }
          }
        }
      }
      if (mounted) {
        _syncCountdownTicker();
        setState(() {});
      }
    } catch (_) {}
  }

  Future<void> _persistDeletedRemoteCapsuleIds() async {
    try {
      final serialized = jsonEncode(
        _deletedRemoteIdsBySpace.map(
          (k, v) => MapEntry<String, List<String>>(
            k,
            v.toList(growable: false),
          ),
        ),
      );
      try {
        await _storageChannel.invokeMethod<Object?>(
          'writeDetailed',
          <String, Object?>{
            'fileName': _deletedRemoteStorageFile,
            'content': serialized,
          },
        );
      } catch (_) {
        await _storageChannel.invokeMethod<Object?>(
          'write',
          <String, Object?>{
            'fileName': _deletedRemoteStorageFile,
            'content': serialized,
          },
        );
      }
    } catch (_) {}
  }

  void _markRemoteCapsuleDeleted(String capsuleId) {
    final clean = capsuleId.trim();
    if (clean.isEmpty) return;
    final bucket = _deletedRemoteIdsBySpace.putIfAbsent(
      _currentSpaceKey,
      () => <String>{},
    );
    if (bucket.add(clean)) {
      unawaited(_persistDeletedRemoteCapsuleIds());
    }
  }

  void _unmarkRemoteCapsuleDeleted(String capsuleId) {
    final clean = capsuleId.trim();
    if (clean.isEmpty) return;
    final bucket = _deletedRemoteIdsBySpace[_currentSpaceKey];
    if (bucket != null && bucket.remove(clean)) {
      unawaited(_persistDeletedRemoteCapsuleIds());
    }
  }

  void _handleCoupleSpaceChanged() {
    final nowPaired = _isCouplePaired;
    final currentSpaceId = widget.coupleSpaceStore?.space.spaceId.trim();
    if (_wasPaired && !nowPaired) {
      // 解绑后清理旧双人空间的远端删除墓碑，避免残留脏状态。
      if (_lastSpaceId != null && _lastSpaceId!.isNotEmpty) {
        _deletedRemoteIdsBySpace.remove(_lastSpaceId);
      }
      _deletedRemoteIdsBySpace.remove('_default');
      unawaited(_persistDeletedRemoteCapsuleIds());
    } else if (_lastSpaceId != null &&
        _lastSpaceId!.isNotEmpty &&
        currentSpaceId != null &&
        currentSpaceId.isNotEmpty &&
        currentSpaceId != _lastSpaceId) {
      _deletedRemoteIdsBySpace.remove(_lastSpaceId);
      unawaited(_persistDeletedRemoteCapsuleIds());
    }
    _wasPaired = nowPaired;
    _lastSpaceId = currentSpaceId;
    _syncCountdownTicker();
  }

  Listenable _buildMergedListenable() => Listenable.merge(<Listenable>[
    widget.ritualsStore,
    widget.libraryStore,
    ?widget.coupleSpaceStore,
  ]);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabIndex = widget.initialTabIndex == 1 ? 1 : 0;
    _wasPaired = _isCouplePaired;
    _lastSpaceId = widget.coupleSpaceStore?.space.spaceId.trim();
    _countdownNowNotifier = ValueNotifier<DateTime>(_now);
    _mergedListenable = _buildMergedListenable();
    widget.ritualsStore.addListener(_syncCountdownTicker);
    widget.coupleSpaceStore?.addListener(_handleCoupleSpaceChanged);
    unawaited(_loadDeletedRemoteCapsuleIds());
    final Future<void>? loadFuture = widget.ritualsStore.isLoaded
        ? null
        : widget.ritualsStore.load().catchError((Object _) {});
    if (loadFuture != null) {
      unawaited(loadFuture);
    }
    _syncCountdownTicker();
    if (widget.highlightCapsuleId != null) {
      unawaited(_openHighlightedCapsuleAfterLoad(loadFuture));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool tickerVisible = TickerMode.valuesOf(context).enabled;
    if (_isTickerVisible != tickerVisible) {
      _isTickerVisible = tickerVisible;
      if (!tickerVisible) {
        _cancelCountdownTicker();
      } else {
        _countdownNowNotifier.value = _now;
        _syncCountdownTicker();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (!_isAppForeground) {
        _isAppForeground = true;
        if (mounted) {
          _countdownNowNotifier.value = _now;
          _syncCountdownTicker();
        }
      }
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _isAppForeground = false;
      _cancelCountdownTicker();
    }
  }

  void _cancelCountdownTicker() {
    _countdownTicker?.cancel();
    _countdownTicker = null;
    _activeTickerInterval = null;
  }

  Future<void> _openHighlightedCapsuleAfterLoad(
    Future<void>? pendingLoad,
  ) async {
    if (pendingLoad != null) {
      await pendingLoad;
    }
    if (!mounted) return;
    final completer = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
    if (!mounted) return;
    final highlightId = widget.highlightCapsuleId?.trim() ?? '';
    if (highlightId.isEmpty) return;
    final target = widget.ritualsStore.timeCapsuleById(highlightId);
    if (target != null) {
      if (target.isOpened) {
        setState(() => _tabIndex = 1);
        await _openLetterForReading(target, isReplay: false);
      } else if (target.isDueAt(_now)) {
        await _openDueCapsule(target);
      }
      return;
    }
    final remoteNotice =
        widget.coupleSpaceStore?.mergeEngine.capsules[highlightId];
    if (remoteNotice != null) {
      if (remoteNotice.isOpened) {
        setState(() => _tabIndex = 1);
        await _openRemoteCapsuleExperience(remoteNotice, isJustOpened: false);
      } else if (remoteNotice.canOpenAt(_now.millisecondsSinceEpoch)) {
        await _openRemoteCapsuleExperience(remoteNotice, isJustOpened: true);
      }
    }
  }

  @override
  void didUpdateWidget(covariant TimeCapsulesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.ritualsStore, widget.ritualsStore)) {
      oldWidget.ritualsStore.removeListener(_syncCountdownTicker);
      widget.ritualsStore.addListener(_syncCountdownTicker);
    }
    if (!identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      oldWidget.coupleSpaceStore?.removeListener(_handleCoupleSpaceChanged);
      widget.coupleSpaceStore?.addListener(_handleCoupleSpaceChanged);
      _wasPaired = _isCouplePaired;
      _lastSpaceId = widget.coupleSpaceStore?.space.spaceId.trim();
    }
    if (!identical(oldWidget.ritualsStore, widget.ritualsStore) ||
        !identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      _mergedListenable = _buildMergedListenable();
      _syncCountdownTicker();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.ritualsStore.removeListener(_syncCountdownTicker);
    widget.coupleSpaceStore?.removeListener(_handleCoupleSpaceChanged);
    _cancelCountdownTicker();
    _countdownNowNotifier.dispose();
    super.dispose();
  }

  Set<String> _collectDueCapsuleIds(DateTime now) {
    final ids = <String>{};
    final sealedLocal = widget.ritualsStore.sealedTimeCapsules;
    for (final c in sealedLocal) {
      if (c.isDueAt(now)) ids.add('local:${c.id}');
    }
    final localIds = <String>{
      ...sealedLocal.map((c) => c.id),
      ...widget.ritualsStore.openedTimeCapsules.map((c) => c.id),
    };
    final nowMs = now.millisecondsSinceEpoch;
    for (final rc in _dedupedRemoteCapsules(opened: false, localIds: localIds)) {
      if (rc.canOpenAt(nowMs)) ids.add('remote:${rc.capsuleId}');
    }
    return ids;
  }

  /// 仅当页面前台可见且存在 24 小时内未到期胶囊时开启局部倒计时定时器，避免后台/不可见期整页重建。
  void _syncCountdownTicker() {
    if (!mounted || !_isAppForeground || !_isTickerVisible) {
      _cancelCountdownTicker();
      return;
    }
    final now = _now;
    _lastDueCapsuleIds = _collectDueCapsuleIds(now);
    Duration? shortest;
    final sealedLocal = widget.ritualsStore.sealedTimeCapsules;
    for (final c in sealedLocal) {
      final rem = c.remainingDurationAt(now);
      if (rem > Duration.zero && rem < const Duration(hours: 24)) {
        if (shortest == null || rem < shortest) {
          shortest = rem;
        }
      }
    }
    final localIds = <String>{
      ...sealedLocal.map((c) => c.id),
      ...widget.ritualsStore.openedTimeCapsules.map((c) => c.id),
    };
    final remoteSealed = _dedupedRemoteCapsules(
      opened: false,
      localIds: localIds,
    );
    final int nowMs = now.millisecondsSinceEpoch;
    for (final rc in remoteSealed) {
      if (rc.unlockAtMs > nowMs) {
        final rem = Duration(milliseconds: rc.unlockAtMs - nowMs);
        if (rem > Duration.zero && rem < const Duration(hours: 24)) {
          if (shortest == null || rem < shortest) {
            shortest = rem;
          }
        }
      }
    }
    final Duration? desiredInterval = shortest == null
        ? null
        : (shortest < const Duration(minutes: 2)
              ? const Duration(seconds: 1)
              : const Duration(seconds: 15));

    if (desiredInterval == _activeTickerInterval) return;
    _cancelCountdownTicker();
    _activeTickerInterval = desiredInterval;
    if (desiredInterval != null) {
      _countdownTicker = Timer.periodic(desiredInterval, (_) {
        if (!mounted || !_isAppForeground || !_isTickerVisible) {
          _cancelCountdownTicker();
          return;
        }
        final tickNow = _now;
        final nextDueIds = _collectDueCapsuleIds(tickNow);
        final bool dueChanged =
            nextDueIds.length != _lastDueCapsuleIds.length ||
            !nextDueIds.every(_lastDueCapsuleIds.contains);
        _lastDueCapsuleIds = nextDueIds;
        _countdownNowNotifier.value = tickNow;
        if (dueChanged) {
          setState(() {});
        }
        _syncCountdownTicker();
      });
    }
  }

  bool get _isCouplePaired => widget.coupleSpaceStore?.isPaired == true;
  String? get _pairedSelfName => widget.coupleSpaceStore?.space.me?.displayName;
  String? get _pairedPartnerName =>
      widget.coupleSpaceStore?.space.partner?.displayName;

  List<RemoteTimeCapsuleNotice> _dedupedRemoteCapsules({
    required bool opened,
    required Set<String> localIds,
  }) {
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) {
      return const <RemoteTimeCapsuleNotice>[];
    }
    final deletedIds = _currentDeletedRemoteIds;
    final list = coupleStore.mergeEngine.capsules.values
        .where((c) {
          final cleanId = c.capsuleId.trim();
          return c.isOpened == opened &&
              !localIds.contains(cleanId) &&
              !deletedIds.contains(cleanId);
        })
        .toList();
    list.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return list;
  }

  Future<TimeCapsuleEntry> _materializeRemoteCapsuleAsync(
    RemoteTimeCapsuleNotice rc, {
    required bool opened,
  }) async {
    final existingLocal = widget.ritualsStore.timeCapsuleById(rc.capsuleId);
    if (existingLocal != null) {
      if (opened && !existingLocal.isOpened) {
        return existingLocal.copyWith(
          status: TimeCapsuleStatus.opened,
          openedAtMs: rc.openedAtMs ?? _now.millisecondsSinceEpoch,
        );
      }
      return existingLocal;
    }

    final coupleStore = widget.coupleSpaceStore;
    final bool isFromPartner =
        coupleStore == null || rc.senderMemberId != coupleStore.myMemberId;
    final senderLabel = isFromPartner
        ? (coupleStore?.space.findMember(rc.senderMemberId)?.displayName ??
              _pairedPartnerName ??
              'Ta')
        : (_pairedSelfName ?? widget.libraryStore.soloDisplayName());
    final rawSealed = rc.sealedCiphertextB64.trim();

    var entry = TimeCapsuleEntry(
      id: rc.capsuleId,
      title: rc.title.trim().isNotEmpty ? rc.title.trim() : '火漆时光胶囊信',
      body: '',
      senderLabel: senderLabel,
      sealStyle: WaxSealStyle.crimsonSea,
      createdAtMs: rc.createdAtMs > 0
          ? rc.createdAtMs
          : _now.millisecondsSinceEpoch,
      unlockAtMs: rc.unlockAtMs > 0
          ? rc.unlockAtMs
          : _now.millisecondsSinceEpoch,
      status: opened ? TimeCapsuleStatus.opened : TimeCapsuleStatus.sealed,
      openedAtMs: opened ? (rc.openedAtMs ?? _now.millisecondsSinceEpoch) : null,
      isFromPartner: isFromPartner,
      sealedCiphertextB64: rawSealed.isNotEmpty ? rawSealed : null,
    );

    final parsed = await decodeSealedTimeCapsulePayload(
      capsuleId: rc.capsuleId,
      rawSealed: rawSealed,
      coupleSpaceStore: coupleStore,
    );
    if (parsed != null) {
      entry = _applyDecodedPayloadToCapsule(
        entry,
        parsed,
        libraryStore: widget.libraryStore,
        coupleLibraryBridge: widget.coupleLibraryBridge,
      );
    }
    if (opened && entry.body.trim().isEmpty) {
      entry = entry.copyWith(
        body: '这是一封跨越时光寄来的火漆胶囊信，愿此刻的温柔与你长伴。',
      );
    }
    return entry;
  }

  Future<void> _openRemoteCapsuleExperience(
    RemoteTimeCapsuleNotice rc, {
    required bool isJustOpened,
  }) async {
    if (_openingCapsule || !mounted) return;
    final now = _now;
    if (isJustOpened &&
        !rc.isOpened &&
        !rc.canOpenAt(now.millisecondsSinceEpoch)) {
      GlassToast.show(
        context,
        '尚未到达约定解封时间，再耐心等等这份惊喜吧',
        theme: _activeTheme,
        icon: Icons.hourglass_bottom_rounded,
      );
      return;
    }
    _openingCapsule = true;
    try {
      // 严禁在破蜡前抢先调用 openTimeCapsule / openRemoteTimeCapsule！
      // 先在内存中还原展示态，交由统一启封协调器在破蜡瞬间单次落盘并回执伴侣端。
      final materialized = await _materializeRemoteCapsuleAsync(
        rc,
        opened: !isJustOpened || rc.isOpened,
      );
      if (!mounted) return;
      final opened = await openTimeCapsuleWithUnifiedReveal(
        context,
        capsule: materialized,
        ritualsStore: widget.ritualsStore,
        theme: _activeTheme,
        libraryStore: widget.libraryStore,
        coupleSpaceStore: widget.coupleSpaceStore,
        coupleLibraryBridge: widget.coupleLibraryBridge,
        isReplay: false,
        skipEnvelopeToLetter: !isJustOpened,
        now: now,
        isPaired: _isCouplePaired,
        pairedSelfName: _pairedSelfName,
        pairedPartnerName: _pairedPartnerName,
      );
      if (isJustOpened && opened && mounted) {
        setState(() => _tabIndex = 1);
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '启封远端火漆信时遇到问题，请稍后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _openingCapsule = false;
    }
  }

  Future<void> _composeNewCapsule() async {
    if (_composingCapsule || !mounted) return;
    _composingCapsule = true;
    try {
      final theme = _activeTheme;
      CoupleCapsuleDeliveryStatus? deliveryStatus;
      final created = await showTimeCapsuleEditorSheet(
        context,
        theme: theme,
        libraryStore: widget.libraryStore,
        ritualsStore: widget.ritualsStore,
        envelopeService: _envelopeService,
        isPaired: _isCouplePaired,
        partnerName: _pairedPartnerName,
        coupleSpaceStore: widget.coupleSpaceStore,
        onCoupleDeliveryStatus: (status) => deliveryStatus = status,
      );
      if (!mounted || created == null) return;
      _unmarkRemoteCapsuleDeleted(created.id);

      // 兜底：若编辑器因特殊调用未执行双人投递（例如自定义未传回调），再补执行一次。
      if (deliveryStatus == null &&
          widget.coupleSpaceStore != null &&
          widget.coupleSpaceStore!.isPaired) {
        deliveryStatus = await deliverTimeCapsuleToCoupleSpace(
          capsule: created,
          coupleSpaceStore: widget.coupleSpaceStore,
          libraryStore: widget.libraryStore,
          coupleLibraryBridge: widget.coupleLibraryBridge,
        );
      }
      if (!mounted) return;
      setState(() => _tabIndex = 0);
      final String toastMsg = switch (deliveryStatus) {
        CoupleCapsuleDeliveryStatus.deliveredLive =>
          '已用「${created.sealStyle.label}」火漆封存《${created.title}》并加密送达给 Ta',
        CoupleCapsuleDeliveryStatus.queuedOffline =>
          '已安全封存《${created.title}》，连线后将自动送达给 Ta',
        CoupleCapsuleDeliveryStatus.failed =>
          '已本地火漆封存《${created.title}》，远端加密投递暂未完成',
        CoupleCapsuleDeliveryStatus.localOnly || null =>
          '已用「${created.sealStyle.label}」火漆封存《${created.title}》',
      };
      GlassToast.show(
        context,
        toastMsg,
        theme: _activeTheme,
        icon: deliveryStatus == CoupleCapsuleDeliveryStatus.failed
            ? Icons.cloud_off_rounded
            : (deliveryStatus == CoupleCapsuleDeliveryStatus.queuedOffline
                  ? Icons.schedule_send_rounded
                  : Icons.auto_awesome_rounded),
      );
    } finally {
      _composingCapsule = false;
    }
  }

  Future<TimeCapsuleEntry?> _openLocalCapsuleAndSync(
    TimeCapsuleEntry capsule, {
    required bool early,
    required DateTime now,
  }) async {
    final coupleStore = widget.coupleSpaceStore;
    final bridge = widget.coupleLibraryBridge;
    final sourceSpaceId = coupleStore?.space.spaceId;
    final remoteAlreadyOpened =
        coupleStore?.mergeEngine.capsules[capsule.id]?.isOpened == true;

    Map<String, Object?>? decodedPayload;
    final rawSealed = capsule.hasSealedCiphertext
        ? capsule.sealedCiphertextB64!.trim()
        : (coupleStore?.mergeEngine.capsules[capsule.id]?.sealedCiphertextB64
                  .trim() ??
              '');
    if (rawSealed.isNotEmpty) {
      decodedPayload = await decodeSealedTimeCapsulePayload(
        capsuleId: capsule.id,
        rawSealed: rawSealed,
        coupleSpaceStore: coupleStore,
      );
      if (decodedPayload != null && capsule.isFromPartner) {
        final hydrated = _applyDecodedPayloadToCapsule(
          capsule,
          decodedPayload,
          libraryStore: widget.libraryStore,
          coupleLibraryBridge: bridge,
        );
        await widget.ritualsStore.importPartnerCapsule(
          hydrated.copyWith(
            body: capsule.body,
            status: TimeCapsuleStatus.sealed,
            clearOpenedAt: true,
            sealedCiphertextB64: _normalizeSealedCiphertextForBridge(rawSealed),
          ),
          libraryStore: widget.libraryStore,
        );
      }
    }

    var remoteSyncedByBridge = false;
    TimeCapsuleEntry? updated;
    if (bridge != null && capsule.hasSealedCiphertext) {
      try {
        final willSend = bridge.isSyncActive;
        updated = await bridge.openPartnerTimeCapsuleAndSync(
          capsule.id,
          early: early,
          now: now,
        );
        if (updated != null && willSend) {
          remoteSyncedByBridge = true;
        }
      } catch (_) {}
    }

    if (updated == null) {
      final decodedBody = (decodedPayload?['body'] as String?)?.trim();
      updated = await widget.ritualsStore.openTimeCapsule(
        capsule.id,
        early: early,
        now: now,
        libraryStore: widget.libraryStore,
        resolvedBody: (decodedBody != null && decodedBody.isNotEmpty)
            ? decodedBody
            : null,
      );
    }

    if (updated != null &&
        !remoteSyncedByBridge &&
        !remoteAlreadyOpened &&
        coupleStore != null &&
        coupleStore.isPaired &&
        coupleStore.space.spaceId == sourceSpaceId &&
        coupleStore.mergeEngine.capsules.containsKey(capsule.id)) {
      try {
        await coupleStore.openRemoteTimeCapsule(capsule.id);
      } catch (_) {}
    }
    return updated;
  }

  Future<void> _openDueCapsule(TimeCapsuleEntry capsule) async {
    if (_openingCapsule || !mounted) return;
    _openingCapsule = true;
    try {
      final opened = await openTimeCapsuleWithUnifiedReveal(
        context,
        capsule: capsule,
        ritualsStore: widget.ritualsStore,
        theme: _activeTheme,
        libraryStore: widget.libraryStore,
        coupleSpaceStore: widget.coupleSpaceStore,
        coupleLibraryBridge: widget.coupleLibraryBridge,
        isReplay: false,
        now: _now,
        isPaired: _isCouplePaired,
        pairedSelfName: _pairedSelfName,
        pairedPartnerName: _pairedPartnerName,
      );
      if (opened && mounted) {
        setState(() => _tabIndex = 1);
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '启封时光胶囊失败，请稍后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _openingCapsule = false;
    }
  }

  Future<void> _confirmAndOpenEarly(TimeCapsuleEntry capsule) async {
    if (_openingCapsule || !mounted) return;
    if (capsule.isFromPartner && capsule.hasSealedCiphertext) return;
    V3HapticsBridge.trigger('light_tap');
    final theme = _activeTheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) {
        final Size dSize = MediaQuery.sizeOf(dCtx);
        final bool tightDialog = dSize.width < 360 || dSize.height < 520;
        return AlertDialog(
          key: const Key('capsule_early_open_confirm_dialog'),
          scrollable: true,
          insetPadding: tightDialog
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
              : const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          title: Row(
            children: <Widget>[
              Icon(
                Icons.warning_amber_rounded,
                size: 19,
                color: theme.dangerColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '确认紧急提前启封？',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            '《${capsule.title}》距离原定解封时间还剩（${capsule.countdownLabelAt(_now)}）。\n\n提前破蜡后无法重新封存，信纸将永久刻录「提前启封印记」并移入已启封珍藏馆。',
            style: AppTheme.bodyStyle.copyWith(
              color: theme.textPrimary,
              fontSize: 13.5,
              height: 1.55,
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => _safePopCapsuleRoute(dCtx, false),
              child: Text(
                '再等等',
                style: TextStyle(color: theme.textSecondary),
              ),
            ),
            TextButton(
              key: const Key('capsule_early_open_confirm_btn'),
              onPressed: () => _safePopCapsuleRoute(dCtx, true),
              child: Text(
                '确认提前启封',
                style: TextStyle(
                  color: theme.dangerColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;

    _openingCapsule = true;
    try {
      final updated = await _openLocalCapsuleAndSync(
        capsule,
        early: true,
        now: _now,
      );
      if (!mounted) return;
      if (updated == null) throw const CapsulePersistenceException();
      await showTimeCapsuleRevealExperience(
        context,
        theme: _activeTheme,
        capsule: updated,
        libraryStore: widget.libraryStore,
        ritualsStore: widget.ritualsStore,
        isReplay: false,
        isEarlyOpen: true,
        isPaired: _isCouplePaired,
        pairedSelfName: _pairedSelfName,
        pairedPartnerName: _pairedPartnerName,
      );
      if (mounted) {
        setState(() => _tabIndex = 1);
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '提前启封失败，请稍后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _openingCapsule = false;
    }
  }

  Future<void> _openLetterForReading(
    TimeCapsuleEntry capsule, {
    required bool isReplay,
  }) async {
    await openTimeCapsuleWithUnifiedReveal(
      context,
      capsule: capsule,
      ritualsStore: widget.ritualsStore,
      theme: _activeTheme,
      libraryStore: widget.libraryStore,
      coupleSpaceStore: widget.coupleSpaceStore,
      coupleLibraryBridge: widget.coupleLibraryBridge,
      isReplay: isReplay,
      skipEnvelopeToLetter: !isReplay,
      now: _now,
      isPaired: _isCouplePaired,
      pairedSelfName: _pairedSelfName,
      pairedPartnerName: _pairedPartnerName,
    );
  }

  List<String> _resolvePackableCapsulePhotoPaths(TimeCapsuleEntry capsule) {
    final result = <String>[];
    for (final raw in capsule.attachedPhotoPaths) {
      final trimmed = raw.trim();
      if (!_isSafeCapsulePublicPath(trimmed)) continue;
      final blobKey = PhotoImageProviders.extractSyncBlobKey(trimmed);
      if (blobKey != null) {
        final cached = PhotoImageProviders.cachedSyncBlobPath(
          blobKey,
          preferOriginal: true,
        );
        result.add(
          (cached != null && cached.trim().isNotEmpty) ? cached.trim() : trimmed,
        );
      } else {
        result.add(trimmed);
      }
    }
    return List<String>.unmodifiable(result);
  }

  Future<void> _sendCapsuleToPartner(TimeCapsuleEntry capsule) async {
    if (_sendingCapsule || !mounted) return;
    _sendingCapsule = true;
    try {
      V3HapticsBridge.trigger('light_tap');
      final theme = _activeTheme;
      final mode = await showDialog<({WaxEnvelopeDeliveryMode mode, String pass})>(
        context: context,
        builder: (_) => _SendCapsulePartnerDialog(
          theme: theme,
          isPaired: _isCouplePaired,
        ),
      );
      if (!mounted || mode == null) return;

      final bool isShare = mode.mode == WaxEnvelopeDeliveryMode.share;
      final bool paired = _isCouplePaired;
      final List<String> resolvedPhotos = _resolvePackableCapsulePhotoPaths(
        capsule,
      );
      final TimeCapsuleEntry exportCapsule = resolvedPhotos.isEmpty
          ? capsule
          : capsule.copyWith(attachedPhotoPaths: resolvedPhotos);
      final String sender = capsule.senderLabel.isNotEmpty
          ? capsule.senderLabel
          : CoupleLabelParser.displayLabelForMode(
              widget.libraryStore.coupleLabel,
              isPaired: _isCouplePaired,
              selfNameOverride: _pairedSelfName,
              partnerNameOverride: _pairedPartnerName,
              soloFallback: widget.libraryStore.soloDisplayName(),
            );
      final List<String> contentParts = <String>['1 封长信'];
      if (resolvedPhotos.isNotEmpty) {
        contentParts.add('${resolvedPhotos.length} 张合影');
      }
      if (capsule.hasVoiceNote) {
        contentParts.add('1 段留声');
      }

      WaxEnvelopeExportResult? result;
      Object? exportErr;
      final bool confirmed = await showWaxDeliveryGlowDialog(
        context,
        theme: _activeTheme,
        title: isShare
            ? (paired ? '确认封蜡寄出' : '确认封蜡分享')
            : '确认封蜡另存',
        subtitle: isShare
            ? (paired
                  ? '封缄后将调起分享寄给 TA，对方导入后仍保持火漆锁定'
                  : '封缄后将调起系统分享导出，导入后仍保持火漆锁定')
            : '火漆封缄后将保存至你选择的目录，静待启封日',
        heroLabel: '时光胶囊启封日',
        heroValue: TimeCapsuleEntry.formatDotDate(capsule.unlockAtMs),
        heroSubValue: TimeCapsuleEntry.formatHourMinute(capsule.unlockAt),
        sealStyle: capsule.sealStyle,
        details: <WaxDeliveryDetailRow>[
          WaxDeliveryDetailRow(
            label: '胶囊标题',
            value: '《${capsule.title}》',
          ),
          WaxDeliveryDetailRow(
            label: '胶囊内容',
            value: contentParts.join(' · '),
          ),
          WaxDeliveryDetailRow(
            label: '保护方式',
            value: mode.pass.isNotEmpty ? '已设拆信口令保护' : '火漆礼封封装（免口令）',
          ),
        ],
        confirmLabel: isShare
            ? (paired ? '确认封蜡寄出' : '确认封蜡导出')
            : '确认封蜡另存',
        deliveringHint: isShare
            ? (paired ? '正在封蜡打包寄出…' : '正在封蜡打包分享…')
            : '正在封蜡打包保存…',
        deliveredHint: isShare ? '已安全封缄就绪' : '已安全保存火漆文件',
        onConfirm: () async {
          try {
            result = await _envelopeService.exportTimeCapsule(
              capsulePayloadJson: jsonEncode(exportCapsule.toJson()),
              photoPaths: resolvedPhotos,
              voiceNote: capsule.voiceNote,
              greeting:
                  '一封封存至 ${TimeCapsuleEntry.formatDotDate(capsule.unlockAtMs)} 的时光胶囊信',
              senderLabel: sender,
              themeId: widget.libraryStore.effectiveGalleryTheme().storageValue,
              unlockAtMs: capsule.unlockAtMs,
              sealStyle: capsule.sealStyle.storageKey,
              passphrase: mode.pass.isEmpty ? null : mode.pass,
              deliveryMode: mode.mode,
            );
            return result!.isOk;
          } catch (err) {
            exportErr = err;
            return false;
          }
        },
      );
      if (!mounted) return;
      if (exportErr != null) {
        GlassToast.show(
          context,
          '导出时光胶囊失败，请检查存储空间后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }
      final resolved = result;
      if (!confirmed && resolved == null) return;
      if (resolved != null && resolved.isOk) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          isShare
              ? (paired ? '火漆时光胶囊已准备就绪，请发送给 TA' : '火漆时光胶囊已准备就绪，可自由分享')
              : '已保存时光胶囊火漆信文件',
          theme: _activeTheme,
          icon: Icons.check_circle_outline_rounded,
        );
      } else if (resolved != null && !resolved.isCancelled) {
        GlassToast.show(
          context,
          '导出时光胶囊失败，请检查存储空间后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _sendingCapsule = false;
    }
  }

  Future<void> _confirmDeleteCapsule(TimeCapsuleEntry capsule) async {
    if (_deletingCapsule || !mounted) return;
    _deletingCapsule = true;
    try {
      final theme = _activeTheme;
      final ok = await showDialog<bool>(
        context: context,
        builder: (dCtx) {
          final Size dSize = MediaQuery.sizeOf(dCtx);
          final bool tightDialog = dSize.width < 360 || dSize.height < 520;
          return AlertDialog(
            scrollable: true,
            insetPadding: tightDialog
                ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
                : const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
            backgroundColor: theme.paperFrameBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
              side: BorderSide(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            title: Text(
              '删除这封时光胶囊信？',
              style: ThemeTypography.sectionHeadingStyle(
                color: theme.textPrimary,
                fontSize: 15.8,
                fontWeight: FontWeight.w600,
              ),
            ),
            content: Text(
              '删除《${capsule.title}》后无法恢复，但不会影响你公开相册中的原照片。',
              style: AppTheme.bodyStyle.copyWith(
                color: theme.textSecondary,
                fontSize: 13.2,
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => _safePopCapsuleRoute(dCtx, false),
                child: Text('取消', style: TextStyle(color: theme.textSecondary)),
              ),
              TextButton(
                onPressed: () => _safePopCapsuleRoute(dCtx, true),
                child: Text(
                  '删除',
                  style: TextStyle(
                    color: theme.dangerColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          );
        },
      );
      if (!mounted || ok != true) return;
      final spaceKey = _currentSpaceKey;
      final store = widget.ritualsStore;
      final coupleStore = widget.coupleSpaceStore;
      final hasLocalCapsule = store.timeCapsuleById(capsule.id) != null;
      final deleted = hasLocalCapsule
          ? await store.deleteTimeCapsule(
              capsule.id,
              libraryStore: widget.libraryStore,
              currentExternalVoiceFileNames: () {
                final interactions = widget.interactionStore;
                if (!mounted ||
                    _currentSpaceKey != spaceKey ||
                    coupleStore == null ||
                    !coupleStore.isLoaded ||
                    coupleStore.loadFailed ||
                    coupleStore.isStorageFrozen ||
                    widget.libraryStore.isStorageFrozen ||
                    interactions == null ||
                    !interactions.isLoaded ||
                    interactions.hasUnpersistedChanges) {
                  return null;
                }
                return <String>{
                  ...interactions.allVoiceFileNames,
                  ...coupleStore.allReferencedExchangeVoiceFileNames,
                };
              },
            )
          : coupleStore?.mergeEngine.capsules.containsKey(capsule.id) == true;
      if (!mounted || _currentSpaceKey != spaceKey) return;
      if (!deleted) {
        GlassToast.show(
          context,
          '删除时光胶囊失败，请稍后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }
      _markRemoteCapsuleDeleted(capsule.id);
      if (mounted) {
        _syncCountdownTicker();
        setState(() {});
        GlassToast.show(
          context,
          '已删除《${capsule.title}》',
          theme: _activeTheme,
          icon: Icons.delete_outline_rounded,
        );
      }
    } finally {
      _deletingCapsule = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) {
        final theme = _activeTheme;
        final windowSpec = AppWindowSpec.of(context);
        final mediaSize = MediaQuery.sizeOf(context);
        final bool isTabletLandscape = windowSpec.useLeftNavRail;
        final bool isTabletPortrait =
            windowSpec.isTabletDevice && !isTabletLandscape;
        final bool isPhoneLandscape = windowSpec.isPhoneLandscape;
        final bool compactHeight = windowSpec.isCompactHeight;
        final compact = mediaSize.width <= 345;
        final double hPad = windowSpec.horizontalPadding;
        final double leftRailOuterWidth = 268.0 + hPad + 8.0;
        final now = _now;
        final sealedList = widget.ritualsStore.sealedTimeCapsules;
        final openedList = widget.ritualsStore.openedTimeCapsules;
        final localIds = <String>{
          ...sealedList.map((c) => c.id),
          ...openedList.map((c) => c.id),
        };
        final remoteSealedOnly = _dedupedRemoteCapsules(
          opened: false,
          localIds: localIds,
        );
        final remoteOpenedOnly = _dedupedRemoteCapsules(
          opened: true,
          localIds: localIds,
        );
        final totalSealedCount = sealedList.length + remoteSealedOnly.length;
        final totalOpenedCount = openedList.length + remoteOpenedOnly.length;
        final dueCount =
            sealedList.where((c) => c.isDueAt(now)).length +
            remoteSealedOnly
                .where((c) => c.canOpenAt(now.millisecondsSinceEpoch))
                .length;
        final double stageOuterWidth = windowSpec.contentMaxWidth.isFinite
            ? math.min(mediaSize.width, windowSpec.contentMaxWidth)
            : mediaSize.width;
        final double rightAreaNetWidth = math.max(
          240.0,
          stageOuterWidth - leftRailOuterWidth - 8.0 - hPad,
        );
        // 3 列阈值提至净宽 >= 960dp，避免 1024~1120dp 平板强开 3 列挤压文字；手机横屏 2 列利用宽幅视口
        final int cardColumns = isTabletLandscape
            ? (rightAreaNetWidth >= 960.0 ? 3 : 2)
            : ((isTabletPortrait || isPhoneLandscape) ? 2 : 1);

        Widget buildSegmentBar() {
          return clampResponsiveTextScale(
            context: context,
            maxScale: 1.25,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.surfaceSecondary,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                children: <Widget>[
                  _buildSegmentTab(
                    key: const Key('capsules_tab_sealed'),
                    index: 0,
                    label: '待启封 · $totalSealedCount',
                    theme: theme,
                  ),
                  _buildSegmentTab(
                    key: const Key('capsules_tab_opened'),
                    index: 1,
                    label: '已启封珍藏 · $totalOpenedCount',
                    theme: theme,
                  ),
                ],
              ),
            ),
          );
        }

        final Widget? inlineCompactHeaderSliver =
            (!isTabletLandscape && compactHeight)
            ? SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 10),
                sliver: SliverToBoxAdapter(child: buildSegmentBar()),
              )
            : null;

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarBrightness: theme.isLight
                ? Brightness.light
                : Brightness.dark,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            systemNavigationBarColor: theme.canvasBase,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            key: const Key('time_capsules_page'),
            backgroundColor: theme.canvasBase,
            body: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // 顶栏：统一 AppResponsiveStage 对齐左右版心，消除三层阶梯错位
                  AppResponsiveStage(
                    spec: windowSpec,
                    horizontalPadding: hPad,
                    topPadding: compactHeight ? 2 : 6,
                    bottomPadding: compactHeight ? 2 : 6,
                    child: clampResponsiveTextScale(
                      context: context,
                      maxScale: 1.25,
                      child: Row(
                        children: <Widget>[
                          GalleryBackButton(
                            key: const Key('capsules_back_btn'),
                            theme: theme,
                            tooltip: '返回上一页',
                            onTap: () => _safePopCapsuleRoute(context),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '时光胶囊信',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.sectionHeadingStyle(
                                    color: theme.textPrimary,
                                    fontSize: compactHeight ? 16 : 17.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (!compactHeight)
                                  Text(
                                    dueCount > 0
                                        ? '有 $dueCount 封火漆信已到期可启封'
                                        : '火漆封存 · 永久时光信笺陈列馆',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: dueCount > 0
                                          ? theme.accent
                                          : theme.textSecondary,
                                      fontSize: 11,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Semantics(
                            button: true,
                            label: '写一封时光胶囊信',
                            child: SpringPressable(
                              key: const Key('capsules_compose_btn'),
                              onTap: _composeNewCapsule,
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: compactHeight ? 40 : 48,
                                ),
                                child: Center(
                                  widthFactor: 1.0,
                                  child: Container(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: compact ? 10 : 12,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: theme.controlActiveBg,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Icon(
                                          Icons.edit_outlined,
                                          size: 14,
                                          color: theme.controlActiveFg,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          '写一封',
                                          style: ThemeTypography.metaStyle(
                                            color: theme.controlActiveFg,
                                            fontSize: 11.8,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // 双分段极简 Tab（平板横屏收进左轨；矮横屏随正文滚入 CustomScrollView 压缩双固定头；其余统一 AppResponsiveStage）
                  if (!isTabletLandscape && !compactHeight)
                    AppResponsiveStage(
                      spec: windowSpec,
                      horizontalPadding: hPad,
                      topPadding: 2,
                      bottomPadding: 12,
                      child: buildSegmentBar(),
                    ),

                  Expanded(
                    child: isTabletLandscape
                        ? AppResponsiveStage(
                            spec: windowSpec,
                            horizontalPadding: 0,
                            child: Row(
                              key: const Key('capsules_tablet_landscape_split'),
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                SizedBox(
                                  width: leftRailOuterWidth,
                                  child: _buildTabletSideRail(
                                    theme: theme,
                                    hPad: hPad,
                                    sealedCount: totalSealedCount,
                                    openedCount: totalOpenedCount,
                                    dueCount: dueCount,
                                  ),
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.only(top: 8),
                                    child: KeyedSubtree(
                                      key: const Key('split_right_pane_top'),
                                      child: _tabIndex == 0
                                          ? _buildSealedTab(
                                              sealedList,
                                              remoteSealedOnly,
                                              now,
                                              theme,
                                              hPad,
                                              compact,
                                              columns: cardColumns,
                                              leftPadding: 8.0,
                                              topPadding: 0.0,
                                              compactHeight: compactHeight,
                                            )
                                          : _buildOpenedArchiveTab(
                                              openedList,
                                              remoteOpenedOnly,
                                              theme,
                                              hPad,
                                              compact,
                                              columns: cardColumns,
                                              leftPadding: 8.0,
                                              topPadding: 0.0,
                                              compactHeight: compactHeight,
                                            ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : AppResponsiveStage(
                            spec: windowSpec,
                            horizontalPadding: 0,
                            child: KeyedSubtree(
                              key: isTabletPortrait
                                  ? const Key('capsules_tablet_portrait_stage')
                                  : null,
                              child: _tabIndex == 0
                                  ? _buildSealedTab(
                                      sealedList,
                                      remoteSealedOnly,
                                      now,
                                      theme,
                                      hPad,
                                      compact,
                                      columns: cardColumns,
                                      compactHeight: compactHeight,
                                      leadingSliver: inlineCompactHeaderSliver,
                                    )
                                  : _buildOpenedArchiveTab(
                                      openedList,
                                      remoteOpenedOnly,
                                      theme,
                                      hPad,
                                      compact,
                                      columns: cardColumns,
                                      compactHeight: compactHeight,
                                      leadingSliver: inlineCompactHeaderSliver,
                                    ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSegmentTab({
    required Key key,
    required int index,
    required String label,
    required AdaptivePhotoTheme theme,
  }) {
    final active = _tabIndex == index;
    return Expanded(
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            V3HapticsBridge.trigger('light_tap');
            setState(() => _tabIndex = index);
          },
          child: AnimatedContainer(
            duration: AppMotion.quickSwitch,
            curve: AppMotion.switchCurve,
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7.5),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: active ? theme.paperFrameBg : Colors.transparent,
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: active ? theme.textPrimary : theme.textSecondary,
                fontSize: 12.2,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabletSideRail({
    required AdaptivePhotoTheme theme,
    required double hPad,
    required int sealedCount,
    required int openedCount,
    required int dueCount,
  }) {
    Widget navRow({
      required Key key,
      required int index,
      required IconData icon,
      required String title,
      required int count,
    }) {
      final bool active = _tabIndex == index;
      return Semantics(
        button: true,
        selected: active,
        label: '$title（$count）',
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            V3HapticsBridge.trigger('light_tap');
            setState(() => _tabIndex = index);
          },
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: active
                  ? theme.surfaceSecondary.withValues(
                      alpha: theme.isLight ? 0.85 : 0.92,
                    )
                  : Colors.transparent,
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  icon,
                  size: 16,
                  color: active ? theme.accent : theme.textSecondary,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: active ? theme.textPrimary : theme.textSecondary,
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                Text(
                  '$count',
                  style: ThemeTypography.monoMetaStyle(
                    color: active ? theme.accent : theme.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 8, 8, 20),
      child: Container(
        key: const Key('split_left_pane_top'),
        decoration: BoxDecoration(
          color: theme.cardSurfaceBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: SingleChildScrollView(
            key: const PageStorageKey<String>('capsules_side_rail_scroll'),
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.surfaceSecondary.withValues(
                      alpha: theme.isLight ? 0.62 : 0.72,
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '时光信笺馆',
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        dueCount > 0
                            ? '$dueCount 封已到期可启封'
                            : '封存中 $sealedCount 封 · 珍藏 $openedCount 封',
                        style: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                navRow(
                  key: const Key('capsules_tab_sealed'),
                  index: 0,
                  icon: Icons.mark_email_unread_outlined,
                  title: '待启封',
                  count: sealedCount,
                ),
                const SizedBox(height: 6),
                navRow(
                  key: const Key('capsules_tab_opened'),
                  index: 1,
                  icon: Icons.auto_stories_outlined,
                  title: '已启封珍藏',
                  count: openedCount,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLazyMultiColumnSliver({
    required int itemCount,
    required int columns,
    required double mainAxisExtent,
    required Widget Function(int index) itemBuilder,
  }) {
    if (columns <= 1) {
      return SliverList.builder(
        itemCount: itemCount,
        itemBuilder: (context, idx) => Padding(
          padding: EdgeInsets.only(bottom: idx == itemCount - 1 ? 0 : 10),
          child: itemBuilder(idx),
        ),
      );
    }
    return SliverGrid.builder(
      itemCount: itemCount,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        mainAxisExtent: mainAxisExtent,
      ),
      itemBuilder: (context, idx) => itemBuilder(idx),
    );
  }

  Widget _buildSealedTab(
    List<TimeCapsuleEntry> list,
    List<RemoteTimeCapsuleNotice> remoteCapsules,
    DateTime now,
    AdaptivePhotoTheme theme,
    double hPad,
    bool compact, {
    int columns = 1,
    double? leftPadding,
    double? topPadding,
    bool compactHeight = false,
    Widget? leadingSliver,
  }) {
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    final bool isCouplePaired = coupleStore != null && coupleStore.isPaired;

    if (list.isEmpty && remoteCapsules.isEmpty) {
      final Widget emptyBody = _buildEmptyState(
        theme: theme,
        icon: Icons.mark_email_unread_outlined,
        title: '还没有封存中的时光胶囊信',
        subtitle: isCouplePaired
            ? '写一封信寄给明年的今天或下一个纪念日，让时光替你们保存这份心动'
            : '写一封信寄给明年的今天或下一个纪念日，让时光替你保存这份心动',
        ctaLabel: '写下第一封时光胶囊信',
        onCta: _composeNewCapsule,
        compactHeight: compactHeight,
      );
      if (leadingSliver != null) {
        return CustomScrollView(
          key: const PageStorageKey<String>('capsules_sealed_scroll'),
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: <Widget>[
            leadingSliver,
            SliverFillRemaining(hasScrollBody: false, child: emptyBody),
          ],
        );
      }
      return emptyBody;
    }

    Widget buildSealedCard(TimeCapsuleEntry c) {
      final isDue = c.isDueAt(now);
      final countdownText = c.countdownLabelAt(now);
      final style = c.sealStyle;
      return OpticalSurfaceCard(
        key: ValueKey<String>('capsule_sealed_card_${c.id}'),
        theme: theme,
        color: theme.paperFrameBg,
        borderRadius: theme.cardRadius,
        borderColor: isDue
            ? style.waxColor.withValues(alpha: 0.6)
            : theme.cardBorderColor,
        borderWidth: isDue ? 1.1 : theme.cardBorderWidth,
        padding: const EdgeInsets.all(15),
        compact: true,
        child: _buildSealedCardContent(
          c,
          isDue,
          countdownText,
          style,
          theme,
          compact,
        ),
      );
    }

    final double textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(
      1.0,
      2.0,
    );
    final double remoteCardExtent =
        (232.0 + (textScale - 1.0) * 116.0).roundToDouble();
    final double sealedCardExtent =
        (240.0 + (textScale - 1.0) * 135.0).roundToDouble();

    final int remoteCount = isCouplePaired ? remoteCapsules.length : 0;
    final double resolvedLeft = leftPadding ?? hPad;
    final double resolvedTop = topPadding ?? (columns > 1 ? 6 : 2);
    final int remoteCols = resolveAdaptiveGridColumns(
      maxColumns: columns,
      itemCount: remoteCount,
      minColumns: 1,
    );
    final int localCols = resolveAdaptiveGridColumns(
      maxColumns: columns,
      itemCount: list.length,
      minColumns: 1,
    );

    // 远端伴侣投递胶囊卡与本地封存胶囊卡严格分块渲染，彻底避免高度差异在同行内互相拉歪
    return CustomScrollView(
      key: const PageStorageKey<String>('capsules_sealed_scroll'),
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      slivers: <Widget>[
        ?leadingSliver,
        if (remoteCount > 0) ...<Widget>[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              resolvedLeft + 2,
              resolvedTop,
              hPad + 2,
              8,
            ),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '双人同步 · 待启封火漆信',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '共 $remoteCount 封',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.2,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              resolvedLeft,
              0,
              hPad,
              list.isNotEmpty ? 14 : 28,
            ),
            sliver: _buildLazyMultiColumnSliver(
              itemCount: remoteCount,
              columns: remoteCols,
              mainAxisExtent: remoteCardExtent,
              itemBuilder: (idx) {
                final rc = remoteCapsules[idx];
                return ValueListenableBuilder<DateTime>(
                  valueListenable: _countdownNowNotifier,
                  builder: (context, tickNow, _) {
                    return RemoteTimeCapsuleDeliveryCard(
                      key: ValueKey<String>(
                        'capsule_remote_delivery_${rc.capsuleId}',
                      ),
                      store: coupleStore!,
                      theme: theme,
                      capsule: rc,
                      nowMsProvider: () => tickNow.millisecondsSinceEpoch,
                      onOpened: () => unawaited(
                        _openRemoteCapsuleExperience(rc, isJustOpened: true),
                      ),
                      onTapRead: () => unawaited(
                        _openRemoteCapsuleExperience(rc, isJustOpened: false),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
        if (list.isNotEmpty) ...<Widget>[
          if (remoteCount > 0)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(resolvedLeft + 2, 0, hPad + 2, 8),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '我的封存信笺',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '共 ${list.length} 封',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              resolvedLeft,
              remoteCount > 0 ? 0 : resolvedTop,
              hPad,
              28,
            ),
            sliver: _buildLazyMultiColumnSliver(
              itemCount: list.length,
              columns: localCols,
              mainAxisExtent: sealedCardExtent,
              itemBuilder: (idx) => buildSealedCard(list[idx]),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSealedCardContent(
    TimeCapsuleEntry c,
    bool isDue,
    String countdownText,
    WaxSealStyle style,
    AdaptivePhotoTheme theme,
    bool compact,
  ) {
    final Widget headerBody = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        WaxSealMedallionWidget(style: style, size: 46),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: <Widget>[
                  ValueListenableBuilder<DateTime>(
                    valueListenable: _countdownNowNotifier,
                    builder: (context, tickNow, _) {
                      final liveDue = isDue || c.isDueAt(tickNow);
                      final liveCountdown = c.countdownLabelAt(tickNow);
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: liveDue
                              ? style.waxColor.withValues(
                                  alpha: theme.isLight ? 0.14 : 0.28,
                                )
                              : theme.surfaceSecondary,
                        ),
                        child: Text(
                          liveCountdown,
                          key: ValueKey<String>(
                            'capsule_countdown_${c.id}',
                          ),
                          style: ThemeTypography.metaStyle(
                            color: liveDue
                                ? (theme.isLight
                                      ? style.waxShadow
                                      : style.emblemColor)
                                : theme.textSecondary,
                            fontSize: 10.4,
                            fontWeight: FontWeight.w600,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                      );
                    },
                  ),
                  if (c.isFromPartner)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.accent.withValues(alpha: 0.14),
                      ),
                      child: Text(
                        '来自 TA',
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 10.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                c.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.albumTitleStyle.copyWith(
                  fontSize: compact ? 16 : 17.5,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                '封存于 ${TimeCapsuleEntry.formatDotDate(c.createdAtMs)} · 解封 ${TimeCapsuleEntry.formatDotDateTime(c.unlockAtMs)}'
                '${c.linkedAnniversaryTitle != null ? ' · ${c.linkedAnniversaryTitle}' : ''}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 11,
                ).copyWith(
                  fontFeatures: ThemeTypography.tabularFigures,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (_, constraints) {
        final bool bounded = constraints.hasBoundedHeight;
        return Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: bounded ? MainAxisSize.max : MainAxisSize.min,
          children: <Widget>[
            if (bounded)
              Flexible(
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SingleChildScrollView(
                    primary: false,
                    physics: const NeverScrollableScrollPhysics(),
                    child: headerBody,
                  ),
                ),
              )
            else
              headerBody,
            const SizedBox(height: 12),
            Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  if (isDue)
                    SpringPressable(
                      key: ValueKey<String>('capsule_open_due_${c.id}'),
                      onTap: () => _openDueCapsule(c),
                      borderRadius: 999,
                      rippleColor: style.waxHighlight,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: style.waxColor,
                        ),
                        child: Text(
                          '立即破蜡启封',
                          style: ThemeTypography.metaStyle(
                            color: style.emblemColor,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    )
                  else ...<Widget>[
                    if (kWithYouTestLabEnabled)
                      SpringPressable(
                        key: ValueKey<String>('capsule_test_make_due_${c.id}'),
                        onTap: () async {
                          V3HapticsBridge.trigger('light_tap');
                          final updated = await widget.ritualsStore
                              .debugMakeCapsuleDueNow(
                                c.id,
                                now: _now,
                                libraryStore: widget.libraryStore,
                              );
                          if (!mounted) return;
                          GlassToast.show(
                            context,
                            updated == null
                                ? '模拟到期失败，请稍后重试'
                                : '已模拟到期：可立即破蜡，或退回首页验证自动弹出',
                            theme: theme,
                            icon: Icons.science_outlined,
                          );
                        },
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.accent.withValues(
                              alpha: theme.isLight ? 0.12 : 0.22,
                            ),
                            border: Border.all(
                              color: theme.accent.withValues(alpha: 0.45),
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Text(
                            '模拟到期',
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    if (!(c.isFromPartner && c.hasSealedCiphertext))
                      SpringPressable(
                        key: ValueKey<String>('capsule_early_open_${c.id}'),
                        onTap: () => _confirmAndOpenEarly(c),
                        borderRadius: 999,
                        rippleColor: theme.dangerColor,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.surfaceSecondary,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Text(
                            '紧急提前启封',
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.2,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                  ],
                  // P1-2: 修复写反的显隐条件，已配对在线/离线及单人态均正常显示「寄给 TA / 导出火漆信」。
                  if (!c.isFromPartner)
                    SpringPressable(
                      key: ValueKey<String>('capsule_send_partner_${c.id}'),
                      onTap: () => _sendCapsuleToPartner(c),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.cardSurfaceBg,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.send_outlined,
                              size: 13,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              _isCouplePaired ? '寄给 TA' : '导出火漆信',
                              style: ThemeTypography.metaStyle(
                                color: theme.textPrimary,
                                fontSize: 11.4,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Semantics(
                    button: true,
                    label: '删除时光胶囊《${c.title}》',
                    child: GestureDetector(
                      key: ValueKey<String>('capsule_delete_${c.id}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _confirmDeleteCapsule(c),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Center(
                          widthFactor: 1.0,
                          heightFactor: 1.0,
                          child: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: theme.textSecondary.withValues(alpha: 0.72),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
      },
    );
  }

  /// 「已启封珍藏」：按年份排成「时光信笺陈列架」，支持随时重读、一键重播 4 阶开封动效、导出长信图。
  Widget _buildOpenedArchiveTab(
    List<TimeCapsuleEntry> list,
    List<RemoteTimeCapsuleNotice> remoteOpenedCapsules,
    AdaptivePhotoTheme theme,
    double hPad,
    bool compact, {
    int columns = 1,
    double? leftPadding,
    double? topPadding,
    bool compactHeight = false,
    Widget? leadingSliver,
  }) {
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    final bool isCouplePaired = coupleStore != null && coupleStore.isPaired;

    if (list.isEmpty && remoteOpenedCapsules.isEmpty) {
      final Widget emptyBody = _buildEmptyState(
        theme: theme,
        icon: Icons.auto_stories_outlined,
        title: '时光信笺陈列架还是空的',
        subtitle: '每一封亲手破蜡拆开的时光胶囊信，都会按年份永久珍藏在这里，随时重读或重播开封仪式',
        ctaLabel: '去封存一封新信',
        onCta: _composeNewCapsule,
        compactHeight: compactHeight,
      );
      if (leadingSliver != null) {
        return CustomScrollView(
          key: const PageStorageKey<String>('capsules_opened_scroll'),
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: <Widget>[
            leadingSliver,
            SliverFillRemaining(hasScrollBody: false, child: emptyBody),
          ],
        );
      }
      return emptyBody;
    }

    // 按启封年份降序分组
    final byYear = <int, List<TimeCapsuleEntry>>{};
    for (final c in list) {
      byYear.putIfAbsent(c.archiveYear, () => <TimeCapsuleEntry>[]).add(c);
    }
    final years = byYear.keys.toList(growable: false)
      ..sort((a, b) => b.compareTo(a));
    final bool hasRemoteSection =
        isCouplePaired && remoteOpenedCapsules.isNotEmpty;
    final double resolvedLeft = leftPadding ?? hPad;
    final double resolvedTop = topPadding ?? 2;
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(
      1.0,
      2.0,
    );
    final double remoteOpenedExtent =
        (220.0 + (textScale - 1.0) * 112.0).roundToDouble();
    final double openedShelfExtent =
        (252.0 + (textScale - 1.0) * 145.0).roundToDouble();

    return KeyedSubtree(
      key: const Key('capsules_archive_shelf_list'),
      child: CustomScrollView(
        key: const PageStorageKey<String>('capsules_opened_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          ?leadingSliver,
          if (hasRemoteSection) ...<Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(resolvedLeft + 2, resolvedTop, hPad + 2, 8),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '双人同步 · 已启封火漆信',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '共 ${remoteOpenedCapsules.length} 封',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                resolvedLeft,
                0,
                hPad,
                years.isNotEmpty ? 14 : 28,
              ),
              sliver: _buildLazyMultiColumnSliver(
                itemCount: remoteOpenedCapsules.length,
                columns: columns,
                mainAxisExtent: remoteOpenedExtent,
                itemBuilder: (idx) {
                  final rc = remoteOpenedCapsules[idx];
                  return RemoteTimeCapsuleDeliveryCard(
                    key: ValueKey<String>(
                      'capsule_remote_opened_${rc.capsuleId}',
                    ),
                    store: coupleStore,
                    theme: theme,
                    capsule: rc,
                    nowMsProvider: () => _now.millisecondsSinceEpoch,
                    onTapRead: () => unawaited(
                      _openRemoteCapsuleExperience(rc, isJustOpened: false),
                    ),
                  );
                },
              ),
            ),
          ],
          for (int yearIdx = 0; yearIdx < years.length; yearIdx++) ...<Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                resolvedLeft + 2,
                (yearIdx == 0 && !hasRemoteSection) ? resolvedTop : 14,
                hPad + 2,
                8,
              ),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '${years[yearIdx]} 年 · 时光信笺陈列架',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '共 ${byYear[years[yearIdx]]!.length} 封',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                resolvedLeft,
                0,
                hPad,
                yearIdx == years.length - 1 ? 28 : 0,
              ),
              sliver: _buildLazyMultiColumnSliver(
                itemCount: byYear[years[yearIdx]]!.length,
                columns: columns,
                mainAxisExtent: openedShelfExtent,
                itemBuilder: (idx) => _buildOpenedShelfCard(
                  byYear[years[yearIdx]]![idx],
                  theme,
                  compact,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOpenedShelfCard(
    TimeCapsuleEntry c,
    AdaptivePhotoTheme theme,
    bool compact,
  ) {
    final style = c.sealStyle;
    final int fallbackMs = c.unlockAtMs > 0
        ? c.unlockAtMs
        : math.max(1, c.createdAtMs);
    final int openedMs =
        (c.openedAtMs != null && c.openedAtMs! > 0) ? c.openedAtMs! : fallbackMs;
    final daysSpanned = c.daysSpannedAt(
      DateTime.fromMillisecondsSinceEpoch(openedMs),
    );
    return SpringPressable(
      key: ValueKey<String>('capsule_opened_card_${c.id}'),
      onTap: () => _openLetterForReading(c, isReplay: false),
      borderRadius: theme.cardRadius,
      rippleColor: theme.accent,
      child: OpticalSurfaceCard(
        theme: theme,
        color: theme.paperFrameBg,
        borderRadius: theme.cardRadius,
        padding: const EdgeInsets.all(15),
        compact: true,
        child: Stack(
          children: <Widget>[
            Positioned(
              right: -2,
              top: -2,
              child: Opacity(
                opacity: 0.25,
                child: WaxSealMedallionWidget(
                  style: style,
                  size: 40,
                  brokenRemnant: true,
                ),
              ),
            ),
            LayoutBuilder(
              builder: (_, constraints) {
                final bool bounded = constraints.hasBoundedHeight;
                final Widget bodySection = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(right: 44),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: <Widget>[
                          Text(
                            '封存于 ${TimeCapsuleEntry.formatDotDate(c.createdAtMs)} · 启封于 ${TimeCapsuleEntry.formatDotDate(openedMs)} · 跨越 $daysSpanned 天',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 10.6,
                            ).copyWith(
                              fontFeatures: ThemeTypography.tabularFigures,
                            ),
                          ),
                          if (c.isOpenedEarly)
                            Container(
                              key: ValueKey<String>(
                                'capsule_early_mark_${c.id}',
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6.5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: theme.accent.withValues(alpha: 0.14),
                              ),
                              child: Text(
                                '提前启封印记',
                                style: ThemeTypography.metaStyle(
                                  color: theme.accent,
                                  fontSize: 9.8,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.only(right: 44),
                      child: Text(
                        c.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.albumTitleStyle.copyWith(
                          fontSize: compact ? 16.5 : 18,
                          color: theme.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      c.body.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyStyle.copyWith(
                        color: theme.textSecondary,
                        fontSize: 12.6,
                        height: 1.45,
                      ),
                    ),
                  ],
                );
                return Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: bounded ? MainAxisSize.max : MainAxisSize.min,
                  children: <Widget>[
                    if (bounded)
                      Flexible(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: SingleChildScrollView(
                            primary: false,
                            physics: const NeverScrollableScrollPhysics(),
                            child: bodySection,
                          ),
                        ),
                      )
                    else
                      bodySection,
                    const SizedBox(height: 11),
                    Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    SpringPressable(
                      key: ValueKey<String>('capsule_reread_${c.id}'),
                      onTap: () => _openLetterForReading(c, isReplay: false),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.controlActiveBg,
                        ),
                        child: Text(
                          '重读信笺',
                          style: ThemeTypography.metaStyle(
                            color: theme.controlActiveFg,
                            fontSize: 11.4,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    SpringPressable(
                      key: ValueKey<String>('capsule_replay_${c.id}'),
                      onTap: () => _openLetterForReading(c, isReplay: true),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.replay_rounded,
                              size: 13,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '重播开封动效',
                              style: ThemeTypography.metaStyle(
                                color: theme.textPrimary,
                                fontSize: 11.4,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (c.attachedPhotoPaths.isNotEmpty)
                      Text(
                        '附 ${c.attachedPhotoPaths.length} 张相纸',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 10.8,
                        ),
                      ),
                    Semantics(
                      button: true,
                      label: '删除已启封时光胶囊《${c.title}》',
                      child: GestureDetector(
                        key: ValueKey<String>('capsule_delete_${c.id}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _confirmDeleteCapsule(c),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Center(
                            widthFactor: 1.0,
                            heightFactor: 1.0,
                            child: Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                              color: theme.textSecondary.withValues(alpha: 0.72),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState({
    required AdaptivePhotoTheme theme,
    required IconData icon,
    required String title,
    required String subtitle,
    required String ctaLabel,
    required VoidCallback onCta,
    bool compactHeight = false,
  }) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: 24,
          vertical: compactHeight ? 12 : 24,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: OpticalSurfaceCard(
            theme: theme,
            color: theme.paperFrameBg,
            borderRadius: theme.cardRadius,
            compact: true,
            padding: EdgeInsets.symmetric(
              horizontal: 22,
              vertical: compactHeight ? 18 : 26,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 58,
                  height: 58,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: <Color>[
                        theme.accent.withValues(
                          alpha: theme.isLight ? 0.18 : 0.26,
                        ),
                        theme.accent.withValues(alpha: 0.03),
                      ],
                    ),
                    border: Border.all(
                      color: theme.accent.withValues(alpha: 0.24),
                      width: 0.7,
                    ),
                  ),
                  child: Icon(icon, size: 26, color: theme.accent),
                ),
                SizedBox(height: compactHeight ? 10 : 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: AppTheme.bodyStyle.copyWith(
                    color: theme.textSecondary,
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
                SizedBox(height: compactHeight ? 12 : 16),
                SpringPressable(
                  onTap: onCta,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 9.5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.controlActiveBg,
                    ),
                    child: Text(
                      ctaLabel,
                      style: ThemeTypography.metaStyle(
                        color: theme.controlActiveFg,
                        fontSize: 12.4,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SendCapsulePartnerDialog extends StatefulWidget {
  const _SendCapsulePartnerDialog({
    required this.theme,
    this.isPaired = true,
  });

  final AdaptivePhotoTheme theme;
  final bool isPaired;

  @override
  State<_SendCapsulePartnerDialog> createState() =>
      _SendCapsulePartnerDialogState();
}

class _SendCapsulePartnerDialogState extends State<_SendCapsulePartnerDialog> {
  late final TextEditingController _passCtrl;
  bool _obscurePassphrase = true;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _passCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _passCtrl.dispose();
    super.dispose();
  }

  void _submit(WaxEnvelopeDeliveryMode mode) {
    final pass = _passCtrl.text.trim();
    if (pass.isNotEmpty && (pass.length < 4 || pass.length > 12)) {
      setState(() {
        _errorText = '拆信口令需为 4–12 位，或留空直接封存';
      });
      return;
    }
    _safePopCapsuleRoute(context, (mode: mode, pass: pass));
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final Size dSize = MediaQuery.sizeOf(context);
    final bool tightDialog = dSize.width < 360 || dSize.height < 520;
    return AlertDialog(
      key: const Key('capsule_send_partner_dialog'),
      scrollable: true,
      insetPadding: tightDialog
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
          : const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
      backgroundColor: theme.paperFrameBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      title: Text(
        widget.isPaired ? '寄出火漆时光胶囊' : '导出火漆时光胶囊',
        style: ThemeTypography.sectionHeadingStyle(
          color: theme.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              widget.isPaired
                  ? '生成专属火漆信包寄给 TA，对方导入后同样保持火漆锁定，静待解封日。'
                  : '生成专属火漆信包用于备份或分享，导入后同样保持火漆锁定，静待解封日。',
              style: AppTheme.bodyStyle.copyWith(
                color: theme.textSecondary,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.only(left: 12, right: 4, top: 2, bottom: 2),
              decoration: BoxDecoration(
                color: theme.cardSurfaceBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _errorText != null
                      ? theme.dangerColor
                      : theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      key: const Key('capsule_send_partner_pass_input'),
                      controller: _passCtrl,
                      maxLength: 12,
                      obscureText: _obscurePassphrase,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      enableInteractiveSelection: false,
                      contextMenuBuilder: null,
                      autofillHints: null,
                      cursorColor: theme.accent,
                      onChanged: (_) {
                        if (_errorText != null) {
                          setState(() => _errorText = null);
                        }
                      },
                      style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
                      decoration: InputDecoration(
                        isDense: true,
                        counterText: '',
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        hintText: '可选 4–12 位拆信口令（留空则无需口令直接封存）',
                        hintStyle: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: _obscurePassphrase ? '显示口令' : '隐藏口令',
                    child: SpringPressable(
                      key: const Key('capsule_send_passphrase_visibility_btn'),
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(
                          () => _obscurePassphrase = !_obscurePassphrase,
                        );
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: SizedBox(
                        width: 40,
                        height: 40,
                        child: Center(
                          child: Icon(
                            _obscurePassphrase
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 17,
                            color: theme.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_errorText != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                _errorText!,
                style: ThemeTypography.metaStyle(
                  color: theme.dangerColor,
                  fontSize: 11.5,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                TextButton(
                  onPressed: () => _safePopCapsuleRoute(context),
                  child: Text(
                    '取消',
                    style: TextStyle(color: theme.textSecondary),
                  ),
                ),
                TextButton(
                  key: const Key('capsule_send_save_saf_btn'),
                  onPressed: () => _submit(WaxEnvelopeDeliveryMode.saveSaf),
                  child: Text(
                    '另存文件',
                    style: TextStyle(color: theme.textPrimary),
                  ),
                ),
                TextButton(
                  key: const Key('capsule_send_share_btn'),
                  onPressed: () => _submit(WaxEnvelopeDeliveryMode.share),
                  child: Text(
                    widget.isPaired ? '立即分享给 TA' : '立即导出分享',
                    style: TextStyle(
                      color: theme.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
