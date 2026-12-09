import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/cloud_sync_transport.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/sync/webdav_sync_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

SyncEnvelopeV1 _makeSealedEnvelope({
  required String envelopeId,
  required String spaceId,
  required String memberId,
  required String deviceId,
  String spaceKey = 'v11-test-space-master-key-material',
  int sentAtMs = 1765010000000,
  String? cursor,
}) {
  final op = SyncOp(
    opId: '${envelopeId}_op1',
    spaceId: spaceId,
    authorMemberId: memberId,
    deviceId: deviceId,
    hlc: HlcTimestamp(
      physicalMs: sentAtMs,
      logicalCounter: 1,
      deviceId: deviceId,
    ),
    type: SyncOpType.dualHeartToggle,
    entityId: 'photo_001',
    payload: const <String, Object?>{'liked': true},
  );
  return SyncCryptoHelper.sealOps(
    envelopeId: envelopeId,
    spaceId: spaceId,
    senderMemberId: memberId,
    senderDeviceId: deviceId,
    keyVersion: 1,
    spaceKeyMaterial: spaceKey,
    ops: <SyncOp>[op],
    sentAtMs: sentAtMs,
    cursor: cursor,
  );
}

Uint8List _makeEncryptedBlob(String seed, {int length = 64}) {
  final plain = Uint8List.fromList(
    List<int>.generate(length, (i) => (seed.codeUnitAt(i % seed.length) + i) & 0xFF),
  );
  final hash = SyncCryptoHelper.digestHex(seed);
  return SyncCryptoHelper.sealBlob(
    plaintext: plain,
    spaceKeyMaterial: 'v11-test-space-master-key-material',
    blobHash: hash,
  );
}

class _RecordedHttpCall {
  const _RecordedHttpCall({
    required this.method,
    required this.uri,
    required this.headers,
    required this.bodyBytes,
  });

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final Uint8List? bodyBytes;
}

class _FakeCloudHttpClient implements CloudHttpClient {
  _FakeCloudHttpClient(this._handler);

  final Future<CloudHttpResponse> Function(_RecordedHttpCall call) _handler;
  final List<_RecordedHttpCall> calls = <_RecordedHttpCall>[];
  bool closed = false;

  @override
  Future<CloudHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    Uint8List? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final call = _RecordedHttpCall(
      method: method,
      uri: uri,
      headers: Map<String, String>.from(headers),
      bodyBytes: bodyBytes,
    );
    calls.add(call);
    return _handler(call);
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

class _FakeCloudWebSocketConnection implements CloudWebSocketConnection {
  final StreamController<String> _inbound =
      StreamController<String>.broadcast();
  final Completer<void> _doneCompleter = Completer<void>();
  final List<String> sentFrames = <String>[];
  bool closed = false;

  void injectServerFrame(Map<String, Object?> frame) {
    if (!closed) {
      _inbound.add(jsonEncode(frame));
    }
  }

  Future<void> simulateUnexpectedDrop() async {
    if (closed) return;
    closed = true;
    await _inbound.close();
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  @override
  Stream<String> get messages => _inbound.stream;

  @override
  Future<void> get done => _doneCompleter.future;

  @override
  void sendText(String text) {
    if (closed) throw StateError('WebSocket already closed');
    sentFrames.add(text);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (closed) return;
    closed = true;
    await _inbound.close();
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }
}

class _FakeCloudWebSocketConnector implements CloudWebSocketConnector {
  final List<Uri> connectedUris = <Uri>[];
  final List<Map<String, String>> connectedHeaders = <Map<String, String>>[];
  final List<_FakeCloudWebSocketConnection> connections =
      <_FakeCloudWebSocketConnection>[];

