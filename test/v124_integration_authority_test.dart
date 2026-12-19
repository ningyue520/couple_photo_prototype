import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/widgets/private_photo_share_choice.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  const sync = MethodChannel('couple_photo_prototype/couple_sync');
  late AlbumLibraryStore library;
  late CoupleSpaceStore me;
  late CoupleSpaceStore peer;
  late CoupleLibraryBridge bridge;
  late AlbumModel source, target;
  Future<void> prepare() async {
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method == 'read' ? null : true,
    );
    messenger.setMockMethodCallHandler(
      sync,
      (call) async => switch (call.method) {
        'loadSpaceMasterKey' => {'hasKey': true},
        'saveCoupleSpaceSnapshot' => {'ok': true},
        _ => null,
      },
    );
    library = AlbumLibraryStore(useDetailedStorage: false);
    me = CoupleSpaceStore(initialMemberId: 'alice', initialDeviceId: 'a');
    peer = CoupleSpaceStore(initialMemberId: 'bob', initialDeviceId: 'b');
    await library.load();
    await me.load();
    await peer.load();
    final invite = await me.createWaxPairingInvite(customSpaceId: 'review');
    await peer.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
    me.completePairingWithPartner(
      partnerMemberId: peer.myMemberId,
      partnerDisplayName: 'Bob',
      partnerDeviceId: peer.myDeviceId,
      partnerPublicKeyB64: peer.myPublicKeyB64,
    );
    source = library.createAlbum(
      title: 'private',
      initialPhotos: [
        PhotoItem(
          id: 'move',
          assetPath: '/user_photos/move.jpg',
          aspectHint: 'portrait',
          caption: '',
          location: '',
          timeLabel: '11:00',
          sha256: 'd' * 64,
        ),
      ],
    );
    target = library.createAlbum(title: 'shared');
    bridge = CoupleLibraryBridge(
      libraryStore: library,
      coupleSpaceStore: me,
      defaultNewAlbumLayer: SpaceIsolationLayer.personal,
    );
    addTearDown(() {
      bridge.dispose();
      library.dispose();
      me.dispose();
      peer.dispose();
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(sync, null);
    });
    await bridge.setAlbumIsolation(
      albumId: source.albumId,
      layer: SpaceIsolationLayer.personal,
    );
    await bridge.setAlbumIsolation(
      albumId: target.albumId,
      layer: SpaceIsolationLayer.shared,
    );
    await bridge.flushPendingBridgeTasks();
    expect(me.mergeEngine.photoForMedia('move'), isNull);
  }

  void move(AlbumModel from, AlbumModel to) => library.movePhotos(
    fromAlbumId: from.albumId,
    toAlbumId: to.albumId,
    photoIds: ['move'],
  );

  testWidgets(
    'move uses the destination and a revoked device loses publication authority',
    (tester) async {
      await prepare();
      move(source, target);
      await bridge.flushPendingBridgeTasks();
      expect(me.mergeEngine.photoForMedia('move')?.albumId, target.albumId);
      final snapshot = PhotoShareSnapshot(
        library.orderedPhotoEntries.single,
        library,
        me,
      );
      expect(snapshot.stillAllowed, isTrue);
      me.mergeEngine.applyOp(
        SyncOp(
          opId: 'revoke',
          spaceId: me.space.spaceId,
          authorMemberId: me.myMemberId,
          deviceId: 'second',
          hlc: const HlcTimestamp(
            physicalMs: 1799999999000,
            logicalCounter: 1,
            deviceId: 'second',
          ),
          type: SyncOpType.deviceRevoke,
          entityId: me.myDeviceId,
          layer: SpaceIsolationLayer.shared,
          payload: {'targetDeviceId': me.myDeviceId, 'memberId': me.myMemberId},
        ),
      );
      expect(me.isCurrentDeviceRevoked, isTrue);
      expect(snapshot.stillAllowed, isFalse);
    },
  );

  testWidgets(
    'moving back to private before the queued publication cancels it',
    (tester) async {
      await prepare();
      move(source, target);
      move(target, source);
      await bridge.flushPendingBridgeTasks();
      expect(me.mergeEngine.photoForMedia('move'), isNull);
    },
  );
}
