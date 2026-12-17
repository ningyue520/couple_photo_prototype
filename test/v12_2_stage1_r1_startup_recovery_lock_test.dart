import 'dart:io';

import 'package:couple_photo_prototype/main.dart' show CouplePhotoApp;
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_fixtures.dart';

String _digest(List<int> bytes) =>
    (StreamingSha256()..add(bytes)).finalizeHex();

String _addAlbum(AlbumLibraryStore library, File file, String id, int time) {
  final bytes = file.readAsBytesSync();
  return library
      .createAlbum(
        title: id,
        initialPhotos: [
          PhotoItem(
            id: 'photo_$id',
            assetPath: file.path,
            timeLabel: '08:00',
            dateLabel: '2026.01.01',
            caption: id,
            aspectHint: 'portrait',
            createdAtMs: time,
            sha256: _digest(bytes),
            fileSizeBytes: bytes.length,
          ),
        ],
      )
      .albumId;
}

void _checkAlbums(
  AlbumLibraryStore library,
  List<String> ids,
  File file,
  String digest,
) {
  for (final id in ids) {
    final photo = library.albumById(id)!.photos.single;
    expect(photo.assetPath, file.path);
    expect(photo.sha256, digest);
  }
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  final elapsed = Stopwatch()..start();
  while (!done() && elapsed.elapsed < const Duration(seconds: 5)) {
    await tester.pump(const Duration(milliseconds: 30));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
}

void main() {
  testWidgets(
    'startup recovers a missing canonical before purge and releases the lock for another merge',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('r1_startup_');
      addTearDown(() => root.deleteSync(recursive: true));
      final photos = Directory('${root.path}/user_photos')..createSync();
      File writePhoto(String name, List<int> bytes) =>
          File('${photos.path}${Platform.pathSeparator}$name.png')
            ..writeAsBytesSync(bytes);
      final fileA = writePhoto('a', kTestPngBytes);
      final fileB = writePhoto('b', kTestPngBytes);
      final orphan = writePhoto('orphan', kTestPngBytes);
      final now = DateTime.now();
      for (final file in [fileA, fileB, orphan]) {
        file.setLastModifiedSync(now.subtract(const Duration(days: 10)));
      }
      final expected = _digest(kTestPngBytes);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('couple_photo_prototype/storage'),
        (call) async {
          final args = call.arguments;
          if (args is! Map || args['fileName'] is! String) return null;
          final name = Uri.file(args['fileName'] as String).pathSegments.last;
          final file = File('${root.path}/$name');
          switch (call.method) {
            case 'read':
            case 'readDetailed':
              final content = file.existsSync()
                  ? file.readAsStringSync()
                  : null;
              return call.method == 'read'
                  ? content
                  : {'ok': true, 'exists': content != null, 'content': content};
            case 'write':
            case 'writeDetailed':
              file.writeAsStringSync(args['content'] as String, flush: true);
              return call.method == 'write' ? true : {'ok': true};
          }
          return null;
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('couple_photo_prototype/vault'),
        (call) async =>
            call.method == 'readTransferJournals' ? <Object?>[] : null,
      );
      final purges = <Set<String>>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel('couple_photo_prototype/media'),
        (call) async {
          switch (call.method) {
            case 'getDeviceMemoryTier':
              return 'mid';
            case 'listPendingImports':
            case 'getPendingImportFiles':
              return <Object?>[];
            case 'purgeOrphanMedia':
              final args = call.arguments as Map;
              final active = (args['activePaths'] as List)
                  .cast<String>()
                  .toSet();
              purges.add(active);
              if (args['dryRun'] == false) {
                final cutoff = now.subtract(const Duration(days: 7));
                for (final file in photos.listSync().whereType<File>()) {
                  if (!active.contains(file.path) &&
                      file.lastModifiedSync().isBefore(cutoff)) {
                    file.deleteSync();
                  }
                }
              }
              return <String, Object?>{};
          }
          return null;
        },
      );

      final memory = MemoryInteractionStore(deltaCheckpointThreshold: 1);
      final rituals = RitualsStore();
      final vault = VaultStore();
      final couple = CoupleSpaceStore();
      final seed = AlbumLibraryStore();
      final restarted = AlbumLibraryStore();
      final cold = AlbumLibraryStore();
      for (final store in [
        memory,
        rituals,
        vault,
        couple,
        seed,
        restarted,
        cold,
      ]) {
        addTearDown(store.dispose);
      }
      await seed.load();
      await memory.load();
      final ids = [
        _addAlbum(seed, fileA, 'A', 100),
        _addAlbum(seed, fileB, 'B', 200),
      ];
      await seed.flushChanges();
      final service = DuplicatePhotoMergeService.instance;
      final scan = (await tester.runAsync(
        () => service.analyzeLibrary(
          libraryStore: seed,
          interactionStore: memory,
        ),
      ))!;
      final plan = DuplicatePhotoMergeService.buildMergePlan(
        group: scan.duplicateGroups.single,
        libraryStore: seed,
      );
      // Simulate process death between the committed rewrite and physical deletion.
      await seed.applyDuplicatePhotoMergePlan(plan.albumPlan);
      fileA.deleteSync();
      await restarted.load();
      expect(
        restarted.pendingDuplicateMergeLeases.values.single.fallbackAssetPaths,
        contains(fileB.path),
      );
      _checkAlbums(restarted, ids, fileA, expected);

      await tester.pumpWidget(
        CouplePhotoApp(
          skipIntro: true,
          maintenanceDelay: const Duration(milliseconds: 20),
          libraryStoreOverride: restarted,
          ritualsStoreOverride: rituals,
          coupleSpaceStoreOverride: couple,
          vaultStoreOverride: vault,
          launchIntentStreamOverride: const Stream.empty(),
        ),
      );
      // Pump fake startup timers while giving real file verification time to finish.
      await _pumpUntil(tester, () => purges.isNotEmpty);
      expect(purges, hasLength(1));
      expect(restarted.pendingDuplicateMergeLeases, isEmpty);
      final probe = DuplicateMediaMaintenanceLock.synchronized(
        () async => 'ok',
      );
      await tester.pump();
      expect(
        await tester.runAsync(() => probe.timeout(const Duration(seconds: 3))),
        'ok',
      );
      expect(purges.single, contains(fileB.path));
      expect(fileB.existsSync(), isTrue);
      expect(orphan.existsSync(), isFalse);
      _checkAlbums(restarted, ids, fileB, expected);
      await cold.load();
      expect(cold.pendingDuplicateMergeLeases, isEmpty);
      _checkAlbums(cold, ids, fileB, expected);
      final verified = (await tester.runAsync(
        () => defaultLocalMediaFileVerifier(fileB.path),
      ))!;
      expect(verified.isHealthy, isTrue);
      expect(verified.sha256, expected);
      expect(fileB.readAsBytesSync(), kTestPngBytes);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
      final second = [...kTestPngBytes, 1];
      final fileC = writePhoto('c', second);
      final fileD = writePhoto('d', second);
      final nextIds = [
        _addAlbum(cold, fileC, 'C', 300),
        _addAlbum(cold, fileD, 'D', 400),
      ];
      await cold.flushChanges();
      Future<DuplicateMergeResult> mergeNext() async {
        const limit = Duration(seconds: 5);
        final next = await service
            .analyzeLibrary(libraryStore: cold, interactionStore: memory)
            .timeout(limit);
        return service
            .mergeGroup(
              group: next.duplicateGroups.singleWhere(
                (group) => group.sha256 == _digest(second),
              ),
              libraryStore: cold,
              interactionStore: memory,
              ritualsStore: rituals,
              coupleSpaceStore: couple,
              referenceGuard: cold.createUnifiedDuplicateReferenceGuard(
                ritualsStore: rituals,
                coupleSpaceStore: couple,
              ),
              commitLibraryRewrite: cold.applyDuplicatePhotoMergePlan,
              enablePhysicalDeletion: true,
              fileDeleter: (path) async {
                await File(path).delete();
                return !File(path).existsSync();
              },
            )
            .timeout(limit);
      }

      DuplicateMergeResult? result;
      final merge = mergeNext().then((value) => result = value);
      await _pumpUntil(tester, () => result != null);
      expect(result, isNotNull);
      await merge;
      expect(result!.deletedPhysicalFileCount, 1);
      expect(fileD.existsSync(), isFalse);
      final survivor = (await tester.runAsync(
        () => defaultLocalMediaFileVerifier(fileC.path),
      ))!;
      expect(survivor.isHealthy, isTrue);
      expect(survivor.sha256, _digest(second));
      _checkAlbums(cold, nextIds, fileC, _digest(second));
      expect(purges, hasLength(1));
    },
  );
}
