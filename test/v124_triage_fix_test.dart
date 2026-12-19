import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('couple_photo_prototype/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final files = <String, String>{};

  setUp(() {
    files.clear();
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final name = args?['fileName'] as String? ?? '';
      switch (call.method) {
        case 'read':
          return files[name];
        case 'readDetailed':
          return <String, Object?>{
            'ok': true,
            'exists': files.containsKey(name),
            'content': files[name],
          };
        case 'write':
          files[name] = args?['content'] as String? ?? '';
          return true;
        case 'writeDetailed':
          files[name] = args?['content'] as String? ?? '';
          return const <String, Object?>{'ok': true};
        default:
          return null;
      }
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(storage, null));

  testWidgets(
    'older pending batch remains available after newer batch completes and supports undo',
    (tester) async {
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final triage = ImportTriageStore.forTesting();
      final coordinator = BackgroundImportCoordinator.forTesting();
      await library.load();
      final album = library.createAlbum(title: 'Inbox');
      await library.addPhotosToAlbum(album.albumId, const <ImportedPhotoRecord>[
        ImportedPhotoRecord(
          path: '/user_photos/a.jpg',
          width: 100,
          height: 100,
          aspectHint: 'square',
          dateLabel: '2026.12.14',
          timeLabel: '10:00',
          createdAtMs: 1797213600000,
        ),
        ImportedPhotoRecord(
          path: '/user_photos/b.jpg',
          width: 100,
          height: 100,
          aspectHint: 'square',
          dateLabel: '2026.12.15',
          timeLabel: '10:00',
          createdAtMs: 1797300000000,
        ),
      ]);
      final photos = library.albumById(album.albumId)!.photos;
      final a = photos.firstWhere((p) => p.assetPath.endsWith('a.jpg')).id;
      final b = photos.firstWhere((p) => p.assetPath.endsWith('b.jpg')).id;
      await triage.recordBatch(
        id: 'older',
        createdAtMs: 1,
        photoIds: <String>[a],
      );
      await triage.recordBatch(
        id: 'newer',
        createdAtMs: 2,
        photoIds: <String>[b],
      );
      await triage.setCompleted(
        batchId: 'newer',
        photoIds: <String>[b],
        completed: true,
        canView: (_) => true,
      );

      final theme = AdaptivePhotoTheme.fallbackLight;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: V124ImportTriageSheetBody(
              theme: theme,
              libraryStore: library,
              coordinator: coordinator,
              triageStore: triage,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('2026.12.14'), findsWidgets);
      expect(find.byKey(const Key('v124_triage_empty_card')), findsNothing);
      final mark = find.byKey(
        const ValueKey<String>('v124_triage_mark_done_2026.12.14'),
      );
      await tester.ensureVisible(mark);
      await tester.tap(mark);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_triage_empty_card')), findsOneWidget);
      final undo = find.byKey(const Key('v124_triage_undo_btn'));
      expect(undo, findsOneWidget);
      await tester.ensureVisible(undo);
      await tester.tap(undo);
      await tester.pumpAndSettle();
      final batches = await triage.visibleBatches((_) => true);
      expect(batches.first.pendingPhotoIds, contains(a));
      expect(find.textContaining('2026.12.14'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.resetForTesting();
      library.dispose();
    },
  );

  testWidgets('reselection from actual sheet opens the local media picker', (
    tester,
  ) async {
    final library = AlbumLibraryStore(useDetailedStorage: false);
    final triage = ImportTriageStore.forTesting();
    final coordinator = BackgroundImportCoordinator.forTesting(
      completedDisplayDuration: const Duration(hours: 1),
      batchImporter: (uris, {required spaceSaver, required maxCount}) async =>
          const MediaImportResult(
            operationId: null,
            status: MediaImportStatus.partial,
            photos: <ImportedPhotoRecord>[],
            failureCount: 1,
            failureReasons: <String>['permission_denied'],
          ),
    );
    await library.load();
    final album = library.createAlbum(title: 'Inbox');
    coordinator.enqueueUriImport(
      uris: const <String>['content://expired'],
      targetAlbumId: album.albumId,
      targetAlbumTitle: album.title,
      libraryStore: library,
    );
    for (var i = 0; i < 30 && coordinator.state.lastSummary == null; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    final theme = AdaptivePhotoTheme.fallbackLight;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: V124ImportTriageSheetBody(
            theme: theme,
            libraryStore: library,
            coordinator: coordinator,
            triageStore: triage,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final reselect = find.byKey(const Key('v124_import_reselect_btn'));
    expect(reselect, findsOneWidget);
    await tester.ensureVisible(reselect);
    await tester.tap(reselect);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byType(LocalMediaPickerPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    coordinator.resetForTesting();
    library.dispose();
  });
}
