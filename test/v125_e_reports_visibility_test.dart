import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'unlock reloads report from disk and hides empty sealed-album report',
    (tester) async {
      const storage = MethodChannel('couple_photo_prototype/storage');
      const vault = MethodChannel('couple_photo_prototype/vault');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final files = <String, String>{};
      var locked = false;
      messenger.setMockMethodCallHandler(storage, (call) async {
        final args = call.arguments as Map<Object?, Object?>?;
        final name = args?['fileName'] as String? ?? '';
        switch (call.method) {
          case 'read':
            return files[name];
          case 'write':
            files[name] = args?['content'] as String? ?? '';
            return true;
          case 'readDetailed':
            return {
              'ok': true,
              'exists': files.containsKey(name),
              'content': files[name],
            };
          case 'writeDetailed':
            files[name] = args?['content'] as String? ?? '';
            return {'ok': true};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(
        vault,
        (call) async =>
            call.method == 'guestStatus' ? {'locked': locked} : true,
      );
      messenger.setMockMethodCallHandler(
        CoupleSpaceStore.defaultSyncChannel,
        (call) async => <String, Object?>{},
      );
      final library = AlbumLibraryStore(useDetailedStorage: false);
      await library.load();
      final album = library.createAlbum(title: 'Test');
      final space = CoupleSpaceStore(
        initialMemberId: 'me',
        initialDeviceId: 'device',
      );
      await space.load();
      final history = ImportReportHistoryStore.forTesting();
      expect(
        await history.beginBatch(
          batchId: 'one',
          targetAlbumId: album.albumId,
          totalRequested: 1,
        ),
        isTrue,
      );
      expect(
        await history.finishBatch(
          batchId: 'one',
          remainingOutcomes: {0: 'failed'},
        ),
        isTrue,
      );
      final triage = ImportTriageStore.forTesting();
      final coordinator = BackgroundImportCoordinator.forTesting(
        completedDisplayDuration: Duration.zero,
        batchImporter: (uris, {required spaceSaver, required maxCount}) async =>
            const MediaImportResult(
              operationId: null,
              status: MediaImportStatus.failure,
              photos: [],
              failureCount: 1,
            ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: V124ImportTriageSheetBody(
              theme: AdaptivePhotoTheme.fallbackLight,
              libraryStore: library,
              coupleSpaceStore: space,
              coordinator: coordinator,
              triageStore: triage,
              historyStore: history,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('v125_import_report_one')),
        findsOneWidget,
      );
      await space.configureAlbumCollab(
        albumId: album.albumId,
        mode: AlbumCollabMode.surpriseBox,
        layer: SpaceIsolationLayer.surpriseDraft,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('v125_import_report_one')),
        findsNothing,
      );
      await space.revealSurpriseAlbum(album.albumId);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('v125_import_report_one')),
        findsOneWidget,
      );
      locked = true;
      await GuestShowcaseLockController.instance.restore();
      await tester.pump();
      files.remove('import_report_history.json');
      locked = false;
      await GuestShowcaseLockController.instance.restore();
      await tester.pumpAndSettle();
      expect(history.reports, isEmpty);
      expect(
        find.byKey(const ValueKey('v125_import_report_one')),
        findsNothing,
      );
      final secondAlbum = library.createAlbum(title: 'Second');
      coordinator.enqueueUriImport(
        uris: ['content://item'],
        targetAlbumId: secondAlbum.albumId,
        onBatchImported: (_, _) {},
      );
      await tester.pumpAndSettle();
      expect(coordinator.state.lastSummary, isNotNull);
      expect(find.text('本次导入报告（共选 1 张）'), findsOneWidget);
      await space.configureAlbumCollab(
        albumId: secondAlbum.albumId,
        mode: AlbumCollabMode.surpriseBox,
        layer: SpaceIsolationLayer.surpriseDraft,
      );
      await tester.pumpAndSettle();
      expect(find.text('本次导入报告（共选 1 张）'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.dispose();
      library.dispose();
      space.dispose();
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(vault, null);
      messenger.setMockMethodCallHandler(
        CoupleSpaceStore.defaultSyncChannel,
        null,
      );
    },
  );
}
