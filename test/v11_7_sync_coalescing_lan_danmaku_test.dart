import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/text_highlight_span.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/cloud_sync_transport.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_merge_engine.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _TestClock {
  _TestClock(this.nowMs);
  int nowMs;
  int call() => nowMs;
  void advance(int deltaMs) => nowMs += deltaMs;
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#2A2220',
      secondaryHex: '#3A2E2B',
      highlightHex: '#DDA8B3',
      isLight: false,
    );

PhotoItem _makePhoto(
  String id, {
  String assetPath = 'assets/sample/demo.jpg',
  String caption = '海边散步',
  String location = '厦门',
  String dateLabel = '2026.05.20',
  String? sha256,
  int takenAtMs = 1779235200000,
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: '18:30',
    dateLabel: dateLabel,
    caption: caption,
    aspectHint: 'portrait',
    location: location,
    createdAtMs: takenAtMs,
    takenAtMs: takenAtMs,
    takenTimeSource: 'manual',
    sha256: sha256,
  );
}

class _FakeCloudHttpClient implements CloudHttpClient {
  @override
  Future<CloudHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const <String, String>{},
    Uint8List? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    return CloudHttpResponse(
      statusCode: 200,
      bodyBytes: Uint8List.fromList(
        utf8.encode(
          '{"status":"ok","e2eeRequired":true,"zeroKnowledge":true}',
        ),
      ),
    );
  }

  @override
  Future<void> close() async {}
}

class _FakeCloudWebSocket implements CloudWebSocketConnection {
  final StreamController<String> _incoming =
      StreamController<String>.broadcast();
  final Completer<void> _doneCompleter = Completer<void>();
  final List<String> sentTexts = <String>[];
  bool _closed = false;

  @override
  Stream<String> get messages => _incoming.stream;

  @override
  Future<void> get done => _doneCompleter.future;

  @override
  void sendText(String text) {
    if (!_closed) {
      sentTexts.add(text);
    }
  }

  void pushServerText(String text) {
    if (!_closed && !_incoming.isClosed) {
      _incoming.add(text);
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (_closed) return;
    _closed = true;
    await _incoming.close();
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }
}

class _FakeCloudWsConnector implements CloudWebSocketConnector {
  final List<_FakeCloudWebSocket> sockets = <_FakeCloudWebSocket>[];

  @override
  Future<CloudWebSocketConnection> connect(
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    Iterable<String>? protocols,
  }) async {
    final ws = _FakeCloudWebSocket();
    sockets.add(ws);
    return ws;
  }
}

