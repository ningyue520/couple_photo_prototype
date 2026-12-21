import 'dart:async';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_guard.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('active readers prevent orphan removal', () async {
    final library = AlbumLibraryStore();
    addTearDown(library.dispose);
    final release = MediaReferenceGuard.acquire();
    var removed = false;
    try {
      final outcome = await runLockedDuplicateMaintenanceAndOrphanPurge<int>(
        libraryStore: library,
        collectActiveMediaPaths: () async => <String>{},
        purgeOrphanMedia: (_) async {
          removed = true;
          return 1;
        },
      );
      expect(outcome.report, isNull);
      expect(removed, isFalse);
    } finally {
      release();
    }
  });

  test('new confirmed readers wait for the entire ongoing purge', () async {
    final library = AlbumLibraryStore();
    addTearDown(library.dispose);
    final entered = Completer<void>();
    final finish = Completer<void>();
    final cleanup = runLockedDuplicateMaintenanceAndOrphanPurge<int>(
      libraryStore: library,
      collectActiveMediaPaths: () async => <String>{},
      purgeOrphanMedia: (_) async {
        entered.complete();
        await finish.future;
        return 1;
      },
    );
    await entered.future;
    var confirmed = false;
    final reader = MediaReferenceGuard.acquireConfirmed().then((release) {
      confirmed = true;
      return release;
    });
    await Future<void>.delayed(Duration.zero);
    expect(confirmed, isFalse);
    finish.complete();
    expect((await cleanup).report, 1);
    final release = await reader;
    expect(confirmed, isTrue);
    release();
  });

  test('failed purge releases its barrier', () async {
    final library = AlbumLibraryStore();
    addTearDown(library.dispose);
    await expectLater(
      runLockedDuplicateMaintenanceAndOrphanPurge<void>(
        libraryStore: library,
        collectActiveMediaPaths: () async => <String>{},
        purgeOrphanMedia: (_) async => throw StateError('failure'),
      ),
      throwsStateError,
    );
    expect(MediaReferenceGuard.hasTrimBarriers, isFalse);
    final release = await MediaReferenceGuard.acquireConfirmed();
    release();
  });

  test('native purge errors are reported as failures', () async {
    const channel = MethodChannel('couple_photo_prototype/media');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'purgeOrphanMedia') {
        throw PlatformException(code: 'io_error');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await expectLater(
      MediaImportService.instance.purgeOrphanMedia(
        <String>{},
        clearSearchHistory: false,
      ),
      throwsA(isA<PlatformException>()),
    );
  });
}
