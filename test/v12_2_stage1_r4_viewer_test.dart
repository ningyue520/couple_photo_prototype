import 'dart:async';

import 'package:extended_image/extended_image.dart'
    show ExtendedImageGesturePageView;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final denied in [false, true]) {
    testWidgets(
      'R4 route completion holds viewer, precache and live playback until ack (deny=$denied)',
      (tester) async {
        final lease = Completer<void>();
        Future<void> barrier() => lease.future;
        MediaReferenceGuard.registerTrimBarrier(barrier);
        addTearDown(() => MediaReferenceGuard.unregisterTrimBarrier(barrier));
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('couple_photo_prototype/motion_player');
        const storage = MethodChannel('couple_photo_prototype/storage');
        messenger.setMockMethodCallHandler(
          storage,
          (call) async => call.method.startsWith('read') ? null : true,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
        var prepares = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'prepare') prepares++;
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interaction = MemoryInteractionStore();
        addTearDown(library.dispose);
        addTearDown(interaction.dispose);
        await library.load();
        await interaction.load();
        final photos = [
          for (var i = 0; i < 2; i++)
            PhotoItem(
              id: 'live_$i',
              assetPath: 'sync://blob/${i.toString() * 64}',
              timeLabel: '12:00',
              caption: 'live',
              aspectHint: 'portrait',
              mediaType: 'motion_photo',
              motionVideoPath: '/user_photos/$i.motion.mp4',
            ),
        ];
        final album = library.createAlbum(title: 'Live', initialPhotos: photos);
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            navigatorKey: navigator,
            home: const SizedBox(),
          ),
        );
        unawaited(
          navigator.currentState!.push(
            PageRouteBuilder<void>(
              pageBuilder: (_, _, _) => PhotoViewerPage(
                entries: [
                  for (final photo in photos)
                    LibraryPhotoEntry(album: album, photo: photo),
                ],
                initialIndex: 0,
                interactionStore: interaction,
                libraryStore: library,
                thumbnailProviders: const {},
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(PhotoViewerPage), findsOneWidget);
        expect(find.byType(ExtendedImageGesturePageView), findsNothing);
        expect(prepares, 0);
        if (denied) {
          lease.completeError(StateError('rejected'));
        } else {
          lease.complete();
        }
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        if (denied) {
          expect(find.byType(PhotoViewerPage), findsNothing);
          expect(prepares, 0);
        } else {
          expect(find.byType(ExtendedImageGesturePageView), findsWidgets);
          expect(prepares, greaterThan(0));
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
        expect(MediaReferenceGuard.activeReaders.value, 0);
      },
    );
  }
}
