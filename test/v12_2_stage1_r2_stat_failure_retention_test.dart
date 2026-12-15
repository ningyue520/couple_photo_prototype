import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_service.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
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

  const media = MethodChannel('couple_photo_prototype/media');
  late File x, y;
  late bool unavailable;
  late int failures;
  Future<AlbumLibraryStore> load() async {
    final store = AlbumLibraryStore();
    addTearDown(store.dispose);
    await store.load();
    return store;
  }

  Future<PhotoItem> photo(String id, {String? motion}) async {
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
      motionVideoPath: motion,
      mediaType: PhotoMediaType.motionPhoto.storageValue,
    );
  }

  setUp(() async {
    files = {};
    final root = await Directory.systemTemp.createTemp('merge_');
    addTearDown(() => root.delete(recursive: true));
    dir = await Directory('${root.path}/user_photos').create();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map?;
      final name = args?['fileName'] as String?;
      if (call.method == 'read') return files[name];
      if (call.method == 'readDetailed') {
        return {
          'ok': true,
          'exists': files.containsKey(name),
          'content': files[name],
        };
      }
      if (call.method == 'write' || call.method == 'writeDetailed') {
        files[name!] = args!['content'] as String;
        return call.method == 'write' ? true : {'ok': true};
      }
      return null;
    });
    x = await File('${dir.path}/X.mp4').writeAsBytes(bytes.reversed.toList());
    y = await File('${dir.path}/Y.mp4').writeAsBytes(bytes);
    lib = await load();
    mem = MemoryInteractionStore();
    addTearDown(mem.dispose);
    await mem.load();
    unavailable = true;
    failures = 0;
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(media, null);
  });

  for (final legacy in [false, true]) {
    Future<VerifiedMediaFile> verify(String path) async {
      if (unavailable && path == x.path) {
        failures++;
        if (!legacy) {
          return defaultLocalMediaFileVerifier(
            path,
            initialStat: (_) => File.fromUri(dir.uri.resolve('missing')).stat(),
            openProbe: (file) async => throw FileSystemException(
              'injected',
              file.path,
              const OSError('denied', 13),
            ),
          );
        }
        // Legacy notFound conflated stat failure and actual absence.
        return VerifiedMediaFile(
          path: path,
          exists: false,
          readable: false,
          byteLength: 0,
          failureReason: 'file_missing_or_not_regular',
        );
      }
      return defaultLocalMediaFileVerifier(path);
    }

    Future<DuplicateMergeResult> merge() async {
      await lib.flushChanges();
      final snapshot = await service.analyzeLibrary(
        libraryStore: lib,
        interactionStore: mem,
      );
      return service.mergeGroup(
        group: snapshot.duplicateGroups.single,
        libraryStore: lib,
        interactionStore: mem,
        fileVerifier: verify,
        referenceGuard: DuplicateMediaReferenceGuard(
          libraryStore: lib,
          unifiedAuthorizer: (_) => true,
        ),
        commitLibraryRewrite: lib.applyDuplicatePhotoMergePlan,
      );
    }

    test(
      'cross-album stat failure survives recovery, restart and disk purge, legacy=$legacy',
      () async {
        final digest = (await defaultLocalMediaFileVerifier(x.path)).sha256!;
        final a = lib.createAlbum(
          title: 'A',
          initialPhotos: [await photo('A', motion: x.path)],
        );
        final b = lib.createAlbum(
          title: 'B',
          initialPhotos: [await photo('B', motion: y.path)],
        );
        final result = await merge();
        expect(failures, greaterThan(0));
        expect(result.mergedGroupCount, 1);
        final first = lib.albumById(a.albumId)!.photos.single;
        final second = lib.albumById(b.albumId)!.photos.single;
        expect(first.assetPath, second.assetPath);
        expect(first.motionVideoPath, x.path);
        expect(second.motionVideoPath, y.path);
        unavailable = false;
        expect((await verify(x.path)).sha256, digest);
        final cold = await load();
        final old = DateTime.now().subtract(const Duration(days: 8));
        final orphan = await File('${dir.path}/orphan.mp4').writeAsBytes(bytes);
        await orphan.setLastModified(old);
        await x.setLastModified(old);
        // Emulate the native seven-day sweep on real files at the channel boundary.
        final protected = <String>{};
        messenger.setMockMethodCallHandler(media, (call) async {
          if (call.method != 'purgeOrphanMedia' ||
              call.arguments['dryRun'] != false) {
            return null;
          }
          protected.addAll(
            (call.arguments['activePaths'] as List).cast<String>(),
          );
          final active = protected.map((p) => File(p).uri).toSet();
          await for (final entity in dir.list()) {
            if (!active.contains(entity.uri) &&
                DateTime.now()
                        .difference((await entity.stat()).modified)
                        .inDays >=
                    7) {
              await entity.delete();
            }
          }
          return null;
        });
        await runStartupDuplicateMaintenanceLocked(
          libraryStore: cold,
          collectActiveMediaPaths: () => cold.collectAllActiveMediaPaths(),
          purgeOrphanMedia: (paths) async {
            await MediaImportService.instance.purgeOrphanMedia(
              paths,
              clearSearchHistory: false,
            );
          },
        );
        expect(protected, contains(x.path));
        expect(await orphan.exists(), isFalse);
        expect(await x.exists(), isTrue);
        expect((await verify(x.path)).sha256, digest);
        expect(
          cold.albumById(a.albumId)!.photos.single.motionVideoPath,
          x.path,
        );
      },
    );

    test(
      'same-album stat failure rejects the group and preserves both bindings, legacy=$legacy',
      () async {
        final a = lib.createAlbum(
          title: 'A',
          initialPhotos: [
            await photo('A', motion: x.path),
            await photo('B', motion: y.path),
          ],
        );
        final result = await merge();
        expect(failures, greaterThan(0));
        expect(result.skippedMotionConflictCount, 1);
        expect(result.mergedGroupCount, 0);
        expect(
          lib.albumById(a.albumId)!.photos.map((p) => p.motionVideoPath),
          unorderedEquals([x.path, y.path]),
        );
        expect(await x.exists(), isTrue);
        expect(await y.exists(), isTrue);
      },
    );
  }
}
