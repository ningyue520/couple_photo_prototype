import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Authenticate the channel stub with the existing test blob codec. The JVM
// guard suite separately exercises real AES-GCM tag rejection.
final _material = SyncCryptoHelper.randomHex(64);
String _binding(Map e, String space) => jsonEncode([
  space,
  e['senderMemberId'],
  e['senderDeviceId'],
  e['envelopeId'],
  e['sentAtMs'],
  e['keyVersion'],
]);

Map openControl(Map e, String space) {
  final bytes = Uint8List.fromList([
    for (final field in ['nonceB64', 'ciphertextB64', 'authTagB64'])
      ...base64Decode(e[field] as String),
  ]);
  return jsonDecode(
    utf8.decode(
      SyncCryptoHelper.openBlob(
        sealedBytes: bytes,
        spaceKeyMaterial: _material,
        blobHash: _binding(e, space),
      ),
    ),
  ) as Map;
}

Object? controlChannel(MethodCall call, {String? session = 'authenticated'}) {
  final args = call.arguments as Map;
  if (call.method == 'partnerProofSession') return session;
  final space = args['spaceId'] as String;
  if (call.method == 'decryptEnvelope') {
    try {
      return jsonEncode(openControl(args['envelope'] as Map, space));
    } catch (_) {
      return null;
    }
  }
  if (call.method != 'encryptEnvelope') return null;
  final bytes = SyncCryptoHelper.sealBlob(
    plaintext: utf8.encode(args['opsJson'] as String),
    spaceKeyMaterial: _material,
    blobHash: _binding(args, space),
  );
  return {
    'keyVersion': 1,
    'nonceB64': base64Encode(bytes.sublist(0, 12)),
    'ciphertextB64': base64Encode(bytes.sublist(12, bytes.length - 32)),
    'authTagB64': base64Encode(bytes.sublist(bytes.length - 32)),
    'aadB64': base64Encode(utf8.encode(space)),
  };
}

Uint8List fixtureFrame(
  Map<String, Object?> input, {
  required String sender,
  required String recipient,
  required int sequence,
  String session = 'authenticated',
}) {
  final body = {...input};
  final data = body.remove('chunkB64') as String?;
  final kind = body.remove('frameKind');
  final header = {
    'algorithm': 'AES-256-GCM',
    'keyVersion': 1,
    'senderMemberId': 'member_fixture',
    'senderDeviceId': sender,
    'envelopeId': 'ctrl_fixture_$sequence',
    'sentAtMs': 1,
  };
  final sealed = controlChannel(
    MethodCall('encryptEnvelope', {
      ...header,
      'spaceId': body['spaceId'],
      'opsJson': jsonEncode({
        ...body,
        'recipient': recipient,
        'session': session,
        'kind': kind,
        'seq': sequence,
        if (data != null)
          'partSha256': SyncCryptoHelper.sha256BytesHex(base64Decode(data)),
      }),
    }),
  ) as Map;
  return utf8.encode(
    jsonEncode({
      'frameKind': kind,
      'sealed': {...header, ...sealed}..remove('aadB64'),
      'data': ?data,
    }),
  );
}

const _space = 'private_space_123';
const _tier = SyncBlobTier.original;
const _controls = {'blob_get', 'blob_resume_query', 'blob_resume_reply'};
final _bytes = Uint8List.fromList(List.generate(1200, (i) => i % 251));
final _hash = SyncCryptoHelper.sha256BytesHex(_bytes);

void _deliver(LanRealtimeTransport lan, String? sender, Uint8List bytes) {
  lan.handleNativeEvent({
    'type': 'lan_frame',
    'peerId': sender,
    'payloadBytes': bytes,
  });
}

class _Pair {
  final devices = <String, LanRealtimeTransport>{};
  final frames = <Map>[];
  final sent = <Map>[];
  final parts = <int>[];
  final staged = BytesBuilder();
  int resolutions = 0;
  int queries = 0;
  int finishes = 0;
  int appends = 0;
  String? session = 'authenticated';
  bool failCrypto = false;
  bool rotateDuringSeal = false;
  bool forward = true;
  bool injectPlainReply = false;
  LanRealtimeTransport get a => devices['dev_a']!;
  LanRealtimeTransport get b => devices['dev_b']!;

