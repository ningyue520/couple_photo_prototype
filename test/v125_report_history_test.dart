import 'dart:convert';

import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('couple_photo_prototype/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late ImportReportHistoryStore store;
  String? disk;
  bool broken = false;
  setUp(() {
    disk = null;
    broken = false;
    store = ImportReportHistoryStore.forTesting();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments['fileName'], 'import_report_history.json');
      if (broken) return {'ok': false};
      if (call.method == 'readDetailed') {
        return {'ok': true, 'exists': disk != null, 'content': disk};
      }
      expect(call.method, 'writeDetailed');
      disk = call.arguments['content'];
      return {'ok': true};
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Future<bool> begin(String id, int total) => store.beginBatch(
    batchId: id,
    targetAlbumId: 'album1',
    totalRequested: total,
  );
  test(
    'I1: 39 journals survive two reloads, preserve exact totals and order',
    () async {
      for (var b = 0; b < 3; b++) {
        final id = 'batch$b';
        expect(await begin(id, 100), isTrue);
        for (var c = 0; c < 13; c++) {
          final indices = [
            for (var i = c * 8; i < 100 && i < (c + 1) * 8; i++) i,
          ];
          final op = '$id-$c';
          expect(
            await store.planChunk(
              batchId: id,
              operationId: op,
              chunkIndex: c,
              attemptId: 0,
              sourceIndices: indices,
            ),
            isTrue,
          );
          expect(
            await store.commitChunk(
              batchId: id,
              operationId: op,
              ackPending: true,
              outcomes: {
                for (final i in indices)
                  i: i < 5
                      ? 'exact_skipped'
                      : i < (b == 2 ? 6 : 7)
                      ? 'failed'
                      : 'imported',
              },
              photoIds: {for (final i in indices) i: 'import:$op:$i'},
              failureCodes: {
                for (final i in indices) i: 'content://private/abc.jpg',
              },
            ),
            isTrue,
          );
          expect(
            await store.markAcknowledged(batchId: id, operationId: op),
            isTrue,
          );
        }
        expect(
          await store.finishBatch(batchId: id, remainingOutcomes: {}),
          isTrue,
        );
      }
      for (var restart = 0; restart < 2; restart++) {
        store = ImportReportHistoryStore.forTesting();
        await store.load();
        expect(store.reports.map((r) => r.batchId), [
          'batch2',
          'batch1',
          'batch0',
        ]);
        expect(store.reports.map((r) => r.imported), [94, 93, 93]);
        expect(store.reports.map((r) => r.skipped), [5, 5, 5]);
        expect(store.reports.map((r) => r.failed), [1, 2, 2]);
        expect(store.reports.every((r) => r.settled), isTrue);
        expect(disk, isNot(contains('private')));
      }
    },
  );
  test(
    'I2: retry can replace only a failed index, stale replay cannot overwrite',
    () async {
      await begin('a', 3);
      Future<bool> plan(String op, List<int> ids) => store.planChunk(
        batchId: 'a',
        operationId: op,
        chunkIndex: 0,
        attemptId: 1,
        sourceIndices: ids,
      );
      expect(await plan('old', [0, 1]), isTrue);
      expect(
        await store.commitChunk(
          batchId: 'a',
          operationId: 'old',
          outcomes: {0: 'imported', 1: 'failed'},
          photoIds: {0: 'p'},
          ackPending: false,
        ),
        isTrue,
      );
      expect(await plan('bad', [0]), isFalse);
      expect(await plan('new', [1]), isTrue);
      expect(
        await store.commitChunk(
          batchId: 'a',
          operationId: 'new',
          outcomes: {1: 'exact_skipped'},
          photoIds: {1: 'p'},
          ackPending: true,
        ),
        isTrue,
      );
      expect(
        await store.commitChunk(
          batchId: 'a',
          operationId: 'old',
          outcomes: {1: 'failed'},
          ackPending: false,
        ),
        isFalse,
      );
      await store.finishBatch(
        batchId: 'a',
        remainingOutcomes: {2: 'cancelled'},
      );
      await store.clearSettled();
      expect(store.reports.single.cancelled, 1);
      expect(store.reports.single.skipped, 1);
      await store.markAcknowledged(batchId: 'a', operationId: 'new');
      await store.clearSettled();
      expect(store.reports, isEmpty);
    },
  );
  test('I3: failed writes, unreadable history and reset never publish false success', () async {
    await begin('a', 2);
    final original = disk;
    broken = true;
    expect(await begin('b', 1), isFalse);
    expect(store.loadFailed, isTrue);
    expect(store.reports.single.needsVerification, 2);
    expect(disk, original);
    broken = false;
    disk = jsonEncode({
      'version': 1,
      'batches': [{}],
    });
    expect(await begin('c', 1), isFalse);
    expect(store.reports.single.batchId, 'a');
    disk = null;
    await store.resetForLibraryRestore();
    await store.load();
    expect(store.reports, isEmpty);
    expect(store.loadFailed, isFalse);
  });
  test('recovery resolves an already committed unknown without changing known items', () async {
    await begin('pending', 2);
    await store.planChunk(
      batchId: 'pending',
      operationId: 'op',
      chunkIndex: 0,
      attemptId: 0,
      sourceIndices: [0, 1],
    );
    await store.commitChunk(
      batchId: 'pending',
      operationId: 'op',
      ackPending: true,
      outcomes: {0: 'imported', 1: 'needs_verification'},
      photoIds: {0: 'photo0'},
    );
    expect(store.reports.single.chunkResolved('op'), isFalse);
    expect(
      await store.resolveChunk(
        batchId: 'pending',
        operationId: 'op',
        outcomes: {0: 'failed', 1: 'imported'},
        photoIds: {1: 'photo1'},
      ),
      isFalse,
    );
    expect(
      await store.resolveChunk(
        batchId: 'pending',
        operationId: 'op',
        outcomes: {0: 'imported', 1: 'imported'},
        photoIds: {0: 'photo0', 1: 'photo1'},
      ),
      isTrue,
    );
    expect(store.reports.single.chunkResolved('op'), isTrue);
    expect(store.reports.single.imported, 2);
  });
}
