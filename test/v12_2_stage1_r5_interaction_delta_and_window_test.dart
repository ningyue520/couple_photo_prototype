import 'dart:async';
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
  final bytes = List<int>.generate(4096, (i) => i % 251);
  final sha = (StreamingSha256()..add(bytes)).finalizeHex();
  late AlbumLibraryStore lib;
  late MemoryInteractionStore mem;
  late Directory dir;
  late Map<String, String> files;

  const library = 'library_state.json';
  const memory = 'memories_state.json';
  late DuplicatePhotoGroup group;
  late String albumId;
  late List<String> wal;
  late Set<String> cleaned;
  String? fail;
  Future<void> Function(String)? beforeWrite;

  Future<PhotoItem> photo(String id) async {
    final f = await File('${dir.path}/$id.jpg').writeAsBytes(bytes);
    return PhotoItem(
      id: id,
      assetPath: f.path,
      timeLabel: '11:10',
      dateLabel: '2026.01.01',
      caption: id,
      aspectHint: 'portrait',
      createdAtMs: id == 'A' ? 100 : 200,
      sha256: sha,
      fileSizeBytes: bytes.length,
    );
  }

  Future<void> open() async {
    mem = MemoryInteractionStore(useDetailedStorage: true);
    await mem.load();
    lib = AlbumLibraryStore();
    await lib.load();
    lib.attachDurableInteractionCleanup((ids) async {
      await mem.removePhotoInteractionsDurably(ids);
      cleaned.addAll(ids);
    });
  }

  setUp(() async {
    wal = [];
    cleaned = {};
    fail = null;
    beforeWrite = null;
    files = {};
    final root = await Directory.systemTemp.createTemp('merge_');
    addTearDown(() => root.delete(recursive: true));
    dir = await Directory('${root.path}/user_photos').create();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map?;
      final name = args?['fileName'] as String?;
      if (call.method == 'readMemoryDeltas') return {'ok': true, 'lines': wal};
      if (call.method == 'appendMemoryDelta') {
        wal.add(args!['entryJson'] as String);
        return {'ok': true};
      }
      if (call.method == 'read') return files[name];
      if (call.method == 'readDetailed') {
        return {
          'ok': true,
          'exists': files.containsKey(name),
          'content': files[name],
        };
      }
      if (call.method == 'write' || call.method == 'writeDetailed') {
        await beforeWrite?.call(name!);
        if (name == fail) {
          return call.method == 'write'
              ? false
              : {'ok': false, 'errorCode': 'io_error'};
        }
        if (name == memory) wal.clear();
        files[name!] = args!['content'] as String;
        return call.method == 'write' ? true : {'ok': true};
      }
      return null;
    });
    await open();
    albumId = lib
        .createAlbum(
          title: 'pair',
          initialPhotos: [await photo('A'), await photo('B')],
        )
        .albumId;
    mem.addHearts('A', count: 3);
    mem.addHearts('B', count: 2);
    await mem.flush(forceFullCheckpoint: true);
    await lib.flushChanges();
    group = (await service.analyzeLibrary(
      libraryStore: lib,
      interactionStore: mem,
    )).duplicateGroups.single;
  });
  tearDown(() async {
    fail = null;
    beforeWrite = null;
    await lib.flush();
    await mem.flush();
    lib.dispose();
    mem.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<DuplicateMergeResult> merge({bool wrapped = false}) =>
      service.mergeGroup(
        group: group,
        libraryStore: lib,
        interactionStore: mem,
        commitLibraryRewrite: wrapped
            ? (plan) async => lib.applyDuplicatePhotoMergePlan(plan)
            : lib.applyDuplicatePhotoMergePlan,
        enablePhysicalDeletion: false,
      );

  Future<void> partial() async {
    fail = library;
    await expectLater(merge(), throwsStateError);
    fail = null;
    expect(lib.albumById(albumId)!.photos, hasLength(2));
    expect(mem.extraHeartsFor('A'), 5);
    expect(mem.extraHeartsFor('B'), 0);
    expect(cleaned, isEmpty);
  }

  Future<void> checkMerged(int hearts, {int other = 0}) async {
    await lib.flush();
    expect(lib.albumById(albumId)!.photos.single.id, 'A');
    expect(cleaned, {'B'});
    expect(mem.extraHeartsFor('A'), hearts);
    expect(mem.extraHeartsFor('B'), 0);
    expect(mem.totalExtraHeartsNotifier.value, hearts + other);
  }

  test(
    'delta WAL survives process loss and reconciles before durable cleanup',
    () async {
      await partial();
      final epoch = mem.interactionMutationEpoch;
      final checkpoint = files[memory]!;
      mem.addHearts('B');
      await mem.flush();
      expect(wal, hasLength(1));
      expect(files[memory], checkpoint);
      // Restart from committed bytes only, before any disposal flush.
      final oldMem = mem;
      final oldLib = lib;
      await open();
      oldMem.dispose();
      oldLib.dispose();
      expect(mem.interactionMutationEpoch, greaterThan(epoch));
      expect(mem.extraHeartsFor('B'), 1);
      expect(mem.extraHeartsFor('A'), 5);
      expect((await merge()).mergedGroupCount, 1);
      await checkMerged(6);
      await mem.reloadFromDisk();
      expect(mem.extraHeartsFor('A'), 6);
      expect(mem.extraHeartsFor('B'), 0);
    },
  );

  test('full checkpoint edits on the absorbed photo reconcile once', () async {
    await partial();
    mem.addHearts('B', count: 4);
    await mem.flush(forceFullCheckpoint: true);
    final result = await merge();
    expect(result.abortedDriftCount, 0);
    expect(result.mergedGroupCount, 1);
    await checkMerged(9);
  });

  test(
    'a heart during phase one is checkpointed again before the reader lock',
    () async {
      final readers = <int>[];
      beforeWrite = (name) async {
        if (name != memory) return;
        readers.add(MediaReferenceGuard.activeReaders.value);
        if (readers.length == 1) mem.addHearts('B');
      };
      expect((await merge()).mergedGroupCount, 1);
      expect(readers.take(2), [0, 0]);
      await checkMerged(6);
    },
  );

  test('unrelated heart does not abort a retry', () async {
    await partial();
    mem.addHearts('C');
    final result = await merge();
    expect(result.abortedDriftCount, 0);
    expect(result.mergedGroupCount, 1);
    await checkMerged(5, other: 1);
    expect(mem.extraHeartsFor('C'), 1);
  });

  for (final retry in [false, true]) {
    test('reader barrier catches a late heart, retry=$retry', () async {
      if (retry) await partial();
      Future<void> barrier() async {
        expect(mem.extraHeartsFor('A'), 5);
        mem.addHearts('B');
      }

      MediaReferenceGuard.registerTrimBarrier(barrier);
      try {
        final result = await merge(wrapped: retry);
        expect(result.abortedDriftCount, 1);
        expect(
          result.protectionReasons[group.sha256],
          'interaction_mutated_before_library_commit',
        );
      } finally {
        MediaReferenceGuard.unregisterTrimBarrier(barrier);
      }
      await lib.flush();
      expect(cleaned, isEmpty);
      expect(lib.albumById(albumId)!.photos, hasLength(2));
      expect(mem.extraHeartsFor('B'), 1);
      expect(MediaReferenceGuard.activeReaders.value, 0);
      expect((await merge()).mergedGroupCount, 1);
      await checkMerged(6);
    });
  }

  test(
    'commit redirect covers library flush and releases afterwards',
    () async {
      beforeWrite = (name) async {
        if (name != library) return;
        beforeWrite = null;
        mem.addHearts('B');
        expect(mem.extraHeartsFor('A'), 6);
        expect(mem.extraHeartsFor('B'), 0);
      };
      expect((await merge()).mergedGroupCount, 1);
      await checkMerged(6);
      mem.addHearts('B');
      expect(mem.extraHeartsFor('B'), 1);
    },
  );

  test(
    'failed checkpoint rolls back only the transfer and keeps epoch monotonic',
    () async {
      final entered = Completer<void>();
      final resume = Completer<void>();
      fail = memory;
      beforeWrite = (name) async {
        if (name == memory) {
          entered.complete();
          await resume.future;
        }
      };
      final pending = expectLater(merge(), throwsStateError);
      await entered.future.timeout(const Duration(seconds: 5));
      mem.addHearts('A');
      mem.addHearts('B');
      final epoch = mem.interactionMutationEpoch;
      resume.complete();
      await pending;
      fail = null;
      beforeWrite = null;
      expect(mem.interactionMutationEpoch, greaterThanOrEqualTo(epoch));
      expect(mem.extraHeartsFor('A'), 4);
      expect(mem.extraHeartsFor('B'), 3);
      expect(mem.totalExtraHeartsNotifier.value, 7);
      expect(lib.albumById(albumId)!.photos, hasLength(2));
      expect(cleaned, isEmpty);
    },
  );
}
