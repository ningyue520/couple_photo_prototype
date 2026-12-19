import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('frozen library does not acknowledge an unsaved import', (
    tester,
  ) async {
    const storage = MethodChannel('couple_photo_prototype/storage');
    const media = MethodChannel('couple_photo_prototype/media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var acknowledgements = 0;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'read') return null;
      if (call.method == 'enterStorageFreezeLease') {
        return const <String, Object?>{'ok': true, 'leaseId': 'lease'};
      }
      return true;
    });
    messenger.setMockMethodCallHandler(media, (call) async {
      if (call.method == 'acknowledgeImport') acknowledgements++;
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(media, null);
    });
    final library = AlbumLibraryStore(useDetailedStorage: false);
    await library.load();
    final album = library.createAlbum(title: 'Inbox');
    final records = [
      ImportedPhotoRecord.fromMap(
        const {
          'path': '/user_photos/a.jpg',
          'width': 100,
          'height': 100,
          'aspectHint': 'square',
          'dateLabel': '2026.12.14',
          'timeLabel': '10:00',
          'createdAtMs': 1797213600000,
        },
        operationId: 'op',
        itemIndex: 0,
      ),
    ];
    await library.addPhotosToAlbum(album.albumId, records);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (value) {
              context = value;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    await library.beginExclusiveStorageFreeze();
    expect(await saveImportedPhotos(context, library, records), isFalse);
    expect(acknowledgements, 0);
    await library.endExclusiveStorageFreeze();
    expect(await saveImportedPhotos(context, library, records), isTrue);
    expect(acknowledgements, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    library.dispose();
  });

  testWidgets('failed write acknowledgement reloads actual triage state', (
    tester,
  ) async {
    const channel = MethodChannel('couple_photo_prototype/storage');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final files = <String, String>{};
    var rejectNextTriageWrite = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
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
          if (name == 'import_triage_state.json' && rejectNextTriageWrite) {
            rejectNextTriageWrite = false;
            return const <String, Object?>{'ok': false};
          }
          return const <String, Object?>{'ok': true};
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final library = AlbumLibraryStore(useDetailedStorage: false);
    final triage = ImportTriageStore.forTesting();
    final coordinator = BackgroundImportCoordinator.forTesting();
    await library.load();
    final album = library.createAlbum(title: 'Inbox');
    await library.addPhotosToAlbum(album.albumId, const [
      ImportedPhotoRecord(
        path: '/user_photos/a.jpg',
        width: 100,
        height: 100,
        aspectHint: 'square',
        dateLabel: '2026.12.14',
        timeLabel: '10:00',
        createdAtMs: 1797213600000,
      ),
    ]);
    final id = library.albumById(album.albumId)!.photos.single.id;
    await triage.recordBatch(id: 'batch', createdAtMs: 1, photoIds: [id]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: V124ImportTriageSheetBody(
            theme: AdaptivePhotoTheme.fallbackLight,
            libraryStore: library,
            coordinator: coordinator,
            triageStore: triage,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    rejectNextTriageWrite = true;
    final mark = find.byKey(const ValueKey('v124_triage_mark_done_2026.12.14'));
    await tester.ensureVisible(mark);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(
      (await triage.visibleBatches((_) => true)).single.pendingPhotoIds,
      isEmpty,
    );
    expect(find.byKey(const Key('v124_triage_empty_card')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await triage.setCompleted(
      batchId: 'batch',
      photoIds: [id],
      completed: false,
      canView: (_) => true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: V124ImportTriageSheetBody(
            theme: AdaptivePhotoTheme.fallbackLight,
            libraryStore: library,
            coordinator: coordinator,
            triageStore: triage,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(mark);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    final undo = find.byKey(const Key('v124_triage_undo_btn'));
    await tester.ensureVisible(undo);
    rejectNextTriageWrite = true;
    await tester.tap(undo);
    await tester.pumpAndSettle();
    expect(
      (await triage.visibleBatches((_) => true)).single.pendingPhotoIds,
      contains(id),
    );
    expect(find.textContaining('2026.12.14'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
    coordinator.resetForTesting();
    library.dispose();
  });
}
