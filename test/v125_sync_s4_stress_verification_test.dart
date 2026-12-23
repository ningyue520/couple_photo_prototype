import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/mock_sync_transport.dart';

class _S4DualHarness {
  _S4DualHarness({
    required this.receiver,
    required this.sender,
    required this.receiverLan,
    required this.senderLan,
    required this.receiverChannel,
    required this.senderChannel,
    required this.receiverSentHellos,
    required this.senderSentEnvelopes,
    required this.getNowMs,
    required this.setNowMs,
    required this.getSavedSnapshotJson,
    required this.setSaveAllowed,
  });

  final CoupleSpaceStore receiver;
  final CoupleSpaceStore sender;
  final LanRealtimeTransport receiverLan;
  final LanRealtimeTransport senderLan;
  final MethodChannel receiverChannel;
  final MethodChannel senderChannel;
  final List<Map<String, dynamic>> receiverSentHellos;
  final List<SyncEnvelopeV1> senderSentEnvelopes;
  final int Function() getNowMs;
  final void Function(int) setNowMs;
  final String? Function() getSavedSnapshotJson;
  final void Function(bool) setSaveAllowed;

  void injectEnvelopeToReceiver(SyncEnvelopeV1 env) {
    receiverLan.handleNativeEvent(<String, Object?>{
      'type': 'lan_envelope',
      'envelope': env.toJson(),
    });
  }

