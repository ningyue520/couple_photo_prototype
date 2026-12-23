import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _ProofReplyOverride = FutureOr<void> Function({
  required String peerId,
  required String spaceId,
  required String queryId,
  required String session,
  required List<Map<Object?, Object?>> items,
  required void Function(Map<String, Object?> present, {String? overrideSession})
  sendReply,
});

class _R3DeliveryHarness {
  _R3DeliveryHarness({
    required this.messenger,
    required this.syncChannel,
    required this.lanChannel,
    required this.storageChannel,
    required this.photos,
    this.enableDiskPersistence = false,
    this.partnerDeviceBName = '手机 B',
    this.partnerDeviceCName = '平板 C',
    int initialClockMs = 1790000000000,
  }) : nowMs = initialClockMs;

  final TestDefaultBinaryMessenger messenger;
  final MethodChannel syncChannel;
  final MethodChannel partnerSyncChannel = const MethodChannel(
    'test/v125_google_r3_partner_sync',
  );
  final MethodChannel lanChannel;
  final MethodChannel storageChannel;
  final List<PhotoItem> photos;
  final bool enableDiskPersistence;
  final String partnerDeviceBName;
  final String partnerDeviceCName;

  int nowMs;
  bool persistWriteOk = true;
  bool persistWriteThrows = false;
  VoidCallback? onBeforeSaveSnapshot;
  String? persistedSpaceSnapshotJson;
  final Map<String, String> persistedStorageFiles = <String, String>{};
  final Map<String, String> sessionByPeer = <String, String>{
    'dev_bob_b': 'sess_b_v1',
    'dev_bob_c': 'sess_c_v1',
  };
  final Map<String, Map<String, Map<String, bool>>> peerReplies =
      <String, Map<String, Map<String, bool>>>{
        'dev_bob_b': <String, Map<String, bool>>{},
        'dev_bob_c': <String, Map<String, bool>>{},
      };
  final List<String> queriedPeers = <String>[];
  final List<List<String>> queriedPhotoIdBatches = <List<String>>[];
  _ProofReplyOverride? customProofHandler;

  late AlbumLibraryStore library;
  late MemoryInteractionStore interactions;
  late AlbumModel album;
  late CoupleSpaceStore store;
  late CoupleSpaceStore partner;
  late LanRealtimeTransport lan;
  late CoupleLibraryBridge bridge;
  int _envelopeSeq = 0;

