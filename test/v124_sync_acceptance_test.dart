import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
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
    return SyncPullResult(
      envelopes: envelope == null ? [] : [envelope!],
      nextCursor: envelope == null ? null : 'cursor-after-envelope',
      hasMore: false,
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

  test(
    'projection failure does not acknowledge the incoming envelope',
    () async {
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
      final retry = await alice.syncNow();
      expect(receiver.lastCursor, isNot('cursor-after-envelope'));
      expect(projectionApplied, isTrue);
      expect(completedCalls, 1);
      expect(retry.hasPendingRemoteWork, isFalse);
    },
  );
}
