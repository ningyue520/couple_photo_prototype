import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/pages/vault_home_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/cloud_sync_transport.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/gallery_modal_sheet.dart';
import 'package:couple_photo_prototype/widgets/liquid_pullout_menu.dart';
import 'package:couple_photo_prototype/widgets/time_capsule_editor_sheet.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _kStorageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _kMediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _kHapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _kSoundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _kRitualsChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _kSystemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const MethodChannel _kWakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _kVaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const EventChannel _kTiltChannel = EventChannel(
  'couple_photo_prototype/tilt_sensor',
);

const List<int> _kTinyPng = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

class _ManualClock {
  _ManualClock([this._nowMs = 1776000000000]);

  int _nowMs;

  int call() => _nowMs;
  int get nowMs => _nowMs;

  void advance(Duration delta) {
    _nowMs += delta.inMilliseconds;
  }
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#B59A84',
      secondaryHex: '#9C8470',
      highlightHex: '#C5A888',
      isLight: true,
    );

class _FakeCloudHttpClient implements CloudHttpClient {
  _FakeCloudHttpClient(this._handler);

  final Future<CloudHttpResponse> Function(
    String method,
    Uri uri,
    Map<String, String> headers,
    Uint8List? bodyBytes,
  )
  _handler;

  @override
  Future<CloudHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    Uint8List? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
  }) {
    return _handler(method, uri, headers, bodyBytes);
  }

  @override
  Future<void> close() async {}
}

class _NoopCloudWsConnector implements CloudWebSocketConnector {
  @override
  Future<CloudWebSocketConnection> connect(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    Iterable<String>? protocols,
  }) {
    throw StateError('WebSocket disabled in this test');
  }
}

/// 可控分批与飞行中挂起/失败/恢复的确定性测试传输层。
class _ControllablePushTransport
    implements CoupleSyncTransport, CoupleSyncUnbindSignaling {
  _ControllablePushTransport({
    required this.onPush,
    this.transportKind = SyncTransportKind.cloud,
  });

  final Future<SyncPushResult> Function(List<SyncEnvelopeV1> envelopes) onPush;
  final SyncTransportKind transportKind;

  final StreamController<SyncTransportConnectionState> _stateCtrl =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<SyncEnvelopeV1> _inboundEnvCtrl =
      StreamController<SyncEnvelopeV1>.broadcast();
  final StreamController<CoViewState> _inboundCoViewCtrl =
      StreamController<CoViewState>.broadcast();
  final StreamController<SyncTransportTrafficEvent> _trafficCtrl =
      StreamController<SyncTransportTrafficEvent>.broadcast();
  final StreamController<List<SyncPeerPresence>> _peersCtrl =
      StreamController<List<SyncPeerPresence>>.broadcast();
  final StreamController<RemoteUnbindSignal> _unbindCtrl =
      StreamController<RemoteUnbindSignal>.broadcast();

  SyncTransportConnectionState _state =
      SyncTransportConnectionState.disconnected;

  @override
  SyncTransportKind get kind => transportKind;

  @override
  String get transportId => 'controllable_push_transport';

  @override
  bool get isConfigured => true;

  @override
  SyncTransportConnectionState get connectionState => _state;

  @override
  Stream<SyncTransportConnectionState> get connectionStateStream =>
      _stateCtrl.stream;

  @override
  Stream<SyncEnvelopeV1> get inboundEnvelopes => _inboundEnvCtrl.stream;

  @override
  Stream<CoViewState> get inboundCoViewSignals => _inboundCoViewCtrl.stream;

  @override
  Stream<SyncTransportTrafficEvent> get trafficEvents => _trafficCtrl.stream;

  @override
  Stream<List<SyncPeerPresence>> get discoveredPeers => _peersCtrl.stream;

  @override
  Stream<RemoteUnbindSignal> get remoteUnbindSignals => _unbindCtrl.stream;

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    _state = SyncTransportConnectionState.connected;
    _stateCtrl.add(_state);
    return true;
  }

  @override
  Future<void> disconnect() async {
    _state = SyncTransportConnectionState.disconnected;
    _stateCtrl.add(_state);
  }

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) =>
      onPush(envelopes);

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    return SyncPullResult(
      envelopes: const <SyncEnvelopeV1>[],
      nextCursor: sinceCursor,
      hasMore: false,
    );
  }

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async => SyncBlobTransferResult(
    ok: true,
    blobHash: blobHash,
    tier: tier,
    bytesTransferred: encryptedBytes.length,
  );

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async => SyncBlobTransferResult.failure(
    blobHash: blobHash,
    tier: tier,
    errorCode: 'not_found',
  );

  @override
  Future<bool> sendCoViewSignal(CoViewState state) async => true;

  @override
  Future<bool> checkHealth() async => true;

  @override
  Future<void> dispose() async {
    await _stateCtrl.close();
    await _inboundEnvCtrl.close();
    await _inboundCoViewCtrl.close();
    await _trafficCtrl.close();
    await _peersCtrl.close();
    await _unbindCtrl.close();
  }
}

/// 支持注入已认证同屏信令的最小传输层，用于验证 `CoupleSpaceStore` 身份绑定守卫。
class _AuthCoViewTestTransport extends _ControllablePushTransport
    implements CoupleSyncAuthenticatedCoViewSignaling {
  _AuthCoViewTestTransport()
    : super(
        onPush: (envelopes) async => SyncPushResult(
          accepted: true,
          acceptedCount: envelopes.length,
        ),
        transportKind: SyncTransportKind.lan,
      );

  final StreamController<AuthenticatedCoViewSignal> _authCoViewCtrl =
      StreamController<AuthenticatedCoViewSignal>.broadcast();

  @override
  Stream<AuthenticatedCoViewSignal> get authenticatedInboundCoViewSignals =>
      _authCoViewCtrl.stream;

  void injectAuthenticatedCoView(AuthenticatedCoViewSignal signal) {
    _authCoViewCtrl.add(signal);
  }

  @override
  Future<void> dispose() async {
    await _authCoViewCtrl.close();
    await super.dispose();
  }
}

Future<
  ({
    CoupleSpaceStore alice,
    CoupleSpaceStore bob,
    WaxPairingInvite invite,
  })
>
_pairTwoStores({
  required _ManualClock clock,
  String spaceId = 'space_dual_audit',
  bool attachRelay = false,
  MockSyncRelayHub? hub,
}) async {
  final alice = CoupleSpaceStore(
    initialMemberId: 'mem_alice',
    initialDeviceId: 'dev_alice',
    initialDisplayName: '林晚',
    nowMsProvider: clock.call,
  );
  final bob = CoupleSpaceStore(
    initialMemberId: 'mem_bob',
    initialDeviceId: 'dev_bob',
    initialDisplayName: '陈屿',
    nowMsProvider: clock.call,
  );
  final invite = await alice.createWaxPairingInvite(
    spaceName: '双轮审计空间',
    customSpaceId: spaceId,
  );
  await bob.acceptWaxPairingInvite(invite);
  final receipt = bob.buildPartnerPairingReceipt()!;
  alice.completePairingWithReceipt(receipt);
  if (attachRelay) {
    final relay = hub ?? MockSyncRelayHub(nowMsProvider: clock.call);
    await alice.connectTransport(relay.attachDevice(deviceId: alice.myDeviceId));
    await bob.connectTransport(relay.attachDevice(deviceId: bob.myDeviceId));
  }
  return (alice: alice, bob: bob, invite: invite);
}

Map<String, Object?> _toWireEnvelope(SyncEnvelopeV1 env) => <String, Object?>{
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
};

Future<List<FlutterErrorDetails>> _captureFlutterErrors(
  Future<void> Function() action,
) async {
  final captured = <FlutterErrorDetails>[];
  final prevOnError = FlutterError.onError;
  FlutterError.onError = captured.add;
  try {
    await action();
  } finally {
    FlutterError.onError = prevOnError;
  }
  return captured;
}

