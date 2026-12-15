import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('couple_photo_prototype/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = DuplicatePhotoMergeService.instance;
  late Map<String, String> files;
  late Directory dir;
  late File a, b;
  late AlbumLibraryStore lib;
  late MemoryInteractionStore mem;
  late DuplicatePhotoGroup group;

  Future<AlbumLibraryStore> loadLibrary() async {
    final store = AlbumLibraryStore();
    addTearDown(store.dispose);
    await store.load();
    return store;
  }

  setUp(() async {
    files = <String, String>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map?;
      final name = args?['fileName'] as String?;
      if (call.method == 'read') return files[name];
      if (call.method == 'readDetailed') {
        return {'ok': true, 'content': files[name]};
      }
      if (call.method == 'write' || call.method == 'writeDetailed') {
        files[name!] = args!['content'] as String;
        return call.method == 'write' ? true : {'ok': true};
      }
      return null;
    });
    final root = await Directory.systemTemp.createTemp('r1_guard_');
    addTearDown(() => root.delete(recursive: true));
    dir = await Directory('${root.path}/user_photos').create();
    final bytes = List<int>.generate(4096, (i) => i % 251);
    a = await File('${dir.path}/A.jpg').writeAsBytes(bytes);
    b = await File('${dir.path}/B.jpg').writeAsBytes(bytes);
    final sha = (StreamingSha256()..add(bytes)).finalizeHex();
    lib = await loadLibrary();
    mem = MemoryInteractionStore();
    addTearDown(mem.dispose);
    await mem.load();
    for (final file in [a, b]) {
      final id = file == a ? 'first' : 'second';
      lib.createAlbum(
        title: id,
        initialPhotos: [
          PhotoItem(
            id: id,
            assetPath: file.path,
            timeLabel: '11:10',
            dateLabel: '2026.01.01',
            caption: id,
            aspectHint: 'portrait',
            createdAtMs: file == a ? 100 : 200,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
    }
    await lib.flushChanges();
    group = (await service.analyzeLibrary(
      libraryStore: lib,
      interactionStore: mem,
    )).duplicateGroups.single;
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<DuplicateMergeResult> merge(
    DuplicateMediaReferenceGuard guard,
    LocalMediaFileDetailedDeleter delete, {
    bool checkCommit = false,
  }) => service.mergeGroup(
    group: group,
    libraryStore: lib,
    interactionStore: mem,
    referenceGuard: guard,
    detailedFileDeleter: delete,
    commitLibraryRewrite: (plan) async {
      final result = await lib.applyDuplicatePhotoMergePlan(plan);
      if (checkCommit) {
        final cold = await loadLibrary();
        expect(
          cold.pendingDuplicateMergeLeases.values.single.retainedProtectedPaths,
          contains(b.path),
        );
      }
      return result;
    },
  );

  test(
    'exclusion affects only matching fallbacks in the requested lease',
    () async {
      final state =
          jsonDecode(files['library_state.json']!) as Map<String, dynamic>;
      final first = DuplicateMergePendingLease(
        mergeOpId: 'first',
        sha256: group.sha256,
        canonicalAssetPath: 'A.jpg',
        canonicalMotionBySha: const {'motion': 'A.mov'},
        fallbackAssetPaths: [
          'B.jpg',
          'A.jpg',
          'shared.jpg',
          'kept.jpg',
          b.path,
        ],
        fallbackMotionPathsBySha: const {
          'motion': ['A.mov', 'B.mov'],
        },
        retainedProtectedPaths: const ['kept.jpg'],
      );
      final second = DuplicateMergePendingLease(
        mergeOpId: 'second',
        sha256: group.sha256,
        canonicalAssetPath: 'C.jpg',
        fallbackAssetPaths: const ['shared.jpg'],
      );
      state['pendingDuplicateMergeLeases'] = [first.toJson(), second.toJson()];
      files['library_state.json'] = jsonEncode(state);
      final cold = await loadLibrary();
      Set<String> without(String path) => cold.collectAllActiveMediaPaths(
        excludingMergeOpId: 'first',
        excludingFallbackPath: path,
      );
      expect(without('b.JPG'), isNot(contains('B.jpg')));
      expect(without('b.MOV'), isNot(contains('B.mov')));
      for (final p in ['A.jpg', 'A.mov', 'shared.jpg', 'kept.jpg', b.path]) {
        expect(without(p), contains(p));
      }
      expect(
        cold.collectAllActiveMediaPaths(),
        containsAll(['B.jpg', 'B.mov']),
      );
    },
  );

  test('ending a reader does not undo a denied deletion lease', () async {
    final release = MediaReferenceGuard.acquire();
    try {
      final result = await merge(
        DuplicateMediaReferenceGuard(
          libraryStore: lib,
          unifiedAuthorizer: (_) => true,
        ),
        (_) async => fail('Reader must block deletion'),
      );
      expect(result.protectionReasons[b.path], 'active_reader_protected');
    } finally {
      release();
    }
    expect(MediaReferenceGuard.activeReaders.value, 0);
    final cold = await loadLibrary();
    expect(
      cold.pendingDuplicateMergeLeases.values.single.retainedProtectedPaths,
      contains(b.path),
    );
    expect(cold.collectAllActiveMediaPaths(), contains(b.path));
  });

  for (final mode in ['denied', 'starred', 'migration', 'failed']) {
    test(
      '$mode retains the rewritten copy through recovery and an eight-day disk sweep',
      () async {
        final old = DateTime.now().subtract(const Duration(days: 8));
        await b.setLastModified(old);
        final orphan = await File('${dir.path}/unreferenced.jpg')
            .writeAsString('old');
        await orphan.setLastModified(old);
        final guard = DuplicateMediaReferenceGuard(
          libraryStore: lib,
          isAlbumStarred: (_) => mode == 'starred',
          isMigrationOrStarProtected: (p) => mode == 'migration' && p == b.path,
          unifiedAuthorizer: (_) => mode != 'denied',
        );
        var attempted = false;
        final result = await merge(guard, (p) async {
          attempted = true;
          expect(lib.collectAllActiveMediaPaths(), contains(p));
          return const LocalFileDeleteOutcome(
            deleted: false,
            alreadyAbsent: false,
            deletedBytes: 0,
          );
        }, checkCommit: mode == 'starred' || mode == 'migration');
        expect(attempted, mode == 'failed');
        expect(result.failedPhysicalDeleteCount, mode == 'failed' ? 1 : 0);
        if (mode != 'failed') {
          expect(
            result.protectionReasons[b.path],
            mode == 'denied'
                ? 'unified_guard_denied'
                : 'pre_rewrite_star_or_migration_protected',
          );
        }
        expect(lib.containsMediaPath(b.path), isFalse);
        expect(lib.collectAllActiveMediaPaths(), contains(b.path));
        final lease = lib.pendingDuplicateMergeLeases.values.single;
        expect(lease.fallbackAssetPaths, contains(b.path));
        expect(lease.retainedProtectedPaths, contains(b.path));
        expect(
          lib.collectAllActiveMediaPaths(
            excludingMergeOpId: lease.mergeOpId,
            excludingFallbackPath: b.path,
          ),
          contains(b.path),
        );
        final cold = await loadLibrary();
        expect(cold.collectAllActiveMediaPaths(), contains(b.path));
        await runLockedDuplicateMaintenanceAndOrphanPurge<void>(
          libraryStore: cold,
          collectActiveMediaPaths: () async =>
              cold.collectAllActiveMediaPaths(),
          purgeOrphanMedia: (active) async {
            expect(active, contains(b.path));
            final names = active
                .map((p) => File(p).uri.pathSegments.last)
                .toSet();
            await for (final entity in dir.list()) {
              if (!names.contains(entity.uri.pathSegments.last) &&
                  DateTime.now()
                          .difference((await entity.stat()).modified)
                          .inDays >=
                      7) {
                await entity.delete();
              }
            }
          },
        );
        expect(await orphan.exists(), isFalse);
        expect(await b.readAsBytes(), await a.readAsBytes());
        final recovered =
            (await loadLibrary()).pendingDuplicateMergeLeases.values.single;
        expect(recovered.fallbackAssetPaths, isEmpty);
        expect(recovered.retainedProtectedPaths, contains(b.path));
      },
    );
  }

  test(
    'manual cleanup waits for authorization and collects only after deletion',
    () async {
      final entered = Completer<void>();
      final unblock = Completer<bool>();
      final events = <String>[];
      final merging = merge(
        DuplicateMediaReferenceGuard(
          libraryStore: lib,
          unifiedAuthorizer: (p) {
            entered.complete();
            return unblock.future;
          },
        ),
        (p) async {
          events.add('delete');
          await File(p).delete();
          return const LocalFileDeleteOutcome(
            deleted: true,
            alreadyAbsent: false,
            deletedBytes: 4096,
          );
        },
      );
      await entered.future.timeout(const Duration(seconds: 5));
      expect(lib.collectAllActiveMediaPaths(), contains(b.path));
      final cleaning = runLockedDuplicateMaintenanceAndOrphanPurge<int>(
        libraryStore: lib,
        collectActiveMediaPaths: () async {
          events.add('collect');
          return lib.collectAllActiveMediaPaths();
        },
        purgeOrphanMedia: (paths) async {
          events.add('purge');
          expect(paths, contains(a.path));
          expect(paths, isNot(contains(b.path)));
          return 42;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
      unblock.complete(true);
      expect((await merging).deletedPhysicalFileCount, 1);
      expect((await cleaning).report, 42);
      expect(events, ['delete', 'collect', 'purge']);
      expect(lib.pendingDuplicateMergeLeases, isEmpty);
    },
  );
}
