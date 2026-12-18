import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/favorite_photo_query.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('couple_photo_prototype/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method == 'read' ? null : true,
    );
  });
  tearDown(() => messenger.setMockMethodCallHandler(storage, null));

  PhotoItem photo(String id, [String? path]) => PhotoItem(
    id: id,
    assetPath: path ?? '/user_photos/$id.jpg',
    aspectHint: 'portrait',
    timeLabel: '',
    caption: '',
    location: '',
  );

  test('solo favorites update without treating whispers as hearts', () async {
    final library = AlbumLibraryStore(useDetailedStorage: false);
    final interactions = MemoryInteractionStore(useDetailedStorage: false);
    final space = CoupleSpaceStore(initialMemberId: 'me');
    final query = FavoritePhotoQuery(
      library: library,
      interactions: interactions,
      space: space,
    );
    addTearDown(() {
      query.dispose();
      library.dispose();
      interactions.dispose();
      space.dispose();
    });
    expect(query.snapshot.status, FavoriteQueryStatus.loading);
    await library.load();
    await space.load();
    await query.initialize();
    library.createAlbum(
      title: 'album',
      initialPhotos: [
        photo('liked'),
        photo('heart'),
        photo('note'),
        photo('vault', '/private_vault/photo.wyv'),
      ],
    );
    var notifications = 0;
    query.addListener(() => notifications++);
    interactions.setFavorite('liked', true);
    interactions.addHearts('heart');
    interactions.addWhisper(photoId: 'note', author: 'me', text: 'note');
    interactions.setFavorite('vault', true);
    expect(query.snapshot.status, FavoriteQueryStatus.solo);
    expect(query.snapshot.personal.map((e) => e.photo.id).toSet(), {
      'liked',
      'heart',
    });
    expect(query.snapshot.mutual, isEmpty);
    expect(notifications, greaterThanOrEqualTo(3));
    interactions.setFavorite('liked', false);
    expect(
      query.snapshot.personal.map((e) => e.photo.id),
      isNot(contains('liked')),
    );
  });

  test(
    'mutual favorites require the active members, shared record and visibility',
    () async {
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      final me = CoupleSpaceStore(
        initialMemberId: 'member_a',
        initialDeviceId: 'device_a',
      );
      final peer = CoupleSpaceStore(
        initialMemberId: 'member_b',
        initialDeviceId: 'device_b',
      );
      final query = FavoritePhotoQuery(
        library: library,
        interactions: interactions,
        space: me,
      );
      addTearDown(() {
        query.dispose();
        library.dispose();
        interactions.dispose();
        me.dispose();
        peer.dispose();
      });
      await library.load();
      await me.load();
      await peer.load();
      await query.initialize();
      final album = library.createAlbum(
        title: 'album',
        initialPhotos: [photo('shared'), photo('one'), photo('hidden')],
      );
      final invite = await me.createWaxPairingInvite(
        customSpaceId: 'favorites_test',
      );
      await peer.acceptWaxPairingInvite(invite, myDisplayName: 'peer');
      me.completePairingWithPartner(
        partnerMemberId: peer.myMemberId,
        partnerDisplayName: 'peer',
        partnerDeviceId: peer.myDeviceId,
        partnerPublicKeyB64: peer.myPublicKeyB64,
      );
      var clock = 0;
      void apply(
        SyncOpType type,
        String id,
        String author,
        Map<String, Object?> data,
      ) {
        final seq = ++clock;
        me.mergeEngine.applyOp(
          SyncOp(
            opId: 'favorite_op_$seq',
            spaceId: me.space.spaceId,
            authorMemberId: author,
            deviceId: 'device_$author',
            hlc: HlcTimestamp(
              physicalMs: 1760000000000 + seq,
              logicalCounter: 0,
              deviceId: 'device_$author',
            ),
            type: type,
            entityId: id,
            payload: {'albumId': album.albumId, ...data},
          ),
        );
      }

      for (final id in ['shared', 'one', 'hidden']) {
        apply(SyncOpType.photoUpsert, id, me.myMemberId, {'photoId': id});
        apply(SyncOpType.dualHeartToggle, id, me.myMemberId, {
          'memberId': me.myMemberId,
          'liked': true,
        });
      }
      for (final id in ['shared', 'hidden']) {
        apply(SyncOpType.dualHeartToggle, id, peer.myMemberId, {
          'memberId': peer.myMemberId,
          'liked': true,
        });
      }
      interactions.setFavorite('hidden', true);
      expect(query.snapshot.status, FavoriteQueryStatus.paired);
      expect(query.snapshot.mutual.map((e) => e.photo.id).toSet(), {
        'shared',
        'hidden',
      });
      await me.hidePhotoForMeOnly(photoId: 'hidden');
      expect(query.snapshot.mutual.map((e) => e.photo.id), ['shared']);
      expect(query.snapshot.personal, isEmpty);
      apply(SyncOpType.dualHeartToggle, 'shared', peer.myMemberId, {
        'memberId': peer.myMemberId,
        'liked': false,
      });
      expect(query.snapshot.mutual, isEmpty);
    },
  );

  test(
    'failed interaction read returns unavailable rather than empty results',
    () async {
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'read') throw PlatformException(code: 'io_error');
        return true;
      });
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      final space = CoupleSpaceStore(initialMemberId: 'me');
      final query = FavoritePhotoQuery(
        library: library,
        interactions: interactions,
        space: space,
      );
      addTearDown(() {
        query.dispose();
        library.dispose();
        interactions.dispose();
        space.dispose();
      });
      await query.initialize();
      expect(query.snapshot.status, FavoriteQueryStatus.unavailable);
      expect(query.snapshot.personal, isEmpty);
    },
  );
}
