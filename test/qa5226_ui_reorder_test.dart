import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/home_album_reorder_stage.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

AlbumModel makeAlbum(String cover, int count) => AlbumModel(
  albumId: 'album',
  title: 'Album',
  date: '',
  subtitle: '',
  coupleLabel: '',
  coverPhotoId: cover,
  closingLine: '',
  photos: [
    for (var i = 0; i < count; i++)
      PhotoItem(
        id: 'p$i',
        assetPath: '/public/$i.jpg',
        aspectHint: 'square',
        dateLabel: '',
        timeLabel: '',
        location: '',
        caption: '',
      ),
  ],
);

void main() {
  testWidgets('album card receives changed cover and photo count', (
    tester,
  ) async {
    final theme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
      ambientTintEnabled: false,
    );
    Widget app(AlbumModel album) => MaterialApp(
      home: Scaffold(
        body: CustomScrollView(
          slivers: [
            HomeAlbumReorderGridSliver(
              albums: [album],
              crossAxisCount: 2,
              mainAxisSpacing: 0,
              crossAxisSpacing: 0,
              mainAxisExtent: 100,
              padding: EdgeInsets.zero,
              theme: theme,
              itemBuilder: (
                context,
                album,
                index, {
                required isDraggingPlaceholder,
                required isOverlayFeedback,
              }) => Text('${album.coverPhotoId}:${album.photos.length}'),
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(app(makeAlbum('p0', 1)));
    expect(find.text('p0:1'), findsOneWidget);
    await tester.pumpWidget(app(makeAlbum('p1', 2)));
    expect(find.text('p1:2'), findsOneWidget);
  });

  testWidgets('album changes during a drag are visible after release', (
    tester,
  ) async {
    final theme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
      ambientTintEnabled: false,
    );
    Widget app(AlbumModel album) => MaterialApp(
      home: Scaffold(
        body: CustomScrollView(
          slivers: [
            HomeAlbumReorderGridSliver(
              albums: [album],
              crossAxisCount: 2,
              mainAxisSpacing: 0,
              crossAxisSpacing: 0,
              mainAxisExtent: 100,
              padding: EdgeInsets.zero,
              theme: theme,
              itemBuilder:
                  (
                    context,
                    album,
                    index, {
                    required isDraggingPlaceholder,
                    required isOverlayFeedback,
                  }) => ColoredBox(
                    color: Colors.white,
                    child: Text('${album.coverPhotoId}:${album.photos.length}'),
                  ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(app(makeAlbum('p0', 1)));
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('p0:1')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(app(makeAlbum('p1', 2)));
    await tester.pump();
    expect(find.text('p0:1'), findsNothing);
    expect(find.text('p1:2'), findsNWidgets(2));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('p1:2'), findsOneWidget);
  });
}
