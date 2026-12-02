import 'dart:convert';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/album_repository.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const storage = MethodChannel('couple_photo_prototype/storage');
const media = MethodChannel('couple_photo_prototype/media');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(media, null);
  });

  test(
    'V4 snapshot preserves photos without inventing an anniversary',
    () async {
      final seed = await const AlbumRepository().loadSeasideAlbum();
      final snapshot = jsonEncode({
        'albums': [seed.toJson()],
      });
      final first = seed.photos.first;
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method != 'read') return true;
        if (call.arguments != null) return snapshot;
        return jsonEncode({
          'hearts': {first.id: 3},
          'whispers': {
            first.id: [
              {
                'author': 'A',
                'text': 'A preserved note',
                'timeLabel': '12:00',
                'isUserCreated': true,
              },
            ],
          },
        });
      });
      final store = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      await store.load();
      await interactions.load();
      expect(store.anniversaryDate, isEmpty);
      expect(store.togetherDays, isNull);
      expect(store.albums.single.photos.length, seed.photos.length);
      expect(interactions.extraHeartsFor(first.id), 3);
      expect(interactions.whispersFor(first).last.text, 'A preserved note');
      interactions.dispose();
      store.dispose();
    },
  );

  test(
    'batch deletion snapshots every album and recovers cleanup on restart',
    () async {
      final seed = await const AlbumRepository().loadSeasideAlbum();
      final first = seed.photos.first.copyWith(
        id: 'first',
        assetPath: '/private/user_photos/first.jpg',
        isLightTone: true,
      );
      final second = seed.photos.first.copyWith(
        id: 'second',
        assetPath: '/private/user_photos/second.jpg',
        isLightTone: true,
      );
      final a = seed.copyWith(
        albumId: 'a',
        photos: [first],
        coverPhotoId: first.id,
      );
      final b = seed.copyWith(
        albumId: 'b',
        photos: [second],
        coverPhotoId: second.id,
      );
      String disk = jsonEncode({
        'albums': [a.toJson(), b.toJson()],
      });
      var failCleanup = true;
      final deleted = <String>[];
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'read') return disk;
        disk = (call.arguments as Map)['content'] as String;
        return true;
      });
      messenger.setMockMethodCallHandler(media, (call) async {
        final path = (call.arguments as Map)['path'] as String;
        if (failCleanup && path.endsWith('first.jpg')) return false;
        deleted.add(path);
        return true;
      });
      final store = AlbumLibraryStore();
      await store.load();
      await expectLater(
        store.deletePhotoBatch({
          'a': ['first'],
          'b': ['second'],
        }),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            true,
          ),
        ),
      );
      final snapshot = jsonDecode(disk) as Map<String, dynamic>;
      expect(
        (snapshot['albums'] as List).every(
          (a) => (a['photos'] as List).isEmpty,
        ),
        isTrue,
      );
      expect(snapshot['pendingFileDeletions'], [
        '/private/user_photos/first.jpg',
      ]);
      expect(deleted, ['/private/user_photos/second.jpg']);
      failCleanup = false;
      final reopened = AlbumLibraryStore();
      await reopened.load();
      await reopened.retryPendingDeletion();
      expect(deleted, contains('/private/user_photos/first.jpg'));
      await reopened.flush();
      expect((jsonDecode(disk) as Map)['pendingFileDeletions'], isEmpty);
      reopened.dispose();
      store.dispose();
    },
  );

  test('civil dates ignore daylight saving and reject invalid dates', () {
    expect(
      AlbumLibraryStore.civilDayCount('2024.03.09', DateTime(2024, 3, 11)),
      3,
    );
    expect(
      AlbumLibraryStore.civilDayCount('2023.02.29', DateTime(2024)),
      isNull,
    );
    expect(
      AlbumLibraryStore.civilDayCount('2024.02.29', DateTime(2024, 3, 1)),
      2,
    );
    final store = AlbumLibraryStore();
    store.updateCoupleProfile(anniversaryDate: '2024.02.29');
    expect(store.nextMilestoneSummaryOn(DateTime(2025, 2, 27)), '距 1 周年还有 1 天');
    expect(
      () => store.updateCoupleProfile(anniversaryDate: '2023.02.29'),
      throwsFormatException,
    );
    expect(store.anniversaryDate, '2024.02.29');
    store.dispose();
  });

  test('failed batch snapshot leaves files and durable data intact', () async {
    final seed = await const AlbumRepository().loadSeasideAlbum();
    final photo = seed.photos.first.copyWith(
      id: 'p',
      assetPath: '/private/user_photos/p.jpg',
      isLightTone: true,
    );
    final a = seed.copyWith(albumId: 'a', photos: [photo]);
    final original = jsonEncode({
      'albums': [a.toJson()],
    });
    var disk = original;
    var deletes = 0;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'read') return disk;
      return false;
    });
    messenger.setMockMethodCallHandler(media, (call) async {
      deletes++;
      return true;
    });
    final store = AlbumLibraryStore();
    await store.load();
    await expectLater(
      store.deletePhotoBatch({
        'a': ['p'],
      }),
      throwsA(
        isA<AlbumDeletionException>().having(
          (e) => e.committed,
          'committed',
          false,
        ),
      ),
    );
    expect(deletes, 0);
    expect(disk, original);
    final reopened = AlbumLibraryStore();
    await reopened.load();
    expect(reopened.albumById('a')!.photos.single.id, 'p');
    reopened.dispose();
    store.dispose();
  });

  test('batch validates all albums and protects shared files', () async {
    final seed = await const AlbumRepository().loadSeasideAlbum();
    final photo = seed.photos.first.copyWith(
      id: 'p',
      assetPath: '/private/user_photos/shared.jpg',
      isLightTone: true,
    );
    final a = seed.copyWith(albumId: 'a', photos: [photo]);
    final b = seed.copyWith(albumId: 'b', photos: [photo]);
    var disk = jsonEncode({
      'albums': [a.toJson(), b.toJson()],
    });
    var deletes = 0;
    var writes = 0;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'read') return disk;
      writes++;
      disk = (call.arguments as Map)['content'] as String;
      return true;
    });
    messenger.setMockMethodCallHandler(media, (call) async {
      deletes++;
      return true;
    });
    final store = AlbumLibraryStore();
    await store.load();
    await expectLater(
      store.deletePhotoBatch({
        'a': ['p'],
        'missing': ['p'],
      }),
      throwsArgumentError,
    );
    expect(store.albumById('a')!.photos, hasLength(1));
    expect(writes, 0);
    await store.deletePhotoBatch({
      'a': ['p'],
    });
    expect(deletes, 0);
    expect(store.albumById('b')!.photos, hasLength(1));
    expect((jsonDecode(disk) as Map)['pendingFileDeletions'], isEmpty);
    final before = writes;
    await store.deletePhotoBatch({});
    await store.retryPendingDeletion();
    expect(writes, before);
    store.dispose();
  });
}
