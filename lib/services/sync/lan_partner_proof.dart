part of 'lan_realtime_transport.dart';

String _randomProofId() {
  final rng = Random.secure();
  return base64Url.encode(List.generate(24, (_) => rng.nextInt(256)));
}

extension LanPartnerProof on LanRealtimeTransport {
  Future<String?> partnerProofSession(String peer) async {
    final config = _config;
    if (config == null || _disposed || !_connectedPeerIds.contains(peer)) {
      return null;
    }
    try {
      final session = await _channel.invokeMethod<String>(
        'partnerProofSession',
        {'spaceId': config.spaceId, 'peerId': peer},
      );
      if (session == null ||
          session.isEmpty ||
          !identical(config, _config) ||
          !_connectedPeerIds.contains(peer)) {
        return null;
      }
      return session;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _sendProof(
    String peer,
    String session,
    String kind,
    String queryId,
    Map<String, Object> body,
  ) async {
    final config = _config;
    if (config == null) return false;
    final env = await NativeAesGcmCoViewCipher.encryptViaChannel(
      _channel,
      spaceId: config.spaceId,
      memberId: config.memberId,
      deviceId: config.deviceId,
      signalId: 'proof_${_randomProofId()}',
      sentAtMs: _nowMsProvider(),
      plaintextJson: jsonEncode({
        'kind': kind,
        'spaceId': config.spaceId,
        'recipient': peer,
        'session': session,
        'queryId': queryId,
        ...body,
      }),
    );
    if (env == null ||
        session != await partnerProofSession(peer) ||
        !identical(config, _config)) {
      return false;
    }
    // Native verification reconstructs extended AAD. Sending it would expose the space ID.
    final sealed = env.toJson()..remove('aadB64');
    final raw = await _channel.invokeMapMethod<Object?, Object?>(
      'sendLanFrame',
      {
        'spaceId': config.spaceId,
        'peerId': peer,
        'frameKind': kind,
        'payloadBytes': Uint8List.fromList(
          utf8.encode(jsonEncode({'frameKind': kind, 'sealed': sealed})),
        ),
      },
    );
    return _lanBool(raw?['ok']);
  }

  Future<void> _receiveProof(String peer, String kind, Map raw) async {
    final config = _config;
    if (config == null || !_connectedPeerIds.contains(peer)) return;
    try {
      final env = EncryptedCoViewEnvelope.tryFromJson(
        Map<Object?, Object?>.from(raw),
      );
      if (env == null ||
          env.senderDeviceId != peer ||
          !env.envelopeId.startsWith('proof_') ||
          env.sentAtMs <= 0 ||
          env.aadB64.isNotEmpty) {
        return;
      }
      final plain = await NativeAesGcmCoViewCipher.decryptViaChannel(
        _channel,
        spaceId: config.spaceId,
        envelope: env,
      );
      if (plain == null) return;
      final body = jsonDecode(plain);
      final session = await partnerProofSession(peer);
      if (session == null ||
          !identical(config, _config) ||
          body is! Map ||
          body['session'] != session ||
          body['recipient'] != config.deviceId ||
          body['kind'] != kind ||
          body['spaceId'] != config.spaceId) {
        return;
      }
      final id = body['queryId'];
      if (id is! String || !LanAddressGuard.isSafeIdentifier(id)) return;
      if (kind == 'blob_has_query') {
        final items = body['items'];
        final seq = body['seq'];
        final scope = '$peer:$session';
        if (items is! List ||
            items.isEmpty ||
            items.length > 64 ||
            seq is! int ||
            seq <= (_proofReplay[scope] ?? 0)) {
          return;
        }
        _proofReplay[scope] = seq;
        await _answerRecoverableBlobQuery(
          peer,
          config.spaceId,
          id,
          session,
          items,
        );
      } else {
        final pending = _recoverableQueryReplies[id];
        final present = body['present'];
        if (pending == null ||
            pending.peerId != peer ||
            pending.session != session ||
            pending.digest != body['digest'] ||
            pending.response.isCompleted ||
            present is! Map) {
          return;
        }
        pending.response.complete(Map<String, bool>.from(present));
      }
    } catch (_) {
      // Malformed or unauthenticated input cannot satisfy a pending request.
    }
  }

  /// 向指定已认证在线伴侣逐项确认远端磁盘上是否实际持有原图或独立实况。
  /// 离线、未知 peer、超时或异常一律返回 `null`（调用方必须保守保留）。
  Future<Map<String, bool>?> queryPeerRecoverableBlobs({
    required String peerId,
    required List<({String key, String blobHash, SyncBlobTier tier})> items,
    String? expectedSession,
    Map<String, String>? receiptPhotoIds,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final cleanPeer = peerId.trim();
    final spaceId = _config?.spaceId;
    if (_disposed ||
        spaceId == null ||
        cleanPeer.isEmpty ||
        !_connectedPeerIds.contains(cleanPeer)) {
      return null;
    }
    if (items.isEmpty) return const <String, bool>{};
    final result = <String, bool>{};
    const batchSize = 64;
    for (var offset = 0; offset < items.length; offset += batchSize) {
      if (_disposed ||
          _config?.spaceId != spaceId ||
          !_connectedPeerIds.contains(cleanPeer)) {
        return null;
      }
      final batch = items.sublist(
        offset,
        offset + batchSize < items.length ? offset + batchSize : items.length,
      );
      final queryId = _randomProofId();
      final entries = [
        for (final item in batch)
          {
            'key': item.key,
            'blobHash': item.blobHash,
            'tier': item.tier.storageValue,
            if (receiptPhotoIds != null) 'photoId': receiptPhotoIds[item.key],
          },
      ];
      final session = await partnerProofSession(cleanPeer);
      if (session == null ||
          (expectedSession != null && expectedSession != session)) {
        return null;
      }
      final completer = Completer<Map<String, bool>?>();
      _recoverableQueryReplies[queryId] = (
        peerId: cleanPeer,
        session: session,
        digest: SyncCryptoHelper.sha256Hex(jsonEncode(entries)),
        response: completer,
      );
      try {
        if (!await _sendProof(cleanPeer, session, 'blob_has_query', queryId, {
          'items': entries,
          'seq': ++_recoverableQuerySeq,
        })) {
          return null;
        }
        final batchReply = await completer.future.timeout(
          timeout,
          onTimeout: () => null,
        );
        if (batchReply == null) return null;
        for (final item in batch) {
          // Legacy peers echo the request keys even for files outside the
          // committed photo index. Only the scoped reply can prove delivery.
          final key = receiptPhotoIds == null ? item.key : 'saved1:${item.key}';
          if (!batchReply.containsKey(key)) return null;
          result[item.key] = batchReply[key] == true;
        }
      } catch (_) {
        return null;
      } finally {
        _recoverableQueryReplies.remove(queryId);
      }
    }
    return result;
  }

  Future<void> _answerRecoverableBlobQuery(
    String peerId,
    String spaceId,
    String queryId,
    String session,
    List<Object?> rawItems,
  ) async {
    final checker = onCheckLocalRecoverableBlobs;
    if (_disposed ||
        checker == null ||
        _config?.spaceId != spaceId ||
        !_connectedPeerIds.contains(peerId)) {
      return;
    }
    final receipts =
        <({String key, String blobHash, SyncBlobTier tier, String photoId})>[];
    final parsed = <({String key, String blobHash, SyncBlobTier tier})>[];
    for (final entry in rawItems) {
      if (parsed.length >= 64) break;
      if (entry is! Map) continue;
      final key = _lanTrimmedString(entry['key']);
      if (key.isEmpty ||
          key.length > 96 ||
          LanAddressGuard.containsVaultOrTraversal(key)) {
        continue;
      }
      final tier = SyncBlobTier.fromStorage(
        _lanNullableTrimmedString(entry['tier']),
      );
      if (tier != SyncBlobTier.original && tier != SyncBlobTier.motion) {
        continue;
      }
      final hash = LanAddressGuard.normalizeBlobKeyForTier(
        _lanTrimmedString(entry['blobHash']),
        tier,
      );
      if (!LanAddressGuard.isValidBlobHash(hash)) continue;
      if (entry.containsKey('photoId')) {
        final photoId = entry['photoId'];
        if (photoId is! String ||
            photoId.isEmpty ||
            photoId.length > 256 ||
            LanAddressGuard.containsVaultOrTraversal(photoId) ||
            !LanAddressGuard.isValidBlobHash(key)) {
          return;
        }
        receipts.add((key: key, blobHash: hash, tier: tier, photoId: photoId));
      }
      parsed.add((key: key, blobHash: hash, tier: tier));
    }
    try {
      final saved = onCheckSavedPhotos;
      if (receipts.isNotEmpty &&
          (saved == null || receipts.length != rawItems.length)) {
        return;
      }
      final checked = receipts.isEmpty
          ? await checker(parsed)
          : await saved!(peerId, receipts);
      if (_disposed ||
          _config?.spaceId != spaceId ||
          !_connectedPeerIds.contains(peerId)) {
        return;
      }
      final present = <String, bool>{
        for (final item in parsed)
          (receipts.isEmpty ? item.key : 'saved1:${item.key}'):
              checked[item.key] == true,
      };
      await _sendProof(peerId, session, 'blob_has_reply', queryId, {
        'digest': SyncCryptoHelper.sha256Hex(jsonEncode(rawItems)),
        'present': present,
      });
    } catch (_) {
      // Conservative: ignore errors; requester treats timeout/absence as non-recoverable.
    }
  }
}
