import 'dart:async';

import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('manual import recovery and library restore exclude each other', () {
    final coordinator = BackgroundImportCoordinator.forTesting();
    expect(coordinator.tryBeginPendingImportAction(), isTrue);
    expect(coordinator.tryBeginLibraryRestore(), isFalse);
    coordinator.endPendingImportAction();
    final epoch = coordinator.libraryRestoreEpoch;
    expect(coordinator.tryBeginLibraryRestore(), isTrue);
    expect(coordinator.libraryRestoreEpoch, epoch + 1);
    expect(coordinator.tryBeginPendingImportAction(), isFalse);
    coordinator.endLibraryRestore();
    expect(coordinator.tryBeginPendingImportAction(), isTrue);
    coordinator.endPendingImportAction();
    coordinator.dispose();
  });

  test('restore gate excludes active and newly queued work, preserves failure state', () async {
    final pending = Completer<MediaImportResult>();
    final done = Completer<void>();
    final coordinator = BackgroundImportCoordinator.forTesting(
      completedDisplayDuration: Duration.zero,
      batchImporter: (uris, {required spaceSaver, required maxCount}) =>
          pending.future,
    );
    final id = coordinator.enqueueUriImport(
      uris: ['content://item'],
      targetAlbumId: 'album-a',
      targetAlbumTitle: 'Old album',
      onBatchImported: (_, _) {},
      onCompleted: (_) {
        done.complete();
      },
    );
    expect(coordinator.tryBeginLibraryRestore(), isFalse);
    pending.complete(
      const MediaImportResult(
        operationId: null,
        status: MediaImportStatus.failure,
        photos: [],
        failureCount: 1,
        failedItems: {0: 'io_error'},
      ),
    );
    await done.future;
    await Future<void>.delayed(Duration.zero);
    expect(coordinator.state.lastSummary?.targetAlbumTitle, 'Old album');
    expect(coordinator.retryableCountForBatch(id), 1);
    expect(coordinator.tryBeginLibraryRestore(), isTrue);
    expect(
      () => coordinator.enqueueUriImport(
        uris: ['content://late'],
        targetAlbumId: 'album-a',
      ),
      throwsStateError,
    );
    coordinator.endLibraryRestore();
    expect(coordinator.state.lastSummary?.targetAlbumTitle, 'Old album');
    expect(coordinator.retryableCountForBatch(id), 1);
    expect(coordinator.tryBeginLibraryRestore(), isTrue);
    coordinator.resetForLibraryRestore();
    coordinator.endLibraryRestore();
    expect(coordinator.state.lastSummary, isNull);
    expect(coordinator.retryableCountForBatch(id), 0);
    expect(() => coordinator.resetForLibraryRestore(), throwsStateError);
    coordinator.dispose();
  });
}
