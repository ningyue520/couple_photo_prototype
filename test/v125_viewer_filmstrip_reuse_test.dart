import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/photo_zoom_route.dart';
import 'package:couple_photo_prototype/widgets/viewer_filmstrip_scrubber.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  group('V12.5 O1: Viewer filmstrip initial offset and grid cache reuse', () {
    test('extractGridThumbWidth accepts 120-480px buckets and ignores larger tiers', () {
      const fakePath = '/tmp/fake_grid_photo.jpg';
      final grid360 = PhotoImageProviders.sharedGridTile(
        fakePath,
        logicalScreenWidth: 411.4,
        devicePixelRatio: 2.625,
      );
      final extracted = PhotoImageProviders.extractGridThumbWidth(grid360);
      expect(extracted, 360);

      final exact = PhotoImageProviders.stillForExactGridWidth(
        fakePath,
        width: extracted!,
      );
      expect(exact, equals(grid360));
      expect(exact.hashCode, equals(grid360.hashCode));

      final editorial = PhotoImageProviders.stillForTier(
        fakePath,
        tier: PhotoDecodeTier.editorialCard,
        logicalScreenWidth: 411.4,
        devicePixelRatio: 2.625,
      );
      expect(PhotoImageProviders.extractGridThumbWidth(editorial), isNull);
      expect(PhotoImageProviders.extractGridThumbWidth(null), isNull);

      final animatedGrid = PhotoImageProviders.sharedGridTile(
        '/tmp/fake_anim.gif',
        logicalScreenWidth: 411.4,
        devicePixelRatio: 2.625,
        isAnimated: true,
      );
      final animW = PhotoImageProviders.extractGridThumbWidth(animatedGrid);
      expect(animW, 360);
      expect(
        PhotoImageProviders.stillForExactGridWidth(
          '/tmp/fake_anim.gif',
          width: animW!,
          isAnimated: true,
        ),
        equals(animatedGrid),
      );
    });

    test('Registered disk thumbnails share the grid key at each density', () {
      const path = '/tmp/filmstrip-local.jpg';
      final digest = 'a' * 64;
      PhotoImageProviders.registerDiskThumbnail(
        digest,
        '/tmp/filmstrip-thumb.jpg',
      );
      addTearDown(() => PhotoImageProviders.evictDiskThumbnail(sha256: digest));
      for (final columns in [3, 5, 6, 8]) {
        final grid = PhotoImageProviders.sharedGridTile(
          path,
          logicalScreenWidth: 411.4,
          devicePixelRatio: 2.625,
          columns: columns,
          sha256: digest,
        );
        final width = PhotoImageProviders.extractGridThumbWidth(grid)!;
        expect(
          PhotoImageProviders.stillForExactGridWidth(
            path,
            width: width,
            sha256: digest,
          ),
          equals(grid),
        );
        expect(
          PhotoImageProviders.stillForExactGridWidth(path, width: width),
          isNot(equals(grid)),
        );
      }
    });

    testWidgets(
      'ViewerFilmstripScrubber starts at target index on first frame and shares grid bucket provider',
      (tester) async {
        tester.view.devicePixelRatio = 2.625;
        tester.view.physicalSize = const Size(1080, 1920);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final photoPath = (await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp('o1_filmstrip_');
          addTearDown(() => dir.delete(recursive: true));
          return writeTempTestPhoto(dir, fileName: 'tile.png');
        }))!;

        final photos = List<PhotoItem>.generate(
          5000,
          (i) => PhotoItem(
            id: 'p$i',
            assetPath: photoPath,
            timeLabel: '12:00',
            caption: '',
            aspectHint: 'portrait',
            isLightTone: false,
            paletteVersion: PhotoItem.currentPaletteVersion,
          ),
        );
        final album = AlbumModel(
          albumId: 'o1_album',
          title: 'O1 Test',
          date: '2026.12.23',
          subtitle: '',
          coupleLabel: 'A & B',
          coverPhotoId: 'p0',
          closingLine: '',
          photos: photos,
        );
        final entries = photos
            .map((p) => LibraryPhotoEntry(album: album, photo: p))
            .toList(growable: false);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
          photo: photos[2245],
        );

        final expectedGridProvider = PhotoImageProviders.sharedGridTile(
          photoPath,
          logicalScreenWidth: 1080 / 2.625,
          devicePixelRatio: 2.625,
        );
        final sharedW = PhotoImageProviders.extractGridThumbWidth(
          expectedGridProvider,
        );
        expect(sharedW, 360);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: ViewerFilmstripScrubber(
                  entries: entries,
                  currentIndex: 2245,
                  theme: theme,
                  visible: true,
                  sharedThumbWidth: sharedW,
                  onSelectIndex: (_, {required immediate}) {},
                ),
              ),
            ),
          ),
        );

        // First frame must already be positioned near 2245 without mounting index 0.
        expect(
          find.byKey(const ValueKey<String>('filmstrip_frame_p0')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('filmstrip_frame_p2245')),
          findsOneWidget,
        );

        final cellFinder = find.byKey(
          const ValueKey<String>('filmstrip_frame_p2245'),
        );
        final imgWidget = tester.widget<Image>(
          find.descendant(of: cellFinder, matching: find.byType(Image)),
        );
        expect(imgWidget.image, equals(expectedGridProvider));

        // Verify post-frame jump keeps it centered and still does not mount p0.
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('filmstrip_frame_p0')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('filmstrip_frame_p2245')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'PhotoZoomRoute flight fallback reuses initialProvider when activePhoto matches initialPhoto',
      (tester) async {
        tester.view.devicePixelRatio = 2.625;
        tester.view.physicalSize = const Size(1080, 1920);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final photoPath = (await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp('o1_route_');
          addTearDown(() => dir.delete(recursive: true));
          return writeTempTestPhoto(dir, fileName: 'hero.png');
        }))!;

        final photo = PhotoItem(
          id: 'p_hero',
          assetPath: photoPath,
          timeLabel: '12:00',
          caption: '',
          aspectHint: 'portrait',
          isLightTone: false,
          paletteVersion: PhotoItem.currentPaletteVersion,
        );
        final gridProvider = PhotoImageProviders.sharedGridTile(
          photoPath,
          logicalScreenWidth: 1080 / 2.625,
          devicePixelRatio: 2.625,
        );
        final viewerProvider = PhotoImageProviders.stillForTier(
          photoPath,
          tier: PhotoDecodeTier.viewerFit,
          logicalScreenWidth: 1080 / 2.625,
          devicePixelRatio: 2.625,
        );
        final handle = PhotoZoomHandle(
          initialPhoto: photo,
          initialProvider: gridProvider,
          sourceRadius: 8.0,
        )..activeProvider = viewerProvider;

        final hiddenNotifier = ValueNotifier<String?>(null);
        addTearDown(hiddenNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    Navigator.of(context).push<void>(
                      PhotoZoomRoute(
                        handle: handle,
                        resolveSourceRect: (_) => const Rect.fromLTWH(20, 100, 100, 110),
                        hiddenPhotoIdNotifier: hiddenNotifier,
                        pageBuilder: (_, _, _) => const SizedBox.expand(),
                      ),
                    );
                  },
                  child: const Text('Launch'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Launch'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // During flight animation, every mounted Image in the flight overlay
        // must be either viewerProvider or the reused gridProvider (never a new editorialCard decode).
        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        expect(images, isNotEmpty);
        for (final img in images) {
          final isExpected =
              img.image == viewerProvider || img.image == gridProvider;
          expect(
            isExpected,
            isTrue,
            reason: 'Unexpected flight image provider: ${img.image}',
          );
        }

        // A different album can reuse the ID without sharing its media.
        final otherPath = (await tester.runAsync(() async {
          return writeTempTestPhoto(
            File(photoPath).parent,
            fileName: 'other.png',
          );
        }))!;
        final replacement = photo.copyWith(assetPath: otherPath);
        final replacementProvider = PhotoImageProviders.stillForTier(
          otherPath,
          tier: PhotoDecodeTier.viewerFit,
          logicalScreenWidth: 1080 / 2.625,
          devicePixelRatio: 2.625,
        );
        handle.activePhoto = replacement;
        handle.activeProvider = replacementProvider;
        await tester.pump(const Duration(milliseconds: 16));
        final flight = tester
            .widgetList<Image>(find.byType(Image))
            .firstWhere((image) => image.image == replacementProvider);
        final placeholder = flight.frameBuilder!(
          tester.element(find.byType(Image).first),
          const SizedBox(),
          null,
          false,
        ) as Image;
        expect(
          placeholder.image,
          PhotoImageProviders.stillForTier(
            replacement.assetPath,
            tier: PhotoDecodeTier.editorialCard,
            logicalScreenWidth: 1080 / 2.625,
            devicePixelRatio: 2.625,
          ),
        );
        handle.activePhoto = photo;
        handle.activeProvider = viewerProvider;
        await tester.pumpAndSettle();
      },
    );
  });
}