  @override
  Future<CloudWebSocketConnection> connect(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    Iterable<String>? protocols,
  }) async {
    connectedUris.add(uri);
    connectedHeaders.add(Map<String, String>.from(headers));
    final conn = _FakeCloudWebSocketConnection();
    connections.add(conn);
    return conn;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('server_blueprint 完整性与三方契约对齐', () {
    test('全部 6 个蓝图文件存在、合法且严格对齐 7 接口与安全红线', () {
      const requiredPaths = <String>[
        'server_blueprint/README.md',
        'server_blueprint/openapi.yaml',
        'server_blueprint/cloudflare_worker/wrangler.toml',
        'server_blueprint/cloudflare_worker/package.json',
        'server_blueprint/cloudflare_worker/tsconfig.json',
        'server_blueprint/cloudflare_worker/src/index.ts',
      ];
      for (final rel in requiredPaths) {
        final file = File(rel);
        expect(file.existsSync(), isTrue, reason: '缺少上云蓝图文件: $rel');
        expect(file.lengthSync(), greaterThan(100), reason: '蓝图文件内容为空: $rel');
      }

      final pkg =
          jsonDecode(
                File(
                  'server_blueprint/cloudflare_worker/package.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      expect(pkg['name'], 'withyou-couple-sync-worker');
      final scripts = pkg['scripts'] as Map<String, dynamic>;
      expect(scripts['deploy'], contains('wrangler deploy'));
      expect(scripts['typecheck'], contains('tsc'));

      final tsconfig =
          jsonDecode(
                File(
                  'server_blueprint/cloudflare_worker/tsconfig.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final compilerOptions =
          tsconfig['compilerOptions'] as Map<String, dynamic>;
      expect(compilerOptions['strict'], isTrue);
      expect(compilerOptions['noEmit'], isTrue);

      final wrangler = File(
        'server_blueprint/cloudflare_worker/wrangler.toml',
      ).readAsStringSync();
      expect(wrangler, contains('class_name = "CoupleRoomDO"'));
      expect(wrangler, contains('class_name = "PairingRoomDO"'));
      expect(wrangler, contains('new_sqlite_classes'));
      expect(wrangler, contains('binding = "BLOB_BUCKET"'));
      expect(wrangler, contains('DEFAULT_SPACE_QUOTA_BYTES'));
      expect(wrangler, contains('RATE_LIMIT_OPS_PER_MINUTE'));

      final openapi = File('server_blueprint/openapi.yaml').readAsStringSync();
      expect(openapi, contains('openapi: 3.1.0'));
      expect(openapi, contains('x-websocket-protocol:'));

      const sevenOpenApiPaths = <String>[
        '/v1/health:',
        '/v1/pairing/rooms:',
        '/v1/sessions/refresh:',
        '/v1/spaces/{spaceId}/ops:',
        '/v1/spaces/{spaceId}/ws:',
        '/v1/spaces/{spaceId}/blobs/presign:',
        '/v1/spaces/{spaceId}/quota:',
      ];
      for (final pathKey in sevenOpenApiPaths) {
        expect(openapi, contains(pathKey), reason: 'OpenAPI 缺少接口: $pathKey');
      }

      // 校验 CloudApiRoutes 与 OpenAPI 7 接口 100% 对齐
      expect(CloudApiRoutes.healthPath, '/v1/health');
      expect(CloudApiRoutes.pairingRoomsPath, '/v1/pairing/rooms');
      expect(CloudApiRoutes.sessionRefreshPath, '/v1/sessions/refresh');
      expect(CloudApiRoutes.spaceOpsPath('sp_001'), '/v1/spaces/sp_001/ops');
      expect(CloudApiRoutes.spaceWsPath('sp_001'), '/v1/spaces/sp_001/ws');
      expect(
        CloudApiRoutes.spaceBlobsPresignPath('sp_001'),
        '/v1/spaces/sp_001/blobs/presign',
      );
      expect(
        CloudApiRoutes.spaceQuotaPath('sp_001'),
        '/v1/spaces/sp_001/quota',
      );
      expect(
        CloudApiRoutes.spaceUnbindPath('sp_001'),
        '/v1/spaces/sp_001/unbind',
      );
      expect(openapi, contains('/v1/spaces/{spaceId}/unbind:'));
      expect(openapi, contains('SPACE_UNBOUND'));
      expect(openapi, contains('space_unbound'));
      expect(openapi, contains('SpaceUnbindResponse'));

      final workerSrc = File(
        'server_blueprint/cloudflare_worker/src/index.ts',
      ).readAsStringSync();
      expect(workerSrc, contains("'/v1/health'"));
      expect(workerSrc, contains("'/v1/pairing/rooms'"));
      expect(workerSrc, contains("'/v1/sessions/refresh'"));
      expect(workerSrc, contains('blobs/presign'));
      expect(workerSrc, contains('export class CoupleRoomDO'));
      expect(workerSrc, contains('export class PairingRoomDO'));
      expect(workerSrc, contains('E2EE_PLAINTEXT_REJECTED'));
      expect(workerSrc, contains('VAULT_ISOLATION_VIOLATION'));
      expect(workerSrc, contains('TOKEN_REUSE_DETECTED'));
      expect(workerSrc, contains('SPACE_ALREADY_EXISTS'));
      expect(workerSrc, contains("mode === 'create_new_space'"));
      expect(workerSrc, contains("mode === 'authenticated_existing_space'"));
      expect(workerSrc, contains("mode === 'pairing_join'"));
      expect(workerSrc, contains("subroute === 'unbind'"));
      expect(workerSrc, contains('SPACE_UNBOUND'));
      expect(workerSrc, contains('space_unbound'));
      expect(workerSrc, contains('unbound_by_member_id'));
      expect(workerSrc, contains('unbound_at_ms'));
      expect(workerSrc, contains('X-WithYou-Status'));
      expect(workerSrc, contains('RATE_LIMITED'));
      expect(workerSrc, contains('AWS4-HMAC-SHA256'));
      expect(workerSrc, contains("'content-length'"));
      expect(workerSrc, contains("'content-type'"));
      expect(workerSrc, contains("status = 'reserved'"));
      expect(workerSrc, contains('expires_at_ms'));
      expect(workerSrc, contains('spaces/\${spaceId}/blobs/\${sha256}.enc'));
      expect(openapi, contains('SPACE_ALREADY_EXISTS'));
      expect(openapi, contains('content-length;content-type;host'));

      // 校验 CloudSyncTransport 源码绝不引用 spaceKeyMaterial 或非标准流密码 sealBlob/openBlob
      final cloudSrc = File(
        'lib/services/sync/cloud_sync_transport.dart',
      ).readAsStringSync();
      expect(cloudSrc, isNot(contains('spaceKeyMaterial')));
      expect(cloudSrc, isNot(contains('SyncCryptoHelper.sealBlob')));
      expect(cloudSrc, isNot(contains('SyncCryptoHelper.openBlob')));

      final readme = File('server_blueprint/README.md').readAsStringSync();
      expect(readme, contains('npm run deploy'));
      expect(readme, contains('TOKEN_SIGNING_SECRET'));
      expect(readme, contains('费用核算表'));
      expect(readme, contains('出口流量费'));
      expect(readme, contains('零知识'));
    });

    test('所有 V11 传输适配器与测试源码严禁引入非允许的 Material 包', () {
      const dartFiles = <String>[
        'lib/services/sync/lan_realtime_transport.dart',
        'lib/services/sync/webdav_sync_transport.dart',
        'lib/services/sync/cloud_sync_transport.dart',
        'test/v11_transports_and_blueprint_test.dart',
      ];
      final forbiddenMaterialImport = RegExp(
        r'''import\s+['"]package:flutter/material\.dart['"]''',
      );
      for (final rel in dartFiles) {
        final content = File(rel).readAsStringSync();
        expect(
          forbiddenMaterialImport.hasMatch(content),
          isFalse,
          reason: '检测到禁止的 Material 引入: $rel',
        );
      }
    });
  });

  group('LanRealtimeTransport 局域网毫秒直连与 CAS 省流测试', () {
    const channel = MethodChannel('test/lan_couple_sync_channel');
    late List<MethodCall> methodCalls;
    late Map<String, Uint8List> nativeBlobStore;

    setUp(() {
      methodCalls = <MethodCall>[];
      nativeBlobStore = <String, Uint8List>{};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            methodCalls.add(call);
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'encryptEnvelope':
                final opsJson = args['opsJson'] as String;
                final spaceId = args['spaceId'] as String;
                final keyVersion = (args['keyVersion'] as num?)?.toInt() ?? 1;
                final senderMemberId = args['senderMemberId'] as String? ?? '';
                final senderDeviceId = args['senderDeviceId'] as String? ?? '';
                final aad =
                    '$spaceId|$keyVersion|$senderMemberId|$senderDeviceId';
                final fakeCipher = base64UrlEncode(
                  utf8.encode(opsJson).reversed.toList(growable: false),
                );
                return <String, Object?>{
                  'algorithm': 'AES-256-GCM',
                  'spaceId': spaceId,
                  'senderMemberId': senderMemberId,
                  'senderDeviceId': senderDeviceId,
                  'keyVersion': keyVersion,
                  'nonceB64': 'AAAAAAAAAAAAAAAA',
                  'ciphertextB64': fakeCipher,
                  'authTagB64': 'BBBBBBBBBBBBBBBBBBBBBB==',
                  'aadB64': base64UrlEncode(utf8.encode(aad)),
                };
              case 'decryptEnvelope':
                final spaceId = args['spaceId'] as String;
                final envMap = Map<String, Object?>.from(
                  args['envelope'] as Map,
                );
                // 严格模拟原生 #28 AAD 重建校验：任何元字段缺失或被篡改必须验签失败
                final envSpaceId = envMap['spaceId'] as String? ?? '';
                final keyVersion = (envMap['keyVersion'] as num?)?.toInt() ?? 1;
                final senderMemberId =
                    envMap['senderMemberId'] as String? ?? '';
                final senderDeviceId =
                    envMap['senderDeviceId'] as String? ?? '';
                final aadB64 = envMap['aadB64'] as String? ?? '';
                final expectedAadB64 = base64UrlEncode(
                  utf8.encode(
                    '$spaceId|$keyVersion|$senderMemberId|$senderDeviceId',
                  ),
                );
                if (envSpaceId != spaceId ||
                    senderMemberId.isEmpty ||
                    senderDeviceId.isEmpty ||
                    aadB64 != expectedAadB64) {
                  throw PlatformException(
                    code: 'DECRYPT_AUTH_FAILED',
                    message: 'GCM AAD metadata binding mismatch',
                  );
                }
                final ctB64 = envMap['ciphertextB64'] as String;
                final reversed = base64Url.decode(base64Url.normalize(ctB64));
                return utf8.decode(reversed.reversed.toList(growable: false));
              case 'startLanDiscoveryAndServer':
                return <String, Object?>{
                  'ok': true,
                  'host': '192.168.1.25',
                  'port': 41234,
                };
              case 'connectLanPeer':
                return <String, Object?>{
                  'ok': true,
                  'peerId': 'dev_partner_pad',
                  'bytesSent': 180,
                  'bytesReceived': 140,
                };
              case 'sendLanFrame':
                final frameKind = args['frameKind'] as String?;
                if (frameKind == 'envelopes') {
                  final bytes = args['payloadBytes'] as Uint8List;
                  return <String, Object?>{
                    'ok': true,
                    'cursor': '000000000007',
                    'acceptedCount': args['envelopeCount'] ?? 1,
                    'bytesSent': bytes.length,
                    'bytesReceived': 24,
                  };
                }
                if (frameKind == 'blob_put') {
                  final hash = args['blobHash'] as String;
                  final bytes = args['payloadBytes'] as Uint8List;
                  final existed = nativeBlobStore.containsKey(hash);
                  nativeBlobStore[hash] = Uint8List.fromList(bytes);
                  return <String, Object?>{
                    'ok': true,
                    'alreadyExists': existed,
                    'bytesSent': existed ? 0 : bytes.length,
                  };
                }
                if (frameKind == 'blob_get') {
                  final hash = args['blobHash'] as String;
                  final data = nativeBlobStore[hash];
                  if (data == null) {
                    return <String, Object?>{
                      'ok': false,
                      'errorCode': 'not_found',
                    };
                  }
                  return <String, Object?>{
                    'ok': true,
                    'encryptedBytes': data,
                  };
                }
                if (frameKind == 'co_view') {
                  final bytes = args['payloadBytes'] as Uint8List;
                  return <String, Object?>{
                    'ok': true,
                    'bytesSent': bytes.length,
                  };
                }
                return <String, Object?>{'ok': false};
              case 'listDiscoveredPeers':
                return <String, Object?>{
                  'running': true,
                  'discoveredPeers': <Map<String, Object?>>[
                    <String, Object?>{
                      'deviceId': 'dev_partner_pad',
                      'memberId': 'member_b',
                      'deviceName': 'Ta 的平板',
                      'host': '192.168.1.88',
                      'port': 41235,
                    },
                    // 恶意公网 IP 必须被过滤
                    <String, Object?>{
                      'deviceId': 'evil_public',
                      'memberId': 'attacker',
                      'host': '8.8.8.8',
                      'port': 41236,
                    },
                  ],
                };
              case 'buildPairingQrPayload':
                return <String, Object?>{
                  'qrJson': '{"v":1,"host":"192.168.1.25","port":41234}',
                };
              case 'stopLanService':
                return <String, Object?>{'ok': true};
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('私网 IP 白名单校验严防 SSRF 与公网扫描', () {
      expect(LanAddressGuard.isAllowedLanAddress('192.168.1.25'), isTrue);
      expect(LanAddressGuard.isAllowedLanAddress('10.20.30.40'), isTrue);
      expect(LanAddressGuard.isAllowedLanAddress('172.16.0.1'), isTrue);
      expect(LanAddressGuard.isAllowedLanAddress('172.31.255.254'), isTrue);
      expect(LanAddressGuard.isAllowedLanAddress('169.254.10.5'), isTrue);
      expect(LanAddressGuard.isAllowedLanAddress('fe80::1%wlan0'), isTrue);
      expect(LanAddressGuard.isAllowedLanAddress('fd12:3456:789a::1'), isTrue);

      expect(LanAddressGuard.isAllowedLanAddress('8.8.8.8'), isFalse);
      expect(LanAddressGuard.isAllowedLanAddress('127.0.0.1'), isFalse);
      expect(LanAddressGuard.isAllowedLanAddress('0.0.0.0'), isFalse);
      expect(LanAddressGuard.isAllowedLanAddress('169.254.169.254'), isFalse);
      expect(LanAddressGuard.isAllowedLanAddress('172.32.0.1'), isFalse);
      expect(LanAddressGuard.isAllowedLanAddress('::1'), isFalse);
      expect(LanAddressGuard.isAllowedLanAddress('::ffff:192.168.1.1'), isFalse);
      expect(LanAddressGuard.isAllowedLanAddress('example.com'), isFalse);

      // 多轮转义与 JSON \u0076ault 暗室逃逸拦截
      expect(LanAddressGuard.containsVaultOrTraversal(r'\u0076ault/a.jpg'), isTrue);
      expect(LanAddressGuard.containsVaultOrTraversal(r'secret\/vault\/1'), isTrue);
      expect(LanAddressGuard.containsVaultOrTraversal('%252e%252e/etc'), isTrue);
      expect(LanAddressGuard.containsVaultOrTraversal('decoy_vault_01'), isTrue);
    });

    test('default persisted identities reach the native LAN listener', () async {
      final store = CoupleSpaceStore();
      addTearDown(store.dispose);
      final transport = LanRealtimeTransport(channel: channel);
      addTearDown(transport.dispose);

      expect(store.myMemberId, endsWith('='));
      expect(store.myDeviceId, endsWith('='));
      expect(
        await transport.connect(
          SyncTransportConfig(
            spaceId: 'space_0001',
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
          ),
        ),
        isTrue,
      );
      expect(
        methodCalls.map((call) => call.method),
        contains('startLanDiscoveryAndServer'),
      );
      expect(LanAddressGuard.isSafeIdentifier(store.myDeviceId), isFalse);
    });

    test('未连接时物理 0 次通道调用，非法公网 host 或 vault 空间立即拦截', () async {
      final transport = LanRealtimeTransport(channel: channel);
      addTearDown(transport.dispose);

      expect(transport.connectionState, SyncTransportConnectionState.disconnected);
      expect((await transport.pushEnvelopes(<SyncEnvelopeV1>[])).accepted, isFalse);
      expect((await transport.pullEnvelopes()).isOk, isFalse);
      expect(await transport.checkHealth(), isFalse);
      expect(methodCalls, isEmpty);

      // 非法公网 IP 拒绝且 0 次调用通道
      final publicOk = await transport.connect(
        const SyncTransportConfig(
          spaceId: 'space_0001',
          memberId: 'member_a',
          deviceId: 'dev_phone_a',
          lanHost: '8.8.8.8',
          lanPort: 41234,
        ),
      );
      expect(publicOk, isFalse);
      expect(methodCalls, isEmpty);

      // Vault 空间 ID 拒绝且 0 次调用通道
      final vaultOk = await transport.connect(
        const SyncTransportConfig(
          spaceId: 'vault_secret_space',
          memberId: 'member_a',
          deviceId: 'dev_phone_a',
        ),
      );
      expect(vaultOk, isFalse);
      expect(methodCalls, isEmpty);
    });

    test('局域网推送、事件接收、同屏、CAS 去重与 3 档省流全链路', () async {
      final transport = LanRealtimeTransport(channel: channel);
      addTearDown(transport.dispose);

      final traffic = <SyncTransportTrafficEvent>[];
      final inboundEnvs = <SyncEnvelopeV1>[];
      final inboundCoViews = <CoViewState>[];
      final discoveredLists = <List<SyncPeerPresence>>[];
      transport.trafficEvents.listen(traffic.add);
      transport.inboundEnvelopes.listen(inboundEnvs.add);
      transport.inboundCoViewSignals.listen(inboundCoViews.add);
      transport.discoveredPeers.listen(discoveredLists.add);

      final ok = await transport.connect(
        const SyncTransportConfig(
          spaceId: 'space_lan_01',
          memberId: 'member_a',
          deviceId: 'dev_phone_a',
          lanHost: '192.168.1.88',
          lanPort: 41235,
          bandwidthPolicy: SyncBandwidthPolicy.fastSaver,
          onWifi: true,
        ),
      );
      expect(ok, isTrue);
      expect(transport.connectionState, SyncTransportConnectionState.connected);
      expect(transport.boundHost, '192.168.1.25');
      expect(transport.connectedPeerId, 'dev_partner_pad');

      // 推送密文信封
      final env = _makeSealedEnvelope(
        envelopeId: 'env_lan_0001',
        spaceId: 'space_lan_01',
        memberId: 'member_a',
        deviceId: 'dev_phone_a',
      );
      final pushRes = await transport.pushEnvelopes(<SyncEnvelopeV1>[env]);
      expect(pushRes.accepted, isTrue);
      expect(pushRes.newCursor, '000000000007');
      expect(pushRes.bytesSent, greaterThan(0));

      // 拦截含 vault 路径的伪造信封
      final vaultEnv = SyncEnvelopeV1(
        envelopeId: 'vault_leak_001',
        spaceId: 'space_lan_01',
        senderMemberId: 'member_a',
        senderDeviceId: 'dev_phone_a',
        keyVersion: 1,
        sentAtMs: 1765010000000,
        nonceB64: env.nonceB64,
        ciphertextB64: env.ciphertextB64,
      );
      final blocked = await transport.pushEnvelopes(<SyncEnvelopeV1>[vaultEnv]);
      expect(blocked.accepted, isFalse);
      expect(blocked.errorCode, 'vault_or_invalid_envelope');

      // 模拟原生事件通道送达伴侣密文信封与同屏信令
      final partnerEnv = _makeSealedEnvelope(
        envelopeId: 'env_lan_partner_01',
        spaceId: 'space_lan_01',
        memberId: 'member_b',
        deviceId: 'dev_partner_pad',
        cursor: '000000000009',
      );
      transport.handleNativeEvent(<String, Object?>{
        'type': 'lan_envelope',
        'envelope': partnerEnv.toJson(),
      });
      final pullRes = await transport.pullEnvelopes();
      expect(pullRes.envelopes.length, 1);
      expect(pullRes.envelopes.first.envelopeId, 'env_lan_partner_01');

      // 同屏信令收发：强制 AES-256-GCM 密文封包（线上传输零明文、拒绝 vault、丢弃明文入站）
      final safeCoView = const CoViewState(
        sessionId: 'cv_001',
        activeAlbumId: 'album_shared_1',
        activePhotoId: 'photo_01',
        leaderMemberId: 'member_a',
        leaderDeviceId: 'dev_phone_a',
        updatedAtMs: 1765010001000,
        normalizedFocusX: 0.42,
        normalizedFocusY: 0.68,
      );
      expect(await transport.sendCoViewSignal(safeCoView), isTrue);
      final coViewCall = methodCalls.lastWhere(
        (c) =>
            c.method == 'sendLanFrame' &&
            (c.arguments as Map)['frameKind'] == 'co_view',
      );
      final coViewWireBytes =
          (coViewCall.arguments as Map)['payloadBytes'] as Uint8List;
      final coViewWireText = utf8.decode(coViewWireBytes);
      expect(coViewWireText, isNot(contains('album_shared_1')));
      expect(coViewWireText, isNot(contains('photo_01')));
      expect(coViewWireText, isNot(contains('cv_001')));
      final coViewWireJson = jsonDecode(coViewWireText) as Map<String, dynamic>;
      expect(coViewWireJson['encryptedSignal'], isA<Map<String, dynamic>>());

      expect(
        await transport.sendCoViewSignal(
          safeCoView.copyWith(activeAlbumId: 'vault/hidden_01'),
        ),
        isFalse,
      );
      // 仅接受加密同屏入站帧，明文入站帧与被篡改 senderMemberId 的 AAD 失配帧均必须直接丢弃
      transport.handleNativeEvent(<String, Object?>{
        'type': 'lan_co_view',
        'signal': safeCoView.toJson(),
      });
      final tamperedSignal = Map<String, Object?>.from(
        coViewWireJson['encryptedSignal'] as Map,
      )..['senderMemberId'] = 'attacker_spoof';
      transport.handleNativeEvent(<String, Object?>{
        'type': 'lan_co_view',
        'encryptedSignal': tamperedSignal,
      });
      transport.handleNativeEvent(<String, Object?>{
        'type': 'lan_co_view',
        'encryptedSignal': coViewWireJson['encryptedSignal'],
      });
      await Future<void>.delayed(Duration.zero);

      // 无 AES-256-GCM 加密器时绝不降级明文外发
      final noCipherTransport = LanRealtimeTransport(
        channel: channel,
        coViewEncryptor: ({
          required String spaceId,
          required String memberId,
          required String deviceId,
          required String signalId,
          required String plaintextJson,
          required int sentAtMs,
        }) async => null,
      );
      addTearDown(noCipherTransport.dispose);
      expect(
        await noCipherTransport.connect(
          const SyncTransportConfig(
            spaceId: 'space_lan_01',
            memberId: 'member_a',
            deviceId: 'dev_phone_a',
          ),
        ),
        isTrue,
      );
      final callsBeforeNoCipher = methodCalls.length;
      expect(await noCipherTransport.sendCoViewSignal(safeCoView), isFalse);
      expect(methodCalls.length, callsBeforeNoCipher);

      // fastSaver 省流策略：缩略图直传，原图跳过；同哈希二次上传 0 字节 CAS 秒传
      final blobBytes = _makeEncryptedBlob('lan-thumb-1', length: 256);
      final blobHash = SyncCryptoHelper.digestHex('lan-thumb-1');
      final thumbFirst = await transport.uploadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: blobBytes,
      );
      expect(thumbFirst.ok, isTrue);
      expect(thumbFirst.skippedByPolicy, isFalse);
      expect(thumbFirst.bytesTransferred, blobBytes.length);

      final thumbDedup = await transport.uploadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: blobBytes,
      );
      expect(thumbDedup.ok, isTrue);
      expect(thumbDedup.bytesTransferred, 0);

      final origSkipped = await transport.uploadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.original,
        encryptedBytes: blobBytes,
      );
      expect(origSkipped.ok, isTrue);
      expect(origSkipped.skippedByPolicy, isTrue);

      final downloaded = await transport.downloadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.thumbnail,
      );
      expect(downloaded.ok, isTrue);
      expect(downloaded.encryptedBytes, equals(blobBytes));

      // 健康检查过滤公网设备，仅保留合法局域网设备
      expect(await transport.checkHealth(), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(inboundEnvs.length, 1);
      expect(inboundCoViews.length, 1);
      expect(discoveredLists.last.length, 1);
      expect(discoveredLists.last.first.deviceId, 'dev_partner_pad');
      expect(traffic, isNotEmpty);

      final qr = await transport.buildPairingQrPayload(
        ephemeralPubKeyBase64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
        pairingToken: 'tok_123456',
      );
      expect(qr, contains('192.168.1.25'));

      await transport.disconnect();
      expect(
        methodCalls.any((c) => c.method == 'stopLanService'),
        isTrue,
      );
    });

    test('metadataOnly 与 wifiFullMirror 策略严格生效', () async {
      final transport = LanRealtimeTransport(channel: channel);
      addTearDown(transport.dispose);

      final blobBytes = _makeEncryptedBlob('policy-blob', length: 128);
      final blobHash = SyncCryptoHelper.digestHex('policy-blob');

      await transport.connect(
        const SyncTransportConfig(
          spaceId: 'space_pol_01',
          memberId: 'member_a',
          deviceId: 'dev_a',
          bandwidthPolicy: SyncBandwidthPolicy.metadataOnly,
          onWifi: true,
        ),
      );
      final metaThumb = await transport.uploadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: blobBytes,
      );
      expect(metaThumb.skippedByPolicy, isTrue);

      await transport.connect(
        const SyncTransportConfig(
          spaceId: 'space_pol_01',
          memberId: 'member_a',
          deviceId: 'dev_a',
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: false,
        ),
      );
      final cellularOrig = await transport.uploadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.original,
        encryptedBytes: blobBytes,
      );
      expect(cellularOrig.skippedByPolicy, isTrue);

      await transport.connect(
        const SyncTransportConfig(
          spaceId: 'space_pol_01',
          memberId: 'member_a',
          deviceId: 'dev_a',
          bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
          onWifi: true,
        ),
      );
      final wifiOrig = await transport.uploadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.original,
        encryptedBytes: blobBytes,
      );
      expect(wifiOrig.ok, isTrue);
      expect(wifiOrig.skippedByPolicy, isFalse);
      expect(wifiOrig.bytesTransferred, blobBytes.length);
    });
  });

  group('WebDavSyncTransport 无锁密文同步与 HTTPS/SSRF 红线测试', () {
    const channel = MethodChannel('test/webdav_couple_sync_channel');
    late List<MethodCall> methodCalls;
    late Map<String, Uint8List> remoteStorage;
    late List<Map<String, Object?>> remoteOpEntries;

    setUp(() {
      methodCalls = <MethodCall>[];
      remoteStorage = <String, Uint8List>{};
      remoteOpEntries = <Map<String, Object?>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            methodCalls.add(call);
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'saveWebDavConfig':
                return <String, Object?>{'ok': true};
              case 'testWebDavConnection':
                return <String, Object?>{
                  'ok': true,
                  'bytesSent': 128,
                  'bytesReceived': 256,
                };
              case 'webDavPutEncrypted':
                final relPath = args['relativePath'] as String;
                final bytes = args['encryptedBytes'] as Uint8List;
                remoteStorage[relPath] = Uint8List.fromList(bytes);
                if (args['kind'] == 'op_log') {
                  remoteOpEntries.add(<String, Object?>{
                    'memberId': args['memberId'],
                    'cursor': args['cursor'],
                    'name': '${args['cursor']}.enc',
                  });
                }
                return <String, Object?>{
                  'ok': true,
                  'bytesSent': bytes.length,
                  'bytesReceived': 64,
                };
              case 'webDavListOps':
                return <String, Object?>{
                  'ok': true,
                  'entries': remoteOpEntries,
                  'bytesSent': 120,
                  'bytesReceived': 300,
                };
              case 'webDavGetEncrypted':
                final relPath = args['relativePath'] as String;
                final data = remoteStorage[relPath];
                if (data == null) {
                  return <String, Object?>{
                    'ok': false,
                    'errorCode': 'not_found',
                  };
                }
                return <String, Object?>{
                  'ok': true,
                  'encryptedBytes': data,
                  'bytesSent': 64,
                  'bytesReceived': data.length,
                };
              case 'webDavDelete':
                remoteStorage.remove(args['relativePath']);
                return <String, Object?>{'ok': true};
              case 'clearWebDavConfig':
                return <String, Object?>{'ok': true};
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('HTTPS 强制校验、SSRF 拦截、无锁路径构建与凭据脱敏', () {
      expect(
        WebDavPathSpec.validateHttpsEndpoint('https://dav.jianguoyun.com/dav/'),
        isNotNull,
      );
      expect(
        WebDavPathSpec.validateHttpsEndpoint('http://dav.jianguoyun.com/dav/'),
        isNull,
      );
      expect(
        WebDavPathSpec.validateHttpsEndpoint(
          'https://alice:topsecret@dav.jianguoyun.com/dav/',
        ),
        isNull,
      );
      expect(
        WebDavPathSpec.validateHttpsEndpoint('https://localhost/dav/'),
        isNull,
      );
      expect(
        WebDavPathSpec.validateHttpsEndpoint('https://127.0.0.1/dav/'),
        isNull,
      );
      expect(
        WebDavPathSpec.validateHttpsEndpoint('https://169.254.169.254/latest'),
        isNull,
      );
      expect(
        WebDavPathSpec.validateHttpsEndpoint('https://192.168.1.50/dav/'),
        isNull,
      );
      expect(
        WebDavPathSpec.validateHttpsEndpoint(
          'https://192.168.1.50/dav/',
          allowPrivateLanHttps: true,
        ),
        isNotNull,
      );

      // IPv6 严格 16 字节二进制解析与位掩码反 SSRF 回归（全面封堵字符串绕过）
      const blockedIpv6Urls = <String>[
        'https://[::1]/dav/',
        'https://[0:0:0:0:0:0:0:1]/dav/',
        'https://[0000::1]/dav/',
        'https://[::]/dav/',
        'https://[::ffff:7f00:1]/dav/',
        'https://[::ffff:a9fe:a9fe]/dav/',
        'https://[::7f00:1]/dav/',
        'https://[fe80::1]/dav/',
        'https://[fe90::1]/dav/',
        'https://[fea0::1]/dav/',
        'https://[febf::1]/dav/',
        'https://[fec0::1]/dav/',
        'https://[ff02::1]/dav/',
        'https://[64:ff9b::7f00:1]/dav/',
        'https://[fd12:3456::1]/dav/',
      ];
      for (final badIpv6 in blockedIpv6Urls) {
        expect(
          WebDavPathSpec.validateHttpsEndpoint(badIpv6),
          isNull,
          reason: '必须阻断危险 IPv6 SSRF 目标: $badIpv6',
        );
        expect(
          CloudEndpointValidator.validateBaseUrl(badIpv6),
          isNull,
          reason: '云端也必须阻断危险 IPv6 SSRF 目标: $badIpv6',
        );
      }
      // 合法公网 IPv6 单播允许，ULA 仅在显式允许私网 HTTPS NAS 时放行
      expect(
        WebDavPathSpec.validateHttpsEndpoint('https://[2606:4700:4700::1111]/dav/'),
        isNotNull,
      );
      expect(
        WebDavPathSpec.validateHttpsEndpoint(
          'https://[fd12:3456::1]/dav/',
          allowPrivateLanHttps: true,
        ),
        isNotNull,
      );

      final sha = SyncCryptoHelper.digestHex('blob-1');
      expect(
        WebDavPathSpec.buildOpLogRelativePath('member_a', '00001_dev_a'),
        'ops/member_a/00001_dev_a.enc',
      );
      expect(
        WebDavPathSpec.buildBlobRelativePath(sha),
        'blobs/$sha.enc',
      );
      expect(
        () => WebDavPathSpec.buildOpLogRelativePath('../vault', '0001'),
        throwsFormatException,
      );
      expect(
        () => WebDavPathSpec.buildOpLogRelativePath('member_a', '..%2fetc'),
        throwsFormatException,
      );
      expect(
        () => WebDavPathSpec.buildBlobRelativePath('not-a-sha256'),
        throwsFormatException,
      );

      final redacted = WebDavPathSpec.redactSecrets(
        'Authorization: Basic dXNlcjpwYXNz password=mySuperSecret123 https://u:p@host/',
        password: 'mySuperSecret123',
      );
      expect(redacted, isNot(contains('dXNlcjpwYXNz')));
      expect(redacted, isNot(contains('mySuperSecret123')));
      expect(redacted, isNot(contains('u:p@')));
    });

    test('未配置 WebDAV 地址时优雅处于 unconfigured 且物理 0 外联', () async {
      final transport = WebDavSyncTransport(channel: channel);
      addTearDown(transport.dispose);

      expect(transport.isConfigured, isFalse);
      expect(
        transport.connectionState,
        SyncTransportConnectionState.unconfigured,
      );

      final connected = await transport.connect(
        const SyncTransportConfig(
          spaceId: 'space_dav_01',
          memberId: 'member_a',
          deviceId: 'dev_a',
        ),
      );
      expect(connected, isFalse);
      expect(
        transport.connectionState,
        SyncTransportConnectionState.unconfigured,
      );
      expect((await transport.pushEnvelopes(<SyncEnvelopeV1>[])).errorCode, 'unconfigured');
      expect((await transport.pullEnvelopes()).errorCode, 'unconfigured');
      expect(await transport.checkHealth(), isFalse);
      expect(methodCalls, isEmpty);
    });

    test('无锁密文 OpLog 推拉、增量游标推进与 Blob 上传下载闭环', () async {
      var fakeClock = 1765020000000;
      final transport = WebDavSyncTransport(
        channel: channel,
        nowMsProvider: () => fakeClock += 1000,
      );
      addTearDown(transport.dispose);

      final ok = await transport.connect(
        const SyncTransportConfig(
          spaceId: 'space_dav_01',
          memberId: 'member_a',
          deviceId: 'dev_phone_a',
          webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
          webdavUsername: 'alice@example.com',
          webdavRootPath: 'WithYouSync',
          extra: <String, Object?>{
            'webdavPresetId': 'jianguoyun',
            'webdavPassword': 'app-password-secret',
            'partnerMemberId': 'member_b',
          },
        ),
      );
      expect(ok, isTrue);
      expect(transport.isConfigured, isTrue);
      expect(transport.connectionState, SyncTransportConnectionState.connected);

      // 推送自己的加密信封 -> 落盘 ops/member_a/<cursor>.enc
      final myEnv = _makeSealedEnvelope(
        envelopeId: 'env_dav_a1',
        spaceId: 'space_dav_01',
        memberId: 'member_a',
        deviceId: 'dev_phone_a',
      );
      final pushRes = await transport.pushEnvelopes(<SyncEnvelopeV1>[myEnv]);
      expect(pushRes.accepted, isTrue);
      expect(pushRes.newCursor, isNotNull);
      expect(
        remoteStorage.keys.any(
          (k) => k.startsWith('ops/member_a/') && k.endsWith('.enc'),
        ),
        isTrue,
      );

      // 模拟伴侣写入 ops/member_b/<cursor>.enc（无锁独立目录）
      const partnerCursor = '001765020009000_000001_dev_pad_b';
      final partnerEnv = _makeSealedEnvelope(
        envelopeId: 'env_dav_b1',
        spaceId: 'space_dav_01',
        memberId: 'member_b',
        deviceId: 'dev_pad_b',
        cursor: partnerCursor,
      );
      remoteStorage['ops/member_b/$partnerCursor.enc'] = Uint8List.fromList(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'protocolVersion': 1,
            'spaceId': 'space_dav_01',
            'cursor': partnerCursor,
            'envelopes': <Map<String, dynamic>>[partnerEnv.toJson()],
          }),
        ),
      );
      remoteOpEntries.add(<String, Object?>{
        'memberId': 'member_b',
        'cursor': partnerCursor,
        'name': '$partnerCursor.enc',
      });

      final pull1 = await transport.pullEnvelopes();
      expect(pull1.isOk, isTrue);
      expect(pull1.envelopes.length, 1);
      expect(pull1.envelopes.first.envelopeId, 'env_dav_b1');
      expect(pull1.nextCursor, contains(partnerCursor));

      // 使用新游标再次拉取应返回 0 条增量
      final pull2 = await transport.pullEnvelopes(sinceCursor: pull1.nextCursor);
      expect(pull2.isOk, isTrue);
      expect(pull2.envelopes, isEmpty);

      // 上传与下载密文块（分层路径：blobs/thumb/<sha256>.enc 与 blobs/original/<sha256>.enc 互不覆盖）
      final blobBytes = _makeEncryptedBlob('dav-thumb-01', length: 200);
      final sha = SyncCryptoHelper.digestHex('dav-thumb-01');
      final up = await transport.uploadBlob(
        blobHash: sha,
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: blobBytes,
      );
      expect(up.ok, isTrue);
      expect(remoteStorage.containsKey('blobs/thumb/$sha.enc'), isTrue);

      final down = await transport.downloadBlob(
        blobHash: sha,
        tier: SyncBlobTier.thumbnail,
      );
      expect(down.ok, isTrue);
      expect(down.encryptedBytes, equals(blobBytes));

      // WebDAV 不支持实时同屏信令，优雅返回 false
      expect(
        await transport.sendCoViewSignal(
          const CoViewState(
            sessionId: 'cv_dav',
            activeAlbumId: 'a1',
            activePhotoId: 'p1',
            leaderMemberId: 'member_a',
            leaderDeviceId: 'dev_phone_a',
            updatedAtMs: 1,
          ),
        ),
        isFalse,
      );

      expect(await transport.checkHealth(), isTrue);
      expect(
        await transport.deleteRemoteEncrypted('blobs/thumb/$sha.enc'),
        isTrue,
      );
      expect(await transport.deleteRemoteEncrypted('../vault/x.enc'), isFalse);
      await transport.clearSavedConfig();
      expect(
        transport.connectionState,
        SyncTransportConnectionState.unconfigured,
      );
    });
  });

