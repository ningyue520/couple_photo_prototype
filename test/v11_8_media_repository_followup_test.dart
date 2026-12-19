import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/couple_space_model.dart';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/mock_sync_transport.dart';

class FlakyLan extends MockDualDeviceTransport {
  FlakyLan({required super.hub, required super.deviceId});
  var uploadAttempts = 0;
  var failUploads = true;
  Completer<void>? uploadStarted;
  Completer<void>? releaseUpload;

  @override
  SyncTransportKind get kind => SyncTransportKind.lan;

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    uploadAttempts++;
    final release = releaseUpload;
    if (release != null) {
      releaseUpload = null;
      uploadStarted?.complete();
      await release.future;
    }
    if (failUploads) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'temporary_upload_failure',
      );
    }
    return super.uploadBlob(
      blobHash: blobHash,
      tier: tier,
      encryptedBytes: encryptedBytes,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final switchWhileRetryPending in [false, true]) {
    test(
      switchWhileRetryPending
          ? 'A repository switch drains queued media after a prior upload ends'
          : 'Transient upload recovers in session and a new repository receives media',
      () async {
        final alice = CoupleSpaceStore(
          initialMemberId: 'member_alice',
          initialDeviceId: 'device_alice',
        );
        final bob = CoupleSpaceStore(
          initialMemberId: 'member_bob',
          initialDeviceId: 'device_bob',
        );
        final invite = await alice.createWaxPairingInvite(
          customSpaceId: 'space_retry_review',
        );
        await bob.acceptWaxPairingInvite(invite);
        alice.completePairingWithPartner(
          partnerMemberId: bob.myMemberId,
          partnerDisplayName: 'Bob',
          partnerDeviceId: bob.myDeviceId,
          partnerPublicKeyB64: bob.myPublicKeyB64,
        );
        final hub = MockSyncRelayHub();
        final lan = FlakyLan(hub: hub, deviceId: alice.myDeviceId);
        await alice.connectTransport(
          lan,
          configOverride: SyncTransportConfig(
            spaceId: alice.space.spaceId,
            memberId: alice.myMemberId,
            deviceId: alice.myDeviceId,
lanHost:'192.168.0.2',lanPort:8123,
          ),
        );
        final library = AlbumLibraryStore(useDetailedStorage: false);
        await library.load();
        final bridge = CoupleLibraryBridge(
          libraryStore: library,
          coupleSpaceStore: alice,
        );
        const channel = MethodChannel('couple_photo_prototype/couple_sync');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        String? restoredJson;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'loadCoupleSpaceSnapshot') {
            return {'exists': restoredJson != null, 'json': restoredJson};
          }
          if (call.method == 'loadSpaceMasterKey') return {'hasKey': true};
          if (call.method == 'saveCoupleSpaceSnapshot') return {'ok': true};
          if (call.method == 'buildSyncMediaBytes') {
            return {
              'ok': true,
              'bytes': Uint8List.fromList([11, 22, 33]),
            };
          }
          if (call.method == 'encryptChunk') {
            return {
              'chunk': Uint8List.fromList(List<int>.generate(40, (i) => i + 1)),
            };
          }
          throw MissingPluginException();
        });
        addTearDown(() async {
          bridge.dispose();
          library.dispose();
          await alice.disconnectTransport(disposeTransport: true);
          alice.dispose();
          bob.dispose();
          messenger.setMockMethodCallHandler(channel, null);
        });
        final directory = await Directory.systemTemp.createTemp('v124-recovery-');
        addTearDown(() => directory.delete(recursive: true));
        final source = File('${directory.path}/photo.jpg');
        final bytes = Uint8List.fromList([11, 22, 33]);
        await source.writeAsBytes(bytes);
        library.createAlbum(
          title: 'Album under test',
          initialPhotos: [
            PhotoItem(
              id: 'photo_lan_retry',
              assetPath: source.path,
              timeLabel: '00:00',
              dateLabel: '2026.12.08',
              caption: 'sample',
              aspectHint: 'portrait',
              location: '',
              createdAtMs: 1796688000000,
              takenAtMs: 1796688000000,
              sha256: SyncCryptoHelper.sha256BytesHex(bytes),
            ),
          ],
        );
        await bridge.flushPendingBridgeTasks();
