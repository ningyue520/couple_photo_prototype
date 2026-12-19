import 'dart:async';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/mock_sync_transport.dart';

class _BlockingTransport extends MockDualDeviceTransport {
  _BlockingTransport({required super.hub, required super.deviceId});

  final started = Completer<void>();
  final release = Completer<void>();
  int downloads = 0;

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async {
    downloads++;
    if (!started.isCompleted) started.complete();
    await release.future;
    return SyncBlobTransferResult.failure(
      blobHash: blobHash,
      tier: tier,
      errorCode: 'temporary_failure',
      errorMessage: 'temporary failure',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  const sync = MethodChannel('couple_photo_prototype/couple_sync');

  test(
    'disk-checked and ordinary concurrent requests share a download',
    () async {
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'readDetailed') {
          return <String, Object?>{
            'ok': true,
            'exists': false,
            'content': null,
          };
        }
        if (call.method == 'writeDetailed') {
          return <String, Object?>{'ok': true};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(sync, (call) async {
        if (call.method == 'loadSpaceMasterKey') {
          return <String, Object?>{'hasKey': true};
        }
        if (call.method == 'resolveSyncBlobPath') {
          return <String, Object?>{'exists': false};
        }
        if (call.method == 'saveCoupleSpaceSnapshot') {
          return <String, Object?>{'ok': true};
        }
        return null;
      });
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final alice = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'a',
        enableDiskPersistence: false,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'bob',
        initialDeviceId: 'b',
        enableDiskPersistence: false,
      );
      await library.load();
      await alice.load();
      await bob.load();
      final invite = await alice.createWaxPairingInvite(
        customSpaceId: 'space_dedup',
      );
      await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
      alice.completePairingWithPartner(
        partnerMemberId: bob.myMemberId,
        partnerDisplayName: 'Bob',
        partnerDeviceId: bob.myDeviceId,
        partnerPublicKeyB64: bob.myPublicKeyB64,
      );
      final transport = _BlockingTransport(
        hub: MockSyncRelayHub(),
        deviceId: 'a',
      );
      await alice.connectTransport(
        transport,
        configOverride: SyncTransportConfig(
          spaceId: alice.space.spaceId,
          memberId: alice.myMemberId,
          deviceId: 'a',
        ),
      );
      final bridge = CoupleLibraryBridge(
        libraryStore: library,
        coupleSpaceStore: alice,
      );
      final first = bridge.ensureSyncedPhotoBlobLocal(blobKey: 'a' * 64);
      await transport.started.future;
      final second = bridge.ensureSyncedPhotoBlobLocal(
        blobKey: 'a' * 64,
        checkDisk: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(transport.downloads, 1);
      transport.release.complete();
      expect(await first, isNull);
      expect(await second, isNull);
      expect(transport.downloads, 1);
      bridge.dispose();
      alice.dispose();
      bob.dispose();
      library.dispose();
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(sync, null);
    },
  );
}
