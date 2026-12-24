import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/viewer_filmstrip_scrubber.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  Future<void> mount(
    WidgetTester tester,
    List<int> actions, {
    bool canSelect = true,
  }) async {
    final path = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('filmstrip_actions_');
      addTearDown(() => dir.delete(recursive: true));
      return writeTempTestPhoto(dir);
    }))!;
    final photos = List.generate(
      40,
      (i) => PhotoItem(
        id: 'p$i',
        assetPath: path,
        timeLabel: '',
        caption: 'Frame $i',
        aspectHint: 'portrait',
      ),
    );
    final album = AlbumModel(
      albumId: 'a',
      title: 'Test',
      date: '',
      subtitle: '',
      coupleLabel: '',
      coverPhotoId: 'p0',
      closingLine: '',
      photos: photos,
    );
    final theme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
      photo: photos.first,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            disableAnimations: true,
            size: Size(800, 600),
          ),
          child: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  width: 120,
                  height: 120,
                  child: GalleryPhotoCard(
                    photo: photos.first,
                    provider: FileImage(File(path)),
                    theme: theme,
                    onTap: () => actions.add(-1),
                    onLongPress: canSelect ? () => actions.add(-2) : null,
                  ),
                ),
                ViewerFilmstripScrubber(
                  entries: [
                    for (final p in photos)
                      LibraryPhotoEntry(album: album, photo: p),
                  ],
                  currentIndex: 20,
                  theme: theme,
                  visible: true,
                  onFrameTickHaptic: (_) {},
                  onSelectIndex: (index, {required immediate}) =>
                      actions.add(index),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('reduced motion snaps a slow drag to the selected frame', (
    tester,
  ) async {
    final actions = <int>[];
    await mount(tester, actions);
    final strip = find.byKey(const Key('viewer_filmstrip_list'));
    final drag = await tester.startGesture(tester.getCenter(strip));
    await drag.moveBy(const Offset(-25, 0));
    await tester.pump(const Duration(milliseconds: 200));
    await drag.moveBy(const Offset(-39, 0));
    await tester.pump(const Duration(milliseconds: 200));
    await drag.up();
    await tester.pump();
    await tester.pump();
    expect(actions, isNotEmpty);
    final offset = tester.widget<ListView>(strip).controller!.offset;
    expect(
      offset,
      closeTo(actions.last * ViewerFilmstripScrubber.itemExtent, 0.01),
    );
  });

  testWidgets('screen reader can select a different filmstrip frame once', (
    tester,
  ) async {
    final actions = <int>[];
    await mount(tester, actions);
    final node = tester.getSemantics(
      find.byKey(const ValueKey('filmstrip_frame_p21')),
    );
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
      node.id,
      SemanticsAction.tap,
    );
    await tester.pump();
    expect(actions, [21]);
  });

  for (final canSelect in [true, false]) {
    testWidgets(
      'card exposes only supported actions with selection=$canSelect',
      (tester) async {
        final actions = <int>[];
        await mount(tester, actions, canSelect: canSelect);
        final node = tester.getSemantics(
          find.descendant(
            of: find.byType(GalleryPhotoCard),
            matching: find.bySemanticsLabel(RegExp('Frame 0')),
          ),
        );
        final data = node.getSemanticsData();
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(data.hasAction(SemanticsAction.longPress), canSelect);
        final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;
        owner.performAction(node.id, SemanticsAction.tap);
        if (canSelect) owner.performAction(node.id, SemanticsAction.longPress);
        await tester.pump();
        expect(actions, [-1, if (canSelect) -2]);
      },
    );
  }
}
