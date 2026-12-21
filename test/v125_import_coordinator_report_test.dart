import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_fixtures.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  const media = MethodChannel('couple_photo_prototype/media');
  const progress = EventChannel('couple_photo_prototype/media_progress');
  tearDown(() {
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(media, null);
    messenger.setMockStreamHandler(progress, null);
  });

  for (final scenario in ['normal', 'remove', 'restore']) {
    final removeDuringReport = scenario == 'remove';
    test(
      'persists mixed results and protects acknowledgments, scenario=$scenario',
      () async {
        final fixture = buildTestSeasideAlbum();
        final album = fixture.copyWith(
          albumId: 'album_test',
          photos: [
            fixture.photos.first.copyWith(sha256: 'a' * 64),
            ...fixture.photos.skip(1),
          ],
        );
        final files = <String, String>{
          'library_state.json': jsonEncode({
            'albums': [album.toJson()],
          }),
        };
        final events = <String>[];
        late AlbumLibraryStore library;
        var editedDuringTriage = false;
        var removedDuringReport = false;
        messenger.setMockMethodCallHandler(storage, (call) async {
          final args = call.arguments as Map?;
          final name = args?['fileName'] as String? ?? '';
          if (call.method == 'readDetailed') {
            return {
              'ok': true,
              'exists': files.containsKey(name),
              'content': files[name],
            };
          }
          if (call.method == 'writeDetailed') {
            files[name] = args?['content'] as String? ?? '';
            events.add('write:$name');
            if (name == 'import_triage_state.json' && !editedDuringTriage) {
              editedDuringTriage = true;
              library.setAlbumCover(albumId: 'album_test', photoId: 'photo_02');
            }
            if (name == 'import_report_history.json' &&
                removeDuringReport &&
                !removedDuringReport) {
              final batches =
                  (jsonDecode(files[name]!) as Map)['batches'] as List;
              final chunks = batches.single['chunks'] as List;
              if (chunks.isNotEmpty && chunks.single['ackPending'] == true) {
                removedDuringReport = true;
                await library.deletePhotos(
                  albumId: 'album_test',
                  photoIds: ['photo_01'],
                  deleteLocalFiles: false,
                );
              }
            }
            return {'ok': true};
          }
          return true;
        });
        messenger.setMockStreamHandler(
          progress,
          MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
        );
        messenger.setMockMethodCallHandler(media, (call) async {
          if (call.method == 'importUrisDetailed') {
            events.add('import');
            final args = call.arguments as Map;
            final op = args['operationId'] as String;
            if ((args['uris'] as List).length == 1) {
              return {
                'operationId': op,
                'batchId': args['batchId'],
                'chunkIndex': args['chunkIndex'],
                'attemptId': args['attemptId'],
                'sourceIndices': args['sourceIndices'],
                'status': 'success',
                'journalPersisted': true,
                'items': [
                  {
                    'index': 0,
                    'record': {
                      'path': '/private/user_photos/$op.jpg',
                      'width': 20,
                      'height': 30,
                    },
                  },
                ],
              };
            }
            return {
              'operationId': op,
              'batchId': args['batchId'],
              'chunkIndex': args['chunkIndex'],
              'attemptId': args['attemptId'],
              'sourceIndices': args['sourceIndices'],
              'status': 'partial',
              'journalPersisted': true,
              'items': [
                {
                  'index': 0,
                  'record': {
                    'path': '/private/user_photos/$op.jpg',
                    'width': 20,
                    'height': 30,
                  },
                },
                {
                  'index': 1,
                  'skipped': true,
                  'matchedPhotoId': 'photo_01',
                  'skipCleanupState': 'staged_cleaned',
                },
                {'index': 2, 'errorCode': 'permission_denied'},
              ],
            };
          }
          if (call.method == 'acknowledgeImport') {
            final persisted =
                jsonDecode(files['import_report_history.json']!) as Map;
            final chunks =
                (persisted['batches'] as List).single['chunks'] as List;
            expect(chunks.last['committed'], true);
            expect(chunks.last['ackPending'], true);
            events.add('ack');
            return true;
          }
          return null;
        });
        library = AlbumLibraryStore(useDetailedStorage: true);
        await library.load();
        final report = ImportReportHistoryStore.forTesting();
        final triage = ImportTriageStore.forTesting();
        final coordinator = BackgroundImportCoordinator.forTesting(
          reportStore: report,
          triageStore: triage,
          completedDisplayDuration: Duration.zero,
        );
        addTearDown(() {
          coordinator.dispose();
          library.dispose();
          report.dispose();
        });
        final done = Completer<BackgroundImportSummary>();
        coordinator.enqueueUriImport(
          uris: ['content://test/1', 'content://test/2', 'content://test/3'],
          targetAlbumId: album.albumId,
          libraryStore: library,
          onCompleted: done.complete,
        );
        final summary = await done.future;
        if (removeDuringReport) {
          expect(removedDuringReport, isTrue);
          expect(summary.persistenceFailed, isTrue);
          expect(report.reports.single.ackPending, isTrue);
          expect(events, isNot(contains('ack')));
          return;
        }
        expect(summary.persistenceFailed, isFalse);
        expect(
          (summary.succeededCount, summary.skippedCount, summary.failedCount),
          (1, 1, 1),
        );
        final saved = report.reports.single;
        expect(
          (
            saved.imported,
            saved.skipped,
            saved.failed,
            saved.needsVerification,
          ),
          (1, 1, 1, 0),
        );
        expect(saved.ackPending, isFalse);
        expect(coordinator.retryableCountForBatch(saved.batchId), 1);
        expect(editedDuringTriage, isTrue);
        expect(library.hasUnpersistedChanges, isFalse);
        expect(
          events.indexOf('write:import_report_history.json'),
          lessThan(events.indexOf('import')),
        );
        expect(
          events.lastIndexOf('write:import_triage_state.json'),
          lessThan(events.indexOf('ack')),
        );
        expect(
          events.where((e) => e == 'write:import_report_history.json').length,
          greaterThanOrEqualTo(4),
        );
        await Future<void>.delayed(Duration.zero);
        if (scenario == 'restore') {
          await report.resetForLibraryRestore();
          expect(coordinator.retryableCountForBatch(saved.batchId), 0);
          expect(
            coordinator.retryFailed(saved.batchId, libraryStore: library),
            isNull,
          );
          return;
        }
        final retryDone = Completer<BackgroundImportSummary>();
        expect(
          coordinator.retryFailed(
            saved.batchId,
            libraryStore: library,
            onCompleted: retryDone.complete,
          ),
          isNotNull,
        );
        final retrySummary = await retryDone.future;
        expect(retrySummary.persistenceFailed, isFalse);
        expect(report.reports.single.imported, 2);
        expect(report.reports.single.failed, 0);
        expect(report.reports.single.skipped, 1);
        expect(coordinator.retryableCountForBatch(saved.batchId), 0);
        await report.resetForLibraryRestore();
        expect(coordinator.retryableCountForBatch(saved.batchId), 0);
        expect(
          coordinator.retryFailed(saved.batchId, libraryStore: library),
          isNull,
        );
      },
    );
  }

  test(
    'does not start native import when the report header cannot be persisted',
    () async {
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'readDetailed') return {'ok': true, 'exists': false};
        if (call.method == 'writeDetailed') return {'ok': false};
        return true;
      });
      var imports = 0;
      messenger.setMockMethodCallHandler(media, (_) async {
        imports++;
        return null;
      });
      messenger.setMockStreamHandler(
        progress,
        MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
      );
      final report = ImportReportHistoryStore.forTesting();
      final coordinator = BackgroundImportCoordinator.forTesting(
        reportStore: report,
        completedDisplayDuration: Duration.zero,
      );
      addTearDown(() {
        coordinator.dispose();
        report.dispose();
      });
      final done = Completer<BackgroundImportSummary>();
      coordinator.enqueueUriImport(
        uris: ['content://test/1'],
        targetAlbumId: 'album_test',
        onCompleted: done.complete,
      );
      final summary = await done.future;
      expect(summary.persistenceFailed, true);
      expect(imports, 0);
    },
  );
}