  group('CloudSyncTransport 零外联红线、7 接口契约与 WebSocket 重连测试', () {
    test('未配置后端 URL 时优雅返回 unconfigured 且绝不误发任何公网请求', () async {
      final httpClient = _FakeCloudHttpClient((_) async {
        fail('未配置云端 URL 时严禁发起任何 HTTP 请求！');
      });
      final wsConnector = _FakeCloudWebSocketConnector();
      final transport = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnector,
      );
      addTearDown(transport.dispose);

      expect(transport.isConfigured, isFalse);
      expect(
        transport.connectionState,
        SyncTransportConnectionState.unconfigured,
      );

      const unconfiguredConfig = SyncTransportConfig(
        spaceId: 'space_cloud_01',
        memberId: 'member_a',
        deviceId: 'dev_phone_a',
        cloudBaseUrl: '',
      );
      expect(await transport.connect(unconfiguredConfig), isFalse);
      expect(
        transport.connectionState,
        SyncTransportConnectionState.unconfigured,
      );
      expect(await transport.checkHealth(), isFalse);
      expect(
        (await transport.createPairingRoom(
          identityPublicKeyB64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
          handshakeCiphertextB64:
              'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB',
          securityEmblemHash: SyncCryptoHelper.digestHex('seal'),
        )).errorCode,
        'unconfigured',
      );
      expect(await transport.refreshSession(), isNull);
      expect(
        (await transport.pushEnvelopes(<SyncEnvelopeV1>[])).errorCode,
        'unconfigured',
      );
      expect((await transport.pullEnvelopes()).errorCode, 'unconfigured');
      expect(
        (await transport.uploadBlob(
          blobHash: SyncCryptoHelper.digestHex('b'),
          tier: SyncBlobTier.thumbnail,
          encryptedBytes: _makeEncryptedBlob('b'),
        )).errorCode,
        'unconfigured',
      );
      expect(
        (await transport.downloadBlob(
          blobHash: SyncCryptoHelper.digestHex('b'),
          tier: SyncBlobTier.thumbnail,
        )).errorCode,
        'unconfigured',
      );
      expect(await transport.fetchQuota(), isNull);
      expect(
        await transport.sendCoViewSignal(
          const CoViewState(
            sessionId: 'cv_unconf',
            activeAlbumId: 'a1',
            activePhotoId: 'p1',
            leaderMemberId: 'member_a',
            leaderDeviceId: 'dev_phone_a',
            updatedAtMs: 1,
          ),
        ),
        isFalse,
      );

      expect(httpClient.calls, isEmpty);
      expect(wsConnector.connectedUris, isEmpty);
    });

    test('拒绝明文 HTTP、环回、云元数据与私网 SSRF 后端地址且 0 外联', () async {
      final httpClient = _FakeCloudHttpClient((_) async {
        fail('非法后端地址不得发起任何 HTTP 请求！');
      });
      final wsConnector = _FakeCloudWebSocketConnector();
      final transport = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnector,
      );
      addTearDown(transport.dispose);

      const badUrls = <String>[
        'http://sync.example.com',
        'https://localhost:8443',
        'https://127.0.0.1',
        'https://169.254.169.254',
        'https://192.168.1.5',
        'https://user:pass@sync.example.com',
      ];
      for (final bad in badUrls) {
        final ok = await transport.connect(
          SyncTransportConfig(
            spaceId: 'space_cloud_01',
            memberId: 'member_a',
            deviceId: 'dev_phone_a',
            cloudBaseUrl: bad,
          ),
        );
        expect(ok, isFalse, reason: '应拒绝非法后端地址: $bad');
      }
      expect(httpClient.calls, isEmpty);
      expect(wsConnector.connectedUris, isEmpty);

      // DNS 解析后目标 IP 二次反 SSRF 校验（拦截环回、私网、云元数据、CGNAT 与双栈映射）
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(
          InternetAddress('1.1.1.1'),
        ),
        isTrue,
      );
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(
          InternetAddress('93.184.216.34'),
        ),
        isTrue,
      );
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(
          InternetAddress('127.0.0.1'),
        ),
        isFalse,
      );
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(
          InternetAddress('169.254.169.254'),
        ),
        isFalse,
      );
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(
          InternetAddress('10.0.0.1'),
        ),
        isFalse,
      );
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(
          InternetAddress('100.64.0.1'),
        ),
        isFalse,
      );
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(InternetAddress('::1')),
        isFalse,
      );
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(
          InternetAddress('fe80::1'),
        ),
        isFalse,
      );
      expect(
        CloudEndpointValidator.isPublicRoutableAddress(
          InternetAddress('fc00::1'),
        ),
        isFalse,
      );
    });

    test('完整跑通 OpenAPI 7 接口、401 自动换签、R2 CAS 预签名与 WebSocket 自动重连', () async {
      const spaceId = 'space_cloud_01';
      const spaceKey = 'v11-cloud-e2ee-master-key';
      var activeAccessToken = 'tok_access_v1';
      var activeRefreshToken = 'tok_refresh_v1_0123456789abcdef0123456789';
      var forceNextOp401 = true;
      var cursorSeq = 0;
      final storedOps = <Map<String, Object?>>[];
      final r2Blobs = <String, Uint8List>{};

      final httpClient = _FakeCloudHttpClient((call) async {
        final path = call.uri.path;
        // 1. GET /v1/health
        if (call.method == 'GET' && path == '/v1/health') {
          return CloudHttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'status': 'ok',
                  'service': 'withyou-couple-sync',
                  'apiVersion': 1,
                  'protocolVersion': 1,
                  'e2eeRequired': true,
                  'zeroKnowledge': true,
                  'r2DirectPresignEnabled': true,
                  'serverTimeMs': 1765030000000,
                }),
              ),
            ),
          );
        }

        // 2. POST /v1/pairing/rooms
        if (call.method == 'POST' && path == '/v1/pairing/rooms') {
          final body =
              jsonDecode(utf8.decode(call.bodyBytes!)) as Map<String, dynamic>;
          if (body['action'] == 'create') {
            return CloudHttpResponse(
              statusCode: 201,
              bodyBytes: Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'roomCode': 'WY7K9M2P',
                    'spaceId': spaceId,
                    'memberId': 'member_a',
                    'deviceId': 'dev_phone_a',
                    'expiresAtMs': 1765030600000,
                    'accessToken': activeAccessToken,
                    'refreshToken': activeRefreshToken,
                    'accessTokenExpiresAtMs': 1765030900000,
                    'refreshTokenExpiresAtMs': 1767622000000,
                  }),
                ),
              ),
            );
          }
          if (body['action'] == 'poll') {
            return CloudHttpResponse(
              statusCode: 200,
              bodyBytes: Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'roomCode': 'WY7K9M2P',
                    'spaceId': spaceId,
                    'status': 'joined',
                    'expiresAtMs': 1765030600000,
                    'guestMemberId': 'member_b',
                    'guestDeviceId': 'dev_pad_b',
                    'guestIdentityPublicKeyB64':
                        'CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=',
                    'guestHandshakeCiphertextB64':
                        'DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD',
                    'pairedAtMs': 1765030050000,
                  }),
                ),
              ),
            );
          }
        }

        // 3. POST /v1/sessions/refresh
        if (call.method == 'POST' && path == '/v1/sessions/refresh') {
          final body =
              jsonDecode(utf8.decode(call.bodyBytes!)) as Map<String, dynamic>;
          expect(body['refreshToken'], activeRefreshToken);
          activeAccessToken = 'tok_access_v2';
          activeRefreshToken = 'tok_refresh_v2_fedcba9876543210fedcba98';
          return CloudHttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'spaceId': spaceId,
                  'memberId': 'member_a',
                  'deviceId': 'dev_phone_a',
                  'accessToken': activeAccessToken,
                  'refreshToken': activeRefreshToken,
                  'accessTokenExpiresAtMs': 1765031800000,
                  'refreshTokenExpiresAtMs': 1767622900000,
                }),
              ),
            ),
          );
        }

        // 4. POST / GET /v1/spaces/:spaceId/ops
        if (path == '/v1/spaces/$spaceId/ops') {
          if (forceNextOp401 &&
              call.headers['Authorization'] == 'Bearer tok_access_v1') {
            forceNextOp401 = false;
            return CloudHttpResponse(
              statusCode: 401,
              bodyBytes: Uint8List.fromList(
                utf8.encode(
                  '{"error":"TOKEN_EXPIRED","message":"Access token expired"}',
                ),
              ),
            );
          }
          expect(call.headers['Authorization'], 'Bearer $activeAccessToken');

          if (call.method == 'POST') {
            final body =
                jsonDecode(utf8.decode(call.bodyBytes!))
                    as Map<String, dynamic>;
            final envs = body['envelopes'] as List<dynamic>;
            final acceptedIds = <String>[];
            for (final e in envs) {
              final envMap = Map<String, Object?>.from(e as Map);
              cursorSeq += 1;
              acceptedIds.add(envMap['opId'] as String);
              storedOps.add(<String, Object?>{
                'serverCursor': cursorSeq,
                'receivedAtMs': 1765030001000,
                'envelope': envMap,
              });
            }
            return CloudHttpResponse(
              statusCode: 200,
              bodyBytes: Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'spaceId': spaceId,
                    'acceptedOpIds': acceptedIds,
                    'duplicateOpIds': const <String>[],
                    'latestCursor': cursorSeq,
                    'serverTimeMs': 1765030001000,
                  }),
                ),
              ),
            );
          }

          if (call.method == 'GET') {
            final since =
                int.tryParse(call.uri.queryParameters['sinceCursor'] ?? '0') ??
                0;
            final filtered = storedOps
                .where((item) => (item['serverCursor'] as int) > since)
                .toList(growable: false);
            return CloudHttpResponse(
              statusCode: 200,
              bodyBytes: Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'spaceId': spaceId,
                    'sinceCursor': since,
                    'nextCursor': filtered.isNotEmpty
                        ? filtered.last['serverCursor']
                        : since,
                    'latestCursor': cursorSeq,
                    'hasMore': false,
                    'items': filtered,
                    'serverTimeMs': 1765030002000,
                  }),
                ),
              ),
            );
          }
        }

        // 6. POST /v1/spaces/:spaceId/blobs/presign + R2 PUT/GET
        if (call.method == 'POST' &&
            path == '/v1/spaces/$spaceId/blobs/presign') {
          final body =
              jsonDecode(utf8.decode(call.bodyBytes!)) as Map<String, dynamic>;
          expect(body['contentType'], 'application/octet-stream');
          final sha = body['sha256'] as String;
          final op = body['operation'] as String;
          final key = 'spaces/$spaceId/blobs/$sha.enc';
          if (op == 'put' && r2Blobs.containsKey(key)) {
            return CloudHttpResponse(
              statusCode: 200,
              bodyBytes: Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'spaceId': spaceId,
                    'sha256': sha,
                    'objectKey': key,
                    'operation': 'put',
                    'alreadyExists': true,
                    'url': null,
                    'method': 'PUT',
                    'requiredHeaders': const <String, String>{},
                    'expiresAtMs': 1765030300000,
                    'mode': 'cas_dedup_hit',
                  }),
                ),
              ),
            );
          }
          return CloudHttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'spaceId': spaceId,
                  'sha256': sha,
                  'objectKey': key,
                  'operation': op,
                  'alreadyExists': op == 'get',
                  'url':
                      'https://acct.r2.cloudflarestorage.com/withyou-encrypted-blobs/$key?X-Amz-Algorithm=AWS4-HMAC-SHA256',
                  'method': op == 'put' ? 'PUT' : 'GET',
                  'requiredHeaders': op == 'put'
                      ? <String, String>{
                          'Content-Type': 'application/octet-stream',
                          'Content-Length': '${body['contentLength']}',
                        }
                      : const <String, String>{},
                  'expiresAtMs': 1765030300000,
                  'mode': 'r2_sigv4',
                }),
              ),
            ),
          );
        }

        if (call.uri.host == 'acct.r2.cloudflarestorage.com') {
          final key = call.uri.path.replaceFirst('/withyou-encrypted-blobs/', '');
          if (call.method == 'PUT') {
            expect(call.headers['Content-Type'], 'application/octet-stream');
            expect(call.headers['Content-Length'], '${call.bodyBytes!.length}');
            r2Blobs[key] = Uint8List.fromList(call.bodyBytes!);
            return CloudHttpResponse(statusCode: 200, bodyBytes: Uint8List(0));
          }
          if (call.method == 'GET') {
            final bytes = r2Blobs[key];
            return CloudHttpResponse(
              statusCode: bytes == null ? 404 : 200,
              bodyBytes: bytes ?? Uint8List(0),
            );
          }
        }

        // 7. GET /v1/spaces/:spaceId/quota
        if (call.method == 'GET' && path == '/v1/spaces/$spaceId/quota') {
          final used = r2Blobs.values.fold<int>(0, (sum, b) => sum + b.length);
          return CloudHttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'spaceId': spaceId,
                  'usedBytes': used,
                  'quotaBytes': 5368709120,
                  'remainingBytes': 5368709120 - used,
                  'blobCount': r2Blobs.length,
                  'latestCursor': cursorSeq,
                  'memberCount': 2,
                  'activeDeviceCount': 3,
                  'onlineWsCount': 2,
                  'maxMembers': 2,
                  'e2eeZeroKnowledge': true,
                  'serverTimeMs': 1765030005000,
                }),
              ),
            ),
          );
        }

        return CloudHttpResponse(
          statusCode: 404,
          bodyBytes: Uint8List.fromList(utf8.encode('{"error":"NOT_FOUND"}')),
        );
      });

      final wsConnector = _FakeCloudWebSocketConnector();
      final transport = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnector,
        coViewEncryptor: ({
          required String spaceId,
          required String memberId,
          required String deviceId,
          required String signalId,
          required String plaintextJson,
          required int sentAtMs,
        }) async {
          final ct = base64UrlEncode(
            utf8.encode(plaintextJson).reversed.toList(growable: false),
          );
          final aad = '$spaceId|1|$memberId|$deviceId';
          return EncryptedCoViewEnvelope(
            keyVersion: 1,
            nonceB64: 'AAAAAAAAAAAAAAAA',
            ciphertextB64: ct,
            authTagB64: 'BBBBBBBBBBBBBBBBBBBBBB==',
            aadB64: base64UrlEncode(utf8.encode(aad)),
            senderMemberId: memberId,
            senderDeviceId: deviceId,
          );
        },
        coViewDecryptor: ({
          required String spaceId,
          required EncryptedCoViewEnvelope envelope,
        }) async {
          if (!envelope.isValidAesGcm) return null;
          final expectedAad = base64UrlEncode(
            utf8.encode(
              '$spaceId|${envelope.keyVersion}|${envelope.senderMemberId}|${envelope.senderDeviceId}',
            ),
          );
          if (envelope.aadB64 != expectedAad) return null;
          final raw = base64Url.decode(
            base64Url.normalize(envelope.ciphertextB64),
          );
          return utf8.decode(raw.reversed.toList(growable: false));
        },
        baseReconnectDelay: const Duration(milliseconds: 20),
        maxReconnectDelay: const Duration(milliseconds: 80),
      );
      addTearDown(transport.dispose);

      final inboundEnvs = <SyncEnvelopeV1>[];
      final inboundCoViews = <CoViewState>[];
      final traffic = <SyncTransportTrafficEvent>[];
      transport.inboundEnvelopes.listen(inboundEnvs.add);
      transport.inboundCoViewSignals.listen(inboundCoViews.add);
      transport.trafficEvents.listen(traffic.add);

      // 1. 连接与健康检查 + 自动建连 WSS（鉴权走 Authorization Header，URL 不含 token，绝不传递 spaceKeyMaterial）
      final connected = await transport.connect(
        SyncTransportConfig(
          spaceId: spaceId,
          memberId: 'member_a',
          deviceId: 'dev_phone_a',
          cloudBaseUrl: 'https://sync.example.com/',
          sessionToken: activeAccessToken,
          bandwidthPolicy: SyncBandwidthPolicy.fastSaver,
          onWifi: true,
          extra: <String, Object?>{'refreshToken': activeRefreshToken},
        ),
      );
      expect(connected, isTrue);
      expect(transport.isWebSocketConnected, isTrue);
      expect(
        wsConnector.connectedUris.single.toString(),
        'wss://sync.example.com/v1/spaces/$spaceId/ws',
      );
      expect(wsConnector.connectedUris.single.hasQuery, isFalse);
      expect(
        wsConnector.connectedHeaders.single['Authorization'],
        'Bearer tok_access_v1',
      );

      // 2. 配对房间创建与轮询
      final created = await transport.createPairingRoom(
        identityPublicKeyB64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
        handshakeCiphertextB64: 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB',
        securityEmblemHash: SyncCryptoHelper.digestHex('seal-emblems'),
      );
      expect(created.ok, isTrue);
      expect(created.roomCode, 'WY7K9M2P');
      final polled = await transport.pollPairingRoom(roomCode: 'WY7K9M2P');
      expect(polled.ok, isTrue);
      expect(polled.status, 'joined');
      expect(polled.peerMemberId, 'member_b');

      // 3 & 4. 推送密文 OpLog（首次 401 -> 自动调 /v1/sessions/refresh 换签 -> 重试成功！）
      final env = _makeSealedEnvelope(
        envelopeId: 'env_cloud_0001',
        spaceId: spaceId,
        memberId: 'member_a',
        deviceId: 'dev_phone_a',
        spaceKey: spaceKey,
      );
      final pushRes = await transport.pushEnvelopes(<SyncEnvelopeV1>[env]);
      expect(pushRes.accepted, isTrue);
      expect(pushRes.newCursor, '1');
      expect(transport.currentAccessToken, 'tok_access_v2');

      final pullRes = await transport.pullEnvelopes(sinceCursor: '0');
      expect(pullRes.isOk, isTrue);
      expect(pullRes.envelopes.length, 1);
      expect(pullRes.envelopes.first.envelopeId, 'env_cloud_0001');
      expect(pullRes.nextCursor, '1');

      // 5. WebSocket 同屏信令严格标准 AES-256-GCM 密文传输（线上传输绝不含明文相册/照片 ID）与对端解密
      const coView = CoViewState(
        sessionId: 'cv_secret_session',
        activeAlbumId: 'album_private_beach',
        activePhotoId: 'photo_sunset_99',
        leaderMemberId: 'member_a',
        leaderDeviceId: 'dev_phone_a',
        updatedAtMs: 1765030003000,
        normalizedFocusX: 0.33,
        normalizedFocusY: 0.77,
      );
      expect(await transport.sendCoViewSignal(coView), isTrue);
      final sentFrameRaw = wsConnector.connections.first.sentFrames.single;
      expect(sentFrameRaw, isNot(contains('album_private_beach')));
      expect(sentFrameRaw, isNot(contains('photo_sunset_99')));
      final sentFrame = jsonDecode(sentFrameRaw) as Map<String, dynamic>;
      expect(sentFrame['type'], 'co_view_signal');
      expect(sentFrame['nonceB64'], isA<String>());
      expect(sentFrame['ciphertextB64'], isA<String>());
      expect(sentFrame['authTagB64'], isA<String>());

      // 模拟服务端把该加密同屏帧广播回另一台设备（保留原 sender 绑定 AAD），验证能经 AES-256-GCM 验签解密还原
      // 同时注入一条篡改 senderMemberId 的伪造帧，验证 AAD 失配被静默丢弃
      wsConnector.connections.first.injectServerFrame(<String, Object?>{
        'type': 'co_view_signal',
        'signalId': sentFrame['signalId'],
        'senderMemberId': 'attacker_spoof',
        'senderDeviceId': sentFrame['senderDeviceId'],
        'keyVersion': sentFrame['keyVersion'],
        'nonceB64': sentFrame['nonceB64'],
        'ciphertextB64': sentFrame['ciphertextB64'],
        'authTagB64': sentFrame['authTagB64'],
        'aadB64': sentFrame['aadB64'],
      });
      wsConnector.connections.first.injectServerFrame(<String, Object?>{
        'type': 'co_view_signal',
        'signalId': sentFrame['signalId'],
        'senderMemberId': sentFrame['senderMemberId'],
        'senderDeviceId': sentFrame['senderDeviceId'],
        'keyVersion': sentFrame['keyVersion'],
        'nonceB64': sentFrame['nonceB64'],
        'ciphertextB64': sentFrame['ciphertextB64'],
        'authTagB64': sentFrame['authTagB64'],
        'aadB64': sentFrame['aadB64'],
      });
      // 模拟服务端广播密文 OpLog
      wsConnector.connections.first.injectServerFrame(<String, Object?>{
        'type': 'op_broadcast',
        'items': <Map<String, Object?>>[
          <String, Object?>{
            'serverCursor': 2,
            'receivedAtMs': 1765030004000,
            'envelope': <String, Object?>{
              'protocolVersion': 1,
              'opId': 'env_ws_broadcast_02',
              'hlc': '001765030004000:000001:dev_pad_b',
              'senderMemberId': 'member_b',
              'senderDeviceId': 'dev_pad_b',
              'keyVersion': 1,
              'nonceB64': env.nonceB64,
              'ciphertextB64': env.ciphertextB64,
              'authTagB64': env.authTagB64,
            },
          },
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(inboundCoViews.length, 1);
      expect(inboundCoViews.first.activePhotoId, 'photo_sunset_99');
      expect(inboundEnvs.length, 1);
      expect(inboundEnvs.first.envelopeId, 'env_ws_broadcast_02');

      // 模拟 WebSocket 意外断开 -> 自动指数退避重连
      await wsConnector.connections.first.simulateUnexpectedDrop();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(wsConnector.connections.length, greaterThanOrEqualTo(2));
      expect(transport.isWebSocketConnected, isTrue);

      // 6. R2 预签名密文块上传、CAS 去重命中与下载（密文块真实 SHA-256 校验）
      final blobBytes = _makeEncryptedBlob('cloud-r2-thumb', length: 300);
      final blobHash = SyncCryptoHelper.sha256BytesHex(blobBytes);
      final up1 = await transport.uploadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: blobBytes,
      );
      expect(up1.ok, isTrue);
      expect(up1.bytesTransferred, blobBytes.length);

      // 另一台设备上传相同 sha256 密文块 -> 触发服务端 R2 CAS 去重命中，0 字节免 PUT
      final peerTransport = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnector,
        enableRealtimeWebSocket: false,
      );
      addTearDown(peerTransport.dispose);
      expect(
        await peerTransport.connect(
          SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_b',
            deviceId: 'dev_pad_b',
            cloudBaseUrl: 'https://sync.example.com',
            sessionToken: activeAccessToken,
          ),
        ),
        isTrue,
      );
      final putCallsBefore = httpClient.calls
          .where((c) => c.method == 'PUT')
          .length;
      final casHit = await peerTransport.uploadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: blobBytes,
      );
      expect(casHit.ok, isTrue);
      expect(casHit.bytesTransferred, 0);
      expect(
        httpClient.calls.where((c) => c.method == 'PUT').length,
        putCallsBefore,
      );

      final down = await transport.downloadBlob(
        blobHash: blobHash,
        tier: SyncBlobTier.thumbnail,
      );
      expect(down.ok, isTrue);
      expect(down.encryptedBytes, equals(blobBytes));

      // 拒绝过短疑似明文/畸形密文（< 28B）
      final tooShort = await transport.uploadBlob(
        blobHash: SyncCryptoHelper.digestHex('short'),
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: Uint8List(10),
      );
      expect(tooShort.ok, isFalse);
      expect(tooShort.errorCode, 'e2ee_ciphertext_too_short');

      // 7. 空间配额查询
      final quota = await transport.fetchQuota();
      expect(quota, isNotNull);
      expect(quota!.spaceId, spaceId);
      expect(quota.usedBytes, blobBytes.length);
      expect(quota.maxMembers, 2);
      expect(quota.e2eeZeroKnowledge, isTrue);

      expect(traffic, isNotEmpty);
      await transport.disconnect();
      expect(transport.isWebSocketConnected, isFalse);

      // 无 AES-256-GCM 加密通道/回调时坚决拒绝降级发送明文同屏帧
      final noCipherWs = _FakeCloudWebSocketConnector();
      final noCipherCloud = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: noCipherWs,
        cryptoChannel: const MethodChannel('test/missing_crypto_plugin_channel'),
      );
      addTearDown(noCipherCloud.dispose);
      expect(
        await noCipherCloud.connect(
          SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_a',
            deviceId: 'dev_phone_a',
            cloudBaseUrl: 'https://sync.example.com',
            sessionToken: activeAccessToken,
          ),
        ),
        isTrue,
      );
      expect(await noCipherCloud.sendCoViewSignal(coView), isFalse);
      expect(noCipherWs.connections.single.sentFrames, isEmpty);
    });
  });

  group('V11.0 双端单方面解绑通知与 410 SPACE_UNBOUND 墓碑闭环', () {
    test('LAN：标准 32-hex SHA-256 哈希对齐、connectLanPeer 410 墓碑、lan_space_unbound 事件与防跨空间误拆', () async {
      const lanCh = MethodChannel('test/lan_unbind_tombstone_channel');
      final recorded = <MethodCall>[];
      var return410OnConnectPeer = true;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(lanCh, (MethodCall call) async {
            recorded.add(call);
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'startLanDiscoveryAndServer':
                return <String, Object?>{
                  'ok': true,
                  'host': '192.168.1.25',
                  'port': 41234,
                };
              case 'connectLanPeer':
                if (return410OnConnectPeer) {
                  return <String, Object?>{
                    'ok': false,
                    'spaceUnbound': true,
                    'statusCode': 410,
                    'errorCode': 'SPACE_UNBOUND',
                    'host': args['host'],
                    'port': args['port'],
                    'spaceIdHash': args['spaceIdHash'],
                    'detectedAtMs': 1765040001000,
                  };
                }
                return <String, Object?>{
                  'ok': true,
                  'spaceUnbound': false,
                  'statusCode': 101,
                  'peerId': 'dev_partner_pad',
                };
              case 'markSpaceUnboundTombstone':
                return <String, Object?>{'ok': true};
              case 'stopLanService':
                return <String, Object?>{'ok': true};
              default:
                return null;
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(lanCh, null);
      });

      const spaceId = 'space_lan_unbind_01';
      final expectedHash = SyncCryptoHelper.lanSpaceIdHash(spaceId);
      expect(expectedHash.length, 32);

      final transport = LanRealtimeTransport(channel: lanCh);
      addTearDown(transport.dispose);
      final signals = <RemoteUnbindSignal>[];
      transport.remoteUnbindSignals.listen(signals.add);

      // 1. 重连已解绑伴侣 -> connectLanPeer 返 410 SPACE_UNBOUND -> 立刻推送 RemoteUnbindSignal
      final ok = await transport.connect(
        const SyncTransportConfig(
          spaceId: spaceId,
          memberId: 'member_b',
          deviceId: 'dev_pad_b',
          lanHost: '192.168.1.88',
          lanPort: 41235,
        ),
      );
      expect(ok, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(signals.length, 1);
      expect(signals.single.spaceId, spaceId);
      expect(signals.single.viaOfflineTombstone, isTrue);
      expect(signals.single.statusCode, RemoteUnbindSignal.httpStatusGone);
      expect(signals.single.sourceTransport, SyncTransportKind.lan);

      final connectCall = recorded.firstWhere((c) => c.method == 'connectLanPeer');
      expect((connectCall.arguments as Map)['spaceIdHash'], expectedHash);

      // 2. 事件通道派发 lan_space_unbound（跨空间错误哈希静默忽略；匹配哈希正常触发）
      return410OnConnectPeer = false;
      expect(
        await transport.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_b',
            deviceId: 'dev_pad_b',
            lanHost: '192.168.1.88',
            lanPort: 41235,
          ),
        ),
        isTrue,
      );
      transport.handleNativeEvent(<String, Object?>{
        'type': 'lan_space_unbound',
        'spaceUnbound': true,
        'statusCode': 410,
        'errorCode': 'SPACE_UNBOUND',
        'spaceIdHash': SyncCryptoHelper.lanSpaceIdHash('other_space_999'),
        'detectedAtMs': 1765040002000,
      });
      transport.handleNativeEvent(<String, Object?>{
        'type': 'lan_space_unbound',
        'spaceUnbound': true,
        'statusCode': 410,
        'errorCode': 'SPACE_UNBOUND',
        'spaceIdHash': expectedHash,
        'detectedAtMs': 1765040003000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(signals.length, 2);
      expect(signals.last.unboundAtMs, 1765040003000);

      // 3. 上行 notifySpaceUnbound 必须同时传 spaceId 与标准 32-hex 哈希墓碑（供原生派生 unbindKey 签发 X-WithYou-Unbind-Proof）
      final marked = await transport.notifySpaceUnbound(
        spaceId: spaceId,
        initiatorMemberId: 'member_a',
        unboundAtMs: 1765040005000,
      );
      expect(marked, isTrue);
      final markCall = recorded.lastWhere(
        (c) => c.method == 'markSpaceUnboundTombstone',
      );
      final markArgs = markCall.arguments as Map;
      expect(markArgs['spaceIdHash'], expectedHash);
      expect(markArgs['spaceId'], spaceId);

      // 4. 负向红队：原生上报 UNVERIFIED_SPACE_UNBOUND / spaceUnbound=false 绝不触发解绑或断连 DoS
      final beforeCount = signals.length;
      transport.handleNativeEvent(<String, Object?>{
        'type': 'lan_space_unbound',
        'spaceUnbound': false,
        'unverifiedSpaceUnbound': true,
        'statusCode': 410,
        'errorCode': 'UNVERIFIED_SPACE_UNBOUND',
        'spaceIdHash': expectedHash,
        'detectedAtMs': 1765040006000,
      });
      await Future<void>.delayed(Duration.zero);
      expect(signals.length, beforeCount);
    });

    test('WebDAV：加密 spaceUnbind 信封无锁落盘 ops/<member>/<cursor>.enc 并被离线伴侣拉回解密', () async {
      const davCh = MethodChannel('test/webdav_unbind_roundtrip_channel');
      final storage = <String, Uint8List>{};
      final entries = <Map<String, Object?>>[];
      var return410OnList = false;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(davCh, (MethodCall call) async {
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'saveWebDavConfig':
              case 'testWebDavConnection':
                return <String, Object?>{'ok': true};
              case 'webDavPutEncrypted':
                final relPath = args['relativePath'] as String;
                final bytes = args['encryptedBytes'] as Uint8List;
                storage[relPath] = Uint8List.fromList(bytes);
                entries.add(<String, Object?>{
                  'memberId': args['memberId'],
                  'cursor': args['cursor'],
                  'name': '${args['cursor']}.enc',
                });
                return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
              case 'webDavListOps':
                if (return410OnList) {
                  return <String, Object?>{
                    'ok': false,
                    'spaceUnbound': true,
                    'statusCode': 410,
                    'errorCode': 'SPACE_UNBOUND',
                    'unboundByMemberId': 'member_a',
                    'unboundAtMs': 1765041009000,
                  };
                }
                return <String, Object?>{'ok': true, 'entries': entries};
              case 'webDavGetEncrypted':
                final data = storage[args['relativePath'] as String];
                return <String, Object?>{
                  'ok': data != null,
                  'encryptedBytes': data,
                };
              default:
                return null;
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(davCh, null);
      });

      const spaceId = 'space_dav_unbind_01';
      const spaceKey = 'v11-dav-unbind-key-material';

      // A 端写入加密 spaceUnbind 信封
      final transportA = WebDavSyncTransport(channel: davCh);
      addTearDown(transportA.dispose);
      expect(
        await transportA.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_a',
            deviceId: 'dev_phone_a',
            webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
          ),
        ),
        isTrue,
      );
      final unbindOp = SyncOp(
        opId: 'op_space_unbind_001',
        spaceId: spaceId,
        authorMemberId: 'member_a',
        deviceId: 'dev_phone_a',
        hlc: const HlcTimestamp(
          physicalMs: 1765041000000,
          logicalCounter: 1,
          deviceId: 'dev_phone_a',
        ),
        type: SyncOpType.spaceUnbind,
        entityId: spaceId,
        payload: const <String, Object?>{
          'initiatorDisplayName': '阿林',
          'keepCompleteLocalCopy': true,
        },
      );
      final sealedUnbind = SyncCryptoHelper.sealOps(
        envelopeId: 'env_dav_unbind_001',
        spaceId: spaceId,
        senderMemberId: 'member_a',
        senderDeviceId: 'dev_phone_a',
        keyVersion: 1,
        spaceKeyMaterial: spaceKey,
        ops: <SyncOp>[unbindOp],
        sentAtMs: 1765041000000,
      );
      final pushRes = await transportA.pushEnvelopes(<SyncEnvelopeV1>[
        sealedUnbind,
      ]);
      expect(pushRes.accepted, isTrue);
      expect(
        storage.keys.single,
        startsWith('ops/member_a/'),
      );

      // B 端离线重连拉回并还原 spaceUnbind
      final transportB = WebDavSyncTransport(channel: davCh);
      addTearDown(transportB.dispose);
      final signalsB = <RemoteUnbindSignal>[];
      transportB.remoteUnbindSignals.listen(signalsB.add);
      expect(
        await transportB.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_b',
            deviceId: 'dev_pad_b',
            webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
            extra: <String, Object?>{'partnerMemberId': 'member_a'},
          ),
        ),
        isTrue,
      );
      final pullRes = await transportB.pullEnvelopes();
      expect(pullRes.isOk, isTrue);
      expect(pullRes.envelopes.length, 1);
      final decryptedOps = SyncCryptoHelper.openOps(
        envelope: pullRes.envelopes.single,
        spaceKeyMaterial: spaceKey,
      );
      expect(decryptedOps.single.type, SyncOpType.spaceUnbind);
      expect(decryptedOps.single.payload['keepCompleteLocalCopy'], isTrue);

      // 若 WebDAV 通道返回 410 SPACE_UNBOUND，同样发出 RemoteUnbindSignal
      return410OnList = true;
      final goneRes = await transportB.pullEnvelopes();
      expect(goneRes.errorCode, RemoteUnbindSignal.errorCodeSpaceUnbound);
      await Future<void>.delayed(Duration.zero);
      expect(signalsB.length, 1);
      expect(signalsB.single.sourceTransport, SyncTransportKind.webdav);
      expect(signalsB.single.statusCode, 410);
    });

    test('Cloud：上行 POST /unbind、WS space_unbound 实时广播、HTTP 410 SPACE_UNBOUND 与未配置 0 外联', () async {
      const spaceId = 'space_cloud_unbind_01';
      var isUnboundOnServer = false;
      const unboundAtMs = 1765042000000;

      final httpClient = _FakeCloudHttpClient((call) async {
        final path = call.uri.path;
        if (call.method == 'GET' && path == '/v1/health') {
          return CloudHttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                '{"status":"ok","e2eeRequired":true,"zeroKnowledge":true,"apiVersion":1,"protocolVersion":1}',
              ),
            ),
          );
        }
        if (call.method == 'GET' &&
            path == '/v1/spaces/$spaceId/quota' &&
            !isUnboundOnServer) {
          return CloudHttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'spaceId': spaceId,
                  'usedBytes': 0,
                  'quotaBytes': 1073741824,
                  'remainingBytes': 1073741824,
                  'blobCount': 0,
                  'latestCursor': 0,
                }),
              ),
            ),
          );
        }
        if (call.method == 'POST' && path == '/v1/spaces/$spaceId/unbind') {
          isUnboundOnServer = true;
          return CloudHttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'spaceId': spaceId,
                  'unbound': true,
                  'unboundByMemberId': 'member_a',
                  'unboundByDeviceId': 'dev_phone_a',
                  'unboundAtMs': unboundAtMs,
                  'serverTimeMs': unboundAtMs,
                }),
              ),
            ),
          );
        }
        if (isUnboundOnServer && path.startsWith('/v1/spaces/$spaceId/')) {
          return CloudHttpResponse(
            statusCode: 410,
            headers: const <String, String>{
              'x-withyou-status': 'SPACE_UNBOUND',
            },
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'error': 'SPACE_UNBOUND',
                  'message': 'Couple space has been unbound.',
                  'spaceId': spaceId,
                  'unboundByMemberId': 'member_a',
                  'unboundAtMs': unboundAtMs,
                }),
              ),
            ),
          );
        }
        return CloudHttpResponse(
          statusCode: 404,
          bodyBytes: Uint8List.fromList(utf8.encode('{"error":"NOT_FOUND"}')),
        );
      });

      // 0. 未配置后端 URL 时调用 notifySpaceUnbound 必须 0 外联
      final unconfiguredCloud = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _FakeCloudWebSocketConnector(),
      );
      addTearDown(unconfiguredCloud.dispose);
      expect(
        await unconfiguredCloud.notifySpaceUnbound(
          spaceId: spaceId,
          initiatorMemberId: 'member_a',
          unboundAtMs: unboundAtMs,
        ),
        isFalse,
      );
      expect(httpClient.calls, isEmpty);

      // 1. A 发起上行 POST /v1/spaces/{spaceId}/unbind
      final wsConnectorA = _FakeCloudWebSocketConnector();
      final transportA = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnectorA,
      );
      addTearDown(transportA.dispose);
      expect(
        await transportA.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_a',
            deviceId: 'dev_phone_a',
            cloudBaseUrl: 'https://sync.example.com',
            sessionToken: 'tok_a',
          ),
        ),
        isTrue,
      );
      expect(
        await transportA.notifySpaceUnbound(
          spaceId: spaceId,
          initiatorMemberId: 'member_a',
          unboundAtMs: unboundAtMs,
          reason: 'user_graceful_unbind',
        ),
        isTrue,
      );
      expect(
        httpClient.calls.any(
          (c) => c.method == 'POST' && c.uri.path == '/v1/spaces/$spaceId/unbind',
        ),
        isTrue,
      );

      // 2. B 在线收到 WS space_unbound 实时广播 -> 立即发出 viaOfflineTombstone=false 信号且不再重连
      // 先以未解绑态建立 B 的实时长连接，随后再由服务端标记解绑并广播 space_unbound
      isUnboundOnServer = false;
      final wsConnectorB = _FakeCloudWebSocketConnector();
      final transportB = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConnectorB,
        baseReconnectDelay: const Duration(milliseconds: 15),
      );
      addTearDown(transportB.dispose);
      final signalsB = <RemoteUnbindSignal>[];
      transportB.remoteUnbindSignals.listen(signalsB.add);
      expect(
        await transportB.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_b',
            deviceId: 'dev_pad_b',
            cloudBaseUrl: 'https://sync.example.com',
            sessionToken: 'tok_b',
          ),
        ),
        isTrue,
      );
      isUnboundOnServer = true;
      wsConnectorB.connections.single.injectServerFrame(<String, Object?>{
        'type': 'space_unbound',
        'spaceId': spaceId,
        'unboundByMemberId': 'member_a',
        'unboundByDeviceId': 'dev_phone_a',
        'unboundAtMs': unboundAtMs,
        'serverTimeMs': unboundAtMs,
      });
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(signalsB.length, 1);
      expect(signalsB.single.viaOfflineTombstone, isFalse);
      expect(signalsB.single.initiatorMemberId, 'member_a');
      expect(signalsB.single.unboundAtMs, unboundAtMs);
      expect(wsConnectorB.connections.length, 1); // 已停止无意义重连

      // 3. B 离线重连遇 HTTP 410 SPACE_UNBOUND -> connect() 严校验返回 false、推送离线墓碑信号且 readiness=spaceUnbound
      final transportOfflineB = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _FakeCloudWebSocketConnector(),
        enableRealtimeWebSocket: false,
      );
      addTearDown(transportOfflineB.dispose);
      final offlineSignals = <RemoteUnbindSignal>[];
      transportOfflineB.remoteUnbindSignals.listen(offlineSignals.add);
      expect(
        await transportOfflineB.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_b',
            deviceId: 'dev_pad_b',
            cloudBaseUrl: 'https://sync.example.com',
            sessionToken: 'tok_b',
          ),
        ),
        isFalse,
      );
      expect(transportOfflineB.readinessState, CloudReadinessState.spaceUnbound);
      await Future<void>.delayed(Duration.zero);
      expect(offlineSignals.length, 1);
      expect(offlineSignals.single.viaOfflineTombstone, isTrue);
      expect(offlineSignals.single.statusCode, 410);
      expect(offlineSignals.single.initiatorMemberId, 'member_a');
      expect(offlineSignals.single.unboundAtMs, unboundAtMs);
      expect(offlineSignals.single.verifiedCryptographically, isFalse);

      // 3b. 若 B 在解绑前已建连，随后 A 解绑，B 拉取 /ops 遇 HTTP 410 同样返回 errorCode=SPACE_UNBOUND 并推离线墓碑
      isUnboundOnServer = false;
      final transportPullGoneB = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _FakeCloudWebSocketConnector(),
        enableRealtimeWebSocket: false,
      );
      addTearDown(transportPullGoneB.dispose);
      final pullGoneSignals = <RemoteUnbindSignal>[];
      transportPullGoneB.remoteUnbindSignals.listen(pullGoneSignals.add);
      expect(
        await transportPullGoneB.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_b',
            deviceId: 'dev_pad_b',
            cloudBaseUrl: 'https://sync.example.com',
            sessionToken: 'tok_b',
          ),
        ),
        isTrue,
      );
      isUnboundOnServer = true;
      final pullGone = await transportPullGoneB.pullEnvelopes(sinceCursor: '0');
      expect(pullGone.errorCode, RemoteUnbindSignal.errorCodeSpaceUnbound);
      await Future<void>.delayed(Duration.zero);
      expect(pullGoneSignals.length, 1);
      expect(pullGoneSignals.single.viaOfflineTombstone, isTrue);
      expect(pullGoneSignals.single.statusCode, 410);
    });
  });

  group('V11.2 传输层安全红队回归（禁盲信410布尔 / WebDAV密文墓碑 / 同屏sentAtMs / 跨通道游标隔离 / LAN pair_ack Fail-Closed）', () {
    test('Cloud：彻底禁止盲信远端 JSON verifiedCryptographically 布尔，仅本地真验签 unbindProof 放行且 GET /ops 宽限期不短路', () async {
      const spaceId = 'space_cloud_proof_rt01';
      const spaceKey = 'v11-2-cloud-proof-master-key-material';
      const unboundAtMs = 1765090001000;
      final validProof = SyncCryptoHelper.computeCloudUnbindProof(
        spaceKeyMaterial: spaceKey,
        spaceId: spaceId,
        unboundByMemberId: 'member_a',
        unboundAtMs: unboundAtMs,
      );
      var mode = 'forged_bool_410';

      CloudHttpResponse jsonResp(int statusCode, Map<String, Object?> body) =>
          CloudHttpResponse(
            statusCode: statusCode,
            bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
          );

      final httpClient = _FakeCloudHttpClient((call) async {
        final path = call.uri.path;
        if (call.method == 'GET' && path == '/v1/health') {
          return jsonResp(200, <String, Object?>{
            'status': 'ok',
            'e2eeRequired': true,
            'zeroKnowledge': true,
            'apiVersion': 1,
            'protocolVersion': 1,
          });
        }
        if (call.method == 'GET' && path == '/v1/spaces/$spaceId/quota') {
          return jsonResp(200, <String, Object?>{
            'spaceId': spaceId,
            'usedBytes': 0,
            'quotaBytes': 1073741824,
            'remainingBytes': 1073741824,
            'blobCount': 0,
            'latestCursor': 9,
          });
        }
        if (call.method == 'GET' && path == '/v1/spaces/$spaceId/ops') {
          if (mode == 'forged_bool_410') {
            // 恶意中继伪造 verifiedCryptographically=true 但无有效 unbindProof
            return jsonResp(410, <String, Object?>{
              'error': 'SPACE_UNBOUND',
              'spaceId': spaceId,
              'unboundByMemberId': 'member_a',
              'unboundAtMs': unboundAtMs,
              'verifiedCryptographically': true,
              'unbindProofVerified': true,
              'unbindProof':
                  '000000000000000000000000000000000000000000000000000000000000dead',
            });
          }
          if (mode == 'valid_proof_410') {
            return jsonResp(410, <String, Object?>{
              'error': 'SPACE_UNBOUND',
              'spaceId': spaceId,
              'unboundByMemberId': 'member_a',
              'unboundAtMs': unboundAtMs,
              'unbindProof': validProof,
            });
          }
          // 宽限期 200 返回加密 spaceUnbind OpLog，绝不提前短路吞掉
          final env = _makeSealedEnvelope(
            envelopeId: 'env_cloud_final_unbind_01',
            spaceId: spaceId,
            memberId: 'member_a',
            deviceId: 'dev_phone_a',
            spaceKey: spaceKey,
            sentAtMs: unboundAtMs,
            cursor: '9',
          );
          return jsonResp(200, <String, Object?>{
            'ok': true,
            'spaceUnbound': true,
            'unboundByMemberId': 'member_a',
            'unboundAtMs': unboundAtMs,
            'unbindProof': validProof,
            'nextCursor': '9',
            'hasMore': false,
            'items': <Object?>[
              <String, Object?>{
                'serverCursor': '9',
                'envelope': <String, Object?>{
                  'opId': env.envelopeId,
                  'spaceId': env.spaceId,
                  'senderMemberId': env.senderMemberId,
                  'senderDeviceId': env.senderDeviceId,
                  'keyVersion': env.keyVersion,
                  'sentAtMs': env.sentAtMs,
                  'nonceB64': env.nonceB64,
                  'ciphertextB64': env.ciphertextB64,
                  'authTagB64': env.authTagB64,
                  'aadB64': env.aadB64,
                  'opCount': env.opCount,
                  'contentDigest': env.contentDigest,
                },
              },
            ],
          });
        }
        return jsonResp(404, const <String, Object?>{});
      });

      Future<bool> verifier({
        required String spaceId,
        required String unboundByMemberId,
        required int unboundAtMs,
        required String unbindProof,
      }) async {
        return SyncCryptoHelper.verifyCloudUnbindProof(
          spaceKeyMaterial: spaceKey,
          spaceId: spaceId,
          unboundByMemberId: unboundByMemberId,
          unboundAtMs: unboundAtMs,
          actualProof: unbindProof,
        );
      }

      // 1) 恶意伪造 JSON 布尔 + 错误 unbindProof：HTTP 410 与 WS space_unbound 均必须判为 verifiedCryptographically == false
      final wsConn1 = _FakeCloudWebSocketConnector();
      final t1 = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConn1,
        unbindProofVerifier: verifier,
      );
      addTearDown(t1.dispose);
      final signals1 = <RemoteUnbindSignal>[];
      t1.remoteUnbindSignals.listen(signals1.add);
      expect(
        await t1.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_b',
            deviceId: 'dev_pad_b',
            cloudBaseUrl: 'https://sync.example.com',
            sessionToken: 'tok_b',
          ),
        ),
        isTrue,
      );
      wsConn1.connections.single.injectServerFrame(<String, Object?>{
        'type': 'space_unbound',
        'spaceId': spaceId,
        'unboundByMemberId': 'member_a',
        'unboundAtMs': unboundAtMs,
        'verifiedCryptographically': true,
        'unbindProofVerified': true,
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(signals1.length, 1);
      expect(signals1.single.verifiedCryptographically, isFalse);

      // HTTP 410 伪造布尔同样被驳回为 false
      final tHttpForged = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _FakeCloudWebSocketConnector(),
        enableRealtimeWebSocket: false,
        unbindProofVerifier: verifier,
      );
      addTearDown(tHttpForged.dispose);
      final httpForgedSignals = <RemoteUnbindSignal>[];
      tHttpForged.remoteUnbindSignals.listen(httpForgedSignals.add);
      await tHttpForged.connect(
        const SyncTransportConfig(
          spaceId: spaceId,
          memberId: 'member_b',
          deviceId: 'dev_pad_b',
          cloudBaseUrl: 'https://sync.example.com',
          sessionToken: 'tok_b',
        ),
      );
      await tHttpForged.pullEnvelopes(sinceCursor: '0');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(httpForgedSignals.length, 1);
      expect(httpForgedSignals.single.verifiedCryptographically, isFalse);

      // 2) 真 unbindProof 经本地验签通过 -> verifiedCryptographically == true
      mode = 'valid_proof_410';
      final tValid = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _FakeCloudWebSocketConnector(),
        enableRealtimeWebSocket: false,
        unbindProofVerifier: verifier,
      );
      addTearDown(tValid.dispose);
      final validSignals = <RemoteUnbindSignal>[];
      tValid.remoteUnbindSignals.listen(validSignals.add);
      await tValid.connect(
        const SyncTransportConfig(
          spaceId: spaceId,
          memberId: 'member_b',
          deviceId: 'dev_pad_b',
          cloudBaseUrl: 'https://sync.example.com',
          sessionToken: 'tok_b',
        ),
      );
      await tValid.pullEnvelopes(sinceCursor: '0');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(validSignals.length, 1);
      expect(validSignals.single.verifiedCryptographically, isTrue);

      // 3) 宽限期 GET /ops 返回 200 + spaceUnbound=true + 最终加密信封 -> 完整交付信封不短路
      mode = 'grace_200_ops';
      final tGrace = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: _FakeCloudWebSocketConnector(),
        enableRealtimeWebSocket: false,
        unbindProofVerifier: verifier,
      );
      addTearDown(tGrace.dispose);
      await tGrace.connect(
        const SyncTransportConfig(
          spaceId: spaceId,
          memberId: 'member_b',
          deviceId: 'dev_pad_b',
          cloudBaseUrl: 'https://sync.example.com',
          sessionToken: 'tok_b',
        ),
      );
      final gracePull = await tGrace.pullEnvelopes(sinceCursor: '0');
      expect(gracePull.isOk, isTrue);
      expect(gracePull.envelopes.length, 1);
      expect(gracePull.envelopes.single.envelopeId, 'env_cloud_final_unbind_01');
    });

    test('WebDAV：unbind_tombstone.enc 强制 AEAD 加密零明文 PII、遇墓碑不短路加密 OpLog、且拦截第三方成员目录', () async {
      const davCh = MethodChannel('test/webdav_v112_aead_tombstone_ch');
      final storage = <String, Uint8List>{};
      final entries = <Map<String, Object?>>[];
      var mockMemberDirs = <String>['member_a', 'member_b'];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(davCh, (MethodCall call) async {
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'saveWebDavConfig':
              case 'testWebDavConnection':
                return <String, Object?>{'ok': true};
              case 'webDavPutEncrypted':
                final relPath = args['relativePath'] as String;
                final bytes = args['encryptedBytes'] as Uint8List;
                storage[relPath] = Uint8List.fromList(bytes);
                final isTombstone = relPath.endsWith(
                  WebDavPathSpec.unbindTombstoneFileName,
                );
                entries.add(<String, Object?>{
                  'memberId': args['memberId'],
                  'cursor': args['cursor'],
                  'name': isTombstone
                      ? WebDavPathSpec.unbindTombstoneFileName
                      : '${args['cursor']}.enc',
                  'relativePath': relPath,
                });
                return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
              case 'webDavListOps':
                return <String, Object?>{
                  'ok': true,
                  'entries': List<Map<String, Object?>>.from(entries),
                  'memberDirectories': mockMemberDirs,
                };
              case 'webDavGetEncrypted':
                final relPath = args['relativePath'] as String;
                final data = storage[relPath];
                return <String, Object?>{
                  'ok': data != null,
                  'encryptedBytes': data,
                };
              default:
                return null;
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(davCh, null);
      });

      const spaceId = 'space_dav_v112_aead_01';
      const spaceKey = 'v11-2-webdav-aead-tombstone-key';

      final transportA = WebDavSyncTransport(channel: davCh);
      addTearDown(transportA.dispose);
      expect(
        await transportA.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_a',
            deviceId: 'dev_phone_a',
            webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
            extra: <String, Object?>{'spaceKeyMaterial': spaceKey},
          ),
        ),
        isTrue,
      );

      // 1) 先推一条加密 OpLog，再写入加密解绑墓碑（含敏感昵称与解绑理由）
      final env = _makeSealedEnvelope(
        envelopeId: 'env_dav_before_tombstone',
        spaceId: spaceId,
        memberId: 'member_a',
        deviceId: 'dev_phone_a',
        spaceKey: spaceKey,
        sentAtMs: 1765091000000,
      );
      expect((await transportA.pushEnvelopes(<SyncEnvelopeV1>[env])).accepted, isTrue);
      final putTomb = await transportA.notifySpaceUnbound(
        spaceId: spaceId,
        initiatorMemberId: 'member_a',
        initiatorDisplayName: '绝密伴侣昵称_SECRET_PII',
        unboundAtMs: 1765091005000,
        reason: '私密解绑原因_SECRET_REASON',
      );
      expect(putTomb, isTrue);

      final tombstoneBytes = storage[WebDavPathSpec.unbindTombstoneFileName]!;
      final rawLatin = latin1.decode(tombstoneBytes, allowInvalid: true);
      expect(rawLatin, isNot(contains('SECRET_PII')));
      expect(rawLatin, isNot(contains('SECRET_REASON')));
      expect(rawLatin, isNot(contains('SPACE_UNBOUND')));
      expect(rawLatin, isNot(contains('member_a')));

      // 2) B 端首次拉取：遇墓碑绝不短路同批加密 OpLog，完整返回 envelopes 且 hasMore == true
      final transportB = WebDavSyncTransport(channel: davCh);
      addTearDown(transportB.dispose);
      final signalsB = <RemoteUnbindSignal>[];
      transportB.remoteUnbindSignals.listen(signalsB.add);
      expect(
        await transportB.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'member_b',
            deviceId: 'dev_pad_b',
            webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
            extra: <String, Object?>{
              'partnerMemberId': 'member_a',
              'spaceKeyMaterial': spaceKey,
            },
          ),
        ),
        isTrue,
      );
      final pull1 = await transportB.pullEnvelopes();
      expect(pull1.isOk, isTrue);
      expect(pull1.envelopes.length, 1);
      expect(pull1.envelopes.single.envelopeId, 'env_dav_before_tombstone');
      expect(pull1.hasMore, isTrue);
      expect(signalsB, isEmpty);

      // 3) 第二轮拉取无剩余常规 OpLog -> 下载并解密验签 unbind_tombstone.enc -> verifiedCryptographically == true
      final pull2 = await transportB.pullEnvelopes(sinceCursor: pull1.nextCursor);
      expect(pull2.errorCode, RemoteUnbindSignal.errorCodeSpaceUnbound);
      await Future<void>.delayed(Duration.zero);
      expect(signalsB.length, 1);
      expect(signalsB.single.verifiedCryptographically, isTrue);
      expect(signalsB.single.initiatorMemberId, 'member_a');

      // 4) 第三方成员目录审计：memberDirectories 出现未知第 3 成员立即拦截
      mockMemberDirs = <String>['member_a', 'member_b', 'intruder_member_c'];
      final transportC = WebDavSyncTransport(channel: davCh);
      addTearDown(transportC.dispose);
      await transportC.connect(
        const SyncTransportConfig(
          spaceId: spaceId,
          memberId: 'member_b',
          deviceId: 'dev_pad_b',
          webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
          extra: <String, Object?>{'partnerMemberId': 'member_a'},
        ),
      );
      final thirdRes = await transportC.pullEnvelopes();
      expect(thirdRes.isOk, isFalse);
      expect(thirdRes.errorCode, 'THIRD_PARTY_MEMBER_DETECTED');
    });

    test('Cloud 同屏 sentAtMs 与 Worker ALLOWED_WS_CO_VIEW_KEYS 100% 对齐，且下行兼容 serverTimeMs', () async {
      final workerSrc = File(
        'server_blueprint${Platform.pathSeparator}cloudflare_worker${Platform.pathSeparator}src${Platform.pathSeparator}index.ts',
      ).readAsStringSync();
      final allowStart = workerSrc.indexOf('const ALLOWED_WS_CO_VIEW_KEYS');
      expect(allowStart, greaterThan(-1));
      final allowBlock = workerSrc.substring(allowStart, allowStart + 500);
      expect(allowBlock, contains("'sentAtMs'"));

      final wsConn = _FakeCloudWebSocketConnector();
      final httpClient = _FakeCloudHttpClient((call) async {
        if (call.method == 'GET' && call.uri.path == '/v1/health') {
          return CloudHttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                '{"status":"ok","e2eeRequired":true,"zeroKnowledge":true,"apiVersion":1,"protocolVersion":1}',
              ),
            ),
          );
        }
        return CloudHttpResponse(
          statusCode: 200,
          bodyBytes: Uint8List.fromList(utf8.encode('{}')),
        );
      });

      final transport = CloudSyncTransport(
        httpClient: httpClient,
        webSocketConnector: wsConn,
        coViewEncryptor: ({
          required String spaceId,
          required String memberId,
          required String deviceId,
          required String signalId,
          required String plaintextJson,
          required int sentAtMs,
        }) async {
          return EncryptedCoViewEnvelope(
            senderMemberId: memberId,
            senderDeviceId: deviceId,
            keyVersion: 1,
            nonceB64: base64Encode(List<int>.filled(12, 7)),
            ciphertextB64: base64Encode(utf8.encode(plaintextJson)),
            authTagB64: base64Encode(List<int>.filled(16, 9)),
          );
        },
        coViewDecryptor: ({
          required String spaceId,
          required EncryptedCoViewEnvelope envelope,
        }) async {
          return utf8.decode(base64Decode(envelope.ciphertextB64));
        },
        nowMsProvider: () => 1765092000000,
      );
      addTearDown(transport.dispose);

      final received = <CoViewState>[];
      transport.inboundCoViewSignals.listen(received.add);
      await transport.connect(
        const SyncTransportConfig(
          spaceId: 'space_coview_01',
          memberId: 'member_a',
          deviceId: 'dev_a',
          cloudBaseUrl: 'https://sync.example.com',
          sessionToken: 'tok_a',
        ),
      );
      final sent = await transport.sendCoViewSignal(
        const CoViewState(
          sessionId: 'cv_align_01',
          activeAlbumId: 'alb_1',
          activePhotoId: 'p_1',
          leaderMemberId: 'member_a',
          leaderDeviceId: 'dev_a',
          updatedAtMs: 1765092000000,
        ),
      );
      expect(sent, isTrue);
      final outbound = jsonDecode(wsConn.connections.single.sentFrames.single)
          as Map<String, dynamic>;
      expect(outbound['sentAtMs'], 1765092000000);

      // 下行仅含 serverTimeMs（不含 sentAtMs）也能通过时间窗校验并成功解密发射
      final incomingPlain = jsonEncode(
        const CoViewState(
          sessionId: 'cv_align_02',
          activeAlbumId: 'alb_1',
          activePhotoId: 'p_2',
          leaderMemberId: 'member_b',
          leaderDeviceId: 'dev_b',
          updatedAtMs: 1765092000000,
        ).toJson(),
      );
      wsConn.connections.single.injectServerFrame(<String, Object?>{
        'type': 'co_view_signal',
        'signalId': 'sig_srv_time_only',
        'serverTimeMs': 1765092000000,
        'spaceId': 'space_coview_01',
        'senderMemberId': 'member_b',
        'senderDeviceId': 'dev_b',
        'keyVersion': 1,
        'nonceB64': base64Encode(List<int>.filled(12, 8)),
        'ciphertextB64': base64Encode(utf8.encode(incomingPlain)),
        'authTagB64': base64Encode(List<int>.filled(16, 6)),
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(received.length, 1);
      expect(received.single.activePhotoId, 'p_2');
    });

    test('跨通道游标隔离：Cloud 整型游标 "12" 切换至 WebDAV 绝不导致 001... OpLog 永久漏拉', () async {
      const davCh = MethodChannel('test/webdav_cursor_isolation_ch');
      const spaceId = 'space_cursor_iso_01';
      const spaceKey = 'v11-2-cursor-isolation-key';
      const davCursor = '001765093000000_0001_dev_b_abcd';
      final env = _makeSealedEnvelope(
        envelopeId: 'env_dav_cursor_iso',
        spaceId: spaceId,
        memberId: 'member_b',
        deviceId: 'dev_b',
        spaceKey: spaceKey,
        sentAtMs: 1765093000000,
      );
      final encodedEnv = Uint8List.fromList(utf8.encode(jsonEncode(env.toJson())));

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(davCh, (MethodCall call) async {
            switch (call.method) {
              case 'saveWebDavConfig':
              case 'testWebDavConnection':
                return <String, Object?>{'ok': true};
              case 'webDavListOps':
                return <String, Object?>{
                  'ok': true,
                  'entries': <Map<String, Object?>>[
                    <String, Object?>{
                      'memberId': 'member_b',
                      'cursor': davCursor,
                      'name': '$davCursor.enc',
                      'relativePath': 'ops/member_b/$davCursor.enc',
                    },
                  ],
                };
              case 'webDavGetEncrypted':
                return <String, Object?>{
                  'ok': true,
                  'encryptedBytes': encodedEnv,
                };
              default:
                return null;
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(davCh, null);
      });

      // 1) WebDavSyncTransport 直接收到来自 Cloud 的短数字游标 "12" 亦拒作 legacyCursor，零漏拉
      final dav = WebDavSyncTransport(channel: davCh);
      addTearDown(dav.dispose);
      await dav.connect(
        const SyncTransportConfig(
          spaceId: spaceId,
          memberId: 'member_a',
          deviceId: 'dev_a',
          webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
          extra: <String, Object?>{'partnerMemberId': 'member_b'},
        ),
      );
      final pullDirect = await dav.pullEnvelopes(sinceCursor: '12');
      expect(pullDirect.isOk, isTrue);
      expect(pullDirect.envelopes.length, 1);
      expect(pullDirect.envelopes.single.envelopeId, 'env_dav_cursor_iso');

      // 2) CoupleSpaceStore 持久化独立通道游标 _lastPullCursorsByTransport
      final store = CoupleSpaceStore(
        initialMemberId: 'member_a',
        initialDeviceId: 'dev_a',
      );
      addTearDown(store.dispose);
      final invite = await store.createWaxPairingInvite(customSpaceId: spaceId);
      store.completePairingWithPartner(
        partnerMemberId: 'member_b',
        partnerDisplayName: '伴侣',
        partnerDeviceId: 'dev_b',
        partnerPublicKeyB64: 'pk_b',
        sharedSpaceKeyMaterial: invite.sharedSpaceKeyMaterial,
      );
      final snap = store.exportPersistenceSnapshot();
      expect(snap.containsKey('lastPullCursorsByTransport'), isTrue);
    });

    test('LAN pair_ack 在 _expectedPairingAckGuard 为空时严格 Fail-Closed 拒收伪造帧', () async {
      const lanCh = MethodChannel('test/lan_pair_ack_fail_closed_ch');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(lanCh, (MethodCall call) async {
            switch (call.method) {
              case 'startLanDiscoveryAndServer':
                return <String, Object?>{'ok': true, 'host': '192.168.1.9', 'port': 41299};
              case 'stopLanDiscoveryAndServer':
                return <String, Object?>{'ok': true};
              default:
                return null;
            }
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(lanCh, null);
      });

      final lan = LanRealtimeTransport(channel: lanCh);
      addTearDown(lan.dispose);
      final acks = <Map<String, Object?>>[];
      lan.inboundPairingAcks.listen(acks.add);
      expect(
        await lan.connect(
          const SyncTransportConfig(
            spaceId: 'space_lan_guard_01',
            memberId: 'member_a',
            deviceId: 'dev_a',
          ),
        ),
        isTrue,
      );

      // 未调用 armPairingAckGuard（guard == null）时，任何入站 pair_ack 均须丢弃
      final forgedFrame = Uint8List.fromList(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'kind': 'pair_ack',
            'spaceId': 'space_lan_guard_01',
            'partnerMemberId': 'mem_evil',
            'partnerPublicKeyB64': 'pk_evil',
            'challengeCode': 'ANY_CODE',
            'ackMac': '',
          }),
        ),
      );
      lan.handleNativeEvent(<String, Object?>{
        'type': 'lan_frame',
        'peerId': 'dev_evil',
        'payload': forgedFrame,
      });
      await Future<void>.delayed(Duration.zero);
      expect(acks, isEmpty);
    });
  });
}
