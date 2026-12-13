import 'dart:async';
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
        // A transport notification can start another backfill while syncNow is running.
        await bridgeA.triggerInitialBackfillIfNeeded();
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

  group('R1 传输层与协议层根治回归（事件路由/停服同步/解绑送达/时钟偏移/多候选探测/大块分片）', () {
    test(
      '[P0-01] 进程级原生事件路由器防止临时实例 dispose 冲垮正式实例 onCancel，并支持 eventStreamOverride 注入',
      () async {
        const methodCh = MethodChannel('test/r1_p0_01_method_ch');
        const eventCh = EventChannel('test/r1_p0_01_event_ch');
        var listenCount = 0;
        var cancelCount = 0;
        MockStreamHandlerEventSink? activeSink;

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(methodCh, (call) async {
          switch (call.method) {
            case 'getLocalLanAddress':
              return <String, Object?>{
                'host': '192.168.43.1',
                'port': 48801,
                'serverRunning': true,
              };
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'host': '192.168.43.1',
                'port': 48801,
              };
            case 'listDiscoveredPeers':
              return <String, Object?>{'running': true};
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        });
        messenger.setMockStreamHandler(
          eventCh,
          MockStreamHandler.inline(
            onListen: (_, sink) {
              listenCount += 1;
              activeSink = sink;
            },
            onCancel: (_) {
              cancelCount += 1;
              activeSink = null;
            },
          ),
        );
        addTearDown(() async {
          await LanRealtimeTransport.debugResetNativeEventRouters(
            channelName: eventCh.name,
          );
          messenger.setMockMethodCallHandler(methodCh, null);
          messenger.setMockStreamHandler(eventCh, null);
        });

        final tempLan = LanRealtimeTransport.live(
          channel: methodCh,
          eventChannel: eventCh,
        );
        final mainLan = LanRealtimeTransport.live(
          channel: methodCh,
          eventChannel: eventCh,
        );
        addTearDown(tempLan.dispose);
        addTearDown(mainLan.dispose);

        const cfg = SyncTransportConfig(
          spaceId: 'spc_r1_router',
          memberId: 'mem_a',
          deviceId: 'dev_phone_a',
        );
        expect(await tempLan.connect(cfg), isTrue);
        expect(await mainLan.connect(cfg), isTrue);
        expect(listenCount, 1, reason: '多实例共享同一 EventChannel 只应建立 1 次原生订阅');

        // 释放临时配对实例，绝不可触发原生 onCancel 踩踏正式实例
        await tempLan.dispose();
        expect(cancelCount, 0);
        expect(activeSink, isNotNull);

        activeSink!.success(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': 'dev_pad_b',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(mainLan.hasConnectedPeer, isTrue);
        expect(mainLan.connectedPeerIds, contains('dev_pad_b'));

        // 最后一个实例释放时才串行释放底层订阅
        await mainLan.dispose();
        expect(cancelCount, 1);

        // 验证纯单测 eventStreamOverride 注入与断开取消
        final overrideCtrl = StreamController<Object?>.broadcast();
        addTearDown(overrideCtrl.close);
        final injectedLan = LanRealtimeTransport(
          channel: methodCh,
          eventStreamOverride: overrideCtrl.stream,
          listenNativeEventChannel: true,
          autoConnectDiscoveredPeers: false,
        );
        addTearDown(injectedLan.dispose);
        expect(await injectedLan.connect(cfg), isTrue);
        overrideCtrl.add(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': 'dev_override_peer',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(injectedLan.connectedPeerIds, contains('dev_override_peer'));
        await injectedLan.disconnect();
        overrideCtrl.add(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': 'dev_after_disconnect',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(injectedLan.connectedPeerIds, isEmpty);
      },
    );

    test(
      '[P0-04] lan_server_stopped、后台杀服重检、connectedPeers 全量差集清理僵尸对端及 listening 态分离',
      () async {
        const ch = MethodChannel('test/r1_p0_04_state_sync_ch');
        var nativeRunning = true;
        var nativeConnectedPeers = <String>['dev_pad_1', 'dev_pad_zombie'];
        var startServerCount = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (call) async {
              switch (call.method) {
                case 'startLanDiscoveryAndServer':
                  startServerCount += 1;
                  nativeRunning = true;
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.43.1',
                    'port': 48804,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'running': nativeRunning,
                    'localHost': '192.168.43.1',
                    'localPort': nativeRunning ? 48804 : 0,
                    'connectedPeers': nativeRunning
                        ? nativeConnectedPeers
                        : const <String>[],
                    'discoveredPeers': const <Object?>[],
                  };
                case 'stopLanService':
                  nativeRunning = false;
                  return <String, Object?>{'ok': true};
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(ch, null);
        });

        final lan = LanRealtimeTransport(
          channel: ch,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        addTearDown(lan.dispose);
        final connEvents = <LanPeerConnectionEvent>[];
        lan.peerConnectionEvents.listen(connEvents.add);

        const cfg = SyncTransportConfig(
          spaceId: 'spc_r1_p04',
          memberId: 'mem_a',
          deviceId: 'dev_phone_a',
        );
        expect(await lan.connect(cfg), isTrue);
        expect(startServerCount, 1);
        expect(lan.serverRunning, isTrue);
        expect(lan.hasConnectedPeer, isTrue);
        expect(lan.isListening, isFalse);
        expect(lan.connectedPeerIds, containsAll(<String>['dev_pad_1', 'dev_pad_zombie']));

        // 1. 原生 connectedPeers 做全量差集同步：移除已断连的僵尸 dev_pad_zombie
        nativeConnectedPeers = <String>['dev_pad_1'];
        await lan.refreshDiscoveredPeers(triggerRescan: false);
        await Future<void>.delayed(Duration.zero);
        expect(lan.connectedPeerIds, <String>{'dev_pad_1'});
        expect(
          connEvents.any((e) => e.peerId == 'dev_pad_zombie' && !e.connected),
          isTrue,
        );

        // 2. 所有对端离线但本机仍在监听 -> 明确进入 isListening（connecting）绝不假绿
        nativeConnectedPeers = <String>[];
        expect(await lan.checkHealth(), isTrue);
        expect(lan.serverRunning, isTrue);
        expect(lan.hasConnectedPeer, isFalse);
        expect(lan.isListening, isTrue);
        expect(lan.connectionState, SyncTransportConnectionState.connecting);

        // 3. 模拟切后台原生被杀服：先由 connect() 核实真实 running 状态并自动重启服务
        nativeRunning = false;
        expect(await lan.connect(cfg), isTrue);
        expect(
          startServerCount,
          2,
          reason: '原生已停服时 connect() 绝不能复用假阳性 _serverRunning，必须重新起服',
        );

        // 4. 原生通过 EventChannel 推送 lan_server_stopped -> 立即重置全部状态与连接对端
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': 'dev_pad_live',
        });
        expect(lan.hasConnectedPeer, isTrue);
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_server_stopped',
          'reason': '后台资源回收停服',
        });
        await Future<void>.delayed(Duration.zero);
        expect(lan.serverRunning, isFalse);
        expect(lan.hasConnectedPeer, isFalse);
        expect(lan.isListening, isFalse);
        expect(lan.connectionState, SyncTransportConnectionState.disconnected);
        expect(
          connEvents.any((e) => e.peerId == 'dev_pad_live' && !e.connected),
          isTrue,
        );
      },
    );

    test(
      '[P0-05] notifySpaceUnbound 先发高优先级在线解绑控制帧+flush 再落墓碑，收端验签秒解绑且 stopLanService 超时不挂死',
      () async {
        const ch = MethodChannel('test/r1_p0_05_unbind_ch');
        final order = <String>[];
        Uint8List? capturedUnbindFrame;
        var hangStopService = false;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (call) async {
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              switch (call.method) {
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.43.1',
                    'port': 48805,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'running': true,
                    'connectedPeers': <String>['dev_pad_b'],
                  };
                case 'sendLanFrame':
                  final fk = args['frameKind'] as String?;
                  order.add('sendLanFrame:$fk');
                  if (fk == 'space_unbound') {
                    capturedUnbindFrame = args['payloadBytes'] as Uint8List;
                  }
                  return <String, Object?>{'ok': true};
                case 'markSpaceUnboundTombstone':
                  order.add('markSpaceUnboundTombstone');
                  return <String, Object?>{'ok': true};
                case 'stopLanService':
                  if (hangStopService) {
                    return Completer<Object?>().future;
                  }
                  return <String, Object?>{'ok': true};
                default:
                  return null;
              }
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(ch, null);
        });

        const spaceId = 'spc_r1_unbind';
        const spaceKey = 'r1-p0-05-space-key-material';
        const unboundAtMs = 1785000001000;
        final validProof = SyncCryptoHelper.computeCloudUnbindProof(
          spaceKeyMaterial: spaceKey,
          spaceId: spaceId,
          unboundByMemberId: 'mem_a',
          unboundAtMs: unboundAtMs,
        );

        final sender = LanRealtimeTransport(
          channel: ch,
          unbindFrameFlushDelay: const Duration(milliseconds: 20),
          stopLanServiceTimeout: const Duration(milliseconds: 60),
        );
        addTearDown(sender.dispose);
        expect(
          await sender.connect(
            const SyncTransportConfig(
              spaceId: spaceId,
              memberId: 'mem_a',
              deviceId: 'dev_phone_a',
            ),
          ),
          isTrue,
        );
        expect(sender.hasConnectedPeer, isTrue);

        final marked = await sender.notifySpaceUnbound(
          spaceId: spaceId,
          initiatorMemberId: 'mem_a',
          initiatorDisplayName: '小安',
          unboundAtMs: unboundAtMs,
          reason: 'user_unbind',
          unbindProof: validProof,
        );
        expect(marked, isTrue);
        expect(order, <String>[
          'sendLanFrame:space_unbound',
          'markSpaceUnboundTombstone',
        ]);
        expect(capturedUnbindFrame, isNotNull);

        // 收端（平板）收到该实时控制帧并验签通过 -> 立即推送已验签 RemoteUnbindSignal 并断开
        final receiver = LanRealtimeTransport(
          channel: ch,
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
        addTearDown(receiver.dispose);
        final verifiedSignals = <RemoteUnbindSignal>[];
        final unverifiedNotices = <RemoteUnbindSignal>[];
        receiver.remoteUnbindSignals.listen(verifiedSignals.add);
        receiver.unverifiedRemoteUnbindNotices.listen(unverifiedNotices.add);

        await receiver.connect(
          const SyncTransportConfig(
            spaceId: spaceId,
            memberId: 'mem_b',
            deviceId: 'dev_pad_b',
          ),
        );

        // 先测伪造错误 proof 的控制帧 -> 绝不进 verifiedSignals，但必须进入 unverifiedNotices
        final forgedFrame = Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'frameKind': 'space_unbound',
              'spaceId': spaceId,
              'initiatorMemberId': 'mem_a',
              'unboundAtMs': unboundAtMs,
              'unbindProof':
                  '0000000000000000000000000000000000000000000000000000000000000000',
            }),
          ),
        );
        receiver.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_phone_a',
          'payloadBytes': forgedFrame,
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(verifiedSignals, isEmpty);
        expect(unverifiedNotices.length, 1);

        // 再投递真实已签名控制帧 -> 立刻触发 verifiedCryptographically == true
        receiver.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_phone_a',
          'payloadBytes': capturedUnbindFrame,
        });
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(verifiedSignals.length, 1);
        expect(verifiedSignals.single.verifiedCryptographically, isTrue);
        expect(verifiedSignals.single.viaOfflineTombstone, isFalse);

        // 验证原生 stopLanService 卡死时 disconnect() 在保护超时内干净返回不挂死
        hangStopService = true;
        final sw = Stopwatch()..start();
        await sender.disconnect();
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(1000));
        expect(sender.connectionState, SyncTransportConnectionState.disconnected);
      },
    );

    test(
      '[P0-06 & P1-02] CLOCK_SKEW 显式诊断与上抛、UNVERIFIED_SPACE_UNBOUND 非静默上报、同屏跨机 8 分钟时钟偏移自适应',
      () async {
        const ch = MethodChannel('test/r1_p0_06_clock_ch');
        var localNowMs = 1786000000000;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (call) async {
              switch (call.method) {
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.43.1',
                    'port': 48806,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{'running': true};
                case 'connectLanPeer':
                  throw PlatformException(
                    code: 'LAN_AUTH_FAILED',
                    message: 'Handshake rejected: CLOCK_SKEW',
                    details: <String, Object?>{
                      'authError': 'CLOCK_SKEW',
                      'serverTsMs': localNowMs + 600000,
                    },
                  );
                case 'sendLanFrame':
                  return <String, Object?>{
                    'ok': false,
                    'spaceUnbound': false,
                    'unverifiedSpaceUnbound': true,
                    'statusCode': 410,
                    'errorCode': 'UNVERIFIED_SPACE_UNBOUND',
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

        final diagEvents = <LanAuthDiagnosticEvent>[];
        final unverifiedNotices = <RemoteUnbindSignal>[];
        final verifiedSignals = <RemoteUnbindSignal>[];
        final lan = LanRealtimeTransport(
          channel: ch,
          nowMsProvider: () => localNowMs,
          onAuthDiagnostic: diagEvents.add,
          coViewDecryptor: ({
            required String spaceId,
            required EncryptedCoViewEnvelope envelope,
          }) async => utf8.decode(base64Decode(envelope.ciphertextB64)),
        );
        addTearDown(lan.dispose);
        lan.unverifiedRemoteUnbindNotices.listen(unverifiedNotices.add);
        lan.remoteUnbindSignals.listen(verifiedSignals.add);

        // 1. connect() 命中 CLOCK_SKEW 必须记录中文引导并进入 error 态（不静默吞掉）
        await lan.connect(
          const SyncTransportConfig(
            spaceId: 'spc_r1_clock',
            memberId: 'mem_a',
            deviceId: 'dev_phone_a',
            lanHost: '192.168.43.2',
            lanPort: 48806,
          ),
        );
        expect(lan.hasClockSkewError, isTrue);
        expect(lan.lastConnectError, kLanClockSkewUserMessage);
        expect(lan.connectionState, SyncTransportConnectionState.error);
        expect(diagEvents.any((e) => e.code == 'CLOCK_SKEW'), isTrue);

        // 2. connectToPeer() 与 sendPairingAckFrame() 必须显式抛出 LanClockSkewException
        await expectLater(
          lan.connectToPeer(host: '192.168.43.2', port: 48806),
          throwsA(isA<LanClockSkewException>()),
        );
        await expectLater(
          lan.sendPairingAckFrame(
            spaceId: 'spc_r1_clock',
            host: '192.168.43.2',
            port: 48806,
            localDeviceId: 'dev_phone_a',
            receiptJson: const <String, dynamic>{'spaceId': 'spc_r1_clock'},
          ),
          throwsA(isA<LanClockSkewException>()),
        );

        // 3. UNVERIFIED_SPACE_UNBOUND 绝不静默丢弃且不触发断连 DoS
        final pushRes = await lan.pushEnvelopes(<SyncEnvelopeV1>[
          SyncEnvelopeV1(
            envelopeId: 'env_r1_u1',
            spaceId: 'spc_r1_clock',
            senderMemberId: 'mem_a',
            senderDeviceId: 'dev_phone_a',
            keyVersion: 1,
            sentAtMs: localNowMs,
            nonceB64: base64Encode(List<int>.filled(12, 1)),
            ciphertextB64: base64Encode(utf8.encode('{"ops":[]}')),
            authTagB64: base64Encode(List<int>.filled(16, 2)),
          ),
        ]);
        expect(pushRes.accepted, isFalse);
        expect(pushRes.errorCode, 'UNVERIFIED_SPACE_UNBOUND');
        await Future<void>.delayed(Duration.zero);
        expect(verifiedSignals, isEmpty);
        expect(unverifiedNotices, isNotEmpty);
        expect(lan.lastUnverifiedUnbindSignal, isNotNull);

        // 4. 同屏信令跨机 8 分钟时钟偏移自适应 + 陈旧重放包依然严格拦截
        final receivedCoViews = <CoViewState>[];
        lan.inboundCoViewSignals.listen(receivedCoViews.add);
        final remoteSlowBaseMs = localNowMs - const Duration(minutes: 8).inMilliseconds;

        Uint8List buildCoView(String id, int remoteTs, String photoId, int salt) {
          final stateJson = jsonEncode(
            CoViewState(
              sessionId: 'cv_skew',
              activeAlbumId: 'alb_1',
              activePhotoId: photoId,
              leaderMemberId: 'mem_b',
              leaderDeviceId: 'dev_pad_skew',
              signalSenderDeviceId: 'dev_pad_skew',
              updatedAtMs: remoteTs,
            ).toJson(),
          );
          return Uint8List.fromList(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'frameKind': 'co_view',
                'spaceId': 'spc_r1_clock',
                'signalId': id,
                'sentAtMs': remoteTs,
                'ttlMs': 2400,
                'encryptedSignal': <String, Object?>{
                  'keyVersion': 1,
                  'nonceB64': base64Encode(List<int>.filled(12, salt)),
                  'ciphertextB64': base64Encode(utf8.encode(stateJson)),
                  'authTagB64': base64Encode(List<int>.filled(16, salt)),
                  'senderMemberId': 'mem_b',
                  'senderDeviceId': 'dev_pad_skew',
                  'envelopeId': id,
                  'sentAtMs': remoteTs,
                },
              }),
            ),
          );
        }

        // 第 1 帧（对端慢 8 分钟）建立基线放行
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_pad_skew',
          'payloadBytes': buildCoView('sig_1', remoteSlowBaseMs, 'p_1', 11),
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(receivedCoViews.length, 1);

        // 2 秒后第 2 帧（依旧相对本机慢 8 分钟，但相对基线仅差 0ms）必须顺畅放行！
        localNowMs += 2000;
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_pad_skew',
          'payloadBytes': buildCoView('sig_2', remoteSlowBaseMs + 2000, 'p_2', 12),
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(receivedCoViews.length, 2);
        expect(receivedCoViews.last.activePhotoId, 'p_2');

        // 本机过去 2 分钟后，如果有人重放一条比基线陈旧超过 60s 的旧时间戳新帧 -> 必须拦截！
        localNowMs += 120000;
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_pad_skew',
          'payloadBytes': buildCoView('sig_stale', remoteSlowBaseMs + 3000, 'p_stale', 13),
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(receivedCoViews.length, 2);
      },
    );

    test(
      '[P1-01 & P0-03 & P2-01] 多候选 IP 探测（lanCandidateHosts + gatewayIp）与退避期真实 Timer 自动重连',
      () async {
        const ch = MethodChannel('test/r1_p1_01_candidates_ch');
        final triedHosts = <String>[];
        var peerConnectAttempts = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (call) async {
              final args = call.arguments is Map
                  ? Map<String, Object?>.from(call.arguments as Map)
                  : const <String, Object?>{};
              switch (call.method) {
                case 'startLanDiscoveryAndServer':
                  return <String, Object?>{
                    'ok': true,
                    'host': '192.168.43.88',
                    'port': 48811,
                    'candidateHosts': <String>['192.168.43.88', '192.168.1.88'],
                    'gatewayIp': '192.168.43.1',
                    'isLikelyEmulatorNat': false,
                  };
                case 'listDiscoveredPeers':
                  return <String, Object?>{
                    'running': true,
                    'candidateHosts': <String>['192.168.43.88', '192.168.1.88'],
                    'gatewayIp': '192.168.43.1',
                  };
                case 'connectLanPeer':
                  final h = (args['host'] as String?) ?? '';
                  triedHosts.add(h);
                  if (h == '192.168.43.1') {
                    return <String, Object?>{'ok': true, 'peerId': 'dev_hotspot_host'};
                  }
                  if (h == '192.168.43.20') {
                    peerConnectAttempts += 1;
                    if (peerConnectAttempts == 1) {
                      return <String, Object?>{'ok': false, 'errorCode': 'refused'};
                    }
                    return <String, Object?>{'ok': true, 'peerId': 'dev_timer_peer'};
                  }
                  return <String, Object?>{'ok': false, 'errorCode': 'unreachable'};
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

        // 1. 验证 SyncTransportConfig.lanCandidateHosts 协议解析与多候选顺序探测（含热点网关兜底）
        const cfg = SyncTransportConfig(
          spaceId: 'spc_r1_multi_ip',
          memberId: 'mem_a',
          deviceId: 'dev_pad_a',
          lanHost: '192.168.1.10',
          lanPort: 48811,
          lanCandidateHosts: <String>['192.168.100.10', '8.8.8.8'],
        );
        expect(cfg.resolvedLanCandidateHosts, <String>[
          '192.168.1.10',
          '192.168.100.10',
          '8.8.8.8',
        ]);

        final lan = LanRealtimeTransport(
          channel: ch,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: true,
          peerReconnectBaseDelay: const Duration(milliseconds: 25),
          maxPeerReconnectDelay: const Duration(milliseconds: 100),
        );
        addTearDown(lan.dispose);

        expect(await lan.connect(cfg), isTrue);
        expect(lan.candidateHosts, <String>['192.168.43.88', '192.168.1.88']);
        expect(lan.gatewayIp, '192.168.43.1');
        // 自动跳过公网 8.8.8.8，按顺序试 192.168.1.10 -> 192.168.100.10 -> 网关 192.168.43.1 命中！
        expect(triedHosts, <String>[
          '192.168.1.10',
          '192.168.100.10',
          '192.168.43.1',
        ]);
        expect(lan.hasConnectedPeer, isTrue);
        expect(lan.connectedPeerIds, contains('dev_hotspot_host'));

        // 2. 验证退避期真实单次 Timer 自动重连（首次失败后无需新事件，到期自动重试成功！）
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_peers',
          'peers': <Map<String, Object?>>[
            <String, Object?>{
              'deviceId': 'dev_timer_peer',
              'memberId': 'mem_b',
              'deviceName': '伴侣手机',
              'host': '192.168.43.20',
              'port': 48811,
              'isOnline': true,
            },
          ],
        });
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(peerConnectAttempts, 1);
        expect(lan.connectedPeerIds.contains('dev_timer_peer'), isFalse);

        // 等待退避 Timer（25ms）自然到期触发自动重试
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(peerConnectAttempts, 2);
        expect(lan.connectedPeerIds, contains('dev_timer_peer'));
      },
    );

    test(
      '[P1-03] 大原图应用层有序分片帧（blob_chunk_part/blob_chunk_end）双向稳传重组与下载超时诊断',
      () async {
        const chA = MethodChannel('test/r1_p1_03_chunk_a');
        const chB = MethodChannel('test/r1_p1_03_chunk_b');
        late LanRealtimeTransport lanA;
        late LanRealtimeTransport lanB;
        final sentFrameKinds = <String>[];
        final sentPartIndices = <int>[];
        var failOnPartTwo = false;

        Future<Object?> handleMock(
          MethodCall call, {
          required LanRealtimeTransport Function() peerGetter,
          required String localPeerId,
          required String remotePeerId,
          bool dropBlobGet = false,
        }) async {
          final args = call.arguments is Map
              ? Map<String, Object?>.from(call.arguments as Map)
              : const <String, Object?>{};
          switch (call.method) {
            case 'getLocalLanAddress':
              return <String, Object?>{
                'host': '192.168.43.10',
                'port': 48813,
                'serverRunning': true,
              };
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'host': '192.168.43.10',
                'port': 48813,
              };
            case 'listDiscoveredPeers':
              return <String, Object?>{
                'running': true,
                'connectedPeers': <String>[remotePeerId],
              };
            case 'sendLanFrame':
              final fk = (args['frameKind'] as String?) ?? '';
              if (fk == 'blob_chunk_part') {
                final index = args['partIndex']! as int;
                if (failOnPartTwo && index == 2) {
                  return <String, Object?>{'ok': false, 'errorCode': 'disconnected'};
                }
                sentPartIndices.add(index);
              }
              sentFrameKinds.add(fk);
              final payload = args['payloadBytes'] as Uint8List;
              if (!(dropBlobGet && fk == 'blob_get')) {
                Future<void>.microtask(() {
                  peerGetter().handleNativeEvent(<String, Object?>{
                    'type': 'lan_frame',
                    'peerId': localPeerId,
                    'payloadBytes': payload,
                  });
                });
              }
              return <String, Object?>{'ok': true, 'bytesSent': payload.length};
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        }

        var dropGetOnA = false;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          chA,
          (call) => handleMock(
            call,
            peerGetter: () => lanB,
            localPeerId: 'dev_phone_a',
            remotePeerId: 'dev_pad_b',
            dropBlobGet: dropGetOnA,
          ),
        );
        messenger.setMockMethodCallHandler(
          chB,
          (call) => handleMock(
            call,
            peerGetter: () => lanA,
            localPeerId: 'dev_pad_b',
            remotePeerId: 'dev_phone_a',
          ),
        );
        addTearDown(() {
          messenger.setMockMethodCallHandler(chA, null);
          messenger.setMockMethodCallHandler(chB, null);
        });

        final streamA = StreamController<Object?>.broadcast();
        final streamB = StreamController<Object?>.broadcast();
        addTearDown(streamA.close);
        addTearDown(streamB.close);

        // 用小阈值模拟 12~30 MiB 大原图分片场景（1234 B 密文 -> 5 片 + 1 结束帧）
        lanA = LanRealtimeTransport(
          channel: chA,
          eventStreamOverride: streamA.stream,
          listenNativeEventChannel: true,
          autoConnectDiscoveredPeers: false,
          blobDownloadTimeout: const Duration(milliseconds: 60),
          maxSingleFrameBlobBytes: 1024,
          blobChunkRawBytes: 300,
          maxChunkedBlobBytes: 4096,
        );
        lanB = LanRealtimeTransport(
          channel: chB,
          eventStreamOverride: streamB.stream,
          listenNativeEventChannel: true,
          autoConnectDiscoveredPeers: false,
          blobDownloadTimeout: const Duration(milliseconds: 60),
          maxSingleFrameBlobBytes: 1024,
          blobChunkRawBytes: 300,
          maxChunkedBlobBytes: 4096,
        );
        addTearDown(lanA.dispose);
        addTearDown(lanB.dispose);

        await lanA.connect(
          const SyncTransportConfig(
            spaceId: 'spc_r1_chunk',
            memberId: 'mem_a',
            deviceId: 'dev_phone_a',
            bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
            onWifi: true,
          ),
        );
        await lanB.connect(
          const SyncTransportConfig(
            spaceId: 'spc_r1_chunk',
            memberId: 'mem_b',
            deviceId: 'dev_pad_b',
            bandwidthPolicy: SyncBandwidthPolicy.wifiFullMirror,
            onWifi: true,
          ),
        );

        final receivedOnB = <InboundLanBlobPacket>[];
        lanB.inboundBlobs.listen(receivedOnB.add);

        final bigCipher = Uint8List.fromList(
          List<int>.generate(1234, (i) => (i * 37 + 11) & 0xFF),
        );
        final blobHash = SyncCryptoHelper.sha256BytesHex(bigCipher);

        // 1. uploadBlob 自动切分为 5 个 blob_chunk_part + 1 个 blob_chunk_end，收端 100% 比特级重组
        final uploadRes = await lanA.uploadBlob(
          blobHash: blobHash,
          tier: SyncBlobTier.original,
          encryptedBytes: bigCipher,
        );
        expect(uploadRes.ok, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          sentFrameKinds.where((k) => k == 'blob_chunk_part').length,
          5,
        );
        expect(
          sentFrameKinds.where((k) => k == 'blob_chunk_end').length,
          1,
        );
        expect(receivedOnB.length, 1);
        expect(receivedOnB.single.encryptedBytes, orderedEquals(bigCipher));

        // 2. 反向按需下载大原图（blob_get -> 对端 _serveInboundBlobRequest 分片回传 -> 完整重组）
        final secondCipher = Uint8List.fromList(
          List<int>.generate(1500, (i) => (i * 19 + 5) & 0xFF),
        );
        final secondHash = SyncCryptoHelper.sha256BytesHex(secondCipher);
        lanB.onResolveLocalEncryptedBlob = (hash, tier) async {
          if (hash == secondHash && tier == SyncBlobTier.original) {
            return secondCipher;
          }
          return null;
        };
        final downRes = await lanA.downloadBlob(
          blobHash: secondHash,
          tier: SyncBlobTier.original,
        );
        expect(downRes.ok, isTrue);
        expect(downRes.encryptedBytes, orderedEquals(secondCipher));

        // 3. 超出最大允许上限的大文件返回清晰错误码而非静默丢弃
        final oversized = Uint8List(5000);
        final overRes = await lanA.uploadBlob(
          blobHash: SyncCryptoHelper.sha256BytesHex(oversized),
          tier: SyncBlobTier.original,
          encryptedBytes: oversized,
        );
        expect(overRes.ok, isFalse);
        expect(overRes.errorCode, 'blob_too_large');

        // 4. 下载无回包时按可配超时返回 download_timeout
        dropGetOnA = true;
        final missingHash = SyncCryptoHelper.sha256Hex('missing-original-blob');
        final timeoutRes = await lanA.downloadBlob(
          blobHash: missingHash,
          tier: SyncBlobTier.original,
        );
        expect(timeoutRes.ok, isFalse);
        expect(timeoutRes.errorCode, 'download_timeout');

        final interrupted = Uint8List.fromList(bigCipher.reversed.toList());
        final interruptedHash = SyncCryptoHelper.sha256BytesHex(interrupted);
        sentPartIndices.clear();
        failOnPartTwo = true;
        final firstAttempt = await lanA.uploadBlob(
          blobHash: interruptedHash,
          tier: SyncBlobTier.original,
          encryptedBytes: interrupted,
        );
        expect(firstAttempt.ok, isFalse);
        expect(sentPartIndices, <int>[0, 1]);
        lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_disconnected', 'peerId': 'dev_phone_a',
        });
        lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_connected', 'peerId': 'dev_phone_a',
        });
        failOnPartTwo = false;
        sentPartIndices.clear();
        final resumedBlob = lanB.inboundBlobs.firstWhere((blob) => blob.blobHash == interruptedHash);
        final retry = await lanA.uploadBlob(
          blobHash: interruptedHash,
          tier: SyncBlobTier.original,
          encryptedBytes: interrupted,
        );
        expect(retry.ok, isTrue);
        expect(sentPartIndices, <int>[2, 3, 4]);
        expect((await resumedBlob.timeout(const Duration(seconds: 2))).encryptedBytes, orderedEquals(interrupted));
      },
    );

    testWidgets(
      '[P0-01 回归] FakeAsync 下未 mock EventChannel 且 startLanDiscoveryAndServer 抛 MissingPluginException 时 connect 回滚零挂起零泄露 Timer',
      (WidgetTester tester) async {
        const methodCh = MethodChannel('test/r1_fakeasync_rollback_method_ch');
        const unmockedEventCh = EventChannel(
          'test/r1_fakeasync_unmocked_event_ch',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(methodCh, (call) async {
          if (call.method == 'getLocalLanAddress') {
            return <String, Object?>{
              'host': '192.168.31.88',
              'port': 48712,
              'serverRunning': true,
            };
          }
          throw MissingPluginException('unimplemented ${call.method}');
        });
        addTearDown(() async {
          await LanRealtimeTransport.debugResetNativeEventRouters(
            channelName: unmockedEventCh.name,
          );
          messenger.setMockMethodCallHandler(methodCh, null);
        });

        final lan = LanRealtimeTransport.live(
          channel: methodCh,
          eventChannel: unmockedEventCh,
        );
        addTearDown(lan.dispose);

        bool? ok;
        unawaited(
          lan
              .connect(
                const SyncTransportConfig(
                  spaceId: 'spc_fakeasync_rollback',
                  memberId: 'mem_a',
                  deviceId: 'dev_a',
                ),
              )
              .then((v) => ok = v),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(ok, isFalse);
        expect(lan.connectionState, SyncTransportConnectionState.disconnected);
        unawaited(lan.dispose());
        await tester.pump();
      },
    );
  });

  group('R2 传输层深度复审专项回归（P1-NET-03~06 / P2-NET-02~04）', () {
    test(
      '[P1-NET-03] 乱序先到 blob_chunk_end 完整重组、断线立即唤醒等待器、32 MiB 统一上限',
      () async {
        expect(
          LanRealtimeTransport.defaultMaxChunkedBlobBytes,
          32 * 1024 * 1024,
        );

        const ch = MethodChannel('test/r2_p1_net_03_chunk_ch');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(ch, (call) async {
          switch (call.method) {
            case 'getLocalLanAddress':
              return <String, Object?>{
                'host': '192.168.43.10',
                'port': 48830,
                'serverRunning': true,
              };
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'host': '192.168.43.10',
                'port': 48830,
              };
            case 'listDiscoveredPeers':
              return <String, Object?>{
                'running': true,
                'connectedPeers': <String>['dev_peer_b'],
              };
            case 'sendLanFrame':
              return <String, Object?>{'ok': true};
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(ch, null));

        final overrideStream = StreamController<Object?>.broadcast();
        addTearDown(overrideStream.close);
        final lan = LanRealtimeTransport(
          channel: ch,
          eventStreamOverride: overrideStream.stream,
          listenNativeEventChannel: true,
          autoConnectDiscoveredPeers: false,
          blobDownloadTimeout: const Duration(seconds: 15),
          maxSingleFrameBlobBytes: 512,
          blobChunkRawBytes: 256,
          blobChunkPacingDelay: Duration.zero,
        );
        addTearDown(lan.dispose);

        await lan.connect(
          const SyncTransportConfig(
            spaceId: 'spc_r2_chunk',
            memberId: 'mem_a',
            deviceId: 'dev_a',
          ),
        );

        final received = <InboundLanBlobPacket>[];
        lan.inboundBlobs.listen(received.add);

        final payload = Uint8List.fromList(
          List<int>.generate(700, (i) => (i * 29 + 7) & 0xFF),
        );
        final sha = SyncCryptoHelper.sha256BytesHex(payload);

        // 1. 乱序先投递 blob_chunk_end，再乱序投递 part 2 -> 0 -> 1，必须 100% 比特级重组
        void injectFrame(Map<String, Object?> body) {
          lan.handleNativeEvent(<String, Object?>{
            'type': 'lan_frame',
            'peerId': 'dev_peer_b',
            'payloadBytes': Uint8List.fromList(utf8.encode(jsonEncode(body))),
          });
        }

        injectFrame(<String, Object?>{
          'frameKind': 'blob_chunk_end',
          'spaceId': 'spc_r2_chunk',
          'transferId': 'bt_out_of_order_01',
          'blobHash': sha,
          'tier': 'original',
          'totalParts': 3,
          'totalBytes': payload.length,
          'cipherSha256': sha,
        });
        injectFrame(<String, Object?>{
          'frameKind': 'blob_chunk_part',
          'spaceId': 'spc_r2_chunk',
          'transferId': 'bt_out_of_order_01',
          'blobHash': sha,
          'tier': 'original',
          'partIndex': 2,
          'totalParts': 3,
          'totalBytes': payload.length,
          'cipherSha256': sha,
          'chunkB64': base64Encode(payload.sublist(512, 700)),
        });
        injectFrame(<String, Object?>{
          'frameKind': 'blob_chunk_part',
          'spaceId': 'spc_r2_chunk',
          'transferId': 'bt_out_of_order_01',
          'blobHash': sha,
          'tier': 'original',
          'partIndex': 0,
          'totalParts': 3,
          'totalBytes': payload.length,
          'cipherSha256': sha,
          'chunkB64': base64Encode(payload.sublist(0, 256)),
        });
        injectFrame(<String, Object?>{
          'frameKind': 'blob_chunk_part',
          'spaceId': 'spc_r2_chunk',
          'transferId': 'bt_out_of_order_01',
          'blobHash': sha,
          'tier': 'original',
          'partIndex': 1,
          'totalParts': 3,
          'totalBytes': payload.length,
          'cipherSha256': sha,
          'chunkB64': base64Encode(payload.sublist(256, 512)),
        });

        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(received.length, 1);
        expect(received.single.encryptedBytes, orderedEquals(payload));

        // 2. 挂起 downloadBlob 时遇到 lan_peer_disconnected：立即失败唤醒（不干等 15s 超时）
        final missingHash = SyncCryptoHelper.sha256Hex('disconnect-wakeup');
        final sw = Stopwatch()..start();
        final downFuture = lan.downloadBlob(
          blobHash: missingHash,
          tier: SyncBlobTier.original,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_disconnected',
          'peerId': 'dev_peer_b',
        });
        final downRes = await downFuture;
        sw.stop();
        expect(downRes.ok, isFalse);
        expect(sw.elapsedMilliseconds, lessThan(1500));
      },
    );

    test(
      '[P1-NET-04] _NativeLanEventRouter 传递唯一 subscriptionId 并在 onDone/onError 后受控重挂不失聪',
      () async {
        const methodCh = MethodChannel('test/r2_p1_net_04_method_ch');
        const eventCh = EventChannel('test/r2_p1_net_04_event_ch');
        final observedSubIds = <String>[];
        MockStreamHandlerEventSink? latestSink;

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(methodCh, (call) async {
          switch (call.method) {
            case 'getLocalLanAddress':
              return <String, Object?>{
                'host': '192.168.43.1',
                'port': 48834,
                'serverRunning': true,
              };
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'host': '192.168.43.1',
                'port': 48834,
              };
            case 'listDiscoveredPeers':
              return <String, Object?>{'running': true};
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        });
        messenger.setMockStreamHandler(
          eventCh,
          MockStreamHandler.inline(
            onListen: (arguments, sink) {
              if (arguments is Map && arguments['subscriptionId'] is String) {
                observedSubIds.add(arguments['subscriptionId'] as String);
              }
              latestSink = sink;
            },
            onCancel: (_) {
              latestSink = null;
            },
          ),
        );
        addTearDown(() async {
          await LanRealtimeTransport.debugResetNativeEventRouters(
            channelName: eventCh.name,
          );
          messenger.setMockMethodCallHandler(methodCh, null);
          messenger.setMockStreamHandler(eventCh, null);
        });

        final lan = LanRealtimeTransport.live(
          channel: methodCh,
          eventChannel: eventCh,
        );
        addTearDown(lan.dispose);
        expect(
          await lan.connect(
            const SyncTransportConfig(
              spaceId: 'spc_r2_router',
              memberId: 'mem_a',
              deviceId: 'dev_a',
            ),
          ),
          isTrue,
        );
        expect(observedSubIds.length, 1);
        expect(observedSubIds.first, startsWith('lan_router_'));

        // 模拟原生流报错（onError + cancelOnError=true），路由器应在保留监听者前提下受控重挂并分配新 subscriptionId，且事件继续畅通送达！
        latestSink!.error(code: 'STREAM_BROKEN', message: 'transient error');
        await Future<void>.delayed(const Duration(milliseconds: 260));
        expect(observedSubIds.length, greaterThanOrEqualTo(2));
        expect(observedSubIds.last, isNot(observedSubIds.first));
        expect(latestSink, isNotNull);

        latestSink!.success(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': 'dev_recovered_peer',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(lan.connectedPeerIds, contains('dev_recovered_peer'));

        // 再模拟原生流意外 onDone，也应再次触发受控重挂并递增 subscriptionId
        final subCountBeforeDone = observedSubIds.length;
        latestSink!.endOfStream();
        await Future<void>.delayed(const Duration(milliseconds: 260));
        expect(observedSubIds.length, greaterThan(subCountBeforeDone));
      },
    );

    test(
      '[P1-NET-05] 跨端语音白名单正则、扩展名集与小写规范化与原生严格一致',
      () {
        expect(
          LanAddressGuard.isValidVoiceBlobKey('vn_20260601_001.m4a'),
          isTrue,
        );
        expect(
          LanAddressGuard.isValidVoiceBlobKey('voice_hello_01.mp3'),
          isTrue,
        );
        expect(
          LanAddressGuard.isValidVoiceBlobKey('VN_UpperCase_02.MP4'),
          isTrue,
        );
        expect(
          LanAddressGuard.isValidVoiceBlobKey('voice_note-99.opus'),
          isTrue,
        );
        // 严禁无前缀、多点号、前导点、暗室与非法后缀
        expect(LanAddressGuard.isValidVoiceBlobKey('random_audio.m4a'), isFalse);
        expect(LanAddressGuard.isValidVoiceBlobKey('vn_a.b.m4a'), isFalse);
        expect(LanAddressGuard.isValidVoiceBlobKey('.vn_hidden.m4a'), isFalse);
        expect(LanAddressGuard.isValidVoiceBlobKey('vn_vault_01.m4a'), isFalse);
        expect(LanAddressGuard.isValidVoiceBlobKey('vn_bad_01.exe'), isFalse);

        // 统一小写规范化（LAN 与 WebDAV 均大小写一致）
        expect(
          LanAddressGuard.normalizeBlobKeyForTier(
            'VN_MixedCase_01.M4A',
            SyncBlobTier.voiceNote,
          ),
          'vn_mixedcase_01.m4a',
        );
        expect(
          WebDavPathSpec.normalizeBlobSha256(
            'VN_MixedCase_01.M4A',
            tier: SyncBlobTier.voiceNote,
          ),
          WebDavPathSpec.normalizeBlobSha256(
            'vn_mixedcase_01.m4a',
            tier: SyncBlobTier.voiceNote,
          ),
        );
      },
    );

    test(
      '[P1-NET-06] 自动发现重连遇 CLOCK_SKEW 立即停退避置 error，且兼容原生 lan_auth_error 网关兜底事件',
      () async {
        const ch = MethodChannel('test/r2_p1_net_06_auth_ch');
        var connectPeerCalls = 0;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(ch, (call) async {
          switch (call.method) {
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'host': '192.168.43.88',
                'port': 48836,
              };
            case 'listDiscoveredPeers':
              return <String, Object?>{'running': true};
            case 'connectLanPeer':
              connectPeerCalls += 1;
              throw PlatformException(
                code: 'SECURITY_BLOCKED',
                message: 'CLOCK_SKEW',
                details: const <String, Object?>{
                  'authError': 'CLOCK_SKEW',
                  'serverTsMs': 1789000999000,
                },
              );
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(ch, null));

        final diagEvents = <LanAuthDiagnosticEvent>[];
        final unverifiedNotices = <RemoteUnbindSignal>[];
        final verifiedSignals = <RemoteUnbindSignal>[];
        final lan = LanRealtimeTransport(
          channel: ch,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: true,
          peerReconnectBaseDelay: const Duration(milliseconds: 20),
          maxPeerReconnectDelay: const Duration(milliseconds: 60),
          onAuthDiagnostic: diagEvents.add,
        );
        addTearDown(lan.dispose);
        lan.unverifiedRemoteUnbindNotices.listen(unverifiedNotices.add);
        lan.remoteUnbindSignals.listen(verifiedSignals.add);

        const spaceId = 'spc_r2_auth_diag';
        expect(
          await lan.connect(
            const SyncTransportConfig(
              spaceId: spaceId,
              memberId: 'mem_a',
              deviceId: 'dev_a',
            ),
          ),
          isTrue,
        );

        // 1. NSD/UDP 自动发现重连命中 CLOCK_SKEW：立即停退避（只试 1 次，绝不连试 8 次）并切 error 态
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_peers',
          'peers': <Map<String, Object?>>[
            <String, Object?>{
              'deviceId': 'dev_skew_peer',
              'memberId': 'mem_b',
              'deviceName': '时钟偏移平板',
              'host': '192.168.43.1',
              'port': 48836,
              'isOnline': true,
            },
          ],
        });
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(connectPeerCalls, 1, reason: '命中 CLOCK_SKEW 必须立即停止退避重试');
        expect(lan.hasClockSkewError, isTrue);
        expect(lan.lastConnectError, kLanClockSkewUserMessage);
        expect(lan.connectionState, SyncTransportConnectionState.error);

        // 2. 原生网关兜底上报 lan_auth_error（UNVERIFIED_SPACE_UNBOUND 与 CLOCK_SKEW）
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_auth_error',
          'authError': 'UNVERIFIED_SPACE_UNBOUND',
          'errorCode': 'UNVERIFIED_SPACE_UNBOUND',
          'unverifiedSpaceUnbound': true,
          'verified': false,
          'statusCode': 410,
          'spaceIdHash': SyncCryptoHelper.lanSpaceIdHash(spaceId),
          'host': '192.168.43.1',
          'port': 48836,
          'source': 'gateway_fallback',
          'detectedAtMs': 1789001000000,
        });
        await Future<void>.delayed(Duration.zero);
        expect(verifiedSignals, isEmpty);
        expect(unverifiedNotices.length, 1);
        expect(lan.lastUnverifiedUnbindSignal, isNotNull);

        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_auth_error',
          'authError': 'CLOCK_SKEW',
          'errorCode': 'CLOCK_SKEW',
          'serverTsMs': 1789001234000,
          'host': '192.168.43.1',
          'port': 48836,
          'source': 'gateway_fallback',
        });
        await Future<void>.delayed(Duration.zero);
        expect(lan.lastClockSkewServerTsMs, 1789001234000);
        expect(
          diagEvents.where((e) => e.code == 'CLOCK_SKEW').length,
          greaterThanOrEqualTo(2),
        );
      },
    );

    test(
      '[P2-NET-02 & P2-NET-03 & P2-NET-04] WebDAV 墓碑 ensureDirs=true、历史 lanHost 撞本机仍探热点网关、解绑帧透传 initiatorDisplayName',
      () async {
        // 1. P2-NET-02: WebDAV notifySpaceUnbound 必须传 ensureDirs: true
        const davCh = MethodChannel('test/r2_p2_webdav_ensure_dirs_ch');
        Map<Object?, Object?>? putArgs;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(davCh, (call) async {
          switch (call.method) {
            case 'saveWebDavConfig':
            case 'testWebDavConnection':
              return <String, Object?>{'ok': true};
            case 'webDavPutEncrypted':
              putArgs = Map<Object?, Object?>.from(call.arguments as Map);
              return <String, Object?>{'ok': true, 'bytesSent': 64};
            default:
              return null;
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(davCh, null));

        final dav = WebDavSyncTransport(channel: davCh);
        addTearDown(dav.dispose);
        expect(
          await dav.connect(
            const SyncTransportConfig(
              spaceId: 'spc_r2_dav',
              memberId: 'mem_a',
              deviceId: 'dev_a',
              webdavBaseUrl: 'https://dav.example.com/withyou',
              webdavUsername: 'alice',
            ),
          ),
          isTrue,
        );
        final markedDav = await dav.notifySpaceUnbound(
          spaceId: 'spc_r2_dav',
          initiatorMemberId: 'mem_a',
          unboundAtMs: 1789002000000,
          encryptedTombstoneBytes: Uint8List.fromList(List<int>.filled(48, 9)),
        );
        expect(markedDav, isTrue);
        expect(putArgs?['ensureDirs'], isTrue);

        // 2. P2-NET-03 & P2-NET-04: 历史 lanHost 撞本机 IP 仍探热点网关 + 解绑控制帧透传 initiatorDisplayName
        const lanCh = MethodChannel('test/r2_p2_lan_gw_name_ch');
        final triedHosts = <String>[];
        messenger.setMockMethodCallHandler(lanCh, (call) async {
          final args = call.arguments is Map
              ? Map<String, Object?>.from(call.arguments as Map)
              : const <String, Object?>{};
          switch (call.method) {
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'host': '192.168.43.88',
                'port': 48840,
                'gatewayIp': '192.168.43.1',
                'isLikelyEmulatorNat': false,
              };
            case 'connectLanPeer':
              final h = (args['host'] as String?) ?? '';
              triedHosts.add(h);
              if (h == '192.168.43.1') {
                return <String, Object?>{'ok': true, 'peerId': 'dev_hotspot_gw'};
              }
              return <String, Object?>{'ok': false};
            case 'listDiscoveredPeers':
              return <String, Object?>{'running': true};
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(lanCh, null));

        const spaceKey = 'r2-p2-net-04-key';
        final lan = LanRealtimeTransport(
          channel: lanCh,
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
        addTearDown(lan.dispose);
        final signals = <RemoteUnbindSignal>[];
        lan.remoteUnbindSignals.listen(signals.add);

        // 历史 lanHost 与本机 _boundHost + _boundPort 完全碰撞 -> 跳过本机但仍追加热点 _lastGateway 192.168.43.1 建连成功！
        expect(
          await lan.connect(
            const SyncTransportConfig(
              spaceId: 'spc_r2_p2',
              memberId: 'mem_b',
              deviceId: 'dev_b',
              lanHost: '192.168.43.88',
              lanPort: 48840,
            ),
          ),
          isTrue,
        );
        expect(triedHosts, <String>['192.168.43.1']);
        expect(lan.hasConnectedPeer, isTrue);

        const ts = 1789003000000;
        final proof = SyncCryptoHelper.computeCloudUnbindProof(
          spaceKeyMaterial: spaceKey,
          spaceId: 'spc_r2_p2',
          unboundByMemberId: 'mem_a',
          unboundAtMs: ts,
        );
        lan.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': 'dev_hotspot_gw',
          'payloadBytes': Uint8List.fromList(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'frameKind': 'space_unbound',
                'spaceId': 'spc_r2_p2',
                'initiatorMemberId': 'mem_a',
                'initiatorDisplayName': '林晚',
                'unboundAtMs': ts,
                'unbindProof': proof,
              }),
            ),
          ),
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(signals.length, 1);
        expect(signals.single.verifiedCryptographically, isTrue);
        expect(signals.single.initiatorDisplayName, '林晚');
      },
    );

    testWidgets(
      '[P2-R3-03] 耗尽自动重挂上限后显式重连复位 _reattachAttempts 并恢复自动重挂能力',
      (tester) async {
        const methodCh = MethodChannel('test/r3_p2_03_method_ch');
        const eventCh = EventChannel('test/r3_p2_03_event_ch');
        final observedSubIds = <String>[];
        MockStreamHandlerEventSink? latestSink;
        var failRemaining = 6;

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(methodCh, (call) async {
          switch (call.method) {
            case 'getLocalLanAddress':
              return <String, Object?>{
                'host': '192.168.43.1',
                'port': 48842,
                'serverRunning': true,
              };
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'host': '192.168.43.1',
                'port': 48842,
              };
            case 'listDiscoveredPeers':
              return <String, Object?>{'running': true};
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        });
        messenger.setMockStreamHandler(
          eventCh,
          MockStreamHandler.inline(
            onListen: (arguments, sink) {
              if (arguments is Map && arguments['subscriptionId'] is String) {
                observedSubIds.add(arguments['subscriptionId'] as String);
              }
              latestSink = sink;
              if (failRemaining > 0) {
                failRemaining -= 1;
                scheduleMicrotask(() {
                  sink.error(code: 'STREAM_BROKEN', message: 'transient error');
                });
              }
            },
            onCancel: (_) {
              latestSink = null;
            },
          ),
        );
        addTearDown(() async {
          await LanRealtimeTransport.debugResetNativeEventRouters(
            channelName: eventCh.name,
          );
          messenger.setMockMethodCallHandler(methodCh, null);
          messenger.setMockStreamHandler(eventCh, null);
        });

        final lan = LanRealtimeTransport.live(
          channel: methodCh,
          eventChannel: eventCh,
        );
        addTearDown(lan.dispose);

        const cfg = SyncTransportConfig(
          spaceId: 'spc_r3_p2_03',
          memberId: 'mem_a',
          deviceId: 'dev_a',
        );
        expect(await lan.connect(cfg), isTrue);

        // 推进虚拟时钟耗尽 5 次自动重挂（150 + 300 + 600 + 1200 + 2400 ms）
        for (final stepMs in <int>[200, 350, 650, 1250, 2500]) {
          await tester.pump(Duration(milliseconds: stepMs));
        }
        expect(observedSubIds.length, 6);
        // 上限耗尽后不再继续自动重挂
        await tester.pump(const Duration(seconds: 5));
        expect(observedSubIds.length, 6);

        // 显式重连走 _attachNativeEventChannel -> ensureSubscribed(..., resetReattachAttempts: true)
        // 让第 7 次订阅再发生一次瞬态错误，验证配额复位后可在 150ms 内自动重挂到第 8 次并恢复收包
        failRemaining = 1;
        expect(await lan.connect(cfg), isTrue);
        await tester.pump();
        expect(observedSubIds.length, 7);

        await tester.pump(const Duration(milliseconds: 220));
        expect(observedSubIds.length, 8);
        expect(latestSink, isNotNull);

        latestSink!.success(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': 'dev_after_reset_peer',
        });
        await tester.pump();
        expect(lan.connectedPeerIds, contains('dev_after_reset_peer'));

        await lan.dispose();
        await tester.pump();
      },
    );
  });
}
