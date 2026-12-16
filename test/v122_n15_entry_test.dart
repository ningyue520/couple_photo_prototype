import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final controller = GuestShowcaseLockController.instance;
  const storage = MethodChannel('couple_photo_prototype/storage');
  const voice = MethodChannel('couple_photo_prototype/voice_note');

  testWidgets('album and viewer entries preserve the requested photo scope', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method == 'read' ? null : true,
    );
    messenger.setMockMethodCallHandler(voice, (_) async => true);
    messenger.setMockMethodCallHandler(VaultService.defaultChannel, (
      call,
    ) async {
      if (call.method == 'guestStatus') {
        return {'locked': false, 'biometric': true, 'primary': true};
      }
      if (call.method == 'guestBegin' || call.method == 'guestExit') {
        return true;
      }
      return null;
    });
    addTearDown(() async {
      if (controller.locked) await controller.verify();
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(voice, null);
      messenger.setMockMethodCallHandler(VaultService.defaultChannel, null);
    });
    final album = buildTestSeasideAlbum();
    final library = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    await library.load(initialSeedAlbum: album);
    await interactions.load();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: AlbumPage(
          albumId: album.albumId,
          libraryStore: library,
          interactionStore: interactions,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final whole = find.byKey(const Key('album_guest_showcase_tile'));
    await tester.ensureVisible(whole);
    await tester.pump();
    await tester.tap(whole);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.locked, isTrue);
    expect(
      controller.photos.map((p) => p.id).toSet(),
      album.photos.map((p) => p.id).toSet(),
    );
    expect(await controller.verify(), isTrue);
    await tester.pump();

    await tester.tap(find.text('管理'));
    await tester.pump(const Duration(milliseconds: 200));
    final card = tester.widget<GalleryPhotoCard>(
      find.byType(GalleryPhotoCard).first,
    );
    await tester.tap(find.byType(GalleryPhotoCard).first);
    await tester.pump(const Duration(milliseconds: 200));
    final selected = find.byKey(
      const Key('album_selection_guest_showcase_btn'),
    );
    await tester.ensureVisible(selected);
    await tester.pump();
    await tester.tap(selected);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.locked, isTrue);
    expect(controller.photos.map((p) => p.id).toList(), [card.photo.id]);
    expect(await controller.verify(), isTrue);
    await tester.pump();

    final entries = library.allPhotoEntries();
    await tester.pumpWidget(
      MaterialApp(
        home: PhotoViewerPage(
          entries: entries,
          initialIndex: 1,
          libraryStore: library,
          interactionStore: interactions,
          thumbnailProviders: const {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const Key('viewer_more_icon_more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final viewerAction = find.byKey(const Key('viewer_guest_showcase_tile'));
    await tester.ensureVisible(viewerAction);
    await tester.pump();
    await tester.tap(viewerAction);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.locked, isTrue);
    expect(controller.initialId, entries[1].photo.id);
    expect(
      controller.photos.map((p) => p.id).toSet(),
      album.photos.map((p) => p.id).toSet(),
    );
    expect(await controller.verify(), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
