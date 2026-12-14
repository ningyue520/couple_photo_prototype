import 'dart:async';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _ProofLanTransport extends LanRealtimeTransport {
  _ProofLanTransport({
    required Set<String> peers,
    this.onQuery,
  }) : peers = Set<String>.of(peers);

  Set<String> peers;
  Future<Map<String, bool>?> Function(
    String peerId,
    List<({String key, String blobHash, SyncBlobTier tier})> items,
  )?
  onQuery;

  int queryCount = 0;

  @override
  Set<String> get connectedPeerIds => Set<String>.unmodifiable(peers);

  @override
  bool get hasConnectedPeer => peers.isNotEmpty;

  @override
  Future<bool> connect(SyncTransportConfig config) async => true;

  @override
  Future<void> disconnect() async {}

  @override
  Future<Map<String, bool>?> queryPeerRecoverableBlobs({
    required String peerId,
    required List<({String key, String blobHash, SyncBlobTier tier})> items,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    queryCount++;
    final fn = onQuery;
    if (fn == null) return null;
    return fn(peerId, items);
  }
}

Future<
  ({
    CoupleSpaceStore local,
    CoupleSpaceStore peer,
    AlbumLibraryStore library,
    RitualsStore rituals,
    String albumId,
  })
>
_setupPairedEnv(
  WidgetTester tester, {
  required List<({String id, String sha, String motionHash})> photos,
}) async {
  final local = CoupleSpaceStore(
    initialDeviceId: 'phone_a',
    initialMemberId: 'member_a',
  );
  final peer = CoupleSpaceStore(
    initialDeviceId: 'phone_b',
    initialMemberId: 'member_b',
  );
  final library = AlbumLibraryStore(useDetailedStorage: false);
  final rituals = RitualsStore();
  addTearDown(local.dispose);
  addTearDown(peer.dispose);
  addTearDown(library.dispose);
  addTearDown(rituals.dispose);

  await tester.runAsync(() async {
    final invite = await local.createWaxPairingInvite(
      customSpaceId: 'r4_space',
    );
    await peer.acceptWaxPairingInvite(invite, myDisplayName: 'Partner');
    local.completePairingWithPartner(
      partnerMemberId: peer.myMemberId,
      partnerDisplayName: 'Partner',
      partnerDeviceId: peer.myDeviceId,
      partnerPublicKeyB64: peer.myPublicKeyB64,
    );
  });
  await library.load();
  await rituals.load();

  final album = library.createAlbum(
    title: 'Shared R4',
    emitSyncEvent: false,
    initialPhotos: [
      for (final p in photos)
        PhotoItem(
          id: p.id,
          assetPath: 'sync://blob/${p.sha}',
          sha256: p.sha,
          timeLabel: '12:00',
          dateLabel: '2026',
          caption: p.id,
          aspectHint: 'portrait',
          location: '',
        ),
    ],
  );
  var seq = 0;
  void apply(SyncOpType type, String entityId, Map<String, Object?> payload) {
    local.mergeEngine.applyOp(
      SyncOp(
        opId: 'r4_op_${++seq}',
        spaceId: local.space.spaceId,
        authorMemberId: peer.myMemberId,
        deviceId: peer.myDeviceId,
        hlc: HlcTimestamp(
          physicalMs: 1760000000000 + seq,
          logicalCounter: 0,
          deviceId: peer.myDeviceId,
        ),
        type: type,
        entityId: entityId,
        payload: {'albumId': album.albumId, ...payload},
      ),
    );
  }

  apply(SyncOpType.albumMetaUpdate, album.albumId, {'title': 'Shared R4'});
  for (final p in photos) {
    apply(SyncOpType.photoUpsert, p.id, {
      'photoId': p.id,
      'sha256': p.sha,
      if (p.motionHash.isNotEmpty) 'isMotionPhoto': true,
      if (p.motionHash.isNotEmpty) 'motionBlobHash': p.motionHash,
    });
  }
  return (
    local: local,
    peer: peer,
    library: library,
    rituals: rituals,
    albumId: album.albumId,
  );
}

void main() {
  test('R4 acquireConfirmed synchronizes barrier before returning lease', () async {
    final barrierCompleter = Completer<void>();
    var barrierCalled = 0;
    Future<void> barrier() {
      barrierCalled++;
      return barrierCompleter.future;
    }

    MediaReferenceGuard.registerTrimBarrier(barrier);
    addTearDown(() => MediaReferenceGuard.unregisterTrimBarrier(barrier));

    expect(MediaReferenceGuard.activeReaders.value, 0);
    var confirmed = false;
    final leaseFuture = MediaReferenceGuard.acquireConfirmed().then((release) {
      confirmed = true;
      return release;
    });

    // Synchronous acquire increments activeReaders immediately while waiting on barrier.
    expect(MediaReferenceGuard.activeReaders.value, 1);
    expect(barrierCalled, 1);
    expect(confirmed, isFalse);

    barrierCompleter.complete();
    final release = await leaseFuture;
    expect(confirmed, isTrue);
    expect(MediaReferenceGuard.activeReaders.value, 1);

    release();
    release(); // Idempotent release
    expect(MediaReferenceGuard.activeReaders.value, 0);
  });

  testWidgets(
    'R4 remote missing original/motion are judged independently and unknown peers are blocked',
    (tester) async {
      const storage = MethodChannel('couple_photo_prototype/storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        storage,
        (call) async =>
            (call.method == 'read' || call.method == 'readDetailed')
                ? null
                : true,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));

      final hashA = 'a' * 64;
      final motionA = '1' * 64;
      final hashB = 'b' * 64;
      final motionB = '2' * 64;
      final hashC = 'c' * 64;
      final motionC = '3' * 64;

      final env = await _setupPairedEnv(
        tester,
        photos: [
          (id: 'p_a', sha: hashA, motionHash: motionA),
          (id: 'p_b', sha: hashB, motionHash: motionB),
          (id: 'p_c', sha: hashC, motionHash: motionC),
        ],
      );

      final trimCalls = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(CoupleSpaceStore.defaultSyncChannel, (
        call,
      ) async {
        if (call.method == 'trimPartnerCache') {
          trimCalls.add((call.arguments as Map).cast<Object?, Object?>());
          return <String>[];
        }
        if (call.method == 'invalidatePartnerTrim') return 1;
        throw MissingPluginException();
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          CoupleSpaceStore.defaultSyncChannel,
          null,
        ),
      );

      // 1) Unknown peer connected -> must NOT trim.
      final lan = _ProofLanTransport(
        peers: {'rogue_device'},
        onQuery: (peerId, items) async => {
          for (final item in items) item.key: true,
        },
      );
      await env.local.connectTransport(lan);
      final bridge = CoupleLibraryBridge(
        libraryStore: env.library,
        coupleSpaceStore: env.local,
        ritualsStore: env.rituals,
      );
      addTearDown(bridge.dispose);

      bridge.setCachePolicy(env.albumId, resident: false, budget: 1);
      await tester.pump(const Duration(seconds: 4));
      expect(lan.queryCount, 0);
      expect(trimCalls, isEmpty);

      // 2) Bound partner connected, partial remote availability:
      //    A: original present, motion missing
      //    B: original missing, motion present
      //    C: both missing
      String? queriedPeerId;
      lan.peers = {'phone_b'};
      lan.onQuery = (peerId, items) async {
        queriedPeerId = peerId;
        return {
          'orig:$hashA': true,
          'motion:$hashA': false,
          'orig:$hashB': false,
          'motion:$hashB': true,
          'orig:$hashC': false,
          'motion:$hashC': false,
        };
      };
      bridge.setCachePolicy(env.albumId, resident: false, budget: 1);
      await tester.pump(const Duration(seconds: 4));
      expect(queriedPeerId, 'phone_b');
      expect(lan.queryCount, 1);
      expect(trimCalls.length, 1);
      expect(trimCalls.single['peerId'], 'phone_b');
      expect(trimCalls.single['recoverableOriginals'], [hashA]);
      expect(trimCalls.single['recoverableMotions'], [hashB]);

      // 3) Query returns null (offline/timeout/error) -> must NOT trim.
      trimCalls.clear();
      lan.onQuery = (peerId, items) async => null;
      bridge.setCachePolicy(env.albumId, resident: false, budget: 3);
      await tester.pump(const Duration(seconds: 4));
      expect(trimCalls, isEmpty);

      bridge.dispose();
      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets(
    'R4 mid-trim star, viewer acquireConfirmed, and migration pin all abort trimming',
    (tester) async {
      const storage = MethodChannel('couple_photo_prototype/storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        storage,
        (call) async =>
            (call.method == 'read' || call.method == 'readDetailed')
                ? null
                : true,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));

      final hashA = 'd' * 64;
      final env = await _setupPairedEnv(
        tester,
        photos: [(id: 'p_d', sha: hashA, motionHash: '')],
      );

      final trimCalls = <String>[];
      var invalidateCalls = 0;
      var pinCalls = 0;
      messenger.setMockMethodCallHandler(CoupleSpaceStore.defaultSyncChannel, (
        call,
      ) async {
        if (call.method == 'trimPartnerCache') {
          trimCalls.add('trim');
          return <String>[];
        }
        if (call.method == 'invalidatePartnerTrim') {
          invalidateCalls++;
          return invalidateCalls;
        }
        if (call.method == 'pinMigrationOriginals') {
          pinCalls++;
          return true;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          CoupleSpaceStore.defaultSyncChannel,
          null,
        ),
      );

      Completer<Map<String, bool>?>? pendingProof;
      final lan = _ProofLanTransport(
        peers: {'phone_b'},
        onQuery: (peerId, items) {
          pendingProof = Completer<Map<String, bool>?>();
          return pendingProof!.future;
        },
      );
      await env.local.connectTransport(lan);
      final bridge = CoupleLibraryBridge(
        libraryStore: env.library,
        coupleSpaceStore: env.local,
        ritualsStore: env.rituals,
      );
      addTearDown(bridge.dispose);

      // (a) Mid-trim star
      bridge.setCachePolicy(env.albumId, resident: false, budget: 1);
      await tester.pump(const Duration(seconds: 4));
      expect(pendingProof, isNotNull);
      bridge.setCachePolicy(env.albumId, resident: true, budget: 1);
      pendingProof!.complete({'orig:$hashA': true});
      await tester.pump();
      expect(trimCalls, isEmpty);

      // (b) Mid-trim open viewer (acquireConfirmed)
      pendingProof = null;
      bridge.setCachePolicy(env.albumId, resident: false, budget: 1);
      await tester.pump(const Duration(seconds: 4));
      expect(pendingProof, isNotNull);
      final beforeInvalidate = invalidateCalls;
      final releaseViewer = await MediaReferenceGuard.acquireConfirmed();
      expect(invalidateCalls, greaterThan(beforeInvalidate));
      pendingProof!.complete({'orig:$hashA': true});
      await tester.pump();
      expect(trimCalls, isEmpty);
      releaseViewer();

      // (c) Mid-trim start migration (pinMigrationOriginals)
      pendingProof = null;
      await tester.pump(const Duration(seconds: 4));
      expect(pendingProof, isNotNull);
      final beforePinInvalidate = invalidateCalls;
      await bridge.pinMigrationOriginals([hashA]);
      expect(invalidateCalls, greaterThan(beforePinInvalidate));
      expect(pinCalls, 1);
      pendingProof!.complete({'orig:$hashA': true});
      await tester.pump();
      expect(trimCalls, isEmpty);

      await bridge.pinMigrationOriginals(const []);
      bridge.dispose();
      await tester.pump(const Duration(seconds: 4));
    },
  );
}