  Future<void> start() async {
    for (final id in ['dev_a', 'dev_b']) {
      final other = id == 'dev_a' ? 'dev_b' : 'dev_a';
      final channel = MethodChannel('test/r4/control/$id');
      final lan = devices[id] = LanRealtimeTransport(
        channel: channel,
        persistentResume: true,
        listenNativeEventChannel: true,
        eventStreamOverride: const Stream.empty(),
        autoConnectDiscoveredPeers: false,
        maxSingleFrameBlobBytes: 512,
        blobChunkRawBytes: 400,
        blobDownloadTimeout: const Duration(seconds: 2),
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map? ?? {};
        switch (call.method) {
          case 'getLocalLanAddress':
          case 'startLanDiscoveryAndServer':
            return {
              'ok': true,
              'host': '192.168.1.10',
              'port': 48813,
              'serverRunning': true,
            };
          case 'listDiscoveredPeers':
            return {
              'running': true,
              'connectedPeers': [other],
            };
          case 'partnerProofSession':
          case 'encryptEnvelope':
          case 'decryptEnvelope':
            if (failCrypto && call.method == 'encryptEnvelope') return null;
            if (rotateDuringSeal && call.method == 'encryptEnvelope') {
              session = 'rotated';
            }
            return controlChannel(call, session: session);
          case 'appendSyncStagingChunk':
            appends++;
            staged.add(args['data'] as Uint8List);
            return {'bytes': staged.length};
          case 'querySyncStagingContiguousBytes':
            if (args['finish'] != true) queries++;
            if (args['finish'] == true) finishes++;
            return {
              'bytes': staged.length,
              if (args['finish'] == true) 'data': staged.takeBytes(),
            };
          case 'sendLanFrame':
            final kind = args['frameKind'];
            final data = args['payloadBytes'] as Uint8List;
            frames.add(args);
            if (_controls.contains(kind)) sent.add(args);
            if (kind == 'blob_chunk_part') parts.add(args['partIndex'] as int);
            if (forward) {
              if (injectPlainReply && kind == 'blob_resume_reply') {
                final body = openControl(
                  jsonDecode(utf8.decode(data))['sealed'] as Map,
                  _space,
                );
                _deliver(
                  devices[other]!,
                  id,
                  utf8.encode(
                    jsonEncode({...body, 'frameKind': kind, 'nextPart': 2}),
                  ),
                );
              }
              _deliver(devices[other]!, id, data);
            }
            return {'ok': true};
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      addTearDown(lan.dispose);
      await lan.connect(
        SyncTransportConfig(
          spaceId: _space,
          memberId: 'mem_$id',
          deviceId: id,
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: true,
        ),
      );
    }
    b.onResolveLocalEncryptedBlob = (hash, tier) async {
      resolutions++;
      return tier == SyncBlobTier.thumbnail ? _bytes.sublist(0, 128) : _bytes;
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Pair pair;
  setUp(() async {
    pair = _Pair();
    await pair.start();
  });
  test('capture every retry frame for original motion thumbnail', () async {
    final forbidden = <String>{_space, _hash, 'authenticated'};
    for (final tier in [_tier, SyncBlobTier.motion, SyncBlobTier.thumbnail]) {
      final received = pair.a.inboundBlobs.first;
      final expected = tier == SyncBlobTier.thumbnail
          ? _bytes.sublist(0, 128)
          : _bytes;
      forbidden.add(SyncCryptoHelper.sha256BytesHex(expected));
      await pair.a.retryInvalidStagedBlob(_hash, tier);
      expect(
        (await received.timeout(const Duration(seconds: 3))).encryptedBytes,
        expected,
      );
    }
    expect(pair.frames.map((f) => f['frameKind']), [
      for (var i = 0; i < 2; i++) ...[
        ..._controls,
        ...List.filled(3, 'blob_chunk_part'),
        'blob_chunk_end',
      ],
      'blob_get',
      'blob_response',
    ]);
    final opaqueIds = <String>{};
    final raws = <String>[];
    for (final frame in pair.frames) {
      final raw = utf8.decode(frame['payloadBytes'] as Uint8List);
      raws.add(raw);
      final wire = jsonDecode(raw) as Map;
      final envelope = wire['sealed'] as Map;
      final opaque = envelope['envelopeId'] as String;
      expect(opaque, startsWith('ctrl_'));
      expect(opaqueIds.add(opaque), isTrue);
      expect(envelope.containsKey('aadB64'), isFalse);
      final body = openControl(envelope, _space);
      expect(body['kind'], frame['frameKind']);
      for (final key in ['partSha256', 'cipherSha256']) {
        if (body[key] case final String digest) forbidden.add(digest);
      }
      if (body['transferId'] case final String id) forbidden.add(id);
      stdout.writeln('${frame['frameKind']} keys=${wire.keys.join(',')}');
    }
    stdout.writeln('frames=${raws.length}');
    for (final raw in raws) {
      for (final key in [
        'spaceId',
        'blobHash',
        'transferId',
        'cipherSha256',
        'partSha256',
        'partIndex',
        'totalParts',
        'chunkBytes',
        'totalBytes',
        'tier',
      ]) {
        expect(raw, isNot(contains('"$key"')));
      }
      for (final value in forbidden) {
        expect(
          raw.contains(value),
          isFalse,
          reason: 'metadata exposed in ${jsonDecode(raw)['frameKind']}',
        );
      }
      expect(
        (jsonDecode(raw) as Map).keys,
        everyElement(isIn(['frameKind', 'sealed', 'data'])),
      );
    }
  });

  test(
    'directed blob_put seals metadata and delivers identical ciphertext',
    () async {
      final data = _bytes.sublist(0, 128);
      final hash = SyncCryptoHelper.sha256BytesHex(data);
      final received = pair.b.inboundBlobs.first;
      expect(
        (await pair.a.uploadBlob(
          blobHash: hash,
          tier: SyncBlobTier.thumbnail,
          encryptedBytes: data,
        )).ok,
        isTrue,
      );
      expect(
        (await received.timeout(const Duration(seconds: 2))).encryptedBytes,
        data,
      );
      final raw = utf8.decode(pair.frames.single['payloadBytes'] as Uint8List);
      expect(raw, isNot(contains(hash)));
      expect(raw, isNot(contains(_space)));
      final wire = jsonDecode(raw) as Map;
      expect(wire.keys, unorderedEquals(['frameKind', 'sealed', 'data']));
      expect(wire['frameKind'], 'blob_put');
      expect(openControl(wire['sealed'] as Map, _space)['cipherSha256'], hash);
    },
  );

  for (final kind in ['blob_chunk_part', 'blob_chunk_end']) {
    test(
      '$kind rejects plaintext, tamper, cross-session, wrong recipient and replay before disk',
      () async {
        final part = kind == 'blob_chunk_part';
        final body = {
          'spaceId': _space,
          'frameKind': kind,
          'transferId': 'bt_fixture',
          'blobHash': _hash,
          'tier': 'original',
          'chunkBytes': 400,
          'totalBytes': 1200,
          'totalParts': 3,
          'cipherSha256': _hash,
          if (part) 'partIndex': 0,
          if (part) 'chunkB64': base64Encode(_bytes.sublist(0, 400)),
        };
        Uint8List frame({
          String recipient = 'dev_a',
          String session = 'authenticated',
        }) => fixtureFrame(
          body,
          sender: 'dev_b',
          recipient: recipient,
          sequence: 1,
          session: session,
        );
        final valid = frame();
        final wire = jsonDecode(utf8.decode(valid)) as Map;
        final sealed = wire['sealed'] as Map;
        final tag = base64Decode(sealed['authTagB64'] as String);
        tag[0] ^= 1;
        void inject(Uint8List bytes) => _deliver(pair.a, 'dev_b', bytes);
        int writes() => part ? pair.appends : pair.finishes;
        inject(utf8.encode(jsonEncode(body)));
        inject(frame(session: 'stale'));
        inject(frame(recipient: 'dev_c'));
        inject(
          utf8.encode(
            jsonEncode({
              ...wire,
              'sealed': {...sealed, 'authTagB64': base64Encode(tag)},
            }),
          ),
        );
        if (part) {
          inject(
            utf8.encode(
              jsonEncode({...wire, 'data': base64Encode(Uint8List(400))}),
            ),
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(writes(), 0);
        if (!part) pair.staged.add(_bytes);
        inject(valid);
        inject(valid);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(writes(), 1);
      },
    );
  }

  test('retry and download exchange only directed sealed controls', () async {
    pair.injectPlainReply = true;
    final retry = pair.a.inboundBlobs.first;
    await pair.a.retryInvalidStagedBlob('a' * 64, _tier);
    expect(
      (await retry.timeout(const Duration(seconds: 3))).encryptedBytes,
      _bytes,
    );
    final result = await pair.a.downloadBlob(blobHash: _hash, tier: _tier);
    expect(result.encryptedBytes, _bytes, reason: result.errorCode);
    expect(pair.queries, 2);
    expect(pair.parts, [0, 1, 2, 0, 1, 2]);
    expect(pair.sent.map((m) => m['frameKind']), [..._controls, ..._controls]);
    final ids = <String>{};
    for (final args in pair.sent) {
      expect(
        args.keys,
        unorderedEquals(['spaceId', 'peerId', 'frameKind', 'payloadBytes']),
      );
      final raw = utf8.decode(args['payloadBytes'] as Uint8List);
      final wire = jsonDecode(raw) as Map;
      expect(wire.keys, unorderedEquals(['frameKind', 'sealed']));
      expect(wire['frameKind'], args['frameKind']);
      for (final key in [
        'spaceId',
        'blobHash',
        'transferId',
        'cipherSha256',
        'aadB64',
        'nextPart',
        'chunkBytes',
        'fresh',
        'tier',
      ]) {
        expect(raw, isNot(contains('"$key"')));
      }
      for (final value in [_space, _hash, 'a' * 64, 'authenticated']) {
        expect(raw, isNot(contains(value)));
      }
      final sealed = wire['sealed'] as Map;
      expect(sealed['envelopeId'], startsWith('ctrl_'));
      expect(ids.add(sealed['envelopeId'] as String), isTrue);
      final body = openControl(sealed, _space);
      expect(body['recipient'], args['peerId']);
      expect(body['kind'], wire['frameKind']);
      expect(body['session'], pair.session);
      if (wire['frameKind'] == 'blob_get') {
        expect(body['fresh'] == true, args == pair.sent.first);
      }
    }
    stdout.writeln(
      'R4 captured ${pair.sent.length} directed controls, outer keys [frameKind, sealed], metadata absent',
    );
  });

  test('reject plaintext, tag damage, AAD, wrong session, recipient, sender, kind and replay', () async {
    pair.forward = false;
    await pair.a.retryInvalidStagedBlob(_hash, _tier);
    final valid = pair.sent.single['payloadBytes'] as Uint8List;
    final wire = jsonDecode(utf8.decode(valid)) as Map;
    final sealed = wire['sealed'] as Map;
    final body = openControl(sealed, _space);
    void inject(Map value) =>
        _deliver(pair.b, 'dev_a', utf8.encode(jsonEncode(value)));
    for (final kind in _controls) {
      inject({
        ...body,
        'frameKind': kind,
        'transferId': 'bt_probe',
        'cipherSha256': _hash,
        'nextPart': 2,
      });
    }
    final tag = base64Decode(sealed['authTagB64'] as String);
    tag[0] ^= 1;
    inject({
      ...wire,
      'sealed': {...sealed, 'authTagB64': base64Encode(tag)},
    });
    inject({
      ...wire,
      'sealed': {...sealed, 'aadB64': ''},
    });
    inject({
      ...wire,
      'sealed': {...sealed, 'aadB64': 'Zm9yZ2Vk'},
    });
    inject({...wire, 'tier': 'original'});
    inject({...wire, 'frameKind': 'blob_resume_query'});
    _deliver(pair.b, null, valid);
    _deliver(pair.b, 'dev_c', valid);
    _deliver(pair.a, 'dev_a', valid);
    await Future<void>.delayed(Duration.zero);
    expect(pair.resolutions, 0);
    expect(pair.sent, hasLength(1));
    pair.session = 'new_session';
    _deliver(pair.b, 'dev_a', valid);
    await Future<void>.delayed(Duration.zero);
    expect(pair.resolutions, 0);
    expect(pair.sent, hasLength(1));
    pair.session = 'authenticated';
    for (final change in [
      {'recipient': 'dev_c'},
      {'session': 'old_session'},
      {'spaceId': 'wrong'},
    ]) {
      final updated = controlChannel(
        MethodCall('encryptEnvelope', {
          ...sealed,
          'spaceId': _space,
          'opsJson': jsonEncode({...body, ...change}),
        }),
      ) as Map;
      inject({
        ...wire,
        'sealed': {...sealed, ...updated}..remove('aadB64'),
      });
    }
    await Future<void>.delayed(Duration.zero);
    expect(pair.resolutions, 0);
    _deliver(pair.b, 'dev_a', valid);
    _deliver(pair.b, 'dev_a', valid);
    await Future<void>.delayed(Duration.zero);
    expect(pair.resolutions, 1);
  });

  test('seal separately for each online peer', () async {
    pair.forward = false;
    pair.a.handleNativeEvent({'type': 'lan_peer_connected', 'peerId': 'dev_c'});
    final pending = pair.a.downloadBlob(blobHash: _hash, tier: _tier);
    await Future<void>.delayed(Duration.zero);
    expect(
      pair.sent.map((m) => m['peerId']),
      unorderedEquals(['dev_b', 'dev_c']),
    );
    for (final args in pair.sent) {
      final wire = jsonDecode(utf8.decode(args['payloadBytes'] as Uint8List));
      expect(
        openControl(wire['sealed'] as Map, _space)['recipient'],
        args['peerId'],
      );
    }
    pair.a.handleNativeEvent({'type': 'lan_peer_disconnected'});
    expect((await pending).ok, isFalse);
  });

  test('missing session and encryption failure never send plaintext', () async {
    pair.session = null;
    expect(
      (await pair.a.downloadBlob(blobHash: _hash, tier: _tier)).ok,
      isFalse,
    );
    pair.session = 'authenticated';
    pair.failCrypto = true;
    expect(
      (await pair.a.downloadBlob(blobHash: _hash, tier: _tier)).ok,
      isFalse,
    );
    pair.failCrypto = false;
    pair.rotateDuringSeal = true;
    expect(
      (await pair.a.downloadBlob(blobHash: _hash, tier: _tier)).ok,
      isFalse,
    );
    expect(pair.session, 'rotated');
    expect(pair.sent, isEmpty);
  });
}
