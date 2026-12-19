import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/mock_sync_transport.dart';

Future<({CoupleSpaceStore alice, CoupleSpaceStore bob})> _pair({
  MethodChannel? bobChannel,
}) async {
  final alice = CoupleSpaceStore(
    initialMemberId: 'member_alice',
    initialDeviceId: 'device_alice',
  );
  final bob = CoupleSpaceStore(
    initialMemberId: 'member_bob',
    initialDeviceId: 'device_bob',
    syncChannel: bobChannel,
  );
  final invite = await alice.createWaxPairingInvite(customSpaceId: 'space_qa');
  await bob.acceptWaxPairingInvite(invite);
  alice.completePairingWithPartner(
    partnerMemberId: bob.myMemberId,
    partnerDisplayName: 'Bob',
    partnerDeviceId: bob.myDeviceId,
    partnerPublicKeyB64: bob.myPublicKeyB64,
  );
  addTearDown(() async {
    await alice.disconnectTransport(disposeTransport: true);
    await bob.disconnectTransport(disposeTransport: true);
    alice.dispose();
    bob.dispose();
  });
  return (alice: alice, bob: bob);
}

class _ControlledReceiver extends MockDualDeviceTransport {
  _ControlledReceiver({required super.hub, required super.deviceId});

  SyncEnvelopeV1? incoming;
  final cursors = <String?>[];

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    cursors.add(sinceCursor);
    final envelope = incoming;
    return envelope == null
        ? SyncPullResult.empty()
        : SyncPullResult(envelopes: [envelope], nextCursor: 'checkpoint_1');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('LAN history sends only to its requesting device', () async {
    final pair = await _pair();
    const channel = MethodChannel('test/withyou_lan_history_routing');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final historyTargets = <String?>[];
    var failNextSend = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'startLanDiscoveryAndServer':
          return {'ok': true, 'host': '192.168.1.30', 'port': 48720};
        case 'listDiscoveredPeers':
          return {'ok': true, 'serverRunning': true, 'peers': []};
        case 'sendLanFrame':
          final args = call.arguments as Map;
          if (args['frameKind'] == 'envelopes') {
            historyTargets.add(args['peerId'] as String?);
            if (failNextSend) {
              failNextSend = false;
              return {'ok': false};
            }
          }
          return {'ok': true};
        default:
          return {'ok': true};
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final lan = LanRealtimeTransport(
      channel: channel,
      listenNativeEventChannel: false,
      autoConnectDiscoveredPeers: false,
    );
    await pair.alice.configureAlbumCollab(
      albumId: 'album_shared',
      title: 'Shared album',
      mode: AlbumCollabMode.equal,
      layer: SpaceIsolationLayer.shared,
    );
    expect(await pair.alice.connectTransport(lan), isTrue);
    for (final peer in [pair.bob.myDeviceId, 'device_other']) {
      lan.handleNativeEvent({'type': 'lan_peer_connected', 'peerId': peer});
    }
    await pumpEventQueue();
    historyTargets.clear();

    final hello = LanSyncHelloEvent(
      peerId: pair.bob.myDeviceId,
      knownOpIds: const {},
      supportsFilteredCheckpoint: true,
    );
    failNextSend = true;
    await lan.onPeerSyncHelloEvent!(hello);
    expect(historyTargets, [pair.bob.myDeviceId, pair.bob.myDeviceId]);

    lan.handleNativeEvent({
      'type': 'lan_peer_disconnected',
      'peerId': pair.bob.myDeviceId,
    });
    historyTargets.clear();
    await lan.onPeerSyncHelloEvent!(hello);
    expect(historyTargets, isEmpty);
  });

  test(
    'a failed remote projection write blocks pull cursor advancement',
    () async {
      const storage = MethodChannel('test/withyou_projection_persist');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var savedSnapshots = 0;
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method != 'saveCoupleSpaceSnapshot') {
          throw MissingPluginException();
        }
        savedSnapshots++;
        return {'ok': true};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      final pair = await _pair(bobChannel: storage);
      final hub = MockSyncRelayHub();
      final sender = hub.attachDevice(
        deviceId: pair.alice.myDeviceId,
        autoBroadcastRealtime: false,
      );
      final receiver = _ControlledReceiver(
        hub: hub,
        deviceId: pair.bob.myDeviceId,
      );
      await pair.alice.connectTransport(sender);
      await pair.bob.connectTransport(receiver);
      var writes = 0;
      var available = false;
      pair.bob.onPersistRemoteProjections = () async {
        writes++;
        return available;
      };
      await pair.alice.addPhoto(
        photoId: 'photo_shared',
        albumId: 'album_shared',
      );
      receiver.incoming = hub.observedEnvelopes.last;

      final first = await pair.bob.syncNow();
      expect(writes, 1);
      expect(first.completedWithoutErrors, isFalse);
      expect(first.hasPendingRemoteWork, isTrue);
      expect(pair.bob.exportPersistenceSnapshot()['lastPullCursor'], isNull);
      expect(pair.bob.mergeEngine.photos['photo_shared'], isNotNull);
      expect(await pair.bob.flushChanges(), isFalse);
      expect(savedSnapshots, 0);

      available = true;
      final second = await pair.bob.syncNow();
      expect(writes, 3);
      expect(receiver.cursors.last, isNull);
      expect(second.completedWithoutErrors, isTrue);
      expect(
        pair.bob.exportPersistenceSnapshot()['lastPullCursor'],
        'checkpoint_1',
      );
      expect(await pair.bob.flushChanges(), isTrue);
      expect(savedSnapshots, 1);
    },
  );
}
