import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_verifier.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  const media = MethodChannel('couple_photo_prototype/media');

  testWidgets(
    'recovery retains an unverified skip until original bytes return',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        messenger.setMockMethodCallHandler(storage, null);
        messenger.setMockMethodCallHandler(media, null);
      });
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('withyou_skip_ui_'),
      ))!;
      addTearDown(() => directory.delete(recursive: true));
      final original = File(
        (await tester.runAsync(() => writeTempTestPhoto(directory)))!,
      );
      final hash = (await tester.runAsync(
        () => defaultLocalMediaFileVerifier(original.path),
      ))!.sha256!;
      final fixture = buildTestSeasideAlbum();
      final album = fixture.copyWith(
        albumId: 'album_skip',
        photos: [
          fixture.photos.first.copyWith(assetPath: original.path, sha256: hash),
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
        if (call.method == 'read') return files[name];
        if (call.method == 'write' || call.method == 'writeDetailed') {
          files[name] = args?['content'] as String? ?? '';
          return call.method == 'write' ? true : {'ok': true};
        }
        return true;
      });
      final history = ImportReportHistoryStore.instance;
      await history.resetForLibraryRestore();
      await history.beginBatch(
        batchId: 'batch',
        targetAlbumId: album.albumId,
        totalRequested: 1,
      );
      await history.planChunk(
        batchId: 'batch',
        operationId: 'op',
        chunkIndex: 0,
        attemptId: 0,
        sourceIndices: [0],
      );
      var acknowledged = false;
      var currentBatch = 'batch';
      var currentOperation = 'op';
      final calls = <String>[];
      messenger.setMockMethodCallHandler(media, (call) async {
        calls.add(call.method);
        if (call.method == 'listPendingImports') {
          return {
            'batches': [
              {
                'operationId': currentOperation,
                'batchId': currentBatch,
                'chunkIndex': 0,
                'attemptId': 0,
                'sourceIndices': [0],
                'status': 'success',
                'items': [
                  {
                    'index': 0,
                    'skipped': true,
                    'matchedPhotoId': 'photo_01',
                    'skipCleanupState': 'staged_cleaned',
                    'matchedOriginalPath': original.path,
                    'matchedOriginalSha256': hash,
                  },
                ],
              },
            ],
            'unreadableCount': 0,
            'inProgressCount': 0,
          };
        }
        if (call.method == 'acknowledgeImport') {
          acknowledged = true;
          return true;
        }
        if (call.method == 'getPendingImportFiles') return <String>[];
        return null;
      });
      final library = AlbumLibraryStore(useDetailedStorage: true);
      final interactions = MemoryInteractionStore();
      await library.load();
      await interactions.load();
      library.setPendingImportBannerState(
        const PendingImportBannerState(pendingConfirmation: true),
      );
      addTearDown(() {
        library.dispose();
        interactions.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: HomeShellPage(
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => original.writeAsString('corrupt'));
      await tester.tap(
        find.byKey(const Key('home_pending_imports_resume_btn')),
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      }
      expect(acknowledged, isFalse);
      expect(history.reports.single.committed('op'), isFalse);
      await tester.runAsync(
        () => original.writeAsBytes(kTestPngBytes, flush: true),
      );
      await tester.tap(
        find.byKey(const Key('home_pending_imports_resume_btn')),
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      }
      expect(acknowledged, isTrue, reason: 'Media calls: $calls');
      expect(history.reports.single.skipped, 1);
      currentBatch = 'batch2';
      currentOperation = 'op2';
      acknowledged = false;
      await history.beginBatch(
        batchId: currentBatch,
        targetAlbumId: album.albumId,
        totalRequested: 1,
      );
      await history.planChunk(
        batchId: currentBatch,
        operationId: currentOperation,
        chunkIndex: 0,
        attemptId: 0,
        sourceIndices: [0],
      );
      await history.commitChunk(
        batchId: currentBatch,
        operationId: currentOperation,
        outcomes: {0: 'exact_skipped'},
        photoIds: {0: 'photo_01'},
        ackPending: true,
      );
      await library.deletePhotos(
        albumId: album.albumId,
        photoIds: ['photo_01'],
        deleteLocalFiles: false,
      );
      await library.flushChanges();
      library.setPendingImportBannerState(
        const PendingImportBannerState(pendingConfirmation: true),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(
        find.byKey(const Key('home_pending_imports_resume_btn')),
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      }
      expect(
        acknowledged,
        isTrue,
        reason: 'A committed report survives a later user deletion.',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    },
  );
}
