import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v12_2_stage1_r4_control_frame_e2ee_test.dart' show controlChannel, openControl;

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

for(final name in ['cloud','webdav']) { expect(File('lib/services/sync/${name}_sync_transport.dart').existsSync(),isFalse); }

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
    late List<String> connectedPeers;

    setUp(() {
      methodCalls = <MethodCall>[];
      nativeBlobStore = <String, Uint8List>{};
      connectedPeers = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            methodCalls.add(call);
            final args = call.arguments is Map
                ? Map<String, Object?>.from(call.arguments as Map)
                : const <String, Object?>{};
            switch (call.method) {
              case 'partnerProofSession':
                return controlChannel(call);
              case 'encryptEnvelope':
                if (args['envelopeId'].toString().startsWith('ctrl_')) {
                  return controlChannel(call);
                }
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
                  final wire = jsonDecode(utf8.decode(args['payloadBytes'] as Uint8List)) as Map;
                  final body = openControl(wire['sealed'] as Map, args['spaceId'] as String);
                  final hash = body['blobHash'] as String;
                  final bytes = base64Decode(wire['data'] as String);
                  if (SyncCryptoHelper.sha256BytesHex(bytes) != body['cipherSha256']) {
                    return {'ok': false};
                  }
                  final existed = nativeBlobStore.containsKey(hash);
                  nativeBlobStore[hash] = Uint8List.fromList(bytes);
                  return <String, Object?>{
                    'ok': true,
                    'alreadyExists': existed,
                    'bytesSent': existed ? 0 : bytes.length,
                  };
                }
                if (frameKind == 'blob_get') {
                  final wire = jsonDecode(utf8.decode(args['payloadBytes'] as Uint8List)) as Map;
                  final body = openControl(wire['sealed'] as Map, args['spaceId'] as String);
                  final hash = body['blobHash'] as String;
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
                  if (connectedPeers.isNotEmpty) 'connectedPeers': connectedPeers,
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

      connectedPeers.add('dev_partner_pad');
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
