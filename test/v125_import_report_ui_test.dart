import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'older report offers retained retry after the next capsule expires',
    (tester) async {
      const storage = MethodChannel('couple_photo_prototype/storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final files = <String, String>{};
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
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      final library = AlbumLibraryStore(useDetailedStorage: false);
      await library.load();
      final album = library.createAlbum(title: 'Inbox');
      final calls = <String>[];
      final coordinator = BackgroundImportCoordinator.forTesting(
        completedDisplayDuration: const Duration(milliseconds: 5),
        batchImporter: (uris, {required spaceSaver, required maxCount}) async {
          calls.add(uris.single);
          return const MediaImportResult(
            operationId: null,
            status: MediaImportStatus.failure,
            photos: [],
            failureCount: 1,
            failedItems: {0: 'io_error'},
          );
        },
      );
      final history = ImportReportHistoryStore.forTesting();
      final triage = ImportTriageStore.forTesting();
      String start(String uri) => coordinator.enqueueUriImport(
        uris: [uri],
        targetAlbumId: album.albumId,
        onBatchImported: (_, _) {},
      );
      final first = start('content://first');
      await tester.pumpAndSettle(const Duration(milliseconds: 20));
      final second = start('content://second');
      await tester.pumpAndSettle(const Duration(milliseconds: 20));
      expect(coordinator.state.lastSummary, isNull);
      for (final batch in [first, second]) {
        expect(
          await history.beginBatch(
            batchId: batch,
            targetAlbumId: album.albumId,
            totalRequested: 1,
          ),
          isTrue,
        );
        expect(
          await history.planChunk(
            batchId: batch,
            operationId: 'op_$batch',
            chunkIndex: 0,
            attemptId: 0,
            sourceIndices: [0],
          ),
          isTrue,
        );
        expect(
          await history.commitChunk(
            batchId: batch,
            operationId: 'op_$batch',
            outcomes: {0: 'failed'},
            failureCodes: {0: 'io_error'},
            ackPending: false,
          ),
          isTrue,
        );
        expect(
          await history.finishBatch(batchId: batch, remainingOutcomes: {}),
          isTrue,
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: V124ImportTriageSheetBody(
              theme: AdaptivePhotoTheme.fallbackLight,
              libraryStore: library,
              coordinator: coordinator,
              triageStore: triage,
              historyStore: history,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('v125_import_report_$first')));
      await tester.pumpAndSettle();
      final retry = find.byKey(const Key('v124_import_retry_failed_btn'));
      await tester.ensureVisible(retry);
      expect(find.text('重试可定位的 1 张'), findsOneWidget);
      await tester.tap(retry);
      await tester.pumpAndSettle(const Duration(milliseconds: 20));
      expect(calls, ['content://first', 'content://second', 'content://first']);
      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.dispose();
      library.dispose();
    },
  );

  testWidgets(
    'persisted reports switch after restart and guest lock hides them',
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
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(vault, (call) async {
        if (call.method == 'guestStatus') return {'locked': locked};
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(storage, null);
        messenger.setMockMethodCallHandler(vault, null);
      });

      final library = AlbumLibraryStore(useDetailedStorage: false);
      await library.load();
      final album = library.createAlbum(title: 'Inbox');
      final first = ImportReportHistoryStore.forTesting();
      for (final entry in [('first', 1), ('second', 2)]) {
        expect(
          await first.beginBatch(
            batchId: entry.$1,
            targetAlbumId: album.albumId,
            totalRequested: entry.$2,
          ),
          isTrue,
        );
        final indices = List.generate(entry.$2, (i) => i);
        expect(
          await first.planChunk(
            batchId: entry.$1,
            operationId: 'op_${entry.$1}',
            chunkIndex: 0,
            attemptId: 0,
            sourceIndices: indices,
          ),
          isTrue,
        );
        expect(
          await first.commitChunk(
            batchId: entry.$1,
            operationId: 'op_${entry.$1}',
            outcomes: {for (final index in indices) index: 'failed'},
            ackPending: false,
          ),
          isTrue,
        );
        expect(
          await first.finishBatch(batchId: entry.$1, remainingOutcomes: {}),
          isTrue,
        );
      }

      final reloaded = ImportReportHistoryStore.forTesting();
      final triage = ImportTriageStore.forTesting();
      final coordinator = BackgroundImportCoordinator.forTesting();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: V124ImportTriageSheetBody(
              theme: AdaptivePhotoTheme.fallbackLight,
              libraryStore: library,
              coordinator: coordinator,
              triageStore: triage,
              historyStore: reloaded,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('本次导入报告（共选 2 张）'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('v125_import_report_first')));
      await tester.pumpAndSettle();
      expect(find.text('本次导入报告（共选 1 张）'), findsOneWidget);

      locked = true;
      await GuestShowcaseLockController.instance.restore();
      await tester.pump();
      expect(find.byKey(const Key('v125_import_locked')), findsOneWidget);
      expect(find.textContaining('本次导入报告'), findsNothing);
      locked = false;
      await GuestShowcaseLockController.instance.restore();
      await tester.pumpAndSettle();
      expect(find.text('本次导入报告（共选 1 张）'), findsOneWidget);

      await tester.tap(find.byKey(const Key('v125_clear_reports')));
      await tester.pumpAndSettle();
      locked = true;
      await GuestShowcaseLockController.instance.restore();
      await tester.pump();
      await tester.tap(find.byKey(const Key('v125_confirm_clear_reports')));
      await tester.pumpAndSettle();
      expect(reloaded.reports, hasLength(2));
      locked = false;
      await GuestShowcaseLockController.instance.restore();
      await tester.pumpAndSettle();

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
      final photoId = library.albumById(album.albumId)!.photos.single.id;
      expect(
        await reloaded.beginBatch(
          batchId: 'third',
          targetAlbumId: album.albumId,
          totalRequested: 1,
        ),
        isTrue,
      );
      expect(
        await reloaded.planChunk(
          batchId: 'third',
          operationId: 'op_third',
          chunkIndex: 0,
          attemptId: 0,
          sourceIndices: [0],
        ),
        isTrue,
      );
      expect(
        await reloaded.commitChunk(
          batchId: 'third',
          operationId: 'op_third',
          outcomes: {0: 'imported'},
          photoIds: {0: photoId},
          ackPending: false,
        ),
        isTrue,
      );
      expect(
        await reloaded.finishBatch(batchId: 'third', remainingOutcomes: {}),
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('v125_import_report_third')),
        findsOneWidget,
      );
      await library.deletePhotos(
        albumId: album.albumId,
        photoIds: [photoId],
        deleteLocalFiles: false,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('v125_import_report_third')),
        findsNothing,
      );

      await tester.tap(find.byKey(const Key('v125_clear_reports')));
      await tester.pumpAndSettle();
      expect(reloaded.reports, hasLength(3));
      await tester.tap(find.byKey(const Key('v125_confirm_clear_reports')));
      await tester.pumpAndSettle();
      expect(reloaded.reports.map((report) => report.batchId), ['third']);
      final afterClear = ImportReportHistoryStore.forTesting();
      await afterClear.load();
      expect(afterClear.reports.map((report) => report.batchId), ['third']);

      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.resetForTesting();
      library.dispose();
    },
  );
}
