import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const storage = MethodChannel('couple_photo_prototype/storage');
const media = MethodChannel('couple_photo_prototype/media');
const photo = PhotoItem(
  id: 'one',
  assetPath: '/private/shared.jpg',
  timeLabel: '',
  caption: '',
  aspectHint: '',
  isLightTone: true,
);
const album = AlbumModel(
  albumId: 'a',
  title: '',
  date: '',
  subtitle: '',
  coupleLabel: '',
  coverPhotoId: 'one',
  closingLine: '',
  photos: [photo],
);

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late String library;
  late String interactions;
  var failLibrary = false;
  var failInteractions = false;
  setUp(() {
    library = jsonEncode({
      'albums': [album.toJson()],
    });
    interactions = jsonEncode({
      'hearts': {'one': 2, 'two': 3},
      'whispers': {},
    });
    failLibrary = false;
    failInteractions = false;
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = call.arguments as Map?;
      final isLibrary = args?['fileName'] == 'library_state.json';
      if (call.method == 'read') return isLibrary ? library : interactions;
      if (isLibrary ? failLibrary : failInteractions) return false;
      if (isLibrary) {
        library = args!['content'] as String;
      } else {
        interactions = args!['content'] as String;
      }
      return true;
    });
    messenger.setMockMethodCallHandler(media, (_) async => true);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(media, null);
  });

  test(
    'committed deletion is replayed after restart when cleanup was unavailable',
    () async {
      final first = AlbumLibraryStore();
      await first.load();
      await first.deleteAlbum('a', deleteLocalFiles: false);
      final state = MemoryInteractionStore();
      await state.load();
      final reopened = AlbumLibraryStore();
      reopened.attachInteractionCleanup(
        (ids) => state.removePhotoInteractions(ids),
      );
      await reopened.load();
      await reopened.retryPendingDeletion();
      expect(state.extraHeartsFor('one'), 0);
      first.dispose();
      reopened.dispose();
      state.dispose();
    },
  );

  test(
    'shared path retains the first id until the last reference is deleted',
    () async {
      final other = photo.copyWith(id: 'two');
      library = jsonEncode({
        'albums': [
          album.toJson(),
          album.copyWith(albumId: 'b', photos: [other]).toJson(),
        ],
      });
      final state = MemoryInteractionStore();
      await state.load();
      final store = AlbumLibraryStore(
        onPhotosDeletedCommitted: (ids) => state.removePhotoInteractions(ids),
      );
      await store.load();
      await store.deleteAlbum('a', deleteLocalFiles: false);
      expect(state.extraHeartsFor('one'), 2);
      await store.deleteAlbum('b', deleteLocalFiles: false);
      expect(state.extraHeartsFor('one'), 0);
      expect(state.extraHeartsFor('two'), 0);
      store.dispose();
      state.dispose();
    },
  );

  test('failed library write never clears interaction data', () async {
    final state = MemoryInteractionStore();
    await state.load();
    final store = AlbumLibraryStore(
      onPhotosDeletedCommitted: (ids) => state.removePhotoInteractions(ids),
    );
    await store.load();
    failLibrary = true;
    await expectLater(
      store.deleteAlbum('a', deleteLocalFiles: false),
      throwsA(isA<AlbumDeletionException>()),
    );
    expect(state.extraHeartsFor('one'), 2);
    failLibrary = false;
    store.dispose();
    state.dispose();
  });

  test(
    'failed interaction snapshot keeps the journal for a restart retry',
    () async {
      final state = MemoryInteractionStore();
      final store = AlbumLibraryStore();
      store.attachDurableInteractionCleanup(
        state.removePhotoInteractionsDurably,
      );
      await Future.wait([store.load(), state.load()]);
      failInteractions = true;
      await expectLater(
        store.deleteAlbum('a', deleteLocalFiles: false),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            true,
          ),
        ),
      );
      expect((jsonDecode(interactions) as Map)['hearts']['one'], 2);
      expect(
        (jsonDecode(library) as Map)['pendingInteractionCleanups'],
        isNotEmpty,
      );
      failInteractions = false;
      final recoveredState = MemoryInteractionStore();
      final recovered = AlbumLibraryStore();
      recovered.attachDurableInteractionCleanup(
        recoveredState.removePhotoInteractionsDurably,
      );
      await Future.wait([recovered.load(), recoveredState.load()]);
      await recovered.retryPendingDeletion();
      expect((jsonDecode(interactions) as Map)['hearts']['one'], isNull);
      expect(
        (jsonDecode(library) as Map)['pendingInteractionCleanups'],
        isEmpty,
      );
      recovered.dispose();
      recoveredState.dispose();
      store.dispose();
      state.dispose();
    },
  );

  test(
    'shared path journal survives restart before the last removal',
    () async {
      final other = photo.copyWith(id: 'two');
      library = jsonEncode({
        'albums': [
          album.toJson(),
          album.copyWith(albumId: 'b', photos: [other]).toJson(),
        ],
      });
      final firstState = MemoryInteractionStore();
      final first = AlbumLibraryStore();
      first.attachDurableInteractionCleanup(
        firstState.removePhotoInteractionsDurably,
      );
      await Future.wait([first.load(), firstState.load()]);
      await first.deleteAlbum('a', deleteLocalFiles: false);
      expect(firstState.extraHeartsFor('one'), 2);
      final nextState = MemoryInteractionStore();
      final next = AlbumLibraryStore();
      next.attachDurableInteractionCleanup(
        nextState.removePhotoInteractionsDurably,
      );
      await Future.wait([next.load(), nextState.load()]);
      await next.deleteAlbum('b', deleteLocalFiles: false);
      expect(nextState.extraHeartsFor('one'), 0);
      expect(nextState.extraHeartsFor('two'), 0);
      next.dispose();
      nextState.dispose();
      first.dispose();
      firstState.dispose();
    },
  );
  test(
    'concurrent cleanup retries serialize and protect references in flight',
    () async {
      final started = Completer<void>();
      final finish = Completer<void>();
      var calls = 0;
      final store = AlbumLibraryStore();
      store.attachDurableInteractionCleanup((ids) async {
        calls++;
        started.complete();
        await finish.future;
      });
      await store.load();
      final deleting = store.deleteAlbum('a', deleteLocalFiles: false);
      await started.future;
      final retry = store.retryPendingDeletion();
      final created = store.createAlbum(
        title: 'new',
        initialPhotos: [photo.copyWith(id: 'two')],
      );
      expect(created.photos, isEmpty);
      finish.complete();
      await Future.wait([deleting, retry]);
      expect(calls, 1);
      expect(
        (jsonDecode(library) as Map)['pendingInteractionCleanups'],
        isEmpty,
      );
      store.dispose();
    },
  );
}
