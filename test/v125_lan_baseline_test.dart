import 'dart:async';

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

  for (final before in [1, 512]) {
    test(
      '5232 S4: blocked receive, $before ahead of the unique operation',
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
        messenger.setMockMethodCallHandler(lanChannel, (call) async {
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
        final lan = LanRealtimeTransport(
          channel: lanChannel,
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
        final result = await a.syncNow();
        expect(a.mergeEngine.photos.keys, contains('filler'));
        final applied = a.mergeEngine.photos.containsKey('target');
        final second = await a.syncNow();
        if (before == 1) {
          expect(applied, isTrue);
          expect(result.completedWithoutErrors, isTrue);
          expect(second.completedWithoutErrors, isTrue);
        } else {
          expect(applied, isFalse);
          expect(result.hasPendingRemoteWork, isTrue);
          expect(second.hasPendingRemoteWork, isTrue);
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
