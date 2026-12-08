import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/text_highlight_span.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/couple_match_triage_page.dart';
import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/couple_anniversary_sheet.dart';
import 'package:couple_photo_prototype/widgets/couple_postcard_exchange_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _ManualClock {
  _ManualClock();
  int nowMs = 1770000000000;
  int call() => nowMs;
  void advanceMs(int delta) => nowMs += delta;
}

AdaptivePhotoTheme _testTheme() => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: GalleryThemeId.warmPaper,
  ambientTintEnabled: false,
);

/// 确定性推进若干帧动画与微任务，避免含循环呼吸光效的页面在 `pumpAndSettle` 上永久挂起。
Future<void> _pumpUi(
  WidgetTester tester, {
  int steps = 6,
  Duration step = const Duration(milliseconds: 80),
}) async {
  await tester.pump();
  for (var i = 0; i < steps; i++) {
    await tester.pump(step);
  }
}

/// 统一设置逻辑视口尺寸（`devicePixelRatio = 1.0`），确保手机与平板断点精确命中且结束后自动复原。
void _setLogicalScreenSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#2A2220',
      secondaryHex: '#3A2E2B',
      highlightHex: '#DDA8B3',
      isLight: false,
    );

final Uint8List _kTransparentPng1x1 = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

PhotoItem _makePhoto(
  String id, {
  String assetPath = 'assets/images/sample.jpg',
  String caption = '海边落日',
  String location = '青岛',
  String dateLabel = '2026.05.20',
  String? sha256,
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: '18:30',
    dateLabel: dateLabel,
    caption: caption,
    aspectHint: 'portrait',
    location: location,
    createdAtMs: 1770000000000,
    takenAtMs: 1770000000000,
    takenTimeSource: 'manual',
    sha256: sha256,
  );
}

Future<
  ({
    CoupleSpaceStore alice,
    CoupleSpaceStore bob,
    MockSyncRelayHub hub,
    String sharedSpaceKeyMaterial,
  })
>
_createPairedStores(
  _ManualClock clock, {
  String spaceName = '我们的记忆空间',
  bool connectRelay = true,
  MethodChannel? aliceChannel,
  MethodChannel? bobChannel,
  bool enableDiskPersistence = false,
}) async {
  final hub = MockSyncRelayHub(nowMsProvider: clock.call);
  final alice = CoupleSpaceStore(
    initialMemberId: 'mem_alice',
    initialDeviceId: 'dev_alice_phone',
    initialDisplayName: '小晴',
    nowMsProvider: clock.call,
    syncChannel: aliceChannel,
    enableDiskPersistence: enableDiskPersistence,
    allowPureMemoryCryptoFallback: true,
  );
  final bob = CoupleSpaceStore(
    initialMemberId: 'mem_bob',
    initialDeviceId: 'dev_bob_tablet',
    initialDisplayName: '阿朗',
    nowMsProvider: clock.call,
    syncChannel: bobChannel,
    enableDiskPersistence: enableDiskPersistence,
    allowPureMemoryCryptoFallback: true,
  );
  final invite = await alice.createWaxPairingInvite(spaceName: spaceName);
  await bob.acceptWaxPairingInvite(invite, myDisplayName: '阿朗');
  final receipt = await bob.buildPartnerPairingReceiptAsync(
    challengeCode: invite.challengeCode,
  );
  await alice.completePairingWithReceiptAsync(receipt!);
  if (connectRelay) {
    await alice.connectTransport(hub.attachDevice(deviceId: alice.myDeviceId));
    await bob.connectTransport(hub.attachDevice(deviceId: bob.myDeviceId));
  }
  return (
    alice: alice,
    bob: bob,
    hub: hub,
    sharedSpaceKeyMaterial: invite.sharedSpaceKeyMaterial,
  );
}

/// R7 专用可控阻塞传输通道（支持精确在 `connect()` / `disconnect()` 内部挂起）。
class _BlockingLifecycleTransport implements CoupleSyncTransport {
  _BlockingLifecycleTransport({
    required this.transportId,
  });

  @override
  final String transportId;

  @override
  SyncTransportKind get kind => SyncTransportKind.webdav;

  final StreamController<SyncTransportConnectionState> _stateCtrl =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<SyncEnvelopeV1> _envCtrl =
      StreamController<SyncEnvelopeV1>.broadcast();
  final StreamController<CoViewState> _coViewCtrl =
      StreamController<CoViewState>.broadcast();
  final StreamController<SyncTransportTrafficEvent> _trafficCtrl =
      StreamController<SyncTransportTrafficEvent>.broadcast();
  final StreamController<List<SyncPeerPresence>> _peersCtrl =
      StreamController<List<SyncPeerPresence>>.broadcast();

  SyncTransportConnectionState _state =
      SyncTransportConnectionState.disconnected;
  SyncTransportConfig? _config;

  Completer<void>? connectEntered;
  Completer<void>? connectRelease;
  Completer<void>? disconnectEntered;
  Completer<void>? disconnectRelease;

  int connectCount = 0;
  int disconnectCount = 0;
  int pullCount = 0;
  bool disposed = false;

  void _setState(SyncTransportConnectionState next) {
    _state = next;
    if (!_stateCtrl.isClosed) {
      _stateCtrl.add(next);
    }
  }

  @override
  SyncTransportConnectionState get connectionState => _state;

  @override
  bool get isConfigured => _config != null;

  @override
  Stream<SyncTransportConnectionState> get connectionStateStream =>
      _stateCtrl.stream;

  @override
  Stream<SyncEnvelopeV1> get inboundEnvelopes => _envCtrl.stream;

  @override
  Stream<CoViewState> get inboundCoViewSignals => _coViewCtrl.stream;

  @override
  Stream<SyncTransportTrafficEvent> get trafficEvents => _trafficCtrl.stream;

  @override
  Stream<List<SyncPeerPresence>> get discoveredPeers => _peersCtrl.stream;

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    connectCount += 1;
    _config = config;
    _setState(SyncTransportConnectionState.connecting);
    if (connectEntered != null && !connectEntered!.isCompleted) {
      connectEntered!.complete();
    }
    if (connectRelease != null) {
      await connectRelease!.future;
    }
    if (disposed) return false;
    _setState(SyncTransportConnectionState.connected);
    return true;
  }

  @override
  Future<void> disconnect() async {
    disconnectCount += 1;
    if (disconnectEntered != null && !disconnectEntered!.isCompleted) {
      disconnectEntered!.complete();
    }
    if (disconnectRelease != null) {
      await disconnectRelease!.future;
    }
    _setState(SyncTransportConnectionState.disconnected);
  }

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) async {
    return SyncPushResult(
      accepted: true,
      acceptedCount: envelopes.length,
      bytesSent: envelopes.length * 64,
    );
  }

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    pullCount += 1;
    return SyncPullResult.empty(nextCursor: sinceCursor);
  }

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      bytesTransferred: encryptedBytes.length,
    );
  }

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async {
    return SyncBlobTransferResult.failure(
      blobHash: blobHash,
      tier: tier,
      errorCode: 'not_found',
    );
  }

  @override
  Future<bool> sendCoViewSignal(CoViewState state) async => true;

  @override
  Future<bool> checkHealth() async => _state.isReadyForTransfer;

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    _setState(SyncTransportConnectionState.disconnected);
    await _stateCtrl.close();
    await _envCtrl.close();
    await _coViewCtrl.close();
    await _trafficCtrl.close();
    await _peersCtrl.close();
  }
}

/// R8 专用内存直连 LAN 网格，让多个真实 `LanRealtimeTransport` 实例按协议原样收发 `sync_hello` 与加密信封帧。
class _InMemoryLanNode {
  _InMemoryLanNode({
    required this.deviceId,
    required this.channel,
    required this.host,
    required this.port,
    required this.events,
    required this.transport,
  });

  final String deviceId;
  final MethodChannel channel;
  final String host;
  final int port;
  final StreamController<Object?> events;
  final LanRealtimeTransport transport;
  final Set<String> connectedPeers = <String>{};
}

class _InMemoryLanMesh {
  _InMemoryLanMesh({required this.clock});

  final _ManualClock clock;
  final Map<String, _InMemoryLanNode> _nodes = <String, _InMemoryLanNode>{};
  int _nextHostOctet = 10;
  int sentFrameCount = 0;

  LanRealtimeTransport attachNode(String deviceId) {
    final host = '192.168.31.${_nextHostOctet++}';
    final port = 48720 + _nodes.length;
    final channel = MethodChannel('test/r8_lan_mesh_${deviceId}_$port');
    final events = StreamController<Object?>.broadcast();
    final transport = LanRealtimeTransport(
      channel: channel,
      eventStreamOverride: events.stream,
      nowMsProvider: clock.call,
      listenNativeEventChannel: true,
      autoConnectDiscoveredPeers: false,
    );
    final node = _InMemoryLanNode(
      deviceId: deviceId,
      channel: channel,
      host: host,
      port: port,
      events: events,
      transport: transport,
    );
    _nodes[deviceId] = node;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments is Map
              ? Map<Object?, Object?>.from(call.arguments as Map)
              : <Object?, Object?>{};
          switch (call.method) {
            case 'getLocalLanAddress':
              return <String, Object?>{
                'ok': true,
                'host': host,
                'port': port,
                'serverRunning': true,
              };
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{'ok': true, 'host': host, 'port': port};
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            case 'listDiscoveredPeers':
              return <String, Object?>{
                'ok': true,
                'running': true,
                'host': host,
                'port': port,
                'discoveredPeers': const <Object?>[],
              };
            case 'connectLanPeer':
              return <String, Object?>{'ok': true};
            case 'sendLanFrame':
              final rawBytes = args['payloadBytes'];
              final Uint8List? payloadBytes = rawBytes is Uint8List
                  ? rawBytes
                  : (rawBytes is List
                        ? Uint8List.fromList(rawBytes.cast<int>())
                        : null);
              if (payloadBytes == null || payloadBytes.isEmpty) {
                return <String, Object?>{'ok': false};
              }
              final explicitTarget = (args['peerId'] as String?)?.trim();
              final targets = <String>[
                if (explicitTarget != null && explicitTarget.isNotEmpty)
                  explicitTarget
                else
                  ...node.connectedPeers,
              ];
              var delivered = false;
              for (final targetId in targets) {
                final targetNode = _nodes[targetId];
                if (targetNode != null && !targetNode.events.isClosed) {
                  sentFrameCount += 1;
                  delivered = true;
                  scheduleMicrotask(() {
                    if (!targetNode.events.isClosed) {
                      targetNode.events.add(<String, Object?>{
                        'type': 'lan_frame',
                        'peerId': deviceId,
                        'payloadBytes': Uint8List.fromList(payloadBytes),
                      });
                    }
                  });
                }
              }
              return <String, Object?>{
                'ok': delivered,
                'bytesSent': payloadBytes.length,
              };
            default:
              return <String, Object?>{'ok': true};
          }
        });

    return transport;
  }

  void connectPair(String deviceA, String deviceB) {
    final a = _nodes[deviceA];
    final b = _nodes[deviceB];
    if (a == null || b == null) return;
    a.connectedPeers.add(deviceB);
    b.connectedPeers.add(deviceA);
    a.events.add(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': deviceB,
    });
    b.events.add(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': deviceA,
    });
  }

  Future<void> dispose() async {
    for (final node in _nodes.values) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(node.channel, null);
      await node.transport.dispose();
      await node.events.close();
    }
    _nodes.clear();
  }
}

/// R10 专用测试语音播放委托。
class _TestVoiceNoteDelegate implements VoiceNoteServiceDelegate {
  _TestVoiceNoteDelegate({this.playReturnValue = true});

  bool playReturnValue;
  int playCalls = 0;
  int stopCalls = 0;
  String? lastPlayedFileName;
  String? lastTargetKey;

  @override
  Future<bool> checkPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<({bool ok, String? errorCode})> startRecording({
    required String targetKey,
    required int maxDurationMs,
  }) async => (ok: true, errorCode: null);

  @override
  Future<({bool ok, VoiceNoteAttachment? note, String? errorCode})>
  stopRecording({required String authorLabel}) async =>
      (ok: false, note: null, errorCode: 'unused');

