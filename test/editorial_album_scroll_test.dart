import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  testWidgets(
    'large editorial albums build photo cards as they scroll into range',
    (tester) async {
      tester.view.physicalSize = const Size(390, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final path = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'editorial_album_',
        );
        addTearDown(() => directory.delete(recursive: true));
        return writeTempTestPhoto(directory);
      }))!;
      final album = AlbumModel(
        albumId: 'large_album',
        title: 'Large album',
        date: '2026.12.03',
        subtitle: '',
        coupleLabel: 'A & B',
        coverPhotoId: 'photo_0',
        closingLine: 'End of the album',
        photos: List<PhotoItem>.generate(1000, (index) {
          return PhotoItem(
            id: 'photo_$index',
            assetPath: path,
            timeLabel: '12:00',
            caption: 'Photo caption $index',
            aspectHint: index.isEven ? 'landscape' : 'portrait',
            chapterTag: switch (index) {
              0 || 2 => 'First chapter',
              3 => 'Second chapter',
              _ => '',
            },
            isLightTone: false,
          );
        }),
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
      await tester.pump();

      final cards = find.byType(GalleryPhotoCard, skipOffstage: false);
      expect(cards.evaluate().length, inInclusiveRange(1, 19));
      expect(find.text('First chapter'), findsOneWidget);
      expect(find.text('Photo caption 12'), findsNothing);

      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Photo caption 2'),
        240,
        scrollable: scrollable,
      );
      expect(find.text('First chapter'), findsNothing);

      await tester.scrollUntilVisible(
        find.text('Second chapter'),
        240,
        scrollable: scrollable,
      );
      expect(find.text('Second chapter'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Photo caption 12'),
        500,
        scrollable: scrollable,
      );
      expect(find.text('Photo caption 12'), findsOneWidget);
      expect(find.text('Photo caption 0'), findsNothing);
      expect(cards.evaluate().length, inInclusiveRange(1, 19));
    },
  );
}
