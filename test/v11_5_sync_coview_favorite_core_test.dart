import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/sync/webdav_sync_transport.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#2A2220',
      secondaryHex: '#3A2E2B',
      highlightHex: '#DDA8B3',
      isLight: false,
    );

PhotoItem _makeTestPhoto(
  String id, {
  String assetPath = 'assets/sample/demo.jpg',
  String? sha256,
  String caption = '晚风微凉',
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: '19:20',
    dateLabel: '2026.06.01',
    caption: caption,
    aspectHint: 'portrait',
    location: '青岛',
    createdAtMs: 1780000000000,
    takenAtMs: 1780000000000,
    takenTimeSource: 'manual',
    sha256: sha256,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. 收藏红心死锁根治、本地持久化布尔收藏与双击默认缩放', () {
    test(
      'CoupleSyncMergeEngine.likedMemberIdsFor 在 _photos 未建档时回退聚合 _heartClocks，打破点心死锁',
      () async {
        final alice = CoupleSpaceStore(
          initialMemberId: 'mem_a',
          initialDeviceId: 'dev_a',
          initialDisplayName: '林晚',
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'mem_b',
          initialDeviceId: 'dev_b',
          initialDisplayName: '周序',
        );
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);

        final hub = MockSyncRelayHub();
        final invite = await alice.createWaxPairingInvite(
          customSpaceId: 'spc_heart_fix',
        );
        await bob.acceptWaxPairingInvite(invite, myDisplayName: '周序');
        alice.completePairingWithPartner(
          partnerMemberId: bob.myMemberId,
          partnerDisplayName: '周序',
          partnerDeviceId: bob.myDeviceId,
          partnerPublicKeyB64: bob.myPublicKeyB64,
        );
        await alice.connectTransport(hub.attachDevice(deviceId: alice.myDeviceId));
        await bob.connectTransport(hub.attachDevice(deviceId: bob.myDeviceId));

        // 模拟配对前旧照：尚未进入 _mergeEngine.photos
        const legacyPhotoId = 'legacy_prepair_photo_01';
        expect(alice.mergeEngine.photos.containsKey(legacyPhotoId), isFalse);
        expect(alice.dualHeartStateOf(legacyPhotoId), DualHeartState.none);

        // Alice 点赞 -> 立刻变为 mineOnly
        await alice.toggleDualHeart(photoId: legacyPhotoId, liked: true);
        expect(
          alice.mergeEngine.likedMemberIdsFor(legacyPhotoId),
          equals(<String>{'mem_a'}),
        );
        expect(alice.dualHeartStateOf(legacyPhotoId), DualHeartState.mineOnly);

        // 同步到 Bob -> Bob 看到 partnerOnly
        await alice.syncNow();
        await bob.syncNow();
        expect(bob.dualHeartStateOf(legacyPhotoId), DualHeartState.partnerOnly);

        // Bob 也点赞 -> 双方升华 mutual
        await bob.toggleDualHeart(photoId: legacyPhotoId, liked: true);
        await bob.syncNow();
        await alice.syncNow();
        expect(alice.dualHeartStateOf(legacyPhotoId), DualHeartState.mutual);
        expect(bob.dualHeartStateOf(legacyPhotoId), DualHeartState.mutual);

        // Alice 取消收藏 -> 立刻回退 partnerOnly
        await alice.toggleDualHeart(photoId: legacyPhotoId, liked: false);
        expect(alice.dualHeartStateOf(legacyPhotoId), DualHeartState.partnerOnly);

        // 后续补推 photoUpsert 到达时与 _heartClocks 100% 一致
        await alice.addPhoto(
          photoId: legacyPhotoId,
          albumId: 'alb_legacy',
          sha256: SyncCryptoHelper.sha256Hex('legacy_photo_bytes'),
        );
        expect(alice.dualHeartStateOf(legacyPhotoId), DualHeartState.partnerOnly);
      },
    );

    test(
      'MemoryInteractionStore 布尔收藏持久化落盘、纳入 isFeaturedPhoto、暗室快照对称且不被远端双心覆盖 extraHearts',
      () async {
        const storageChannel = MethodChannel('couple_photo_prototype/storage');
        final files = <String, String>{};
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(storageChannel, (call) async {
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              final fileName = (args['fileName'] as String?) ?? 'memories_state.json';
              switch (call.method) {
                case 'read':
                  return files[fileName];
                case 'write':
                  files[fileName] = args['content'] as String;
                  return true;
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(storageChannel, null);
        });

        final store = MemoryInteractionStore(useDetailedStorage: false);
        addTearDown(store.dispose);
        await store.load();

        expect(store.isFavorite('p1'), isFalse);
        expect(store.isFeaturedPhoto('p1'), isFalse);

        expect(store.toggleFavorite('p1'), isTrue);
        expect(store.isFavorite('p1'), isTrue);
        expect(store.isFeaturedPhoto('p1'), isTrue);
        expect(store.extraHeartsFor('p1'), 0);

        store.addHearts('p1', count: 15);
        await store.flush();

        // 冷重启恢复
        final reloaded = MemoryInteractionStore(useDetailedStorage: false);
        addTearDown(reloaded.dispose);
        await reloaded.load();
        expect(reloaded.isFavorite('p1'), isTrue);
        expect(reloaded.isFeaturedPhoto('p1'), isTrue);
        expect(reloaded.extraHeartsFor('p1'), 15);

        // 暗室迁入迁出快照对称保留 favoritePhotoIds
        final snap = await reloaded.exportAndRemoveInteractions(<String>['p1']);
        expect(reloaded.isFavorite('p1'), isFalse);
        expect((snap['favoritePhotoIds'] as List), contains('p1'));
        await reloaded.importInteractions(snap, transferOpId: 'vault_op_fav_1');
        expect(reloaded.isFavorite('p1'), isTrue);
        expect(reloaded.extraHeartsFor('p1'), 15);

        // 再点取消收藏
        expect(reloaded.toggleFavorite('p1'), isFalse);
        expect(reloaded.isFavorite('p1'), isFalse);

        // 验证 CoupleLibraryBridge 远端回放 dualHeartToggle 绝不暴力覆盖 extraHearts
        final hub = MockSyncRelayHub();
        final libA = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final libB = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final spaceA = CoupleSpaceStore(
          initialMemberId: 'mem_a',
          initialDeviceId: 'dev_a',
          initialDisplayName: '林晚',
        );
        final spaceB = CoupleSpaceStore(
          initialMemberId: 'mem_b',
          initialDeviceId: 'dev_b',
          initialDisplayName: '周序',
        );
        final intA = MemoryInteractionStore(useDetailedStorage: false);
        final intB = MemoryInteractionStore(useDetailedStorage: false);
        addTearDown(() {
          libA.dispose();
          libB.dispose();
          spaceA.dispose();
          spaceB.dispose();
          intA.dispose();
          intB.dispose();
        });

        final inv = await spaceA.createWaxPairingInvite(customSpaceId: 'spc_fav_iso');
        await spaceB.acceptWaxPairingInvite(inv, myDisplayName: '周序');
        spaceA.completePairingWithPartner(
          partnerMemberId: spaceB.myMemberId,
          partnerDisplayName: '周序',
          partnerDeviceId: spaceB.myDeviceId,
          partnerPublicKeyB64: spaceB.myPublicKeyB64,
        );
        await spaceA.connectTransport(hub.attachDevice(deviceId: spaceA.myDeviceId));
        await spaceB.connectTransport(hub.attachDevice(deviceId: spaceB.myDeviceId));

        final bridgeA = CoupleLibraryBridge(
          libraryStore: libA,
          coupleSpaceStore: spaceA,
          interactionStore: intA,
        );
        final bridgeB = CoupleLibraryBridge(
          libraryStore: libB,
          coupleSpaceStore: spaceB,
          interactionStore: intB,
        );
        addTearDown(() {
          bridgeA.dispose();
          bridgeB.dispose();
        });

        intB.addHearts('photo_x', count: 15);
        expect(intB.isFavorite('photo_x'), isFalse);

        await bridgeA.toggleFavoriteHeart(
          albumId: 'alb_shared',
          photoId: 'photo_x',
          liked: true,
        );
        await bridgeA.flushPendingBridgeTasks();
        await spaceA.syncNow();
        await spaceB.syncNow();

        expect(intA.isFavorite('photo_x'), isTrue);
        // Bob 原先的 15 颗光尘绝不能被覆盖为 1，且伴侣点赞不应篡改 Bob 自己本地的收藏布尔态
        expect(intB.extraHeartsFor('photo_x'), 15);
        expect(intB.isFavorite('photo_x'), isFalse);
        expect(spaceB.dualHeartStateOf('photo_x'), DualHeartState.partnerOnly);
      },
    );

    test('viewerDoubleTapZooms 默认值为 true 且完整兼容旧存储读写', () {
      const defaults = LibraryThemePreferences();
      expect(defaults.viewerDoubleTapZooms, isTrue);
      expect(defaults.toJsonFields().containsKey('viewerDoubleTapZooms'), isFalse);

      final disabled = defaults.copyWith(viewerDoubleTapZooms: false);
      expect(disabled.toJsonFields()['viewerDoubleTapZooms'], isFalse);

      final restoredDisabled = LibraryThemePreferences.fromJson(
        disabled.toJsonFields(),
      );
      expect(restoredDisabled.viewerDoubleTapZooms, isFalse);

      final restoredMissingKey = LibraryThemePreferences.fromJson(
        const <String, dynamic>{},
      );
      expect(restoredMissingKey.viewerDoubleTapZooms, isTrue);

      final restoredLegacyTrue = LibraryThemePreferences.fromJson(
        const <String, dynamic>{'viewerDoubleTapZooms': true},
      );
      expect(restoredLegacyTrue.viewerDoubleTapZooms, isTrue);
    });
  });

  group('2. LAN 真连接态、NSD 自动退避重连、sync_hello 互拉与同屏 v2 AAD 验签', () {
    test(
      '拆分 serverRunning 与 hasConnectedPeer，NSD 发现自动建连，peer 上下线联动在线态/冲刷队列/sync_hello，初始配对默认不在线',
      () async {
        const lanChannel = MethodChannel('test/v11_5_lan_live_channel');
        final calls = <MethodCall>[];
        var failNextConnectPeer = false;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(lanChannel, (call) async {
              calls.add(call);
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              switch (call.method) {
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.31.10',
                    'port': 48720,
                  };
                case 'connectLanPeer':
                  if (failNextConnectPeer) {
                    return <String, Object?>{'ok': false, 'errorCode': 'refused'};
                  }
                  return <String, Object?>{
                    'ok': true,
                    'peerId': args['peerIdHint'] ?? 'dev_partner_pad',
                    'bytesSent': 64,
                    'bytesReceived': 64,
                  };
                case 'sendLanFrame':
                  return <String, Object?>{
                    'ok': true,
                    'acceptedCount': args['envelopeCount'] ?? 1,
                    'bytesSent': 128,
                  };
                case 'stopLanService':
                  return <String, Object?>{'ok': true};
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(lanChannel, null);
        });

        var clockMs = 1780000000000;
        final store = CoupleSpaceStore(
          initialMemberId: 'mem_a',
          initialDeviceId: 'dev_phone_a',
          initialDisplayName: '林晚',
          nowMsProvider: () => clockMs,
        );
        addTearDown(store.dispose);

        await store.createWaxPairingInvite(customSpaceId: 'spc_lan_v115');
        store.completePairingWithPartner(
          partnerMemberId: 'mem_b',
          partnerDisplayName: '周序',
          partnerDeviceId: 'dev_partner_pad',
          partnerPublicKeyB64: 'pub_partner_b64',
        );

        // 初始配对完成但未真实连上对端时：伴侣默认不在线，同屏人数恒为 1
        expect(store.space.partner!.hasAnyOnlineDevice, isFalse);
        expect(store.hasLiveConnectedPeer, isFalse);
        expect(store.activeCoViewParticipantCount, 1);

        // 配对期先起监听的 transport，配对后通过 autoConnectLanAfterPairing 无缝复用不杀服
        final pairingTransport = LanRealtimeTransport(
          channel: lanChannel,
          nowMsProvider: () => clockMs,
          listenNativeEventChannel: true,
          autoConnectDiscoveredPeers: true,
          coViewEncryptor: ({
            required String spaceId,
            required String memberId,
            required String deviceId,
            required String signalId,
            required int sentAtMs,
            required String plaintextJson,
          }) async => EncryptedCoViewEnvelope(
            envelopeId: 'cv_env_${signalId}_$sentAtMs',
            sentAtMs: sentAtMs,
            senderMemberId: memberId,
            senderDeviceId: deviceId,
            keyVersion: 1,
            nonceB64: base64Encode(List<int>.filled(12, 3)),
            ciphertextB64: base64Encode(utf8.encode(plaintextJson)),
            authTagB64: base64Encode(List<int>.filled(16, 4)),
          ),
          coViewDecryptor: ({
            required String spaceId,
            required EncryptedCoViewEnvelope envelope,
          }) async => utf8.decode(base64Decode(envelope.ciphertextB64)),
        );
        var backfillTriggered = 0;
        store.onRequestBackfill = () => backfillTriggered += 1;

        final autoOk = await store.autoConnectLanAfterPairing(
          existingTransport: pairingTransport,
        );
        expect(autoOk, isTrue);
        expect(store.space.transportKind, SyncTransportKind.lan);
        expect(backfillTriggered, greaterThanOrEqualTo(1));
        expect(pairingTransport.serverRunning, isTrue);
        expect(pairingTransport.hasConnectedPeer, isFalse);
        expect(store.hasLiveConnectedPeer, isFalse);
        expect(store.syncStatus, isNot(CoupleSyncStatus.lanRealtime));
        expect(store.space.partner!.hasAnyOnlineDevice, isFalse);

        // 0 对端时写入本地 Op 必须安全留在离线待发队列中，绝不丢弃
        await store.addPhoto(
          photoId: 'p_queued_1',
          albumId: 'alb_lan',
          sha256: SyncCryptoHelper.sha256Hex('queued-img-1'),
        );
        expect(store.pendingOfflineOpCount, 1);

        // 模拟 NSD 发现同空间伴侣设备，首次建连失败进入退避期
        failNextConnectPeer = true;
        pairingTransport.handleNativeEvent(<String, Object?>{
          'type': 'lan_peers',
          'peers': <Map<String, Object?>>[
            <String, Object?>{
              'deviceId': 'dev_partner_pad',
              'memberId': 'mem_b',
              'deviceName': '周序的平板',
              'host': '192.168.31.22',
              'port': 48721,
              'isOnline': true,
            },
          ],
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final connectCallsAfterFail = calls
            .where((c) => c.method == 'connectLanPeer')
            .length;
        expect(connectCallsAfterFail, 1);
        expect(pairingTransport.hasConnectedPeer, isFalse);

        // 退避冷却期内再次收到 lan_peers 不应疯狂重连
        clockMs += 300;
        pairingTransport.handleNativeEvent(<String, Object?>{
          'type': 'lan_peers',
          'peers': <Map<String, Object?>>[
            <String, Object?>{
              'deviceId': 'dev_partner_pad',
              'memberId': 'mem_b',
              'deviceName': '周序的平板',
              'host': '192.168.31.22',
              'port': 48721,
              'isOnline': true,
            },
          ],
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          calls.where((c) => c.method == 'connectLanPeer').length,
          connectCallsAfterFail,
        );

        // 超过退避期后自动重连成功 -> 伴侣上线、队列冲刷、自动发送 sync_hello！
        failNextConnectPeer = false;
        clockMs += 2000;
        pairingTransport.handleNativeEvent(<String, Object?>{
          'type': 'lan_peers',
          'peers': <Map<String, Object?>>[
            <String, Object?>{
              'deviceId': 'dev_partner_pad',
              'memberId': 'mem_b',
              'deviceName': '周序的平板',
              'host': '192.168.31.22',
              'port': 48721,
              'isOnline': true,
            },
          ],
        });
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(pairingTransport.hasConnectedPeer, isTrue);
        expect(store.hasLiveConnectedPeer, isTrue);
        expect(store.space.partner!.hasAnyOnlineDevice, isTrue);
        expect(store.pendingOfflineOpCount, 0);
        expect(
          calls.any(
            (c) =>
                c.method == 'sendLanFrame' &&
                (c.arguments as Map)['frameKind'] == 'sync_hello',
          ),
          isTrue,
        );

        // 对端发来 sync_hello(knownOpIds: 空) -> 触发补发缺失共享 Op
        final envelopeCallsBeforeHello = calls
            .where(
              (c) =>
                  c.method == 'sendLanFrame' &&
                  (c.arguments as Map)['frameKind'] == 'envelopes',
            )
            .length;
        final helloFrame = Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'frameKind': 'sync_hello',
              'spaceId': 'spc_lan_v115',
              'senderDeviceId': 'dev_partner_pad',
              'knownOpIds': const <String>[],
            }),
          ),
        );
        pairingTransport.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_partner_pad',
          'payloadBytes': helloFrame,
        });
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(
          calls
              .where(
                (c) =>
                    c.method == 'sendLanFrame' &&
                    (c.arguments as Map)['frameKind'] == 'envelopes',
              )
              .length,
          greaterThan(envelopeCallsBeforeHello),
        );

        // 仅本机广播时同屏人数为 1；收到对端同屏帧后真实同屏人数变为 2；对端断开后立即回落为 1 且伴侣置为不在线
        await store.broadcastCoViewState(
          sessionId: 'cv_live',
          activeAlbumId: 'alb_lan',
          activePhotoId: 'p_queued_1',
        );
        expect(store.activeCoViewParticipantCount, 1);

        final partnerCoViewState = CoViewState(
          sessionId: 'cv_live',
          activeAlbumId: 'alb_lan',
          activePhotoId: 'p_queued_1',
          leaderMemberId: 'mem_b',
          leaderDeviceId: 'dev_partner_pad',
          updatedAtMs: clockMs + 50,
          isFollowing: true,
          participantDeviceIds: const <String>{'dev_partner_pad'},
        );
        final partnerCoViewFrame = Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'frameKind': 'co_view',
              'spaceId': 'spc_lan_v115',
              'signalId': 'sig_partner_1',
              'sentAtMs': clockMs + 50,
              'ttlMs': 60000,
              'encryptedSignal': EncryptedCoViewEnvelope(
                envelopeId: 'cv_env_partner_1',
                sentAtMs: clockMs + 50,
                senderMemberId: 'mem_b',
                senderDeviceId: 'dev_partner_pad',
                keyVersion: 1,
                nonceB64: base64Encode(List<int>.filled(12, 5)),
                ciphertextB64: base64Encode(
                  utf8.encode(jsonEncode(partnerCoViewState.toJson())),
                ),
                authTagB64: base64Encode(List<int>.filled(16, 6)),
              ).toJson(),
            }),
          ),
        );
        pairingTransport.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_partner_pad',
          'payloadBytes': partnerCoViewFrame,
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(store.activeCoViewParticipantCount, 2);

        pairingTransport.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_disconnected',
          'peerId': 'dev_partner_pad',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(pairingTransport.hasConnectedPeer, isFalse);
        expect(store.hasLiveConnectedPeer, isFalse);
        expect(store.space.partner!.hasAnyOnlineDevice, isFalse);
        expect(store.activeCoViewParticipantCount, 1);
      },
    );

    test(
      '实机 LAN 同屏信令持久化 envelopeId 与 sentAtMs，原生 decryptEnvelope v2 扩展 AAD 100% 对齐验签通过',
      () async {
        const ch = MethodChannel('test/v11_5_coview_aad_v2_channel');
        final sentEnvelopes = <Map<String, Object?>>[];
        final decryptRequests = <Map<String, Object?>>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (call) async {
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              switch (call.method) {
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.1.20',
                    'port': 48730,
                  };
                case 'connectLanPeer':
                  return <String, Object?>{'ok': true, 'peerId': 'dev_b'};
                case 'encryptEnvelope':
                  final spaceId = args['spaceId'] as String;
                  final envelopeId = (args['envelopeId'] as String?) ?? '';
                  final sentAtMs = (args['sentAtMs'] as num?)?.toInt() ?? 0;
                  final memberId = (args['senderMemberId'] as String?) ?? '';
                  final deviceId = (args['senderDeviceId'] as String?) ?? '';
                  final opsJson = args['opsJson'] as String;
                  // 模拟原生 v2 扩展 AAD：强绑定 envelopeId + sentAtMs
                  final v2Aad = base64Encode(
                    utf8.encode(
                      'v2|$spaceId|1|$memberId|$deviceId|$envelopeId|$sentAtMs',
                    ),
                  );
                  return <String, Object?>{
                    'keyVersion': 1,
                    'envelopeId': envelopeId,
                    'sentAtMs': sentAtMs,
                    'senderMemberId': memberId,
                    'senderDeviceId': deviceId,
                    'nonceB64': base64Encode(List<int>.filled(12, 7)),
                    'ciphertextB64': base64Encode(utf8.encode(opsJson)),
                    'authTagB64': base64Encode(List<int>.filled(16, 9)),
                    'aadB64': v2Aad,
                  };
                case 'decryptEnvelope':
                  final env = Map<String, Object?>.from(
                    args['envelope'] as Map,
                  );
                  decryptRequests.add(env);
                  final spaceId = env['spaceId'] as String;
                  final memberId = (env['senderMemberId'] as String?) ?? '';
                  final deviceId = (env['senderDeviceId'] as String?) ?? '';
                  final envelopeId = (env['envelopeId'] as String?) ?? '';
                  final sentAtMs = (env['sentAtMs'] as num?)?.toInt() ?? 0;
                  final providedAad = (env['aadB64'] as String?) ?? '';
                  final expectedV2Aad = base64Encode(
                    utf8.encode(
                      'v2|$spaceId|1|$memberId|$deviceId|$envelopeId|$sentAtMs',
                    ),
                  );
                  if (envelopeId.isEmpty ||
                      sentAtMs <= 0 ||
                      providedAad != expectedV2Aad) {
                    throw PlatformException(
                      code: 'SECURITY_BLOCKED',
                      message: 'Envelope AAD does not match envelope metadata',
                    );
                  }
                  final plain = utf8.decode(
                    base64Decode(env['ciphertextB64'] as String),
                  );
                  return <String, Object?>{'opsJson': plain};
                case 'sendLanFrame':
                  if (args['frameKind'] == 'co_view') {
                    final bytes = args['payloadBytes'] as Uint8List;
                    sentEnvelopes.add(
                      Map<String, Object?>.from(
                        jsonDecode(utf8.decode(bytes)) as Map,
                      ),
                    );
                  }
                  return <String, Object?>{'ok': true, 'bytesSent': 128};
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
          nowMsProvider: () => 1780000123456,
        );
        addTearDown(transport.dispose);
        final received = <CoViewState>[];
        transport.inboundCoViewSignals.listen(received.add);

        await transport.connect(
          const SyncTransportConfig(
            spaceId: 'spc_coview_v2',
            memberId: 'mem_a',
            deviceId: 'dev_a',
            lanHost: '192.168.1.30',
            lanPort: 48731,
          ),
        );

        const state = CoViewState(
          sessionId: 'cv_v2_01',
          activeAlbumId: 'alb_01',
          activePhotoId: 'photo_09',
          leaderMemberId: 'mem_a',
          leaderDeviceId: 'dev_a',
          updatedAtMs: 1780000123456,
          normalizedFocusX: 0.35,
          normalizedFocusY: 0.72,
        );
        expect(await transport.sendCoViewSignal(state), isTrue);
        expect(sentEnvelopes.length, 1);

        final wireEncrypted = Map<String, Object?>.from(
          sentEnvelopes.single['encryptedSignal'] as Map,
        );
        expect(wireEncrypted['envelopeId'], isNotEmpty);
        expect(wireEncrypted['sentAtMs'], 1780000123456);

        // 回放给解密端：必须完整透传 envelopeId 与 sentAtMs 并 100% 解密成功！
        transport.handleNativeEvent(<String, Object?>{
          'type': 'lan_co_view',
          'encryptedSignal': wireEncrypted,
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(decryptRequests.length, 1);
        expect(decryptRequests.single['envelopeId'], wireEncrypted['envelopeId']);
        expect(decryptRequests.single['sentAtMs'], 1780000123456);
        expect(received.length, 1);
        expect(received.single.activePhotoId, 'photo_09');
      },
    );
  });

  group('3. 存量补推、语音/胶囊 64-hex 派生、WebDAV 分层不覆盖与消除「我 & 我」撞名', () {
    test(
      'CoupleLibraryBridge 配对后自动存量补推：跳过私享册、补算本地真实 SHA-256、实时报告 syncProgressListenable、火漆揭晓与 Blob 刷新',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('v11_5_backfill_');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
        final photoFile = File('${tempDir.path}/beach.jpg');
        final fakeJpgBytes = Uint8List.fromList(<int>[
          0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46,
        ]);
        await photoFile.writeAsBytes(fakeJpgBytes);
        final expectedSha = SyncCryptoHelper.sha256BytesHex(fakeJpgBytes);

        final libA = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final libB = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final spaceA = CoupleSpaceStore(
          initialMemberId: 'mem_a',
          initialDeviceId: 'dev_a',
          initialDisplayName: '林晚',
        );
        final spaceB = CoupleSpaceStore(
          initialMemberId: 'mem_b',
          initialDeviceId: 'dev_b',
          initialDisplayName: '周序',
        );
        addTearDown(() {
          libA.dispose();
          libB.dispose();
          spaceA.dispose();
          spaceB.dispose();
        });

        // 配对前：Alice 已有 1 本公开相册（缺失 sha256）、1 本私享相册、1 本惊喜盲盒
        final sharedAlbum = libA.createAlbum(
          title: '海边旧照',
          initialPhotos: <PhotoItem>[
            _makeTestPhoto(
              'p_local_no_sha',
              assetPath: photoFile.path,
              sha256: null,
            ),
          ],
        );
        final personalAlbum = libA.createAlbum(
          title: '我的私密日记',
          initialPhotos: <PhotoItem>[
            _makeTestPhoto('p_private_1', caption: '绝不外发'),
          ],
        );
        final surpriseAlbum = libA.createAlbum(
          title: '周年惊喜',
          initialPhotos: <PhotoItem>[
            _makeTestPhoto('p_surprise_1', assetPath: photoFile.path),
          ],
        );

        final bridgeA = CoupleLibraryBridge(
          libraryStore: libA,
          coupleSpaceStore: spaceA,
        );
        final bridgeB = CoupleLibraryBridge(
          libraryStore: libB,
          coupleSpaceStore: spaceB,
        );
        addTearDown(() {
          bridgeA.dispose();
          bridgeB.dispose();
        });

        await bridgeA.setAlbumIsolation(
          albumId: personalAlbum.albumId,
          layer: SpaceIsolationLayer.personal,
        );
        await bridgeA.setAlbumIsolation(
          albumId: surpriseAlbum.albumId,
          layer: SpaceIsolationLayer.surpriseDraft,
        );

        final progressHistory = <CoupleSyncProgress>[];
        bridgeA.syncProgressListenable.addListener(() {
          progressHistory.add(bridgeA.syncProgressListenable.value);
        });

        // 配对并接入模拟中继
        final hub = MockSyncRelayHub();
        final inv = await spaceA.createWaxPairingInvite(customSpaceId: 'spc_backfill_1');
        await spaceB.acceptWaxPairingInvite(inv, myDisplayName: '周序');
        spaceA.completePairingWithPartner(
          partnerMemberId: spaceB.myMemberId,
          partnerDisplayName: '周序',
          partnerDeviceId: spaceB.myDeviceId,
          partnerPublicKeyB64: spaceB.myPublicKeyB64,
        );
        await spaceA.connectTransport(hub.attachDevice(deviceId: spaceA.myDeviceId));
        await spaceB.connectTransport(hub.attachDevice(deviceId: spaceB.myDeviceId));

        await bridgeA.triggerInitialBackfillIfNeeded();
        await spaceA.syncNow();
        await spaceB.syncNow();

        // 验证：缺 sha256 的本地照片已补算真实 64-hex 并回写到 libA
        final updatedLocal = libA
            .albumById(sharedAlbum.albumId)!
            .photos
            .singleWhere((p) => p.id == 'p_local_no_sha');
        expect(updatedLocal.sha256, expectedSha);

        // 验证：Bob 已收到公开相册与照片，未收到私享相册和未揭晓惊喜相册
        expect(libB.albumById(sharedAlbum.albumId), isNotNull);
        expect(
          libB.albumById(sharedAlbum.albumId)!.photos.any(
            (p) => p.sha256 == expectedSha,
          ),
          isTrue,
        );
        expect(libB.albumById(personalAlbum.albumId), isNull);
        expect(libB.albumById(surpriseAlbum.albumId), isNull);
        expect(progressHistory, isNotEmpty);
        expect(bridgeA.syncProgressListenable.value.isSyncing, isFalse);
        expect(bridgeA.syncProgressListenable.value.syncedCount, greaterThanOrEqualTo(1));

        // 验证：通过 CoupleSpaceStore.onRevealSurpriseAlbum 钩子揭晓惊喜相册并同步到 Bob
        expect(spaceA.onRevealSurpriseAlbum, isNotNull);
        final revealed = await spaceA.onRevealSurpriseAlbum!(surpriseAlbum.albumId);
        expect(revealed, isTrue);
        await spaceA.syncNow();
        await spaceB.syncNow();
        expect(libB.albumById(surpriseAlbum.albumId), isNotNull);
        expect(
          libB.albumById(surpriseAlbum.albumId)!.photos.isNotEmpty,
          isTrue,
        );

        // 验证：Blob 注册后同步递增 syncBlobRevision 并触发 AlbumLibraryStore 轻量刷新
        var libNotifyCount = 0;
        libB.addListener(() => libNotifyCount += 1);
        final revBefore = PhotoImageProviders.syncBlobRevision.value;
        PhotoImageProviders.registerSyncBlobFile(
          expectedSha,
          photoFile.path,
          isOriginal: false,
        );
        libB.notifySyncedMediaUpdated();
        expect(PhotoImageProviders.syncBlobRevision.value, revBefore + 1);
        expect(libNotifyCount, greaterThanOrEqualTo(1));
      },
    );

    test(
      '语音/时间胶囊统一派生规范 64-hex 传入原生 encryptChunk，WebDAV thumb/original 互不覆盖且冷启补全 partnerMemberId/webdavUrl',
      () async {
        const ch = MethodChannel('test/v11_5_chunk_and_webdav_channel');
        final seenChunkShas = <String>[];
        final remoteBlobs = <String, Uint8List>{};
        Map<String, Object?>? lastListOpsArgs;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (call) async {
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              switch (call.method) {
                case 'encryptChunk':
                  final sha = args['blobSha256'] as String;
                  seenChunkShas.add(sha);
                  expect(LanAddressGuard.isValidBlobHash(sha), isTrue);
                  final plain = args['plainBytes'] as Uint8List;
                  // 伪造合法长度密文（12B nonce + payload + 16B tag）
                  final out = Uint8List(plain.length + 28);
                  out.setRange(12, 12 + plain.length, plain);
                  return <String, Object?>{'ok': true, 'encryptedBytes': out};
                case 'decryptChunk':
                  final sha = args['blobSha256'] as String;
                  expect(LanAddressGuard.isValidBlobHash(sha), isTrue);
                  final enc = args['encryptedBytes'] as Uint8List;
                  final plain = enc.sublist(12, enc.length - 16);
                  return <String, Object?>{'ok': true, 'plainBytes': plain};
                case 'testWebDavConnection':
                  return <String, Object?>{'ok': true};
                case 'webDavListOps':
                  lastListOpsArgs = args;
                  return <String, Object?>{'ok': true, 'entries': const <Object?>[]};
                case 'webDavPutEncrypted':
                  remoteBlobs[args['relativePath'] as String] =
                      Uint8List.fromList(args['encryptedBytes'] as Uint8List);
                  return <String, Object?>{'ok': true, 'bytesSent': 64};
                case 'webDavGetEncrypted':
                  final hit = remoteBlobs[args['relativePath'] as String];
                  return <String, Object?>{
                    'ok': hit != null,
                    'encryptedBytes': hit,
                  };
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(ch, null);
        });

        final store = CoupleSpaceStore(
          initialMemberId: 'mem_a',
          initialDeviceId: 'dev_a',
          syncChannel: ch,
        );
        addTearDown(store.dispose);
        await store.createWaxPairingInvite(customSpaceId: 'spc_chunk_dav');
        store.completePairingWithPartner(
          partnerMemberId: 'mem_b',
          partnerDisplayName: '周序',
          partnerDeviceId: 'dev_b',
          partnerPublicKeyB64: 'pub_b',
        );

        // 1. 语音与胶囊在传入原生 encryptChunk 前自动派生规范 64-hex，原图 64-hex 原样保留
        final photoSha = 'c' * 64;
        final voiceEnc = await store.encryptMediaBlob(
          blobHash: 'vn_20260601_001.m4a',
          plainBytes: Uint8List.fromList(utf8.encode('voice-data')),
        );
        final capEnc = await store.encryptMediaBlob(
          blobHash: 'capsule:cap_88',
          plainBytes: Uint8List.fromList(utf8.encode('capsule-secret')),
        );
        final photoEnc = await store.encryptMediaBlob(
          blobHash: photoSha,
          plainBytes: Uint8List.fromList(utf8.encode('photo-data')),
        );
        expect(voiceEnc, isNotNull);
        expect(capEnc, isNotNull);
        expect(photoEnc, isNotNull);
        expect(seenChunkShas[0], SyncCryptoHelper.sha256Hex('vn_20260601_001.m4a'));
        expect(seenChunkShas[1], SyncCryptoHelper.sha256Hex('capsule:cap_88'));
        expect(seenChunkShas[2], photoSha);

        final voiceDec = await store.decryptMediaBlob(
          blobHash: 'vn_20260601_001.m4a',
          encryptedBytes: voiceEnc!,
        );
        expect(utf8.decode(voiceDec!), 'voice-data');

        // 2. WebDAV 区分 blobs/thumb/<sha>.enc 与 blobs/original/<sha>.enc 互不覆盖
        final dav = WebDavSyncTransport(channel: ch);
        addTearDown(dav.dispose);
        expect(
          await dav.connect(
            const SyncTransportConfig(
              spaceId: 'spc_chunk_dav',
              memberId: 'mem_a',
              deviceId: 'dev_a',
              webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
              bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
              onWifi: true,
              extra: <String, Object?>{'partnerMemberId': 'mem_b'},
            ),
          ),
          isTrue,
        );
        final thumbBytes = Uint8List.fromList(List<int>.filled(48, 1));
        final origBytes = Uint8List.fromList(List<int>.filled(96, 2));
        expect(
          (await dav.uploadBlob(
            blobHash: photoSha,
            tier: SyncBlobTier.thumbnail,
            encryptedBytes: thumbBytes,
          )).ok,
          isTrue,
        );
        expect(
          (await dav.uploadBlob(
            blobHash: photoSha,
            tier: SyncBlobTier.original,
            encryptedBytes: origBytes,
          )).ok,
          isTrue,
        );
        expect(remoteBlobs.containsKey('blobs/thumb/$photoSha.enc'), isTrue);
        expect(remoteBlobs.containsKey('blobs/original/$photoSha.enc'), isTrue);
        expect(
          (await dav.downloadBlob(
            blobHash: photoSha,
            tier: SyncBlobTier.thumbnail,
          )).encryptedBytes,
          equals(thumbBytes),
        );
        expect(
          (await dav.downloadBlob(
            blobHash: photoSha,
            tier: SyncBlobTier.original,
          )).encryptedBytes,
          equals(origBytes),
        );

        // 3. autoReconnectFromSavedMeta 兼容旧 webdavUrl 键名并自动补全 partnerMemberId
        await store.connectTransport(
          dav,
          configOverride: const SyncTransportConfig(
            spaceId: 'spc_chunk_dav',
            memberId: 'mem_a',
            deviceId: 'dev_a',
            webdavBaseUrl: 'https://dav.jianguoyun.com/dav/',
            extra: <String, Object?>{'partnerMemberId': 'mem_b'},
          ),
        );
        await store.disconnectTransport(preserveSavedTransportKind: true);
        store.rememberTransportMeta(const <String, dynamic>{
          'webdavUrl': 'https://dav.jianguoyun.com/dav/',
          'webdavRoot': 'WithYouSync',
        });
        final reconnected = await store.autoReconnectFromSavedMeta(
          <SyncTransportKind, CoupleSyncTransport Function()>{
            SyncTransportKind.webdav: () => WebDavSyncTransport(channel: ch),
          },
        );
        expect(reconnected, isTrue);
        expect(lastListOpsArgs?['partnerMemberId'], 'mem_b');

        // 4. LanAddressGuard 对 voiceNote 放行合法语音文件名
        expect(
          LanAddressGuard.isValidBlobKeyForTier(
            'vn_20260601_001.m4a',
            SyncBlobTier.voiceNote,
          ),
          isTrue,
        );
        expect(
          LanAddressGuard.isValidBlobKeyForTier(
            'vn_20260601_001.m4a',
            SyncBlobTier.thumbnail,
          ),
          isFalse,
        );
        expect(
          LanAddressGuard.isValidBlobKeyForTier(
            '../vault/evil.m4a',
            SyncBlobTier.voiceNote,
          ),
          isFalse,
        );
        expect(VoiceNoteAttachment.isValidFileName('vn_20260601_001.m4a'), isTrue);
      },
    );

    test('消除「我 & 我」撞名：双方默认昵称均为「我」或留空时自动将伴侣回退为「Ta」或非默认设备名', () async {
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      addTearDown(lib.dispose);
      await lib.load();

      // 场景 A：双方均为默认 '我' 且对方设备为默认 '我的手机' -> 回退为 '我 & Ta'
      lib.syncCoupleProfileFromSpace(
        selfName: '我',
        partnerName: '我',
        partnerDeviceName: '我的手机',
      );
      expect(lib.coupleLabel, isNot(contains('我 & 我')));
      expect(lib.coupleLabel, contains('Ta'));

      // 场景 B：伴侣留空但有自定义设备名 '阿晚的 iPad' -> 回退为设备名
      lib.syncCoupleProfileFromSpace(
        selfName: '我',
        partnerName: '我',
        partnerDeviceName: '阿晚的平板',
      );
      expect(lib.coupleLabel, contains('阿晚的平板'));

      // 场景 C：CoupleSpaceStore 配对默认双方都叫 '我' 时自动去撞名
      final storeA = CoupleSpaceStore(
        initialMemberId: 'mem_me1',
        initialDeviceId: 'dev_me1',
        initialDisplayName: '我',
      );
      final storeB = CoupleSpaceStore(
        initialMemberId: 'mem_me2',
        initialDeviceId: 'dev_me2',
        initialDisplayName: '我',
      );
      addTearDown(() {
        storeA.dispose();
        storeB.dispose();
      });

      final inv = await storeA.createWaxPairingInvite(customSpaceId: 'spc_name_fix');
      await storeB.acceptWaxPairingInvite(inv, myDisplayName: '我');
      storeA.completePairingWithPartner(
        partnerMemberId: storeB.myMemberId,
        partnerDisplayName: '我',
        partnerDeviceId: storeB.myDeviceId,
        partnerPublicKeyB64: storeB.myPublicKeyB64,
        partnerDeviceName: '我的手机',
      );
      expect(storeA.space.partner!.displayName, 'Ta');
      expect(storeB.space.partner!.displayName, 'Ta');
    });
  });
}
