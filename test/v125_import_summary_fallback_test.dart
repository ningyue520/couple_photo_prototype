import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  testWidgets('summary fallback counts skipped separately from unknown', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'readDetailed') return {'ok': true, 'exists': false};
      if (call.method == 'read') return null;
      if (call.method == 'writeDetailed') return {'ok': true};
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    final library = AlbumLibraryStore(useDetailedStorage: false);
    await library.load();
    final album = library.createAlbum(title: 'Test');
    final coordinator = BackgroundImportCoordinator.forTesting(
      completedDisplayDuration: Duration.zero,
      batchImporter: (uris, {required spaceSaver, required maxCount}) async =>
          const MediaImportResult(
            operationId: 'op',
            status: MediaImportStatus.partial,
            photos: [],
            failureCount: 1,
            skippedItems: [
              SkippedImportItem(index: 0, matchedPhotoId: 'photo'),
            ],
            failedItems: {1: 'io_error'},
          ),
    );
    final history = ImportReportHistoryStore.forTesting();
    final triage = ImportTriageStore.forTesting();
    addTearDown(() {
      coordinator.dispose();
      library.dispose();
      history.dispose();
    });
    coordinator.enqueueUriImport(
      uris: ['content://one', 'content://two'],
      targetAlbumId: album.albumId,
      onBatchImported: (_, _) {},
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: V124ImportTriageSheetBody(
            theme: AdaptivePhotoTheme.fallbackLight,
            libraryStore: library,
            coordinator: coordinator,
            historyStore: history,
            triageStore: triage,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已导入 0 张 · 跳过 1 张 · 失败 1 张'), findsOneWidget);
    expect(find.textContaining('待核实 1'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
