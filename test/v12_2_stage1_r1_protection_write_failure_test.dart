import 'dart:convert';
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
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'recovery only releases repair-only and confirmed absent paths',
    () async {
      final digest = _digest(kTestPngBytes);
      final lease = DuplicateMergePendingLease(
        mergeOpId: 'test',
        sha256: digest,
        canonicalAssetPath: 'a.png',
        fallbackAssetPaths: const [
          'repair.png',
          'missing.png',
          'uncertain.png',
        ],
        pendingDeletionPaths: const ['missing.png', 'uncertain.png'],
      );
      var snapshot = jsonEncode({
        'albums': [],
        'pendingDuplicateMergeLeases': [
          lease.toJson(),
          DuplicateMergePendingLease(
            mergeOpId: 'no-photo-to-repair',
            sha256: digest,
            canonicalAssetPath: 'broken.png',
            fallbackAssetPaths: const ['unused.png'],
            pendingDeletionPaths: const ['unused.png'],
          ).toJson(),
        ],
      });
      const channel = MethodChannel('couple_photo_prototype/storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map?;
        if (args?['fileName'] != 'library_state.json') return null;
        if (call.method == 'read') return snapshot;
        if (call.method == 'readDetailed') {
          return {'ok': true, 'content': snapshot};
        }
        snapshot = args!['content'] as String;
        return call.method == 'write' ? true : {'ok': true};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();
      expect(store.pendingDuplicateMergeLeases, hasLength(2));
      await DuplicatePhotoMergeService.instance.recoverPendingLeases(
        libraryStore: store,
        fileVerifier: (path) async {
          final healthy = path == 'a.png' || path == 'unused.png';
          final missing = path == 'missing.png';
          return VerifiedMediaFile(
            path: path,
            exists: healthy,
            readable: healthy,
            byteLength: healthy ? kTestPngBytes.length : 0,
            sha256: healthy ? digest : null,
            confirmedAbsent: missing,
            failureReason: healthy
                ? null
                : missing
                ? 'file_confirmed_absent'
                : 'file_not_found',
          );
        },
      );
      final cold = AlbumLibraryStore();
      addTearDown(cold.dispose);
      await cold.load();
      expect(
        cold
            .pendingDuplicateMergeLeases['no-photo-to-repair']!
            .retainedProtectedPaths,
        ['unused.png'],
      );
      final recovered = cold.pendingDuplicateMergeLeases['test']!;
      expect(recovered.retainedProtectedPaths, ['uncertain.png']);
      expect(recovered.pendingDeletionPaths, isEmpty);
      expect(recovered.fallbackAssetPaths, isEmpty);
      expect(
        recovered.allProtectedPaths,
        unorderedEquals(['a.png', 'uncertain.png']),
      );
    },
  );

  for (final denied in [true, false]) {
    testWidgets(
      '${denied ? 'denied' : 'failed'} deletion survives a failed retention write and startup purge',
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
          file.setLastModifiedSync(now.subtract(const Duration(days: 8)));
        }
        final expected = _digest(kTestPngBytes);
        var rejectRetention = true;
        var failedWrites = 0;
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
                final content = args['content'] as String;
                if (rejectRetention && name == 'library_state.json') {
                  final leases =
                      jsonDecode(content)['pendingDuplicateMergeLeases']
                          as List?;
                  if (leases?.any(
                        (l) =>
                            l['retainedProtectedPaths']?.contains(fileB.path) ==
                            true,
                      ) ==
                      true) {
                    failedWrites++;
                    return call.method == 'write' ? false : {'ok': false};
                  }
                }
                file.writeAsStringSync(content, flush: true);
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

        var authorized = false;
        var attempted = false;
        Object? failure;
        Future<void> merge() async {
          try {
            await service.mergeGroup(
              group: scan.duplicateGroups.single,
              libraryStore: seed,
              interactionStore: memory,
              commitLibraryRewrite: seed.applyDuplicatePhotoMergePlan,
              referenceGuard: DuplicateMediaReferenceGuard(
                libraryStore: seed,
                unifiedAuthorizer: (path) {
                  authorized = path == fileB.path;
                  return !denied;
                },
              ),
              detailedFileDeleter: (path) async {
                attempted = path == fileB.path;
                return const LocalFileDeleteOutcome(
                  deleted: false,
                  alreadyAbsent: false,
                  deletedBytes: 0,
                );
              },
            );
          } catch (error) {
            failure = error;
          }
        }

        var done = false;
        final merging = merge().whenComplete(() => done = true);
        await _pumpUntil(tester, () => done);
        expect(done, isTrue);
        await merging;
        expect(authorized, isTrue);
        expect(attempted, !denied);
        expect(failedWrites, greaterThan(0));
        expect(failure, isA<StateError>());
        rejectRetention = false;
        await restarted.load();
        final lease = restarted.pendingDuplicateMergeLeases.values.single;
        expect(lease.retainedProtectedPaths, isEmpty);
        expect(lease.pendingDeletionPaths, [fileB.path]);
        expect(lease.fallbackAssetPaths, contains(fileB.path));
        expect(restarted.containsMediaPath(fileB.path), isFalse);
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
        await _pumpUntil(tester, () => purges.isNotEmpty);
        expect(purges, hasLength(1));
        expect(orphan.existsSync(), isFalse);
        expect(
          purges.single,
          contains(fileB.path),
          reason: 'B exists after sweep: ${fileB.existsSync()}',
        );
        expect(_digest(fileB.readAsBytesSync()), expected);
        expect(_digest(fileA.readAsBytesSync()), expected);
        _checkAlbums(restarted, ids, fileA, expected);
        await cold.load();
        _checkAlbums(cold, ids, fileA, expected);
        expect(cold.collectAllActiveMediaPaths(), contains(fileB.path));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      },
    );
  }
}
