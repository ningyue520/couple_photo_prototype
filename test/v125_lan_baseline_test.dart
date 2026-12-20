import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/mock_sync_transport.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const lanChannel = MethodChannel('test/v125_lan_baseline');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  for (final before in [null, 0, 1, 512]) {
    test(
      before == null
          ? 'S4: reject an oversized late checkpoint before sending a prefix'
          : 'S4: blocked receive, $before ahead of the unique operation',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var saveAllowed = false;
        messenger.setMockMethodCallHandler(syncChannel, (call) async {
          // Keep the memory-only fixture in fallback mode until redelivery.
          if (call.method == 'saveCoupleSpaceSnapshot' && saveAllowed) {
            return {'ok': true};
          }
          if (call.method == 'loadSpaceMasterKey') return {'hasKey': true};
          if (call.method == 'decryptEnvelope') {
            if (!entered.isCompleted) entered.complete();
            await release.future;
          }
          throw MissingPluginException();
        });
        final requests = <String>[];
        var sentFrames = 0;
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
          if (call.method == 'sendLanFrame' &&
              call.arguments['frameKind'] == 'envelopes') {
            sentFrames++;
          }
          if (call.method == 'sendLanFrame' &&
              call.arguments['frameKind'] == 'sync_hello') {
            requests.add(call.arguments['peerId'] as String);
          }
          if (call.method == 'startLanDiscoveryAndServer') {
            return {'ok': true, 'host': '192.168.1.30', 'port': 48720};
          }
          return {'ok': true, 'serverRunning': true, 'peers': []};
        });
        addTearDown(() {
          if (!release.isCompleted) release.complete();
          messenger.setMockMethodCallHandler(syncChannel, null);
          messenger.setMockMethodCallHandler(lanChannel, null);
        });
        CoupleSpaceStore device(String id) {
          final store = CoupleSpaceStore(
            initialMemberId: id,
            initialDeviceId: 'dev_$id',
            enableDiskPersistence: false,
          );
          addTearDown(store.dispose);
          return store;
        }

        final a = device('alice');
        final b = device('bob');
        await a.load();
        await b.load();
        final invite = await a.createWaxPairingInvite(
          customSpaceId: 'space_s4',
        );
        await b.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
        a.completePairingWithPartner(
          partnerMemberId: b.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: b.myDeviceId,
          partnerPublicKeyB64: b.myPublicKeyB64,
        );
        final hub = MockSyncRelayHub();
        var now = DateTime.now().millisecondsSinceEpoch;
        final lan = LanRealtimeTransport(
          channel: lanChannel,
          nowMsProvider: () => now,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        SyncTransportConfig config(CoupleSpaceStore store) =>
            SyncTransportConfig(
              spaceId: store.space.spaceId,
              memberId: store.myMemberId,
              deviceId: store.myDeviceId,
            );
        await b.connectTransport(
          MockDualDeviceTransport(hub: hub, deviceId: b.myDeviceId),
          configOverride: config(b),
        );
        await a.connectTransport(lan, configOverride: config(a));
        Future<SyncEnvelopeV1> makeEnvelope(String id, String hex) async {
          final start = hub.observedEnvelopes.length;
          await b.submitCustomOp(
            SyncOp(
              opId: 'op-$id',
              spaceId: b.space.spaceId,
              entityId: id,
              type: SyncOpType.photoUpsert,
              hlc: HlcTimestamp(
                physicalMs: DateTime.now().millisecondsSinceEpoch,
                logicalCounter: 1,
                deviceId: b.myDeviceId,
              ),
              authorMemberId: b.myMemberId,
              deviceId: b.myDeviceId,
              payload: {
                'albumId': 'shared',
                'sha256': hex * 64,
                'layer': 'shared',
              },
            ),
          );
          await b.syncNow();
          return hub.observedEnvelopes.skip(start).single;
        }

        final filler = await makeEnvelope('filler', 'a');
        final target = await makeEnvelope('target', 'b');
        void inject(SyncEnvelopeV1 envelope) => lan.handleNativeEvent({
          'type': 'lan_envelope',
          'envelope': envelope.toJson(),
        });
        if (before == 0) {
          release.complete();
          inject(target);
          await pumpEventQueue();
          expect(a.mergeEngine.photos.keys, contains('target'));
          expect(await a.flushChanges(), isFalse);
          expect((await lan.pullEnvelopes()).envelopes, hasLength(1));
          saveAllowed = true;
          expect(await a.flushChanges(), isTrue);
          expect((await lan.pullEnvelopes()).envelopes, isEmpty);
          return;
        }
        lan.handleNativeEvent({
          'type': 'lan_peer_connected',
          'peerId': b.myDeviceId,
        });
        await pumpEventQueue();
        expect(requests, contains(b.myDeviceId));
        requests.clear();
        if (before == null) {
          a.mergeEngine.applyOp(
            SyncOp(
              opId: 'shared-album',
              entityId: 'shared',
              spaceId: a.space.spaceId,
              authorMemberId: a.myMemberId,
              deviceId: a.myDeviceId,
              type: SyncOpType.albumMetaUpdate,
              hlc: HlcTimestamp(
                physicalMs: DateTime.now().millisecondsSinceEpoch,
                logicalCounter: 0,
                deviceId: a.myDeviceId,
              ),
              payload: {'title': 'Shared', 'layer': 'shared'},
            ),
          );
          release.complete();
          inject(target);
          inject(filler);
          await pumpEventQueue();
          expect(a.mergeEngine.photos.keys, contains('target'));
          final snapshot = a.mergeEngine.exportSnapshot();
          void requestCheckpoint() => lan.handleNativeEvent({
            'type': 'lan_frame',
            'peerId': b.myDeviceId,
            'payloadBytes': Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'frameKind': 'sync_hello',
                  'spaceId': a.space.spaceId,
                  'senderDeviceId': b.myDeviceId,
                  'supportsFilteredCheckpoint': true,
                  'knownOpIds': <String>[],
                }),
              ),
            ),
          });
          // Split 402 aliases over two entities so each family still fits.
          a.mergeEngine.importSnapshot({
            ...snapshot,
            'photoIdAliases': {
              for (var i = 0; i < 402; i++)
                'alias-$i': i.isEven ? 'target' : 'filler',
            },
          });
          requestCheckpoint();
          await pumpEventQueue(times: 50);
          expect(sentFrames, greaterThanOrEqualTo(2));
          sentFrames = 0;
          a.mergeEngine.importSnapshot({
            ...snapshot,
            'photoIdAliases': {
              for (var i = 0; i < 401; i++) 'alias-$i': 'target',
            },
          });
          requestCheckpoint();
          await pumpEventQueue(times: 50);
          expect(a.attentionReason, contains('超出同步限制'));
          expect(sentFrames, 0);
          return;
        }
        inject(filler);
        await entered.future.timeout(const Duration(seconds: 3));
        for (var i = 1; i < before; i++) {
          inject(filler);
        }
        inject(target);
        for (
          var i = 0;
          i < LanRealtimeTransport.maxInboundBufferEnvelopes;
          i++
        ) {
          inject(filler);
        }
        await pumpEventQueue();
        final buffered = await lan.pullEnvelopes(limit: 256);
        expect(buffered.envelopes, isNotEmpty);
        expect(
          buffered.envelopes.every((e) => e.envelopeId == filler.envelopeId),
          isTrue,
        );
        release.complete();
        await pumpEventQueue();
        expect(requests, before == 512 ? [b.myDeviceId] : isEmpty);
        final result = await a.syncNow();
        expect(a.mergeEngine.photos.keys, contains('filler'));
        final applied = a.mergeEngine.photos.containsKey('target');
        final second = await a.syncNow();
        expect(requests, before == 512 ? [b.myDeviceId] : isEmpty);
        if (before == 1) {
          expect(applied, isTrue);
          expect(result.completedWithoutErrors, isTrue);
          expect(second.completedWithoutErrors, isTrue);
        } else {
          expect(applied, isFalse);
          expect(result.hasPendingRemoteWork, isTrue);
          expect(second.hasPendingRemoteWork, isTrue);
          now += 5001;
          expect((await a.syncNow()).hasPendingRemoteWork, isTrue);
          expect(requests, [b.myDeviceId, b.myDeviceId]);
          inject(target);
          await pumpEventQueue();
          final notSaved = await a.syncNow();
          expect(a.mergeEngine.photos.keys, contains('target'));
          expect(notSaved.hasPendingRemoteWork, isTrue);
          saveAllowed = true;
          final recovered = await a.syncNow();
          expect(recovered.completedWithoutErrors, isTrue);
          expect(lan.hasInboundGap, isFalse);
        }
      },
    );
  }
}
