import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  testWidgets('evicted seeded thumbnail retains the selected duplicate media', (
    tester,
  ) async {
    const motionEvents = MethodChannel(
      'couple_photo_prototype/motion_player_events',
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(motionEvents, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(motionEvents, null));
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('viewer_seed_'),
    ))!;
    addTearDown(() => dir.delete(recursive: true));
    final oldPath = (await tester.runAsync(
      () => writeTempTestPhoto(dir, fileName: 'old.png'),
    ))!;
    final seedPath = (await tester.runAsync(
      () => writeTempTestPhoto(dir, fileName: 'seed.png'),
    ))!;
    PhotoItem photo(String id, String path) => PhotoItem(
      id: id,
      assetPath: path,
      timeLabel: '',
      caption: '',
      aspectHint: 'portrait',
      paletteVersion: PhotoItem.currentPaletteVersion,
    );
    final photos = [
      photo('same', oldPath),
      for (var i = 1; i < 120; i++) photo('p$i', oldPath),
      photo('same', seedPath),
    ];
    final album = AlbumModel(
      albumId: 'album',
      title: 'Seed',
      date: '',
      subtitle: '',
      coupleLabel: '',
      coverPhotoId: 'same',
      closingLine: '',
      photos: photos,
    );
    final library = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    await tester.runAsync(() => library.load(initialSeedAlbum: album));
    await tester.pumpWidget(
      MaterialApp(
        home: AlbumPage(
          albumId: album.albumId,
          libraryStore: library,
          interactionStore: interactions,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('网格').hitTestable().first);
    await tester.pumpAndSettle();
    final seed = find.byWidgetPredicate(
      (w) => w is GalleryPhotoCard && w.photo.assetPath == seedPath,
    );
    await tester.scrollUntilVisible(
      seed,
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(seed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    final viewer = tester.widget<PhotoViewerPage>(find.byType(PhotoViewerPage));
    final providers = viewer.thumbnailProviders;
    final expected = providers['same'];
    for (var i = 1; i < 110; i++) {
      expect(providers['p$i'], isNotNull);
    }
    expect(providers['same'], expected);
    expect(
      (providers as ViewerThumbnailSource).thumbnailFor(photos.last),
      expected,
    );
    expect(
      (providers as ViewerThumbnailSource).thumbnailFor(photos.first),
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  for (final scenario in [
    'unchanged',
    'path',
    'hash',
    'duplicate',
    'relocated',
  ]) {
    testWidgets('viewer thumbnail matches live media $scenario', (
      tester,
    ) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('viewer_identity_'),
      );
      addTearDown(() => dir!.delete(recursive: true));
      final path = await tester.runAsync(
        () => writeTempTestPhoto(dir!, fileName: 'old.png'),
      );
      final photo = PhotoItem(
        id: 'same',
        assetPath: path!,
        timeLabel: '',
        caption: '',
        aspectHint: 'portrait',
      );
      final replacement = photo.copyWith(
        assetPath: '${dir!.path}/unloaded.png',
      );
      final current = scenario == 'path'
          ? replacement
          : scenario == 'hash'
          ? photo.copyWith(sha256: 'a' * 64)
          : photo;
      AlbumModel album(
        PhotoItem p, {
        String id = 'album',
        List<PhotoItem>? photos,
      }) => AlbumModel(
        albumId: id,
        title: '',
        date: '',
        subtitle: '',
        coupleLabel: '',
        coverPhotoId: 'same',
        closingLine: '',
        photos: photos ?? [p],
      );
      final source = album(photo);
      final live = scenario == 'relocated'
          ? album(replacement, id: 'other')
          : album(current);
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await tester.runAsync(() => library.load(initialSeedAlbum: live));
      final marker = FileImage(File(path));
      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: [
              LibraryPhotoEntry(album: source, photo: photo),
              if (scenario == 'duplicate')
                LibraryPhotoEntry(album: source, photo: replacement),
            ],
            initialIndex: scenario == 'duplicate' ? 1 : 0,
            followRelocatedEntries: scenario == 'relocated',
            interactionStore: interactions,
            libraryStore: library,
            thumbnailProviders: {'same': marker},
          ),
        ),
      );
      final markerImages = find.byWidgetPredicate(
        (w) => w is Image && w.image == marker,
      );
      expect(
        markerImages,
        scenario == 'unchanged' ? findsWidgets : findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }
}
