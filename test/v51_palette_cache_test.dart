import 'dart:async';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('palette hydration keeps query snapshots consistent', (
    tester,
  ) async {
    const channel = MethodChannel('couple_photo_prototype/storage');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'write') return true;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    const palette = ExtractedPhotoPalette(
      primaryHex: '#112233',
      secondaryHex: '#445566',
      highlightHex: '#778899',
      isLight: true,
    );
    final first = Completer<ExtractedPhotoPalette>();
    final second = Completer<ExtractedPhotoPalette>();
    final store = AlbumLibraryStore(
      extractPalette: (path) =>
          path == 'assets/first' ? first.future : second.future,
    );
    addTearDown(store.dispose);
    const seed = AlbumModel(
      albumId: 'album',
      title: 'Album',
      date: '',
      subtitle: '',
      coupleLabel: 'A & B',
      coverPhotoId: 'first',
      closingLine: '',
      photos: [
        PhotoItem(
          id: 'first',
          assetPath: 'assets/first',
          timeLabel: '',
          caption: '',
          aspectHint: 'portrait',
        ),
        PhotoItem(
          id: 'second',
          assetPath: 'assets/second',
          timeLabel: '',
          caption: '',
          aspectHint: 'portrait',
        ),
      ],
    );
    var notifications = 0;
    store.addListener(() => notifications++);
    await store.load(initialSeedAlbum: seed);
    expect(notifications, 1);
    store.albums;
    store.albumsForCategory('旅行');
    store.orderedPhotoEntries;

    first.complete(palette);
    await tester.pump();
    expect(notifications, 1);
    final byId = store.albumById('album')!;
    expect(byId.photos.first.isLightTone, isTrue);
    expect(store.albums.single, same(byId));
    expect(store.albumsForCategory('旅行').single, same(byId));
    expect(
      store.orderedPhotoEntries
          .firstWhere((entry) => entry.photo.id == 'first')
          .photo,
      same(byId.photos.first),
    );

    second.complete(palette);
    await tester.pump();
    expect(notifications, 2);
  });
}
