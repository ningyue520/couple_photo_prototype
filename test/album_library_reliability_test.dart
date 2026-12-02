import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';

const storage = MethodChannel('couple_photo_prototype/storage');
const media = MethodChannel('couple_photo_prototype/media');
const photo = PhotoItem(
  id: 'p',
  assetPath: '/private/p.jpg',
  timeLabel: '12:00',
  caption: 'old',
  aspectHint: 'portrait',
);
const seed = AlbumModel(
  albumId: 'a',
  title: 'old',
  date: '2026.01.01',
  subtitle: '',
  coupleLabel: 'A',
  coverPhotoId: 'p',
  closingLine: '',
  photos: [photo],
);
const palette = ExtractedPhotoPalette(
  primaryHex: '#111111',
  secondaryHex: '#222222',
  highlightHex: '#333333',
  isLight: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() async {
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(media, null);
  });

  test(
    'restored palettes skip decoding and incomplete legacy palettes are filled',
    () async {
      final savedPhoto = photo.copyWith(
        primaryAuraHex: '#314454',
        secondaryAuraHex: '#4F3733',
        highlightAuraHex: '#E2B887',
        isLightTone: true,
      );
      final legacyJson = savedPhoto.toJson()
        ..['id'] = 'legacy'
        ..['assetPath'] = '/private/legacy.png'
        ..remove('highlightAuraHex');
      final snapshot = seed.toJson()
        ..['photos'] = [savedPhoto.toJson(), legacyJson];
      messenger.setMockMethodCallHandler(storage, (call) async {
        return call.method == 'read'
            ? jsonEncode({
                'albums': [snapshot],
              })
            : true;
      });
      final decoded = <String>[];
      final store = AlbumLibraryStore(
        extractPalette: (path) async {
          decoded.add(path);
          return palette;
        },
      );
      addTearDown(store.dispose);
      await store.load();
      await Future<void>.delayed(Duration.zero);

      expect(decoded, ['/private/legacy.png']);
      final photos = store.albums.single.photos;
      expect(photos.first.highlightAuraHex, '#E2B887');
      expect(photos.last.highlightAuraHex, '#333333');
      await store.flush();
    },
  );

  test('failed reads and malformed state are retryable without writes', () async {
    var attempts = 0;
    var writes = 0;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'write') {
        writes++;
        return true;
      }
      attempts++;
      if (attempts == 1) throw PlatformException(code: 'io');
      if (attempts == 2) {
        return '{"categories":["new"],"albums":[{"albumId":"ok"}, {"albumId":3}]}';
      }
      return jsonEncode({
        'categories': ['saved'],
        'albums': [seed.toJson()],
      });
    });
    final store = AlbumLibraryStore(extractPalette: (_) async => palette);
    await expectLater(
      store.load(initialSeedAlbum: seed),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(store.load(initialSeedAlbum: seed), throwsA(anything));
    expect(store.categories, AlbumLibraryStore.defaultCategories);
    expect(store.albums, isEmpty);
    expect(writes, 0);
    await store.load(initialSeedAlbum: seed);
    expect(store.categories, ['saved']);
    expect(store.albums.single.albumId, 'a');
    store.dispose();
  });

  test(
    'palette completion merges with current edits and ignores deleted albums',
    () async {
      final extraction = Completer<ExtractedPhotoPalette>();
      messenger.setMockMethodCallHandler(
        storage,
        (call) async => call.method == 'read' ? null : true,
      );
      final store = AlbumLibraryStore(extractPalette: (_) => extraction.future);
      await store.load(initialSeedAlbum: seed);
      store.updateAlbum(albumId: 'a', title: 'new');
      store.updatePhotoMeta(albumId: 'a', photoId: 'p', caption: 'new caption');
      extraction.complete(palette);
      await Future<void>.delayed(Duration.zero);
      expect(store.albumById('a')!.title, 'new');
      expect(store.albumById('a')!.photos.single.caption, 'new caption');
      expect(store.albumById('a')!.photos.single.primaryAuraHex, '#111111');
      await store.deleteAlbum('a', deleteLocalFiles: false);
      store.dispose();
    },
  );

  test(
    'deletion waits for persistence, respects shared paths and retries cleanup',
    () async {
      var writeOk = false;
      var deleteOk = false;
      var deletions = 0;
      messenger.setMockMethodCallHandler(
        storage,
        (call) async => call.method == 'read' ? null : writeOk,
      );
      messenger.setMockMethodCallHandler(media, (call) async {
        deletions++;
        return deleteOk;
      });
      final store = AlbumLibraryStore(extractPalette: (_) async => palette);
      await store.load(initialSeedAlbum: seed);
      await expectLater(
        store.deletePhotos(albumId: 'a', photoIds: ['p']),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            false,
          ),
        ),
      );
      expect(deletions, 0);
      writeOk = true;
      await expectLater(store.flush(), throwsStateError);
      expect(deletions, 1);
      deleteOk = true;
      await store.flush();
      expect(deletions, 2);
      store.dispose();
    },
  );
  test(
    'failed load blocks automatic writes until explicit retry succeeds',
    () async {
      var reads = 0;
      var writes = 0;
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'write') {
          writes++;
          return true;
        }
        reads++;
        if (reads == 1) throw PlatformException(code: 'io');
        return jsonEncode({
          'albums': [seed.toJson()],
        });
      });
      final store = AlbumLibraryStore(extractPalette: (_) async => palette);
      await expectLater(
        store.load(initialSeedAlbum: seed),
        throwsA(isA<PlatformException>()),
      );
      store.addCategory('local');
      await expectLater(store.flush(), throwsStateError);
      expect(reads, 1);
      expect(writes, 0);
      await store.load();
      await store.flush();
      expect(reads, 2);
      expect(writes, 1);
      store.dispose();
    },
  );

  test('deleting a shared path does not remove the remaining photo', () async {
    var deletions = 0;
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method == 'read' ? null : true,
    );
    messenger.setMockMethodCallHandler(media, (call) async {
      deletions++;
      return true;
    });
    final store = AlbumLibraryStore(extractPalette: (_) async => palette);
    await store.load(initialSeedAlbum: seed);
    store.createAlbum(
      title: 'another',
      initialPhotos: [photo.copyWith(id: 'other')],
    );
    await store.deletePhotos(albumId: 'a', photoIds: ['p']);
    expect(deletions, 0);
    expect(
      store.albums.expand((album) => album.photos).single.assetPath,
      photo.assetPath,
    );
    store.dispose();
  });

  test('a deleted album is not restored by a delayed palette result', () async {
    final extraction = Completer<ExtractedPhotoPalette>();
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method == 'read' ? null : true,
    );
    final store = AlbumLibraryStore(extractPalette: (_) => extraction.future);
    await store.load(initialSeedAlbum: seed);
    await store.deleteAlbum('a', deleteLocalFiles: false);
    extraction.complete(palette);
    await Future<void>.delayed(Duration.zero);
    expect(store.albums, isEmpty);
    store.dispose();
  });
  test(
    'cleanup begins only after durable write and reports committed failure',
    () async {
      final write = Completer<bool>();
      var deletes = 0;
      messenger.setMockMethodCallHandler(
        storage,
        (call) async => call.method == 'read' ? null : write.future,
      );
      messenger.setMockMethodCallHandler(media, (call) async {
        deletes++;
        return false;
      });
      final store = AlbumLibraryStore(extractPalette: (_) async => palette);
      await store.load(initialSeedAlbum: seed);
      final deletion = store.deleteAlbum('a');
      await Future<void>.delayed(Duration.zero);
      expect(deletes, 0);
      write.complete(true);
      await expectLater(
        deletion,
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            true,
          ),
        ),
      );
      expect(deletes, 1);
      messenger.setMockMethodCallHandler(media, (call) async {
        deletes++;
        return true;
      });
      await store.retryPendingDeletion();
      expect(deletes, 2);
      store.dispose();
    },
  );
}