void _installBasePlatformStubs({
  Map<String, String>? storageBox,
  List<Map<String, Object?>>? vaultSecureLog,
  List<VaultPhotoItem>? vaultItems,
}) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final kv = storageBox ?? <String, String>{};
  final mockVaultJson = vaultItems == null
      ? null
      : jsonEncode(<String, Object?>{
          'version': 1,
          'items': vaultItems.map((e) => e.toJson()).toList(growable: false),
          'voiceNotes': const <String, Object?>{},
          'pendingTransfers': const <Object?>[],
          'pendingVaultMediaDeletions': const <String>[],
        });

  messenger.setMockMethodCallHandler(_kStorageChannel, (call) async {
    final args = call.arguments is Map
        ? Map<Object?, Object?>.from(call.arguments as Map)
        : const <Object?, Object?>{};
    final key = (args['key'] as String?) ?? (args['name'] as String?) ?? 'default';
    switch (call.method) {
      case 'readJson':
      case 'readState':
      case 'loadState':
      case 'read':
        return kv[key];
      case 'writeJson':
      case 'writeState':
      case 'saveState':
      case 'write':
        kv[key] = (args['json'] as String?) ?? (args['value'] as String?) ?? '';
        return true;
      case 'delete':
      case 'remove':
        kv.remove(key);
        return true;
      default:
        return null;
    }
  });
  messenger.setMockMethodCallHandler(_kMediaChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_kHapticsChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_kSoundChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_kRitualsChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_kSystemUxChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_kWakelockChannel, (_) async => true);
  messenger.setMockStreamHandler(
    _kTiltChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
  messenger.setMockMethodCallHandler(_kVaultChannel, (call) async {
    final args = call.arguments is Map
        ? Map<Object?, Object?>.from(call.arguments as Map)
        : const <Object?, Object?>{};
    switch (call.method) {
      case 'acquireTransientScreenSecure':
      case 'releaseTransientScreenSecure':
        vaultSecureLog?.add(<String, Object?>{
          'method': call.method,
          'token': args['token'],
        });
        return true;
      case 'getVaultStatus':
      case 'unlockWithPin':
        return <String, Object?>{
          'initialized': true,
          'unlocked': vaultItems != null,
          'mode': vaultItems != null ? 'primary' : 'none',
          'biometricAvailable': false,
          'biometricEnabled': false,
          'screenSecureEnabled': true,
          'lockoutRemainingMs': 0,
          'failedAttempts': 0,
        };
      case 'lockVault':
        return <String, Object?>{
          'initialized': true,
          'unlocked': false,
          'mode': 'none',
          'biometricAvailable': false,
          'biometricEnabled': false,
          'screenSecureEnabled': true,
          'lockoutRemainingMs': 0,
          'failedAttempts': 0,
        };
      case 'readVaultState':
        return mockVaultJson;
      case 'writeVaultState':
      case 'setScreenSecure':
      case 'readTransferJournals':
      case 'beginTransferJournal':
      case 'updateTransferJournal':
      case 'completeTransferJournal':
      case 'cleanupStagedTransferFiles':
        return call.method == 'readTransferJournals' ? const <Object?>[] : true;
      case 'decryptVaultMediaBytes':
        return Uint8List.fromList(_kTinyPng);
      default:
        return null;
    }
  });
}

