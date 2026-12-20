import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const EventChannel _progressChannel = EventChannel(
  'couple_photo_prototype/media_progress',
);

Map<String, Object?> _syntheticPhotoMap(int localIndex, String opId) {
  return <String, Object?>{
    'path': '/private/user_photos/$opId.$localIndex.photo',
    'width': 1200,
    'height': 1600,
    'aspectHint': 'portrait',
    'dateLabel': '2026.12.20',
    'timeLabel': '10:30',
    'createdAtMs': 1797750000000 + localIndex,
    'mediaType': 'still',
  };
}

ImportedPhotoRecord _syntheticRecord(int localIndex, {required String opId}) {
  return ImportedPhotoRecord.fromMap(
    _syntheticPhotoMap(localIndex, opId),
    operationId: opId,
    itemIndex: localIndex,
  );
}

List<String> _syntheticUris(String prefix, int count) {
  return List<String>.generate(
    count,
    (index) => 'content://synthetic.test/$prefix/item_$index',
    growable: false,
  );
}

Future<T> _pumpUntilCompleted<T>(
  WidgetTester tester,
  Completer<T> completer, {
  int maxPumps = 40,
}) async {
  for (var i = 0; i < maxPumps && !completer.isCompleted; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
  expect(completer.isCompleted, isTrue);
  return completer.future;
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockStreamHandler(_progressChannel, null);
  });

  group('V12.5 Stage 0 Baseline - BackgroundImportCoordinator (5232)', () {
    testWidgets(
      'BASELINE OBSERVATION (5232) B-01: report disappears after 2.4s auto-dismiss',
      (tester) async {
        // BASELINE OBSERVATION (5232): BackgroundImportCoordinator defaults to
        // completedDisplayDuration = 2400ms and emits BackgroundImportState.idle
        // (lastSummary == null), causing V124ImportTriageSheetBody to hide the
        // entire import report. Do NOT freeze this behavior as V12.5 acceptance.
        final files = <String, String>{
          'library_state.json': jsonEncode(<String, Object?>{
            'albums': <Object?>[
              buildTestSeasideAlbum().copyWith(albumId: 'album_b01').toJson(),
            ],
          }),
        };
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = call.arguments as Map<Object?, Object?>?;
          final name = args?['fileName'] as String? ?? '';
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': true,
              'exists': files.containsKey(name),
              'content': files[name],
            };
          }
          if (call.method == 'writeDetailed') {
            files[name] = args?['content'] as String? ?? '';
            return const <String, Object?>{'ok': true};
          }
          return true;
        });

        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        final triage = ImportTriageStore.forTesting();
        final coordinator = BackgroundImportCoordinator.forTesting(
          triageStore: triage,
          // Keep the production default 2400ms duration.
          batchImporter:
              (uris, {required spaceSaver, required maxCount}) async {
                return MediaImportResult(
                  operationId: 'op_b01_0',
                  status: MediaImportStatus.success,
                  photos: <ImportedPhotoRecord>[
                    for (var i = 0; i < uris.length; i++)
                      _syntheticRecord(i, opId: 'op_b01_0'),
                  ],
                  failureCount: 0,
                );
              },
          acknowledgeImporter: (_) async => true,
        );
        addTearDown(() {
          coordinator.dispose();
          library.dispose();
        });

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

        final completed = Completer<BackgroundImportSummary>();
        coordinator.enqueueUriImport(
          uris: _syntheticUris('b01', 3),
          targetAlbumId: 'album_b01',
          targetAlbumTitle: 'Synthetic Album',
          libraryStore: library,
          onCompleted: completed.complete,
        );
        final summary = await _pumpUntilCompleted(tester, completed);
        await tester.pump();

        expect(summary.succeededCount, 3);
        expect(coordinator.state.status, BackgroundImportStatus.completed);
        expect(coordinator.state.lastSummary, isNotNull);
        expect(coordinator.state.lastSummary!.taskId, summary.taskId);
        expect(
          find.byKey(const Key('v124_import_report_card')),
          findsOneWidget,
        );

        // _pumpUntilCompleted advanced 1ms after the 2400ms timer started at t=0.
        // At t=2399ms (1 + 2398ms), summary and report are still visible.
        await tester.pump(const Duration(milliseconds: 2398));
        expect(coordinator.state.status, BackgroundImportStatus.completed);
        expect(coordinator.state.lastSummary, isNotNull);
        expect(
          find.byKey(const Key('v124_import_report_card')),
          findsOneWidget,
        );

        // At t=2400ms, the auto-dismiss timer resets state to idle and clears lastSummary.
        await tester.pump(const Duration(milliseconds: 1));
        expect(coordinator.state.status, BackgroundImportStatus.idle);
        expect(coordinator.state.isVisible, isFalse);
        expect(coordinator.state.lastSummary, isNull);
        expect(find.byKey(const Key('v124_import_report_card')), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'BASELINE OBSERVATION (5232) B-02: partial failures are mislabeled as skipped and exact skip is unimplemented',
      (tester) async {
        // BASELINE OBSERVATION (5232): BackgroundImportState.displayLabel renders
        // explicit failures as "跳过 $failed 张", while no exact-skip classification
        // exists yet (V124ImportTriageSheetBody hardcodes skippedCount: 0).
        // Do NOT simulate exact-skip as implemented.
        final files = <String, String>{
          'library_state.json': jsonEncode(<String, Object?>{
            'albums': <Object?>[
              buildTestSeasideAlbum().copyWith(albumId: 'album_b02').toJson(),
            ],
          }),
        };
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final args = call.arguments as Map<Object?, Object?>?;
          final name = args?['fileName'] as String? ?? '';
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': true,
              'exists': files.containsKey(name),
              'content': files[name],
            };
          }
          if (call.method == 'writeDetailed') {
            files[name] = args?['content'] as String? ?? '';
            return const <String, Object?>{'ok': true};
          }
          return true;
        });

        final library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        final triage = ImportTriageStore.forTesting();
        final coordinator = BackgroundImportCoordinator.forTesting(
          completedDisplayDuration: Duration.zero,
          triageStore: triage,
          batchImporter:
              (uris, {required spaceSaver, required maxCount}) async {
                return MediaImportResult(
                  operationId: 'op_b02_0',
                  status: MediaImportStatus.partial,
                  photos: <ImportedPhotoRecord>[
                    for (var i = 0; i < 6; i++)
                      _syntheticRecord(i, opId: 'op_b02_0'),
                  ],
                  failureCount: 2,
                  failedItems: const <int, String>{
                    6: 'permission_denied',
                    7: 'io_error',
                  },
                );
              },
          acknowledgeImporter: (_) async => true,
        );
        addTearDown(() {
          coordinator.dispose();
          library.dispose();
        });

        final completed = Completer<BackgroundImportSummary>();
        coordinator.enqueueUriImport(
          uris: _syntheticUris('b02', 8),
          targetAlbumId: 'album_b02',
          targetAlbumTitle: 'Synthetic Album',
          libraryStore: library,
          onCompleted: completed.complete,
        );
        final summary = await _pumpUntilCompleted(tester, completed);
        await tester.pump();

        expect(summary.totalRequested, 8);
        expect(summary.succeededCount, 6);
        expect(summary.failedCount, 2);
        expect(summary.failureRecords.length, 2);
        expect(coordinator.state.status, BackgroundImportStatus.partial);
        expect(coordinator.state.failed, 2);
        // Baseline defect under characterization: failures are labeled "跳过".
        expect(coordinator.state.displayLabel, '已收入 6 张，跳过 2 张');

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

        expect(
          find.byKey(const Key('v124_import_report_card')),
          findsOneWidget,
        );
        // The report renders failedCount = 2 and has no exact-skip count.
        expect(find.textContaining('失败 2'), findsWidgets);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      'BASELINE OBSERVATION (5232) B-03: starting a next batch clears previous retryable failure sources',
      () async {
        // BASELINE OBSERVATION (5232): enqueueUriImport immediately resets
        // _retryableImport = null and subsequent completion overwrites lastSummary.
        var callCount = 0;
        final completions = <BackgroundImportSummary>[];
        final doneStream = StreamController<BackgroundImportSummary>.broadcast();
        final coordinator = BackgroundImportCoordinator.forTesting(
          completedDisplayDuration: Duration.zero,
          acknowledgeImporter: (_) async => true,
          batchImporter:
              (uris, {required spaceSaver, required maxCount}) async {
                callCount++;
                if (callCount == 1) {
                  return MediaImportResult(
                    operationId: 'op_b03_batch1',
                    status: MediaImportStatus.partial,
                    photos: <ImportedPhotoRecord>[
                      _syntheticRecord(0, opId: 'op_b03_batch1'),
                    ],
                    failureCount: 2,
                    failedItems: const <int, String>{
                      1: 'io_error',
                      2: 'permission_denied',
                    },
                  );
                }
                return MediaImportResult(
                  operationId: 'op_b03_batch2',
                  status: MediaImportStatus.success,
                  photos: <ImportedPhotoRecord>[
                    _syntheticRecord(0, opId: 'op_b03_batch2'),
                  ],
                  failureCount: 0,
                );
              },
        );
        addTearDown(() async {
          coordinator.dispose();
          await doneStream.close();
        });

        final firstDone = doneStream.stream.first;
        final batch1Id = coordinator.enqueueUriImport(
          uris: _syntheticUris('b03_1', 3),
          targetAlbumId: 'album_b03',
          onBatchImported: (_, _) {},
          onCompleted: (summary) {
            completions.add(summary);
            doneStream.add(summary);
          },
        );
        final summary1 = await firstDone;
        await Future<void>.delayed(Duration.zero);

        expect(summary1.taskId, batch1Id);
        expect(summary1.failedCount, 2);
        expect(summary1.retryableCount, 2);
        expect(coordinator.state.lastSummary?.taskId, batch1Id);

        // Start a second batch before retrying batch 1 failures.
        final secondDone = doneStream.stream.first;
        final batch2Id = coordinator.enqueueUriImport(
          uris: _syntheticUris('b03_2', 1),
          targetAlbumId: 'album_b03',
          onBatchImported: (_, _) {},
          onCompleted: (summary) {
            completions.add(summary);
            doneStream.add(summary);
          },
        );

        // Immediately cleared upon enqueueing batch 2.
        expect(
          coordinator.retryFailed(batch1Id, onBatchImported: (_, _) {}),
          isNull,
        );

        final summary2 = await secondDone;
        await Future<void>.delayed(Duration.zero);

        expect(summary2.taskId, batch2Id);
        expect(summary2.succeededCount, 1);
        expect(
          coordinator.retryFailed(batch1Id, onBatchImported: (_, _) {}),
          isNull,
        );
        expect(coordinator.state.lastSummary?.taskId, batch2Id);
        expect(coordinator.state.lastSummary?.failedCount, 0);
        expect(callCount, 2);
      },
    );

    test(
      'BASELINE OBSERVATION (5232) B-04a & B-04b: 3x100 batches use 39 chunks while single 300 injection uses 38 chunks',
      () async {
        // Exercises the real MediaImportService.importUrisDetailed channel
        // serialization and BackgroundImportCoordinator default chunkSize (8).
        // Exact-skip is not implemented in 5232, so only succeeded and failed
        // items are constructed here without faking skippedCount.
        messenger.setMockStreamHandler(
          _progressChannel,
          MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
        );

        Future<({
          int chunkCalls,
          List<int> chunkSizes,
          List<String> operationIds,
          List<BackgroundImportSummary> summaries,
        })> runScenario({
          required List<List<String>> batches,
          required Set<String> failingUris,
        }) async {
          final chunkSizes = <int>[];
          final operationIds = <String>[];
          final acknowledged = <String>[];
          var seq = 0;

          messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
            if (call.method == 'importUrisDetailed') {
              final args = call.arguments as Map<Object?, Object?>;
              final uris = (args['uris'] as List<Object?>).cast<String>();
              final maxCount = args['maxCount'] as int;
              expect(maxCount, uris.length);
              expect(
                uris.length,
                lessThanOrEqualTo(MediaImportService.maxImportBatchSize),
              );
              chunkSizes.add(uris.length);
              final opId = 'op_chunk_${++seq}';
              operationIds.add(opId);

              final items = <Map<String, Object?>>[];
              var successes = 0;
              var failures = 0;
              for (var i = 0; i < uris.length; i++) {
                if (failingUris.contains(uris[i])) {
                  failures++;
                  items.add(<String, Object?>{
                    'index': i,
                    'errorCode': 'io_error',
                  });
                } else {
                  successes++;
                  items.add(<String, Object?>{
                    'index': i,
                    'record': _syntheticPhotoMap(i, opId),
                  });
                }
              }
              final status = failures == 0
                  ? 'success'
                  : (successes > 0 ? 'partial' : 'failure');
              return <String, Object?>{
                'operationId': opId,
                'status': status,
                'items': items,
              };
            }
            if (call.method == 'acknowledgeImport') {
              final args = call.arguments as Map<Object?, Object?>;
              acknowledged.add(args['operationId'] as String);
              return true;
            }
            return null;
          });

          // Default batchImporter calls MediaImportService.instance.importUrisDetailed.
          final coordinator = BackgroundImportCoordinator.forTesting(
            completedDisplayDuration: Duration.zero,
          );
          final summaries = <BackgroundImportSummary>[];
          final allDone = Completer<void>();

          try {
            for (final uris in batches) {
              coordinator.enqueueUriImport(
                uris: uris,
                targetAlbumId: 'album_chunk_test',
                onBatchImported: (_, _) {},
                onCompleted: (summary) {
                  summaries.add(summary);
                  if (summaries.length == batches.length &&
                      !allDone.isCompleted) {
                    allDone.complete();
                  }
                },
              );
            }
            await allDone.future;
            await Future<void>.delayed(Duration.zero);
          } finally {
            coordinator.dispose();
          }

          expect(acknowledged.length, operationIds.length);
          return (
            chunkCalls: chunkSizes.length,
            chunkSizes: chunkSizes,
            operationIds: operationIds,
            summaries: summaries,
          );
        }

        // B-04a: Three user-sized batches of 100 items each (3x100).
        // Inject 2, 2, and 1 failures (total 5 failures, 295 successes) with
        // zero fabricated exact-skip items.
        final batch1 = _syntheticUris('user_batch_1', 100);
        final batch2 = _syntheticUris('user_batch_2', 100);
        final batch3 = _syntheticUris('user_batch_3', 100);
        final failing3x100 = <String>{
          batch1[10],
          batch1[99],
          batch2[0],
          batch2[50],
          batch3[95],
        };
        final result3x100 = await runScenario(
          batches: <List<String>>[batch1, batch2, batch3],
          failingUris: failing3x100,
        );

        // 100 / 8 = 12 chunks of 8 + 1 chunk of 4 = 13 chunks per batch -> 39 total.
        expect(result3x100.chunkCalls, 39);
        expect(result3x100.operationIds.toSet().length, 39);
        expect(
          result3x100.chunkSizes.where((size) => size == 8).length,
          36,
        );
        expect(
          result3x100.chunkSizes.where((size) => size == 4).length,
          3,
        );
        expect(
          result3x100.summaries.map((s) => s.succeededCount).toList(),
          <int>[98, 98, 99],
        );
        expect(
          result3x100.summaries.map((s) => s.failedCount).toList(),
          <int>[2, 2, 1],
        );

        // B-04b: Single coordinator injection of 300 items (1x300).
        final single300 = _syntheticUris('coordinator_300', 300);
        final failing1x300 = <String>{
          single300[0],
          single300[75],
          single300[150],
          single300[225],
          single300[299],
        };
        final result1x300 = await runScenario(
          batches: <List<String>>[single300],
          failingUris: failing1x300,
        );

        // 300 / 8 = 37 chunks of 8 + 1 chunk of 4 = 38 chunks total.
        expect(result1x300.chunkCalls, 38);
        expect(result1x300.operationIds.toSet().length, 38);
        expect(
          result1x300.chunkSizes.where((size) => size == 8).length,
          37,
        );
        expect(
          result1x300.chunkSizes.where((size) => size == 4).length,
          1,
        );
        expect(result1x300.summaries.single.totalRequested, 300);
        expect(result1x300.summaries.single.succeededCount, 295);
        expect(result1x300.summaries.single.failedCount, 5);
      },
    );
  });
}
