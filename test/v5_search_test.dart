import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _storage = MethodChannel('couple_photo_prototype/storage');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUp(() {
    messenger.setMockMethodCallHandler(
      _storage,
      (call) async => call.method == 'read' ? null : true,
    );
  });
  tearDown(() => messenger.setMockMethodCallHandler(_storage, null));

  test(
    'search reuses sorted entries and reads notes only when needed',
    () async {
      const album = AlbumModel(
        albumId: 'album',
        title: 'Archive',
        date: '2026.12.02',
        subtitle: '',
        coupleLabel: '',
        coverPhotoId: 'older',
        closingLine: '',
        photos: [
          PhotoItem(
            id: 'older',
            assetPath: 'assets/a.jpg',
            caption: 'Seaside',
            timeLabel: '12:00',
            aspectHint: 'landscape',
            createdAtMs: 1,
            isLightTone: true,
          ),
          PhotoItem(
            id: 'newer',
            assetPath: 'assets/b.jpg',
            caption: 'Gallery',
            timeLabel: '13:00',
            aspectHint: 'landscape',
            createdAtMs: 2,
            isLightTone: true,
          ),
        ],
      );
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load(initialSeedAlbum: album);

      final ordered = store.orderedPhotoEntries;
      final readNotes = <String>[];
      final matches = store.searchPhotos(
        ' SEASIDE ',
        userWhispersFor: (photo) {
          readNotes.add(photo.id);
          return [
            const WhisperNote(author: 'A', text: 'Seaside', timeLabel: '12:00'),
          ];
        },
      );
      expect(readNotes, ['newer']);
      expect(matches.map((hit) => hit.entry.photo.id), ['newer', 'older']);
      expect(store.orderedPhotoEntries, same(ordered));
      expect(store.allPhotoEntries(), same(ordered));
      expect(() => store.allPhotoEntries().clear(), throwsUnsupportedError);
      expect(store.orderedPhotoEntries, hasLength(2));

      store.updatePhotoMeta(
        albumId: album.albumId,
        photoId: 'older',
        caption: 'River',
      );
      expect(store.orderedPhotoEntries, isNot(same(ordered)));
      expect(store.searchPhotos('river').single.entry.photo.id, 'older');
      await store.flush();
    },
  );
}
