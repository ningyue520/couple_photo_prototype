import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/widgets/detent_pinch_zoom_stage.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const _portrait = Size(392, 800);
const _landscape = Size(800, 392);
const _frame = Duration(milliseconds: 16);
final _albumPage = find.byType(AlbumPage, skipOffstage: false);
final _viewer = find.byType(PhotoViewerPage, skipOffstage: false);
final _stage = find.byType(DetentPinchZoomStage<int>);

PhotoItem _photo(String id, String path) => PhotoItem(
  id: id,
  assetPath: path,
  caption: '',
  timeLabel: '12:00',
  aspectHint: 'portrait',
  ambientHex: '#E6EEF7',
  primaryAuraHex: '#243548',
  secondaryAuraHex: '#33293D',
);

Future<
  ({
    AlbumLibraryStore library,
    String firstId,
    String secondId,
    String photoPath,
  })
>
_pumpLibrary(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = _portrait;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final path = (await tester.runAsync(() async {
    final directory = await Directory.systemTemp.createTemp('album_stress_');
    addTearDown(() => directory.delete(recursive: true));
    return writeTempTestPhoto(directory);
  }))!;
  final library = AlbumLibraryStore();
  final interactions = MemoryInteractionStore();
  addTearDown(library.dispose);
  addTearDown(interactions.dispose);
  final first = AlbumModel(
    albumId: 'stress_first',
    title: 'First album',
    date: '2026.12.03',
    subtitle: '',
    coupleLabel: 'A & B',
    coverPhotoId: 'first_0',
    closingLine: '',
    photos: List.generate(120, (index) => _photo('first_$index', path)),
  );
  await tester.runAsync(() => library.load(initialSeedAlbum: first));
  final second = library.createAlbum(
    title: 'Second album',
    initialPhotos: List.generate(24, (index) => _photo('second_$index', path)),
  );

  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Column(
            children: [
              for (final album in [first, second])
                TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => AlbumPage(
                        albumId: album.albumId,
                        libraryStore: library,
                        interactionStore: interactions,
                      ),
                    ),
                  ),
                  child: Text('Open ${album.title}'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (
    library: library,
    firstId: first.albumId,
    secondId: second.albumId,
    photoPath: path,
  );
}

Future<void> _openAlbum(WidgetTester tester, String title) async {
  await tester.tap(find.text('Open $title'));
  await tester.pumpAndSettle();
  expect(_albumPage, findsOneWidget);
}

Future<void> _showGrid(WidgetTester tester) async {
  await tester.tap(find.text('网格').hitTestable().first);
  await tester.pumpAndSettle();
  expect(tester.widget<DetentPinchZoomStage<int>>(_stage).enabled, isTrue);
}

Future<void> _back(WidgetTester tester, Finder page) async {
  final navigator = Navigator.of(tester.element(page));
  expect(navigator.canPop(), isTrue);
  navigator.pop();
  await tester.pumpAndSettle();
  expect(page, findsNothing);
}

void _expectIdle(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  expect(tester.binding.transientCallbackCount, 0);
}

Finder _card(String photoId) => find.byWidgetPredicate(
  (widget) => widget is GalleryPhotoCard && widget.photo.id == photoId,
);

ScrollPosition _scrollPosition(WidgetTester tester) => tester
    .widgetList<CustomScrollView>(find.byType(CustomScrollView))
    .map((view) => view.controller)
    .whereType<ScrollController>()
    .firstWhere(
      (controller) =>
          controller.hasClients && controller.position.maxScrollExtent > 0,
    )
    .position;

int _columns(WidgetTester tester) {
  final grid = tester.widget<SliverGrid>(find.bySubtype<SliverGrid>().first);
  return (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
      .crossAxisCount;
}

String _centerCard(WidgetTester tester) {
  final center = tester.getCenter(_stage);
  return tester
      .widgetList<GalleryPhotoCard>(find.byType(GalleryPhotoCard))
      .map(
        (card) => (
          id: card.photo.id,
          distance: (tester.getCenter(_card(card.photo.id)) - center).distance,
        ),
      )
      .reduce((a, b) => a.distance < b.distance ? a : b)
      .id;
}

Future<(TestGesture, TestGesture)> _startPinch(
  WidgetTester tester,
  Offset center,
) async {
  final left = await tester.startGesture(center - const Offset(90, 0));
  final right = await tester.startGesture(center + const Offset(90, 0));
  await tester.pump();
  return (left, right);
}

Future<void> _movePinch(
  WidgetTester tester,
  (TestGesture, TestGesture) pinch,
  Offset center,
  double radius,
) async {
  await pinch.$1.moveTo(center - Offset(radius, 0));
  await pinch.$2.moveTo(center + Offset(radius, 0));
  await tester.pump(_frame);
}

Future<void> _releasePinch(
  WidgetTester tester,
  (TestGesture, TestGesture) pinch,
) async {
  await pinch.$1.up();
  await pinch.$2.up();
  await tester.pump();
}

void main() {
  testWidgets(
    'retains mounted source keys but releases distant scroll history',
    (tester) async {
      final fixture = await _pumpLibrary(tester);
      fixture.library.addPhotoItemsToAlbum(fixture.firstId, [
        for (var i = 120; i < 5000; i++) _photo('first_$i', fixture.photoPath),
      ]);
      await _openAlbum(tester, 'First album');
      await _showGrid(tester);
      final scroll = _scrollPosition(tester);
      GlobalKey firstKey() =>
          tester.widget<GalleryPhotoCard>(_card('first_0')).sourceKey!;
      for (var round = 0; round < 3; round++) {
        final original = firstKey();
        scroll.jumpTo(4);
        await tester.pumpAndSettle();
        expect(firstKey(), same(original));
        for (var i = 1; i <= 16; i++) {
          scroll.jumpTo(scroll.maxScrollExtent * i / 16);
          await tester.pump(_frame);
        }
        await tester.pumpAndSettle();
        expect(original.currentContext, isNull);
        expect(_card('first_4999').hitTestable(), findsOneWidget);
        scroll.jumpTo(0);
        await tester.pumpAndSettle();
        expect(firstKey(), isNot(same(original)));
      }
      await _back(tester, _albumPage);
      _expectIdle(tester);
    },
  );

  testWidgets('releases 30 album routes and 50 production viewer routes', (
    tester,
  ) async {
    final fixture = await _pumpLibrary(tester);
    expect(fixture.library.debugTrackedAlbumNotifierCount, 0);

    for (var visit = 0; visit < 30; visit++) {
      final first = visit.isEven;
      final title = first ? 'First album' : 'Second album';
      final albumId = first ? fixture.firstId : fixture.secondId;
      await _openAlbum(tester, title);
      expect(tester.widget<AlbumPage>(_albumPage).albumId, albumId);
      final albumState = tester.state(_albumPage);

      if (visit < 25) {
        await _showGrid(tester);
        for (var photoIndex = 0; photoIndex < 2; photoIndex++) {
          final photoId = '${first ? 'first' : 'second'}_$photoIndex';
          await tester.tap(_card(photoId).hitTestable());
          await tester.pumpAndSettle();
          final viewerState = tester.state(_viewer);
          final viewer = tester.widget<PhotoViewerPage>(_viewer);
          final entry = viewer.entries[viewer.initialIndex];
          expect(entry.photo.id, photoId);
          expect(entry.album.albumId, albumId);
          await _back(tester, _viewer);
          expect(viewerState.mounted, isFalse);
          expect(_card(photoId).hitTestable(), findsOneWidget);
          _expectIdle(tester);
        }
      }

      await _back(tester, _albumPage);
      expect(albumState.mounted, isFalse);
      expect(fixture.library.debugTrackedAlbumNotifierCount, 0);
      expect(
        find.byType(DetentPinchZoomStage<int>, skipOffstage: false),
        findsNothing,
      );
      _expectIdle(tester);
    }
  });

  testWidgets('100 reverse takeovers settle and release the album grid', (
    tester,
  ) async {
    final fixture = await _pumpLibrary(tester);
    await _openAlbum(tester, 'First album');
    await _showGrid(tester);
    final position = _scrollPosition(tester);
    position.jumpTo(position.maxScrollExtent * 0.45);
    await tester.pumpAndSettle();

    for (var attempt = 0; attempt < 100; attempt++) {
      expect(_columns(tester), 3, reason: 'before takeover $attempt');
      final photoId = _centerCard(tester);
      final center = tester.getCenter(_card(photoId));
      final pinch = await _startPinch(tester, center);
      await _movePinch(tester, pinch, center, 118);
      expect(_columns(tester), 2, reason: 'outward pinch $attempt');
      await _releasePinch(tester, pinch);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.binding.transientCallbackCount, greaterThan(0));

      final before = tester.getRect(_card(photoId));
      final grabPoint = before.center + const Offset(-30, -50);
      final takeover = await _startPinch(tester, grabPoint);
      final after = tester.getRect(_card(photoId));
      expect((after.center - before.center).distance, lessThan(1.0));
      expect(after.width, closeTo(before.width, 0.5));
      await _movePinch(tester, takeover, grabPoint, 69);
      expect(_columns(tester), 3, reason: 'reverse pinch $attempt');
      await _releasePinch(tester, takeover);
      await tester.pumpAndSettle();
      expect(_viewer, findsNothing);
      _expectIdle(tester);
    }

    final beforeDrag = position.pixels;
    final dragUp = position.maxScrollExtent - beforeDrag > 100;
    await tester.drag(_stage, Offset(0, dragUp ? -100 : 100));
    await tester.pumpAndSettle();
    expect(
      position.pixels,
      dragUp ? greaterThan(beforeDrag) : lessThan(beforeDrag),
    );
    await _back(tester, _albumPage);
    expect(fixture.library.debugTrackedAlbumNotifierCount, 0);
    _expectIdle(tester);
  });

  testWidgets(
    'scrolls edited contents, rotates, backgrounds and exits mid-settle',
    (tester) async {
      final fixture = await _pumpLibrary(tester);
      await _openAlbum(tester, 'First album');
      await _showGrid(tester);
      expect(_card('first_0').hitTestable(), findsOneWidget);
      expect(_card('first_119'), findsNothing);

      var position = _scrollPosition(tester);
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(_card('first_119').hitTestable(), findsOneWidget);
      expect(_card('first_0'), findsNothing);

      fixture.library.addPhotoItemsToAlbum(fixture.firstId, [
        _photo('new_tail', fixture.photoPath),
      ]);
      await tester.pumpAndSettle();
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(_card('new_tail').hitTestable(), findsOneWidget);

      tester.view.physicalSize = _landscape;
      await tester.pumpAndSettle();
      expect(
        MediaQuery.orientationOf(tester.element(_stage)),
        Orientation.landscape,
      );
      tester.view.physicalSize = _portrait;
      await tester.pumpAndSettle();
      expect(
        MediaQuery.orientationOf(tester.element(_stage)),
        Orientation.portrait,
      );

      position = _scrollPosition(tester);
      position.jumpTo(position.minScrollExtent);
      await tester.pumpAndSettle();
      expect(_card('first_0').hitTestable(), findsOneWidget);
      expect(_card('new_tail'), findsNothing);
      position.jumpTo(position.maxScrollExtent * 0.45);
      await tester.pumpAndSettle();

      final center = tester.getCenter(_card(_centerCard(tester)));
      final pinch = await _startPinch(tester, center);
      await _movePinch(tester, pinch, center, 118);
      expect(_columns(tester), 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(tester.binding.lifecycleState, AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _releasePinch(tester, pinch);
      await tester.pumpAndSettle();
      expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
      final beforeDrag = position.pixels;
      await tester.drag(_stage, const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(beforeDrag));

      final exitCenter = tester.getCenter(_card(_centerCard(tester)));
      final exitPinch = await _startPinch(tester, exitCenter);
      final beforeColumns = _columns(tester);
      final radius = beforeColumns == 3 ? 118.0 : 65.0;
      await _movePinch(tester, exitPinch, exitCenter, radius);
      expect(_columns(tester), isNot(beforeColumns));
      await _releasePinch(tester, exitPinch);
      await tester.pump(_frame);
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await _back(tester, _albumPage);

      expect(fixture.library.debugTrackedAlbumNotifierCount, 0);
      expect(_viewer, findsNothing);
      _expectIdle(tester);
    },
  );
}
