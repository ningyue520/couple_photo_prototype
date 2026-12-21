import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/pages/guest_showcase_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_guard.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/floating_import_progress_pill.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// V12.5 Stage E (Google) independent Flutter tests for:
/// - I3 import crash/recovery ordering (forbid ACK when report write fails,
///   idempotent triage recovery without reverting completed items, target album invalidation,
///   and active reader / concurrent transfer orphan cleanup guards);
/// - F2 guest showcase lock immediate masking of reports, names, counts, thumbnails,
///   late async notifications, and post-unlock reload against current authorized library.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const vaultChannel = MethodChannel('couple_photo_prototype/vault');
  const mediaChannel = MethodChannel('couple_photo_prototype/media_import');

  late Map<String, String> diskFiles;
  late Set<String> failWritesFor;
  late bool nativeGuestLocked;

  setUp(() {
    diskFiles = <String, String>{};
    failWritesFor = <String>{};
    nativeGuestLocked = false;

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
              if (existing == null) return {'ok': true, 'exists': false};
              return {'ok': true, 'exists': true, 'content': existing};
            case 'writeDetailed':
              if (fileName == null || failWritesFor.contains(fileName)) {
                return {'ok': false, 'errorCode': 'disk_full'};
              }
              diskFiles[fileName] = args['content'] as String;
              return {'ok': true};
            case 'read':
              return fileName == null ? null : diskFiles[fileName];
            case 'write':
              if (fileName == null || failWritesFor.contains(fileName)) {
                return false;
              }
              diskFiles[fileName] = args['content'] as String;
              return true;
            default:
              return null;
          }
        });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mediaChannel, (call) async {
          if (call.method == 'deletePrivateFile') {
            return <String, Object?>{'deleted': true, 'alreadyAbsent': false};
          }
          return null;
        });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(vaultChannel, (call) async {
          switch (call.method) {
            case 'guestStatus':
              return <String, Object?>{
                'locked': nativeGuestLocked,
                'biometric': false,
                'primary': true,
              };
            case 'guestBegin':
              nativeGuestLocked = true;
              return true;
            case 'guestExit':
              final args = (call.arguments as Map?) ?? const {};
              if (args['pin'] == '246810') {
                nativeGuestLocked = false;
                return true;
              }
              return false;
            default:
              return null;
          }
        });
  });

  tearDown(() async {
    nativeGuestLocked = false;
    await GuestShowcaseLockController.instance.restore();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mediaChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(vaultChannel, null);
  });

  test(
    'I3: ACK is strictly forbidden when report persistence fails, and target album loss blocks commit',
    () async {
      final reportStore = ImportReportHistoryStore.forTesting();
      final triageStore = ImportTriageStore.forTesting();
      final libraryStore = AlbumLibraryStore();
      diskFiles['library_state.json'] = jsonEncode({
        'schemaVersion': 3,
        'albums': [
          {'albumId': 'alb_i3', 'title': 'I3 Album', 'photos': <Object>[]},
        ],
        'trashItems': <Object>[],
      });
      await libraryStore.load();

      final ackedOps = <String>[];
      var chunkCalls = 0;

      // Fail writeDetailed for import_report_history.json right after planChunk succeeds
      final coordinator = BackgroundImportCoordinator.forTesting(
        reportStore: reportStore,
        triageStore: triageStore,
        completedDisplayDuration: Duration.zero,
        acknowledgeImporter: (opId) async {
          ackedOps.add(opId);
          return true;
        },
        batchImporter: (uris, {required spaceSaver, required maxCount}) async {
          chunkCalls++;
          // Inject disk_full on report commit after native copy completes
          failWritesFor.add('import_report_history.json');
          return MediaImportResult(
            operationId: '11111111-1111-4111-8111-111111111111',
            status: MediaImportStatus.success,
            failureCount: 0,
            photos: const [
              ImportedPhotoRecord(
                path: '/data/user/0/app/files/user_photos/op1.0.photo',
                width: 640,
                height: 480,
                aspectHint: '4:3',
                dateLabel: '2026.12.21',
                timeLabel: '13:30',
                createdAtMs: 1700000000000,
                takenAtMs: 1700000000000,
                operationId: '11111111-1111-4111-8111-111111111111',
                itemIndex: 0,
              ),
            ],
            journalPersisted: true,
          );
        },
      );

      final completer = Completer<BackgroundImportSummary>();
      coordinator.enqueueUriImport(
        uris: const ['content://synthetic/i3_0.jpg'],
        targetAlbumId: 'alb_i3',
        targetAlbumTitle: 'I3 Album',
        libraryStore: libraryStore,
        onCompleted: completer.complete,
      );

      final summary = await completer.future.timeout(
        const Duration(seconds: 5),
      );
      expect(chunkCalls, 1);
      expect(summary.persistenceFailed, isTrue);
      expect(
        ackedOps,
        isEmpty,
        reason: 'Native journal must NEVER be ACKed before report persistence succeeds',
      );

      // Re-enable report writes; verify deleting target album before completion also prevents ACK.
      failWritesFor.clear();
      final completer2 = Completer<BackgroundImportSummary>();
      final coordinator2 = BackgroundImportCoordinator.forTesting(
        reportStore: ImportReportHistoryStore.forTesting(),
        triageStore: triageStore,
        completedDisplayDuration: Duration.zero,
        acknowledgeImporter: (opId) async {
          ackedOps.add(opId);
          return true;
        },
        batchImporter: (uris, {required spaceSaver, required maxCount}) async {
          // Delete target album mid-flight (simulating target album invalidation during recovery/import)
          await libraryStore.deleteAlbum('alb_i3');
          return MediaImportResult(
            operationId: '22222222-2222-4222-8222-222222222222',
            status: MediaImportStatus.success,
            failureCount: 0,
            photos: const [
              ImportedPhotoRecord(
                path: '/data/user/0/app/files/user_photos/op2.0.photo',
                width: 640,
                height: 480,
                aspectHint: '4:3',
                dateLabel: '2026.12.21',
                timeLabel: '13:31',
                createdAtMs: 1700000001000,
                takenAtMs: 1700000001000,
                operationId: '22222222-2222-4222-8222-222222222222',
                itemIndex: 0,
              ),
            ],
            journalPersisted: true,
          );
        },
      );
      coordinator2.enqueueUriImport(
        uris: const ['content://synthetic/i3_1.jpg'],
        targetAlbumId: 'alb_i3',
        targetAlbumTitle: 'I3 Album',
        libraryStore: libraryStore,
        onCompleted: completer2.complete,
      );
      final summary2 = await completer2.future.timeout(
        const Duration(seconds: 5),
      );
      expect(summary2.persistenceFailed, isTrue);
      expect(ackedOps, isEmpty);

      coordinator.dispose();
      coordinator2.dispose();
    },
  );

  test(
    'I3: repeated operation recovery is idempotent and never reverts already-completed triage photos',
    () async {
      final triageStore = ImportTriageStore.forTesting();
      await triageStore.recordOperationChunk(
        operationId: 'op_idem_1',
        createdAtMs: 1700000000000,
        photoIds: const ['photo_done_1', 'photo_pending_2'],
      );
      final changed = await triageStore.setCompleted(
        batchId: 'op_triage:op_idem_1',
        photoIds: const ['photo_done_1'],
        completed: true,
        canView: (_) => true,
      );
      expect(changed, 1);

      // Re-run recovery for the same operation and even a second recovery carrying the same photo IDs
      await triageStore.recordOperationChunk(
        operationId: 'op_idem_1',
        createdAtMs: 1700000005000,
        photoIds: const ['photo_done_1', 'photo_pending_2'],
      );
      await triageStore.recordOperationChunk(
        operationId: 'op_idem_2',
        createdAtMs: 1700000006000,
        photoIds: const ['photo_done_1', 'photo_new_3'],
      );

      final batches = await triageStore.visibleBatches((_) => true);
      final allPending = batches.expand((b) => b.pendingPhotoIds).toList();
      final allCompleted = batches.expand((b) => b.completedPhotoIds).toList();

      expect(allCompleted, const ['photo_done_1']);
      expect(
        allPending,
        containsAll(<String>['photo_pending_2', 'photo_new_3']),
      );
      expect(
        allPending.contains('photo_done_1'),
        isFalse,
        reason: 'Already triaged photo must never revert to pending',
      );
    },
  );

  test(
    'I3: MediaReferenceGuard blocks deletion and hash cleanup while active transfer/reader lease is held',
    () async {
      final libraryStore = AlbumLibraryStore();
      diskFiles['library_state.json'] = jsonEncode({
        'schemaVersion': 3,
        'albums': [
          {
            'albumId': 'alb_guard',
            'title': 'Guard Album',
            'photos': [
              {
                'id': 'p_shared_1',
                'assetPath': '/data/user/0/app/files/user_photos/shared_a.photo',
                'sha256': 'a' * 64,
              },
            ],
          },
        ],
        'trashItems': <Object>[],
      });
      await libraryStore.load();

      // Active reader/transfer lease held -> eligibleHashes MUST return empty set!
      final release = MediaReferenceGuard.acquire();
      try {
        expect(
          MediaReferenceGuard.eligibleHashes(
            recoverable: {'b' * 64, 'c' * 64},
            protected: {'a' * 64},
          ),
          isEmpty,
        );
      } finally {
        release();
      }

      // After lease release, protected hash still stays excluded while truly orphan hash is eligible.
      expect(
        MediaReferenceGuard.eligibleHashes(
          recoverable: {'a' * 64, 'b' * 64},
          protected: {'a' * 64},
        ),
        equals({'b' * 64}),
      );

      // Concurrent storage freeze blocks locked maintenance/orphan purge.
      var purgeCalls = 0;
      final res = await runLockedDuplicateMaintenanceAndOrphanPurge<int>(
        libraryStore: libraryStore,
        shouldContinue: () => false,
        collectActiveMediaPaths: () async =>
            libraryStore.collectAllActiveMediaPaths(),
        purgeOrphanMedia: (_) async {
          purgeCalls++;
          return 1;
        },
      );
      expect(res.report, isNull);
      expect(purgeCalls, 0);
    },
  );

  testWidgets(
    'F2: guest lock immediately masks reports, album names, counts, and late notifications; unlock reloads current authorized library',
    (tester) async {
      final libraryStore = AlbumLibraryStore();
      diskFiles['library_state.json'] = jsonEncode({
        'schemaVersion': 3,
        'albums': [
          {
            'albumId': 'alb_f2',
            'title': 'Private Trip Name',
            'photos': [
              {
                'id': 'p_f2_1',
                'assetPath': 'assets/images/sample_01.jpg',
                'dateLabel': '2026.12.21',
                'sha256': '1' * 64,
              },
              {
                'id': 'p_f2_2',
                'assetPath': 'assets/images/sample_02.jpg',
                'dateLabel': '2026.12.21',
                'sha256': '2' * 64,
              },
            ],
          },
        ],
        'trashItems': <Object>[],
      });
      await libraryStore.load();

      final reportStore = ImportReportHistoryStore.forTesting();
      final triageStore = ImportTriageStore.forTesting();
      expect(
        await reportStore.beginBatch(
          batchId: 'batch_f2',
          targetAlbumId: 'alb_f2',
          totalRequested: 2,
        ),
        isTrue,
      );
      expect(
        await reportStore.planChunk(
          batchId: 'batch_f2',
          operationId: 'op_f2',
          chunkIndex: 0,
          attemptId: 0,
          sourceIndices: const [0, 1],
        ),
        isTrue,
      );
      expect(
        await reportStore.commitChunk(
          batchId: 'batch_f2',
          operationId: 'op_f2',
          ackPending: false,
          outcomes: const {0: 'imported', 1: 'imported'},
          photoIds: const {0: 'p_f2_1', 1: 'p_f2_2'},
        ),
        isTrue,
      );
      expect(
        await reportStore.finishBatch(
          batchId: 'batch_f2',
          remainingOutcomes: const {},
        ),
        isTrue,
      );
      await triageStore.recordBatch(
        id: 'triage_f2',
        createdAtMs: 1700000000000,
        photoIds: const ['p_f2_1', 'p_f2_2'],
      );

      final coordinator = BackgroundImportCoordinator.forTesting(
        reportStore: reportStore,
        triageStore: triageStore,
        completedDisplayDuration: Duration.zero,
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: libraryStore.effectiveGalleryTheme(),
      );

      await tester.pumpWidget(
        GuestShowcaseBoundary(
          child: MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  V124ImportTriageSheetBody(
                    theme: theme,
                    libraryStore: libraryStore,
                    coordinator: coordinator,
                    triageStore: triageStore,
                    historyStore: reportStore,
                  ),
                  FloatingImportProgressPill(
                    theme: theme,
                    coordinator: coordinator,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Unlocked baseline: report & triage batch (2 pending) visible
      expect(find.byKey(const ValueKey<String>('v125_import_report_batch_f2')), findsOneWidget);
      expect(find.textContaining('待整理 2 张'), findsOneWidget);

      // Engage Guest Lock!
      nativeGuestLocked = true;
      await GuestShowcaseLockController.instance.restore();
      await tester.pumpAndSettle();

      // Report chips, counts, album names, and floating pill MUST NOT be visible under guest lock.
      expect(find.byKey(const Key('v125_import_locked'), skipOffstage: false), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('v125_import_report_batch_f2')), findsNothing);
      expect(find.textContaining('Private Trip Name'), findsNothing);
      expect(find.textContaining('待整理 2 张'), findsNothing);
      expect(find.byKey(const Key('floating_import_progress_pill')), findsNothing);

      // Late async notification arriving while locked must NOT leak through guest mask.
      await reportStore.beginBatch(
        batchId: 'batch_late_secret',
        targetAlbumId: 'alb_removed_secret',
        totalRequested: 1,
      );
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('v125_import_report_batch_late_secret')), findsNothing);
      expect(find.textContaining('Private Trip Name'), findsNothing);

      // While locked, simulate p_f2_2 being moved to trash / Vault (removed from public album)
      await libraryStore.deletePhotos(
        albumId: 'alb_f2',
        photoIds: const ['p_f2_2'],
        deleteLocalFiles: false,
      );
      await tester.pump();

      // Unlock guest lock via owner PIN -> must reload against CURRENT authorized library
      final unlocked = await GuestShowcaseLockController.instance.verify(pin: '246810');
      expect(unlocked, isTrue);
      await tester.pumpAndSettle();

      // After unlock: p_f2_2 was removed/moved to trash, so triage now shows only 1 pending photo,
      // and batch_f2 (whose photoIds include now-removed p_f2_2) is suppressed by _visibleHistoryReports!
      expect(find.textContaining('待整理 1 张'), findsOneWidget);
      expect(find.textContaining('待整理 2 张'), findsNothing);
      expect(find.byKey(const ValueKey<String>('v125_import_report_batch_f2')), findsNothing);
      expect(find.byKey(const ValueKey<String>('v125_import_report_batch_late_secret')), findsNothing);

      coordinator.dispose();
    },
  );
}
