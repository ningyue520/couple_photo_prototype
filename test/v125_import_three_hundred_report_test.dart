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

  test(
    '3x100 and 1x300 preserve report totals and use 39 and 38 chunks',
    () async {
      final fixture = buildTestSeasideAlbum();
      final album = fixture.copyWith(
        albumId: 'album_bulk',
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
          return {'ok': true};
        }
        return true;
      });
      messenger.setMockStreamHandler(
        progress,
        MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
      );
      var calls = 0;
      var acknowledgments = 0;
      messenger.setMockMethodCallHandler(media, (call) async {
        if (call.method == 'acknowledgeImport') {
          acknowledgments++;
          return true;
        }
        if (call.method != 'importUrisDetailed') return null;
        calls++;
        final args = call.arguments as Map;
        final uris = (args['uris'] as List).cast<String>();
        final op = args['operationId'] as String;
        final items = <Map<String, Object?>>[];
        for (var i = 0; i < uris.length; i++) {
          final uri = Uri.parse(uris[i]);
          final batch = int.parse(uri.pathSegments[0]);
          final index = int.parse(uri.pathSegments[1]);
          final skipStart = batch == 2 ? 94 : 93;
          if (batch < 3 && index >= skipStart && index < skipStart + 5) {
            items.add({
              'index': i,
              'skipped': true,
              'matchedPhotoId': 'photo_01',
              'skipCleanupState': 'staged_cleaned',
            });
          } else if (batch < 3 && index >= skipStart + 5) {
            items.add({'index': i, 'errorCode': 'permission_denied'});
          } else {
            items.add({
              'index': i,
              'record': {
                'path': '/private/user_photos/$op.$i.jpg',
                'width': 20,
                'height': 30,
              },
            });
          }
        }
        final failed = items.where((i) => i.containsKey('errorCode')).length;
        return {
          'operationId': op,
          'batchId': args['batchId'],
          'chunkIndex': args['chunkIndex'],
          'attemptId': args['attemptId'],
          'sourceIndices': args['sourceIndices'],
          'journalPersisted': true,
          'status': failed == items.length
              ? 'failure'
              : failed > 0
              ? 'partial'
              : 'success',
          'items': items,
        };
      });
      final library = AlbumLibraryStore(useDetailedStorage: true);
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
      Future<void> submit(int batch, int length) async {
        final done = Completer<BackgroundImportSummary>();
        coordinator.enqueueUriImport(
          uris: List.generate(length, (i) => 'content://synthetic/$batch/$i'),
          targetAlbumId: album.albumId,
          libraryStore: library,
          onCompleted: done.complete,
        );
        final summary = await done.future;
        expect(
          summary.persistenceFailed,
          isFalse,
          reason: summary.persistenceErrorCode,
        );
      }

      for (var i = 0; i < 3; i++) {
        await submit(i, 100);
      }
      expect(calls, 39);
      expect(acknowledgments, 39);
      expect(report.reports.length, 3);
      expect(report.reports.fold<int>(0, (n, r) => n + r.imported), 280);
      expect(report.reports.fold<int>(0, (n, r) => n + r.skipped), 15);
      expect(report.reports.fold<int>(0, (n, r) => n + r.failed), 5);
      expect(
        report.reports.every((r) => r.needsVerification == 0 && !r.ackPending),
        isTrue,
      );
      final restored = ImportReportHistoryStore.forTesting();
      await restored.load();
      expect(restored.reports.length, 3);
      final selected = restored.reports.first;
      final ids = selected.importedPhotoIds;
      expect(ids.length, 94);
      for (final completed in [true, false]) {
        expect(
          await triage.setCompleted(
            batchId: selected.batchId,
            reportPhotoIds: ids,
            photoIds: restored.reports.expand((r) => r.importedPhotoIds),
            completed: completed,
            canView: (_) => true,
          ),
          94,
        );
        final visible = await triage.visibleBatches((_) => true);
        expect(
          visible.expand((b) => b.completedPhotoIds).length,
          completed ? 94 : 0,
        );
      }
      restored.dispose();
      final before = calls;
      await submit(3, 300);
      expect(calls - before, 38);
      expect(report.reports.first.imported, 300);
      expect(report.reports.first.needsVerification, 0);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