  @override
  Future<void> cancelRecording() async {}

  @override
  Future<bool> play(
    VoiceNoteAttachment note, {
    required String targetKey,
    int? startPositionMs,
    bool isVault = false,
    String? vaultId,
  }) async {
    playCalls += 1;
    lastPlayedFileName = note.voiceFileName;
    lastTargetKey = targetKey;
    return playReturnValue;
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(int positionMs) async {}

  @override
  Future<void> stopPlayback() async {
    stopCalls += 1;
  }

  @override
  Future<bool> deleteVoiceFile(String voiceFileName) async => true;

  @override
  Future<int> pruneOrphanVoiceFiles(Set<String> referencedFileNames) async => 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ===========================================================================
  // Group R6 · 安全纹章诚实范围与新入设备防误标已验真
  // ===========================================================================
  group('Group R6 · 安全纹章诚实范围与新入设备防误标已验真', () {
    test('R6-A-1: 相同身份公钥 + 不同活跃空间主密钥产出不同的 V2 纹章/校验码/承诺哈希', () {
      const spaceId = 'spc_r6_binding_001';
      const pubA = 'pub_alice_identity_key_alpha_001';
      const pubB = 'pub_bob_identity_key_beta_002';
      final key1 = base64UrlEncode(List<int>.generate(32, (i) => i + 1));
      final key2 = base64UrlEncode(List<int>.generate(32, (i) => i + 101));

      // V1 仅绑定身份公钥，与活跃空间主密钥无关
      final v1A = SyncCryptoHelper.deriveSafetyEmblems(
        spaceId: spaceId,
        publicKeyA: pubA,
        publicKeyB: pubB,
      );
      final v1B = SyncCryptoHelper.deriveSafetyEmblems(
        spaceId: spaceId,
        publicKeyA: pubB,
        publicKeyB: pubA,
      );
      expect(v1A.map((e) => e.code).toList(), v1B.map((e) => e.code).toList());

      // V2 强绑定空间主密钥：相同公钥顺序互换一致，但不同主密钥或不同版本必须产出不同结果
      final sealKey1 = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
        spaceId: spaceId,
        publicKeyA: pubA,
        publicKeyB: pubB,
        spaceKeyMaterialB64: key1,
        keyVersion: 1,
      );
      final sealKey1Swapped = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
        spaceId: spaceId,
        publicKeyA: pubB,
        publicKeyB: pubA,
        spaceKeyMaterialB64: key1,
        keyVersion: 1,
      );
      final sealKey2 = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
        spaceId: spaceId,
        publicKeyA: pubA,
        publicKeyB: pubB,
        spaceKeyMaterialB64: key2,
        keyVersion: 1,
      );
      final sealKey1V2 = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
        spaceId: spaceId,
        publicKeyA: pubA,
        publicKeyB: pubB,
        spaceKeyMaterialB64: key1,
        keyVersion: 2,
      );

      expect(sealKey1.scope, SafetyVerificationScope.identityAndSpaceKeyV2);
      expect(sealKey1.emblemIds.length, 4);
      expect(sealKey1.emblemIds.toSet().length, 4);
      expect(sealKey1.checkCode.length, 8);
      expect(sealKey1.commitmentHex.length, 32);

      // 双方公钥交换对称性
      expect(sealKey1.emblemIds, sealKey1Swapped.emblemIds);
      expect(sealKey1.checkCode, sealKey1Swapped.checkCode);
      expect(sealKey1.commitmentHex, sealKey1Swapped.commitmentHex);

      // 不同活跃空间主密钥：commitmentHex、checkCode、emblemIds 必须改变
      expect(sealKey1.commitmentHex, isNot(sealKey2.commitmentHex));
      expect(sealKey1.checkCode, isNot(sealKey2.checkCode));
      expect(
        sealKey1.emblemIds.join(','),
        isNot(sealKey2.emblemIds.join(',')),
      );

      // 不同 keyVersion 也必须改变承诺与纹章
      expect(sealKey1.commitmentHex, isNot(sealKey1V2.commitmentHex));
      expect(sealKey1.checkCode, isNot(sealKey1V2.checkCode));

      // 跨端固定测试向量校验（与 Android 原生 native_v11_r1_couple_sync_test.ps1 #48 字节级对齐）
      final crossPlatformKey = base64UrlEncode(List<int>.generate(32, (i) => i));
      final crossPlatformSeal = SyncCryptoHelper.deriveBoundSafetyEmblemsV2(
        spaceId: 'sp_vec_v2',
        publicKeyA: 'pk_alice_v2',
        publicKeyB: 'pk_bob_v2',
        spaceKeyMaterialB64: crossPlatformKey,
        keyVersion: 1,
      );
      expect(
        crossPlatformSeal.emblemIds,
        const <String>['spark', 'bell', 'pine', 'moon'],
      );
      expect(crossPlatformSeal.checkCode, 'BJQGTV9K');
      expect(crossPlatformSeal.formattedCheckCode, 'BJQG-TV9K');
      expect(
        crossPlatformSeal.commitmentHex,
        'c9b3ccb1bcf3fd4c5caf0d6d33f3fd5f',
      );
    });

    testWidgets(
      'R6-A-2: V1 仅身份公钥核验态下 Hub 展示 identity_only 徽章且绝不展示已验真徽章或夸大文案',
      (tester) async {
        final clock = _ManualClock();
        const v1OnlyChannel = MethodChannel('test/r6_v1_identity_only_sync');
        String? savedSnapshotJson;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(v1OnlyChannel, (call) async {
              switch (call.method) {
                case 'generateKeyPair':
                  return <String, Object?>{
                    'publicKeyB64': 'pub_r6_v1_alice_key',
                  };
                case 'getLocalLanAddress':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.1.20',
                    'port': 48720,
                  };
                case 'storeSpaceMasterKey':
                  return <String, Object?>{'ok': true};
                case 'saveCoupleSpaceSnapshot':
                  savedSnapshotJson = (call.arguments as Map)['json'] as String?;
                  return <String, Object?>{'ok': true};
                case 'loadCoupleSpaceSnapshot':
                  return <String, Object?>{
                    'exists': savedSnapshotJson != null,
                    'json': savedSnapshotJson ?? '',
                  };
                case 'loadSpaceMasterKey':
                  // 模拟原生仅持有 Keystore 句柄但未支持 deriveSafetyEmblems 且不回传明文
                  return <String, Object?>{'hasKey': true, 'keyBase64': ''};
                case 'deriveSafetyEmblems':
                  return <String, Object?>{'ok': false};
                case 'getExclusiveBindingLock':
                  return <String, Object?>{'locked': false, 'spaceIdHash': ''};
                default:
                  throw MissingPluginException('unmocked ${call.method}');
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(v1OnlyChannel, null);
        });

        final setup = (await tester.runAsync(() async {
          final paired = await _createPairedStores(
            clock,
            connectRelay: false,
            aliceChannel: v1OnlyChannel,
          );
          // 在主设备上完成 V1 仅身份公钥核验
          final v1Codes = paired.alice.space.safetyEmblems
              .map((e) => e.code)
              .toList(growable: false);
          expect(
            paired.alice.verifySafetyEmblems(
              v1Codes,
              verifiedScope: SafetyVerificationScope.identityOnlyV1,
            ),
            isTrue,
          );
          expect(
            paired.alice.space.safetyVerificationScope,
            SafetyVerificationScope.identityOnlyV1,
          );

          // 冷启恢复到仅原生句柄态（不暴露明文主密钥、原生不支持 V2 派生），确保界面走纯 V1 文案路径
          savedSnapshotJson = jsonEncode(
            paired.alice.exportPersistenceSnapshot(),
          );
          final v1Restored = CoupleSpaceStore(
            syncChannel: v1OnlyChannel,
            enableDiskPersistence: true,
            allowPureMemoryCryptoFallback: true,
            nowMsProvider: clock.call,
          );
          await v1Restored.load();
          return (
            alice: paired.alice,
            bob: paired.bob,
            v1Restored: v1Restored,
          );
        }))!;
        addTearDown(setup.alice.dispose);
        addTearDown(setup.bob.dispose);
        addTearDown(setup.v1Restored.dispose);
        final v1Restored = setup.v1Restored;

        _setLogicalScreenSize(tester, const Size(412, 915));

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: CoupleSpaceHubPage(
              store: v1Restored,
              theme: _testTheme(),
              nowMsProvider: clock.call,
            ),
          ),
        );
        await _pumpUi(tester);

        expect(
          find.byKey(const Key('hub_safety_identity_only_badge')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('hub_safety_verified_badge')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('hub_safety_reverify_badge')),
          findsNothing,
        );
        expect(find.textContaining('双端密钥指纹完全一致'), findsNothing);

        // 展开隐私与加密验证面板，确认描述文案诚实界定为仅身份公钥核验
        final toggleFinder = find.byKey(const Key('hub_privacy_verify_toggle'));
        await tester.ensureVisible(toggleFinder);
        await tester.tap(toggleFinder);
        await _pumpUi(tester);

        final descWidget = tester.widget<Text>(
          find.byKey(const Key('safety_verification_description')),
        );
        expect(descWidget.data, contains('仅基于双方身份公钥与空间 ID 派生'));
        expect(descWidget.data, contains('不代表已验证当前会话加密密钥'));
        expect(descWidget.data, isNot(contains('双端密钥指纹完全一致')));
      },
    );

    testWidgets(
      'R6-A-3: 密钥轮换/承诺不匹配时 Hub 展示 reverify 徽章与重验提示并允许重新核验落印',
      (tester) async {
        final clock = _ManualClock();
        const reverifyChannel = MethodChannel('test/r6_reverify_sync');
        String? savedSnapshotJson;
        var activeSpaceKeyMaterial = '';

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(reverifyChannel, (call) async {
              switch (call.method) {
                case 'generateKeyPair':
                  return <String, Object?>{
                    'publicKeyB64': 'pub_r6_reverify_alice',
                  };
                case 'getLocalLanAddress':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.1.21',
                    'port': 48720,
                  };
                case 'storeSpaceMasterKey':
                  return <String, Object?>{'ok': true};
                case 'saveCoupleSpaceSnapshot':
                  savedSnapshotJson = (call.arguments as Map)['json'] as String?;
                  return <String, Object?>{'ok': true};
                case 'loadCoupleSpaceSnapshot':
                  return <String, Object?>{
                    'exists': savedSnapshotJson != null,
                    'json': savedSnapshotJson ?? '',
                  };
                case 'loadSpaceMasterKey':
                  return <String, Object?>{
                    'hasKey': true,
                    'keyBase64': activeSpaceKeyMaterial,
                  };
                case 'deriveSafetyEmblems':
                  throw MissingPluginException('fallback to pure dart hkdf');
                case 'getExclusiveBindingLock':
                  return <String, Object?>{'locked': false, 'spaceIdHash': ''};
                default:
                  throw MissingPluginException('unmocked ${call.method}');
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(reverifyChannel, null);
        });

        final setup = (await tester.runAsync(() async {
          final paired = await _createPairedStores(
            clock,
            connectRelay: false,
            aliceChannel: reverifyChannel,
          );

          // 先完成旧密钥 V2 验真
          final oldSeal = await paired.alice.resolveActiveSafetySeal();
          expect(oldSeal, isNotNull);
          expect(
            paired.alice.verifySafetyEmblems(
              oldSeal!.emblemIds,
              verifiedScope: SafetyVerificationScope.identityAndSpaceKeyV2,
              verifiedKeyVersion: oldSeal.keyVersion,
              verifiedCommitmentHex: oldSeal.commitmentHex,
            ),
            isTrue,
          );

          // 模拟活跃空间密钥已轮换（替换为新 32B 主密钥，但快照仍保存旧 commitmentHex）
          activeSpaceKeyMaterial = base64UrlEncode(
            List<int>.generate(32, (i) => 200 - i),
          );
          savedSnapshotJson = jsonEncode(
            paired.alice.exportPersistenceSnapshot(),
          );

          final rotatedStore = CoupleSpaceStore(
            syncChannel: reverifyChannel,
            enableDiskPersistence: true,
            allowPureMemoryCryptoFallback: true,
            nowMsProvider: clock.call,
          );
          await rotatedStore.load();

          final newSeal = await rotatedStore.resolveActiveSafetySeal();
          expect(newSeal, isNotNull);
          expect(newSeal!.commitmentHex, isNot(oldSeal.commitmentHex));
          return (
            alice: paired.alice,
            bob: paired.bob,
            rotatedStore: rotatedStore,
            newSeal: newSeal,
          );
        }))!;
        addTearDown(setup.alice.dispose);
        addTearDown(setup.bob.dispose);
        addTearDown(setup.rotatedStore.dispose);
        final rotatedStore = setup.rotatedStore;
        final newSeal = setup.newSeal;

        _setLogicalScreenSize(tester, const Size(412, 915));

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: CoupleSpaceHubPage(
              store: rotatedStore,
              theme: _testTheme(),
              nowMsProvider: clock.call,
              requireExplicitEmblemCheckbox: true,
            ),
          ),
        );
        await _pumpUi(tester);

        // 顶部展示重验告警徽章，严禁再显示绿标已核验
        expect(
          find.byKey(const Key('hub_safety_reverify_badge')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('hub_safety_verified_badge')),
          findsNothing,
        );

        // 展开隐私与加密验证面板 -> 必须展示重验提示卡且允许重新核对落印
        final toggleFinder = find.byKey(const Key('hub_privacy_verify_toggle'));
        await tester.ensureVisible(toggleFinder);
        await tester.tap(toggleFinder);
        await _pumpUi(tester);

        expect(
          find.byKey(const Key('safety_verification_reverify_hint')),
          findsOneWidget,
        );

        final checkboxFinder = find.byKey(
          const Key('safety_emblem_confirm_checkbox'),
        );
        await tester.ensureVisible(checkboxFinder);
        await tester.tap(checkboxFinder);
        await _pumpUi(tester);

        final sealBtnFinder = find.byKey(const Key('wax_seal_hold_button'));
        await tester.ensureVisible(sealBtnFinder);
        final gesture = await tester.startGesture(
          tester.getCenter(sealBtnFinder),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 100));
        await gesture.up();
        await _pumpUi(tester);
        await tester.pump(const Duration(seconds: 4));

        // 重新落印后恢复最新 V2 验真态与新承诺哈希
        expect(rotatedStore.space.safetyVerified, isTrue);
        expect(
          rotatedStore.space.safetyVerificationScope,
          SafetyVerificationScope.identityAndSpaceKeyV2,
        );
        expect(
          rotatedStore.space.safetyVerificationCommitmentHex,
          newSeal.commitmentHex,
        );
        expect(
          find.byKey(const Key('hub_safety_verified_badge')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('hub_safety_reverify_badge')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('safety_verification_reverify_hint')),
          findsNothing,
        );
      },
    );

    test(
      'R6-B: 同账号新加入第二设备严格防虚标（未验真/旧版无sv/伪造承诺均保持unverified，仅真实匹配V2承诺才继承）',
      () async {
        final clock = _ManualClock();
        final paired = await _createPairedStores(clock, connectRelay: false);
        addTearDown(paired.alice.dispose);
        addTearDown(paired.bob.dispose);

        // 1) 主设备未验真时生成授权码 -> 新设备接入强制 safetyVerified == false / unverified
        expect(paired.alice.space.safetyVerified, isFalse);
        final unverifiedPayload = await paired.alice
            .createSameAccountDeviceAuthPayload();
        expect(unverifiedPayload, isNotNull);
        expect(unverifiedPayload!.safetyVerified, isFalse);
        expect(
          unverifiedPayload.safetyVerificationScope,
          SafetyVerificationScope.unverified,
        );

        final dev1 = CoupleSpaceStore(
          initialDeviceId: 'dev_alice_pad_1',
          nowMsProvider: clock.call,
        );
        addTearDown(dev1.dispose);
        await dev1.joinAsMyAdditionalDevice(
          SameAccountDeviceAuthPayload.tryParseQr(
            unverifiedPayload.toCompactQrString(),
          )!,
          deviceName: '小晴的平板1',
          formFactor: DeviceFormFactor.tablet,
        );
        expect(dev1.space.safetyVerified, isFalse);
        expect(
          dev1.space.safetyVerificationScope,
          SafetyVerificationScope.unverified,
        );
        expect(dev1.space.safetyVerificationCommitmentHex, isNull);

        // 2) 构造旧版无 sv/svs 字段的授权码 -> 新设备接入同样为 unverified
        final legacyCompact = <String, Object?>{
          's': unverifiedPayload.spaceId,
          'n': unverifiedPayload.spaceName,
          'm': unverifiedPayload.memberId,
          'u': unverifiedPayload.displayName,
          'k': unverifiedPayload.sharedSpaceKeyMaterial,
          'c': unverifiedPayload.createdAtMs,
          'e': unverifiedPayload.expiresAtMs,
          'no': 'legacy_nonce_no_sv_001',
          'mp': unverifiedPayload.memberPrimaryPublicKeyB64,
          'pm': unverifiedPayload.partnerMemberId,
          'pu': unverifiedPayload.partnerDisplayName,
          'pp': unverifiedPayload.partnerPublicKeyB64,
        };
        final legacyQr =
            '${SameAccountDeviceAuthPayload.qrSchemePrefix}'
            '${base64Url.encode(utf8.encode(jsonEncode(legacyCompact))).replaceAll('=', '')}';
        final parsedLegacy = SameAccountDeviceAuthPayload.tryParseQr(legacyQr);
        expect(parsedLegacy, isNotNull);
        expect(parsedLegacy!.safetyVerified, isFalse);
        expect(
          parsedLegacy.safetyVerificationScope,
          SafetyVerificationScope.unverified,
        );

        final dev2 = CoupleSpaceStore(
          initialDeviceId: 'dev_alice_pad_2',
          nowMsProvider: clock.call,
        );
        addTearDown(dev2.dispose);
        await dev2.joinAsMyAdditionalDevice(
          parsedLegacy,
          deviceName: '小晴的旧码平板',
          formFactor: DeviceFormFactor.tablet,
        );
        expect(dev2.space.safetyVerified, isFalse);
        expect(
          dev2.space.safetyVerificationScope,
          SafetyVerificationScope.unverified,
        );

        // 3) 主设备完成真实 V2 验真，再构造伪造不匹配 svc 的授权码 -> 新设备拒绝信任保持 unverified
        final realSeal = await paired.alice.resolveActiveSafetySeal();
        expect(realSeal, isNotNull);
        expect(
          paired.alice.verifySafetyEmblems(
            realSeal!.emblemIds,
            verifiedScope: SafetyVerificationScope.identityAndSpaceKeyV2,
            verifiedKeyVersion: realSeal.keyVersion,
            verifiedCommitmentHex: realSeal.commitmentHex,
          ),
          isTrue,
        );

        final verifiedPayload = await paired.alice
            .createSameAccountDeviceAuthPayload();
        expect(verifiedPayload, isNotNull);
        expect(verifiedPayload!.safetyVerified, isTrue);
        expect(
          verifiedPayload.safetyVerificationScope,
          SafetyVerificationScope.identityAndSpaceKeyV2,
        );
        expect(
          verifiedPayload.safetyVerificationCommitmentHex,
          realSeal.commitmentHex,
        );

        final forgedCommitment = realSeal.commitmentHex == 'f' * 32
            ? 'a' * 32
            : 'f' * 32;
        final forgedPayload = SameAccountDeviceAuthPayload(
          spaceId: verifiedPayload.spaceId,
          spaceName: verifiedPayload.spaceName,
          memberId: verifiedPayload.memberId,
          displayName: verifiedPayload.displayName,
          sharedSpaceKeyMaterial: verifiedPayload.sharedSpaceKeyMaterial,
          createdAtMs: verifiedPayload.createdAtMs,
          expiresAtMs: verifiedPayload.expiresAtMs,
          authNonce: 'forged_commitment_nonce_003',
          memberPrimaryPublicKeyB64: verifiedPayload.memberPrimaryPublicKeyB64,
          partnerMemberId: verifiedPayload.partnerMemberId,
          partnerDisplayName: verifiedPayload.partnerDisplayName,
          partnerPublicKeyB64: verifiedPayload.partnerPublicKeyB64,
          safetyVerified: true,
          safetyVerificationScope:
              SafetyVerificationScope.identityAndSpaceKeyV2,
          safetyVerificationKeyVersion: 1,
          safetyVerificationCommitmentHex: forgedCommitment,
        );
        final parsedForged = SameAccountDeviceAuthPayload.tryParseQr(
          forgedPayload.toCompactQrString(),
        )!;
        final dev3 = CoupleSpaceStore(
          initialDeviceId: 'dev_alice_pad_3',
          nowMsProvider: clock.call,
        );
        addTearDown(dev3.dispose);
        await dev3.joinAsMyAdditionalDevice(
          parsedForged,
          deviceName: '小晴的伪造码平板',
          formFactor: DeviceFormFactor.tablet,
        );
        expect(dev3.space.safetyVerified, isFalse);
        expect(
          dev3.space.safetyVerificationScope,
          SafetyVerificationScope.unverified,
        );
        expect(dev3.space.safetyVerificationCommitmentHex, isNull);

        // 4) 真实 V2 验真且承诺一致的授权码 -> 新设备本地重算一致才继承 V2 验真
        final parsedReal = SameAccountDeviceAuthPayload.tryParseQr(
          verifiedPayload.toCompactQrString(),
        )!;
        final dev4 = CoupleSpaceStore(
          initialDeviceId: 'dev_alice_pad_4',
          nowMsProvider: clock.call,
        );
        addTearDown(dev4.dispose);
        await dev4.joinAsMyAdditionalDevice(
          parsedReal,
          deviceName: '小晴的正版验真平板',
          formFactor: DeviceFormFactor.tablet,
        );
        expect(dev4.space.safetyVerified, isTrue);
        expect(
          dev4.space.safetyVerificationScope,
          SafetyVerificationScope.identityAndSpaceKeyV2,
        );
        expect(dev4.space.safetyVerificationKeyVersion, 1);
        expect(
          dev4.space.safetyVerificationCommitmentHex,
          realSeal.commitmentHex,
        );
      },
    );
  });

  // ===========================================================================
  // Group R7 · 快速退后台/回前台生命周期串行收敛
  // ===========================================================================
  group('Group R7 · 快速退后台/回前台生命周期串行收敛', () {
    test(
      'R7-A-1: pause 在 debugBeforePauseDisconnect 飞行中阻塞 -> 期间 resume -> 释放后前台必具可用连接',
      () async {
        final clock = _ManualClock();
        final paired = await _createPairedStores(clock, connectRelay: false);
        final store = paired.alice;
        addTearDown(store.dispose);
        addTearDown(paired.bob.dispose);

        final oldTransport = _BlockingLifecycleTransport(
          transportId: 'old_hook_t1',
        );
        final connected = await store.connectTransport(
          oldTransport,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
            webdavBaseUrl: 'https://dav.example.test/r7',
            webdavRootPath: '/withyou_sync',
          ),
        );
        expect(connected, isTrue);
        expect(store.activeTransport, same(oldTransport));
        expect(oldTransport.connectionState.isReadyForTransfer, isTrue);

        final enteredPauseHook = Completer<void>();
        final releasePauseHook = Completer<void>();
        store.debugBeforePauseDisconnect = () async {
          if (!enteredPauseHook.isCompleted) {
            enteredPauseHook.complete();
          }
          await releasePauseHook.future;
        };

        var factoryCreatedCount = 0;
        final factories = <SyncTransportKind, CoupleSyncTransport Function()>{
          SyncTransportKind.webdav: () {
            factoryCreatedCount += 1;
            return _BlockingLifecycleTransport(
              transportId: 'rebuilt_hook_t$factoryCreatedCount',
            );
          },
        };

        final pauseFuture = store.pauseTransportForBackground();
        await enteredPauseHook.future;

        // pause 尚在阻塞点时快速切回前台
        final resumeFuture = store.resumeTransportForForeground(factories);
        releasePauseHook.complete();

        await pauseFuture;
        final resumeOk = await resumeFuture;

        expect(resumeOk, isTrue);
        expect(store.activeTransport, isNotNull);
        expect(store.activeTransport!.connectionState.isReadyForTransfer, isTrue);
      },
    );

    test(
      'R7-A-2: pause 阻塞在 transport.disconnect() 内部 -> 期间 resume -> 释放后旧连接彻底释放、前台建连全新可用连接',
      () async {
        final clock = _ManualClock();
        final paired = await _createPairedStores(clock, connectRelay: false);
        final store = paired.alice;
        addTearDown(store.dispose);
        addTearDown(paired.bob.dispose);

        final oldTransport = _BlockingLifecycleTransport(
          transportId: 'old_disconnect_t1',
        );
        final disconnectEntered = Completer<void>();
        final disconnectRelease = Completer<void>();
        oldTransport.disconnectEntered = disconnectEntered;
        oldTransport.disconnectRelease = disconnectRelease;

        final connected = await store.connectTransport(
          oldTransport,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
            webdavBaseUrl: 'https://dav.example.test/r7_disconnect',
            webdavRootPath: '/withyou_sync',
          ),
        );
        expect(connected, isTrue);

        late _BlockingLifecycleTransport newTransport;
        var created = 0;
        final factories = <SyncTransportKind, CoupleSyncTransport Function()>{
          SyncTransportKind.webdav: () {
            created += 1;
            newTransport = _BlockingLifecycleTransport(
              transportId: 'fresh_foreground_t$created',
            );
            return newTransport;
          },
        };

        final pauseFuture = store.pauseTransportForBackground();
        await disconnectEntered.future;

        // 旧通道正在异步 disconnect 中途，快速切回前台
        final resumeFuture = store.resumeTransportForForeground(factories);
        disconnectRelease.complete();

        await pauseFuture;
        final resumeOk = await resumeFuture;

        expect(oldTransport.disconnectCount, 1);
        expect(oldTransport.disposed, isTrue);
        expect(
          oldTransport.connectionState,
          SyncTransportConnectionState.disconnected,
        );

        expect(created, 1);
        expect(resumeOk, isTrue);
        expect(store.activeTransport, isNotNull);
        expect(identical(store.activeTransport, oldTransport), isFalse);
        expect(identical(store.activeTransport, newTransport), isTrue);
        expect(store.activeTransport!.connectionState.isReadyForTransfer, isTrue);
      },
    );

    test(
      'R7-B: 反向竞态 resume 阻塞在 connect() 内部 -> 期间 pause -> 释放后最终收敛至断开态',
      () async {
        final clock = _ManualClock();
        final paired = await _createPairedStores(clock, connectRelay: false);
        final store = paired.alice;
        addTearDown(store.dispose);
        addTearDown(paired.bob.dispose);

        // 先建立再暂停一次以保留 savedTransportKind 与 meta，使当前处于后台断开态
        final seedTransport = _BlockingLifecycleTransport(
          transportId: 'seed_t0',
        );
        await store.connectTransport(
          seedTransport,
          configOverride: SyncTransportConfig(
            spaceId: store.space.spaceId,
            memberId: store.myMemberId,
            deviceId: store.myDeviceId,
            webdavBaseUrl: 'https://dav.example.test/r7_reverse',
            webdavRootPath: '/withyou_sync',
          ),
        );
        await store.pauseTransportForBackground();
        expect(store.activeTransport, isNull);

        final connectEntered = Completer<void>();
        final connectRelease = Completer<void>();
        final midConnectTransport = _BlockingLifecycleTransport(
          transportId: 'mid_connect_t2',
        )
          ..connectEntered = connectEntered
          ..connectRelease = connectRelease;

        final factories = <SyncTransportKind, CoupleSyncTransport Function()>{
          SyncTransportKind.webdav: () => midConnectTransport,
        };

        final resumeFuture = store.resumeTransportForForeground(factories);
        await connectEntered.future;

        // 在 resume 建连中途立刻再退后台
        final pauseFuture = store.pauseTransportForBackground();
        connectRelease.complete();

        final resumeOk = await resumeFuture;
        await pauseFuture;

        expect(resumeOk, isFalse);
        expect(store.activeTransport, isNull);
        expect(midConnectTransport.connectCount, 1);
        expect(midConnectTransport.disconnectCount, greaterThanOrEqualTo(1));
        expect(midConnectTransport.disposed, isTrue);
      },
    );
  });

  // ===========================================================================
  // Group R8 · LAN 冷启/大批量过滤检查点全量历史恢复与隐私隔离
  // ===========================================================================
  group('Group R8 · LAN 冷启/大批量过滤检查点全量历史恢复与隐私隔离', () {
    test(
      'R8-A: 主设备冷启清空内存归档并新增操作后，经真实 LAN sync_hello 过滤检查点向伴侣端全量无损恢复且隐私零泄露',
      () async {
        final clock = _ManualClock();
        const aliceSyncCh = MethodChannel('test/r8_alice_cold_sync');
        const bobWidgetCh = MethodChannel('test/r8_bob_rituals_widget');
        const bobStorageCh = MethodChannel('test/r8_bob_rituals_storage');
        String? persistedAliceJson;
        var savedSpaceKeyB64 = '';

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(aliceSyncCh, (call) async {
              switch (call.method) {
                case 'generateKeyPair':
                  return <String, Object?>{
                    'publicKeyB64': 'pub_r8_alice_identity',
                  };
                case 'getLocalLanAddress':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.31.10',
                    'port': 48720,
                  };
                case 'storeSpaceMasterKey':
                  return <String, Object?>{'ok': true};
                case 'saveCoupleSpaceSnapshot':
                  persistedAliceJson =
                      (call.arguments as Map)['json'] as String?;
                  return <String, Object?>{'ok': true};
                case 'loadCoupleSpaceSnapshot':
                  return <String, Object?>{
                    'exists': persistedAliceJson != null,
                    'json': persistedAliceJson ?? '',
                  };
                case 'loadSpaceMasterKey':
                  return <String, Object?>{
                    'hasKey': true,
                    'keyBase64': savedSpaceKeyB64,
                  };
                case 'encryptEnvelope':
                  final args = Map<Object?, Object?>.from(
                    call.arguments as Map,
                  );
                  final opsDecoded = jsonDecode(args['opsJson'] as String)
                      as List;
                  final ops = opsDecoded
                      .whereType<Map>()
                      .map((m) => SyncOp.fromJson(Map<String, dynamic>.from(m)))
                      .toList(growable: false);
                  final sealed = SyncCryptoHelper.sealOps(
                    envelopeId: args['envelopeId'] as String,
                    spaceId: args['spaceId'] as String,
                    senderMemberId: args['senderMemberId'] as String,
                    senderDeviceId: args['senderDeviceId'] as String,
                    keyVersion: (args['keyVersion'] as num).toInt(),
                    spaceKeyMaterial: savedSpaceKeyB64,
                    ops: ops,
                    sentAtMs: (args['sentAtMs'] as num).toInt(),
                  );
                  return sealed.toJson();
                case 'decryptEnvelope':
                  final args = Map<Object?, Object?>.from(
                    call.arguments as Map,
                  );
                  final env = SyncEnvelopeV1.fromJson(
                    Map<String, dynamic>.from(args['envelope'] as Map),
                  );
                  final opened = SyncCryptoHelper.openOps(
                    envelope: env,
                    spaceKeyMaterial: savedSpaceKeyB64,
                  );
                  return jsonEncode(
                    opened.map((e) => e.toJson()).toList(growable: false),
                  );
                case 'getExclusiveBindingLock':
                  return <String, Object?>{'locked': false, 'spaceIdHash': ''};
                default:
                  throw MissingPluginException('unmocked ${call.method}');
              }
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(bobWidgetCh, (_) async => true);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(bobStorageCh, (call) async {
              if (call.method == 'readDetailed') {
                return <String, Object?>{'ok': true, 'exists': false};
              }
              if (call.method == 'writeDetailed') {
                return <String, Object?>{'ok': true};
              }
              if (call.method == 'read') return null;
              return true;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(aliceSyncCh, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(bobWidgetCh, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(bobStorageCh, null);
        });

        final paired = await _createPairedStores(
          clock,
          connectRelay: false,
          aliceChannel: aliceSyncCh,
        );
        final alice = paired.alice;
        final bob = paired.bob;
        savedSpaceKeyB64 = paired.sharedSpaceKeyMaterial;
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);

        // 1) 在 A 上准备丰富历史数据 + 3 项隐私红线数据（此时未连线，全部离线累积在 A）
        clock.advanceMs(1000);
        await alice.configureAlbumCollab(
          albumId: 'alb_shared_trip',
          title: '海风旅行集',
          mode: AlbumCollabMode.equal,
          layer: SpaceIsolationLayer.shared,
        );
        clock.advanceMs(1000);
        await alice.addPhoto(
          photoId: 'ph_active_1',
          albumId: 'alb_shared_trip',
          sha256: SyncCryptoHelper.sha256Hex('active-photo-1'),
          caption: '栈桥晚风',
          location: '青岛',
          dateLabel: '2026.05.01',
        );
        clock.advanceMs(1000);
        await alice.addPhoto(
          photoId: 'ph_trashed_1',
          albumId: 'alb_shared_trip',
          sha256: SyncCryptoHelper.sha256Hex('trashed-photo-1'),
          caption: '误拍模糊照',
          location: '青岛',
          dateLabel: '2026.05.01',
        );
        clock.advanceMs(1000);
        await alice.requestTrashPhoto(
          photoId: 'ph_trashed_1',
          confirmedByBoth: true,
          reason: '画质模糊已移入共享回收站',
        );

        // 历史交换日记（含高亮与回执）
        clock.advanceMs(1000);
        await alice.appendExchangeDiary(
          photoId: 'ph_active_1',
          albumId: 'alb_shared_trip',
          text: '海风吹过栈桥的那一刻超级温柔',
        );
        final createdDiary = alice.mergeEngine
            .diaryEntriesForPhoto('ph_active_1')
            .single;
        clock.advanceMs(1000);
        await alice.updateExchangeDiaryHighlights(
          photoId: 'ph_active_1',
          albumId: 'alb_shared_trip',
          entryId: createdDiary.entryId,
          highlights: <TextHighlightSpan>[
            TextHighlightSpan(
              start: 0,
              end: 4,
              colorId: MorandiHighlightColor.driedRose.id,
              updatedAtMs: clock.call(),
            ),
          ],
        );
        clock.advanceMs(1000);
        await alice.acknowledgeDiaryReceipt(
          entryId: createdDiary.entryId,
          isListened: false,
        );

        // 双心点赞
        clock.advanceMs(1000);
        await alice.toggleDualHeart(photoId: 'ph_active_1', liked: true);

        // 角落图钉 + 已删图钉墓碑
        clock.advanceMs(1000);
        await alice.upsertPinNote(
          noteId: 'pin_keep_1',
          photoId: 'ph_active_1',
          albumId: 'alb_shared_trip',
          normalizedX: 0.35,
          normalizedY: 0.42,
          text: '这朵浪花真好看',
        );
        clock.advanceMs(1000);
        await alice.upsertPinNote(
          noteId: 'pin_del_1',
          photoId: 'ph_active_1',
          albumId: 'alb_shared_trip',
          normalizedX: 0.72,
          normalizedY: 0.61,
          text: '待删旧图钉',
        );
        clock.advanceMs(1000);
        await alice.deletePinNote(
          noteId: 'pin_del_1',
          photoId: 'ph_active_1',
          albumId: 'alb_shared_trip',
        );

        // 100 事打卡
        clock.advanceMs(1000);
        await alice.upsertBucketPerspective(
          bucketItemId: 'bucket_001',
          note: '一起看的第一场海上日出',
          moodTag: '心动',
          completed: true,
          linkedPhotoId: 'ph_active_1',
        );

        // 火漆时间胶囊
        clock.advanceMs(1000);
        await alice.deliverRemoteTimeCapsule(
          capsuleId: 'cap_r8_wax_1',
          title: '一周年悄悄信',
          unlockAtMs: clock.call() + 86400000 * 30,
          sealedCiphertextB64: base64Encode(utf8.encode('encrypted_letter')),
          sealStyle: 'crimson_sea',
          linkedAnniversaryTitle: '在一起',
        );

        // 纪念日
        clock.advanceMs(1000);
        await alice.submitCustomOp(
          SyncOp(
            opId: 'op_anniv_r8_1',
            spaceId: alice.space.spaceId,
            authorMemberId: alice.myMemberId,
            deviceId: alice.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: clock.call(),
              logicalCounter: 1,
              deviceId: alice.myDeviceId,
            ),
            type: SyncOpType.spaceMetaUpdate,
            entityId: alice.space.spaceId,
            layer: SpaceIsolationLayer.shared,
            payload: const <String, Object?>{
              'primaryAnniversaryDate': '2025.05.20',
              'anniversaries': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'anniv_r8_main',
                  'title': '在一起',
                  'date': '2025.05.20',
                  'repeatYearly': true,
                  'isPrimary': true,
                },
              ],
            },
          ),
        );

        // 隐私红线项 1：personal 私享相册与照片
        clock.advanceMs(1000);
        await alice.configureAlbumCollab(
          albumId: 'alb_personal_secret',
          title: '私享日记本',
          mode: AlbumCollabMode.equal,
          layer: SpaceIsolationLayer.personal,
        );
        clock.advanceMs(1000);
        await alice.addPhoto(
          photoId: 'ph_personal_secret_1',
          albumId: 'alb_personal_secret',
          sha256: SyncCryptoHelper.sha256Hex('personal-secret-1'),
          caption: '仅我可见的私享照',
          layerOverride: SpaceIsolationLayer.personal,
        );

        // 隐私红线项 2：未揭晓 surpriseDraft 惊喜草稿相册与照片
        clock.advanceMs(1000);
        await alice.configureAlbumCollab(
          albumId: 'alb_surprise_unrevealed',
          title: '生日秘密惊喜',
          mode: AlbumCollabMode.surpriseBox,
          layer: SpaceIsolationLayer.surpriseDraft,
          surpriseTeaserTitle: '礼物准备中',
        );
        clock.advanceMs(1000);
        await alice.addPhoto(
          photoId: 'ph_surprise_secret_1',
          albumId: 'alb_surprise_unrevealed',
          sha256: SyncCryptoHelper.sha256Hex('surprise-secret-1'),
          caption: '偷偷挑好的戒指',
          layerOverride: SpaceIsolationLayer.surpriseDraft,
        );

        // 隐私红线项 3：A 本人标记为「仅在我这里隐藏」的共享照
        clock.advanceMs(1000);
        await alice.addPhoto(
          photoId: 'ph_hidden_by_a',
          albumId: 'alb_shared_trip',
          sha256: SyncCryptoHelper.sha256Hex('hidden-by-a-1'),
          caption: '抓拍丑照但对伴侣保留',
        );
        clock.advanceMs(1000);
        await alice.hidePhotoForMeOnly(
          photoId: 'ph_hidden_by_a',
          hidden: true,
        );

        // 2) 模拟 A 冷启重建（历史操作已过出队期，清空内存 _sharedOpArchive 与 pendingOutboundOps）
        //    再刻意追加 1 条新操作，彻底证明全量历史恢复依赖过滤检查点而非 archive.isEmpty 或 pending 队列！
        final coldSnap = alice.exportPersistenceSnapshot();
        coldSnap['pendingOutboundOps'] = const <Object?>[];
        persistedAliceJson = jsonEncode(coldSnap);
        final aliceCold = CoupleSpaceStore(
          syncChannel: aliceSyncCh,
          enableDiskPersistence: true,
          allowPureMemoryCryptoFallback: true,
          nowMsProvider: clock.call,
        );
        addTearDown(aliceCold.dispose);
        await aliceCold.load();
        expect(aliceCold.isPaired, isTrue);
        expect(aliceCold.pendingOfflineOpCount, 0);

        clock.advanceMs(1000);
        await aliceCold.addPhoto(
          photoId: 'ph_after_cold_1',
          albumId: 'alb_shared_trip',
          sha256: SyncCryptoHelper.sha256Hex('after-cold-photo-1'),
          caption: '冷启后新增照片',
        );

        // 3) 在 B（伴侣端）挂接完整三大本地 Store + CoupleLibraryBridge
        final bobLibrary = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final bobInteractions = MemoryInteractionStore(
          useDetailedStorage: false,
        );
        final bobRituals = RitualsStore(
          storageChannel: bobStorageCh,
          widgetChannel: bobWidgetCh,
        );
        final bobBridge = CoupleLibraryBridge(
          libraryStore: bobLibrary,
          coupleSpaceStore: bob,
          interactionStore: bobInteractions,
          ritualsStore: bobRituals,
        );
        addTearDown(() {
          bobBridge.dispose();
          bobRituals.dispose();
          bobInteractions.dispose();
          bobLibrary.dispose();
        });

        // 4) 经真实 LanRealtimeTransport 内存网格直连并触发 supportsFilteredCheckpoint: true 握手
        final mesh = _InMemoryLanMesh(clock: clock);
        addTearDown(mesh.dispose);
        final aliceLan = mesh.attachNode(aliceCold.myDeviceId);
        final bobLan = mesh.attachNode(bob.myDeviceId);

        await aliceCold.connectTransport(aliceLan);
        await bob.connectTransport(bobLan);
        mesh.connectPair(aliceCold.myDeviceId, bob.myDeviceId);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final sentHello = await bobLan.sendSyncHello(
          knownOpIds: const <String>{},
          targetPeerId: aliceCold.myDeviceId,
          stateDigest: bob.mergeEngine.computeDeterministicDigest(),
          supportsFilteredCheckpoint: true,
        );
        expect(sentHello, isTrue);

        // 等待异步微任务与过滤检查点合入、Bridge 物化完成
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
          if (bob.mergeEngine.photos.containsKey('ph_after_cold_1') &&
              bobLibrary.trashItems.any((t) => t.photo?.id == 'ph_trashed_1') &&
              bobRituals.bucketList.completions.containsKey('bucket_001')) {
            break;
          }
        }

        // 5) 断言伴侣端 B 完整恢复所有历史实体
        expect(bob.mergeEngine.albums.containsKey('alb_shared_trip'), isTrue);
        final bobSharedAlbum = bobLibrary.albums.firstWhere(
          (a) => a.albumId == 'alb_shared_trip',
        );
        final activePhotoIds = bobSharedAlbum.photos.map((p) => p.id).toSet();
        expect(activePhotoIds, contains('ph_active_1'));
        expect(activePhotoIds, contains('ph_after_cold_1'));
        expect(activePhotoIds, contains('ph_hidden_by_a'));

        // 核心红线：已软删照片在活跃相册 0 份、共享回收站严格 1 份！
        expect(activePhotoIds.contains('ph_trashed_1'), isFalse);
        expect(
          bobLibrary.trashItems
              .where((t) => t.photo?.id == 'ph_trashed_1')
              .length,
          1,
        );
        expect(bob.mergeEngine.photos['ph_trashed_1']?.isTrashed, isTrue);
        expect(bob.mergeEngine.trashBin.containsKey('ph_trashed_1'), isTrue);

        // 交换日记 + 莫兰迪高亮 + 已阅回执
        final bobDiaries = bob.mergeEngine.diaryEntriesForPhoto('ph_active_1');
        expect(bobDiaries.length, 1);
        expect(bobDiaries.single.text, '海风吹过栈桥的那一刻超级温柔');
        expect(bobDiaries.single.highlights.length, 1);
        expect(
          bobDiaries.single.highlights.single.colorId,
          MorandiHighlightColor.driedRose.id,
        );
        expect(bobDiaries.single.isReadBy(aliceCold.myMemberId), isTrue);

        // 双心点赞
        expect(
          bob.mergeEngine.likedMemberIdsFor('ph_active_1'),
          contains(aliceCold.myMemberId),
        );

        // 角落图钉与已删图钉墓碑
        final keepPin = bob.mergeEngine.pinNotes['pin_keep_1'];
        final deletedPin = bob.mergeEngine.pinNotes['pin_del_1'];
        expect(keepPin, isNotNull);
        expect(keepPin!.isDeleted, isFalse);
        expect(keepPin.text, '这朵浪花真好看');
        expect(deletedPin, isNotNull);
        expect(deletedPin!.isDeleted, isTrue);

        // 100 事打卡、火漆胶囊与纪念日
        expect(
          bob.mergeEngine.bucketRecords['bucket_001']?.completedByMemberIds,
          contains(aliceCold.myMemberId),
        );
        expect(
          bobRituals.bucketList.completions.containsKey('bucket_001'),
          isTrue,
        );
        expect(bob.mergeEngine.capsules.containsKey('cap_r8_wax_1'), isTrue);
        expect(
          bobRituals.state.timeCapsules.any((c) => c['id'] == 'cap_r8_wax_1'),
          isTrue,
        );
        expect(bob.mergeEngine.primaryAnniversaryDateSnapshot, '2025.05.20');
        expect(
          bobLibrary.anniversaries.any((a) => a.title == '在一起'),
          isTrue,
        );

        // 6) 断言隐私红线 0 泄露
        expect(
          bob.mergeEngine.albums.containsKey('alb_personal_secret'),
          isFalse,
        );
        expect(
          bob.mergeEngine.photos.containsKey('ph_personal_secret_1'),
          isFalse,
        );
        expect(
          bobLibrary.albums.any((a) => a.albumId == 'alb_personal_secret'),
          isFalse,
        );

        expect(
          bob.mergeEngine.albums.containsKey('alb_surprise_unrevealed'),
          isFalse,
        );
        expect(
          bob.mergeEngine.photos.containsKey('ph_surprise_secret_1'),
          isFalse,
        );
        expect(
          bobLibrary.albums.any((a) => a.albumId == 'alb_surprise_unrevealed'),
          isFalse,
        );

        // A 的「仅我隐藏」标记绝不泄露给伴侣 B
        expect(
          bob.mergeEngine.photos['ph_hidden_by_a']?.hiddenByMemberIds,
          isEmpty,
        );
      },
    );

    test(
      'R8-B: 同账号第二设备通过过滤检查点可恢复本人隐藏态，且伴侣检查点绝不覆写本机已有的本人点赞与隐藏态',
      () async {
        final clock = _ManualClock();
        final paired = await _createPairedStores(clock, connectRelay: false);
        final alice = paired.alice;
        final bob = paired.bob;
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);

        await alice.configureAlbumCollab(
          albumId: 'alb_r8b',
          title: '日常相册',
          mode: AlbumCollabMode.equal,
          layer: SpaceIsolationLayer.shared,
        );
        await alice.addPhoto(
          photoId: 'ph_shared_common',
          albumId: 'alb_r8b',
          sha256: SyncCryptoHelper.sha256Hex('r8b-common'),
          caption: '共享照片',
        );
        await alice.hidePhotoForMeOnly(
          photoId: 'ph_shared_common',
          hidden: true,
        );
        await alice.toggleDualHeart(photoId: 'ph_shared_common', liked: true);

        // 1) 同账号第二设备 alicePad 加入后与 alice 经 LAN 握手 -> 可恢复 Alice 本人隐藏态
        final authPayload = await alice.createSameAccountDeviceAuthPayload();
        expect(authPayload, isNotNull);
        final alicePad = CoupleSpaceStore(
          initialDeviceId: 'dev_alice_pad_r8b',
          nowMsProvider: clock.call,
        );
        addTearDown(alicePad.dispose);
        await alicePad.joinAsMyAdditionalDevice(
          authPayload!,
          deviceName: '小晴的平板',
          formFactor: DeviceFormFactor.tablet,
        );
        // 在主设备也登记第二设备（模拟已同步 deviceAnnounce）
        alice.addMyAdditionalDevice(
          deviceName: '小晴的平板',
          formFactor: DeviceFormFactor.tablet,
          deviceId: alicePad.myDeviceId,
        );

        final mesh = _InMemoryLanMesh(clock: clock);
        addTearDown(mesh.dispose);
        final aliceLan = mesh.attachNode(alice.myDeviceId);
        final padLan = mesh.attachNode(alicePad.myDeviceId);
        final bobLan = mesh.attachNode(bob.myDeviceId);

        await alice.connectTransport(aliceLan);
        await alicePad.connectTransport(padLan);
        mesh.connectPair(alice.myDeviceId, alicePad.myDeviceId);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        await padLan.sendSyncHello(
          knownOpIds: const <String>{},
          targetPeerId: alice.myDeviceId,
          supportsFilteredCheckpoint: true,
        );
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
          if (alicePad.mergeEngine.photos.containsKey('ph_shared_common')) {
            break;
          }
        }
        expect(
          alicePad.mergeEngine.photos['ph_shared_common']?.hiddenByMemberIds,
          contains(alice.myMemberId),
        );

        // 2) 伴侣 B 预先持有自己对 ph_shared_common 的本人点赞和本人隐藏态
        await bob.configureAlbumCollab(
          albumId: 'alb_r8b',
          title: '日常相册',
          mode: AlbumCollabMode.equal,
          layer: SpaceIsolationLayer.shared,
        );
        await bob.addPhoto(
          photoId: 'ph_shared_common',
          albumId: 'alb_r8b',
          sha256: SyncCryptoHelper.sha256Hex('r8b-common'),
          caption: '共享照片',
        );
        await bob.toggleDualHeart(photoId: 'ph_shared_common', liked: true);
        await bob.hidePhotoForMeOnly(
          photoId: 'ph_shared_common',
          hidden: true,
        );

        // 令 Alice 晚于 Bob 再发一条更新，然后向 Bob 推送过滤检查点
        clock.advanceMs(5000);
        await alice.updatePhotoField(
          photoId: 'ph_shared_common',
          field: 'caption',
          value: '海风更新版配文',
        );

        await bob.connectTransport(bobLan);
        mesh.connectPair(alice.myDeviceId, bob.myDeviceId);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        await bobLan.sendSyncHello(
          knownOpIds: const <String>{},
          targetPeerId: alice.myDeviceId,
          supportsFilteredCheckpoint: true,
        );
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
          if (bob.mergeEngine.photos['ph_shared_common']?.caption ==
              '海风更新版配文') {
            break;
          }
        }

        // Bob 收到 Alice 的最新配文与 Alice 的点赞，但 Bob 本人的点赞与本人隐藏态绝不被伴侣检查点覆盖！
        final mergedOnBob = bob.mergeEngine.photos['ph_shared_common']!;
        expect(mergedOnBob.caption, '海风更新版配文');
        expect(mergedOnBob.likedByMemberIds, contains(bob.myMemberId));
        expect(mergedOnBob.likedByMemberIds, contains(alice.myMemberId));
        expect(mergedOnBob.hiddenByMemberIds, contains(bob.myMemberId));
        expect(
          mergedOnBob.hiddenByMemberIds.contains(alice.myMemberId),
          isFalse,
        );
      },
    );
  });

  // ===========================================================================
  // Group R9 · Match Triage 本地写盘失败回滚、空选集阻断与重试成功
  // ===========================================================================
  group('Group R9 · Match Triage 本地写盘失败回滚、空选集阻断与重试成功', () {
    test(
      'R9-A: AlbumLibraryStore.createAlbumAndFlush 写盘失败精确回滚无脏相册与脏分类，修复后重试仅生成 1 本',
      () async {
        const storageChannel = MethodChannel('couple_photo_prototype/storage');
        var failDiskWrites = true;
        var writeAttempts = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, (call) async {
              switch (call.method) {
                case 'readDetailed':
                  return <String, Object?>{'ok': true, 'exists': false};
                case 'read':
                  return null;
                case 'writeDetailed':
                  writeAttempts += 1;
                  if (failDiskWrites) {
                    return <String, Object?>{
                      'ok': false,
                      'errorCode': 'disk_full',
                    };
                  }
                  return <String, Object?>{'ok': true};
                case 'write':
                  writeAttempts += 1;
                  if (failDiskWrites) {
                    throw PlatformException(
                      code: 'IO_ERROR',
                      message: 'disk full',
                    );
                  }
                  return true;
                default:
                  return true;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(storageChannel, null);
        });

        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        addTearDown(libraryStore.dispose);
        await libraryStore.load();

        final initialAlbumCount = libraryStore.albums.length;
        final initialCategories = List<String>.of(libraryStore.categories);
        const newCategory = '默契精选专属分类';

        // 写盘故障时必须抛错并彻底回滚
        await expectLater(
          () => libraryStore.createAlbumAndFlush(
            title: '青岛默契精选',
            subtitle: '双人挑图精选',
            category: newCategory,
            initialPhotos: <PhotoItem>[
              _makePhoto('r9a_p1', sha256: '1' * 64),
              _makePhoto('r9a_p2', sha256: '2' * 64),
            ],
          ),
          throwsA(isA<StateError>()),
        );

        expect(writeAttempts, greaterThanOrEqualTo(1));
        expect(libraryStore.albums.length, initialAlbumCount);
        expect(
          libraryStore.albums.any((a) => a.title == '青岛默契精选'),
          isFalse,
        );
        expect(libraryStore.categories, initialCategories);
        expect(libraryStore.categories.contains(newCategory), isFalse);

        // 修复存储后重试成功，且仅生成 1 本相册
        failDiskWrites = false;
        final created = await libraryStore.createAlbumAndFlush(
          title: '青岛默契精选',
          subtitle: '双人挑图精选',
          category: newCategory,
          initialPhotos: <PhotoItem>[
            _makePhoto('r9a_p1', sha256: '1' * 64),
            _makePhoto('r9a_p2', sha256: '2' * 64),
          ],
        );

        expect(created.title, '青岛默契精选');
        expect(created.photos.length, 2);
        expect(libraryStore.albums.length, initialAlbumCount + 1);
        expect(
          libraryStore.albums.where((a) => a.title == '青岛默契精选').length,
          1,
        );
        expect(libraryStore.categories.contains(newCategory), isTrue);
      },
    );

    testWidgets(
      'R9-B-1: Match Triage 自定义回调返回失败时不锁定且提示失败，解除故障重试后真实完成并展示张数',
      (tester) async {
        final clock = _ManualClock();
        final paired = (await tester.runAsync(() async {
          final p = await _createPairedStores(clock, connectRelay: true);
          await p.alice.createCoTriageSession(
            sessionId: 'tri_r9_cb',
            albumId: 'alb_r9_cb',
            photoIds: const <String>['r9_p1', 'r9_p2'],
          );
          await p.bob.syncNow();
          await p.alice.castCoTriageVote(
            sessionId: 'tri_r9_cb',
            photoId: 'r9_p1',
            vote: CoTriageVote.keep,
            albumId: 'alb_r9_cb',
          );
          await p.alice.castCoTriageVote(
            sessionId: 'tri_r9_cb',
            photoId: 'r9_p2',
            vote: CoTriageVote.superLike,
            albumId: 'alb_r9_cb',
          );
          await p.bob.castCoTriageVote(
            sessionId: 'tri_r9_cb',
            photoId: 'r9_p1',
            vote: CoTriageVote.keep,
            albumId: 'alb_r9_cb',
          );
          await p.bob.castCoTriageVote(
            sessionId: 'tri_r9_cb',
            photoId: 'r9_p2',
            vote: CoTriageVote.keep,
            albumId: 'alb_r9_cb',
          );
          await p.alice.syncNow();
          return p;
        }))!;
        addTearDown(paired.alice.dispose);
        addTearDown(paired.bob.dispose);

        var shouldFail = true;
        var createCalls = 0;

        _setLogicalScreenSize(tester, const Size(412, 915));

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: CoupleMatchTriagePage(
              store: paired.alice,
              theme: _testTheme(),
              albumId: 'alb_r9_cb',
              albumTitle: '海边周末',
              initialSessionId: 'tri_r9_cb',
              photoPreviewBuilder: (ctx, pid) =>
                  ColoredBox(color: const Color(0xFF332D2B), child: Text(pid)),
              onCreateMatchedAlbum: (ids) async {
                createCalls += 1;
                if (shouldFail) {
                  return const MatchTriageAlbumCreateResult(
                    savedCount: 0,
                    errorMessage: '本地磁盘空间不足，请稍后重试',
                  );
                }
                return MatchTriageAlbumCreateResult(
                  savedCount: ids.length,
                  albumTitle: '海边周末 · 默契精选',
                );
              },
            ),
          ),
        );
        await _pumpUi(tester);

        final createBtn = find.byKey(
          const Key('triage_create_matched_album_btn'),
        );
        await tester.scrollUntilVisible(
          createBtn,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(createBtn);
        await _pumpUi(tester);

        expect(createCalls, 1);
        expect(find.textContaining('本地磁盘空间不足'), findsOneWidget);
        expect(find.text('一键新建精选相册'), findsOneWidget);
        expect(find.text('已新建精选相册'), findsNothing);

        // 等待上一条 Toast 淡出
        await tester.pump(const Duration(seconds: 4));

        // 解除失败后再次点击同一按钮重试
        shouldFail = false;
        await tester.ensureVisible(createBtn);
        await tester.tap(createBtn);
        await _pumpUi(tester);

        expect(createCalls, 2);
        expect(
          find.textContaining('已新建精选相册《海边周末 · 默契精选》（2 张）'),
          findsOneWidget,
        );
        expect(find.text('已新建精选相册'), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'R9-B-2 & R9-B-3: Match Triage bridge fallback 空选集阻断与写盘失败可重试，解除故障后真实落盘成功',
      (tester) async {
        const storageChannel = MethodChannel('couple_photo_prototype/storage');
        var failDiskWrites = true;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, (call) async {
              switch (call.method) {
                case 'readDetailed':
                  return <String, Object?>{'ok': true, 'exists': false};
                case 'read':
                  return null;
                case 'writeDetailed':
                  if (failDiskWrites) {
                    return <String, Object?>{
                      'ok': false,
                      'errorCode': 'io_error',
                    };
                  }
                  return <String, Object?>{'ok': true};
                case 'write':
                  if (failDiskWrites) {
                    return false;
                  }
                  return true;
                default:
                  return true;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(storageChannel, null);
        });

        final clock = _ManualClock();
        final paired = (await tester.runAsync(() async {
          final p = await _createPairedStores(clock, connectRelay: true);
          await p.alice.createCoTriageSession(
            sessionId: 'tri_r9_bridge',
            albumId: 'alb_r9_bridge',
            photoIds: const <String>['r9b_p1', 'r9b_p2'],
          );
          await p.bob.syncNow();
          for (final pid in const <String>['r9b_p1', 'r9b_p2']) {
            await p.alice.castCoTriageVote(
              sessionId: 'tri_r9_bridge',
              photoId: pid,
              vote: CoTriageVote.keep,
              albumId: 'alb_r9_bridge',
            );
            await p.bob.castCoTriageVote(
              sessionId: 'tri_r9_bridge',
              photoId: pid,
              vote: CoTriageVote.keep,
              albumId: 'alb_r9_bridge',
            );
          }
          await p.alice.syncNow();
          return p;
        }))!;
        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        await libraryStore.load();
        final bridge = CoupleLibraryBridge(
          libraryStore: libraryStore,
          coupleSpaceStore: paired.alice,
        );
        addTearDown(() {
          bridge.dispose();
          libraryStore.dispose();
          paired.alice.dispose();
          paired.bob.dispose();
        });

        _setLogicalScreenSize(tester, const Size(412, 915));

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: CoupleMatchTriagePage(
              store: paired.alice,
              theme: _testTheme(),
              albumId: 'alb_r9_bridge',
              albumTitle: '落日合集',
              initialSessionId: 'tri_r9_bridge',
              bridge: bridge,
              photoPreviewBuilder: (ctx, pid) =>
                  ColoredBox(color: const Color(0xFF332D2B), child: Text(pid)),
            ),
          ),
        );
        await _pumpUi(tester);

        final createBtn = find.byKey(
          const Key('triage_create_matched_album_btn'),
        );

        // 场景 A：本地无匹配原图（savedCount == 0）必须阻断建空册并保持可重试
        final countBeforeEmpty = libraryStore.albums.length;
        await tester.scrollUntilVisible(
          createBtn,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(createBtn);
        await _pumpUi(tester);

        expect(
          find.textContaining('未在本地相册中找到匹配的原图'),
          findsOneWidget,
        );
        expect(libraryStore.albums.length, countBeforeEmpty);
        expect(find.text('一键新建精选相册'), findsOneWidget);
        expect(find.text('已新建精选相册'), findsNothing);
        await tester.pump(const Duration(seconds: 4));

        // 场景 B：导入本地原图，但 storage 写盘失败 -> 回滚无脏册、不锁定并提示异常
        failDiskWrites = false;
        await libraryStore.createAlbumAndFlush(
          title: '原始相册',
          initialPhotos: <PhotoItem>[
            _makePhoto('r9b_p1', sha256: '3' * 64),
            _makePhoto('r9b_p2', sha256: '4' * 64),
          ],
          emitSyncEvent: false,
        );
        final countWithSource = libraryStore.albums.length;

        failDiskWrites = true;
        await tester.ensureVisible(createBtn);
        await tester.tap(createBtn);
        await _pumpUi(tester);

        expect(libraryStore.albums.length, countWithSource);
        expect(
          libraryStore.albums.any((a) => a.title.contains('默契精选')),
          isFalse,
        );
        expect(find.text('一键新建精选相册'), findsOneWidget);
        expect(find.text('已新建精选相册'), findsNothing);
        await tester.pump(const Duration(seconds: 4));

        // 场景 C：解除写盘故障后再次点击 -> 真实落盘 1 本精选相册（2 张）并锁定完成态
        failDiskWrites = false;
        await tester.ensureVisible(createBtn);
        await tester.tap(createBtn);
        await _pumpUi(tester);

        expect(libraryStore.albums.length, countWithSource + 1);
        final createdAlbum = libraryStore.albums.firstWhere(
          (a) => a.title.contains('默契精选'),
        );
        expect(createdAlbum.photos.length, 2);
        expect(
          find.textContaining('落日合集 · 默契精选》（2 张）'),
          findsOneWidget,
        );
        expect(find.text('已新建精选相册'), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      },
    );
  });

  // ===========================================================================
  // Group R10 · 交换日记离线诚实提示 + 语音播放达标才发已听回执
  // ===========================================================================
  group('Group R10 · 交换日记离线诚实提示 + 语音播放达标才发已听回执', () {
    testWidgets(
      'R10-A: 离线未连线状态下发送文本与语音日记诚实提示本地保存待同步，绝不虚报已落纸同步',
      (tester) async {
        final clock = _ManualClock();
        final paired = (await tester.runAsync(() async {
          final p = await _createPairedStores(clock, connectRelay: false);
          await p.alice.configureAlbumCollab(
            albumId: 'alb_r10_off',
            title: '离线日记本',
            mode: AlbumCollabMode.equal,
            layer: SpaceIsolationLayer.shared,
          );
          await p.alice.addPhoto(
            photoId: 'ph_r10_off',
            albumId: 'alb_r10_off',
            sha256: SyncCryptoHelper.sha256Hex('r10-offline-photo'),
            caption: '离线海风',
          );
          return p;
        }))!;
        addTearDown(paired.alice.dispose);
        addTearDown(paired.bob.dispose);
        expect(paired.alice.activeTransport, isNull);
        expect(paired.alice.hasLiveConnectedPeer, isFalse);
        expect(
          resolveExchangeDiarySaveNotice(
            store: paired.alice,
            photoId: 'ph_r10_off',
            albumId: 'alb_r10_off',
            isVoice: true,
            voiceUploadPending: true,
          ),
          contains('音频待同步'),
        );

        _setLogicalScreenSize(tester, const Size(412, 915));

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: CouplePostcardExchangePanel(
                  store: paired.alice,
                  theme: _testTheme(),
                  photoId: 'ph_r10_off',
                  albumId: 'alb_r10_off',
                  useSimulatedPlaybackFallback: true,
                ),
              ),
            ),
          ),
        );
        await _pumpUi(tester);

        // 1) 离线发送文本日记
        await tester.enterText(
          find.byKey(const Key('postcard_diary_input')),
          '今晚月色真美，等你连线看到',
        );
        await tester.tap(find.byKey(const Key('postcard_send_diary_btn')));
        await _pumpUi(tester);

        expect(find.text('交换日记已本地保存，待连接后同步'), findsOneWidget);
        expect(find.textContaining('已落纸同步'), findsNothing);
        await tester.pump(const Duration(seconds: 4));

        // 2) 离线发送语音日记
        await tester.tap(find.byKey(const Key('postcard_record_voice_btn')));
        await _pumpUi(tester);

        expect(find.text('语音留声已本地保存，待连接后同步'), findsOneWidget);
        expect(find.textContaining('已贴上明信片并同步'), findsNothing);
        expect(find.textContaining('已落纸同步'), findsNothing);
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'R10-B-1 & R10-B-3a: 缺音频文件返回 false 与模拟播放 200ms 中途手动停播均 0 次发送已听回执',
      (tester) async {
        final clock = _ManualClock();
        final paired = (await tester.runAsync(() async {
          final p = await _createPairedStores(clock, connectRelay: true);
          await p.alice.configureAlbumCollab(
            albumId: 'alb_r10_panel',
            title: '明信片册',
            mode: AlbumCollabMode.equal,
            layer: SpaceIsolationLayer.shared,
          );
          await p.alice.addPhoto(
            photoId: 'ph_r10_panel',
            albumId: 'alb_r10_panel',
            sha256: SyncCryptoHelper.sha256Hex('r10-panel-photo'),
          );
          await p.alice.appendExchangeDiary(
            photoId: 'ph_r10_panel',
            albumId: 'alb_r10_panel',
            text: '给你的语音悄悄话',
            voiceBlobHash: 'vn_r10_panel_0001.m4a',
            voiceDurationMs: 6000,
            waveformBars: const <double>[0.3, 0.7, 0.5, 0.8],
          );
          await p.bob.syncNow();
          return p;
        }))!;
        addTearDown(paired.alice.dispose);
        addTearDown(paired.bob.dispose);

        final voiceEntry = paired.bob.mergeEngine
            .diaryEntriesForPhoto('ph_r10_panel')
            .single;
        expect(voiceEntry.isListenedBy(paired.bob.myMemberId), isFalse);

        _setLogicalScreenSize(tester, const Size(412, 915));

        // 场景 1：缺音频文件，onPlayVoiceEntry 返回 false -> 0 次已听回执
        var missingCallbackCalls = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: CouplePostcardExchangePanel(
                  store: paired.bob,
                  theme: _testTheme(),
                  photoId: 'ph_r10_panel',
                  albumId: 'alb_r10_panel',
                  onPlayVoiceEntry: (_) async {
                    missingCallbackCalls += 1;
                    return false;
                  },
                ),
              ),
            ),
          ),
        );
        await _pumpUi(tester);

        final playBtn = find.byKey(
          Key('diary_voice_play_${voiceEntry.entryId}'),
        );
        await tester.ensureVisible(playBtn);
        await tester.tap(playBtn);
        await _pumpUi(tester);

        expect(missingCallbackCalls, 1);
        expect(
          paired.bob.mergeEngine
              .diaryEntryById(voiceEntry.entryId)!
              .isListenedBy(paired.bob.myMemberId),
          isFalse,
        );
        expect(find.text('我已听'), findsNothing);

        // 场景 3a：模拟播放模式（900ms 阈值）仅播放 200ms 即再次点击手动停播 -> 0 次已听回执
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: CouplePostcardExchangePanel(
                  store: paired.bob,
                  theme: _testTheme(),
                  photoId: 'ph_r10_panel',
                  albumId: 'alb_r10_panel',
                  useSimulatedPlaybackFallback: true,
                ),
              ),
            ),
          ),
        );
        await _pumpUi(tester);

        await tester.ensureVisible(playBtn);
        await tester.tap(playBtn);
        await tester.pump(const Duration(milliseconds: 200));
        // 中途手动停播
        await tester.tap(playBtn);
        await tester.pump(const Duration(seconds: 2));
        await _pumpUi(tester);

        expect(
          paired.bob.mergeEngine
              .diaryEntryById(voiceEntry.entryId)!
              .isListenedBy(paired.bob.myMemberId),
          isFalse,
        );
        expect(find.text('我已听'), findsNothing);
      },
    );

    testWidgets(
      'R10-B-2, 3b, 4: PhotoViewerPage + VoiceNoteService 真实链路精准门控（报错/300ms早停均0回执，达阈值或正常播完才发我已听）',
      (tester) async {
        // 先断言文档化阈值计算公式
        expect(computeExchangeVoiceListenedThresholdMs(6000), 1500);
        expect(computeExchangeVoiceListenedThresholdMs(800), 400);

        const voiceChannel = MethodChannel(VoiceNoteService.methodChannelName);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(voiceChannel, (call) async {
              if (call.method == 'readVoiceFileBytes') {
                return Uint8List.fromList(const <int>[1, 2, 3, 4, 5, 6]);
              }
              return true;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(voiceChannel, null);
        });

        final voiceDelegate = _TestVoiceNoteDelegate(playReturnValue: true);
        VoiceNoteService.instance.resetForTesting();
        VoiceNoteService.instance.testDelegate = voiceDelegate;
        addTearDown(() => VoiceNoteService.instance.resetForTesting());

        final clock = _ManualClock();
        final paired = (await tester.runAsync(() async {
          final p = await _createPairedStores(clock, connectRelay: true);
          await p.alice.configureAlbumCollab(
            albumId: 'alb_r10_real',
            title: '语音明信片册',
            mode: AlbumCollabMode.equal,
            layer: SpaceIsolationLayer.shared,
          );
          await p.alice.addPhoto(
            photoId: 'ph_r10_real',
            albumId: 'alb_r10_real',
            sha256: SyncCryptoHelper.sha256Hex('r10-real-photo'),
            caption: '窗边留声',
          );
          // 长语音（6000ms，阈值 1500ms）与极短语音（800ms，阈值 400ms）
          await p.alice.appendExchangeDiary(
            photoId: 'ph_r10_real',
            albumId: 'alb_r10_real',
            text: '六秒晚安留言',
            voiceBlobHash: 'vn_r10_long_0001.m4a',
            voiceDurationMs: 6000,
            waveformBars: const <double>[0.4, 0.7, 0.5, 0.9],
          );
          clock.advanceMs(1000);
          await p.alice.appendExchangeDiary(
            photoId: 'ph_r10_real',
            albumId: 'alb_r10_real',
            text: '短促一声早安',
            voiceBlobHash: 'vn_r10_short_0002.m4a',
            voiceDurationMs: 800,
            waveformBars: const <double>[0.5, 0.8],
          );
          await p.bob.syncNow();
          return p;
        }))!;
        addTearDown(paired.alice.dispose);
        addTearDown(paired.bob.dispose);

        final bobDiaries = paired.bob.mergeEngine.diaryEntriesForPhoto(
          'ph_r10_real',
        );
        expect(bobDiaries.length, 2);
        final longEntry = bobDiaries.firstWhere(
          (e) => e.voiceBlobHash == 'vn_r10_long_0001.m4a',
        );
        final shortEntry = bobDiaries.firstWhere(
          (e) => e.voiceBlobHash == 'vn_r10_short_0002.m4a',
        );

        final bobLib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final bobInteractions = MemoryInteractionStore(
          useDetailedStorage: false,
        );
        addTearDown(bobLib.dispose);
        addTearDown(bobInteractions.dispose);

        bobLib.applySyncedAlbumMutation(
          const SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.upsertAlbum,
            albumId: 'alb_r10_real',
            albumTitle: '语音明信片册',
          ),
        );
        bobLib.applySyncedAlbumMutation(
          SyncedAlbumMutation(
            kind: SyncedAlbumMutationKind.upsertPhoto,
            albumId: 'alb_r10_real',
            photo: _makePhoto(
              'ph_r10_real',
              caption: '窗边留声',
              sha256: SyncCryptoHelper.sha256Hex('r10-real-photo'),
            ),
          ),
        );

        final viewerEntries = bobLib.allPhotoEntries();
        expect(viewerEntries.length, 1);

        // 平板宽屏进入 PhotoViewerPage 并展开右侧交换明信片侧栏
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: PhotoViewerPage(
              entries: viewerEntries,
              initialIndex: 0,
              interactionStore: bobInteractions,
              libraryStore: bobLib,
              thumbnailProviders: <String, ImageProvider>{
                'ph_r10_real': MemoryImage(_kTransparentPng1x1),
              },
              coupleSpaceStore: paired.bob,
            ),
          ),
        );
        await _pumpUi(tester, steps: 10, step: const Duration(milliseconds: 100));

        if (find.byKey(const Key('viewer_couple_exchange_panel')).evaluate().isEmpty) {
          final expandBtn = find.byKey(const Key('viewer_spread_expand_btn'));
          if (expandBtn.evaluate().isNotEmpty) {
            await tester.tap(expandBtn);
            await _pumpUi(tester);
          }
        }
        expect(
          find.byKey(const Key('viewer_couple_exchange_panel')),
          findsOneWidget,
        );

        final longPlayBtn = find.byKey(
          Key('diary_voice_play_${longEntry.entryId}'),
        );
        final shortPlayBtn = find.byKey(
          Key('diary_voice_play_${shortEntry.entryId}'),
        );

        // 场景 1（真实链路缺音频/启动失败）：delegate.play 返回 false -> 0 次已听回执
        voiceDelegate.playReturnValue = false;
        await tester.ensureVisible(longPlayBtn);
        await tester.tap(longPlayBtn);
        await _pumpUi(tester);
        expect(
          paired.bob.mergeEngine
              .diaryEntryById(longEntry.entryId)!
              .isListenedBy(paired.bob.myMemberId),
          isFalse,
        );
        expect(find.text('我已听'), findsNothing);
        await tester.pump(const Duration(seconds: 4));

        // 场景 2：播放解码报错（playback_error）-> 0 次已听回执
        voiceDelegate.playReturnValue = true;
        await tester.ensureVisible(longPlayBtn);
        await tester.tap(longPlayBtn);
        await tester.pump(const Duration(milliseconds: 50));
        VoiceNoteService.instance.handleNativeEventForTesting(
          const <String, Object?>{
            'type': 'playback_error',
            'voiceFileName': 'vn_r10_long_0001.m4a',
            'errorCode': 'decode_failed',
            'positionMs': 200,
            'durationMs': 6000,
          },
        );
        await _pumpUi(tester);
        expect(
          paired.bob.mergeEngine
              .diaryEntryById(longEntry.entryId)!
              .isListenedBy(paired.bob.myMemberId),
          isFalse,
        );
        expect(find.text('我已听'), findsNothing);
        await tester.pump(const Duration(seconds: 4));

        // 场景 3b：真实播放仅 300ms（< 1500ms 阈值）收到 playback_stopped -> 0 次已听回执
        await tester.ensureVisible(longPlayBtn);
        await tester.tap(longPlayBtn);
        await tester.pump(const Duration(milliseconds: 50));
        VoiceNoteService.instance.handleNativeEventForTesting(
          const <String, Object?>{
            'type': 'playback_progress',
            'voiceFileName': 'vn_r10_long_0001.m4a',
            'positionMs': 300,
            'durationMs': 6000,
            'isPlaying': true,
          },
        );
        await tester.pump(const Duration(milliseconds: 20));
        VoiceNoteService.instance.handleNativeEventForTesting(
          const <String, Object?>{
            'type': 'playback_stopped',
            'voiceFileName': 'vn_r10_long_0001.m4a',
            'positionMs': 300,
            'durationMs': 6000,
            'reason': 'user_stopped',
          },
        );
        await _pumpUi(tester);
        expect(
          paired.bob.mergeEngine
              .diaryEntryById(longEntry.entryId)!
              .isListenedBy(paired.bob.myMemberId),
          isFalse,
        );
        expect(find.text('我已听'), findsNothing);

        // 场景 4a：真实播放推进至 1600ms (>= 1500ms 阈值) 后停播 -> 成功发送已听回执并展示「我已听」
        await tester.ensureVisible(longPlayBtn);
        await tester.tap(longPlayBtn);
        await tester.pump(const Duration(milliseconds: 50));
        VoiceNoteService.instance.handleNativeEventForTesting(
          const <String, Object?>{
            'type': 'playback_progress',
            'voiceFileName': 'vn_r10_long_0001.m4a',
            'positionMs': 1600,
            'durationMs': 6000,
            'isPlaying': true,
          },
        );
        await tester.pump(const Duration(milliseconds: 20));
        VoiceNoteService.instance.handleNativeEventForTesting(
          const <String, Object?>{
            'type': 'playback_stopped',
            'voiceFileName': 'vn_r10_long_0001.m4a',
            'positionMs': 1600,
            'durationMs': 6000,
            'reason': 'user_stopped',
          },
        );
        await _pumpUi(tester);
        expect(
          paired.bob.mergeEngine
              .diaryEntryById(longEntry.entryId)!
              .isListenedBy(paired.bob.myMemberId),
          isTrue,
        );
        expect(
          find.descendant(
            of: find.byKey(Key('diary_postmark_${longEntry.entryId}')),
            matching: find.text('我已听'),
          ),
          findsOneWidget,
        );

        // 场景 4b：极短音频无 error 自然 playback_completed -> 成功发送已听回执并展示「我已听」
        await tester.ensureVisible(shortPlayBtn);
        await tester.tap(shortPlayBtn);
        await tester.pump(const Duration(milliseconds: 50));
        VoiceNoteService.instance.handleNativeEventForTesting(
          const <String, Object?>{
            'type': 'playback_completed',
            'voiceFileName': 'vn_r10_short_0002.m4a',
            'positionMs': 800,
            'durationMs': 800,
          },
        );
        await _pumpUi(tester);
        expect(
          paired.bob.mergeEngine
              .diaryEntryById(shortEntry.entryId)!
              .isListenedBy(paired.bob.myMemberId),
          isTrue,
        );
        expect(
          find.descendant(
            of: find.byKey(Key('diary_postmark_${shortEntry.entryId}')),
            matching: find.text('我已听'),
          ),
          findsOneWidget,
        );

        await tester.pump(const Duration(seconds: 4));
      },
    );
  });

  // ===========================================================================
  // Group R11 · 纪念日提醒通知权限被拒提示、跳转系统设置与切回前台重检重调度
  // ===========================================================================
  group('Group R11 · 纪念日提醒通知权限被拒提示、跳转系统设置与切回前台重检重调度', () {
    testWidgets(
      'R11: 通知权限被拒时区分规则保存与系统通知未开启，支持跳转系统设置并在切回前台恢复权限后自动重调度',
      (tester) async {
        const storageChannel = MethodChannel('couple_photo_prototype/storage');
        const ritualsWidgetChannel = MethodChannel(
          'couple_photo_prototype/rituals_widget',
        );

        var notificationGranted = false;
        var scheduleSucceeds = true;
        var requestPermCalls = 0;
        var checkPermCalls = 0;
        var openSettingsCalls = 0;
        final scheduledBatches = <List<Map<String, dynamic>>>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, (call) async {
              switch (call.method) {
                case 'readDetailed':
                  return <String, Object?>{'ok': true, 'exists': false};
                case 'writeDetailed':
                  return <String, Object?>{'ok': true};
                case 'read':
                  return null;
                case 'write':
                  return true;
                default:
                  return true;
              }
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ritualsWidgetChannel, (call) async {
              switch (call.method) {
                case 'requestNotificationPermission':
                  requestPermCalls += 1;
                  return notificationGranted;
                case 'checkNotificationPermission':
                  checkPermCalls += 1;
                  return notificationGranted;
                case 'openNotificationSettings':
                  openSettingsCalls += 1;
                  return true;
                case 'scheduleReminders':
                  final raw = call.arguments;
                  final batch = <Map<String, dynamic>>[];
                  final Object? rawItems = raw is Map
                      ? raw['anniversaries']
                      : raw;
                  if (rawItems is List) {
                    for (final item in rawItems) {
                      if (item is Map) {
                        batch.add(<String, dynamic>{
                          for (final e in item.entries)
                            e.key.toString(): e.value,
                        });
                      }
                    }
                  }
                  scheduledBatches.add(batch);
                  return scheduleSucceeds;
                case 'syncWidgetSnapshot':
                  return true;
                default:
                  return true;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(storageChannel, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(ritualsWidgetChannel, null);
        });

        final libraryStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: true,
        );
        final ritualsStore = RitualsStore();
        await libraryStore.load();
        await ritualsStore.load();
        addTearDown(libraryStore.dispose);
        addTearDown(ritualsStore.dispose);

        _setLogicalScreenSize(tester, const Size(430, 932));

        late BuildContext hostCtx;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  hostCtx = ctx;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );
        await tester.pump();

        // 打开纪念日面板（无历史纪念日）
        unawaited(
          showCoupleAnniversarySheet(
            hostCtx,
            libraryStore: libraryStore,
            ritualsStore: ritualsStore,
            theme: _testTheme(),
            initialTab: CoupleHubTab.anniversaries,
            isPaired: true,
          ),
        );
        await _pumpUi(tester);

        // 1) 新建纪念日并开启离线提醒开关（此时权限 mock 返回 false）
        await tester.tap(find.text('+ 添加第一个纪念日'));
        await _pumpUi(tester);

        await tester.enterText(
          find.byKey(const Key('anniversary_title_input')),
          '相恋周年纪念',
        );
        final reminderSwitch = find.byKey(
          const Key('anniversary_reminder_switch'),
        );
        await tester.ensureVisible(reminderSwitch);
        await tester.tap(reminderSwitch);
        await _pumpUi(tester);

        expect(requestPermCalls, 1);
        expect(
          find.byKey(
            const Key('anniversary_notification_permission_denied_banner'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('anniversary_open_notification_settings_btn')),
          findsOneWidget,
        );

        // 2) 在编辑页点击「去系统设置开启」-> 触发原生 openNotificationSettings
        final editorSettingsBtn = find.byKey(
          const Key('anniversary_open_notification_settings_btn'),
        );
        await tester.ensureVisible(editorSettingsBtn);
        await tester.tap(editorSettingsBtn);
        await _pumpUi(tester);
        expect(openSettingsCalls, 1);

        // 保存纪念日 -> 反馈文案清晰区分「提醒规则已保存」与「系统通知未开启」，列表页顶部展示拒绝横幅
        await tester.tap(find.byKey(const Key('anniversary_editor_save_btn')));
        await _pumpUi(tester, steps: 10, step: const Duration(milliseconds: 80));

        expect(libraryStore.anniversaries.length, 1);
        expect(find.textContaining('提醒规则已保存'), findsWidgets);
        expect(find.textContaining('系统通知未开启'), findsWidgets);
        expect(
          find.byKey(const Key('anniversary_list_notification_denied_banner')),
          findsOneWidget,
        );

        // 等待保存 Toast 消失
        await tester.pump(const Duration(seconds: 4));

        // 点击列表页顶部的「去系统设置开启」按钮
        final listSettingsBtn = find.byKey(
          const Key('anniversary_list_open_notification_settings_btn'),
        );
        await tester.ensureVisible(listSettingsBtn);
        await tester.tap(listSettingsBtn);
        await _pumpUi(tester);
        expect(openSettingsCalls, 2);

        // 3) 用户在系统设置中打开通知权限后切回前台 -> 派发 AppLifecycleState.resumed
        notificationGranted = true;
        scheduleSucceeds = false;
        final checkBeforeResume = checkPermCalls;
        final scheduleCountBeforeResume = scheduledBatches.length;

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _pumpUi(tester);

        expect(checkPermCalls, greaterThan(checkBeforeResume));
        expect(
          find.byKey(const Key('anniversary_list_notification_denied_banner')),
          findsNothing,
        );
        expect(scheduledBatches.length, greaterThan(scheduleCountBeforeResume));
        expect(find.textContaining('调度失败'), findsOneWidget);
        scheduleSucceeds = true;
        final failedScheduleCount = scheduledBatches.length;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpUi(tester);
        expect(scheduledBatches.length, greaterThan(failedScheduleCount));
        expect(find.textContaining('已重新调度纪念日提醒'), findsOneWidget);
        final latestScheduled = scheduledBatches.last;
        expect(latestScheduled, isNotEmpty);
        expect(
          latestScheduled.any(
            (item) =>
                item['title'] == '相恋周年纪念' &&
                item['reminderEnabled'] == true &&
                (item['leadDays'] as List?)?.isNotEmpty == true,
          ),
          isTrue,
        );

        // 清理恢复提示 Toast 计时器并关闭弹层
        await tester.pump(const Duration(seconds: 4));
      },
    );
  });
}
