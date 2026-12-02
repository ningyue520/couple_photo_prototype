import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const media = MethodChannel('couple_photo_prototype/media');
const photo = PhotoItem(
  id: 'p',
  assetPath: 'assets/missing_postcard_test.png',
  timeLabel: '12:00',
  caption: 'Caption',
  aspectHint: 'portrait',
  presetWhispers: [
    WhisperNote(author: 'A', text: 'Private note', timeLabel: '12:00'),
  ],
);
const album = AlbumModel(
  albumId: 'a',
  title: 'Album',
  date: '',
  subtitle: '',
  coupleLabel: 'Couple',
  coverPhotoId: 'p',
  closingLine: '',
  photos: [photo],
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('private notes require explicit opt-in', (tester) async {
    final library = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPostcardExportSheet(
                context,
                entry: const LibraryPhotoEntry(album: album, photo: photo),
                libraryStore: library,
                interactionStore: interactions,
                theme: AdaptivePhotoTheme.fallbackDark,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Private note'), findsNothing);
    await tester.tap(find.text('悄悄话'));
    await tester.pump();
    expect(find.textContaining('Private note'), findsOneWidget);
  });

  testWidgets('missing photo reports failure and never invokes native export', (
    tester,
  ) async {
    var calls = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(media, (
      call,
    ) async {
      calls++;
      return true;
    });
    addTearDown(
      () =>
          binding.defaultBinaryMessenger.setMockMethodCallHandler(media, null),
    );
    final library = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPostcardExportSheet(
                context,
                entry: const LibraryPhotoEntry(album: album, photo: photo),
                libraryStore: library,
                interactionStore: interactions,
                theme: AdaptivePhotoTheme.fallbackDark,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享给 TA'));
    await tester.pumpAndSettle();
    expect(find.text('照片无法加载，请检查原照片后重试'), findsOneWidget);
    expect(calls, 0);
  });
  testWidgets('share waits for selected layout and locks controls', (
    tester,
  ) async {
    var shares = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(media, (
      call,
    ) async {
      if (call.method == 'shareImage') shares++;
      return true;
    });
    addTearDown(
      () =>
          binding.defaultBinaryMessenger.setMockMethodCallHandler(media, null),
    );
    final library = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('postcard_export_'),
    ))!;
    addTearDown(() => tempDir.delete(recursive: true));
    final samplePath = (await tester.runAsync(
      () => writeTempTestPhoto(tempDir),
    ))!;
    final loadedPhoto = photo.copyWith(
      assetPath: samplePath,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPostcardExportSheet(
                context,
                entry: LibraryPhotoEntry(album: album, photo: loadedPhoto),
                libraryStore: library,
                interactionStore: interactions,
                theme: AdaptivePhotoTheme.fallbackDark,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('杂志胶片卡'));
    await tester.pump();
    await tester.tap(find.text('分享给 TA'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(shares, 0);
    await tester.tap(find.text('经典拍立得'));
    await tester.tap(find.text('悄悄话'));
    await tester.pump();
    expect(find.textContaining('Private note'), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    for (var i = 0; i < 20 && shares == 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(shares, 1);
    expect(find.byKey(const ValueKey<String>('film_card')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('polaroid_card')), findsNothing);
  });
}