Future<({CoupleSpaceStore alice, CoupleSpaceStore bob})> _pairTwoStores({
  required _TestClock clock,
  String spaceId = 'spc_v117_test',
}) async {
  final alice = CoupleSpaceStore(
    initialMemberId: 'mem_a',
    initialDeviceId: 'dev_a_phone',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: clock.call,
  );
  final bob = CoupleSpaceStore(
    initialMemberId: 'mem_b',
    initialDeviceId: 'dev_b_pad',
    initialDisplayName: '周序',
    initialDeviceName: '周序的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: clock.call,
  );
  final invite = await alice.createWaxPairingInvite(
    spaceName: '同框双人相册',
    customSpaceId: spaceId,
  );
  await bob.acceptWaxPairingInvite(invite, myDisplayName: '周序');
  alice.completePairingWithPartner(
    partnerMemberId: bob.myMemberId,
    partnerDisplayName: '周序',
    partnerDeviceId: bob.myDeviceId,
    partnerPublicKeyB64: bob.myPublicKeyB64,
  );
  return (alice: alice, bob: bob);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  const soundChannel = MethodChannel('couple_photo_prototype/sound');
  const defaultSyncChannel = MethodChannel(
    'couple_photo_prototype/couple_sync',
  );

  setUp(() {
    final memoryFiles = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, (call) async {
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final fileName = args['fileName']?.toString() ?? '';
          switch (call.method) {
            case 'read':
              return memoryFiles[fileName];
            case 'readDetailed':
              return <String, Object?>{
                'ok': true,
                'content': memoryFiles[fileName],
              };
            case 'write':
              memoryFiles[fileName] = args['content']?.toString() ?? '';
              return true;
            case 'writeDetailed':
              memoryFiles[fileName] = args['content']?.toString() ?? '';
              return <String, Object?>{'ok': true};
            default:
              return true;
          }
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(hapticsChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(soundChannel, (call) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(hapticsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(soundChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(defaultSyncChannel, null);
  });

  group('1. 图一根治 · LWW 队列合并、幂等回补与冷启队列瘦身', () {
    test(
      '离线态连续多次回补严格幂等、不增待同步数、不篡改 orderKey，且文案显示已整理 N 项待同步',
      () async {
        final clock = _TestClock(1775000000000);
        final paired = await _pairTwoStores(
          clock: clock,
          spaceId: 'spc_backfill_idempotent',
        );
        final alice = paired.alice;
        final bob = paired.bob;
        addTearDown(() {
          alice.dispose();
          bob.dispose();
        });

        final lib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final interaction = MemoryInteractionStore(useDetailedStorage: false);
        addTearDown(() {
          lib.dispose();
          interaction.dispose();
        });

        final album = lib.createAlbum(
          title: '青岛日落',
          initialPhotos: <PhotoItem>[
            _makePhoto('p1', caption: '第一张'),
            _makePhoto('p2', caption: '第二张'),
            _makePhoto('p3', caption: '第三张'),
          ],
        );
        final bridge = CoupleLibraryBridge(
          libraryStore: lib,
          coupleSpaceStore: alice,
          interactionStore: interaction,
        );
        addTearDown(bridge.dispose);

        // 首次回补（离线态：无已连对端）
        await bridge.triggerInitialBackfillIfNeeded(force: true);
        await bridge.flushPendingBridgeTasks();

        final firstPending = alice.pendingOfflineOpCount;
        expect(firstPending, greaterThan(0));
        final progressText = bridge.syncProgressListenable.value.statusText;
        expect(progressText, contains('已整理'));
        expect(progressText, contains('待同步'));
        expect(progressText, isNot(contains('已同步')));

        final initialOrderKeys = <String, String>{
          for (final id in const <String>['p1', 'p2', 'p3'])
            id: alice.mergeEngine.photos[id]!.orderKey,
        };
        expect(initialOrderKeys.values.every((k) => k.isNotEmpty), isTrue);

        // 手动调整 p2 的排序键（模拟拖拽排序）
        clock.advance(500);
        final customKey = FractionalIndex.between(
          initialOrderKeys['p1'],
          initialOrderKeys['p3'],
          jitterSeed: 'custom_drag_v117',
        );
        await alice.reorderPhoto(photoId: 'p2', explicitOrderKey: customKey);
        final reorderedKey = alice.mergeEngine.photos['p2']!.orderKey;
        expect(reorderedKey, customKey);

        final countBeforeRepeatedBackfill = alice.pendingOfflineOpCount;

        // 连续 5 次触发回补（包括 force: false 与 force: true）
        for (var i = 0; i < 5; i++) {
          clock.advance(200);
          await bridge.triggerInitialBackfillIfNeeded(force: i.isEven);
          await bridge.flushPendingBridgeTasks();
        }

        // 待同步数纹丝不动，绝不越点越多；orderKey 绝不被篡改！
        expect(alice.pendingOfflineOpCount, countBeforeRepeatedBackfill);
        expect(alice.mergeEngine.photos['p2']!.orderKey, reorderedKey);
        expect(
          alice.mergeEngine.photos['p1']!.orderKey,
          initialOrderKeys['p1'],
        );
        expect(
          alice.mergeEngine.photos['p3']!.orderKey,
          initialOrderKeys['p3'],
        );

        // 直接调用 addPhoto 未传 orderKey 时也必须保留既有 orderKey
        clock.advance(100);
        await alice.addPhoto(
          photoId: 'p2',
          albumId: album.albumId,
          sha256: alice.mergeEngine.photos['p2']!.sha256,
          caption: '第二张',
        );
        expect(alice.mergeEngine.photos['p2']!.orderKey, reorderedKey);
      },
    );

    test(
      '全部 10 类 Op 按实体语义键 LWW 合并，且冷启 importPersistenceSnapshot 自动瘦身 113 条历史膨胀队列',
      () async {
        final clock = _TestClock(1775100000000);
        final paired = await _pairTwoStores(
          clock: clock,
          spaceId: 'spc_coalesce_10_ops',
        );
        final store = paired.alice;
        addTearDown(() {
          store.dispose();
          paired.bob.dispose();
        });

        final sha = SyncCryptoHelper.sha256Hex('coalesce-photo-bytes');

        // 对 10 类实体分别连续变更 4 次，验证每类只留 1 条最新 LWW Op
        for (var round = 0; round < 4; round++) {
          clock.advance(100);
          await store.configureAlbumCollab(
            albumId: 'alb_1',
            title: '相册标题_$round',
            mode: AlbumCollabMode.equal,
            layer: SpaceIsolationLayer.shared,
          );
          clock.advance(10);
          await store.addPhoto(
            photoId: 'photo_1',
            albumId: 'alb_1',
            sha256: sha,
            caption: '标题_$round',
          );
          clock.advance(10);
          await store.updatePhotoField(
            photoId: 'photo_1',
            field: 'caption',
            value: '最终文案_$round',
          );
          clock.advance(10);
          await store.reorderPhoto(
            photoId: 'photo_1',
            explicitOrderKey: FractionalIndex.between(
              null,
              null,
              jitterSeed: 'round_$round',
            ),
          );
          clock.advance(10);
          await store.toggleDualHeart(photoId: 'photo_1', liked: round.isOdd);
          clock.advance(10);
          await store.hidePhotoForMeOnly(
            photoId: 'photo_1',
            hidden: round.isEven,
          );
          clock.advance(10);
          await store.updateExchangeDiaryHighlights(
            photoId: 'photo_1',
            entryId: 'diary_1',
            highlights: <TextHighlightSpan>[
              TextHighlightSpan(
                start: 0,
                end: 2 + round,
                colorId: MorandiHighlightColor.driedRose.id,
                updatedAtMs: clock.nowMs,
              ),
            ],
          );
          clock.advance(10);
          await store.submitCustomOp(
            SyncOp(
              opId: 'op_space_meta_$round',
              spaceId: store.space.spaceId,
              authorMemberId: store.myMemberId,
              deviceId: store.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: clock.nowMs,
                logicalCounter: round + 1,
                deviceId: store.myDeviceId,
              ),
              type: SyncOpType.spaceMetaUpdate,
              entityId: store.space.spaceId,
              payload: <String, Object?>{
                'field': 'anniversaries',
                'primaryAnniversaryDate': '2025.05.2$round',
              },
            ),
          );
          clock.advance(10);
          await store.upsertBucketPerspective(
            bucketItemId: 'bkt_1',
            note: '心愿感想_$round',
            moodTag: '开心',
          );
          clock.advance(10);
          await store.openRemoteTimeCapsule('cap_1');
        }

        // 10 个独立实体语义键，40 次操作合并后仅剩 10 条待同步 Op！
        expect(store.pendingOfflineOpCount, 10);

        // 构造模拟旧版残留 113 条重复 Op 的持久化快照，验证冷启 importPersistenceSnapshot 自动瘦身
        final exported = store.exportPersistenceSnapshot();
        final existingQueue = (exported['pendingOutboundOps'] as List)
            .map((e) => Map<String, Object?>.from(e as Map))
            .toList(growable: true);
        expect(existingQueue.length, 10);

        final inflatedQueue = <Map<String, Object?>>[];
        final baseTime = clock.nowMs + 5000;
        for (var i = 0; i < 113; i++) {
          final isPhoto = i % 3 != 0;
          final op = SyncOp(
            opId: 'legacy_bloated_op_$i',
            spaceId: store.space.spaceId,
            type: isPhoto
                ? SyncOpType.photoUpsert
                : SyncOpType.albumMetaUpdate,
            entityId: isPhoto ? 'photo_bloated_${i % 4}' : 'alb_bloated_${i % 2}',
            authorMemberId: store.myMemberId,
            deviceId: store.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: baseTime + i,
              logicalCounter: i,
              deviceId: store.myDeviceId,
            ),
            payload: isPhoto
                ? <String, Object?>{
                    'albumId': 'alb_bloated_0',
                    'sha256': sha,
                    'caption': '第$i次覆盖',
                  }
                : <String, Object?>{
                    'title': '相册版本_$i',
                    'layer': SpaceIsolationLayer.shared.name,
                  },
          );
          inflatedQueue.add(op.toJson());
        }
        expect(inflatedQueue.length, 113);
        exported['pendingOutboundOps'] = inflatedQueue;

        final reloaded = CoupleSpaceStore(
          initialMemberId: 'mem_a',
          initialDeviceId: 'dev_a_phone',
          nowMsProvider: clock.call,
        );
        addTearDown(reloaded.dispose);
        reloaded.importPersistenceSnapshot(exported);

        // 4 个 photo_bloated + 2 个 alb_bloated = 严格瘦身为 6 条！
        expect(reloaded.pendingOfflineOpCount, 6);
        final afterSnap = reloaded.exportPersistenceSnapshot();
        final slimQueue = (afterSnap['pendingOutboundOps'] as List)
            .map((e) => SyncOp.fromJson(Map<String, Object?>.from(e as Map)))
            .toList(growable: false);
        expect(slimQueue.length, 6);
        // 且每个实体都保留了最后一次（HLC 最大）的载荷
        final photo0 = slimQueue.firstWhere(
          (op) => op.entityId == 'photo_bloated_0',
        );
        // i in 0..112 中 i % 3 != 0 且 i % 4 == 0 的最大索引是 112（112 % 3 == 1, 112 % 4 == 0）
        expect(photo0.payload['caption'], '第112次覆盖');
      },
    );
  });

  group('2. 图四根治 · LAN 连接失败保活、诊断透传、自动重连与 UI 状态/窄屏回归', () {
    test(
      'LanRealtimeTransport.connect 在 connectLanPeer 失败或抛非 410 异常时严禁停服，保活监听并拉取发现列表',
      () async {
        const ch = MethodChannel('test/v11_7_lan_no_suicide_channel');
        final invoked = <String>[];
        var throwMode = false;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (call) async {
              invoked.add(call.method);
              switch (call.method) {
                case 'getLocalLanAddress':
                  return <String, Object?>{
                    'ok': true,
                    'host': '10.0.2.15',
                    'gateway': '10.0.2.2',
                    'allLanIps': <String>['10.0.2.15'],
                    'isLikelyEmulatorNat': true,
                  };
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '10.0.2.15',
                    'port': 48720,
                    'gateway': '10.0.2.2',
                    'allLanIps': <String>['10.0.2.15'],
                    'isLikelyEmulatorNat': true,
                  };
                case 'connectLanPeer':
                  if (throwMode) {
                    throw PlatformException(
                      code: 'LAN_CONNECT_TIMEOUT',
                      message: 'connect timed out',
                    );
                  }
                  return <String, Object?>{
                    'ok': false,
                    'error': 'Host unreachable',
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'ok': true,
                    'running': true,
                    'host': '10.0.2.15',
                    'port': 48720,
                    'gateway': '10.0.2.2',
                    'allLanIps': <String>['10.0.2.15'],
                    'isLikelyEmulatorNat': true,
                    'discoveredPeers': <Map<String, Object?>>[
                      <String, Object?>{
                        'deviceId': 'dev_b_pad',
                        'memberId': 'mem_b',
                        'deviceName': '周序的平板',
                        'host': '192.168.43.1',
                        'port': 48720,
                        'isOnline': true,
                      },
                    ],
                  };
                case 'stopLanService':
                  return <String, Object?>{'ok': true};
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(ch, null);
        });

        // 场景 A：connectLanPeer 返回 ok: false
        final transportA = LanRealtimeTransport(
          channel: ch,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        addTearDown(transportA.dispose);
        final okA = await transportA.connect(
          const SyncTransportConfig(
            spaceId: 'spc_lan_keepalive',
            memberId: 'mem_a',
            deviceId: 'dev_a',
            lanHost: '192.168.43.99',
            lanPort: 48720,
          ),
        );
        expect(okA, isTrue);
        expect(transportA.serverRunning, isTrue);
        expect(transportA.hasConnectedPeer, isFalse);
        expect(
          transportA.connectionState,
          SyncTransportConnectionState.connecting,
        );
        expect(transportA.boundPort, 48720);
        expect(transportA.lastGateway, '10.0.2.2');
        expect(transportA.isLikelyEmulatorNat, isTrue);
        expect(transportA.currentDiscoveredPeers.length, 1);
        expect(transportA.lastConnectError, isNotNull);
        expect(invoked.contains('stopLanService'), isFalse);
        expect(invoked.contains('listDiscoveredPeers'), isTrue);

        // 场景 B：connectLanPeer 抛出非 410 PlatformException
        invoked.clear();
        throwMode = true;
        final transportB = LanRealtimeTransport(
          channel: ch,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        addTearDown(transportB.dispose);
        final okB = await transportB.connect(
          const SyncTransportConfig(
            spaceId: 'spc_lan_keepalive',
            memberId: 'mem_a',
            deviceId: 'dev_a',
            lanHost: '192.168.43.88',
            lanPort: 48720,
          ),
        );
        expect(okB, isTrue);
        expect(transportB.serverRunning, isTrue);
        expect(
          transportB.connectionState,
          SyncTransportConnectionState.connecting,
        );
        expect(invoked.contains('stopLanService'), isFalse);
        expect(invoked.contains('listDiscoveredPeers'), isTrue);
      },
    );

    test(
      'LanRealtimeTransport.connect 收到 410 SPACE_UNBOUND 仍严格回滚停服并广播 remoteUnbindSignals',
      () async {
        const ch = MethodChannel('test/v11_7_lan_410_channel');
        final invoked = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (call) async {
              invoked.add(call.method);
              switch (call.method) {
                case 'getLocalLanAddress':
                  return <String, Object?>{'ok': true, 'host': '192.168.1.10'};
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.1.10',
                    'port': 48720,
                  };
                case 'connectLanPeer':
                  throw PlatformException(
                    code: 'SPACE_UNBOUND',
                    message: 'HTTP 410 SPACE_UNBOUND',
                    details: <String, Object?>{
                      'statusCode': 410,
                      'spaceIdHash': 'deadbeef00112233445566778899aabb',
                    },
                  );
                case 'stopLanService':
                  return <String, Object?>{'ok': true};
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(ch, null);
        });

        final transport = LanRealtimeTransport(
          channel: ch,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        addTearDown(transport.dispose);

        final unbindEvents = <RemoteUnbindSignal>[];
        final sub = transport.remoteUnbindSignals.listen(unbindEvents.add);
        addTearDown(sub.cancel);

        final ok = await transport.connect(
          const SyncTransportConfig(
            spaceId: 'spc_unbound_410',
            memberId: 'mem_a',
            deviceId: 'dev_a',
            lanHost: '192.168.1.20',
            lanPort: 48720,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(ok, isFalse);
        expect(transport.serverRunning, isFalse);
        expect(invoked.contains('stopLanService'), isTrue);
        expect(unbindEvents.length, 1);
      },
    );

    test(
      'autoReconnectFromSavedMeta 已配对且 transportKind==none 时默认启 LAN；未配对 0 网络',
      () async {
        final clock = _TestClock(1775200000000);
        // 单人未配对严禁调用工厂
        final solo = CoupleSpaceStore(
          initialMemberId: 'solo_m',
          initialDeviceId: 'solo_d',
          nowMsProvider: clock.call,
        );
        addTearDown(solo.dispose);
        var soloFactoryCalled = false;
        final soloRes = await solo.autoReconnectFromSavedMeta(
          <SyncTransportKind, CoupleSyncTransport Function()>{
            SyncTransportKind.lan: () {
              soloFactoryCalled = true;
              return MockSyncRelayHub().attachDevice(deviceId: 'solo_d');
            },
          },
        );
        expect(soloRes, isFalse);
        expect(soloFactoryCalled, isFalse);

        // 已配对但历史存档 transportKind == none -> 默认以 LAN 启动
        final paired = await _pairTwoStores(
          clock: clock,
          spaceId: 'spc_auto_lan_default',
        );
        final alice = paired.alice;
        addTearDown(() {
          alice.dispose();
          paired.bob.dispose();
        });
        expect(alice.space.transportKind, SyncTransportKind.none);

        var lanFactoryCalled = false;
        const autoCh = MethodChannel('test/v11_7_auto_reconnect_lan_channel');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(autoCh, (call) async {
              switch (call.method) {
                case 'getLocalLanAddress':
                  return <String, Object?>{'ok': true, 'host': '192.168.1.30'};
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.1.30',
                    'port': 48720,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'ok': true,
                    'running': true,
                    'discoveredPeers': const <Map<String, Object?>>[],
                  };
                case 'stopLanService':
                  return <String, Object?>{'ok': true};
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(autoCh, null);
        });
        final ok = await alice.autoReconnectFromSavedMeta(
          <SyncTransportKind, CoupleSyncTransport Function()>{
            SyncTransportKind.lan: () {
              lanFactoryCalled = true;
              return LanRealtimeTransport(
                channel: autoCh,
                listenNativeEventChannel: false,
                autoConnectDiscoveredPeers: false,
              );
            },
          },
        );
        expect(ok, isTrue);
        expect(lanFactoryCalled, isTrue);
        expect(alice.space.transportKind, SyncTransportKind.lan);
      },
    );

    test('dispose stops a listener whose start completed late', () async {
      const channel = MethodChannel('test/withyou_delayed_lan_start');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final startEntered = Completer<void>();
      final releaseStart = Completer<void>();
      String? nativeOwner;
      String? stoppedOwner;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startLanDiscoveryAndServer') {
          startEntered.complete();
          await releaseStart.future;
          nativeOwner = (call.arguments as Map)['listenerOwner'] as String?;
          return {'ok': true, 'host': '192.168.1.30', 'port': 48720};
        }
        if (call.method == 'stopLanService') {
          stoppedOwner = (call.arguments as Map)['listenerOwner'] as String?;
          if (stoppedOwner == nativeOwner) nativeOwner = null;
          return {'ok': true};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final lan = LanRealtimeTransport(
        channel: channel,
        listenNativeEventChannel: false,
        autoConnectDiscoveredPeers: false,
      );
      final connecting = lan.connect(
        const SyncTransportConfig(
          spaceId: 'space_late_start',
          memberId: 'member_a',
          deviceId: 'device_a',
        ),
      );
      await startEntered.future;
      await lan.dispose();
      releaseStart.complete();

      expect(await connecting, isFalse);
      expect(nativeOwner, isNull);
      expect(stoppedOwner, isNotNull);
      expect(lan.isServerRunning, isFalse);
    });

    test(
      'one rescan restarts a native listener that stopped after startup',
      () async {
        final paired = await _pairTwoStores(
          clock: _TestClock(1775200000000),
          spaceId: 'spc_rescan_restarts_listener',
        );
        const channel = MethodChannel('test/withyou_listener_recovery');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var nativeRunning = false;
        var starts = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'startLanDiscoveryAndServer':
              starts++;
              nativeRunning = true;
              return {'ok': true, 'host': '192.168.1.30', 'port': 48720};
            case 'listDiscoveredPeers':
            case 'rescanLanPeers':
              return {'ok': true, 'serverRunning': nativeRunning, 'peers': []};
            case 'stopLanService':
              nativeRunning = false;
              return {'ok': true};
            default:
              return null;
          }
        });
        final transport = LanRealtimeTransport(
          channel: channel,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        addTearDown(() async {
          await paired.alice.disconnectTransport(disposeTransport: true);
          paired.alice.dispose();
          paired.bob.dispose();
          messenger.setMockMethodCallHandler(channel, null);
        });

        expect(
          await paired.alice.autoConnectLanAfterPairing(
            existingTransport: transport,
          ),
          isTrue,
        );
        expect(starts, 1);
        expect(transport.isServerRunning, isTrue);
        nativeRunning = false;

        expect(await paired.alice.ensureLanListeningOrRescan(), isTrue);
        expect(starts, 2);
        expect(transport.isServerRunning, isTrue);
        expect(paired.alice.hasLiveConnectedPeer, isFalse);
        expect(await paired.alice.ensureLanListeningOrRescan(), isTrue);
        expect(starts, 2);
      },
    );

    testWidgets(
      'CoupleSyncCenterPage 主卡直显本机局域网状态条与模拟器 NAT 温和引导，且 CoupleCoManageCenterPage 在 320/360dp 窄屏零溢出零截断',
      (tester) async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(defaultSyncChannel, (call) async {
              switch (call.method) {
                case 'getLocalLanAddress':
                  return <String, Object?>{
                    'ok': true,
                    'serverRunning': true,
                    'host': '10.0.2.15',
                    'port': 48720,
                    'gateway': '10.0.2.2',
                    'allLanIps': <String>['10.0.2.15'],
                    'isLikelyEmulatorNat': true,
                  };
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '10.0.2.15',
                    'port': 48720,
                    'gateway': '10.0.2.2',
                    'allLanIps': <String>['10.0.2.15'],
                    'isLikelyEmulatorNat': true,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'ok': true,
                    'running': true,
                    'host': '10.0.2.15',
                    'port': 48720,
                    'gateway': '10.0.2.2',
                    'allLanIps': <String>['10.0.2.15'],
                    'isLikelyEmulatorNat': true,
                    'discoveredPeers': const <Map<String, Object?>>[],
                  };
                case 'stopLanService':
                  return <String, Object?>{'ok': true};
                default:
                  throw MissingPluginException('stubbed in test');
              }
            });

        final clock = _TestClock(1775300000000);
        final paired = await _pairTwoStores(
          clock: clock,
          spaceId: 'spc_ui_lan_diag',
        );
        final store = paired.alice;
        addTearDown(() {
          store.dispose();
          paired.bob.dispose();
        });

        final pack = GalleryThemePack.of(GalleryThemeId.warmPaper);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
          ambientTintEnabled: false,
        );

        // 1. SyncCenterPage 390×844：检查主卡直显本机状态条与模拟器 NAT 引导
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: pack),
            home: CoupleSyncCenterPage(store: store, theme: theme),
          ),
        );
        await tester.pump(const Duration(milliseconds: 160));
        await tester.pump(const Duration(milliseconds: 160));

        expect(
          find.byKey(const Key('sync_main_lan_status_strip')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('sync_nearby_refresh_btn')),
          findsOneWidget,
        );
        // 极简页面遵循零技术黑话规范：不直曝裸 IP/端口、adb 命令、模拟器调试提示或高级折叠面板
        expect(find.textContaining('10.0.2.15:48720'), findsNothing);
        expect(find.textContaining('adb forward'), findsNothing);
        expect(
          find.byKey(const Key('sync_emulator_nat_guide')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('sync_advanced_section_toggle')),
          findsNothing,
        );
        expect(find.byKey(const Key('local_lan_address_text')), findsNothing);

        // 点开「出示我的连线码」弹窗：展示纯净二维码且绝不暴露裸 IP/端口与开发者命令
        final showQrBtn = find.byKey(const Key('sync_show_my_lan_qr_btn'));
        expect(showQrBtn, findsOneWidget);
        await tester.ensureVisible(showQrBtn);
        await tester.tap(showQrBtn);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('sync_my_lan_qr_dialog')), findsOneWidget);
        expect(find.byKey(const Key('lan_fallback_qr_card')), findsOneWidget);
        expect(find.textContaining('10.0.2.15:48720'), findsNothing);
        expect(find.textContaining('10.0.2.2:48720'), findsNothing);
        await tester.tap(find.byKey(const Key('sync_qr_dialog_close_btn')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);

        // 2. CoupleCoManageCenterPage 320×640 & 360×780 窄屏零溢出，4 个 Tab 标签全部完整可见
        for (final size in const <Size>[Size(320, 640), Size(360, 780)]) {
          tester.view.physicalSize = size;
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.buildTheme(pack: pack),
              home: CoupleCoManageCenterPage(store: store, theme: theme),
            ),
          );
          await tester.pump(const Duration(milliseconds: 160));
          await tester.pump(const Duration(milliseconds: 160));
          expect(find.text('空间'), findsWidgets);
          expect(find.text('同步'), findsWidgets);
          expect(find.text('动态'), findsWidgets);
          expect(find.text('挑图'), findsWidgets);
          expect(tester.takeException(), isNull);
        }
      },
    );
  });

  group('3. 同屏双向弹幕模型、节流、跨机时钟锚定与 Follower -> Leader 双向防丢', () {
    test(
      'CoViewDanmaku.sanitizeText 净化控制字符/换行并按 runes 安全截断 <= 40，CoViewState 旧版向后兼容且限 12 条',
      () {
        // 控制字符与换行折空格
        final cleaned = CoViewDanmaku.sanitizeText(
          '  \u0000海风\n真温柔\t\r\n  还有落日\u0007  ',
        );
        expect(cleaned, '海风 真温柔 还有落日');

        // 超过 40 个 runes（含 emoji 代理对），严禁截断半个代理对
        final rawEmoji = '${'🌸' * 45}尾部溢出';
        final truncated = CoViewDanmaku.sanitizeText(rawEmoji);
        expect(truncated.runes.length, CoViewDanmaku.maxTextLength);
        expect(truncated, '🌸' * 40);

        // 旧版 CoViewState JSON（不含 activeDanmaku 与 signalSenderDeviceId）100% 兼容
        final legacyState = CoViewState.fromJson(const <String, Object?>{
          'sessionId': 'cv_legacy',
          'activeAlbumId': 'alb_1',
          'activePhotoId': 'p_1',
          'leaderMemberId': 'mem_a',
          'leaderDeviceId': 'dev_a',
          'updatedAtMs': 1775400000000,
          'isFollowing': true,
        });
        expect(legacyState.activeDanmaku, isEmpty);
        expect(legacyState.signalSenderDeviceId, isNull);
        expect(legacyState.effectiveSenderDeviceId, 'dev_a');

        // 超过 12 条活跃弹幕自动仅保留最新 12 条
        final many = List<CoViewDanmaku>.generate(
          16,
          (i) => CoViewDanmaku(
            danmakuId: 'dmk_$i',
            senderMemberId: 'mem_a',
            senderDeviceId: 'dev_a',
            senderName: '林晚',
            photoId: 'p_1',
            text: '第$i条弹幕',
            emittedAtMs: 1775400000000 + i * 100,
          ),
        );
        final capped = legacyState.copyWith(activeDanmaku: many);
        expect(capped.activeDanmaku.length, CoViewState.maxActiveDanmaku);
        expect(capped.activeDanmaku.first.danmakuId, 'dmk_4');
        expect(capped.activeDanmaku.last.danmakuId, 'dmk_15');
      },
    );

    test(
      'emitCoViewDanmaku 800ms 冷却 + 10s 滑窗 6 条 + 暗室拦截 + danmakuLocalAnchorMs 跨机时钟免疫',
      () async {
        final clock = _TestClock(1775500000000);
        final paired = await _pairTwoStores(
          clock: clock,
          spaceId: 'spc_danmaku_rate',
        );
        final alice = paired.alice;
        final bob = paired.bob;
        addTearDown(() {
          alice.dispose();
          bob.dispose();
        });

        final hub = MockSyncRelayHub(nowMsProvider: clock.call);
        await alice.connectTransport(
          hub.attachDevice(deviceId: alice.myDeviceId),
        );
        await bob.connectTransport(hub.attachDevice(deviceId: bob.myDeviceId));

        // 暗室路径与空白文本一律拦截
        expect(
          await alice.emitCoViewDanmaku(
            text: '暗室不能发',
            photoId: 'private_vault/photo_1',
          ),
          isFalse,
        );
        expect(
          await alice.emitCoViewDanmaku(text: '   \n\t  ', photoId: 'p_1'),
          isFalse,
        );

        // 第 1 条成功
        expect(
          await alice.emitCoViewDanmaku(
            text: '这张太好看了',
            photoId: 'p_1',
            albumId: 'alb_1',
          ),
          isTrue,
        );
        expect(alice.coViewState?.activeDanmaku.length, 1);

        // 500ms 内再次发送 -> 被 800ms 冷却拦截
        clock.advance(500);
        expect(
          await alice.emitCoViewDanmaku(text: '刷屏测试', photoId: 'p_1'),
          isFalse,
        );

        // 间隔 900ms 连续发满 10 秒滑窗 6 条
        for (var i = 2; i <= 6; i++) {
          clock.advance(900);
          expect(
            await alice.emitCoViewDanmaku(text: '第$i条', photoId: 'p_1'),
            isTrue,
          );
        }
        // 第 7 条仍在 10 秒滑窗内 -> 限流拒绝
        clock.advance(900);
        expect(
          await alice.emitCoViewDanmaku(text: '第7条被限流', photoId: 'p_1'),
          isFalse,
        );

        // 推进超过 10 秒滑窗 -> 恢复放行
        clock.advance(6000);
        expect(
          await alice.emitCoViewDanmaku(text: '窗口恢复后成功', photoId: 'p_1'),
          isTrue,
        );

        // 跨机时钟差免疫：远端时间落后 10 分钟或领先 10 分钟，首次见到时锚定本机 nowMs 且后续稳定不变
        final anchorNow = clock.nowMs;
        final anchorPast = alice.danmakuLocalAnchorMs(
          'remote_dmk_past',
          anchorNow - 600000,
        );
        expect(anchorPast, anchorNow);
        clock.advance(3000);
        expect(
          alice.danmakuLocalAnchorMs('remote_dmk_past', anchorNow - 600000),
          anchorNow,
        );
      },
    );

    test(
      'P0 双向同屏信令：Follower 发涟漪与弹幕被 Leader 完整合入且绝不覆写 Leader 当前翻页',
      () async {
        final clockA = _TestClock(1775600000000);
        // 故意让 Follower B 时钟比 Leader A 慢 15 秒，验证跨机时钟差下也不被误判过期或覆盖
        final clockB = _TestClock(1775600000000 - 15000);

        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_a',
          initialDeviceId: 'dev_a_leader',
          initialDisplayName: '林晚',
          nowMsProvider: clockA.call,
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_b',
          initialDeviceId: 'dev_b_follower',
          initialDisplayName: '周序',
          nowMsProvider: clockB.call,
        );
        addTearDown(() {
          alice.dispose();
          bob.dispose();
        });

        final invite = await alice.createWaxPairingInvite(
          customSpaceId: 'spc_coview_bidir',
        );
        await bob.acceptWaxPairingInvite(invite, myDisplayName: '周序');
        alice.completePairingWithPartner(
          partnerMemberId: bob.myMemberId,
          partnerDisplayName: '周序',
          partnerDeviceId: bob.myDeviceId,
          partnerPublicKeyB64: bob.myPublicKeyB64,
        );

        final hub = MockSyncRelayHub(nowMsProvider: clockA.call);
        await alice.connectTransport(
          hub.attachDevice(deviceId: alice.myDeviceId),
        );
        await bob.connectTransport(hub.attachDevice(deviceId: bob.myDeviceId));

        // 1. Alice 作为 Leader 翻到 photo_a_1 并广播
        await alice.broadcastCoViewState(
          sessionId: 'cv_bidir',
          activeAlbumId: 'alb_trip',
          activePhotoId: 'photo_a_1',
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(bob.coViewState?.activePhotoId, 'photo_a_1');
        expect(bob.coViewState?.leaderDeviceId, alice.myDeviceId);

        // 2. Leader 立刻翻到 photo_a_2，同时 Follower 在旧画面发涟漪 + 弹幕
        clockA.advance(200);
        await alice.broadcastCoViewState(
          sessionId: 'cv_bidir',
          activeAlbumId: 'alb_trip',
          activePhotoId: 'photo_a_2',
        );

        // Follower B 发指尖涟漪与弹幕（注意 B 的 leaderDeviceId 仍是 alice.myDeviceId，但 signalSenderDeviceId 是 bob.myDeviceId！）
        clockB.advance(1000);
        await bob.emitCoViewRipple(
          normalizedX: 0.42,
          normalizedY: 0.58,
          label: '超喜欢',
        );
        clockB.advance(1000);
        final sentDanmaku = await bob.emitCoViewDanmaku(
          text: '看这里光影好绝！',
          photoId: 'photo_a_1',
          albumId: 'alb_trip',
        );
        expect(sentDanmaku, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // 核心验收：
        // - Leader A 必须收到 Follower B 的涟漪和弹幕（未被当作自回环丢弃）
        // - Leader A 当前 activePhotoId 必须严格维持 'photo_a_2'（绝不被 Follower 旧图覆写！）
        // - 同屏人数更新为 2（包含 A 和 B）
        final leaderState = alice.coViewState!;
        expect(leaderState.activePhotoId, 'photo_a_2');
        expect(leaderState.leaderDeviceId, alice.myDeviceId);
        expect(
          leaderState.activeRipples.any(
            (r) => r.senderMemberId == bob.myMemberId && r.label == '超喜欢',
          ),
          isTrue,
        );
        expect(
          leaderState.activeDanmaku.any(
            (d) =>
                d.senderDeviceId == bob.myDeviceId &&
                d.text == '看这里光影好绝！',
          ),
          isTrue,
        );
        expect(alice.activeCoViewParticipantCount, 2);

        // 锚定检查：远端弹幕虽来自慢 15s 的时钟，但本机锚点在 clockA 附近，不会立刻过期
        final bobDmk = leaderState.activeDanmaku.firstWhere(
          (d) => d.senderDeviceId == bob.myDeviceId,
        );
        final anchored = alice.danmakuLocalAnchorMs(
          bobDmk.danmakuId,
          bobDmk.emittedAtMs,
        );
        expect(anchored, greaterThanOrEqualTo(clockA.nowMs - 500));
      },
    );

    test(
      'LanRealtimeTransport & CloudSyncTransport 同毫秒连发 signalId 不碰撞，且 leaderKey 按真实发件设备隔离',
      () async {
        const fixedNow = 1775700000000;

        // 1. LanRealtimeTransport
        const lanCh = MethodChannel('test/v11_7_lan_coview_seq_channel');
        final lanSignalIds = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(lanCh, (call) async {
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              switch (call.method) {
                case 'getLocalLanAddress':
                  return <String, Object?>{'ok': true, 'host': '192.168.1.11'};
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.1.11',
                    'port': 48720,
                  };
                case 'connectLanPeer':
                  return <String, Object?>{'ok': true, 'peerId': 'dev_b'};
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'ok': true,
                    'running': true,
                    'discoveredPeers': const <Map<String, Object?>>[],
                  };
                case 'sendLanFrame':
                  if (args['frameKind'] == 'co_view') {
                    final raw = jsonDecode(
                      utf8.decode(args['payloadBytes'] as Uint8List),
                    ) as Map;
                    lanSignalIds.add(raw['signalId'] as String);
                  }
                  return <String, Object?>{'ok': true, 'bytesSent': 64};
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

        final lanTransport = LanRealtimeTransport(
          channel: lanCh,
          nowMsProvider: () => fixedNow,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
          coViewEncryptor: ({
            required String spaceId,
            required String memberId,
            required String deviceId,
            required String signalId,
            required int sentAtMs,
            required String plaintextJson,
          }) async => EncryptedCoViewEnvelope(
            envelopeId: 'env_$signalId',
            sentAtMs: sentAtMs,
            senderMemberId: memberId,
            senderDeviceId: deviceId,
            keyVersion: 1,
            nonceB64: base64Encode(List<int>.filled(12, 1)),
            ciphertextB64: base64Encode(utf8.encode(plaintextJson)),
            authTagB64: base64Encode(List<int>.filled(16, 2)),
          ),
          coViewDecryptor: ({
            required String spaceId,
            required EncryptedCoViewEnvelope envelope,
          }) async => utf8.decode(base64Decode(envelope.ciphertextB64)),
        );
        addTearDown(lanTransport.dispose);

        await lanTransport.connect(
          const SyncTransportConfig(
            spaceId: 'spc_seq_iso',
            memberId: 'mem_a',
            deviceId: 'dev_a',
            lanHost: '192.168.1.22',
            lanPort: 48720,
          ),
        );

        final s0 = CoViewState(
          sessionId: 'cv_seq',
          activeAlbumId: 'alb_1',
          activePhotoId: 'p_1',
          leaderMemberId: 'mem_a',
          leaderDeviceId: 'dev_a',
          signalSenderDeviceId: 'dev_a',
          updatedAtMs: fixedNow,
        );
        await lanTransport.sendCoViewSignal(s0);
        await lanTransport.sendCoViewSignal(s0);
        expect(lanSignalIds.length, 2);
        expect(lanSignalIds[0], isNot(equals(lanSignalIds[1])));

        // 验证 LAN 收包 leaderKey 按真实发件设备隔离：
        // 先收到 dev_a 的高时间戳帧，再收到 dev_b（同 leaderDeviceId=dev_a，但 signalSenderDeviceId=dev_b 且时间落后 5s）的帧，必须全部放行！
        final lanReceived = <CoViewState>[];
        final lanSub = lanTransport.inboundCoViewSignals.listen(
          lanReceived.add,
        );
        addTearDown(lanSub.cancel);

        Uint8List wrapLanCoView(CoViewState st, String sigId, int sentAt) {
          return Uint8List.fromList(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'frameKind': 'co_view',
                'spaceId': 'spc_seq_iso',
                'signalId': sigId,
                'sentAtMs': sentAt,
                'ttlMs': 60000,
                'encryptedSignal': EncryptedCoViewEnvelope(
                  envelopeId: 'env_$sigId',
                  sentAtMs: sentAt,
                  senderMemberId: st.leaderMemberId,
                  senderDeviceId: st.effectiveSenderDeviceId,
                  keyVersion: 1,
                  nonceB64: base64Encode(List<int>.filled(12, 3)),
                  ciphertextB64: base64Encode(
                    utf8.encode(jsonEncode(st.toJson())),
                  ),
                  authTagB64: base64Encode(List<int>.filled(16, 4)),
                ).toJson(),
              }),
            ),
          );
        }

        lanTransport.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_a',
          'payloadBytes': wrapLanCoView(s0, 'sig_a_1', fixedNow + 1000),
        });
        final followerLagging = s0.copyWith(
          signalSenderDeviceId: 'dev_b',
          updatedAtMs: fixedNow - 5000,
        );
        lanTransport.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_b',
          'payloadBytes': wrapLanCoView(
            followerLagging,
            'sig_b_1',
            fixedNow - 5000,
          ),
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(lanReceived.length, 2);
        expect(lanReceived.last.effectiveSenderDeviceId, 'dev_b');

        // 2. CloudSyncTransport 同样验证同毫秒 seq 不碰撞 + 设备隔离
        final wsConnector = _FakeCloudWsConnector();
        final cloudTransport = CloudSyncTransport(
          httpClient: _FakeCloudHttpClient(),
          webSocketConnector: wsConnector,
          nowMsProvider: () => fixedNow,
          coViewEncryptor: ({
            required String spaceId,
            required String memberId,
            required String deviceId,
            required String signalId,
            required int sentAtMs,
            required String plaintextJson,
          }) async => EncryptedCoViewEnvelope(
            envelopeId: 'cenv_$signalId',
            sentAtMs: sentAtMs,
            senderMemberId: memberId,
            senderDeviceId: deviceId,
            keyVersion: 1,
            nonceB64: base64Encode(List<int>.filled(12, 5)),
            ciphertextB64: base64Encode(utf8.encode(plaintextJson)),
            authTagB64: base64Encode(List<int>.filled(16, 6)),
          ),
          coViewDecryptor: ({
            required String spaceId,
            required EncryptedCoViewEnvelope envelope,
          }) async => utf8.decode(base64Decode(envelope.ciphertextB64)),
        );
        addTearDown(cloudTransport.dispose);

        await cloudTransport.connect(
          const SyncTransportConfig(
            spaceId: 'spc_cloud_seq',
            memberId: 'mem_a',
            deviceId: 'dev_a',
            cloudBaseUrl: 'https://sync.withyou.example',
            sessionToken: 'tok_test_123456',
          ),
        );
        await cloudTransport.sendCoViewSignal(s0);
        await cloudTransport.sendCoViewSignal(s0);
        final ws = wsConnector.sockets.single;
        final cloudSentIds = ws.sentTexts
            .map((t) => jsonDecode(t) as Map)
            .where((m) => m['type'] == 'co_view_signal')
            .map((m) => m['signalId'] as String)
            .toList(growable: false);
        expect(cloudSentIds.length, 2);
        expect(cloudSentIds[0], isNot(equals(cloudSentIds[1])));

        final cloudReceived = <CoViewState>[];
        final cloudSub = cloudTransport.inboundCoViewSignals.listen(
          cloudReceived.add,
        );
        addTearDown(cloudSub.cancel);

        String wrapCloudCoView(CoViewState st, String sigId, int sentAt) {
          return jsonEncode(<String, Object?>{
            'type': 'co_view_signal',
            'spaceId': 'spc_cloud_seq',
            'signalId': sigId,
            'sentAtMs': sentAt,
            'ttlMs': 60000,
            'senderMemberId': st.leaderMemberId,
            'senderDeviceId': st.effectiveSenderDeviceId,
            'keyVersion': 1,
            'nonceB64': base64Encode(List<int>.filled(12, 7)),
            'ciphertextB64': base64Encode(utf8.encode(jsonEncode(st.toJson()))),
            'authTagB64': base64Encode(List<int>.filled(16, 8)),
          });
        }

        ws.pushServerText(wrapCloudCoView(s0, 'csig_a', fixedNow + 1000));
        ws.pushServerText(
          wrapCloudCoView(followerLagging, 'csig_b', fixedNow - 5000),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(cloudReceived.length, 2);
        expect(cloudReceived.last.effectiveSenderDeviceId, 'dev_b');
      },
    );
  });

  group('4. 双人时光胶囊同步闭环与离线/实时送达精确区分', () {
    test(
      'CoupleSyncMergeEngine._applyCapsuleOpen 对已开启胶囊幂等返回 duplicateIgnored',
      () {
        final engine = CoupleSyncMergeEngine();
        const deliver = SyncOp(
          opId: 'op_cap_deliver',
          spaceId: 'spc_cap_idem',
          type: SyncOpType.capsuleDeliver,
          entityId: 'cap_idem_1',
          authorMemberId: 'mem_a',
          deviceId: 'dev_a',
          hlc: HlcTimestamp(
            physicalMs: 1775800000000,
            logicalCounter: 1,
            deviceId: 'dev_a',
          ),
          payload: <String, Object?>{
            'title': '周年信',
            'unlockAtMs': 1775900000000,
            'sealedCiphertextB64': 'v2_enc_stub',
          },
        );
        const open1 = SyncOp(
          opId: 'op_cap_open_1',
          spaceId: 'spc_cap_idem',
          type: SyncOpType.capsuleOpen,
          entityId: 'cap_idem_1',
          authorMemberId: 'mem_b',
          deviceId: 'dev_b',
          hlc: HlcTimestamp(
            physicalMs: 1775800001000,
            logicalCounter: 1,
            deviceId: 'dev_b',
          ),
          payload: <String, Object?>{'openedAtMs': 1775800001000},
        );
        const open2 = SyncOp(
          opId: 'op_cap_open_2',
          spaceId: 'spc_cap_idem',
          type: SyncOpType.capsuleOpen,
          entityId: 'cap_idem_1',
          authorMemberId: 'mem_a',
          deviceId: 'dev_a',
          hlc: HlcTimestamp(
            physicalMs: 1775800002000,
            logicalCounter: 2,
            deviceId: 'dev_a',
          ),
          payload: <String, Object?>{'openedAtMs': 1775800002000},
        );

        expect(engine.applyOp(deliver).outcome, MergeApplyOutcome.applied);
        expect(engine.applyOp(open1).outcome, MergeApplyOutcome.applied);
        expect(engine.capsules['cap_idem_1']?.isOpened, isTrue);
        // 再次收到新的 capsuleOpen Op 必须幂等短路
        expect(
          engine.applyOp(open2).outcome,
          MergeApplyOutcome.duplicateIgnored,
        );
      },
    );

    test(
      '完整胶囊端到端双向闭环：保留 sealStyle/纪念日/附图/留声 + 伴侣破蜡回执回放发件方 + 区分离线入队与实时送达',
      () async {
        // 模拟原生胶囊字节加解密（真实端到端测试用简单可逆包装模拟 AES-GCM 28+ 字节输出）
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(defaultSyncChannel, (call) async {
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              switch (call.method) {
                case 'encryptMediaBlob':
                  final plain = args['plainBytes'] as Uint8List;
                  final header = List<int>.filled(28, 0x5A);
                  return <String, Object?>{
                    'encryptedBytes': Uint8List.fromList(<int>[
                      ...header,
                      ...plain,
                    ]),
                  };
                case 'decryptMediaBlob':
                  final enc = args['encryptedBytes'] as Uint8List;
                  if (enc.length < 28) return null;
                  return <String, Object?>{
                    'plainBytes': Uint8List.fromList(enc.sublist(28)),
                  };
                default:
                  throw MissingPluginException('stubbed in test');
              }
            });

        final clock = _TestClock(1775900000000);
        final paired = await _pairTwoStores(
          clock: clock,
          spaceId: 'spc_capsule_full_loop',
        );
        final aliceSpace = paired.alice;
        final bobSpace = paired.bob;
        final aliceLib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final bobLib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final aliceRituals = RitualsStore();
        final bobRituals = RitualsStore();
        final aliceBridge = CoupleLibraryBridge(
          libraryStore: aliceLib,
          coupleSpaceStore: aliceSpace,
          ritualsStore: aliceRituals,
        );
        final bobBridge = CoupleLibraryBridge(
          libraryStore: bobLib,
          coupleSpaceStore: bobSpace,
          ritualsStore: bobRituals,
        );
        addTearDown(() {
          aliceBridge.dispose();
          bobBridge.dispose();
          aliceSpace.dispose();
          bobSpace.dispose();
          aliceLib.dispose();
          bobLib.dispose();
          aliceRituals.dispose();
          bobRituals.dispose();
        });

        // 1. 先测离线态投递：lastRemoteCapsuleDeliveredLive 必须为 false，isOpPendingOutbound 为 true
        final offlineRes = await aliceSpace.deliverRemoteTimeCapsule(
          capsuleId: 'cap_offline_check',
          title: '离线封存信',
          unlockAtMs: clock.nowMs + 86400000,
          sealedCiphertextB64: 'v2_enc_offline_stub',
          sealStyle: WaxSealStyle.crimsonSea.storageKey,
          linkedAnniversaryTitle: '初遇纪念日',
        );
        expect(offlineRes.didMutateState, isTrue);
        expect(aliceSpace.lastRemoteCapsuleDeliveredLive, isFalse);
        expect(aliceSpace.isOpPendingOutbound(offlineRes.opId), isTrue);

        // 2. 连上双端传输，测实时投递 + 完整元数据/附图/留声 + 伴侣启封回执回放发件方
        final hub = MockSyncRelayHub(nowMsProvider: clock.call);
        await aliceSpace.connectTransport(
          hub.attachDevice(deviceId: aliceSpace.myDeviceId),
        );
        await bobSpace.connectTransport(
          hub.attachDevice(deviceId: bobSpace.myDeviceId),
        );
        await aliceSpace.syncNow();
        await bobSpace.syncNow();

        const voice = VoiceNoteAttachment(
          voiceFileName: 'vn_capsule_test_01.m4a',
          durationMs: 6200,
          waveformBars: <double>[0.2, 0.7, 0.5, 0.9],
          recordedAtMs: 1775900000000,
        );
        final unlockAt = DateTime.fromMillisecondsSinceEpoch(
          clock.nowMs + 3600000,
        );
        await aliceBridge.deliverTimeCapsuleAndSync(
          title: '写给明年夏天的我们',
          body: '那晚海风吹过灯塔，愿我们一直并肩看海。',
          unlockAt: unlockAt,
          senderLabel: '林晚',
          sealStyle: WaxSealStyle.pineStar,
          linkedAnniversaryTitle: '一周年纪念日',
          attachedPhotoPaths: const <String>['assets/sample/demo.jpg'],
          voiceNote: voice,
        );
        await aliceBridge.flushPendingBridgeTasks();
        await aliceSpace.syncNow();
        await bobSpace.syncNow();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // 实时送达标志必须为 true
        expect(aliceSpace.lastRemoteCapsuleDeliveredLive, isTrue);

        // 伴侣 Bob 收到未启封胶囊：破蜡前正文为空，印章样式与关联纪念日已透传
        final aliceLocal = aliceRituals.timeCapsules.firstWhere(
          (c) => c.title == '写给明年夏天的我们',
        );
        final bobReceived = bobRituals.timeCapsuleById(aliceLocal.id);
        expect(bobReceived, isNotNull);
        expect(bobReceived!.isOpened, isFalse);
        expect(bobReceived.body, isEmpty);
        expect(bobReceived.sealedCiphertextB64, isNotNull);
        expect(bobReceived.sealStyle, WaxSealStyle.pineStar);
        expect(bobReceived.linkedAnniversaryTitle, '一周年纪念日');

        // 安全红队（R2-NS-10）：未到期且未开启 canEarlyOpen 的伴侣密文胶囊，传 early: true 必须被安全拦截返回 null 且不泄露明文元数据
        final blockedEarlyOpen = await bobBridge.openPartnerTimeCapsuleAndSync(
          aliceLocal.id,
          early: true,
          now: DateTime.fromMillisecondsSinceEpoch(clock.nowMs + 5000),
        );
        expect(blockedEarlyOpen, isNull);
        final stillSealedBob = bobRituals.timeCapsuleById(aliceLocal.id)!;
        expect(stillSealedBob.isOpened, isFalse);
        expect(stillSealedBob.body, isEmpty);
        expect(stillSealedBob.attachedPhotoPaths, isEmpty);
        expect(stillSealedBob.voiceNote, isNull);

        // 到达启封时间后，伴侣 Bob 破蜡启封：完整解密正文、署名、印章、纪念日、附图与留声并回传 capsuleOpen
        final openedByBob = await bobBridge.openPartnerTimeCapsuleAndSync(
          aliceLocal.id,
          now: unlockAt.add(const Duration(minutes: 1)),
        );
        expect(openedByBob, isNotNull);
        expect(openedByBob!.isOpened, isTrue);
        expect(openedByBob.body, '那晚海风吹过灯塔，愿我们一直并肩看海。');
        expect(openedByBob.sealStyle, WaxSealStyle.pineStar);
        expect(openedByBob.linkedAnniversaryTitle, '一周年纪念日');
        expect(
          openedByBob.attachedPhotoPaths,
          contains('assets/sample/demo.jpg'),
        );
        expect(openedByBob.voiceNote?.voiceFileName, voice.voiceFileName);

        await bobBridge.flushPendingBridgeTasks();
        await bobSpace.syncNow();
        await aliceSpace.syncNow();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // 发件方 Alice 收到远端 capsuleOpen 后，本地 RitualsStore 胶囊同步进入已启封状态！
        expect(aliceSpace.mergeEngine.capsules[aliceLocal.id]?.isOpened, isTrue);
        expect(aliceRituals.timeCapsuleById(aliceLocal.id)?.isOpened, isTrue);
      },
    );
  });

  group('5. 技术黑话清零与架构铁律静态守卫', () {
    test('独占 3 个 UI 页面无技术黑话残留，且 9 个 Dart 生产文件无非法导入与 shrinkWrap', () {
      const dartProdFiles = <String>[
        'lib/models/couple_space_model.dart',
        'lib/services/sync/lan_realtime_transport.dart',
        'lib/services/sync/cloud_sync_transport.dart',
        'lib/services/sync/couple_sync_merge_engine.dart',
        'lib/services/sync/couple_space_store.dart',
        'lib/services/sync/couple_library_bridge.dart',
        'lib/pages/couple_space_hub_page.dart',
        'lib/pages/couple_sync_center_page.dart',
        'lib/pages/couple_co_manage_center_page.dart',
      ];
      for (final rel in dartProdFiles) {
        final content = File(rel).readAsStringSync();
        expect(
          content.contains('package:flutter/material.dart'),
          isFalse,
          reason: '$rel 不得引入 package:flutter/material.dart',
        );
        expect(
          content.contains('shrinkWrap: true'),
          isFalse,
          reason: '$rel 不得使用 shrinkWrap: true',
        );
      }

      const uiPages = <String>[
        'lib/pages/couple_space_hub_page.dart',
        'lib/pages/couple_sync_center_page.dart',
        'lib/pages/couple_co_manage_center_page.dart',
      ];
      // 提取单/双引号面向用户的中文可见字符串，检查不得残留技术黑话
      final stringLiteralPattern = RegExp(r'''(['"])((?:\\.|(?!\1).)*)\1''');
      final jargonPattern = RegExp(
        r'\b(mDNS|NSD|AES-256-GCM|AES-256|Cloudflare Workers|E2EE|X25519|JSON|Vault)\b|withyou://',
        caseSensitive: false,
      );
      for (final rel in uiPages) {
        final lines = File(rel).readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i].trim();
          if (line.startsWith('//') ||
              line.startsWith('///') ||
              line.startsWith('import ')) {
            continue;
          }
          // 跳过 Key('...') / 路由名 / 技术错误码字段键名
          if (line.contains('Key(') || line.contains('errorCode')) continue;
          for (final m in stringLiteralPattern.allMatches(line)) {
            final literal = m.group(2) ?? '';
            // 仅校验含中文字符的面向用户可见文案
            if (!RegExp(r'[\u4e00-\u9fff]').hasMatch(literal)) continue;
            expect(
              jargonPattern.hasMatch(literal),
              isFalse,
              reason: '$rel:${i + 1} 面向用户文案残留技术黑话: "$literal"',
            );
          }
        }
      }
    });
  });
}
