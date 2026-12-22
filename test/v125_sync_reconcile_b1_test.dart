import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/mock_sync_transport.dart';

class _PairedLanHarness {
  _PairedLanHarness({
    required this.a,
    required this.b,
    required this.lanA,
    required this.lanB,
    required this.sentSyncHellosFromA,
    required this.sentEnvelopesFromB,
    required this.sealedOps,
    required this.savedSnapshotA,
    required this.nowMs,
  });

  final CoupleSpaceStore a;
  final CoupleSpaceStore b;
  final LanRealtimeTransport lanA;
  final LanRealtimeTransport lanB;
  final List<Map<String, dynamic>> sentSyncHellosFromA;
  final List<SyncEnvelopeV1> sentEnvelopesFromB;
  final List<String> sealedOps;
  Map<String, dynamic>? savedSnapshotA;
  int nowMs;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const lanChannelA = MethodChannel('test/v125_b1_lan_a');
  const lanChannelB = MethodChannel('test/v125_b1_lan_b');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<_PairedLanHarness> createHarness({
    required bool Function() isSaveAllowed,
    required void Function(Map<String, dynamic>) onSnapshotSaved,
    Completer<void>? blockDecryptEntered,
    Completer<void>? blockDecryptRelease,
    bool autoForwardBToA = false,
  }) async {
    final sentHellosA = <Map<String, dynamic>>[];
    final sentEnvelopesB = <SyncEnvelopeV1>[];
    final sealedOps = <String>[];
    var now = DateTime(2026, 12, 20, 18, 0).millisecondsSinceEpoch;
    late LanRealtimeTransport lanA;
    late LanRealtimeTransport lanB;
    late CoupleSpaceStore a;
    late CoupleSpaceStore b;

    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'encryptEnvelope') {
        sealedOps.add(call.arguments['opsJson'] as String);
      }
      if (call.method == 'saveCoupleSpaceSnapshot' && isSaveAllowed()) {
        final rawJson = call.arguments['json'] as String;
        onSnapshotSaved(
          Map<String, dynamic>.from(jsonDecode(rawJson) as Map),
        );
        return <String, Object?>{'ok': true};
      }
      if (call.method == 'loadSpaceMasterKey') {
        return <String, Object?>{'hasKey': true};
      }
      if (call.method == 'decryptEnvelope') {
        if (blockDecryptEntered != null && !blockDecryptEntered.isCompleted) {
          blockDecryptEntered.complete();
        }
        if (blockDecryptRelease != null && !blockDecryptRelease.isCompleted) {
          await blockDecryptRelease.future;
        }
      }
      throw MissingPluginException();
    });

    messenger.setMockMethodCallHandler(lanChannelA, (call) async {
      if (call.method == 'startLanDiscoveryAndServer') {
        return <String, Object?>{'ok': true, 'host': '192.168.1.30', 'port': 48720};
      }
      if (call.method == 'sendLanFrame') {
        final kind = call.arguments['frameKind'] as String;
        final payloadBytes = call.arguments['payloadBytes'] as Uint8List;
        final decoded = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(payloadBytes)) as Map,
        );
        if (kind == 'sync_hello') {
          sentHellosA.add(decoded);
        }
        return <String, Object?>{'ok': true, 'bytesSent': payloadBytes.length};
      }
      return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
    });

    messenger.setMockMethodCallHandler(lanChannelB, (call) async {
      if (call.method == 'startLanDiscoveryAndServer') {
        return <String, Object?>{'ok': true, 'host': '192.168.1.31', 'port': 48721};
      }
      if (call.method == 'sendLanFrame') {
        final kind = call.arguments['frameKind'] as String;
        final payloadBytes = call.arguments['payloadBytes'] as Uint8List;
        final decoded = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(payloadBytes)) as Map,
        );
        if (kind == 'envelopes' && decoded['envelopes'] is List) {
          for (final rawEnv in decoded['envelopes'] as List) {
            final env = SyncEnvelopeV1.fromJson(
              Map<String, dynamic>.from(rawEnv as Map),
            );
            sentEnvelopesB.add(env);
            if (autoForwardBToA) {
              lanA.handleNativeEvent(<String, Object?>{
                'type': 'lan_envelope',
                'envelope': env.toJson(),
              });
            }
          }
        }
        return <String, Object?>{'ok': true, 'bytesSent': payloadBytes.length};
      }
      return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
    });

    addTearDown(() {
      if (blockDecryptRelease != null && !blockDecryptRelease.isCompleted) {
        blockDecryptRelease.complete();
      }
      messenger.setMockMethodCallHandler(syncChannel, null);
      messenger.setMockMethodCallHandler(lanChannelA, null);
      messenger.setMockMethodCallHandler(lanChannelB, null);
    });

    a = CoupleSpaceStore(
      initialMemberId: 'alice',
      initialDeviceId: 'dev_alice',
      enableDiskPersistence: false,
      nowMsProvider: () => now,
    );
    b = CoupleSpaceStore(
      initialMemberId: 'bob',
      initialDeviceId: 'dev_bob',
      enableDiskPersistence: false,
      nowMsProvider: () => now,
    );
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    await a.load();
    await b.load();

    final invite = await a.createWaxPairingInvite(customSpaceId: 'space_b1');
    await b.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
    a.completePairingWithPartner(
      partnerMemberId: b.myMemberId,
      partnerDisplayName: 'Bob',
      partnerDeviceId: b.myDeviceId,
      partnerPublicKeyB64: b.myPublicKeyB64,
    );

    lanA = LanRealtimeTransport(
      channel: lanChannelA,
      nowMsProvider: () => now,
      listenNativeEventChannel: false,
      autoConnectDiscoveredPeers: false,
    );
    lanB = LanRealtimeTransport(
      channel: lanChannelB,
      nowMsProvider: () => now,
      listenNativeEventChannel: false,
      autoConnectDiscoveredPeers: false,
    );

    await a.connectTransport(
      lanA,
      configOverride: SyncTransportConfig(
        spaceId: a.space.spaceId,
        memberId: a.myMemberId,
        deviceId: a.myDeviceId,
      ),
    );
    await b.connectTransport(
      lanB,
      configOverride: SyncTransportConfig(
        spaceId: b.space.spaceId,
        memberId: b.myMemberId,
        deviceId: b.myDeviceId,
      ),
    );

    lanA.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': b.myDeviceId,
    });
    lanB.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': a.myDeviceId,
    });
    await pumpEventQueue();
    sentHellosA.clear();
    sentEnvelopesB.clear();

    final harness = _PairedLanHarness(
      a: a,
      b: b,
      lanA: lanA,
      lanB: lanB,
      sentSyncHellosFromA: sentHellosA,
      sentEnvelopesFromB: sentEnvelopesB,
      sealedOps: sealedOps,
      savedSnapshotA: null,
      nowMs: now,
    );
    return harness;
  }

  Future<SyncEnvelopeV1> sealOpFromB(
    CoupleSpaceStore b,
    SyncOp op,
  ) async {
    final hub = MockSyncRelayHub();
    final oldTransport = b.activeTransport;
    final tmpTransport = MockDualDeviceTransport(
      hub: hub,
      deviceId: b.myDeviceId,
    );
    final cfg = SyncTransportConfig(
      spaceId: b.space.spaceId,
      memberId: b.myMemberId,
      deviceId: b.myDeviceId,
    );
    await b.connectTransport(tmpTransport, configOverride: cfg);
    await b.submitCustomOp(op);
    await b.syncNow();
    final env = hub.observedEnvelopes.last;
    if (oldTransport != null) {
      await b.connectTransport(oldTransport, configOverride: cfg);
    }
    return env;
  }

  group('V12.5 Stage B1 - LAN Reconciliation Contract & S4', () {
    test(
      'B1-1: new-identity filtered checkpoint clears gap only after all chunks arrive in same session and snapshot persists',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var saveAllowed = false;
        Map<String, dynamic>? savedSnapshot;
        final h = await createHarness(
          isSaveAllowed: () => saveAllowed,
          onSnapshotSaved: (snap) => savedSnapshot = snap,
          blockDecryptEntered: entered,
          blockDecryptRelease: release,
        );

        // Prepare shared album + 2 photos on B with 402 aliases split across 2 entities so filtered checkpoint produces >= 2 chunks.
        final now = h.nowMs;
        await h.b.submitCustomOp(
          SyncOp(
            opId: 'op_album_b1',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now,
              logicalCounter: 1,
              deviceId: h.b.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'shared_b1',
            payload: const <String, Object?>{
              'title': 'Trip B1',
              'layer': 'shared',
            },
          ),
        );
        final fillerEnv = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_filler_b1',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 1,
              logicalCounter: 1,
              deviceId: h.b.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_filler_b1',
            payload: <String, Object?>{
              'albumId': 'shared_b1',
              'sha256': 'a' * 64,
              'layer': 'shared',
            },
          ),
        );
        final targetEnv = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_target_b1',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 2,
              logicalCounter: 1,
              deviceId: h.b.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_target_b1',
            payload: <String, Object?>{
              'albumId': 'shared_b1',
              'sha256': 'b' * 64,
              'layer': 'shared',
            },
          ),
        );
        final bSnap = h.b.mergeEngine.exportSnapshot();
        h.b.mergeEngine.importSnapshot(<String, dynamic>{
          ...bSnap,
          'photoIdAliases': <String, String>{
            for (var i = 0; i < 402; i++)
              'alias_b1_$i': i.isEven ? 'photo_target_b1' : 'photo_filler_b1',
          },
        });
        // Re-mark peer connected on B after temporary MockDualDeviceTransport swap.
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': h.a.myDeviceId,
        });
        await pumpEventQueue();
        h.sentSyncHellosFromA.clear();
        h.sentEnvelopesFromB.clear();

        // Trigger 512 queue overflow + 256 buffer eviction of targetEnv on A.
        void injectA(SyncEnvelopeV1 env) => h.lanA.handleNativeEvent(<String, Object?>{
          'type': 'lan_envelope',
          'envelope': env.toJson(),
        });
        injectA(fillerEnv);
        await entered.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < 512; i++) {
          injectA(fillerEnv);
        }
        injectA(targetEnv);
        for (var i = 0; i < LanRealtimeTransport.maxInboundBufferEnvelopes; i++) {
          injectA(fillerEnv);
        }
        await pumpEventQueue();
        release.complete();
        await pumpEventQueue(times: 30);

        // A must have recorded the gap and emitted a sync_hello carrying reconcileId.
        expect(h.lanA.hasInboundGap, isTrue);
        expect(h.sentSyncHellosFromA, isNotEmpty);
        final firstHello = h.sentSyncHellosFromA.last;
        expect(firstHello['reconcileId'], isA<String>());
        expect((firstHello['reconcileId'] as String).isNotEmpty, isTrue);

        // Deliver A's sync_hello to B so B generates multi-chunk new-identity filtered checkpoints.
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': h.a.myDeviceId,
          'payloadBytes': Uint8List.fromList(utf8.encode(jsonEncode(firstHello))),
        });
        await pumpEventQueue(times: 200);
        expect(h.sentEnvelopesFromB.length, greaterThanOrEqualTo(2));

        // 1) Deliver only chunk 0 -> partial round must NOT clear gap.
        injectA(h.sentEnvelopesFromB.first);
        await pumpEventQueue(times: 20);
        final partialSync = await h.a.syncNow();
        expect(partialSync.hasPendingRemoteWork, isTrue);
        expect(h.lanA.hasInboundGap, isTrue);

        // 2) Simulate mid-round disconnect & reconnect: remaining stale chunks from old session must NOT clear gap.
        h.lanA.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_disconnected',
          'peerId': h.b.myDeviceId,
        });
        h.lanA.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': h.b.myDeviceId,
        });
        await pumpEventQueue(times: 20);
        for (final env in h.sentEnvelopesFromB.skip(1)) {
          injectA(env);
        }
        await pumpEventQueue(times: 20);
        expect((await h.a.syncNow()).hasPendingRemoteWork, isTrue);
        expect(h.lanA.hasInboundGap, isTrue);

        // 3) Start a fresh reconcile round after reconnect, deliver ALL chunks, fail save -> must stay pending.
        h.sentEnvelopesFromB.clear();
        final round2Hello = h.sentSyncHellosFromA.lastWhere(
          (hello) => hello['reconcileId'] is String && hello['reconcileId'] != firstHello['reconcileId'],
          orElse: () => <String, dynamic>{},
        );
        expect(round2Hello['reconcileId'], isA<String>());
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': h.a.myDeviceId,
          'payloadBytes': Uint8List.fromList(utf8.encode(jsonEncode(round2Hello))),
        });
        await pumpEventQueue(times: 200);
        expect(h.sentEnvelopesFromB.length, greaterThanOrEqualTo(2));

        saveAllowed = false;
        for (final env in h.sentEnvelopesFromB) {
          injectA(env);
        }
        await pumpEventQueue(times: 200);
        expect(h.a.mergeEngine.photos.containsKey('photo_target_b1'), isTrue);
        final unsavedSync = await h.a.syncNow();
        expect(unsavedSync.hasPendingRemoteWork, isTrue);
        expect(h.lanA.hasInboundGap, isTrue);

        // 4) Allow snapshot persistence -> gap clears cleanly and new-identity checkpoint completes reconciliation!
        saveAllowed = true;
        final recovered = await h.a.syncNow();
        expect(recovered.completedWithoutErrors, isTrue);
        expect(h.lanA.hasInboundGap, isFalse);
        expect(h.a.hasPendingLanReconcile, isFalse);
        expect(savedSnapshot, isNotNull);
      },
    );

    test(
      'B1-1b: partial checkpoint chunks never clear gap even when snapshot save succeeds',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var saveAllowed = false;
        final h = await createHarness(
          isSaveAllowed: () => saveAllowed,
          onSnapshotSaved: (_) {},
          blockDecryptEntered: entered,
          blockDecryptRelease: release,
        );

        final now = h.nowMs;
        await h.b.submitCustomOp(
          SyncOp(
            opId: 'op_album_b1b',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now,
              logicalCounter: 1,
              deviceId: h.b.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'shared_b1b',
            payload: const <String, Object?>{
              'title': 'Trip B1b',
              'layer': 'shared',
            },
          ),
        );
        final fillerEnv = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_filler_b1b',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 1,
              logicalCounter: 1,
              deviceId: h.b.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_filler_b1b',
            payload: <String, Object?>{
              'albumId': 'shared_b1b',
              'sha256': '3' * 64,
              'layer': 'shared',
            },
          ),
        );
        final targetEnv = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_target_b1b',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 2,
              logicalCounter: 1,
              deviceId: h.b.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_target_b1b',
            payload: <String, Object?>{
              'albumId': 'shared_b1b',
              'sha256': '4' * 64,
              'layer': 'shared',
            },
          ),
        );
        final bSnap = h.b.mergeEngine.exportSnapshot();
        h.b.mergeEngine.importSnapshot(<String, dynamic>{
          ...bSnap,
          'photoIdAliases': <String, String>{
            for (var i = 0; i < 402; i++)
              'alias_b1b_$i':
                  i.isEven ? 'photo_target_b1b' : 'photo_filler_b1b',
          },
        });
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_peer_connected',
          'peerId': h.a.myDeviceId,
        });
        await pumpEventQueue();
        h.sentSyncHellosFromA.clear();
        h.sentEnvelopesFromB.clear();

        void injectA(SyncEnvelopeV1 env) =>
            h.lanA.handleNativeEvent(<String, Object?>{
              'type': 'lan_envelope',
              'envelope': env.toJson(),
            });
        injectA(fillerEnv);
        await entered.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < 512; i++) {
          injectA(fillerEnv);
        }
        injectA(targetEnv);
        for (var i = 0; i < LanRealtimeTransport.maxInboundBufferEnvelopes; i++) {
          injectA(fillerEnv);
        }
        await pumpEventQueue();
        release.complete();
        await pumpEventQueue(times: 30);

        final hello = h.sentSyncHellosFromA.last;
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': h.a.myDeviceId,
          'payloadBytes': Uint8List.fromList(utf8.encode(jsonEncode(hello))),
        });
        await pumpEventQueue(times: 200);
        expect(h.sentEnvelopesFromB.length, greaterThanOrEqualTo(2));

        // Deliver only chunk 0, then allow snapshot save to succeed -> gap must STILL remain!
        injectA(h.sentEnvelopesFromB.first);
        await pumpEventQueue(times: 30);
        saveAllowed = true;
        expect(await h.a.flushChanges(), isTrue);
        final partial = await h.a.syncNow();
        expect(partial.hasPendingRemoteWork, isTrue);
        expect(h.lanA.hasInboundGap, isTrue);
        expect(h.a.hasPendingLanReconcile, isTrue);
      },
    );

    test(
      'B1-2: legacy checkpoint keeps gap; equal digest reconciliation restores field clocks',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var saveAllowed = true;
        final h = await createHarness(
          isSaveAllowed: () => saveAllowed,
          onSnapshotSaved: (_) {},
          blockDecryptEntered: entered,
          blockDecryptRelease: release,
        );

        final now = h.nowMs;
        final fillerEnv = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_legacy_filler',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now, logicalCounter: 1, deviceId: h.b.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_legacy_filler',
            payload: <String, Object?>{'albumId': 'shared', 'sha256': 'c' * 64, 'layer': 'shared'},
          ),
        );
        final targetEnv = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_legacy_target',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 1, logicalCounter: 1, deviceId: h.b.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_legacy_target',
            payload: <String, Object?>{'albumId': 'shared', 'sha256': 'd' * 64, 'layer': 'shared'},
          ),
        );
        h.lanB.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': h.a.myDeviceId});
        await pumpEventQueue();
        h.sentSyncHellosFromA.clear();
        h.sentEnvelopesFromB.clear();

        // Trigger gap on A.
        void injectA(SyncEnvelopeV1 env) => h.lanA.handleNativeEvent(<String, Object?>{
          'type': 'lan_envelope',
          'envelope': env.toJson(),
        });
        injectA(fillerEnv);
        await entered.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < 512; i++) {
          injectA(fillerEnv);
        }
        injectA(targetEnv);
        for (var i = 0; i < LanRealtimeTransport.maxInboundBufferEnvelopes; i++) {
          injectA(fillerEnv);
        }
        await pumpEventQueue();
        release.complete();
        await pumpEventQueue(times: 30);
        expect(h.lanA.hasInboundGap, isTrue);

        // Simulate a legacy peer replying to a sync_hello WITHOUT reconcileId -> produces checkpoint WITHOUT reconcileAckId.
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': h.a.myDeviceId,
          'payloadBytes': Uint8List.fromList(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'protocolVersion': 1,
                'frameKind': 'sync_hello',
                'spaceId': h.b.space.spaceId,
                'senderDeviceId': h.a.myDeviceId,
                'knownOpIds': const <String>[],
                'supportsFilteredCheckpoint': true,
              }),
            ),
          ),
        });
        await pumpEventQueue(times: 30);
        expect(h.sentEnvelopesFromB, isNotEmpty);
        for (final env in h.sentEnvelopesFromB) {
          injectA(env);
        }
        await pumpEventQueue(times: 30);
        // Data merged, but gap MUST NOT falsely clear without reconcileAckId!
        expect(h.a.mergeEngine.photos.containsKey('photo_legacy_target'), isTrue);
        expect((await h.a.syncNow()).hasPendingRemoteWork, isTrue);
        expect(h.lanA.hasInboundGap, isTrue);

        // Equal visible data can conceal a newer field clock that must replay.
        h.a.mergeEngine.importSnapshot(h.b.mergeEngine.exportSnapshot());
        h.b.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_same_visible_newer_clock',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 100,
              logicalCounter: 1,
              deviceId: h.b.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_legacy_target',
            payload: <String, Object?>{
              'albumId': 'shared',
              'sha256': 'd' * 64,
              'layer': 'shared',
            },
          ),
        );
        expect(
          h.a.mergeEngine.computeDeterministicDigest(),
          h.b.mergeEngine.computeDeterministicDigest(),
        );
        final expectedClocks =
            h.b.mergeEngine.exportSnapshot()['photoFieldClocks'];
        expect(
          h.a.mergeEngine.exportSnapshot()['photoFieldClocks'],
          isNot(expectedClocks),
        );

        // A matching visible digest must still return the filtered snapshot.
        h.sentEnvelopesFromB.clear();
        h.sealedOps.clear();
        final digest = h.b.mergeEngine.computeDeterministicDigest();
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': h.a.myDeviceId,
          'payloadBytes': Uint8List.fromList(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'protocolVersion': 1,
                'frameKind': 'sync_hello',
                'spaceId': h.b.space.spaceId,
                'senderDeviceId': h.a.myDeviceId,
                'knownOpIds': const <String>[],
                'stateDigest': digest,
                'supportsFilteredCheckpoint': true,
                'reconcileId': 'rec_equal_digest_proof_1',
              }),
            ),
          ),
        });
        await pumpEventQueue(times: 30);
        expect(h.sentEnvelopesFromB, hasLength(1));
        final operations = jsonDecode(h.sealedOps.last) as List;
        final payload = (operations.single as Map)['payload'] as Map;
        final checkpoint = Map<String, Object?>.from(
          payload['filteredCheckpointV1'] as Map,
        );
        h.a.mergeEngine.mergeFilteredSnapshot(
          checkpoint,
          senderMemberId: h.b.myMemberId,
          myMemberId: h.a.myMemberId,
          allowedMemberIds: {h.a.myMemberId, h.b.myMemberId},
        );
        expect(
          h.a.mergeEngine.exportSnapshot()['photoFieldClocks'],
          expectedClocks,
        );
      },
    );

    test(
      'B1-3: pending reconcile gap survives transport disposal and cold restart, and clears on peer revocation',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var saveAllowed = true;
        Map<String, dynamic>? persistedSnap;
        final h = await createHarness(
          isSaveAllowed: () => saveAllowed,
          onSnapshotSaved: (snap) => persistedSnap = snap,
          blockDecryptEntered: entered,
          blockDecryptRelease: release,
        );

        final now = h.nowMs;
        final fillerEnv = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_persist_filler',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now, logicalCounter: 1, deviceId: h.b.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_persist_filler',
            payload: <String, Object?>{'albumId': 'shared', 'sha256': 'e' * 64, 'layer': 'shared'},
          ),
        );
        final targetEnv = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_persist_target',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 1, logicalCounter: 1, deviceId: h.b.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_persist_target',
            payload: <String, Object?>{'albumId': 'shared', 'sha256': 'f' * 64, 'layer': 'shared'},
          ),
        );

        void injectA(SyncEnvelopeV1 env) => h.lanA.handleNativeEvent(<String, Object?>{
          'type': 'lan_envelope',
          'envelope': env.toJson(),
        });
        injectA(fillerEnv);
        await entered.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < 512; i++) {
          injectA(fillerEnv);
        }
        injectA(targetEnv);
        for (var i = 0; i < LanRealtimeTransport.maxInboundBufferEnvelopes; i++) {
          injectA(fillerEnv);
        }
        await pumpEventQueue();
        release.complete();
        await pumpEventQueue(times: 30);

        expect(h.a.hasPendingLanReconcile, isTrue);
        expect(h.a.space.syncStatus, isNot(CoupleSyncStatus.lanRealtime));
        expect(await h.a.flushChanges(), isTrue);
        expect(persistedSnap, isNotNull);

        // Cold restart: load persisted snapshot into a brand-new CoupleSpaceStore + new LanRealtimeTransport.
        final restartedA = CoupleSpaceStore(
          initialMemberId: 'alice',
          initialDeviceId: 'dev_alice',
          enableDiskPersistence: false,
        );
        addTearDown(restartedA.dispose);
        restartedA.importPersistenceSnapshot(persistedSnap!);
        expect(restartedA.hasPendingLanReconcile, isTrue);

        final restartedLanA = LanRealtimeTransport(
          channel: lanChannelA,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        await restartedA.connectTransport(
          restartedLanA,
          configOverride: SyncTransportConfig(
            spaceId: restartedA.space.spaceId,
            memberId: restartedA.myMemberId,
            deviceId: restartedA.myDeviceId,
          ),
        );
        expect(restartedLanA.hasInboundGap, isTrue);
        expect((await restartedA.syncNow()).hasPendingRemoteWork, isTrue);

        // Revoking the sole pending peer prunes it from pending gaps so convergence never deadlocks.
        restartedA.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_revoke_bob_dev',
            spaceId: restartedA.space.spaceId,
            authorMemberId: restartedA.myMemberId,
            deviceId: restartedA.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 50,
              logicalCounter: 1,
              deviceId: restartedA.myDeviceId,
            ),
            type: SyncOpType.deviceRevoke,
            entityId: h.b.myDeviceId,
            payload: <String, Object?>{
              'targetDeviceId': h.b.myDeviceId,
              'reason': 'lost_device',
            },
          ),
        );
        final afterRevoke = await restartedA.syncNow();
        expect(afterRevoke.hasPendingRemoteWork, isFalse);
        expect(restartedLanA.hasInboundGap, isFalse);
        expect(restartedA.hasPendingLanReconcile, isFalse);
      },
    );

    test(
      'B1-4: S4 stress — >256 distinct business envelopes exhaust tracking, >32MiB guard records gap, checkpoint clears exhaustion without duplicate activities',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var saveAllowed = true;
        final h = await createHarness(
          isSaveAllowed: () => saveAllowed,
          onSnapshotSaved: (_) {},
          blockDecryptEntered: entered,
          blockDecryptRelease: release,
        );

        final now = h.nowMs;
        // Generate 260 distinct business envelopes (> 256 tracking cap) covering photos & diaries.
        final hub = MockSyncRelayHub();
        final tmpB = MockDualDeviceTransport(hub: hub, deviceId: h.b.myDeviceId);
        final cfgB = SyncTransportConfig(
          spaceId: h.b.space.spaceId,
          memberId: h.b.myMemberId,
          deviceId: h.b.myDeviceId,
        );
        await h.b.connectTransport(tmpB, configOverride: cfgB);
        await h.b.submitCustomOp(
          SyncOp(
            opId: 'op_s4_album',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now, logicalCounter: 0, deviceId: h.b.myDeviceId),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'shared_s4',
            payload: const <String, Object?>{'title': 'S4 Stress', 'layer': 'shared'},
          ),
        );
        for (var i = 0; i < 260; i++) {
          await h.b.submitCustomOp(
            SyncOp(
              opId: 'op_s4_distinct_$i',
              spaceId: h.b.space.spaceId,
              authorMemberId: h.b.myMemberId,
              deviceId: h.b.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 1 + i,
                logicalCounter: i,
                deviceId: h.b.myDeviceId,
              ),
              type: SyncOpType.photoUpsert,
              entityId: 'photo_s4_$i',
              payload: <String, Object?>{
                'albumId': 'shared_s4',
                'sha256': i.toRadixString(16).padLeft(64, '0'),
                'layer': 'shared',
              },
            ),
          );
          await h.b.syncNow();
        }
        final distinctEnvelopes = List<SyncEnvelopeV1>.from(hub.observedEnvelopes);
        await h.b.connectTransport(h.lanB, configOverride: cfgB);
        h.lanB.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': h.a.myDeviceId});
        await pumpEventQueue();
        h.sentSyncHellosFromA.clear();
        h.sentEnvelopesFromB.clear();

        void injectA(SyncEnvelopeV1 env) => h.lanA.handleNativeEvent(<String, Object?>{
          'type': 'lan_envelope',
          'envelope': env.toJson(),
        });
        // Block queue at depth 512 with filler, then reject 260 distinct envelopes -> exhausts 256 tracking cap!
        injectA(distinctEnvelopes.first);
        await entered.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < 512; i++) {
          injectA(distinctEnvelopes.first);
        }
        for (final env in distinctEnvelopes) {
          injectA(env);
        }
        await pumpEventQueue();
        release.complete();
        await pumpEventQueue(times: 50);

        expect(h.lanA.hasInboundGap, isTrue);
        expect(h.a.hasPendingLanReconcile, isTrue);
        expect(h.sentSyncHellosFromA, isNotEmpty);

        // Complete reconciliation via B's filtered checkpoint.
        final hello = h.sentSyncHellosFromA.last;
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': h.a.myDeviceId,
          'payloadBytes': Uint8List.fromList(utf8.encode(jsonEncode(hello))),
        });
        await pumpEventQueue(times: 60);
        expect(h.sentEnvelopesFromB, isNotEmpty);
        for (final env in h.sentEnvelopesFromB) {
          injectA(env);
        }
        await pumpEventQueue(times: 60);

        final recovered = await h.a.syncNow();
        expect(recovered.completedWithoutErrors, isTrue);
        expect(h.lanA.hasInboundGap, isFalse);
        expect(h.a.hasPendingLanReconcile, isFalse);
        expect(h.a.mergeEngine.photos.containsKey('photo_s4_259'), isTrue);

        // Verify activity deduplication across replay of an already-recorded opId.
        final activityCountBefore = h.a.aggregatedActivities.length;
        injectA(distinctEnvelopes.first);
        await pumpEventQueue(times: 20);
        expect(h.a.aggregatedActivities.length, activityCountBefore);

        // Verify >32 MiB single envelope guard records an inbound gap instead of silently dropping.
        final oversizedEnvelope = SyncEnvelopeV1.fromJson(<String, dynamic>{
          ...distinctEnvelopes.first.toJson(),
          'envelopeId': 'env_oversized_32m',
          'ciphertextB64': 'A' * (33 * 1024 * 1024),
        });
        injectA(oversizedEnvelope);
        expect(h.lanA.hasInboundGap, isTrue);
      },
    );

    test(
      'B1-5: a new rejection arriving mid-reconcile invalidates the in-flight round until a newer round completes',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var saveAllowed = true;
        final h = await createHarness(
          isSaveAllowed: () => saveAllowed,
          onSnapshotSaved: (_) {},
          blockDecryptEntered: entered,
          blockDecryptRelease: release,
        );

        final now = h.nowMs;
        final env1 = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_mid_1',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now, logicalCounter: 1, deviceId: h.b.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_mid_1',
            payload: <String, Object?>{'albumId': 'shared', 'sha256': '1' * 64, 'layer': 'shared'},
          ),
        );
        final env2 = await sealOpFromB(
          h.b,
          SyncOp(
            opId: 'op_mid_2',
            spaceId: h.b.space.spaceId,
            authorMemberId: h.b.myMemberId,
            deviceId: h.b.myDeviceId,
            hlc: HlcTimestamp(physicalMs: now + 1, logicalCounter: 1, deviceId: h.b.myDeviceId),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_mid_2',
            payload: <String, Object?>{'albumId': 'shared', 'sha256': '2' * 64, 'layer': 'shared'},
          ),
        );
        h.lanB.handleNativeEvent(<String, Object?>{'type': 'lan_peer_connected', 'peerId': h.a.myDeviceId});
        await pumpEventQueue();
        h.sentSyncHellosFromA.clear();
        h.sentEnvelopesFromB.clear();

        void injectA(SyncEnvelopeV1 env) => h.lanA.handleNativeEvent(<String, Object?>{
          'type': 'lan_envelope',
          'envelope': env.toJson(),
        });
        injectA(env1);
        await entered.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < 512; i++) {
          injectA(env1);
        }
        injectA(env2);
        for (var i = 0; i < LanRealtimeTransport.maxInboundBufferEnvelopes; i++) {
          injectA(env1);
        }
        await pumpEventQueue();
        release.complete();
        await pumpEventQueue(times: 30);

        final round1Hello = h.sentSyncHellosFromA.last;
        h.lanB.handleNativeEvent(<String, Object?>{
          'type': 'lan_frame',
          'peerId': h.a.myDeviceId,
          'payloadBytes': Uint8List.fromList(utf8.encode(jsonEncode(round1Hello))),
        });
        await pumpEventQueue(times: 30);
        final round1Chunks = List<SyncEnvelopeV1>.from(h.sentEnvelopesFromB);
        expect(round1Chunks, isNotEmpty);

        // Inject a fresh rejection BEFORE delivering round1Chunks.
        h.lanA.recordInboundRejection(env2);
        for (final env in round1Chunks) {
          injectA(env);
        }
        await pumpEventQueue(times: 30);

        // Stale round1 chunks MUST NOT clear the gap caused by the newer rejection!
        expect((await h.a.syncNow()).hasPendingRemoteWork, isTrue);
        expect(h.lanA.hasInboundGap, isTrue);
      },
    );
  });
}