  void installChannelMocks() {
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'read') {
        final name = call.arguments is Map
            ? (call.arguments as Map)['fileName'] as String?
            : null;
        return name == null ? null : persistedStorageFiles[name];
      }
      if (call.method == 'write') {
        final args = call.arguments as Map?;
        final name = args?['fileName'] as String?;
        final content = args?['content'] as String?;
        if (name != null && content != null) {
          persistedStorageFiles[name] = content;
        }
        return true;
      }
      return null;
    });

    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'saveCoupleSpaceSnapshot') {
        onBeforeSaveSnapshot?.call();
        if (persistWriteThrows) {
          throw PlatformException(code: 'IO_WRITE_DENIED', message: 'disk_ro');
        }
        if (!persistWriteOk) {
          return <String, Object?>{'ok': false};
        }
        persistedSpaceSnapshotJson = call.arguments['json'] as String?;
        return <String, Object?>{'ok': true};
      }
      if (call.method == 'loadCoupleSpaceSnapshot') {
        final saved = persistedSpaceSnapshotJson;
        if (saved == null || saved.isEmpty) {
          return <String, Object?>{'exists': false};
        }
        return <String, Object?>{'exists': true, 'json': saved};
      }
      if (call.method == 'loadSpaceMasterKey') {
        return <String, Object?>{'hasKey': true};
      }
      if (call.method == 'hasMasterKey') {
        return true;
      }
      return null;
    });

    messenger.setMockMethodCallHandler(partnerSyncChannel, (call) async {
      if (call.method == 'saveCoupleSpaceSnapshot') {
        return <String, Object?>{'ok': true};
      }
      if (call.method == 'loadCoupleSpaceSnapshot') {
        return <String, Object?>{'exists': false};
      }
      if (call.method == 'loadSpaceMasterKey') {
        return <String, Object?>{'hasKey': true};
      }
      if (call.method == 'hasMasterKey') {
        return true;
      }
      return null;
    });

    messenger.setMockMethodCallHandler(lanChannel, (call) async {
      if (call.method == 'startLanDiscoveryAndServer') {
        return <String, Object?>{
          'ok': true,
          'host': '192.168.1.60',
          'port': 48760,
        };
      }
      if (call.method == 'partnerProofSession') {
        final peerId = call.arguments['peerId'] as String;
        return sessionByPeer[peerId];
      }
      if (call.method == 'encryptEnvelope') {
        final opsJson = call.arguments['opsJson'] as String;
        return <String, Object?>{
          'keyVersion': 1,
          'nonceB64': base64Encode(List<int>.filled(12, 1)),
          'ciphertextB64': base64Encode(utf8.encode(opsJson)),
          'authTagB64': base64Encode(List<int>.filled(16, 2)),
          'aadB64': '',
        };
      }
      if (call.method == 'decryptEnvelope') {
        final env = call.arguments['envelope'] as Map;
        return utf8.decode(base64Decode(env['ciphertextB64'] as String));
      }
      if (call.method == 'sendLanFrame') {
        final kind = call.arguments['frameKind'] as String;
        final peerId = call.arguments['peerId'] as String;
        final bytes = call.arguments['payloadBytes'] as Uint8List;
        if (kind == 'blob_has_query') {
          queriedPeers.add(peerId);
          final outer = Map<String, dynamic>.from(
            jsonDecode(utf8.decode(bytes)) as Map,
          );
          final sealed = Map<String, dynamic>.from(outer['sealed'] as Map);
          final decoded = Map<String, dynamic>.from(
            jsonDecode(
                  utf8.decode(base64Decode(sealed['ciphertextB64'] as String)),
                )
                as Map,
          );
          final items = (decoded['items'] as List)
              .cast<Map<Object?, Object?>>();
          queriedPhotoIdBatches.add(
            items.map((e) => e['photoId'].toString()).toSet().toList()..sort(),
          );
          final queryId = decoded['queryId'] as String;
          final spaceId = decoded['spaceId'] as String;
          final sentSession = decoded['session'] as String;

          void emitReply(
            Map<String, Object?> present, {
            String? overrideSession,
          }) {
            final replyPlain = jsonEncode(<String, Object?>{
              'kind': 'blob_has_reply',
              'spaceId': spaceId,
              'recipient': store.myDeviceId,
              'session': overrideSession ?? sentSession,
              'queryId': queryId,
              'digest': SyncCryptoHelper.sha256Hex(jsonEncode(items)),
              'present': present,
            });
            final replySealed = <String, Object?>{
              'algorithm': 'AES-256-GCM',
              'keyVersion': 1,
              'senderMemberId': 'bob',
              'senderDeviceId': peerId,
              'envelopeId': 'proof_r3_${++_envelopeSeq}',
              'sentAtMs': nowMs,
              'nonceB64': base64Encode(List<int>.filled(12, 3)),
              'ciphertextB64': base64Encode(utf8.encode(replyPlain)),
              'authTagB64': base64Encode(List<int>.filled(16, 4)),
            };
            lan.handleNativeEvent(<String, Object?>{
              'type': 'lan_frame',
              'peerId': peerId,
              'payloadBytes': Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'frameKind': 'blob_has_reply',
                    'sealed': replySealed,
                  }),
                ),
              ),
            });
          }

          final override = customProofHandler;
          if (override != null) {
            unawaited(
              Future<void>.microtask(
                () => override(
                  peerId: peerId,
                  spaceId: spaceId,
                  queryId: queryId,
                  session: sentSession,
                  items: items,
                  sendReply: emitReply,
                ),
              ),
            );
          } else {
            final present = <String, Object?>{};
            for (final item in items) {
              final key = item['key'] as String;
              final photoId = item['photoId'] as String;
              final tier = item['tier'] as String;
              final ok = peerReplies[peerId]?[photoId]?[tier] == true;
              present[key] = ok;
              present['saved1:$key'] = ok;
            }
            scheduleMicrotask(() => emitReply(present));
          }
        }
        return <String, Object?>{'ok': true, 'bytesSent': bytes.length};
      }
      return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
    });
  }

  Future<void> init({bool connectBothPeers = true}) async {
    installChannelMocks();
    library = AlbumLibraryStore(useDetailedStorage: false);
    interactions = MemoryInteractionStore(useDetailedStorage: false);
    await library.load();
    await interactions.load();
    album = library.createAlbum(title: 'R3 核对合成相册', initialPhotos: photos);
    await library.flushChanges();

    store = CoupleSpaceStore(
      initialMemberId: 'alice',
      initialDeviceId: 'dev_alice_r3',
      nowMsProvider: () => nowMs,
      enableDiskPersistence: enableDiskPersistence,
    );
    await store.load();
    final invite = await store.createWaxPairingInvite(
      customSpaceId: 'space_r3_synth',
    );
    partner = CoupleSpaceStore(
      initialMemberId: 'bob',
      initialDeviceId: 'dev_bob_b',
      syncChannel: partnerSyncChannel,
      nowMsProvider: () => nowMs,
      enableDiskPersistence: false,
    );
    await partner.load();
    await partner.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
    store.completePairingWithPartner(
      partnerMemberId: partner.myMemberId,
      partnerDisplayName: 'Bob',
      partnerDeviceId: 'dev_bob_b',
      partnerDeviceName: partnerDeviceBName,
      partnerPublicKeyB64: partner.myPublicKeyB64,
    );

    final updatedPartner = store.space.partner!.copyWith(
      devices: <SyncDevice>[
        store.space.partner!.devices.first.copyWith(addedAtMs: nowMs),
        SyncDevice(
          deviceId: 'dev_bob_c',
          memberId: partner.myMemberId,
          deviceName: partnerDeviceCName,
          formFactor: DeviceFormFactor.tablet,
          addedAtMs: nowMs + 1,
          isOnline: true,
        ),
      ],
    );
    final snap = Map<String, dynamic>.from(store.exportPersistenceSnapshot());
    final spaceJson = Map<String, dynamic>.from(snap['space'] as Map);
    spaceJson['members'] = <Object?>[
      store.space.me!.toJson(),
      updatedPartner.toJson(),
    ];
    snap['space'] = spaceJson;
    store.importPersistenceSnapshot(snap);

    store.mergeEngine.applyOp(
      SyncOp(
        opId: 'op_r3_album',
        spaceId: store.space.spaceId,
        authorMemberId: store.myMemberId,
        deviceId: store.myDeviceId,
        hlc: HlcTimestamp(
          physicalMs: nowMs + 2,
          logicalCounter: 1,
          deviceId: store.myDeviceId,
        ),
        type: SyncOpType.albumMetaUpdate,
        entityId: album.albumId,
        payload: <String, Object?>{'title': album.title, 'layer': 'shared'},
      ),
    );
    for (var i = 0; i < photos.length; i++) {
      final p = photos[i];
      store.mergeEngine.applyOp(
        SyncOp(
          opId: 'op_r3_photo_$i',
          spaceId: store.space.spaceId,
          authorMemberId: store.myMemberId,
          deviceId: store.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: nowMs + 10 + i,
            logicalCounter: i + 1,
            deviceId: store.myDeviceId,
          ),
          type: SyncOpType.photoUpsert,
          entityId: p.id,
          payload: <String, Object?>{
            'photoId': p.id,
            'albumId': album.albumId,
            'sha256': p.sha256,
            'isMotionPhoto': p.isLivePhoto,
            if (p.isLivePhoto)
              'motionBlobHash': (i + 5000).toRadixString(16).padLeft(64, 'c'),
          },
        ),
      );
    }

    lan = LanRealtimeTransport(
      channel: lanChannel,
      listenNativeEventChannel: false,
      autoConnectDiscoveredPeers: false,
    );
    await store.connectTransport(
      lan,
      configOverride: SyncTransportConfig(
        spaceId: store.space.spaceId,
        memberId: store.myMemberId,
        deviceId: store.myDeviceId,
      ),
    );
    bridge = CoupleLibraryBridge(
      libraryStore: library,
      interactionStore: interactions,
      coupleSpaceStore: store,
    );
    if (connectBothPeers) {
      connectPeer('dev_bob_b');
      connectPeer('dev_bob_c');
      await pumpEventQueue();
    }
  }

  void connectPeer(String peerId) {
    lan.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': peerId,
    });
  }

  void disconnectPeer(String peerId) {
    lan.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_disconnected',
      'peerId': peerId,
    });
  }

  void dispose() {
    bridge.dispose();
    library.dispose();
    interactions.dispose();
    store.dispose();
    partner.dispose();
  }
}

