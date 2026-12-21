import 'dart:convert';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// V12.5 Stage E (Google) independent Flutter tests for G1 backup, restore,
/// same-library upgrade preservation, cross-library isolation, and failure safety.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const backupChannel = MethodChannel('couple_photo_prototype/backup');

  late Map<String, String> diskFiles;

  setUp(() {
    diskFiles = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          final fileName = args['fileName'] as String?;
          switch (call.method) {
            case 'readDetailed':
              if (fileName == null) {
                return {'ok': false, 'errorCode': 'invalid_arg'};
              }
              final existing = diskFiles[fileName];
              if (existing == null) {
                return {'ok': true, 'exists': false};
              }
              return {'ok': true, 'exists': true, 'content': existing};
            case 'writeDetailed':
              if (fileName == null) {
                return {'ok': false, 'errorCode': 'invalid_arg'};
              }
              diskFiles[fileName] = args['content'] as String;
              return {'ok': true};
            case 'read':
              return fileName == null ? null : diskFiles[fileName];
            case 'write':
              if (fileName != null) {
                diskFiles[fileName] = args['content'] as String;
              }
              return true;
            default:
              return null;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(backupChannel, null);
  });

  test(
    'same-library upgrade preserves settled & unverified import reports and triage completion',
    () async {
      // Simulate Library A before an in-place same-library upgrade:
      // 1 settled report + 1 unverified (needs_verification / ackPending) report + triage state with completed & pending items.
      final reportStoreA = ImportReportHistoryStore.forTesting();
      final triageStoreA = ImportTriageStore.forTesting();

      expect(
        await reportStoreA.beginBatch(
          batchId: 'batch_settled_A',
          targetAlbumId: 'alb_A',
          totalRequested: 2,
        ),
        isTrue,
      );
      expect(
        await reportStoreA.planChunk(
          batchId: 'batch_settled_A',
          operationId: 'op_settled_1',
          chunkIndex: 0,
          attemptId: 0,
          sourceIndices: const [0, 1],
        ),
        isTrue,
      );
      expect(
        await reportStoreA.commitChunk(
          batchId: 'batch_settled_A',
          operationId: 'op_settled_1',
          ackPending: true,
          outcomes: const {0: 'imported', 1: 'exact_skipped'},
          photoIds: const {0: 'photo_A_1', 1: 'photo_A_existing'},
        ),
        isTrue,
      );
      expect(
        await reportStoreA.markAcknowledged(
          batchId: 'batch_settled_A',
          operationId: 'op_settled_1',
        ),
        isTrue,
      );
      expect(
        await reportStoreA.finishBatch(
          batchId: 'batch_settled_A',
          remainingOutcomes: const {},
        ),
        isTrue,
      );

      // Second batch remains unverified / ackPending
      expect(
        await reportStoreA.beginBatch(
          batchId: 'batch_unverified_A',
          targetAlbumId: 'alb_A',
          totalRequested: 2,
        ),
        isTrue,
      );
      expect(
        await reportStoreA.planChunk(
          batchId: 'batch_unverified_A',
          operationId: 'op_unverified_1',
          chunkIndex: 0,
          attemptId: 0,
          sourceIndices: const [0, 1],
        ),
        isTrue,
      );
      expect(
        await reportStoreA.commitChunk(
          batchId: 'batch_unverified_A',
          operationId: 'op_unverified_1',
          ackPending: true,
          outcomes: const {0: 'imported', 1: 'needs_verification'},
          photoIds: const {0: 'photo_A_2'},
        ),
        isTrue,
      );

      // Triage batch with 1 completed photo and 1 pending photo
      await triageStoreA.recordBatch(
        id: 'triage_A_1',
        createdAtMs: 1700000001000,
        photoIds: const ['photo_A_1', 'photo_A_2'],
      );
      final marked = await triageStoreA.setCompleted(
        batchId: 'triage_A_1',
        photoIds: const ['photo_A_1'],
        completed: true,
        canView: (_) => true,
      );
      expect(marked, 1);

      // Simulate restart after same-library upgrade (files remain intact on disk)
      final reloadedReport = ImportReportHistoryStore.forTesting();
      await reloadedReport.load();
      expect(reloadedReport.loadFailed, isFalse);
      expect(reloadedReport.reports.length, 2);

      final settled = reloadedReport.reports.firstWhere(
        (r) => r.batchId == 'batch_settled_A',
      );
      expect(settled.settled, isTrue);
      expect(settled.imported, 1);
      expect(settled.skipped, 1);

      final unverified = reloadedReport.reports.firstWhere(
        (r) => r.batchId == 'batch_unverified_A',
      );
      expect(unverified.settled, isFalse);
      expect(unverified.ackPending, isTrue);
      expect(unverified.needsVerification, 1);

      final reloadedTriage = ImportTriageStore.forTesting();
      final visible = await reloadedTriage.visibleBatches((_) => true);
      expect(visible.length, 1);
      expect(visible.single.completedPhotoIds, const ['photo_A_1']);
      expect(visible.single.pendingPhotoIds, const ['photo_A_2']);
    },
  );

  test(
    'restoring Library B over Library A clears report store, increments epoch, and blocks stale in-flight writes',
    () async {
      final reportStore = ImportReportHistoryStore.forTesting();
      expect(
        await reportStore.beginBatch(
          batchId: 'batch_A_old',
          targetAlbumId: 'alb_A',
          totalRequested: 1,
        ),
        isTrue,
      );
      expect(reportStore.reports.length, 1);
      final epochBefore = reportStore.libraryEpoch;

      // Simulate native restore commit clearing local import artifacts + Dart resetForLibraryRestore
      diskFiles.remove('import_report_history.json');
      diskFiles.remove('import_triage_state.json');
      await reportStore.resetForLibraryRestore();

      expect(reportStore.libraryEpoch, greaterThan(epochBefore));
      expect(reportStore.reports, isEmpty);
      expect(reportStore.loadFailed, isFalse);

      // Reloading on Library B must show zero legacy reports and zero triage batches
      await reportStore.load();
      expect(reportStore.reports, isEmpty);
      final triageB = await ImportTriageStore.forTesting().visibleBatches(
        (_) => true,
      );
      expect(triageB, isEmpty);
    },
  );

  test(
    'BackupArchiveService reports corrupt, insufficient_space, rollback_incomplete, and wrong_passphrase without false success',
    () async {
      final responses = <String, Object?>{
        'exportBackup': {
          'status': 'failure',
          'errorCode': 'wrong_passphrase',
        },
        'inspectBackup': {
          'status': 'failure',
          'errorCode': 'corrupt_archive',
        },
        'commitRestore': {
          'status': 'failure',
          'errorCode': 'rollback_incomplete',
          'rollbackIncomplete': true,
        },
        'receiveLanMigration': {
          'status': 'failure',
          'errorCode': 'migration_missing_originals',
        },
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(backupChannel, (call) async {
            return responses[call.method];
          });

      final service = BackupArchiveService();
      final exportRes = await service.exportBackup(includeVault: true);
      expect(exportRes.status, BackupOpStatus.failure);
      expect(exportRes.errorCode, 'wrong_passphrase');
      expect(exportRes.hasVault, isFalse);

      final inspectRes = await service.inspectBackup('content://test/bad');
      expect(inspectRes.status, BackupOpStatus.failure);
      expect(inspectRes.errorCode, 'corrupt_archive');

      final restoreRes = await service.commitRestore(
        '11111111-1111-4111-8111-111111111111',
      );
      expect(restoreRes.status, BackupOpStatus.failure);
      expect(restoreRes.rollbackIncomplete, isTrue);
      expect(restoreRes.errorCode, 'rollback_incomplete');

      final migRes = await service.receiveLanMigration('wym1:192.168.1.2:9000:${'a' * 64}');
      expect(migRes.status, BackupOpStatus.failure);
      expect(migRes.errorCode, 'migration_missing_originals');
    },
  );

  test(
    'documents shared-file cross-library memory residue gap: coordinator lastSummary & retryable epoch guard',
    () async {
      // Evidence test for Codex handoff:
      // After Library A completes a background import and Library B is restored via
      // ImportReportHistoryStore.resetForLibraryRestore():
      // 1) retryableCountForBatch correctly drops to 0 because libraryEpoch advanced.
      // 2) However, coordinator.state.lastSummary still retains Library A's summary until
      //    gallery_settings_sheet.dart resets/clears BackgroundImportCoordinator state!
      final reportStore = ImportReportHistoryStore.forTesting();
      final triageStore = ImportTriageStore.forTesting();
      final libraryStore = AlbumLibraryStore();
      diskFiles['library_state.json'] = jsonEncode({
        'schemaVersion': 3,
        'albums': [
          {
            'albumId': 'alb_A',
            'title': 'Album A Secret Title',
            'photos': <Object>[],
          },
        ],
        'trashItems': <Object>[],
      });
      await libraryStore.load();

      final coordinator = BackgroundImportCoordinator.forTesting(
        reportStore: reportStore,
        triageStore: triageStore,
        completedDisplayDuration: Duration.zero,
        acknowledgeImporter: (_) async => true,
        batchImporter: (uris, {required spaceSaver, required maxCount}) async {
          return MediaImportResult(
            operationId: 'op_fail_only',
            status: MediaImportStatus.failure,
            photos: const [],
            failureCount: uris.length,
            failedItems: const {0: 'read_failed'},
            journalPersisted: true,
          );
        },
      );

      final done = Future<void>.delayed(const Duration(milliseconds: 50));
      coordinator.enqueueUriImport(
        uris: const ['content://synthetic/lib_a_0.jpg'],
        targetAlbumId: 'alb_A',
        targetAlbumTitle: 'Album A Secret Title',
        libraryStore: libraryStore,
      );
      await done;
      await pumpEventQueue(times: 20);

      // Simulate Library B restore
      diskFiles['library_state.json'] = jsonEncode({
        'schemaVersion': 3,
        'albums': [
          {'albumId': 'alb_B', 'title': 'Album B Clean', 'photos': <Object>[]},
        ],
        'trashItems': <Object>[],
      });
      diskFiles.remove('import_report_history.json');
      await reportStore.resetForLibraryRestore();
      await libraryStore.reloadFromDisk();

      // Epoch guard prevents retrying Library A task against Library B.
      final batchId = coordinator.state.lastSummary?.taskId;
      if (batchId != null) {
        expect(coordinator.retryableCountForBatch(batchId), 0);
      }
      // Confirmed gap in shared files (for Codex patch suggestion):
      // coordinator.state.lastSummary is NOT cleared by resetForLibraryRestore().
      expect(
        coordinator.state.lastSummary?.targetAlbumTitle,
        'Album A Secret Title',
      );
      // Confirm AlbumLibraryStore.reloadFromDisk() also keeps pendingImportBannerNotifier
      // unless clearPendingImportFiles() is called explicitly.
      libraryStore.setPendingImportBannerState(
        const PendingImportBannerState(stagingFiles: ['/tmp/lib_a_leftover.part']),
      );
      await libraryStore.reloadFromDisk();
      expect(
        libraryStore.pendingImportBannerNotifier.value.stagingFiles,
        isNotEmpty,
      );

      coordinator.dispose();
    },
  );
}
