import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_fixtures.dart';

const _media = MethodChannel('couple_photo_prototype/media');
const _storage = MethodChannel('couple_photo_prototype/storage');

ImportedPhotoRecord _photo(int index, {String? op}) => ImportedPhotoRecord(
  path: '/private/user_photos/$index.jpg',
  width: 20,
  height: 30,
  aspectHint: 'portrait',
  dateLabel: '2026.12.18',
  timeLabel: '12:00',
  createdAtMs: 42,
  operationId: op,
  itemIndex: index,
);

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_media, null);
    messenger.setMockMethodCallHandler(_storage, null);
  });

  test(
    'native failure indices survive decoding alongside successful items',
    () async {
      messenger.setMockMethodCallHandler(
        _media,
        (call) async => {
          'operationId': 'op',
          'status': 'partial',
          'items': [
            {
              'index': 0,
              'record': {'path': '/private/ok.jpg', 'width': 20, 'height': 30},
            },
            {'index': 1, 'errorCode': 'permission_denied'},
            {'index': 2, 'errorCode': 'io_error'},
          ],
        },
      );
      final result = await MediaImportService.instance.importUrisDetailed([
        'u0',
        'u1',
        'u2',
      ]);
      expect(result.photos.single.itemIndex, 0);
      expect(result.failedItems, {1: 'permission_denied', 2: 'io_error'});
    },
  );

  test(
    'only explicit failed items are retried and retry is consumed',
    () async {
      final calls = <List<String>>[];
      final completions = <BackgroundImportSummary>[];
      final finished = StreamController<BackgroundImportSummary>.broadcast();
      final coordinator = BackgroundImportCoordinator.forTesting(
        completedDisplayDuration: Duration.zero,
        acknowledgeImporter: (_) async => true,
        batchImporter: (uris, {required spaceSaver, required maxCount}) async {
          calls.add(List.of(uris));
          if (calls.length == 1) {
            return MediaImportResult(
              operationId: 'op1',
              status: MediaImportStatus.partial,
              photos: [_photo(0, op: 'op1')],
              failureCount: 2,
              failedItems: const {1: 'io_error', 2: 'permission_denied'},
            );
          }
          return MediaImportResult(
            operationId: 'op2',
            status: MediaImportStatus.success,
            photos: [
              _photo(0, op: 'op2'),
              _photo(1, op: 'op2'),
            ],
            failureCount: 0,
          );
        },
      );
      addTearDown(() async {
        coordinator.dispose();
        await finished.close();
      });
      final first = finished.stream.first;
      final id = coordinator.enqueueUriImport(
        uris: ['u0', 'u1', 'u2'],
        targetAlbumId: 'album',
        onBatchImported: (_, _) {},
        onCompleted: (summary) {
          completions.add(summary);
          finished.add(summary);
        },
      );
      final summary = await first;
      await Future<void>.delayed(Duration.zero);
      expect(summary.retryableCount, 2);
      final second = finished.stream.first;
      expect(coordinator.retryFailed(id), isNull);
      expect(
        coordinator.retryFailed(
          id,
          onBatchImported: (_, _) {},
          onCompleted: (result) {
            completions.add(result);
            finished.add(result);
          },
        ),
        isNotNull,
      );
      expect(coordinator.retryFailed(id, onBatchImported: (_, _) {}), isNull);
      await second;
      expect(calls, [
        ['u0', 'u1', 'u2'],
        ['u1', 'u2'],
      ]);
      expect(completions.last.succeededCount, 2);
    },
  );

  test(
    'missing target album does not acknowledge native recovery journal',
    () async {
      messenger.setMockMethodCallHandler(_storage, (call) async {
        if (call.method == 'readDetailed') {
          return {
            'ok': true,
            'exists': true,
            'content': jsonEncode({'albums': []}),
            'recoveredFromBackup': false,
          };
        }
        if (call.method == 'writeDetailed') return {'ok': true};
        return true;
      });
      final library = AlbumLibraryStore(useDetailedStorage: true);
      await library.load();
      final acknowledged = <String>[];
      final finished = Completer<BackgroundImportSummary>();
      final coordinator = BackgroundImportCoordinator.forTesting(
        completedDisplayDuration: Duration.zero,
        batchImporter: (uris, {required spaceSaver, required maxCount}) async =>
            MediaImportResult(
              operationId: 'op',
              status: MediaImportStatus.success,
              photos: [_photo(0, op: 'op')],
              failureCount: 0,
            ),
        acknowledgeImporter: (id) async {
          acknowledged.add(id);
          return true;
        },
      );
      addTearDown(() {
        coordinator.dispose();
        library.dispose();
      });
      coordinator.enqueueUriImport(
        uris: ['u0'],
        targetAlbumId: 'missing',
        libraryStore: library,
        onCompleted: finished.complete,
      );
      final result = await finished.future;
      await Future<void>.delayed(Duration.zero);
      expect(result.persistenceFailed, isTrue);
      expect(result.persistenceErrorCode, 'commit_failed');
      expect(acknowledged, isEmpty);
    },
  );

  test(
    'triage persists across restart and filters current visibility',
    () async {
      String? stored;
      messenger.setMockMethodCallHandler(_storage, (call) async {
        if (call.method == 'readDetailed') {
          return {'ok': true, 'exists': stored != null, 'content': stored};
        }
        if (call.method == 'writeDetailed') {
          stored = (call.arguments as Map)['content'] as String;
          return {'ok': true};
        }
        return null;
      });
      final first = ImportTriageStore.forTesting();
      await first.recordBatch(
        id: 'batch1',
        createdAtMs: 1,
        photoIds: ['p1', 'p2', 'p3'],
      );
      expect(
        await first.setCompleted(
          batchId: 'batch1',
          photoIds: ['p1', 'p2'],
          completed: true,
          canView: (id) => id == 'p1',
        ),
        1,
      );
      final restarted = ImportTriageStore.forTesting();
      final visible = await restarted.visibleBatches((id) => id != 'p2');
      expect(visible.single.completedPhotoIds, ['p1']);
      expect(visible.single.pendingPhotoIds, ['p3']);
      final none = await restarted.visibleBatches(
        (_) => throw StateError('denied'),
      );
      expect(none, isEmpty);
      final restored = await restarted.visibleBatches((_) => true);
      expect(restored.single.pendingPhotoIds, ['p2', 'p3']);
      expect(stored, isNot(contains('content://')));
    },
  );

  test('triage read and write failures preserve the existing state', () async {
    var stored = jsonEncode({
      'version': 1,
      'batches': [
        {
          'id': 'b',
          'createdAtMs': 1,
          'photos': ['p'],
          'completed': [],
        },
      ],
    });
    final original = stored;
    var failRead = true;
    var failWrite = true;
    var writes = 0;
    messenger.setMockMethodCallHandler(_storage, (call) async {
      if (call.method == 'readDetailed') {
        return failRead
            ? {'ok': false, 'exists': true, 'errorCode': 'io_error'}
            : {'ok': true, 'exists': true, 'content': stored};
      }
      if (call.method == 'writeDetailed') {
        writes++;
        if (failWrite) return {'ok': false, 'errorCode': 'disk_full'};
        stored = (call.arguments as Map)['content'] as String;
        return {'ok': true};
      }
      return null;
    });
    final triage = ImportTriageStore.forTesting();
    Future<int> complete() => triage.setCompleted(
      batchId: 'b',
      photoIds: ['p'],
      completed: true,
      canView: (_) => true,
    );
    await expectLater(complete(), throwsFormatException);
    expect(writes, 0);
    failRead = false;
    await expectLater(complete(), throwsStateError);
    expect(stored, original);
    failWrite = false;
    expect(await complete(), 1);
    expect(
      (await triage.visibleBatches((_) => true)).single.completedPhotoIds,
      ['p'],
    );
  });

  test('committed import records local triage before acknowledging', () async {
    final seed = buildTestSeasideAlbum().copyWith(albumId: 'album');
    final files = <String, String>{
      'library_state.json': jsonEncode({
        'albums': [seed.toJson()],
      }),
    };
    messenger.setMockMethodCallHandler(_storage, (call) async {
      final args = call.arguments as Map;
      final name = args['fileName'] as String;
      if (call.method == 'readDetailed') {
        final content = files[name];
        return {'ok': true, 'exists': content != null, 'content': content};
      }
      if (call.method == 'writeDetailed') {
        files[name] = args['content'] as String;
        return {'ok': true};
      }
      return true;
    });
    final library = AlbumLibraryStore(useDetailedStorage: true);
    await library.load();
    final triage = ImportTriageStore.forTesting();
    final acknowledged = <String>[];
    final finished = Completer<BackgroundImportSummary>();
    final coordinator = BackgroundImportCoordinator.forTesting(
      completedDisplayDuration: Duration.zero,
      triageStore: triage,
      batchImporter: (uris, {required spaceSaver, required maxCount}) async =>
          MediaImportResult(
            operationId: 'op',
            status: MediaImportStatus.success,
            photos: [_photo(0, op: 'op')],
            failureCount: 0,
          ),
      acknowledgeImporter: (id) async {
        expect(files.containsKey('import_triage_state.json'), isTrue);
        acknowledged.add(id);
        return true;
      },
    );
    addTearDown(() {
      coordinator.dispose();
      library.dispose();
    });
    coordinator.enqueueUriImport(
      uris: ['content://private/0'],
      targetAlbumId: 'album',
      libraryStore: library,
      onCompleted: finished.complete,
    );
    final summary = await finished.future;
    await Future<void>.delayed(Duration.zero);
    expect(summary.persistenceFailed, isFalse);
    expect(acknowledged, ['op']);
    final visible = await ImportTriageStore.forTesting().visibleBatches(
      (_) => true,
    );
    expect(visible.single.pendingPhotoIds, ['import:op:0']);
    expect(files['import_triage_state.json'], isNot(contains('content://')));
  });
}