void _clearBasePlatformStubs() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_kStorageChannel, null);
  messenger.setMockMethodCallHandler(_kMediaChannel, null);
  messenger.setMockMethodCallHandler(_kHapticsChannel, null);
  messenger.setMockMethodCallHandler(_kSoundChannel, null);
  messenger.setMockMethodCallHandler(_kRitualsChannel, null);
  messenger.setMockMethodCallHandler(_kSystemUxChannel, null);
  messenger.setMockMethodCallHandler(_kWakelockChannel, null);
  messenger.setMockMethodCallHandler(_kVaultChannel, null);
  messenger.setMockStreamHandler(_kTiltChannel, null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('V11.7 双轮深度审计专项防回归套件（10 项核心防线）', () {
    test(
      '1. R2-NS-01：Cloud 宽限期 GET /ops 200 带 spaceUnbound+unbindProof 且含多页最终信封时，完整合入全部分页 OpLog 后才触发解绑收口（0 丢 Op）',
      () async {
        final clock = _ManualClock(1776010000000);
        const spaceId = 'space_r2_ns_01';
        final pair = await _pairTwoStores(clock: clock, spaceId: spaceId);
        addTearDown(() {
          pair.alice.dispose();
          pair.bob.dispose();
        });

        final spaceKey = pair.invite.sharedSpaceKeyMaterial;
        const unboundAtMs = 1776010099000;
        final validProof = SyncCryptoHelper.computeCloudUnbindProof(
          spaceKeyMaterial: spaceKey,
          spaceId: spaceId,
          unboundByMemberId: pair.bob.myMemberId,
          unboundAtMs: unboundAtMs,
        );

        SyncEnvelopeV1 makeDiaryEnvelope(String id, String text, int ts) {
          final op = SyncOp(
            opId: 'op_$id',
            spaceId: spaceId,
            authorMemberId: pair.bob.myMemberId,
            deviceId: pair.bob.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: ts,
              logicalCounter: 0,
              deviceId: pair.bob.myDeviceId,
            ),
            type: SyncOpType.diaryAppend,
            entityId: 'diary_$id',
            layer: SpaceIsolationLayer.shared,
            payload: <String, Object?>{
              'photoId': 'photo_grace_final',
              'text': text,
            },
          );
          return SyncCryptoHelper.sealOps(
            envelopeId: 'env_$id',
            spaceId: spaceId,
            senderMemberId: pair.bob.myMemberId,
            senderDeviceId: pair.bob.myDeviceId,
            keyVersion: 1,
            spaceKeyMaterial: spaceKey,
            ops: <SyncOp>[op],
            sentAtMs: ts,
          );
        }

        final env1 = makeDiaryEnvelope('p1_a', '第1页第一句临别留言', 1776010010000);
        final env2 = makeDiaryEnvelope('p1_b', '第1页第二句临别留言', 1776010020000);
        final env3 = makeDiaryEnvelope('p2_a', '第2页最后一句临别留言', 1776010030000);

        var pullCalls = 0;
        CloudHttpResponse jsonResp(int code, Map<String, Object?> body) =>
            CloudHttpResponse(
              statusCode: code,
              bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
            );

        final fakeHttp = _FakeCloudHttpClient((method, uri, _, _) async {
          if (method == 'GET' && uri.path == '/v1/health') {
            return jsonResp(200, const <String, Object?>{
              'status': 'ok',
              'e2eeRequired': true,
              'zeroKnowledge': true,
              'apiVersion': 1,
              'protocolVersion': 1,
            });
          }
          if (method == 'GET' && uri.path == '/v1/spaces/$spaceId/quota') {
            return jsonResp(200, <String, Object?>{
              'spaceId': spaceId,
              'usedBytes': 0,
              'quotaBytes': 1073741824,
              'remainingBytes': 1073741824,
              'blobCount': 0,
              'latestCursor': 3,
            });
          }
          if (method == 'GET' && uri.path == '/v1/spaces/$spaceId/ops') {
            pullCalls += 1;
            final since = uri.queryParameters['sinceCursor'] ?? '0';
            if (since == '0') {
              // 第 1 页：宽限期 200 带 spaceUnbound+unbindProof + 2 条信封 + hasMore=true
              return jsonResp(200, <String, Object?>{
                'ok': true,
                'spaceUnbound': true,
                'unboundByMemberId': pair.bob.myMemberId,
                'unboundAtMs': unboundAtMs,
                'unbindProof': validProof,
                'nextCursor': '2',
                'hasMore': true,
                'items': <Object?>[
                  <String, Object?>{
                    'serverCursor': '1',
                    'envelope': _toWireEnvelope(env1),
                  },
                  <String, Object?>{
                    'serverCursor': '2',
                    'envelope': _toWireEnvelope(env2),
                  },
                ],
              });
            }
            if (since == '2') {
              // 第 2 页：宽限期 200 带 spaceUnbound+unbindProof + 最后 1 条信封 + hasMore=false
              // 按 R2-NS-01：因本页非空，仍不提前发射解绑信号，而是把 hasMore 置 true 推动下一页拉平！
              return jsonResp(200, <String, Object?>{
                'ok': true,
                'spaceUnbound': true,
                'unboundByMemberId': pair.bob.myMemberId,
                'unboundAtMs': unboundAtMs,
                'unbindProof': validProof,
                'nextCursor': '3',
                'hasMore': false,
                'items': <Object?>[
                  <String, Object?>{
                    'serverCursor': '3',
                    'envelope': _toWireEnvelope(env3),
                  },
                ],
              });
            }
            // 第 3 页：全部 OpLog 已拉平（items 为空且 hasMore=false），此时才真正发射已验签解绑信号
            return jsonResp(200, <String, Object?>{
              'ok': true,
              'spaceUnbound': true,
              'unboundByMemberId': pair.bob.myMemberId,
              'unboundAtMs': unboundAtMs,
              'unbindProof': validProof,
              'nextCursor': '3',
              'hasMore': false,
              'items': const <Object?>[],
            });
          }
          return jsonResp(404, const <String, Object?>{});
        });

        final cloudTransport = CloudSyncTransport(
          httpClient: fakeHttp,
          webSocketConnector: _NoopCloudWsConnector(),
          enableRealtimeWebSocket: false,
          nowMsProvider: clock.call,
          unbindProofVerifier: ({
            required String spaceId,
            required String unboundByMemberId,
            required int unboundAtMs,
            required String unbindProof,
          }) async => SyncCryptoHelper.verifyCloudUnbindProof(
            spaceKeyMaterial: spaceKey,
            spaceId: spaceId,
            unboundByMemberId: unboundByMemberId,
            unboundAtMs: unboundAtMs,
            actualProof: unbindProof,
          ),
        );
        addTearDown(cloudTransport.dispose);

        final observedSignals = <RemoteUnbindSignal>[];
        cloudTransport.remoteUnbindSignals.listen(observedSignals.add);

        final connected = await pair.alice.connectTransport(
          cloudTransport,
          configOverride: SyncTransportConfig(
            spaceId: spaceId,
            memberId: pair.alice.myMemberId,
            deviceId: pair.alice.myDeviceId,
            cloudBaseUrl: 'https://sync.example.com',
            sessionToken: 'tok_r2_ns_01',
          ),
        );
        expect(connected, isTrue);

        // 一次 syncNow 驱动完整分页拉取与延后解绑收口
        await pair.alice.syncNow();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(pullCalls, 3, reason: '宽限期必须拉完第 1、2 页信封并在第 3 空页才触发收口');
        expect(
          pair.alice.mergeEngine.diaryEntryById('diary_p1_a')?.text,
          '第1页第一句临别留言',
        );
        expect(
          pair.alice.mergeEngine.diaryEntryById('diary_p1_b')?.text,
          '第1页第二句临别留言',
        );
        expect(
          pair.alice.mergeEngine.diaryEntryById('diary_p2_a')?.text,
          '第2页最后一句临别留言',
        );
        expect(observedSignals.length, 1);
        expect(observedSignals.single.verifiedCryptographically, isTrue);
        expect(pair.alice.isPaired, isFalse);
        expect(pair.alice.pairingState, CouplePairingState.unboundLocalCopy);
      },
    );

    test(
      '2. R1-S-05：LAN co_view 篡改外层未认证 signalId/sentAtMs 重放同一密文被拒绝，pair_ack 空 ackMac 或无 guard 严格 Fail-Closed',
      () async {
        final clock = _ManualClock(1776020000000);
        const lanCh = MethodChannel('test/r1_s_05_lan_ch');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(lanCh, (call) async {
              switch (call.method) {
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.10.8',
                    'port': 41505,
                  };
                case 'stopLanDiscoveryAndServer':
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

        final lan = LanRealtimeTransport(
          channel: lanCh,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
          nowMsProvider: clock.call,
          coViewDecryptor: ({
            required String spaceId,
            required EncryptedCoViewEnvelope envelope,
          }) async => utf8.decode(base64Decode(envelope.ciphertextB64)),
        );
        addTearDown(lan.dispose);

        final receivedCoViews = <CoViewState>[];
        final receivedAcks = <Map<String, Object?>>[];
        lan.inboundCoViewSignals.listen(receivedCoViews.add);
        lan.inboundPairingAcks.listen(receivedAcks.add);

        expect(
          await lan.connect(
            const SyncTransportConfig(
              spaceId: 'space_r1_s_05',
              memberId: 'mem_alice',
              deviceId: 'dev_alice',
            ),
          ),
          isTrue,
        );

        // Part A: LAN co_view 篡改外层未认证 signalId/sentAtMs 重放同一密文必须被拒
        final plainStateJson = jsonEncode(
          CoViewState(
            sessionId: 'cv_r1_s_05',
            activeAlbumId: 'alb_shared_1',
            activePhotoId: 'photo_1',
            leaderMemberId: 'mem_bob',
            leaderDeviceId: 'dev_bob',
            signalSenderDeviceId: 'dev_bob',
            updatedAtMs: clock.nowMs,
          ).toJson(),
        );
        final nonceB64 = base64Encode(List<int>.filled(12, 0x33));
        final authTagB64 = base64Encode(List<int>.filled(16, 0x55));
        final cipherB64 = base64Encode(utf8.encode(plainStateJson));

        Uint8List buildCoViewFrame({
          required String outerSignalId,
          required int outerSentAtMs,
        }) => Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'frameKind': 'co_view',
              'spaceId': 'space_r1_s_05',
              'signalId': outerSignalId,
              'sentAtMs': outerSentAtMs,
              'ttlMs': 60000,
              'encryptedSignal': <String, Object?>{
                'keyVersion': 1,
                'nonceB64': nonceB64,
                'ciphertextB64': cipherB64,
                'authTagB64': authTagB64,
                'senderMemberId': 'mem_bob',
                'senderDeviceId': 'dev_bob',
                'envelopeId': outerSignalId,
                'sentAtMs': outerSentAtMs,
              },
            }),
          ),
        );

        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_bob',
          'payloadBytes': buildCoViewFrame(
            outerSignalId: 'sig_original_01',
            outerSentAtMs: clock.nowMs,
          ),
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(receivedCoViews.length, 1);

        // 重放完全相同密文（nonce+authTag+ciphertext），仅篡改外层 signalId 与 sentAtMs
        clock.advance(const Duration(seconds: 2));
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_bob',
          'payloadBytes': buildCoViewFrame(
            outerSignalId: 'sig_tampered_replay_02',
            outerSentAtMs: clock.nowMs,
          ),
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          receivedCoViews.length,
          1,
          reason: '篡改外层未认证 signalId/sentAtMs 重放同一密文必须命中密文指纹防重放拦截',
        );

        // Part B: pair_ack 无 guard / 空 ackMac / 错 ackMac 均严格 Fail-Closed
        const challenge = 'CHALLENGE_R1_S_05';
        const spaceKey = 'space-key-r1-s-05-master';
        final validMac = SyncCryptoHelper.computePairingReceiptMac(
          spaceKeyMaterial: spaceKey,
          spaceId: 'space_r1_s_05',
          challengeCode: challenge,
          partnerMemberId: 'mem_bob',
          partnerPublicKeyB64: 'pk_bob_valid',
        );

        Uint8List buildPairAckFrame(String mac) => Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'frameKind': 'pair_ack',
              'spaceId': 'space_r1_s_05',
              'challengeCode': challenge,
              'ackMac': mac,
              'receipt': <String, Object?>{
                'spaceId': 'space_r1_s_05',
                'partnerMemberId': 'mem_bob',
                'partnerDisplayName': '陈屿',
                'partnerDeviceId': 'dev_bob',
                'partnerPublicKeyB64': 'pk_bob_valid',
                'challengeCode': challenge,
                'ackMac': mac,
                'createdAtMs': clock.nowMs,
              },
            }),
          ),
        );

        // 1) 无 guard 时，即使携带正确 ackMac 也严禁放行
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_bob',
          'payloadBytes': buildPairAckFrame(validMac),
        });
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(receivedAcks, isEmpty, reason: '未 arm guard 时必须 Fail-Closed');

        // 2) 装配 guard 后，空 ackMac 与伪造 ackMac 均必须拒绝
        lan.setExpectedPairingAckGuard(
          spaceId: 'space_r1_s_05',
          challengeCode: challenge,
          spaceKeyMaterial: spaceKey,
          expiresAtMs: clock.nowMs + 600000,
        );
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_bob',
          'payloadBytes': buildPairAckFrame(''),
        });
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_bob',
          'payloadBytes': buildPairAckFrame('deadbeef_wrong_mac'),
        });
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(receivedAcks, isEmpty, reason: '空 ackMac 或错 ackMac 必须被拒绝');

        // 3) 合法 ackMac 通过验签放行
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_bob',
          'payloadBytes': buildPairAckFrame(validMac),
        });
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(receivedAcks.length, 1);
      },
    );

    test(
      '3. R1-S-07 & R2-NS-03：离线连发 photoUpsert 与 bucketPerspectiveUpsert 合并后双端 computeDeterministicDigest 100% 相等',
      () async {
        final clock = _ManualClock(1776030000000);
        final pair = await _pairTwoStores(
          clock: clock,
          spaceId: 'space_r2_ns_03',
        );
        addTearDown(() {
          pair.alice.dispose();
          pair.bob.dispose();
        });

        // 离线态（尚未挂载任何传输层）：连续修改同一照片的局部元数据与同一心愿单多维度字段
        const shaHigh =
            'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
        const shaLow =
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
        const thumbHigh =
            'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
        const thumbLow =
            'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';

        await pair.alice.addPhoto(
          photoId: 'photo_coal_01',
          albumId: 'alb_shared_coal',
          sha256: shaHigh,
          caption: '初版标题',
          location: '大理洱海',
          dateLabel: '2026.06.01',
          takenAtMs: 1775000020000,
          thumbBlobHash: thumbHigh,
          fileSizeBytes: 120000,
        );
        clock.advance(const Duration(seconds: 5));
        // 第 2 次局部更新：更小 takenAtMs、空 location/sha256、较小 fileSizeBytes、新 caption
        await pair.alice.addPhoto(
          photoId: 'photo_coal_01',
          albumId: 'alb_shared_coal',
          sha256: '',
          caption: '修订标题',
          location: '',
          takenAtMs: 1775000010000,
          thumbBlobHash: thumbLow,
          fileSizeBytes: 80000,
        );
        clock.advance(const Duration(seconds: 5));
        // 第 3 次局部更新：更大 fileSizeBytes、更小字典序 sha256、空 caption 应继承「修订标题」
        await pair.alice.addPhoto(
          photoId: 'photo_coal_01',
          albumId: 'alb_shared_coal',
          sha256: shaLow,
          caption: '',
          location: '',
          takenAtMs: 0,
          fileSizeBytes: 240000,
        );

        // 同一 bucketItemId 离线连发：两条不同 linkedPhotoId（G-Set 不丢失）+ 无图状态多次切换
        clock.advance(const Duration(seconds: 3));
        await pair.alice.upsertBucketPerspective(
          bucketItemId: 'bucket_sea_sunrise',
          note: '第一张日出合影',
          moodTag: '心动',
          completed: true,
          linkedPhotoId: 'photo_bucket_a',
        );
        clock.advance(const Duration(seconds: 3));
        await pair.alice.upsertBucketPerspective(
          bucketItemId: 'bucket_sea_sunrise',
          note: '第二张日出合影',
          moodTag: '浪漫',
          completed: true,
          linkedPhotoId: 'photo_bucket_b',
        );
        clock.advance(const Duration(seconds: 3));
        await pair.alice.upsertBucketPerspective(
          bucketItemId: 'bucket_sea_sunrise',
          note: '草稿感想',
          moodTag: '期待',
          completed: false,
        );
        clock.advance(const Duration(seconds: 3));
        // newerNote 非空而 newerMood 为空：整组采纳 (note='最终落笔感想', moodTag='')，绝不误继承旧 moodTag
        await pair.alice.upsertBucketPerspective(
          bucketItemId: 'bucket_sea_sunrise',
          note: '最终落笔感想',
          moodTag: '',
          completed: true,
        );
        clock.advance(const Duration(seconds: 3));
        // newerNote 与 newerMood 同时为空且 completed=false：继承前一条 (note, moodTag) 且 completed 保持 true
        await pair.alice.upsertBucketPerspective(
          bucketItemId: 'bucket_sea_sunrise',
          note: '',
          moodTag: '',
          completed: false,
        );

        // 连线同步到伴侣端
        final hub = MockSyncRelayHub(nowMsProvider: clock.call);
        await pair.alice.connectTransport(
          hub.attachDevice(deviceId: pair.alice.myDeviceId),
        );
        await pair.bob.connectTransport(
          hub.attachDevice(deviceId: pair.bob.myDeviceId),
        );
        await pair.alice.syncNow();
        await pair.bob.syncNow();

        // 核心硬断言：离线合并队列发出的精简操作在伴侣端重放后，与本机逐步应用 CRDT 状态 100% 比特一致！
        expect(
          pair.alice.mergeEngine.computeDeterministicDigest(),
          equals(pair.bob.mergeEngine.computeDeterministicDigest()),
          reason: '离线 _mergeCoalescedOp 代数律必须与 CoupleSyncMergeEngine 100% 同态一致',
        );

        final bobPhoto = pair.bob.mergeEngine.photos['photo_coal_01']!;
        expect(bobPhoto.caption, '修订标题');
        expect(bobPhoto.location, '大理洱海');
        expect(bobPhoto.takenAtMs, 1775000010000);
        expect(bobPhoto.fileSizeBytes, 240000);
        expect(bobPhoto.sha256, shaLow);
        expect(bobPhoto.thumbBlobHash, thumbLow);

        final bobBucket =
            pair.bob.mergeEngine.bucketRecords['bucket_sea_sunrise']!;
        final aliceNote = bobBucket.notesByMember[pair.alice.myMemberId]!;
        expect(bobBucket.isCompleted, isTrue);
        expect(
          bobBucket.completedByMemberIds,
          contains(pair.alice.myMemberId),
        );
        expect(aliceNote.note, '最终落笔感想');
        expect(aliceNote.moodTag, isEmpty);
        expect(
          bobBucket.linkedPhotoIds,
          containsAll(<String>['photo_bucket_a', 'photo_bucket_b']),
        );
      },
    );

    test(
      '4. R1-S-08 & R2-NS-09：超 80 条待发 Op 按批切片发送（单批 <=80）且 ignoreBackoff 并发汇入失败飞行批次时自动追加冲刷不漏发',
      () async {
        final clock = _ManualClock(1776040000000);
        // Part A (R1-S-08): 165 条不合并 diaryAppend 离线入队，按单批 <= 80 切片逐批送达
        final pairA = await _pairTwoStores(
          clock: clock,
          spaceId: 'space_r1_s_08',
        );
        addTearDown(() {
          pairA.alice.dispose();
          pairA.bob.dispose();
        });

        for (var i = 0; i < 165; i++) {
          clock.advance(const Duration(milliseconds: 5));
          await pairA.alice.appendExchangeDiary(
            photoId: 'photo_batch_01',
            entryId: 'entry_batch_$i',
            text: '第 $i 条离线日记记录',
          );
        }
        expect(pairA.alice.pendingOfflineOpCount, 165);

        final batchOpCounts = <int>[];
        final sliceTransport = _ControllablePushTransport(
          onPush: (envelopes) async {
            for (final env in envelopes) {
              batchOpCounts.add(env.opCount);
            }
            return SyncPushResult(
              accepted: true,
              acceptedCount: envelopes.length,
            );
          },
        );
        addTearDown(sliceTransport.dispose);
        await pairA.alice.connectTransport(sliceTransport);
        await pairA.alice.syncNow();

        expect(batchOpCounts.length, 3, reason: '165 条 Op 应按 80/批切分为 3 批');
        expect(batchOpCounts, <int>[80, 80, 5]);
        expect(batchOpCounts.every((c) => c <= 80), isTrue);
        expect(pairA.alice.pendingOfflineOpCount, 0);

        // Part B (R2-NS-09): ignoreBackoff=true 并发汇入即将失败的飞行中批次时自动追加冲刷不漏发
        final pairB = await _pairTwoStores(
          clock: clock,
          spaceId: 'space_r2_ns_09',
        );
        addTearDown(() {
          pairB.alice.dispose();
          pairB.bob.dispose();
        });

        final firstPushStarted = Completer<void>();
        final releaseFirstPushAsFail = Completer<SyncPushResult>();
        var pushAttempt = 0;
        final raceTransport = _ControllablePushTransport(
          onPush: (envelopes) async {
            pushAttempt += 1;
            if (pushAttempt == 1) {
              firstPushStarted.complete();
              return releaseFirstPushAsFail.future;
            }
            return SyncPushResult(
              accepted: true,
              acceptedCount: envelopes.length,
            );
          },
        );
        addTearDown(raceTransport.dispose);
        await pairB.alice.connectTransport(raceTransport);

        // 触发第 1 轮普通自动冲刷，使其在 pushEnvelopes 处飞行挂起
        final firstWriteFuture = pairB.alice.appendExchangeDiary(
          photoId: 'photo_race_01',
          entryId: 'entry_race_01',
          text: '并发飞行中批次测试',
        );
        await firstPushStarted.future;

        // 飞行批次尚未返回前，并发调用显式 syncNow()（内部 ignoreBackoff: true）
        final explicitSyncFuture = pairB.alice.syncNow();
        await Future<void>.delayed(Duration.zero);

        // 放行第 1 轮返回瞬态网络错误
        releaseFirstPushAsFail.complete(
          SyncPushResult.failure(
            errorCode: 'transient_timeout',
            errorMessage: '模拟飞行批次瞬态超时',
          ),
        );

        await firstWriteFuture;
        final summary = await explicitSyncFuture;

        expect(pushAttempt, 2, reason: 'ignoreBackoff=true 汇入失败飞行批次后必须自动追加 1 轮冲刷');
        expect(summary.pushedOpCount, 1);
        expect(pairB.alice.pendingOfflineOpCount, 0);
      },
    );

    test(
      '5. R1-S-09 & R1-S-10：私享照图钉 Fail-Closed 不外发、SyncTextSanitizer 剥离 Bidi/零宽字符、同屏入站伪造本机身份被拒',
      () async {
        final clock = _ManualClock(1776050000000);
        final tempDir = Directory.systemTemp.createTempSync('v117_r1_s09_10_');
        final imgFile = File('${tempDir.path}${Platform.pathSeparator}p.png')
          ..writeAsBytesSync(_kTinyPng, flush: true);

        _installBasePlatformStubs();
        final libMe = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final interMe = MemoryInteractionStore(useDetailedStorage: false);
        await libMe.load();
        await interMe.load();

        final hub = MockSyncRelayHub(nowMsProvider: clock.call);
        final pair = await _pairTwoStores(
          clock: clock,
          spaceId: 'space_r1_s09_10',
          attachRelay: true,
          hub: hub,
        );
        final bridgeMe = CoupleLibraryBridge(
          libraryStore: libMe,
          coupleSpaceStore: pair.alice,
          interactionStore: interMe,
        );
        addTearDown(() {
          bridgeMe.dispose();
          libMe.dispose();
          interMe.dispose();
          pair.alice.dispose();
          pair.bob.dispose();
          _clearBasePlatformStubs();
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final personalAlbum = libMe.createAlbum(
          title: '私享图钉测试册',
          subtitle: '仅自己',
          date: '2026.07',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'photo_pin_personal',
              assetPath: imgFile.path,
              timeLabel: '09:00',
              caption: '私享照',
              aspectHint: 'portrait',
            ),
          ],
        );
        final sharedAlbum = libMe.createAlbum(
          title: '共享图钉测试册',
          subtitle: '双人可见',
          date: '2026.07',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'photo_pin_shared',
              assetPath: imgFile.path,
              timeLabel: '09:10',
              caption: '共享照',
              aspectHint: 'portrait',
            ),
          ],
        );
        await bridgeMe.setAlbumIsolation(
          albumId: personalAlbum.albumId,
          layer: SpaceIsolationLayer.personal,
        );
        await bridgeMe.setAlbumIsolation(
          albumId: sharedAlbum.albumId,
          layer: SpaceIsolationLayer.shared,
        );
        await pair.alice.syncNow();
        await pair.bob.syncNow();

        // Part A (R1-S-09): 私享照与未知照片写图钉严格 Fail-Closed，绝不入共享出站队列
        final personalPinRes = await pair.alice.upsertPinNote(
          noteId: 'pin_secret_01',
          photoId: personalAlbum.photos.first.id,
          albumId: personalAlbum.albumId,
          normalizedX: 0.4,
          normalizedY: 0.5,
          text: '私密图钉绝不外发',
        );
        final unknownPinRes = await pair.alice.upsertPinNote(
          noteId: 'pin_unknown_01',
          photoId: 'photo_not_in_any_album',
          normalizedX: 0.2,
          normalizedY: 0.3,
          text: '未知照片图钉亦拦截',
        );
        final sharedPinRes = await pair.alice.upsertPinNote(
          noteId: 'pin_shared_01',
          photoId: sharedAlbum.photos.first.id,
          albumId: sharedAlbum.albumId,
          normalizedX: 0.6,
          normalizedY: 0.7,
          text: '共享图钉正常同步',
        );
        await pair.alice.syncNow();
        await pair.bob.syncNow();

        expect(personalPinRes.didMutateState, isTrue);
        expect(unknownPinRes.didMutateState, isTrue);
        expect(sharedPinRes.didMutateState, isTrue);
        expect(
          pair.bob.mergeEngine.pinNotesForPhoto(personalAlbum.photos.first.id),
          isEmpty,
          reason: '私享照片图钉严禁泄露给伴侣',
        );
        expect(
          pair.bob.mergeEngine.pinNotesForPhoto('photo_not_in_any_album'),
          isEmpty,
          reason: '未知归属照片图钉必须 Fail-Closed 不外发',
        );
        expect(
          pair.bob.mergeEngine.pinNotesForPhoto(sharedAlbum.photos.first.id).length,
          1,
          reason: '共享照片图钉应正常同步至伴侣端',
        );

        // Part B (R1-S-10): SyncTextSanitizer 剥离 Bidi 与零宽字符 + 字素簇安全截断
        const maliciousRaw =
            '\uFEFF海风\u202E反转攻击\u200B温柔\u200D\u2066\u200F\n\t落日\u0007';
        final sanitized = SyncTextSanitizer.sanitizeSingleLine(
          maliciousRaw,
          maxGraphemes: 40,
        );
        expect(sanitized, '海风反转攻击温柔 落日');
        expect(sanitized.contains('\u202E'), isFalse);
        expect(sanitized.contains('\u200B'), isFalse);
        expect(sanitized.contains('\uFEFF'), isFalse);
        expect(sanitized.contains('\u200D'), isFalse);
        expect(sanitized.contains('\u2066'), isFalse);

        // Part C (R1-S-10): 同屏入站伪造本机身份（leaderMemberId / 涟漪 / 弹幕 senderMemberId == myMemberId）被拒
        final authTransport = _AuthCoViewTestTransport();
        addTearDown(authTransport.dispose);
        await pair.alice.connectTransport(authTransport);

        // 1) 伴侣设备伪造 leaderMemberId == alice.myMemberId -> 整帧拒收
        authTransport.injectAuthenticatedCoView(
          AuthenticatedCoViewSignal(
            authenticatedSenderMemberId: pair.bob.myMemberId,
            authenticatedSenderDeviceId: pair.bob.myDeviceId,
            state: CoViewState(
              sessionId: 'cv_spoof_leader',
              activeAlbumId: sharedAlbum.albumId,
              activePhotoId: sharedAlbum.photos.first.id,
              leaderMemberId: pair.alice.myMemberId,
              leaderDeviceId: pair.bob.myDeviceId,
              signalSenderDeviceId: pair.bob.myDeviceId,
              updatedAtMs: clock.nowMs,
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          pair.alice.coViewState,
          isNull,
          reason: '伴侣伪造 leaderMemberId == myMemberId 的同屏帧必须整帧拒绝',
        );

        // 2) 合法伴侣帧内夹带伪造 senderMemberId == myMemberId 的涟漪与弹幕 -> 仅剔除冒充项，保留合法伴侣项
        authTransport.injectAuthenticatedCoView(
          AuthenticatedCoViewSignal(
            authenticatedSenderMemberId: pair.bob.myMemberId,
            authenticatedSenderDeviceId: pair.bob.myDeviceId,
            state: CoViewState(
              sessionId: 'cv_mixed_spoof',
              activeAlbumId: sharedAlbum.albumId,
              activePhotoId: sharedAlbum.photos.first.id,
              leaderMemberId: pair.bob.myMemberId,
              leaderDeviceId: pair.bob.myDeviceId,
              signalSenderDeviceId: pair.bob.myDeviceId,
              updatedAtMs: clock.nowMs + 100,
              activeRipples: <CoViewRipple>[
                CoViewRipple(
                  rippleId: 'rip_spoof_me',
                  senderMemberId: pair.alice.myMemberId,
                  senderDeviceId: pair.bob.myDeviceId,
                  normalizedX: 0.2,
                  normalizedY: 0.2,
                  emittedAtMs: clock.nowMs + 100,
                  label: '冒充涟漪',
                ),
                CoViewRipple(
                  rippleId: 'rip_legit_bob',
                  senderMemberId: pair.bob.myMemberId,
                  senderDeviceId: pair.bob.myDeviceId,
                  normalizedX: 0.7,
                  normalizedY: 0.7,
                  emittedAtMs: clock.nowMs + 100,
                  label: '伴侣真涟漪',
                ),
              ],
              activeDanmaku: <CoViewDanmaku>[
                CoViewDanmaku(
                  danmakuId: 'dmk_spoof_me',
                  photoId: sharedAlbum.photos.first.id,
                  senderMemberId: pair.alice.myMemberId,
                  senderDeviceId: pair.bob.myDeviceId,
                  senderName: '林晚',
                  text: '冒充我说话',
                  emittedAtMs: clock.nowMs + 100,
                ),
                CoViewDanmaku(
                  danmakuId: 'dmk_legit_bob',
                  photoId: sharedAlbum.photos.first.id,
                  senderMemberId: pair.bob.myMemberId,
                  senderDeviceId: pair.bob.myDeviceId,
                  senderName: '陈屿',
                  text: '伴侣真实弹幕',
                  emittedAtMs: clock.nowMs + 100,
                ),
              ],
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final acceptedCoView = pair.alice.coViewState;
        expect(acceptedCoView, isNotNull);
        expect(
          acceptedCoView!.activeRipples.map((r) => r.rippleId),
          <String>['rip_legit_bob'],
        );
        expect(
          acceptedCoView.activeDanmaku.map((d) => d.danmakuId),
          <String>['dmk_legit_bob'],
        );
      },
    );

    test(
      '6. R2-NS-10：未到期伴侣密文胶囊调用 openPartnerTimeCapsuleAndSync(early: true) 返回 null 且绝不提前落盘明文元数据',
      () async {
        final clock = _ManualClock(1776060000000);
        final storageBox = <String, String>{};
        _installBasePlatformStubs(storageBox: storageBox);

        final hub = MockSyncRelayHub(nowMsProvider: clock.call);
        final pair = await _pairTwoStores(
          clock: clock,
          spaceId: 'space_r2_ns_10',
          attachRelay: true,
          hub: hub,
        );
        final libA = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final libB = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final ritualsA = RitualsStore();
        final ritualsB = RitualsStore();
        await libA.load();
        await libB.load();
        await ritualsA.load();
        await ritualsB.load();

        final bridgeA = CoupleLibraryBridge(
          libraryStore: libA,
          coupleSpaceStore: pair.alice,
          ritualsStore: ritualsA,
        );
        final bridgeB = CoupleLibraryBridge(
          libraryStore: libB,
          coupleSpaceStore: pair.bob,
          ritualsStore: ritualsB,
        );
        addTearDown(() {
          bridgeA.dispose();
          bridgeB.dispose();
          ritualsA.dispose();
          ritualsB.dispose();
          libA.dispose();
          libB.dispose();
          pair.alice.dispose();
          pair.bob.dispose();
          _clearBasePlatformStubs();
        });

        const secretBody = '绝密未到期胶囊正文_SECRET_BODY_R2_NS_10';
        const secretPhotoPath = 'assets/sample/secret_r2_ns_10.jpg';
        const secretVoiceName = 'vn_secret_r2_ns_10.m4a';
        final unlockAt = DateTime.fromMillisecondsSinceEpoch(
          clock.nowMs + const Duration(days: 7).inMilliseconds,
        );

        await bridgeA.deliverTimeCapsuleAndSync(
          title: '七日之约',
          body: secretBody,
          unlockAt: unlockAt,
          senderLabel: '林晚',
          attachedPhotoPaths: const <String>[secretPhotoPath],
          voiceNote: const VoiceNoteAttachment(
            voiceFileName: secretVoiceName,
            durationMs: 4500,
            waveformBars: <double>[0.3, 0.8, 0.4],
            recordedAtMs: 1776060000000,
          ),
        );
        await bridgeA.flushPendingBridgeTasks();
        await pair.alice.syncNow();
        await pair.bob.syncNow();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final capsuleId = ritualsA.timeCapsules
            .firstWhere((c) => c.title == '七日之约')
            .id;

        // 清空存储记录，专门审计 Bob 被拒提前启封后的 RitualsStore 内存与磁盘内容
        storageBox.clear();

        final blocked = await bridgeB.openPartnerTimeCapsuleAndSync(
          capsuleId,
          early: true,
          now: DateTime.fromMillisecondsSinceEpoch(clock.nowMs + 10000),
        );
        expect(blocked, isNull, reason: '未到期且禁提前启封胶囊必须直接返回 null');

        final bobCap = ritualsB.timeCapsuleById(capsuleId)!;
        expect(bobCap.canEarlyOpen, isFalse);
        expect(bobCap.isOpened, isFalse);
        expect(bobCap.body, isEmpty);
        expect(bobCap.attachedPhotoPaths, isEmpty);
        expect(bobCap.voiceNote, isNull);

        await Future<void>.delayed(const Duration(milliseconds: 20));
        final persistedAll = storageBox.values.join('\n');
        expect(persistedAll, isNot(contains(secretBody)));
        expect(persistedAll, isNot(contains(secretPhotoPath)));
        expect(persistedAll, isNot(contains(secretVoiceName)));

        // 到达启封时刻后，正常解密回写
        final opened = await bridgeB.openPartnerTimeCapsuleAndSync(
          capsuleId,
          now: unlockAt.add(const Duration(minutes: 1)),
        );
        expect(opened, isNotNull);
        expect(opened!.isOpened, isTrue);
        expect(opened.body, secretBody);
        expect(opened.attachedPhotoPaths, contains(secretPhotoPath));
        expect(opened.voiceNote?.voiceFileName, secretVoiceName);
      },
    );

    testWidgets(
      '7. R2-NS-07 & R2-FE-01：VaultStore 引用计数与不同实例 token 重叠 acquire/release 互不提前剥离 hasTransientScreenSecure',
      (tester) async {
        final secureLog = <Map<String, Object?>>[];
        _installBasePlatformStubs(vaultSecureLog: secureLog);

        final vaultStore = VaultStore(
          service: VaultService(channel: _kVaultChannel),
        );
        final libStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final interStore = MemoryInteractionStore(useDetailedStorage: false);
        await libStore.load();
        await interStore.load();
        addTearDown(() {
          vaultStore.dispose();
          libStore.dispose();
          interStore.dispose();
          _clearBasePlatformStubs();
        });

        // Part A (R2-NS-07): 同一 token 多次 acquire 按引用计数递减归零前不提前剥离
        expect(vaultStore.hasTransientScreenSecure, isFalse);
        await vaultStore.acquireTransientScreenSecure('same_tok');
        await vaultStore.acquireTransientScreenSecure('same_tok');
        expect(vaultStore.hasTransientScreenSecure, isTrue);
        await vaultStore.releaseTransientScreenSecure('same_tok');
        expect(
          vaultStore.hasTransientScreenSecure,
          isTrue,
          reason: '同 token 引用计数 2->1 不得提前关闭防截屏保护',
        );
        await vaultStore.releaseTransientScreenSecure('same_tok');
        expect(vaultStore.hasTransientScreenSecure, isFalse);

        // Part B (R2-NS-07): 两个不同实例 token 交叉 acquire/release 互不干扰
        await vaultStore.acquireTransientScreenSecure('inst_a');
        await vaultStore.acquireTransientScreenSecure('inst_b');
        await vaultStore.releaseTransientScreenSecure('inst_a');
        expect(
          vaultStore.hasTransientScreenSecure,
          isTrue,
          reason: '释放 inst_a 不得剥离仍在场的 inst_b',
        );
        await vaultStore.releaseTransientScreenSecure('inst_b');
        expect(vaultStore.hasTransientScreenSecure, isFalse);

        // Part C (R2-FE-01): 两个真实 VaultGatePage 实例重叠挂载再卸载旧实例，各自使用唯一实例 token
        secureLog.clear();
        final showFirst = ValueNotifier<bool>(true);
        final showSecond = ValueNotifier<bool>(false);
        addTearDown(() {
          showFirst.dispose();
          showSecond.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: VaultScope(
              notifier: vaultStore,
              child: AnimatedBuilder(
                animation: Listenable.merge(<Listenable>[showFirst, showSecond]),
                builder: (_, _) => Stack(
                  children: <Widget>[
                    if (showFirst.value)
                      VaultGatePage(
                        key: const ValueKey<String>('gate_instance_1'),
                        libraryStore: libStore,
                        interactionStore: interStore,
                        vaultStore: vaultStore,
                      ),
                    if (showSecond.value)
                      VaultGatePage(
                        key: const ValueKey<String>('gate_instance_2'),
                        libraryStore: libStore,
                        interactionStore: interStore,
                        vaultStore: vaultStore,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 60));
        expect(vaultStore.hasTransientScreenSecure, isTrue);

        // 推入第 2 个 VaultGatePage 实例重叠存活，再卸载第 1 个旧实例
        showSecond.value = true;
        await tester.pump(const Duration(milliseconds: 60));
        showFirst.value = false;
        await tester.pump(const Duration(milliseconds: 60));

        final acquiredTokens = secureLog
            .where((e) => e['method'] == 'acquireTransientScreenSecure')
            .map((e) => e['token']?.toString() ?? '')
            .where((t) => t.startsWith('vault_gate_'))
            .toSet();
        expect(
          acquiredTokens.length,
          greaterThanOrEqualTo(2),
          reason: '两个 VaultGatePage 实例必须生成不同的实例级防截屏 token',
        );
        expect(
          vaultStore.hasTransientScreenSecure,
          isTrue,
          reason: '旧 VaultGatePage dispose 后，前台新实例的防截屏保护绝不可被剥离',
        );

        // 清理 Widget 树验证归零释放
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 60));
        expect(vaultStore.hasTransientScreenSecure, isFalse);
      },
    );

    testWidgets(
      '8. R2-FE-02 & R1-U-01 & R2-FE-06：平板侧抽屉遇 PopScope 拦截弹回不卡死，且弹窗关闭动画期 ownedNotifiers 不提前释放',
      (tester) async {
        _installBasePlatformStubs();
        addTearDown(_clearBasePlatformStubs);

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
          ambientTintEnabled: false,
        );
        final canPopNotifier = ValueNotifier<bool>(false);
        addTearDown(canPopNotifier.dispose);

        late BuildContext hostContext;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: Builder(
              builder: (ctx) {
                hostContext = ctx;
                return const Scaffold(
                  key: Key('dual_audit_host_scaffold'),
                  body: Center(child: Text('宿主页完好')),
                );
              },
            ),
          ),
        );
        await tester.pump();

        // Part A (R1-U-01): 平板侧抽屉内嵌 PopScope(canPop: false)，右滑超阈值被拦截后自动弹回不卡死
        unawaited(
          showGalleryModalSheet<void>(
            context: hostContext,
            theme: theme,
            title: '侧抽屉拦截测试',
            presentation: GallerySheetPresentation.sideDrawer,
            builder: (_) => ValueListenableBuilder<bool>(
              valueListenable: canPopNotifier,
              builder: (_, allowPop, _) => PopScope(
                canPop: allowPop,
                child: const SizedBox(
                  height: 320,
                  child: Center(child: Text('抽屉正文内容')),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 320));

        final drawerFinder = find.byKey(
          const Key('gallery_modal_side_drawer_surface'),
        );
        expect(drawerFinder, findsOneWidget);
        final initialLeft = tester.getTopLeft(drawerFinder).dx;

        // 拖拽向右超过 28%（220dp）触发 maybePop，被 PopScope(canPop: false) 拦下并弹簧弹回原位
        await tester.drag(drawerFinder, const Offset(220, 0));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 400));

        expect(drawerFinder, findsOneWidget, reason: 'PopScope 拦截时抽屉不应关闭');
        expect(
          (tester.getTopLeft(drawerFinder).dx - initialLeft).abs(),
          lessThan(2.0),
          reason: '被 PopScope 拦截后侧抽屉必须弹回原位，不可卡死在半拖态',
        );

        // 解除拦截后再次右滑，验证 _dismissing 已正常复位可顺畅关闭
        canPopNotifier.value = true;
        await tester.pump();
        await tester.drag(drawerFinder, const Offset(240, 0));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(drawerFinder, findsNothing, reason: '放行后再次右滑应正常关闭侧抽屉');

        // Part B (R2-FE-02 & R2-FE-06): 弹窗退场动画期间读写 ownedNotifiers 零 Use-After-Dispose，且退场重点击关闭不误 pop 宿主页
        final ownedDismissible = ValueNotifier<bool>(true);
        final errors = await _captureFlutterErrors(() async {
          unawaited(
            showGalleryModalSheet<void>(
              context: hostContext,
              theme: theme,
              title: '退场生命周期测试',
              presentation: GallerySheetPresentation.dialog,
              dismissibleListenable: ownedDismissible,
              ownedNotifiers: <ChangeNotifier>[ownedDismissible],
              builder: (_) => const SizedBox(
                height: 180,
                child: Center(child: Text('弹窗正文')),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 320));

          final closeBtn = find.byKey(const Key('gallery_modal_close_btn'));
          expect(closeBtn, findsOneWidget);
          await tester.tap(closeBtn);
          // 处于 210~260ms 退场动画中段（60ms / 120ms）：此时路由已 pop 但子树未卸载完毕
          await tester.pump(const Duration(milliseconds: 60));
          ownedDismissible.value = false;
          // 退场期再次点关闭钮（应被 ModalRoute.isCurrent 守卫拦截，绝不误关宿主页）
          if (closeBtn.evaluate().isNotEmpty) {
            await tester.tap(closeBtn, warnIfMissed: false);
          }
          await tester.pump(const Duration(milliseconds: 60));
          ownedDismissible.value = true;

          // 等退场动画彻底结束并卸载子树
          await tester.pump(const Duration(milliseconds: 350));
        });

        expect(errors, isEmpty, reason: '退场动画期间读写 ownedNotifiers 不得触发 Use-After-Dispose');
        expect(find.byKey(const Key('dual_audit_host_scaffold')), findsOneWidget);
        expect(find.text('宿主页完好'), findsOneWidget);

        // 退场彻底卸载完成后，ownedNotifiers 已被宿主安全 dispose
        expect(
          () => ownedDismissible.addListener(() {}),
          throwsFlutterError,
          reason: '弹窗退场彻底卸载后 ownedNotifiers 必须已被正确释放防泄漏',
        );
      },
    );

    testWidgets(
      '9. R2-FE-03：LiquidPulloutMenu 几何路径全进度（p = 0.1..1.0）保持单一平滑连接无断裂、无异常',
      (tester) async {
        _installBasePlatformStubs();
        addTearDown(_clearBasePlatformStubs);

        // Part A: 纯几何路径全进度遍历（opensAbove true/false × 左/中/右锚点 × p = 0.10..1.00）
        const double knobRadius = 18.0;
        const double cardRadius = 24.0;
        final anchorConfigs = <({String label, Offset knob, Rect fullCard, bool opensAbove})>[
          (
            label: '右上角向下展开',
            knob: const Offset(352, 68),
            fullCard: const Rect.fromLTWH(130, 96, 240, 260),
            opensAbove: false,
          ),
          (
            label: '左上角向下展开',
            knob: const Offset(38, 68),
            fullCard: const Rect.fromLTWH(20, 96, 240, 260),
            opensAbove: false,
          ),
          (
            label: '居中向下展开',
            knob: const Offset(195, 68),
            fullCard: const Rect.fromLTWH(75, 96, 240, 260),
            opensAbove: false,
          ),
          (
            label: '右下角向上展开',
            knob: const Offset(352, 740),
            fullCard: const Rect.fromLTWH(130, 452, 240, 260),
            opensAbove: true,
          ),
          (
            label: '居中向上展开',
            knob: const Offset(195, 740),
            fullCard: const Rect.fromLTWH(75, 452, 240, 260),
            opensAbove: true,
          ),
        ];

        for (final cfg in anchorConfigs) {
          for (var step = 10; step <= 100; step += 5) {
            final double p = step / 100.0;
            // 复用 R2-FE-03 修正后的单锚点线性插值公式，保证全进度 horizontalAligned == true
            final double sx = ui.lerpDouble(0.20, 1.0, p)!.clamp(0.14, 1.04);
            final double sy = ui.lerpDouble(0.14, 1.0, p)!.clamp(0.10, 1.05);
            final double curW = cfg.fullCard.width * sx;
            final double curH = cfg.fullCard.height * sy;
            final double rawAnchorRatio =
                ((cfg.knob.dx - cfg.fullCard.left) /
                        math.max(1.0, cfg.fullCard.width))
                    .clamp(0.0, 1.0);
            final double curLeft = cfg.knob.dx - curW * rawAnchorRatio;
            final double curTop;
            if (cfg.opensAbove) {
              final double curBottom = ui.lerpDouble(
                cfg.knob.dy + knobRadius * 0.2,
                cfg.fullCard.bottom,
                p,
              )!;
              curTop = curBottom - curH;
            } else {
              curTop = ui.lerpDouble(
                cfg.knob.dy - knobRadius * 0.2,
                cfg.fullCard.top,
                p,
              )!;
            }
            final Rect animatedCard = Rect.fromLTWH(curLeft, curTop, curW, curH);

            final Path path = buildLiquidPulloutUnifiedPath(
              knobCenter: cfg.knob,
              knobRadius: knobRadius,
              cardRect: animatedCard,
              cardRadius: ui.lerpDouble(knobRadius, cardRadius, p)!,
              progress: p,
              opensAbove: cfg.opensAbove,
            );
            final Rect bounds = path.getBounds();
            expect(
              bounds.isFinite && !bounds.isEmpty,
              isTrue,
              reason: '${cfg.label} p=$p 路径外接矩形必须合法非空',
            );
            final metrics = path.computeMetrics().toList(growable: false);
            expect(
              metrics.length,
              1,
              reason: '${cfg.label} p=$p 必须为单一闭合连续液滴轮廓，严禁桥接断裂成两个独立子路径',
            );
            expect(metrics.single.length, greaterThan(knobRadius * 4.0));
          }
        }

        // Part B: 真实 showLiquidPulloutMenu 展开与收起逐帧动画渲染零异常
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
          ambientTintEnabled: false,
        );
        final anchorKey = GlobalKey();
        late BuildContext hostCtx;
        final errors = await _captureFlutterErrors(() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
              home: Builder(
                builder: (ctx) {
                  hostCtx = ctx;
                  return Scaffold(
                    body: Align(
                      alignment: Alignment.topRight,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 48, right: 16),
                        child: SizedBox(
                          key: anchorKey,
                          width: 36,
                          height: 36,
                          child: const DecoratedBox(
                            decoration: BoxDecoration(shape: BoxShape.circle),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          );
          await tester.pump();

          unawaited(
            showLiquidPulloutMenu<void>(
              context: hostCtx,
              theme: theme,
              anchorKey: anchorKey,
              actions: <LiquidPulloutMenuAction>[
                LiquidPulloutMenuAction(
                  icon: Icons.favorite_outline_rounded,
                  label: '收藏瞬间',
                  isPrimary: true,
                  onTap: () {},
                ),
                LiquidPulloutMenuAction(
                  icon: Icons.share_outlined,
                  label: '分享给伴侣',
                  isPrimary: true,
                  onTap: () {},
                ),
                LiquidPulloutMenuAction(
                  icon: Icons.delete_outline_rounded,
                  label: '移入回收站',
                  isDestructive: true,
                  onTap: () {},
                ),
              ],
            ),
          );
          // 以 20ms 步进采样全展开帧（覆盖 p = 0.1..1.0 过渡全周期）
          for (var i = 0; i < 18; i++) {
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(find.text('收藏瞬间'), findsOneWidget);
          Navigator.of(hostCtx).pop();
          for (var i = 0; i < 16; i++) {
            await tester.pump(const Duration(milliseconds: 20));
          }
        });
        expect(errors, isEmpty, reason: 'LiquidPulloutMenu 展开与收起全帧必须零异常');
      },
    );

    testWidgets(
      '10. R1-U-02 & R1-U-08 & R2-FE-05：胶囊编辑器横屏+240dp键盘零溢出、暗室 360×800 标题不截断、时光胶囊平板多列 1.5x 大字零溢出',
      (tester) async {
        final mockVaultItems = <VaultPhotoItem>[
          const VaultPhotoItem(
            id: 'vt_item_1',
            vaultFileName: 'vt_1.wyvm',
            originalAlbumId: 'alb_1',
            originalAlbumTitle: '海边夏夜',
            timeLabel: '20:10',
            caption: '私密胶片 1',
            addedAt: 1776000001000,
          ),
          const VaultPhotoItem(
            id: 'vt_item_2',
            vaultFileName: 'vt_2.wyvm',
            originalAlbumId: 'alb_1',
            originalAlbumTitle: '海边夏夜',
            timeLabel: '20:20',
            caption: '私密胶片 2',
            addedAt: 1776000002000,
          ),
        ];
        _installBasePlatformStubs(vaultItems: mockVaultItems);

        final libStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final interStore = MemoryInteractionStore(useDetailedStorage: false);
        final ritualsStore = RitualsStore();
        final vaultStore = VaultStore(
          service: VaultService(channel: _kVaultChannel),
        );
        await libStore.load();
        await interStore.load();
        await ritualsStore.load();
        await vaultStore.unlockWithPin('123456');

        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.view.resetViewInsets();
          vaultStore.dispose();
          ritualsStore.dispose();
          interStore.dispose();
          libStore.dispose();
          _clearBasePlatformStubs();
        });

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
          ambientTintEnabled: false,
        );

        // 10A (R1-U-02): 时光胶囊编辑器手机横屏 844×390 + 240dp 键盘零溢出
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(844, 390);
        tester.view.viewInsets = const FakeViewPadding(bottom: 240);

        late BuildContext editorHostCtx;
        final editorErrors = await _captureFlutterErrors(() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
              home: Builder(
                builder: (ctx) {
                  editorHostCtx = ctx;
                  return const Scaffold(body: SizedBox.expand());
                },
              ),
            ),
          );
          await tester.pump();
          unawaited(
            showTimeCapsuleEditorSheet(
              editorHostCtx,
              theme: theme,
              libraryStore: libStore,
              ritualsStore: ritualsStore,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(TextField), findsWidgets);
          await tester.enterText(
            find.byType(TextField).first,
            '横屏弹起 240dp 软键盘时依然顺畅书写零像素溢出。',
          );
          await tester.pump(const Duration(milliseconds: 120));
          Navigator.of(editorHostCtx).pop();
          await tester.pump(const Duration(milliseconds: 300));
        });
        expect(
          editorErrors,
          isEmpty,
          reason: 'R1-U-02 时光胶囊编辑器手机横屏 844×390 + 240dp 键盘必须零溢出: $editorErrors',
        );

        // 10B (R1-U-08): 隐私暗室 360×800 默认字号标题「隐私暗室」不截断且零溢出
        tester.view.viewInsets = FakeViewPadding.zero;
        tester.view.physicalSize = const Size(360, 800);
        final vaultErrors = await _captureFlutterErrors(() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
              home: VaultScope(
                notifier: vaultStore,
                child: MediaQuery(
                  data: const MediaQueryData(
                    size: Size(360, 800),
                    padding: EdgeInsets.only(top: 24, bottom: 16),
                    textScaler: TextScaler.noScaling,
                  ),
                  child: VaultHomePage(
                    libraryStore: libStore,
                    interactionStore: interStore,
                    vaultStore: vaultStore,
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 220));
        });
        expect(vaultErrors, isEmpty, reason: 'R1-U-08 暗室 360×800 必须零溢出');
        final titleFinder = find.text('隐私暗室');
        expect(titleFinder, findsOneWidget);
        final titleParagraph = tester.renderObject<RenderParagraph>(titleFinder);
        expect(
          titleParagraph.didExceedMaxLines,
          isFalse,
          reason: 'R1-U-08 暗室 360×800 默认字号顶栏「隐私暗室」绝不可被右侧按钮挤成省略号截断',
        );

        // 10C (R2-FE-05): 时光胶囊页平板多列（1280×800 与 800×700）× 1.5x 大字号零溢出
        final fixedNow = DateTime(2026, 7, 1, 12, 0);
        final opened1 = await ritualsStore.createTimeCapsule(
          title: '一周年海风长信与我们的约定',
          body: '那晚潮汐退去后的沙滩上，我们把未来十年的愿望写成一封长长的信。',
          senderLabel: '林晚写给陈屿',
          unlockAt: DateTime(2025, 6, 1),
          sealStyle: WaxSealStyle.crimsonSea,
          linkedAnniversaryTitle: '我们相恋一周年纪念日',
          libraryStore: libStore,
        );
        await ritualsStore.openTimeCapsule(opened1.id, libraryStore: libStore);
        final opened2 = await ritualsStore.createTimeCapsule(
          title: '雪夜围炉听雨手记',
          body: '窗外飘雪，屋里温着桂花酿，每一页都值得反复翻阅。',
          senderLabel: '陈屿写给林晚',
          unlockAt: DateTime(2025, 12, 24),
          sealStyle: WaxSealStyle.pineStar,
          linkedAnniversaryTitle: '初雪纪念日',
          libraryStore: libStore,
        );
        await ritualsStore.openTimeCapsule(opened2.id, libraryStore: libStore);
        await ritualsStore.createTimeCapsule(
          title: '写给明年夏天的未启封火漆信',
          body: '等待明年此时一起拆封。',
          senderLabel: '林晚',
          unlockAt: DateTime(2027, 7, 1),
          sealStyle: WaxSealStyle.amberHearts,
          linkedAnniversaryTitle: '二周年纪念日',
          libraryStore: libStore,
        );
        await ritualsStore.createTimeCapsule(
          title: '跨年零点倒计时封缄',
          body: '烟火升空的时候再拆开。',
          senderLabel: '陈屿',
          unlockAt: DateTime(2027, 1, 1),
          sealStyle: WaxSealStyle.crimsonSea,
          libraryStore: libStore,
        );

        for (final size in const <Size>[Size(1280, 800), Size(800, 700)]) {
          tester.view.physicalSize = size;
          final capsuleErrors = await _captureFlutterErrors(() async {
            await tester.pumpWidget(
              MaterialApp(
                theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: size,
                    padding: const EdgeInsets.only(top: 24, bottom: 20),
                    textScaler: const TextScaler.linear(1.5),
                  ),
                  child: TimeCapsulesPage(
                    theme: theme,
                    libraryStore: libStore,
                    ritualsStore: ritualsStore,
                    interactionStore: interStore,
                    clock: () => fixedNow,
                  ),
                ),
              ),
            );
            await tester.pump(const Duration(milliseconds: 280));
            // 切换第二个 Tab（已启封/待启封）确保两类多列 SliverGrid 卡片均完整渲染校验
            final openedTabFinder = find.textContaining('已启封');
            if (openedTabFinder.evaluate().isNotEmpty) {
              await tester.tap(openedTabFinder.first);
              await tester.pump(const Duration(milliseconds: 260));
            }
          });
          expect(
            capsuleErrors,
            isEmpty,
            reason: 'R2-FE-05 时光胶囊平板多列 $size @1.5x 大字号必须零溢出: $capsuleErrors',
          );
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