await Future<void>.delayed(Duration.zero);
final attempts = lan.uploadAttempts;

        expect(attempts, greaterThan(0));
        expect(
          alice.mergeEngine.photos['photo_lan_retry']?.thumbBlobHash ?? '',
          isEmpty,
        );
        expect(bridge.pendingPhotoMediaUploadCount, greaterThan(0));
        expect(hub.storedBlobKeys, isEmpty);
        final snapshot = alice.exportPersistenceSnapshot();
        final restarted = CoupleSpaceStore(
          initialMemberId: 'member_alice',
          initialDeviceId: 'device_alice',
        );
        restoredJson = jsonEncode(snapshot);
        await restarted.load();
        expect(restarted.hasActiveSpaceKey, isTrue);
        final recovered = CoupleLibraryBridge(
          libraryStore: library,
          coupleSpaceStore: restarted,
        );
        try {
          final items = recovered.transferQueueListenable.value.items;
          expect(items, isNotEmpty);
          final key = items.first.itemKey;
          expect(recovered.isRecoveredUpload(key), isTrue);
          if (switchWhileRetryPending) {
            expect(await recovered.cancelRecoveredUpload(key), isTrue);
            expect(recovered.isRecoveredUpload(key), isFalse);
            expect(await recovered.retryTransferQueueItem(key), isFalse);
            final after = restarted.exportPersistenceSnapshot();
            expect((after['bridgeState'] as Map)['cancelledUploads'], contains(key));
          } else {
            final recoveryLan = FlakyLan(hub: MockSyncRelayHub(), deviceId: restarted.myDeviceId)
              ..failUploads = false;
            final connected = await restarted.connectTransport(recoveryLan, configOverride: SyncTransportConfig(
              spaceId: restarted.space.spaceId, memberId: restarted.myMemberId,
              deviceId: restarted.myDeviceId, lanHost: '192.168.0.2', lanPort: 8123,
            ));
            expect(connected, isTrue);
            expect(recovered.isRecoveredUpload(key), isTrue);
            await source.writeAsBytes([99]);
            expect(await recovered.retryTransferQueueItem(key), isFalse);
            expect(recoveryLan.uploadAttempts, 0);
            expect(recovered.transferQueueListenable.value.items.first.lastErrorMessage,
                contains('文件或连接已变化'));
            await source.writeAsBytes(bytes);
            expect(await recovered.retryTransferQueueItem(key), isTrue);
            expect(recoveryLan.uploadAttempts, 1);
            await restarted.disconnectTransport(disposeTransport: true);
          }
        } finally {
          recovered.dispose();
          restarted.dispose();
        }
        lan.failUploads = false;
        final blockedUpload = Completer<void>();
        addTearDown(() {
          if (!blockedUpload.isCompleted) blockedUpload.complete();
        });
        if (switchWhileRetryPending) {
          final started = Completer<void>();
          lan.uploadStarted = started;
          lan.releaseUpload = blockedUpload;
          unawaited(bridge.retryPendingPhotoMediaUploads());
          await started.future.timeout(const Duration(seconds: 5));
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 1400));
          expect(lan.uploadAttempts, greaterThan(attempts));
          expect(hub.storedBlobKeys, isNotEmpty);
        }

        final nextHub = MockSyncRelayHub();
        final nextLan = FlakyLan(hub: nextHub, deviceId: alice.myDeviceId)
          ..failUploads = false;
        expect(
          await alice.connectTransport(
            nextLan,
            configOverride: SyncTransportConfig(
              spaceId: alice.space.spaceId,
              memberId: alice.myMemberId,
              deviceId: alice.myDeviceId,
lanHost:'192.168.0.3',lanPort:8123,
            ),
          ),
          isTrue,
        );

        final replacementRetry = bridge.retryPendingPhotoMediaUploads();
        if (!blockedUpload.isCompleted) blockedUpload.complete();
        await replacementRetry;
        expect(nextLan.uploadAttempts, greaterThan(0));
        expect(nextHub.storedBlobKeys, isNotEmpty);
      },
    );
  }
}
