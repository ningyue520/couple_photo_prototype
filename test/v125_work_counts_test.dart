import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/grid_drag_select_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

class _IdReads {
  int count = 0;
}

class _CountedPhoto extends PhotoItem {
  _CountedPhoto(this.photoId, String path, this.reads)
    : super(
        id: photoId,
        assetPath: path,
        timeLabel: '12:00',
        caption: '',
        aspectHint: 'portrait',
        isLightTone: false,
        paletteVersion: PhotoItem.currentPaletteVersion,
      );

  final String photoId;
  final _IdReads reads;

  @override
  String get id {
    reads.count++;
    return photoId;
  }
}

typedef _WorkSample = ({
  int size,
  int round,
  int gridIdReads,
  int viewerIdReads,
  int orderedKeyCount,
  bool reusesNeighborProvider,
});

Finder _card(String id) => find
    .byWidgetPredicate(
      (widget) =>
          widget is GalleryPhotoCard &&
          widget.photo is _CountedPhoto &&
          (widget.photo as _CountedPhoto).photoId == id,
    )
    .hitTestable();

Future<void> _popPage(WidgetTester tester, Finder page) async {
  Navigator.of(tester.element(page)).pop();
  await tester.pumpAndSettle();
  expect(page, findsNothing);
}

Future<void> _mountAlbum(
  WidgetTester tester,
  AlbumModel album,
  AlbumLibraryStore library,
  MemoryInteractionStore interactions,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => AlbumPage(
                  albumId: album.albumId,
                  libraryStore: library,
                  interactionStore: interactions,
                ),
              ),
            ),
            child: const Text('Open album'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('bounds album viewer work and shares the visible grid decode', (
    tester,
  ) async {
    // A 3x phone differentiates the standard grid bucket from the minimum
    // decode width that both providers can reach on a 1x surface.
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(1176, 2400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    const motionEvents = MethodChannel(
      'couple_photo_prototype/motion_player_events',
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(motionEvents, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(motionEvents, null));

    final paths = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('album_work_');
      addTearDown(() => directory.delete(recursive: true));
      return [
        await writeTempTestPhoto(directory, fileName: 'opened.png'),
        await writeTempTestPhoto(directory, fileName: 'neighbor.png'),
      ];
    }))!;
    final albumPage = find.byType(AlbumPage);
    final viewerPage = find.byType(PhotoViewerPage);
    final samples = <_WorkSample>[];

    for (final size in [30, 120, 500, 1000, 3000, 5000]) {
      final reads = _IdReads();
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      final album = AlbumModel(
        albumId: 'work_counts_$size',
        title: 'Work counts',
        date: '2026.12.03',
        subtitle: '',
        coupleLabel: 'A & B',
        coverPhotoId: 'photo_0',
        closingLine: '',
        photos: List.generate(
          size,
          (index) {
            // A later duplicate must not replace the visible neighbor's image.
            final id = size == 120 && index == size - 1
                ? 'photo_1'
                : 'photo_$index';
            return _CountedPhoto(id, paths[index == 1 ? 1 : 0], reads);
          },
        ),
      );
      await tester.runAsync(() => library.load(initialSeedAlbum: album));
      await _mountAlbum(tester, album, library, interactions);

      for (var round = 1; round <= 3; round++) {
        await tester.tap(find.text('Open album'));
        await tester.pumpAndSettle();
        expect(albumPage, findsOneWidget);

        final gridToggle = find.text('网格').hitTestable().first;
        reads.count = 0;
        await tester.tap(gridToggle);
        await tester.pumpAndSettle();
        final gridIdReads = reads.count;
        final grid = tester.widget<GridDragSelectRegion>(
          find.byType(GridDragSelectRegion),
        );
        expect(grid.enabled, isFalse);
        final openedCard = _card('photo_0');
        final neighbor = tester.widget<GalleryPhotoCard>(_card('photo_1'));

        reads.count = 0;
        await tester.tap(openedCard);
        await tester.pumpAndSettle();
        final viewerIdReads = reads.count;
        final viewer = tester.widget<PhotoViewerPage>(viewerPage);
        expect(viewer.entries, hasLength(size));
        expect(viewer.entries[viewer.initialIndex].photo.id, 'photo_0');
        expect(viewer.entries[viewer.initialIndex + 1].photo.id, 'photo_1');

        final sample = (
          size: size,
          round: round,
          gridIdReads: gridIdReads,
          viewerIdReads: viewerIdReads,
          orderedKeyCount: grid.orderedItemKeys.length,
          reusesNeighborProvider:
              viewer.thumbnailProviders['photo_1'] == neighbor.provider,
        );
        debugPrintSynchronously('V125_WORK_COUNTS $sample');
        samples.add(sample);
        await _popPage(tester, viewerPage);
        await _popPage(tester, albumPage);
      }
    }

    final violations = <String>[];
    for (final sample in samples) {
      // Allow a fixed route/visible-card cost and a constant number of scans.
      final viewerReadBudget = 16 * sample.size + 500;
      if (sample.viewerIdReads <= 0 ||
          sample.viewerIdReads > viewerReadBudget) {
        violations.add('Expected 1–$viewerReadBudget viewer ID reads: $sample');
      }
      if (sample.orderedKeyCount != 0) {
        violations.add(
          'Inactive drag selection allocated ordered keys: $sample',
        );
      }
      if (!sample.reusesNeighborProvider) {
        violations.add('Viewer used a different neighbor provider: $sample');
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}
