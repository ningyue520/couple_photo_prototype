import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/mock_sync_transport.dart';

class _ControlledPull extends MockDualDeviceTransport {
  _ControlledPull({required super.hub, required super.deviceId});

  SyncEnvelopeV1? envelope;
  String? lastCursor;

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    lastCursor = sinceCursor;
    final current = envelope;
    return SyncPullResult(
      envelopes: current == null ? const [] : [current],
      nextCursor: current == null ? null : 'cursor-after-envelope',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'loadSpaceMasterKey') return {'hasKey': true};
      throw MissingPluginException();
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(syncChannel, null));

  test('pending projections recover after an empty pull', () async {
    final alice = CoupleSpaceStore(
      initialMemberId: 'alice',
      initialDeviceId: 'dev_a',
      enableDiskPersistence: false,
    );
    final bob = CoupleSpaceStore(
      initialMemberId: 'bob',
      initialDeviceId: 'dev_b',
      enableDiskPersistence: false,
    );
    addTearDown(alice.dispose);
    addTearDown(bob.dispose);
    await alice.load();
    await bob.load();
    final invite = await alice.createWaxPairingInvite(
      customSpaceId: 'space_acceptance',
    );
    await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
    alice.completePairingWithPartner(
      partnerMemberId: bob.myMemberId,
      partnerDisplayName: 'Bob',
      partnerDeviceId: bob.myDeviceId,
      partnerPublicKeyB64: bob.myPublicKeyB64,
    );
    final hub = MockSyncRelayHub();
    final sender = MockDualDeviceTransport(hub: hub, deviceId: 'dev_b');
    final receiver = _ControlledPull(hub: hub, deviceId: 'dev_a');
    await bob.connectTransport(
      sender,
      configOverride: SyncTransportConfig(
        spaceId: bob.space.spaceId,
        memberId: bob.myMemberId,
        deviceId: 'dev_b',
      ),
    );
    await alice.connectTransport(
      receiver,
      configOverride: SyncTransportConfig(
        spaceId: alice.space.spaceId,
        memberId: alice.myMemberId,
        deviceId: 'dev_a',
      ),
    );
    await bob.submitCustomOp(
      SyncOp(
        opId: 'projection-op',
        spaceId: bob.space.spaceId,
        entityId: 'photo-1',
        type: SyncOpType.photoUpsert,
        hlc: HlcTimestamp(
          physicalMs: DateTime.now().millisecondsSinceEpoch,
          logicalCounter: 1,
          deviceId: 'dev_b',
        ),
        authorMemberId: 'bob',
        deviceId: 'dev_b',
        payload: {'albumId': 'shared', 'sha256': 'a' * 64, 'layer': 'shared'},
      ),
    );
    await bob.syncNow();
    receiver.envelope = hub.observedEnvelopes.last;
    alice.onPersistRemoteProjections = () async => true;
    var projectionAttempts = 0;
    var projectionApplied = false;
    void failingProjection(List<SyncOp> _) {
      projectionAttempts++;
      if (projectionAttempts < 3) throw StateError('projection failed');
      projectionApplied = true;
    }

    var completedCalls = 0;
    alice.addRemoteOpsAppliedListener((_) => completedCalls++);
    alice.addRemoteOpsAppliedListener(failingProjection);
    final first = await alice.syncNow();
    expect(first.hasPendingRemoteWork, isTrue);
    expect(first.errorMessage, isNotNull);
    final second = await alice.syncNow();
    expect(second.hasPendingRemoteWork, isTrue);
    receiver.envelope = null;
    final retry = await alice.syncNow();
    expect(receiver.lastCursor, isNot('cursor-after-envelope'));
    expect(projectionApplied, isTrue);
    expect(completedCalls, 1);
    expect(retry.hasPendingRemoteWork, isFalse);

    const lanChannel = MethodChannel('test/v124_lan_retry');
    messenger.setMockMethodCallHandler(lanChannel, (call) async {
      if (call.method == 'startLanDiscoveryAndServer') {
        return {'ok': true, 'host': '192.168.1.30', 'port': 48720};
      }
      return {'ok': true, 'serverRunning': true, 'peers': []};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(lanChannel, null));
    final lan = LanRealtimeTransport(
      channel: lanChannel,
      listenNativeEventChannel: false,
      autoConnectDiscoveredPeers: false,
    );
    addTearDown(lan.dispose);
    expect(
      await lan.connect(
        SyncTransportConfig(
          spaceId: alice.space.spaceId,
          memberId: alice.myMemberId,
          deviceId: alice.myDeviceId,
        ),
      ),
      isTrue,
    );
    final envelope = hub.observedEnvelopes.last;
    lan.handleNativeEvent({
      'type': 'lan_envelope',
      'envelope': envelope.toJson(),
    });
    lan.handleNativeEvent({
      'type': 'lan_envelope',
      'envelope': envelope.toJson(),
    });
    final firstPage = await lan.pullEnvelopes(limit: 1);
    expect(firstPage.envelopes, hasLength(1));
    expect(firstPage.hasMore, isTrue);
    final retryPage = await lan.pullEnvelopes(limit: 1);
    expect(
      retryPage.envelopes.first.envelopeId,
      firstPage.envelopes.first.envelopeId,
    );
    lan.acknowledgeProcessedEnvelopes(firstPage.envelopes);
    final remaining = await lan.pullEnvelopes(limit: 1);
    expect(remaining.envelopes, hasLength(1));
    lan.acknowledgeProcessedEnvelopes(remaining.envelopes);
    expect((await lan.pullEnvelopes()).envelopes, isEmpty);

    await alice.connectTransport(
      lan,
      configOverride: SyncTransportConfig(
        spaceId: alice.space.spaceId,
        memberId: alice.myMemberId,
        deviceId: alice.myDeviceId,
      ),
    );
    var failProjection = true;
    alice.addRemoteOpsAppliedListener((_) {
      if (failProjection) throw StateError('temporary projection failure');
    });
    final start = hub.observedEnvelopes.length;
    for (var i = 0; i < 2; i++) {
      await bob.submitCustomOp(
        SyncOp(
          opId: 'lan-retry-$i',
          spaceId: bob.space.spaceId,
          entityId: 'lan-photo-$i',
          type: SyncOpType.photoUpsert,
          hlc: HlcTimestamp(
            physicalMs: DateTime.now().millisecondsSinceEpoch + i,
            logicalCounter: i + 1,
            deviceId: 'dev_b',
          ),
          authorMemberId: 'bob',
          deviceId: 'dev_b',
          payload: {
            'albumId': 'shared',
            'sha256': (i == 0 ? 'b' : 'c') * 64,
            'layer': 'shared',
          },
        ),
      );
      await bob.syncNow();
    }
    final received = hub.observedEnvelopes.sublist(start);
    expect(received, hasLength(2));
    for (final item in received) {
      lan.handleNativeEvent({
        'type': 'lan_envelope',
        'envelope': item.toJson(),
      });
    }
    await pumpEventQueue();
    final failed = await alice.syncNow();
    expect(failed.hasPendingRemoteWork, isTrue);
    failProjection = false;
    final recovered = await alice.syncNow();
    expect(recovered.hasPendingRemoteWork, isFalse);
    expect(
      alice.mergeEngine.photos.keys,
      containsAll(['lan-photo-0', 'lan-photo-1']),
    );
    expect((await lan.pullEnvelopes()).envelopes, isEmpty);

    final invalid = received.first.copyWith(
      authTagB64: 'AAAAAAAAAAAAAAAAAAAAAA==',
    );
    lan.handleNativeEvent({
      'type': 'lan_envelope',
      'envelope': invalid.toJson(),
    });
    await bob.submitCustomOp(
      SyncOp(
        opId: 'lan-retry-after-invalid',
        spaceId: bob.space.spaceId,
        entityId: 'lan-photo-after-invalid',
        type: SyncOpType.photoUpsert,
        hlc: HlcTimestamp(
          physicalMs: DateTime.now().millisecondsSinceEpoch + 3,
          logicalCounter: 4,
          deviceId: 'dev_b',
        ),
        authorMemberId: 'bob',
        deviceId: 'dev_b',
        payload: {'albumId': 'shared', 'sha256': 'd' * 64, 'layer': 'shared'},
      ),
    );
    await bob.syncNow();
    lan.handleNativeEvent({
      'type': 'lan_envelope',
      'envelope': hub.observedEnvelopes.last.toJson(),
    });
    await pumpEventQueue();
    final afterInvalid = await alice.syncNow();
    expect(alice.mergeEngine.photos.keys, contains('lan-photo-after-invalid'));
    expect(afterInvalid.hasPendingRemoteWork, isFalse);
    expect((await alice.syncNow()).hasPendingRemoteWork, isFalse);
  });
}