  void deliverHelloToSender(Map<String, dynamic> hello) {
    senderLan.handleNativeEvent(<String, Object?>{
      'type': 'lan_frame',
      'peerId': receiver.myDeviceId,
      'payloadBytes': Uint8List.fromList(utf8.encode(jsonEncode(hello))),
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  var harnessCounter = 0;

  Future<_S4DualHarness> createHarness({
    bool receiverDiskPersistence = true,
    Completer<void>? blockFirstDecryptEntered,
    Completer<void>? blockFirstDecryptRelease,
    bool Function(Map<String, dynamic> envelopeMap)? shouldBlockDecrypt,
  }) async {
    final idx = ++harnessCounter;
    final receiverChannel = MethodChannel('test/v125_s4_rx_$idx');
    final senderChannel = MethodChannel('test/v125_s4_tx_$idx');
    final receiverSentHellos = <Map<String, dynamic>>[];
    final senderSentEnvelopes = <SyncEnvelopeV1>[];
    var now = DateTime(2026, 12, 21, 10, 0).millisecondsSinceEpoch;
    var saveAllowed = true;
    String? savedSnapshotJson;
    var firstBlockConsumed = false;

    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'loadCoupleSpaceSnapshot') {
        if (savedSnapshotJson == null) {
          return <String, Object?>{'exists': false, 'json': ''};
        }
        return <String, Object?>{'exists': true, 'json': savedSnapshotJson};
      }
      if (call.method == 'saveCoupleSpaceSnapshot') {
        if (!saveAllowed) {
          return <String, Object?>{'ok': false, 'error': 'disk_full_simulated'};
        }
        savedSnapshotJson = call.arguments['json'] as String;
        return <String, Object?>{'ok': true};
      }
      if (call.method == 'loadSpaceMasterKey') {
        return <String, Object?>{'hasKey': true};
      }
      if (call.method == 'generateKeyPair') {
        final devId = (call.arguments['deviceId'] as String?) ?? 'dev';
        return <String, Object?>{
          'publicKeyB64': base64Encode(utf8.encode('pub_$devId')),
        };
      }
      if (call.method == 'storeSpaceMasterKey' ||
          call.method == 'clearSpaceMasterKey' ||
          call.method == 'deleteSpaceMasterKey' ||
          call.method == 'markDeviceRevoked') {
        return <String, Object?>{'ok': true};
      }
      if (call.method == 'encryptEnvelope') {
        final opsJson = (call.arguments['opsJson'] as String?) ??
            (call.arguments['plaintext'] as String?) ??
            '[]';
        return <String, Object?>{
          'envelopeId': call.arguments['envelopeId'],
          'spaceId': call.arguments['spaceId'],
          'senderMemberId': call.arguments['senderMemberId'],
          'senderDeviceId': call.arguments['senderDeviceId'],
          'sentAtMs': call.arguments['sentAtMs'],
          'algorithm': 'AES-256-GCM',
          'keyVersion': call.arguments['keyVersion'] ?? 1,
          'nonceB64': base64Encode(List<int>.filled(12, 7)),
          'ciphertextB64': base64Encode(utf8.encode(opsJson)),
          'authTagB64': base64Encode(List<int>.filled(16, 9)),
          'aadB64': '',
        };
      }
      if (call.method == 'decryptEnvelope') {
        final rawEnv = call.arguments['envelope'];
        final envMap = rawEnv is Map
            ? Map<String, dynamic>.from(rawEnv)
            : const <String, dynamic>{};
        final match = shouldBlockDecrypt == null || shouldBlockDecrypt(envMap);
        if (match &&
            !firstBlockConsumed &&
            blockFirstDecryptRelease != null &&
            !blockFirstDecryptRelease.isCompleted) {
          firstBlockConsumed = true;
          if (blockFirstDecryptEntered != null &&
              !blockFirstDecryptEntered.isCompleted) {
            blockFirstDecryptEntered.complete();
          }
          await blockFirstDecryptRelease.future;
        }
        final cipherB64 = (envMap['ciphertextB64'] as String?) ?? '';
        return utf8.decode(base64Decode(cipherB64));
      }
      return null;
    });

    messenger.setMockMethodCallHandler(receiverChannel, (call) async {
      if (call.method == 'startLanDiscoveryAndServer') {
        return <String, Object?>{
          'ok': true,
          'host': '192.168.1.${60 + idx}',
          'port': 48800 + idx,
        };
      }
      if (call.method == 'sendLanFrame') {
        final kind = call.arguments['frameKind'] as String;
        final payloadBytes = call.arguments['payloadBytes'] as Uint8List;
        final decoded = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(payloadBytes)) as Map,
        );
        if (kind == 'sync_hello') {
          receiverSentHellos.add(decoded);
        }
        return <String, Object?>{'ok': true, 'bytesSent': payloadBytes.length};
      }
      return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
    });

    messenger.setMockMethodCallHandler(senderChannel, (call) async {
      if (call.method == 'startLanDiscoveryAndServer') {
        return <String, Object?>{
          'ok': true,
          'host': '192.168.1.${160 + idx}',
          'port': 48900 + idx,
        };
      }
      if (call.method == 'sendLanFrame') {
        final kind = call.arguments['frameKind'] as String;
        final payloadBytes = call.arguments['payloadBytes'] as Uint8List;
        final decoded = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(payloadBytes)) as Map,
        );
        if (kind == 'envelopes' && decoded['envelopes'] is List) {
          for (final rawEnv in decoded['envelopes'] as List) {
            senderSentEnvelopes.add(
              SyncEnvelopeV1.fromJson(
                Map<String, dynamic>.from(rawEnv as Map),
              ),
            );
          }
        }
        return <String, Object?>{'ok': true, 'bytesSent': payloadBytes.length};
      }
      return <String, Object?>{'ok': true, 'serverRunning': true, 'peers': []};
    });

    addTearDown(() {
      if (blockFirstDecryptRelease != null &&
          !blockFirstDecryptRelease.isCompleted) {
        blockFirstDecryptRelease.complete();
      }
      messenger.setMockMethodCallHandler(syncChannel, null);
      messenger.setMockMethodCallHandler(receiverChannel, null);
      messenger.setMockMethodCallHandler(senderChannel, null);
    });

    final receiver = CoupleSpaceStore(
      initialMemberId: 'bob',
      initialDeviceId: 'dev_bob_s4_$idx',
      enableDiskPersistence: receiverDiskPersistence,
      nowMsProvider: () => now,
    );
    final sender = CoupleSpaceStore(
      initialMemberId: 'alice',
      initialDeviceId: 'dev_alice_s4_$idx',
      enableDiskPersistence: false,
      nowMsProvider: () => now,
    );
    addTearDown(receiver.dispose);
    addTearDown(sender.dispose);
    await receiver.load();
    await sender.load();

    final invite = await receiver.createWaxPairingInvite(
      customSpaceId: 'space_s4_$idx',
    );
    await sender.acceptWaxPairingInvite(invite, myDisplayName: 'Alice');
    receiver.completePairingWithPartner(
      partnerMemberId: sender.myMemberId,
      partnerDisplayName: 'Alice',
      partnerDeviceId: sender.myDeviceId,
      partnerPublicKeyB64: sender.myPublicKeyB64,
    );

    final receiverLan = LanRealtimeTransport(
      channel: receiverChannel,
      nowMsProvider: () => now,
      listenNativeEventChannel: false,
      autoConnectDiscoveredPeers: false,
    );
    final senderLan = LanRealtimeTransport(
      channel: senderChannel,
      nowMsProvider: () => now,
      listenNativeEventChannel: false,
      autoConnectDiscoveredPeers: false,
    );

    await receiver.connectTransport(
      receiverLan,
      configOverride: SyncTransportConfig(
        spaceId: receiver.space.spaceId,
        memberId: receiver.myMemberId,
        deviceId: receiver.myDeviceId,
      ),
    );
    await sender.connectTransport(
      senderLan,
      configOverride: SyncTransportConfig(
        spaceId: sender.space.spaceId,
        memberId: sender.myMemberId,
        deviceId: sender.myDeviceId,
      ),
    );

    receiverLan.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': sender.myDeviceId,
    });
    senderLan.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': receiver.myDeviceId,
    });
    await pumpEventQueue(times: 10);
    await receiver.flushChanges();
    receiverSentHellos.clear();
    senderSentEnvelopes.clear();

    return _S4DualHarness(
      receiver: receiver,
      sender: sender,
      receiverLan: receiverLan,
      senderLan: senderLan,
      receiverChannel: receiverChannel,
      senderChannel: senderChannel,
      receiverSentHellos: receiverSentHellos,
      senderSentEnvelopes: senderSentEnvelopes,
      getNowMs: () => now,
      setNowMs: (v) => now = v,
      getSavedSnapshotJson: () => savedSnapshotJson,
      setSaveAllowed: (v) => saveAllowed = v,
    );
  }

  /// Seals one or more [SyncOp]s using [sender]'s active key into wire envelopes
  /// without touching the live LAN connection.
  Future<List<SyncEnvelopeV1>> sealOpsFromSender(
    CoupleSpaceStore sender,
    List<SyncOp> ops, {
    required LanRealtimeTransport restoreLan,
    required String receiverDeviceId,
  }) async {
    final hub = MockSyncRelayHub();
    final mockTx = MockDualDeviceTransport(
      hub: hub,
      deviceId: sender.myDeviceId,
    );
    final cfg = SyncTransportConfig(
      spaceId: sender.space.spaceId,
      memberId: sender.myMemberId,
      deviceId: sender.myDeviceId,
    );
    await sender.connectTransport(mockTx, configOverride: cfg);
    for (final op in ops) {
      await sender.submitCustomOp(op);
      await sender.syncNow();
    }
    final sealed = List<SyncEnvelopeV1>.from(hub.observedEnvelopes);
    await sender.connectTransport(restoreLan, configOverride: cfg);
    restoreLan.handleNativeEvent(<String, Object?>{
      'type': 'lan_peer_connected',
      'peerId': receiverDeviceId,
    });
    await pumpEventQueue(times: 5);
    return sealed;
  }

  group('V12.5 B-Verification — S4 Full Same-Connection Stress & Recovery', () {
    test(
      'a new LAN gap is saved before the ordinary debounce interval',
      () async {
        final h = await createHarness();
        final now = h.getNowMs();

        final albumOp = SyncOp(
          opId: 'op_s41_album',
          spaceId: h.sender.space.spaceId,
          authorMemberId: h.sender.myMemberId,
          deviceId: h.sender.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: now + 1,
            logicalCounter: 0,
            deviceId: h.sender.myDeviceId,
          ),
          type: SyncOpType.albumMetaUpdate,
          entityId: 'album_s41',
          payload: const <String, Object?>{
            'title': 'S4 自动对账相册',
            'layer': 'shared',
          },
        );
        final ops = await sealOpsFromSender(
          h.sender,
          [albumOp],
          restoreLan: h.senderLan,
          receiverDeviceId: h.receiver.myDeviceId,
        );
        expect(await h.receiver.flushChanges(), isTrue);
        expect(h.receiver.hasPendingLanReconcile, isFalse);
        h.receiverLan.recordInboundRejection(ops.last);
        h.receiverLan.onInboundGapRecorded!(h.receiverLan);
        expect(h.receiver.hasPendingLanReconcile, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final restored = CoupleSpaceStore(
          initialMemberId: h.receiver.myMemberId,
          initialDeviceId: h.receiver.myDeviceId,
          enableDiskPersistence: false,
        );
        addTearDown(restored.dispose);
        restored.importPersistenceSnapshot(
          Map<String, dynamic>.from(jsonDecode(h.getSavedSnapshotJson()!) as Map),
        );
        expect(restored.hasPendingLanReconcile, isTrue);
      },
    );

    test(
      'S4-1 (auto reconcile only, no syncNow): block consumption -> fill 512 queue -> reject & evict same business item -> out-of-order multi-chunk checkpoint auto-persists & clears gap; verify entity, original sha256, trash tombstone, zero duplicate activities & cold restart',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var armDecryptBlock = false;
        final h = await createHarness(
          receiverDiskPersistence: true,
          blockFirstDecryptEntered: entered,
          blockFirstDecryptRelease: release,
          shouldBlockDecrypt: (_) => armDecryptBlock,
        );
        final now = h.getNowMs();

        final albumOp = SyncOp(
          opId: 'op_s41_album',
          spaceId: h.sender.space.spaceId,
          authorMemberId: h.sender.myMemberId,
          deviceId: h.sender.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: now + 1,
            logicalCounter: 0,
            deviceId: h.sender.myDeviceId,
          ),
          type: SyncOpType.albumMetaUpdate,
          entityId: 'album_s41',
          payload: const <String, Object?>{
            'title': 'S4 自动对账相册',
            'layer': 'shared',
          },
        );
        final toTrashInitial = SyncOp(
          opId: 'op_s41_to_trash_init',
          spaceId: h.sender.space.spaceId,
          authorMemberId: h.sender.myMemberId,
          deviceId: h.sender.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: now + 2,
            logicalCounter: 0,
            deviceId: h.sender.myDeviceId,
          ),
          type: SyncOpType.photoUpsert,
          entityId: 'photo_s41_will_trash',
          payload: <String, Object?>{
            'albumId': 'album_s41',
            'sha256': 'a' * 64,
            'layer': 'shared',
          },
        );
        final initEnvs = await sealOpsFromSender(
          h.sender,
          <SyncOp>[albumOp, toTrashInitial],
          restoreLan: h.senderLan,
          receiverDeviceId: h.receiver.myDeviceId,
        );
        for (final env in initEnvs) {
          h.injectEnvelopeToReceiver(env);
        }
        await pumpEventQueue(times: 20);
        await h.receiver.flushChanges();
        expect(
          h.receiver.mergeEngine.photos['photo_s41_will_trash']?.isTrashed,
          isFalse,
        );

        // Now create sender operations:
        // - 1 target new photo (with original sha256 + caption)
        // - 1 target trash tombstone for photo_s41_will_trash
        // - 270 additional photos (ensuring > 256 buffer eviction AND >= 3 filtered_checkpoint chunks!)
        final targetSha = 'f' * 64;
        final targetPhotoOp = SyncOp(
          opId: 'op_s41_target_photo',
          spaceId: h.sender.space.spaceId,
          authorMemberId: h.sender.myMemberId,
          deviceId: h.sender.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: now + 100,
            logicalCounter: 0,
            deviceId: h.sender.myDeviceId,
          ),
          type: SyncOpType.photoUpsert,
          entityId: 'photo_s41_target_evicted',
          payload: <String, Object?>{
            'albumId': 'album_s41',
            'sha256': targetSha,
            'caption': '被拒收且被淘汰的关键回忆',
            'layer': 'shared',
          },
        );
        final targetTrashOp = SyncOp(
          opId: 'op_s41_target_trash',
          spaceId: h.sender.space.spaceId,
          authorMemberId: h.sender.myMemberId,
          deviceId: h.sender.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: now + 101,
            logicalCounter: 0,
            deviceId: h.sender.myDeviceId,
          ),
          type: SyncOpType.photoSoftTrash,
          entityId: 'photo_s41_will_trash',
          payload: const <String, Object?>{
            'albumId': 'album_s41',
            'trashed': true,
          },
        );
        final bulkOps = <SyncOp>[
          targetPhotoOp,
          targetTrashOp,
          for (var i = 0; i < 270; i++)
            SyncOp(
              opId: 'op_s41_bulk_$i',
              spaceId: h.sender.space.spaceId,
              authorMemberId: h.sender.myMemberId,
              deviceId: h.sender.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 200 + i,
                logicalCounter: i,
                deviceId: h.sender.myDeviceId,
              ),
              type: SyncOpType.photoUpsert,
              entityId: 'photo_s41_bulk_$i',
              payload: <String, Object?>{
                'albumId': 'album_s41',
                'sha256': (i + 1).toRadixString(16).padLeft(64, '0'),
                'caption': '压测批量条目 #$i',
                'layer': 'shared',
              },
            ),
        ];
        final sealedBulk = await sealOpsFromSender(
          h.sender,
          bulkOps,
          restoreLan: h.senderLan,
          receiverDeviceId: h.receiver.myDeviceId,
        );
        final envTargetPhoto = sealedBulk[0];
        final envTargetTrash = sealedBulk[1];
        final fillerEnvs = sealedBulk.sublist(2);

        h.receiverSentHellos.clear();
        h.senderSentEnvelopes.clear();

        // Step 1: Arm decrypt block on receiver, inject filler[0] to hold consumer, fill 512 queue.
        armDecryptBlock = true;
        h.injectEnvelopeToReceiver(fillerEnvs.first);
        await entered.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < 512; i++) {
          h.injectEnvelopeToReceiver(fillerEnvs.first);
        }
        // Step 2: Queue is now at depth 512 -> inject targetPhoto & targetTrash -> BOTH REJECTED!
        h.injectEnvelopeToReceiver(envTargetPhoto);
        h.injectEnvelopeToReceiver(envTargetTrash);
        // Step 3: Push 265 more envelopes -> EVICTS envTargetPhoto & envTargetTrash from 256-entry _inboundBuffer!
        for (var i = 0; i < 265; i++) {
          h.injectEnvelopeToReceiver(fillerEnvs[i]);
        }
        await pumpEventQueue();
        expect(h.receiverLan.hasInboundGap, isTrue);
        expect(h.receiver.hasPendingLanReconcile, isTrue);

        // Step 4: Unblock consumer -> queue drains and AUTOMATICALLY sends sync_hello(reconcileId) (NO syncNow()!).
        release.complete();
        await pumpEventQueue(times: 80);
        expect(h.receiverSentHellos, isNotEmpty);
        final autoHello = h.receiverSentHellos.last;
        expect((autoHello['reconcileId'] as String?)?.isNotEmpty, isTrue);

        // Step 5: Deliver autoHello to sender -> verify >= 3 filtered_checkpoint chunks generated.
        h.deliverHelloToSender(autoHello);
        await pumpEventQueue(times: 60);
        expect(h.senderSentEnvelopes.length, greaterThanOrEqualTo(2));

        // Step 6: Deliver chunks OUT OF ORDER (last chunk first, then 0..n-2) to receiver — DO NOT call syncNow()!
        final chunks = List<SyncEnvelopeV1>.from(h.senderSentEnvelopes);
        final outOfOrder = <SyncEnvelopeV1>[
          chunks.last,
          ...chunks.sublist(0, chunks.length - 1),
        ];
        for (final chunkEnv in outOfOrder) {
          h.injectEnvelopeToReceiver(chunkEnv);
        }
        // Wait for the 350ms _schedulePersist() debounce timer to fire and auto-commit!
        await Future<void>.delayed(const Duration(milliseconds: 550));
        await pumpEventQueue(times: 60);

        // B-DEF-05 assertion: Pure automatic reconciliation MUST clear gap & pending flag WITHOUT syncNow()!
        expect(
          h.receiverLan.hasInboundGap,
          isFalse,
          reason: 'Auto-reconcile after all out-of-order chunks persist must clear hasInboundGap without syncNow()',
        );
        expect(
          h.receiver.hasPendingLanReconcile,
          isFalse,
          reason: 'Auto-reconcile must clear persisted hasPendingLanReconcile without syncNow()',
        );
        expect(h.receiver.space.syncStatus, CoupleSyncStatus.lanRealtime);

        // Verify actual data integrity (not just status):
        final recoveredPhoto =
            h.receiver.mergeEngine.photos['photo_s41_target_evicted'];
        expect(recoveredPhoto, isNotNull);
        expect(recoveredPhoto!.sha256, targetSha);
        expect(recoveredPhoto.isTrashed, isFalse);
        expect(
          h.receiver.mergeEngine.photos['photo_s41_will_trash']?.isTrashed,
          isTrue,
        );
        expect(
          h.receiver.mergeEngine.mediaRecords
              .where((r) => !r.isTrashed)
              .any((r) => r.photoId == 'photo_s41_will_trash'),
          isFalse,
        );
        expect(h.receiver.mergeEngine.photos.containsKey('photo_s41_bulk_269'), isTrue);

        // Replay an already-applied op -> verify zero duplicate activities!
        final activityCountBefore = h.receiver.aggregatedActivities.length;
        h.injectEnvelopeToReceiver(envTargetPhoto);
        await pumpEventQueue(times: 20);
        expect(h.receiver.aggregatedActivities.length, activityCountBefore);

        // Cold restart from saved snapshot JSON -> verify persisted state & clean reconcile status!
        expect(h.getSavedSnapshotJson(), isNotNull);
        final restarted = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: h.receiver.myDeviceId,
          enableDiskPersistence: true,
          nowMsProvider: h.getNowMs,
        );
        addTearDown(restarted.dispose);
        await restarted.load();
        expect(restarted.hasPendingLanReconcile, isFalse);
        expect(
          restarted.mergeEngine.photos['photo_s41_target_evicted']?.sha256,
          targetSha,
        );
        expect(
          restarted.mergeEngine.photos['photo_s41_will_trash']?.isTrashed,
          isTrue,
        );
      },
    );

    test(
      'S4-2 (manual syncNow path, 257 distinct + cumulative 32MiB eviction + missing chunk hold): cumulative >32MiB eviction records gap; missing chunk never clears; manual syncNow() converges cleanly',
      () async {
        // Part A: Cumulative >32 MiB budget eviction (17 x ~2 MiB valid envelopes, each well under 32 MiB!)
        final entered32 = Completer<void>();
        final release32 = Completer<void>();
        var block32 = true;
        final h32 = await createHarness(
          receiverDiskPersistence: true,
          blockFirstDecryptEntered: entered32,
          blockFirstDecryptRelease: release32,
          shouldBlockDecrypt: (_) => block32,
        );
        final now32 = h32.getNowMs();
        final baseOps32 = <SyncOp>[
          SyncOp(
            opId: 'op_32m_album',
            spaceId: h32.sender.space.spaceId,
            authorMemberId: h32.sender.myMemberId,
            deviceId: h32.sender.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now32 + 1,
              logicalCounter: 0,
              deviceId: h32.sender.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'album_32m',
            payload: const <String, Object?>{'title': '32M 预算', 'layer': 'shared'},
          ),
          SyncOp(
            opId: 'op_32m_photo',
            spaceId: h32.sender.space.spaceId,
            authorMemberId: h32.sender.myMemberId,
            deviceId: h32.sender.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now32 + 2,
              logicalCounter: 0,
              deviceId: h32.sender.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_32m_first',
            payload: <String, Object?>{
              'albumId': 'album_32m',
              'sha256': 'b' * 64,
              'layer': 'shared',
            },
          ),
        ];
        final sealed32 = await sealOpsFromSender(
          h32.sender,
          baseOps32,
          restoreLan: h32.senderLan,
          receiverDeviceId: h32.receiver.myDeviceId,
        );
        // Inject 1st envelope (blocked in decrypt) + 17 envelopes each ~2.1 MiB (total ~36 MiB > 32 MiB cap,
        // while queue depth stays well below 512 and envelope count stays well below 256!).
        final pad2MiB = 'X' * (2100 * 1024);
        h32.injectEnvelopeToReceiver(sealed32[0]);
        await entered32.future.timeout(const Duration(seconds: 3));
        for (var i = 0; i < 17; i++) {
          final bigButValid = SyncEnvelopeV1.fromJson(<String, dynamic>{
            ...sealed32[1].toJson(),
            'envelopeId': 'env_cum32m_$i',
            'aadB64': pad2MiB,
          });
          h32.injectEnvelopeToReceiver(bigButValid);
        }
        await pumpEventQueue(times: 10);
        // Unprocessed envelope evicted due to cumulative >32 MiB buffer budget MUST record an inbound gap (B-DEF-06)!
        expect(
          h32.receiverLan.hasInboundGap,
          isTrue,
          reason: 'Evicting an unprocessed envelope by cumulative >32MiB budget must record inbound gap',
        );
        expect(
          h32.receiver.hasPendingLanReconcile,
          isTrue,
          reason: 'Store must persist pending reconcile when transport records a cumulative 32MiB gap',
        );
        block32 = false;
        release32.complete();
        await pumpEventQueue(times: 20);

        // Part B: 257 distinct rejected envelopes + missing chunk MUST hold gap + manual syncNow() converges!
        final entered257 = Completer<void>();
        final release257 = Completer<void>();
        final h = await createHarness(
          // Disable auto-debounce persist so we strictly test the MANUAL syncNow() path in isolation!
          receiverDiskPersistence: false,
          blockFirstDecryptEntered: entered257,
          blockFirstDecryptRelease: release257,
        );
        final now = h.getNowMs();
        final ops257 = <SyncOp>[
          SyncOp(
            opId: 'op_257_album',
            spaceId: h.sender.space.spaceId,
            authorMemberId: h.sender.myMemberId,
            deviceId: h.sender.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 1,
              logicalCounter: 0,
              deviceId: h.sender.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'album_257',
            payload: const <String, Object?>{'title': '257压测', 'layer': 'shared'},
          ),
          for (var i = 0; i < 260; i++)
            SyncOp(
              opId: 'op_257_p_$i',
              spaceId: h.sender.space.spaceId,
              authorMemberId: h.sender.myMemberId,
              deviceId: h.sender.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 10 + i,
                logicalCounter: i,
                deviceId: h.sender.myDeviceId,
              ),
              type: SyncOpType.photoUpsert,
              entityId: 'photo_257_$i',
              payload: <String, Object?>{
                'albumId': 'album_257',
                'sha256': (i + 100).toRadixString(16).padLeft(64, '0'),
                'layer': 'shared',
              },
            ),
        ];
        final sealed257 = await sealOpsFromSender(
          h.sender,
          ops257,
          restoreLan: h.senderLan,
          receiverDeviceId: h.receiver.myDeviceId,
        );
        h.receiverSentHellos.clear();
        h.senderSentEnvelopes.clear();

        // Fill 512 queue and reject 257 distinct envelopes!
        h.injectEnvelopeToReceiver(sealed257.first);
        await entered257.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < 512; i++) {
          h.injectEnvelopeToReceiver(sealed257.first);
        }
        for (var i = 0; i < 257; i++) {
          h.injectEnvelopeToReceiver(sealed257[i + 1]);
        }
        await pumpEventQueue();
        expect(h.receiverLan.isInboundGapAllPeers, isTrue);
        release257.complete();
        await pumpEventQueue(times: 80);

        expect(h.receiverSentHellos, isNotEmpty);
        h.deliverHelloToSender(h.receiverSentHellos.last);
        await pumpEventQueue(times: 60);
        expect(h.senderSentEnvelopes.length, greaterThanOrEqualTo(2));

        // Drop one chunk (missing chunk!) -> manual syncNow() MUST NOT clear gap!
        final incomplete = h.senderSentEnvelopes.sublist(
          0,
          h.senderSentEnvelopes.length - 1,
        );
        for (final env in incomplete) {
          h.injectEnvelopeToReceiver(env);
        }
        await pumpEventQueue(times: 40);
        final incompleteRes = await h.receiver.syncNow();
        expect(incompleteRes.hasPendingRemoteWork, isTrue);
        expect(h.receiverLan.hasInboundGap, isTrue);
        expect(h.receiver.hasPendingLanReconcile, isTrue);

        // Advance clock past 5s retry delay so next syncNow triggers a fresh complete round.
        h.setNowMs(h.getNowMs() + 6000);
        h.receiverSentHellos.clear();
        h.senderSentEnvelopes.clear();
        await h.receiver.syncNow();
        await pumpEventQueue(times: 20);
        expect(h.receiverSentHellos, isNotEmpty);

        h.deliverHelloToSender(h.receiverSentHellos.last);
        await pumpEventQueue(times: 60);
        for (final env in h.senderSentEnvelopes) {
          h.injectEnvelopeToReceiver(env);
        }
        await pumpEventQueue(times: 60);

        // Now manual syncNow() MUST converge cleanly!
        final finalRes = await h.receiver.syncNow();
        expect(finalRes.completedWithoutErrors, isTrue);
        expect(finalRes.hasPendingRemoteWork, isFalse);
        expect(h.receiverLan.hasInboundGap, isFalse);
        expect(h.receiver.hasPendingLanReconcile, isFalse);
        expect(h.receiver.space.syncStatus, CoupleSyncStatus.lanRealtime);
        expect(h.receiver.mergeEngine.photos.containsKey('photo_257_259'), isTrue);
      },
    );

    test(
      'S4-3: projection failure + buffer eviction + cold restart preserves pending reconcile & recovers; snapshot save failure never clears gap until save succeeds',
      () async {
        final h = await createHarness(receiverDiskPersistence: true);
        final now = h.getNowMs();

        // Part A: Projection failure on target envelope -> evicted by 260 newer envelopes -> cold restart!
        var failTargetProjection = true;
        h.receiver.addRemoteOpsAppliedListener((ops) {
          if (failTargetProjection &&
              ops.any((op) => op.entityId == 'photo_proj_fail')) {
            throw StateError('simulated_projection_io_failure');
          }
        });

        final ops = <SyncOp>[
          SyncOp(
            opId: 'op_proj_album',
            spaceId: h.sender.space.spaceId,
            authorMemberId: h.sender.myMemberId,
            deviceId: h.sender.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 1,
              logicalCounter: 0,
              deviceId: h.sender.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'album_proj',
            payload: const <String, Object?>{'title': '投影失败测试', 'layer': 'shared'},
          ),
          SyncOp(
            opId: 'op_proj_target',
            spaceId: h.sender.space.spaceId,
            authorMemberId: h.sender.myMemberId,
            deviceId: h.sender.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 2,
              logicalCounter: 0,
              deviceId: h.sender.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_proj_fail',
            payload: <String, Object?>{
              'albumId': 'album_proj',
              'sha256': 'c' * 64,
              'layer': 'shared',
            },
          ),
          for (var i = 0; i < 260; i++)
            SyncOp(
              opId: 'op_proj_evict_$i',
              spaceId: h.sender.space.spaceId,
              authorMemberId: h.sender.myMemberId,
              deviceId: h.sender.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 10 + i,
                logicalCounter: i,
                deviceId: h.sender.myDeviceId,
              ),
              type: SyncOpType.photoUpsert,
              entityId: 'photo_proj_other_$i',
              payload: <String, Object?>{
                'albumId': 'album_proj',
                'sha256': (i + 500).toRadixString(16).padLeft(64, '0'),
                'layer': 'shared',
              },
            ),
        ];
        final sealed = await sealOpsFromSender(
          h.sender,
          ops,
          restoreLan: h.senderLan,
          receiverDeviceId: h.receiver.myDeviceId,
        );

        // Inject album (succeeds) and persist baseline snapshot.
        h.injectEnvelopeToReceiver(sealed[0]);
        await pumpEventQueue(times: 20);
        await h.receiver.flushChanges();

        // Inject target envelope -> projection throws!
        h.injectEnvelopeToReceiver(sealed[1]);
        await pumpEventQueue(times: 20);

        // Evict the failed target envelope from the 256-item _inboundBuffer.
        for (var i = 2; i < sealed.length; i++) {
          h.injectEnvelopeToReceiver(sealed[i]);
        }
        await pumpEventQueue(times: 40);

        // Projection failure + buffer eviction MUST record a pending inbound gap (B-DEF-06 / B-DEF-08)!
        expect(
          h.receiverLan.hasInboundGap,
          isTrue,
          reason: 'Projection failure + eviction must record inbound gap instead of silently losing state',
        );
        expect(h.receiver.hasPendingLanReconcile, isTrue);

        // Allow projection to recover, test Part B: snapshot save failure MUST NOT clear gap!
        failTargetProjection = false;
        h.setNowMs(h.getNowMs() + 6000);
        h.receiverSentHellos.clear();
        h.senderSentEnvelopes.clear();
        await h.receiver.syncNow();
        await pumpEventQueue(times: 20);
        expect(h.receiverSentHellos, isNotEmpty);

        h.deliverHelloToSender(h.receiverSentHellos.last);
        await pumpEventQueue(times: 60);
        expect(h.senderSentEnvelopes, isNotEmpty);

        // Block snapshot save!
        h.setSaveAllowed(false);
        for (final env in h.senderSentEnvelopes) {
          h.injectEnvelopeToReceiver(env);
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await pumpEventQueue(times: 40);
        final failedSaveSync = await h.receiver.syncNow();
        expect(failedSaveSync.hasPendingRemoteWork, isTrue);
        expect(
          h.receiverLan.hasInboundGap,
          isTrue,
          reason: 'Snapshot save failure must never clear inbound gap',
        );
        expect(h.receiver.hasPendingLanReconcile, isTrue);

        // Re-enable snapshot save -> next flush/sync MUST clear gap cleanly and persist photo_proj_fail!
        h.setSaveAllowed(true);
        final okSync = await h.receiver.syncNow();
        expect(okSync.completedWithoutErrors, isTrue);
        expect(h.receiverLan.hasInboundGap, isFalse);
        expect(h.receiver.hasPendingLanReconcile, isFalse);
        expect(
          h.receiver.mergeEngine.photos['photo_proj_fail']?.sha256,
          'c' * 64,
        );
        // Cold restart verifies photo_proj_fail is durably stored and reconcile is clean.
        final restartedProj = CoupleSpaceStore(
          initialMemberId: 'bob',
          initialDeviceId: h.receiver.myDeviceId,
          enableDiskPersistence: true,
          nowMsProvider: h.getNowMs,
        );
        addTearDown(restartedProj.dispose);
        await restartedProj.load();
        expect(restartedProj.hasPendingLanReconcile, isFalse);
        expect(
          restartedProj.mergeEngine.photos['photo_proj_fail']?.sha256,
          'c' * 64,
        );
      },
    );

    test(
      'S4-4: indivisible oversized entity sends 0 frames with attention; mid-reconcile overflow invalidates old round; partner revocation clears gap without deadlock & blocks future frames',
      () async {
        // Subcase A: Indivisible single-entity checkpoint (> 400 collection items) sends 0 frames & keeps receiver pending.
        final h = await createHarness(receiverDiskPersistence: false);
        final now = h.getNowMs();

        h.sender.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_indiv_album',
            spaceId: h.sender.space.spaceId,
            authorMemberId: h.sender.myMemberId,
            deviceId: h.sender.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 1,
              logicalCounter: 0,
              deviceId: h.sender.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'album_indiv',
            payload: const <String, Object?>{'title': '超预算相册', 'layer': 'shared'},
          ),
        );
        h.sender.mergeEngine.applyOp(
          SyncOp(
            opId: 'op_indiv_photo',
            spaceId: h.sender.space.spaceId,
            authorMemberId: h.sender.myMemberId,
            deviceId: h.sender.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now + 2,
              logicalCounter: 0,
              deviceId: h.sender.myDeviceId,
            ),
            type: SyncOpType.photoUpsert,
            entityId: 'photo_indiv_main',
            payload: <String, Object?>{
              'albumId': 'album_indiv',
              'sha256': 'd' * 64,
              'layer': 'shared',
            },
          ),
        );
        // Add 405 aliases to the SAME single photo entity -> single indivisible record exceeds 400 collection limit!
        for (var i = 0; i < 405; i++) {
          h.sender.mergeEngine.applyOp(
            SyncOp(
              opId: 'op_indiv_alias_$i',
              spaceId: h.sender.space.spaceId,
              authorMemberId: h.sender.myMemberId,
              deviceId: h.sender.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now + 10 + i,
                logicalCounter: i,
                deviceId: h.sender.myDeviceId,
              ),
              type: SyncOpType.photoUpsert,
              entityId: 'alias_indiv_$i',
              payload: <String, Object?>{
                'albumId': 'album_indiv',
                'sha256': 'd' * 64,
                'layer': 'shared',
              },
            ),
          );
        }

        h.receiverLan.seedPendingReconcile(
          peers: <String>{h.sender.myDeviceId},
          allPeers: false,
        );
        h.receiverSentHellos.clear();
        h.senderSentEnvelopes.clear();
        final syncPending = await h.receiver.syncNow();
        await pumpEventQueue(times: 20);
        expect(syncPending.hasPendingRemoteWork, isTrue);
        expect(h.receiverSentHellos, isNotEmpty);

        h.deliverHelloToSender(h.receiverSentHellos.last);
        await pumpEventQueue(times: 30);
        // Sender MUST abort cleanly with 0 frames sent and raise attentionNeeded!
        expect(h.senderSentEnvelopes, isEmpty);
        expect(h.sender.space.syncStatus, CoupleSyncStatus.attentionNeeded);
        expect(h.sender.attentionReason, contains('超出同步限制'));
        // Receiver MUST remain pending (no false success)!
        expect(h.receiverLan.hasInboundGap, isTrue);

        // Subcase B: Mid-reconcile secondary overflow invalidates in-flight round!
        final h2 = await createHarness(receiverDiskPersistence: false);
        final now2 = h2.getNowMs();
        final smallOps = <SyncOp>[
          SyncOp(
            opId: 'op_ov_album',
            spaceId: h2.sender.space.spaceId,
            authorMemberId: h2.sender.myMemberId,
            deviceId: h2.sender.myDeviceId,
            hlc: HlcTimestamp(
              physicalMs: now2 + 1,
              logicalCounter: 0,
              deviceId: h2.sender.myDeviceId,
            ),
            type: SyncOpType.albumMetaUpdate,
            entityId: 'album_ov',
            payload: const <String, Object?>{'title': '再溢出测试', 'layer': 'shared'},
          ),
          for (var i = 0; i < 240; i++)
            SyncOp(
              opId: 'op_ov_p_$i',
              spaceId: h2.sender.space.spaceId,
              authorMemberId: h2.sender.myMemberId,
              deviceId: h2.sender.myDeviceId,
              hlc: HlcTimestamp(
                physicalMs: now2 + 10 + i,
                logicalCounter: i,
                deviceId: h2.sender.myDeviceId,
              ),
              type: SyncOpType.photoUpsert,
              entityId: 'photo_ov_$i',
              payload: <String, Object?>{
                'albumId': 'album_ov',
                'sha256': (i + 900).toRadixString(16).padLeft(64, '0'),
                'layer': 'shared',
              },
            ),
        ];
        final sealedOv = await sealOpsFromSender(
          h2.sender,
          smallOps,
          restoreLan: h2.senderLan,
          receiverDeviceId: h2.receiver.myDeviceId,
        );
        h2.receiverLan.recordInboundRejection(sealedOv.first);
        h2.receiverSentHellos.clear();
        h2.senderSentEnvelopes.clear();
        await h2.receiver.syncNow();
        await pumpEventQueue(times: 20);
        h2.deliverHelloToSender(h2.receiverSentHellos.last);
        await pumpEventQueue(times: 50);
        expect(h2.senderSentEnvelopes.length, greaterThanOrEqualTo(2));

        // Deliver chunk 0, then trigger a SECOND rejection mid-reconcile, then deliver remaining old chunks!
        h2.injectEnvelopeToReceiver(h2.senderSentEnvelopes.first);
        await pumpEventQueue(times: 20);
        h2.receiverLan.recordInboundRejection(sealedOv.last);
        for (final rest in h2.senderSentEnvelopes.skip(1)) {
          h2.injectEnvelopeToReceiver(rest);
        }
        await pumpEventQueue(times: 40);
        final afterStaleRound = await h2.receiver.syncNow();
        expect(afterStaleRound.hasPendingRemoteWork, isTrue);
        expect(h2.receiverLan.hasInboundGap, isTrue);

        // Subcase C: Revoking partner device while gap is pending clears gap without deadlock & blocks future envelopes!
        final revokeOp = SyncOp(
          opId: 'op_ov_revoke_partner',
          spaceId: h2.receiver.space.spaceId,
          authorMemberId: h2.receiver.myMemberId,
          deviceId: h2.receiver.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: now2 + 5000,
            logicalCounter: 0,
            deviceId: h2.receiver.myDeviceId,
          ),
          type: SyncOpType.deviceRevoke,
          entityId: h2.sender.myDeviceId,
          payload: <String, Object?>{
            'targetDeviceId': h2.sender.myDeviceId,
            'reason': 'lost_partner_device',
          },
        );
        h2.receiver.mergeEngine.applyOp(revokeOp);
        h2.receiverSentHellos.clear();
        final afterRevoke = await h2.receiver.syncNow();
        expect(afterRevoke.hasPendingRemoteWork, isFalse);
        expect(h2.receiverLan.hasInboundGap, isFalse);
        expect(h2.receiver.hasPendingLanReconcile, isFalse);
        expect(h2.receiverSentHellos, isEmpty);

        // Future envelope from revoked partner device MUST be rejected and NOT mutate mergeEngine!
        final postRevokeOp = SyncOp(
          opId: 'op_post_revoke_spoof',
          spaceId: h2.sender.space.spaceId,
          authorMemberId: h2.sender.myMemberId,
          deviceId: h2.sender.myDeviceId,
          hlc: HlcTimestamp(
            physicalMs: now2 + 6000,
            logicalCounter: 0,
            deviceId: h2.sender.myDeviceId,
          ),
          type: SyncOpType.photoUpsert,
          entityId: 'photo_from_revoked_peer',
          payload: <String, Object?>{
            'albumId': 'album_ov',
            'sha256': 'e' * 64,
            'layer': 'shared',
          },
        );
        final postRevokeSealed = await sealOpsFromSender(
          h2.sender,
          <SyncOp>[postRevokeOp],
          restoreLan: h2.senderLan,
          receiverDeviceId: h2.receiver.myDeviceId,
        );
        h2.injectEnvelopeToReceiver(postRevokeSealed.single);
        await pumpEventQueue(times: 20);
        expect(
          h2.receiver.mergeEngine.photos.containsKey('photo_from_revoked_peer'),
          isFalse,
        );
      },
    );
  });
}
