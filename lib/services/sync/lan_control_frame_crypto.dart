part of 'lan_realtime_transport.dart';

class _ControlFrames {
  int nextSequence = 0;
  final _received = <(String, String), Set<int>>{};

  // Concurrent native decryptions can finish out of order. Never reopen
  // sequence numbers older than the window when pruning its history.
  bool accept(String peer, String session, int sequence) {
    if (sequence <= 0) return false;
    final seen = _received.putIfAbsent((peer, session), () => <int>{});
    final highest = seen.fold(sequence, max);
    if (sequence <= highest - 128) return false;
    seen.removeWhere((n) => n <= highest - 128);
    return seen.add(sequence);
  }
}

extension _LanControlFrameCrypto on LanRealtimeTransport {
  Future<Map<Object?, Object?>?> _sendSealedControlFrame(
    String peer,
    String kind,
    Map<String, Object?> body,
  ) async {
    final config = _config;
    if (config == null) return null;
    final session = await partnerProofSession(peer);
    if (session == null || !identical(config, _config)) return null;
    final env = await NativeAesGcmCoViewCipher.encryptViaChannel(
      _channel,
      spaceId: config.spaceId,
      memberId: config.memberId,
      deviceId: config.deviceId,
      signalId: 'ctrl_${_randomProofId()}',
      sentAtMs: _nowMsProvider(),
      plaintextJson: jsonEncode({
        ...body,
        'kind': kind,
        'spaceId': config.spaceId,
        'recipient': peer,
        'session': session,
        'seq': ++_controlFrames.nextSequence,
      }),
    );
    if (env == null ||
        session != await partnerProofSession(peer) ||
        !identical(config, _config) ||
        _disposed) {
      return null;
    }
    final sealed = env.toJson()..remove('aadB64');
    return _channel.invokeMapMethod<Object?, Object?>('sendLanFrame', {
      'spaceId': config.spaceId,
      'peerId': peer,
      'frameKind': kind,
      'payloadBytes': Uint8List.fromList(
        utf8.encode(jsonEncode({'frameKind': kind, 'sealed': sealed})),
      ),
    });
  }

  Future<bool> _sendBlobResumeFrame(
    String peer,
    String kind,
    String transferId,
    Map<String, Object?> body,
  ) async {
    final result = await _sendSealedControlFrame(peer, kind, {
      'transferId': transferId,
      ...body,
    });
    return _lanBool(result?['ok']);
  }

  Future<Map<Object?, Object?>?> _requestSealedBlob(
    String hash,
    SyncBlobTier tier,
  ) async {
    final config = _config;
    Map<Object?, Object?>? result;
    for (final peer in _connectedPeerIds.toList()) {
      if (!identical(config, _config)) return null;
      final raw = await _sendSealedControlFrame(peer, 'blob_get', {
        'blobHash': hash,
        'tier': tier.storageValue,
      });
      if (!identical(config, _config)) return null;
      if (_isUnverifiedSpaceUnboundMap(raw) || _isSpaceUnboundMap(raw)) {
        return raw;
      }
      if (result == null || !_lanBool(result['ok'])) result = raw;
    }
    return result;
  }

  Future<void> _receiveSealedControlFrame(
    String peer,
    String kind,
    Map raw,
  ) async {
    final config = _config;
    if (config == null ||
        !_connectedPeerIds.contains(peer) ||
        raw.containsKey('aadB64')) {
      return;
    }
    try {
      final env = EncryptedCoViewEnvelope.tryFromJson(
        Map<Object?, Object?>.from(raw),
      );
      if (env == null ||
          env.senderDeviceId != peer ||
          !env.envelopeId.startsWith('ctrl_') ||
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
          _disposed ||
          body is! Map ||
          body['kind'] != kind ||
          body['spaceId'] != config.spaceId ||
          body['recipient'] != config.deviceId ||
          body['session'] != session ||
          body['seq'] is! int ||
          !_controlFrames.accept(peer, session, body['seq'] as int)) {
        return;
      }
      if (kind == 'blob_get') {
        if (body['blobHash'] is! String) return;
        final tier = SyncBlobTier.fromStorage(
          _lanNullableTrimmedString(body['tier']),
        );
        final hash = LanAddressGuard.normalizeBlobKeyForTier(
          _lanTrimmedString(body['blobHash']),
          tier,
        );
        if (LanAddressGuard.isValidBlobKeyForTier(hash, tier)) {
          await _serveInboundBlobRequest(
            hash,
            tier,
            targetPeerId: peer,
            fresh: body['fresh'] == true,
          );
        }
        return;
      }
      final id = _lanTrimmedString(body['transferId']);
      if (!LanAddressGuard.isSafeIdentifier(id)) return;
      if (kind == 'blob_resume_query') {
        if (persistentResume && body['chunkBytes'] != null) {
          _stageFrame(peer, kind, body);
        } else {
          await _answerBlobResumeQuery(
            peer,
            id,
            _lanTrimmedString(body['cipherSha256']),
          );
        }
      } else if (kind == 'blob_resume_reply') {
        final pending = _resumeReplies[id];
        if (pending != null &&
            pending.peerId == peer &&
            !pending.response.isCompleted) {
          pending.response.complete(
            LanRealtimeTransport._asInt(body['nextPart']),
          );
        }
      }
    } catch (_) {
      // Malformed or unauthenticated input cannot initiate a transfer.
    }
  }
}