PhotoItem _stillPhoto(String id, int seed) => PhotoItem(
  id: id,
  assetPath: '/user_photos/$id.jpg',
  aspectHint: 'portrait',
  dateLabel: '2026.12.23',
  timeLabel: '09:00',
  caption: '合成静图 $id',
  sha256: seed.toRadixString(16).padLeft(64, 'a'),
);

PhotoItem _livePhoto(String id, int seed) => PhotoItem(
  id: id,
  assetPath: '/user_photos/$id.jpg',
  aspectHint: 'portrait',
  dateLabel: '2026.12.23',
  timeLabel: '09:30',
  caption: '合成实况 $id',
  sha256: seed.toRadixString(16).padLeft(64, 'b'),
  mediaType: 'motion_photo',
  motionVideoPath: '/user_photos/$id.motion.mp4',
  motionDurationMs: 1800,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const lanChannel = MethodChannel('test/v125_google_r3_lan');
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(syncChannel, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('test/v125_google_r3_partner_sync'),
      null,
    );
    messenger.setMockMethodCallHandler(lanChannel, null);
    messenger.setMockMethodCallHandler(storageChannel, null);
  });

  group('V12.5 Google R3 — Per-Round Delivery Confirmation Matrix', () {
    test(
      'R3-01: same peer & session across 2/2 -> 1/2 -> 0/2 reports exact round counts and preserves historical timestamps',
      () async {
        final p1 = _stillPhoto('r3_01_p1', 11);
        final p2 = _stillPhoto('r3_01_p2', 12);
        final h = _R3DeliveryHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[p1, p2],
        );
        await h.init();
        addTearDown(h.dispose);

        const peerB = 'dev_bob_b';
        h.peerReplies[peerB]![p1.id] = <String, bool>{'original': true};
        h.peerReplies[peerB]![p2.id] = <String, bool>{'original': true};

        // Round 1: 2/2 true
        h.nowMs += 60000;
        final t1 = h.nowMs;
        final res1 = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        expect(res1, isNotNull);
        expect(res1!.length, 2);
        expect(res1[p1.id]?.fullySaved, isTrue);
        expect(res1[p2.id]?.fullySaved, isTrue);
        expect(res1[p1.id]?.originalAtMs, t1);
        expect(res1[p2.id]?.originalAtMs, t1);
        final last1 = h.bridge.lastDeliveryCheckForPeer(peerB);
        expect(last1, isNotNull);
        expect(last1!.inconclusive, isFalse);
        expect(last1.checkedCount, 2);
        expect(last1.confirmedCount, 2);
        expect(h.bridge.photoDelivery(p1.id, peerId: peerB)?.originalAtMs, t1);
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, t1);

        // Round 2: 1/2 (p1=true, p2=false)
        h.nowMs += 60000;
        final t2 = h.nowMs;
        h.peerReplies[peerB]![p2.id]!['original'] = false;
        final res2 = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        expect(res2, isNotNull);
        expect(res2!.length, 2);
        expect(res2[p1.id]?.fullySaved, isTrue);
        expect(res2[p1.id]?.originalAtMs, t2);
        expect(res2[p2.id]?.fullySaved, isFalse);
        expect(res2[p2.id]?.originalAtMs, isNull);
        final last2 = h.bridge.lastDeliveryCheckForPeer(peerB);
        expect(last2, isNotNull);
        expect(last2!.inconclusive, isFalse);
        expect(last2.checkedCount, 2);
        expect(last2.confirmedCount, 1);
        // Historical evidence for p2 MUST stay intact at t1.
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, t1);
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.fullySaved, isTrue);
        expect(h.bridge.photoDelivery(p1.id, peerId: peerB)?.originalAtMs, t2);

        // Round 3: 0/2 (p1=false, p2=false)
        h.nowMs += 60000;
        h.peerReplies[peerB]![p1.id]!['original'] = false;
        final res3 = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        expect(res3, isNotNull);
        expect(res3!.length, 2);
        expect(res3[p1.id]?.fullySaved, isFalse);
        expect(res3[p2.id]?.fullySaved, isFalse);
        expect(res3[p1.id]?.originalAtMs, isNull);
        expect(res3[p2.id]?.originalAtMs, isNull);
        final last3 = h.bridge.lastDeliveryCheckForPeer(peerB);
        expect(last3, isNotNull);
        expect(last3!.inconclusive, isFalse);
        expect(last3.checkedCount, 2);
        expect(last3.confirmedCount, 0);
        // Historical evidence for both photos MUST stay intact with original timestamps.
        expect(h.bridge.photoDelivery(p1.id, peerId: peerB)?.originalAtMs, t2);
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, t1);
      },
    );

    test(
      'R3-02: subset query with duplicate IDs counts only deduplicated targets and excludes unselected photos',
      () async {
        final p1 = _stillPhoto('r3_02_p1', 21);
        final p2 = _stillPhoto('r3_02_p2', 22);
        final p3 = _stillPhoto('r3_02_p3', 23);
        final h = _R3DeliveryHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[p1, p2, p3],
        );
        await h.init();
        addTearDown(h.dispose);

        const peerB = 'dev_bob_b';
        for (final p in <PhotoItem>[p1, p2, p3]) {
          h.peerReplies[peerB]![p.id] = <String, bool>{'original': true};
        }

        // Round 1: all 3 confirmed
        h.nowMs += 60000;
        final t1 = h.nowMs;
        final res1 = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id, p3.id],
          targetPeerId: peerB,
        );
        expect(res1?.length, 3);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.checkedCount, 3);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 3);

        // Round 2: query only [p1, p2] with duplicates while p2=false and p3 remains true (unselected).
        h.nowMs += 60000;
        h.peerReplies[peerB]![p2.id]!['original'] = false;
        final res2 = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p1.id, p2.id, p2.id, p1.id],
          targetPeerId: peerB,
        );
        expect(res2, isNotNull);
        expect(res2!.keys.toSet(), <String>{p1.id, p2.id});
        expect(res2.containsKey(p3.id), isFalse);
        expect(res2[p1.id]?.fullySaved, isTrue);
        expect(res2[p2.id]?.fullySaved, isFalse);
        final last2 = h.bridge.lastDeliveryCheckForPeer(peerB)!;
        expect(last2.inconclusive, isFalse);
        expect(last2.checkedCount, 2);
        expect(last2.confirmedCount, 1);
        // Unselected p3 retains its historical evidence untouched.
        expect(h.bridge.photoDelivery(p3.id, peerId: peerB)?.originalAtMs, t1);

        // Round 3: duplicate single false target [p2, p2]
        h.nowMs += 60000;
        final res3 = await h.bridge.refreshPhotoDelivery(
          <String>[p2.id, p2.id],
          targetPeerId: peerB,
        );
        expect(res3, isNotNull);
        expect(res3!.keys.toSet(), <String>{p2.id});
        expect(res3[p2.id]?.fullySaved, isFalse);
        final last3 = h.bridge.lastDeliveryCheckForPeer(peerB)!;
        expect(last3.checkedCount, 1);
        expect(last3.confirmedCount, 0);
      },
    );

    test(
      'R3-03: live photo never borrows prior motion or stitches original/motion across rounds; requires both in the same round',
      () async {
        final liveA = _livePhoto('r3_03_live_a', 31);
        final liveB = _livePhoto('r3_03_live_b', 32);
        final liveC = _livePhoto('r3_03_live_c', 33);
        final h = _R3DeliveryHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[liveA, liveB, liveC],
        );
        await h.init();
        addTearDown(h.dispose);

        const peerB = 'dev_bob_b';

        // Part A: liveA fully confirmed first, then only original true on next round.
        h.nowMs += 60000;
        final tA1 = h.nowMs;
        h.peerReplies[peerB]![liveA.id] = <String, bool>{
          'original': true,
          'motion': true,
        };
        final resA1 = await h.bridge.refreshPhotoDelivery(
          <String>[liveA.id],
          targetPeerId: peerB,
        );
        expect(resA1?[liveA.id]?.fullySaved, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 1);
        expect(h.bridge.photoDelivery(liveA.id, peerId: peerB)?.originalAtMs, tA1);
        expect(h.bridge.photoDelivery(liveA.id, peerId: peerB)?.motionAtMs, tA1);

        h.nowMs += 60000;
        final tA2 = h.nowMs;
        h.peerReplies[peerB]![liveA.id] = <String, bool>{
          'original': true,
          'motion': false,
        };
        final resA2 = await h.bridge.refreshPhotoDelivery(
          <String>[liveA.id],
          targetPeerId: peerB,
        );
        expect(resA2, isNotNull);
        expect(resA2![liveA.id]?.originalAtMs, tA2);
        expect(resA2[liveA.id]?.motionAtMs, isNull);
        expect(resA2[liveA.id]?.fullySaved, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.checkedCount, 1);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);
        // Historical full confirmation on liveA stays preserved at tA1.
        final histA = h.bridge.photoDelivery(liveA.id, peerId: peerB);
        expect(histA?.fullySaved, isTrue);
        expect(histA?.latestConfirmedAtMs, tA1);

        // Part B: liveB round 1 original-only, round 2 motion-only -> MUST NOT stitch into complete!
        h.nowMs += 60000;
        final tB1 = h.nowMs;
        h.peerReplies[peerB]![liveB.id] = <String, bool>{
          'original': true,
          'motion': false,
        };
        final resB1 = await h.bridge.refreshPhotoDelivery(
          <String>[liveB.id],
          targetPeerId: peerB,
        );
        expect(resB1?[liveB.id]?.originalAtMs, tB1);
        expect(resB1?[liveB.id]?.motionAtMs, isNull);
        expect(resB1?[liveB.id]?.fullySaved, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);

        h.nowMs += 60000;
        final tB2 = h.nowMs;
        h.peerReplies[peerB]![liveB.id] = <String, bool>{
          'original': false,
          'motion': true,
        };
        final resB2 = await h.bridge.refreshPhotoDelivery(
          <String>[liveB.id],
          targetPeerId: peerB,
        );
        expect(resB2, isNotNull);
        expect(resB2![liveB.id]?.originalAtMs, isNull);
        expect(resB2[liveB.id]?.motionAtMs, tB2);
        expect(resB2[liveB.id]?.fullySaved, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.checkedCount, 1);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);
        // Historical and union summary MUST NOT stitch round-1 original + round-2 motion!
        expect(
          h.bridge.photoDelivery(liveB.id, peerId: peerB)?.fullySaved,
          isFalse,
        );
        expect(
          h.bridge.resolvePhotoDeliverySummary(liveB.id).unionFullySaved,
          isFalse,
        );

        // Part B Round 3: both original and motion confirmed in the SAME round -> now complete!
        h.nowMs += 60000;
        final tB3 = h.nowMs;
        h.peerReplies[peerB]![liveB.id] = <String, bool>{
          'original': true,
          'motion': true,
        };
        final resB3 = await h.bridge.refreshPhotoDelivery(
          <String>[liveB.id],
          targetPeerId: peerB,
        );
        expect(resB3?[liveB.id]?.originalAtMs, tB3);
        expect(resB3?[liveB.id]?.motionAtMs, tB3);
        expect(resB3?[liveB.id]?.fullySaved, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 1);
        expect(
          h.bridge.photoDelivery(liveB.id, peerId: peerB)?.fullySaved,
          isTrue,
        );
        expect(
          h.bridge.resolvePhotoDeliverySummary(liveB.id).unionFullySaved,
          isTrue,
        );

        // Part C (reverse order): liveC round 1 motion-only, round 2 original-only -> MUST NOT stitch either!
        h.nowMs += 60000;
        h.peerReplies[peerB]![liveC.id] = <String, bool>{
          'original': false,
          'motion': true,
        };
        final resC1 = await h.bridge.refreshPhotoDelivery(
          <String>[liveC.id],
          targetPeerId: peerB,
        );
        expect(resC1?[liveC.id]?.fullySaved, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);

        h.nowMs += 60000;
        h.peerReplies[peerB]![liveC.id] = <String, bool>{
          'original': true,
          'motion': false,
        };
        final resC2 = await h.bridge.refreshPhotoDelivery(
          <String>[liveC.id],
          targetPeerId: peerB,
        );
        expect(resC2?[liveC.id]?.fullySaved, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);
        expect(
          h.bridge.photoDelivery(liveC.id, peerId: peerB)?.fullySaved,
          isFalse,
        );
        expect(
          h.bridge.resolvePhotoDeliverySummary(liveC.id).unionFullySaved,
          isFalse,
        );

        h.nowMs += 60000;
        h.peerReplies[peerB]![liveC.id] = <String, bool>{
          'original': true,
          'motion': true,
        };
        final resC3 = await h.bridge.refreshPhotoDelivery(
          <String>[liveC.id],
          targetPeerId: peerB,
        );
        expect(resC3?[liveC.id]?.fullySaved, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 1);
      },
    );

    test(
      'R3-04: same-name devices B/C stay isolated by deviceId and stale late responses never overwrite newer results or pollute peers',
      () async {
        final liveSplit = _livePhoto('r3_04_live', 41);
        final p1 = _stillPhoto('r3_04_p1', 42);
        final p2 = _stillPhoto('r3_04_p2', 43);
        final h = _R3DeliveryHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[liveSplit, p1, p2],
          partnerDeviceBName: '伴侣手机',
          partnerDeviceCName: '伴侣手机',
        );
        await h.init();
        addTearDown(h.dispose);

        final labels = resolvePartnerDeviceLabels(h.store);
        expect(labels.length, 2);
        expect(labels[0].deviceId, 'dev_bob_b');
        expect(labels[0].displayLabel, '伴侣手机 (1)');
        expect(labels[1].deviceId, 'dev_bob_c');
        expect(labels[1].displayLabel, '伴侣手机 (2)');

        // Same-name B has only original, C has only motion -> never stitched across devices.
        h.peerReplies['dev_bob_b']![liveSplit.id] = <String, bool>{
          'original': true,
          'motion': false,
        };
        h.peerReplies['dev_bob_c']![liveSplit.id] = <String, bool>{
          'original': false,
          'motion': true,
        };
        final splitB = await h.bridge.refreshPhotoDelivery(
          <String>[liveSplit.id],
          targetPeerId: 'dev_bob_b',
        );
        final splitC = await h.bridge.refreshPhotoDelivery(
          <String>[liveSplit.id],
          targetPeerId: 'dev_bob_c',
        );
        expect(splitB?[liveSplit.id]?.fullySaved, isFalse);
        expect(splitC?[liveSplit.id]?.fullySaved, isFalse);
        expect(
          h.bridge.resolvePhotoDeliverySummary(liveSplit.id).unionFullySaved,
          isFalse,
        );

        // Insert a late stale request on B (which would answer 2/2) while a newer request on B finishes 1/2.
        final releaseStaleB = Completer<void>();
        final releaseLateC = Completer<void>();
        var bRequestIndex = 0;

        h.customProofHandler = ({
          required String peerId,
          required String spaceId,
          required String queryId,
          required String session,
          required List<Map<Object?, Object?>> items,
          required void Function(
            Map<String, Object?> present, {
            String? overrideSession,
          })
          sendReply,
        }) async {
          if (peerId == 'dev_bob_b') {
            final idx = ++bRequestIndex;
            if (idx == 1) {
              // Stale older request on B: delayed until after newer request finishes; answers both true!
              await releaseStaleB.future;
              final present = <String, Object?>{
                for (final item in items) ...<String, Object?>{
                  item['key'] as String: true,
                  'saved1:${item['key']}': true,
                },
              };
              sendReply(present);
              return;
            }
            // Newer request on B: resolves immediately with p1=true, p2=false (1/2).
            final present = <String, Object?>{};
            for (final item in items) {
              final key = item['key'] as String;
              final ok = item['photoId'] == p1.id;
              present[key] = ok;
              present['saved1:$key'] = ok;
            }
            sendReply(present);
            return;
          }
          // Delayed request on C that fails/returns all false later.
          await releaseLateC.future;
          final present = <String, Object?>{
            for (final item in items) ...<String, Object?>{
              item['key'] as String: false,
              'saved1:${item['key']}': false,
            },
          };
          sendReply(present);
        };

        h.nowMs += 60000;
        final staleFutureB = h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: 'dev_bob_b',
        );
        await pumpEventQueue();

        // Also start an in-flight request on C while B is being checked.
        final lateFutureC = h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: 'dev_bob_c',
        );
        await pumpEventQueue();

        // Newer request on B starts & finishes BEFORE staleFutureB returns.
        h.nowMs += 60000;
        final newerB = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: 'dev_bob_b',
        );
        expect(newerB, isNotNull);
        expect(newerB![p1.id]?.fullySaved, isTrue);
        expect(newerB[p2.id]?.fullySaved, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer('dev_bob_b')?.confirmedCount, 1);
        expect(h.bridge.lastDeliveryCheckForPeer('dev_bob_b')?.inconclusive, isFalse);

        // Now release stale B (which carries p1=true, p2=true) and late C (all false).
        releaseStaleB.complete();
        releaseLateC.complete();
        final staleResultB = await staleFutureB;
        final resultC = await lateFutureC;

        // Stale B MUST be discarded without overwriting newer B or writing p2 into history!
        expect(staleResultB, isNull);
        expect(h.bridge.lastDeliveryCheckForPeer('dev_bob_b')?.confirmedCount, 1);
        expect(h.bridge.lastDeliveryCheckForPeer('dev_bob_b')?.inconclusive, isFalse);
        expect(
          h.bridge.photoDelivery(p2.id, peerId: 'dev_bob_b')?.originalAtMs,
          isNull,
        );
        // C's result stays strictly scoped to C.
        expect(resultC, isNotNull);
        expect(h.bridge.lastDeliveryCheckForPeer('dev_bob_c')?.confirmedCount, 0);
        expect(
          h.bridge.photoDelivery(p1.id, peerId: 'dev_bob_c')?.originalAtMs,
          isNull,
        );
        expect(
          h.bridge.photoDelivery(p1.id, peerId: 'dev_bob_b')?.originalAtMs,
          isNotNull,
        );
      },
    );

    test(
      'R3-05 (logic): missing key, disconnect, session change, persistence rejection, and revocation never fabricate complete confirmations',
      () async {
        final p1 = _stillPhoto('r3_05_p1', 51);
        final p2 = _stillPhoto('r3_05_p2', 52);
        final h = _R3DeliveryHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[p1, p2],
        );
        await h.init();
        addTearDown(h.dispose);

        const peerB = 'dev_bob_b';
        // Establish baseline historical evidence for p1 only.
        h.nowMs += 60000;
        final baseTs = h.nowMs;
        h.peerReplies[peerB]![p1.id] = <String, bool>{'original': true};
        h.peerReplies[peerB]![p2.id] = <String, bool>{'original': false};
        final baseRes = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        expect(baseRes?[p1.id]?.fullySaved, isTrue);
        expect(baseRes?[p2.id]?.fullySaved, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 1);

        // 1) Missing key in reply (p2's saved1 key omitted)
        h.nowMs += 60000;
        h.customProofHandler = ({
          required String peerId,
          required String spaceId,
          required String queryId,
          required String session,
          required List<Map<Object?, Object?>> items,
          required void Function(
            Map<String, Object?> present, {
            String? overrideSession,
          })
          sendReply,
        }) {
          final present = <String, Object?>{};
          for (final item in items) {
            final key = item['key'] as String;
            present[key] = true;
            if (item['photoId'] == p1.id) {
              present['saved1:$key'] = true;
            }
          }
          sendReply(present);
        };
        expect(
          await h.bridge.refreshPhotoDelivery(
            <String>[p1.id, p2.id],
            targetPeerId: peerB,
          ),
          isNull,
        );
        expect(h.bridge.photoDelivery(p1.id, peerId: peerB)?.originalAtMs, baseTs);
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, isNull);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);

        // Re-confirm p1 so last check is confirmedCount=1, inconclusive=false before disconnect test.
        h.customProofHandler = null;
        h.nowMs += 60000;
        final tBeforeDisc = h.nowMs;
        expect(
          (await h.bridge.refreshPhotoDelivery(
            <String>[p1.id],
            targetPeerId: peerB,
          ))?[p1.id]?.fullySaved,
          isTrue,
        );
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 1);

        // 2) Disconnect mid-query -> MUST return null, not write p2, and mark inconclusive (not leave stale 1/1).
        final releaseDisc = Completer<void>();
        h.customProofHandler = ({
          required String peerId,
          required String spaceId,
          required String queryId,
          required String session,
          required List<Map<Object?, Object?>> items,
          required void Function(
            Map<String, Object?> present, {
            String? overrideSession,
          })
          sendReply,
        }) async {
          await releaseDisc.future;
          sendReply(<String, Object?>{
            for (final item in items) ...<String, Object?>{
              item['key'] as String: true,
              'saved1:${item['key']}': true,
            },
          });
        };
        h.nowMs += 60000;
        final pendingDisc = h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        await pumpEventQueue();
        h.disconnectPeer(peerB);
        releaseDisc.complete();
        expect(await pendingDisc, isNull);
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, isNull);
        expect(h.bridge.photoDelivery(p1.id, peerId: peerB)?.originalAtMs, tBeforeDisc);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);

        // 3) Reconnect with session rotation mid-query -> MUST reject old session reply & mark inconclusive.
        h.connectPeer(peerB);
        await pumpEventQueue();
        final releaseSess = Completer<void>();
        h.customProofHandler = ({
          required String peerId,
          required String spaceId,
          required String queryId,
          required String session,
          required List<Map<Object?, Object?>> items,
          required void Function(
            Map<String, Object?> present, {
            String? overrideSession,
          })
          sendReply,
        }) async {
          await releaseSess.future;
          sendReply(<String, Object?>{
            for (final item in items) ...<String, Object?>{
              item['key'] as String: true,
              'saved1:${item['key']}': true,
            },
          });
        };
        h.nowMs += 60000;
        final pendingSess = h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        await pumpEventQueue();
        h.disconnectPeer(peerB);
        h.sessionByPeer[peerB] = 'sess_b_v2';
        h.connectPeer(peerB);
        await pumpEventQueue();
        releaseSess.complete();
        expect(await pendingSess, isNull);
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, isNull);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);

        // 4) Persistence write rejection -> MUST return null, MUST NOT add p2, and MUST mark inconclusive!
        h.customProofHandler = null;
        h.nowMs += 60000;
        final tBeforePersistFail = h.nowMs;
        expect(
          (await h.bridge.refreshPhotoDelivery(
            <String>[p1.id],
            targetPeerId: peerB,
          ))?[p1.id]?.fullySaved,
          isTrue,
        );
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isFalse);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 1);

        h.persistWriteOk = false;
        h.peerReplies[peerB]![p2.id]!['original'] = true;
        h.nowMs += 60000;
        expect(
          await h.bridge.refreshPhotoDelivery(
            <String>[p1.id, p2.id],
            targetPeerId: peerB,
          ),
          isNull,
        );
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, isNull);
        expect(
          h.bridge.photoDelivery(p1.id, peerId: peerB)?.originalAtMs,
          tBeforePersistFail,
        );
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);
        h.persistWriteOk = true;

        // 4b) Persistence throwing PlatformException MUST also fail closed & stay inconclusive.
        h.persistWriteThrows = true;
        h.nowMs += 60000;
        expect(
          await h.bridge.refreshPhotoDelivery(
            <String>[p1.id, p2.id],
            targetPeerId: peerB,
          ),
          isNull,
        );
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, isNull);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);
        h.persistWriteThrows = false;

        // 4c) Session rotating DURING snapshot flush MUST discard commit & mark inconclusive.
        h.onBeforeSaveSnapshot = () {
          h.sessionByPeer[peerB] = 'sess_b_v3';
          h.onBeforeSaveSnapshot = null;
        };
        h.nowMs += 60000;
        expect(
          await h.bridge.refreshPhotoDelivery(
            <String>[p1.id, p2.id],
            targetPeerId: peerB,
          ),
          isNull,
        );
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, isNull);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);

        // 4d) Explicit query against an already-disconnected peer MUST mark inconclusive without falling back.
        h.nowMs += 60000;
        expect(
          (await h.bridge.refreshPhotoDelivery(
            <String>[p1.id],
            targetPeerId: peerB,
          ))?[p1.id]?.fullySaved,
          isTrue,
        );
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 1);
        h.disconnectPeer(peerB);
        await pumpEventQueue();
        final prevQueries = h.queriedPeers.length;
        expect(
          await h.bridge.refreshPhotoDelivery(
            <String>[p1.id, p2.id],
            targetPeerId: peerB,
          ),
          isNull,
        );
        expect(h.queriedPeers.length, prevQueries);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.inconclusive, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 0);
        h.connectPeer(peerB);
        await pumpEventQueue();

        // 5) Device revocation mid-query -> MUST return null and expose no evidence or check status.
        final releaseRevoke = Completer<void>();
        h.customProofHandler = ({
          required String peerId,
          required String spaceId,
          required String queryId,
          required String session,
          required List<Map<Object?, Object?>> items,
          required void Function(
            Map<String, Object?> present, {
            String? overrideSession,
          })
          sendReply,
        }) async {
          await releaseRevoke.future;
          sendReply(<String, Object?>{
            for (final item in items) ...<String, Object?>{
              item['key'] as String: true,
              'saved1:${item['key']}': true,
            },
          });
        };
        h.nowMs += 60000;
        final pendingRevoke = h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        await pumpEventQueue();
        h.store.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_r3_revoke_b',
            spaceId: h.store.space.spaceId,
            authorMemberId: h.partner.myMemberId,
            deviceId: 'dev_bob_c',
            hlc: HlcTimestamp(
              physicalMs: h.nowMs + 5,
              logicalCounter: 1,
              deviceId: 'dev_bob_c',
            ),
            type: SyncOpType.deviceRevoke,
            entityId: peerB,
            payload: const <String, Object?>{
              'targetDeviceId': peerB,
              'reason': 'lost_device',
            },
          ),
        );
        releaseRevoke.complete();
        expect(await pendingRevoke, isNull);
        expect(h.bridge.photoDelivery(p1.id, peerId: peerB), isNull);
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB), isNull);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB), isNull);
      },
    );

    testWidgets(
      'R3-05 (timeout): 30-second query timeout returns null, preserves history, and marks inconclusive without fabricating success',
      (tester) async {
        final p1 = _stillPhoto('r3_05_to_p1', 55);
        final p2 = _stillPhoto('r3_05_to_p2', 56);
        final h = _R3DeliveryHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[p1, p2],
        );
        await h.init(connectBothPeers: false);
        addTearDown(h.dispose);

        const peerB = 'dev_bob_b';
        h.connectPeer(peerB);
        await tester.pump();
        h.peerReplies[peerB]![p1.id] = <String, bool>{'original': true};
        h.peerReplies[peerB]![p2.id] = <String, bool>{'original': false};

        h.nowMs += 60000;
        final baseTs = h.nowMs;
        Map<String, PhotoDelivery>? first;
        var firstDone = false;
        unawaited(
          h.bridge
              .refreshPhotoDelivery(<String>[p1.id], targetPeerId: peerB)
              .then((res) {
                first = res;
                firstDone = true;
              }),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(firstDone, isTrue);
        expect(first?[p1.id]?.fullySaved, isTrue);
        expect(h.bridge.lastDeliveryCheckForPeer(peerB)?.confirmedCount, 1);

        // Drop replies completely to trigger real 30s timeout in photo_delivery.dart.
        h.customProofHandler = ({
          required String peerId,
          required String spaceId,
          required String queryId,
          required String session,
          required List<Map<Object?, Object?>> items,
          required void Function(
            Map<String, Object?> present, {
            String? overrideSession,
          })
          sendReply,
        }) {
          // Intentionally never reply.
        };

        h.nowMs += 60000;
        Map<String, PhotoDelivery>? timedOutResult =
            const <String, PhotoDelivery>{};
        var completed = false;
        unawaited(
          h.bridge
              .refreshPhotoDelivery(
                <String>[p1.id, p2.id],
                targetPeerId: peerB,
              )
              .then((res) {
                timedOutResult = res;
                completed = true;
              }),
        );
        await tester.pump(const Duration(seconds: 31));
        expect(completed, isTrue);
        expect(timedOutResult, isNull);
        expect(h.bridge.photoDelivery(p1.id, peerId: peerB)?.originalAtMs, baseTs);
        expect(h.bridge.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, isNull);
        final last = h.bridge.lastDeliveryCheckForPeer(peerB);
        expect(last, isNotNull);
        expect(last!.inconclusive, isTrue);
        expect(last.checkedCount, 2);
        expect(last.confirmedCount, 0);
        await tester.pump(const Duration(seconds: 1));
      },
    );

    test(
      'R3-07: cold restart preserves legacy savedPhotoEvidence format & history while subsequent all-false round reports 0',
      () async {
        final p1 = _stillPhoto('r3_07_p1', 71);
        final p2 = _stillPhoto('r3_07_p2', 72);
        final h = _R3DeliveryHarness(
          messenger: messenger,
          syncChannel: syncChannel,
          lanChannel: lanChannel,
          storageChannel: storageChannel,
          photos: <PhotoItem>[p1, p2],
          enableDiskPersistence: true,
        );
        await h.init();

        const peerB = 'dev_bob_b';
        h.peerReplies[peerB]![p1.id] = <String, bool>{'original': true};
        h.peerReplies[peerB]![p2.id] = <String, bool>{'original': true};

        h.nowMs += 60000;
        final savedTs = h.nowMs;
        final res1 = await h.bridge.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        expect(res1?[p1.id]?.fullySaved, isTrue);
        expect(res1?[p2.id]?.fullySaved, isTrue);
        expect(await h.store.flushChanges(), isTrue);

        // Verify persisted JSON keeps legacy `savedPhotoEvidence` schema (hex64 -> positive int ms).
        expect(h.persistedSpaceSnapshotJson, isNotNull);
        final decodedSnap = Map<String, dynamic>.from(
          jsonDecode(h.persistedSpaceSnapshotJson!) as Map,
        );
        final bridgeState = Map<String, dynamic>.from(
          decodedSnap['bridgeState'] as Map,
        );
        final rawEvidence = Map<String, dynamic>.from(
          bridgeState['savedPhotoEvidence'] as Map,
        );
        expect(rawEvidence.length, 2);
        for (final entry in rawEvidence.entries) {
          expect(LanAddressGuard.isValidBlobHash(entry.key), isTrue);
          expect(entry.value, savedTs);
        }

        // Simulate cold restart by disposing first instance and loading from persisted snapshot.
        final savedClock = h.nowMs;
        h.dispose();

        final library2 = AlbumLibraryStore(useDetailedStorage: false);
        final interactions2 = MemoryInteractionStore(useDetailedStorage: false);
        await library2.load();
        await interactions2.load();
        final store2 = CoupleSpaceStore(
          nowMsProvider: () => h.nowMs,
          enableDiskPersistence: true,
        );
        await store2.load();
        final lan2 = LanRealtimeTransport(
          channel: lanChannel,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        h.store = store2;
        h.lan = lan2;
        await store2.connectTransport(
          lan2,
          configOverride: SyncTransportConfig(
            spaceId: store2.space.spaceId,
            memberId: store2.myMemberId,
            deviceId: store2.myDeviceId,
          ),
        );
        final bridge2 = CoupleLibraryBridge(
          libraryStore: library2,
          interactionStore: interactions2,
          coupleSpaceStore: store2,
        );
        addTearDown(() {
          bridge2.dispose();
          library2.dispose();
          interactions2.dispose();
          store2.dispose();
        });

        // After restart and BEFORE any active check: historical evidence is readable, session check is null.
        expect(bridge2.photoDelivery(p1.id, peerId: peerB)?.originalAtMs, savedTs);
        expect(bridge2.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, savedTs);
        expect(bridge2.photoDelivery(p1.id, peerId: peerB)?.fullySaved, isTrue);
        expect(bridge2.photoDelivery(p2.id, peerId: peerB)?.fullySaved, isTrue);
        expect(bridge2.lastDeliveryCheckForPeer(peerB), isNull);

        // Reconnect peerB and run an all-false round after restart.
        lan2.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': peerB,
        });
        await pumpEventQueue();

        h.nowMs = savedClock + 120000;
        h.peerReplies[peerB]![p1.id]!['original'] = false;
        h.peerReplies[peerB]![p2.id]!['original'] = false;
        final resAfterRestart = await bridge2.refreshPhotoDelivery(
          <String>[p1.id, p2.id],
          targetPeerId: peerB,
        );
        expect(resAfterRestart, isNotNull);
        expect(resAfterRestart![p1.id]?.fullySaved, isFalse);
        expect(resAfterRestart[p2.id]?.fullySaved, isFalse);
        final lastAfterRestart = bridge2.lastDeliveryCheckForPeer(peerB);
        expect(lastAfterRestart, isNotNull);
        expect(lastAfterRestart!.inconclusive, isFalse);
        expect(lastAfterRestart.checkedCount, 2);
        expect(lastAfterRestart.confirmedCount, 0);
        // Historical timestamps MUST still be preserved after all-false round.
        expect(bridge2.photoDelivery(p1.id, peerId: peerB)?.originalAtMs, savedTs);
        expect(bridge2.photoDelivery(p2.id, peerId: peerB)?.originalAtMs, savedTs);
      },
    );
  });
}
