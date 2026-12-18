import 'dart:async';
import 'dart:io';
import 'dart:convert';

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

Future<
  ({
    CoupleSpaceStore local,
    CoupleSpaceStore peer,
    AlbumLibraryStore library,
    RitualsStore rituals,
    String albumId,
  })
>
_setupPairedEnv({
  required String track,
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

  {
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
  }
  await Future<void>.delayed(const Duration(milliseconds: 50));
  expect(local.isPaired, isTrue);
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
          mediaType: 'motion_photo',
          motionVideoPath: track,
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
    for (final store in [local, peer]) {
      store.mergeEngine.applyOp(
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
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'R4 same still with conflicting or unknown motion retains its track',
    () {
      final selected = 'a' * 64;
      for (final digest in ['b' * 64, '']) {
        expect(
          MediaReferenceGuard.conflictingMotion(
            selected,
            isMotion: true,
            digest: digest,
          ),
          isTrue,
        );
      }
      expect(
        MediaReferenceGuard.conflictingMotion(
          selected,
          isMotion: true,
          digest: selected,
        ),
        isFalse,
      );
    },
  );
  test(
    'R4 acquireConfirmed synchronizes barrier before returning lease',
    () async {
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
      final leaseFuture = MediaReferenceGuard.acquireConfirmed().then((
        release,
      ) {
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
    },
  );

  test('R4 rejected lease releases all reader counts', () async {
    Future<void> reject() async => throw StateError('not acknowledged');
    MediaReferenceGuard.registerTrimBarrier(reject);
    addTearDown(() => MediaReferenceGuard.unregisterTrimBarrier(reject));
    await expectLater(MediaReferenceGuard.acquireConfirmed(), throwsStateError);
    expect(MediaReferenceGuard.activeReaders.value, 0);
  });

  test('R4 paired proof, disk damage, authenticated frames, replay, re-fetch and pin barrier', () async {
    final dir = Directory.systemTemp.createTempSync('r4_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final original = File('${dir.path}/original.bin');
    final track = File('${dir.path}/live.motion.mp4');
    final originalBytes = Uint8List.fromList(List.generate(96, (i) => i));
    final videoBytes = Uint8List.fromList(originalBytes.reversed.toList());
    original.writeAsBytesSync(originalBytes);
    track.writeAsBytesSync(videoBytes);
    final hash = SyncCryptoHelper.sha256BytesHex(originalBytes);
    final video = SyncCryptoHelper.sha256BytesHex(videoBytes);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const storage = MethodChannel('couple_photo_prototype/storage');
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method.startsWith('read') ? null : true,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    final env = await _setupPairedEnv(
      track: track.path,
      photos: [(id: 'p_a', sha: hash, motionHash: video)],
    );
    const left = MethodChannel('proof/left'),
        right = MethodChannel('proof/right');
    final a = LanRealtimeTransport(
      channel: left,
      listenNativeEventChannel: true,
      eventStreamOverride: const Stream.empty(),
      autoConnectDiscoveredPeers: false,
    );
    final b = LanRealtimeTransport(
      channel: right,
      listenNativeEventChannel: true,
      eventStreamOverride: const Stream.empty(),
      autoConnectDiscoveredPeers: false,
    );
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    final wire = <Uint8List>[];
    final trim = Completer<Map>();
    final finishTrim = Completer<List<String>>();
    final ack = Completer<int>();
    final material = SyncCryptoHelper.randomHex(64);
    var session = 'session_one';
    var damage = false;
    var canCommit = false;
    var cachedMotion = false;
    var legacy = false;
    var drop = false;
    var invalidations = 0;
    var deny = true;
    var resolutions = 0;
    Uint8List seal(Uint8List bytes, String id) => SyncCryptoHelper.sealBlob(
      plaintext: bytes,
      spaceKeyMaterial: material,
      blobHash: id,
    );
    Uint8List open(Uint8List bytes, String id) => SyncCryptoHelper.openBlob(
      sealedBytes: bytes,
      spaceKeyMaterial: material,
      blobHash: id,
    );
    void deliver(LanRealtimeTransport to, String sender, Uint8List bytes) =>
        to.handleNativeEvent({
          'type': 'lan_frame',
          'peerId': sender,
          'payloadBytes': bytes,
        });
    Future<Object?> invoke(MethodCall call, bool fromA) async {
      final args = call.arguments as Map? ?? {};
      switch (call.method) {
        case 'saveCoupleSpaceSnapshot':
          return {'ok': canCommit};
        case 'getLocalLanAddress':
        case 'startLanDiscoveryAndServer':
          return {
            'host': '192.168.43.10',
            'port': 48813,
            'ok': true,
            'serverRunning': true,
          };
        case 'listDiscoveredPeers':
          return {
            'running': true,
            'connectedPeers': [fromA ? 'phone_b' : 'phone_a'],
          };
        case 'partnerProofSession':
          return session;
        // Emulate only the native cipher boundary. Kotlin tests exercise the actual AES-GCM implementation.
        case 'encryptEnvelope':
          var payload = args['opsJson'] as String;
          if (legacy && !fromA) {
            payload = payload.replaceAll('saved1:', '');
          }
          final bytes = seal(utf8.encode(payload), args['envelopeId']);
          return {
            'keyVersion': 1,
            'nonceB64': base64Encode(bytes.sublist(0, 12)),
            'authTagB64': base64Encode(bytes.sublist(bytes.length - 32)),
            'ciphertextB64': base64Encode(bytes.sublist(12, bytes.length - 32)),
            'aadB64': base64Encode(utf8.encode('r4_space')),
          };
        case 'decryptEnvelope':
          final e = args['envelope'] as Map;
          try {
            return utf8.decode(
              open(
                Uint8List.fromList([
                  for (final field in [
                    'nonceB64',
                    'ciphertextB64',
                    'authTagB64',
                  ])
                    ...base64Decode(e[field]),
                ]),
                e['envelopeId'],
              ),
            );
          } catch (_) {
            return null;
          }
        case 'sendLanFrame':
          final bytes = args['payloadBytes'] as Uint8List;
          if ((args['frameKind'] as String).startsWith('blob_has_')) {
            wire.add(bytes);
            if (drop) return {'ok': true};
            if (damage && !fromA) {
              final raw = jsonDecode(utf8.decode(bytes));
              raw['sealed']['authTagB64'] = base64Encode(Uint8List(32));
              deliver(a, 'phone_b', utf8.encode(jsonEncode(raw)));
              return {'ok': true};
            }
          }
          scheduleMicrotask(
            () => deliver(fromA ? b : a, fromA ? 'phone_a' : 'phone_b', bytes),
          );
          return {'ok': true, 'bytesSent': bytes.length};
        case 'resolveSyncBlobPath':
          resolutions++;
          return {'exists': true, 'path': original.path};
        case 'encryptLocalMotion':
          return {
            'bytes': seal(track.readAsBytesSync(), args['motionBlobHash']),
          };
        case 'describeLocalMotion':
          return {
            'hash': SyncCryptoHelper.sha256BytesHex(track.readAsBytesSync()),
          };
        case 'readSyncBlob':
          return {'bytes': original.readAsBytesSync()};
        case 'encryptChunk':
          return {'chunk': seal(args['plainBytes'], args['blobHash'])};
        case 'snapshotPartnerMotion':
          if (!cachedMotion) return null;
          return {'digest': video, 'length': 96, 'modified': 1234};
        case 'trimPartnerCache':
          trim.complete(args);
          return finishTrim.future;
        case 'invalidatePartnerTrim':
          invalidations++;
          if (deny) throw PlatformException(code: "rejected");
          return ack.future;
        case 'pinMigrationOriginals':
          return true;
        default:
          throw MissingPluginException();
      }
    }

    for (final channel in [left, right, CoupleSpaceStore.defaultSyncChannel]) {
      messenger.setMockMethodCallHandler(
        channel,
        (call) => invoke(call, channel == left),
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    await env.local.connectTransport(a);
    await env.peer.connectTransport(b);
    a.handleNativeEvent({'type': 'lan_peer_connected', 'peerId': 'phone_b'});
    b.handleNativeEvent({'type': 'lan_peer_connected', 'peerId': 'phone_a'});
    final bridge = CoupleLibraryBridge(
      libraryStore: env.library,
      coupleSpaceStore: env.local,
      ritualsStore: env.rituals,
    );
    final other = CoupleLibraryBridge(
      libraryStore: env.library,
      coupleSpaceStore: env.peer,
    );
    addTearDown(bridge.dispose);
    addTearDown(other.dispose);
    expect(b.onCheckLocalRecoverableBlobs, isNotNull);
    final items = [
      (key: 'orig:$hash', blobHash: hash, tier: SyncBlobTier.original),
      (key: 'motion:$hash', blobHash: video, tier: SyncBlobTier.motion),
    ];
    Future<Map<String, bool>?> query([int ms = 3000]) =>
        a.queryPeerRecoverableBlobs(
          peerId: 'phone_b',
          items: items,
          timeout: Duration(milliseconds: ms),
        );
    expect(
      await a.queryPeerRecoverableBlobs(peerId: 'rogue', items: items),
      isNull,
    );
    expect(await query(), {'orig:$hash': true, 'motion:$hash': true});
    expect(wire.length, 2);
    for (final frame in wire) {
      final text = utf8.decode(frame);
      for (final forbidden in [
        'r4_space',
        'queryId',
        'present',
        hash,
        video,
        'aadB64',
        session,
      ]) {
        expect(text, isNot(contains(forbidden)));
      }
    }
    final first = wire.first, reply = wire.last;
    final before = resolutions;
    deliver(b, 'phone_a', first);
    deliver(
      b,
      'phone_a',
      utf8.encode(
        jsonEncode({
          'frameKind': 'blob_has_query',
          'spaceId': 'r4_space',
          'queryId': 'fake',
          'items': [],
        }),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(resolutions, before);
    expect(wire.length, 2);
    session = 'session_two';
    deliver(b, 'phone_a', first);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(resolutions, before);
    damage = true;
    expect(await query(300), isNull);
    damage = false;
    drop = true;
    final pending = query(150);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    deliver(a, 'phone_b', reply);
    expect(await pending, isNull);
    drop = false;
    final rejected = await bridge.refreshPhotoDelivery(['p_a']);
    expect(rejected?['p_a']?.fullySaved, isFalse);
    canCommit = true;
    legacy = true;
    expect(await bridge.refreshPhotoDelivery(['p_a']), isNull);
    legacy = false;
    track.writeAsBytesSync([1]);
    final partial = await bridge.refreshPhotoDelivery(['p_a']);
    expect(partial?['p_a']?.originalAtMs, isNotNull);
    expect(partial?['p_a']?.fullySaved, isFalse);
    track.writeAsBytesSync(videoBytes);
    cachedMotion = true;
    final delivered = await bridge.refreshPhotoDelivery(['p_a', 'p_a']);
    expect(delivered?.length, 1);
    expect(delivered?['p_a']?.fullySaved, isTrue);
    expect(bridge.photoDelivery('p_a', peerId: 'rogue'), isNull);
    original.deleteSync();
    expect(await query(), {'orig:$hash': false, 'motion:$hash': true});
    original.writeAsBytesSync([1]);
    track.writeAsBytesSync([1]);
    expect(await query(), {'orig:$hash': false, 'motion:$hash': false});
    original.writeAsBytesSync(videoBytes);
    track.writeAsBytesSync(originalBytes);
    expect(await query(), {'orig:$hash': false, 'motion:$hash': false});
    original.writeAsBytesSync(originalBytes);
    expect(await query(), {'orig:$hash': true, 'motion:$hash': false});
    final pulled = await a.downloadBlob(
      blobHash: hash,
      tier: SyncBlobTier.original,
    );
    expect(pulled.ok, isTrue, reason: pulled.errorCode);
    final restored = File('${dir.path}/restored.bin')
      ..writeAsBytesSync(open(pulled.encryptedBytes!, hash));
    expect(SyncCryptoHelper.sha256BytesHex(restored.readAsBytesSync()), hash);
    track.writeAsBytesSync(videoBytes);
    final pulledMotion = await a.downloadBlob(
      blobHash: video,
      tier: SyncBlobTier.motion,
    );
    expect(pulledMotion.ok, isTrue, reason: pulledMotion.errorCode);
    final restoredMotion = File('${dir.path}/restored.motion.mp4')
      ..writeAsBytesSync(open(pulledMotion.encryptedBytes!, video));
    expect(
      SyncCryptoHelper.sha256BytesHex(restoredMotion.readAsBytesSync()),
      video,
    );
    expect(bridge.canPin(env.albumId), isTrue);
    expect(env.local.hasLiveConnectedPeer, isTrue);
    expect(
      env.local.space.partner!.devices.map((d) => d.deviceId),
      contains('phone_b'),
    );
    await bridge.setCachePolicy(env.albumId, budget: 1);
    expect(bridge.budgetGiB, 1);
    final args = await trim.future.timeout(const Duration(seconds: 10));
    expect(args['recoverableOriginals'], [hash]);
    expect(args['motionVersions'][hash]['digest'], video);
    await expectLater(
      MediaReferenceGuard.acquireConfirmed(),
      throwsA(isA<PlatformException>()),
    );
    await bridge.setCachePolicy(env.albumId, resident: true);
    expect(bridge.isResident(env.albumId), isFalse);
    expect(MediaReferenceGuard.activeReaders.value, 0);
    deny = false;
    final star = bridge.setCachePolicy(env.albumId, resident: true);
    final reader = MediaReferenceGuard.acquireConfirmed();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(bridge.isResident(env.albumId), isFalse);
    expect(invalidations, greaterThan(0));
    ack.complete(3);
    await star;
    expect(bridge.isResident(env.albumId), isTrue);
    (await reader)();
    finishTrim.complete([]);
    await bridge.pinMigrationOriginals([hash]);
    await bridge.pinMigrationOriginals([]);
  });
}
