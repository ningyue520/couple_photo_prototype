import 'dart:io';

import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_service.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/widgets/settings/settings_storage_slim_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

String _sha256Hex(List<int> bytes) {
  final hasher = StreamingSha256();
  hasher.add(bytes);
  return hasher.finalizeHex();
}

Future<File> _writeFile(Directory dir, String name, List<int> bytes) async {
  final file = File('${dir.path}/$name');
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Future<bool> _realDiskDelete(String path) async {
  final f = File(path);
  if (!await f.exists()) return false;
  await f.delete();
  return !await f.exists();
}

/// 模拟原生 7 天宽限期孤儿清理：仅保留 [activePaths] 中列出的文件名，删除其余 mtime > 7 天的文件。
Future<List<String>> _simulateOrphanPurge({
  required Directory userPhotosDir,
  required Set<String> activePaths,
  required DateTime now,
}) async {
  final protectedNames = activePaths
      .map((p) => p.replaceAll('\\', '/').split('/').last)
      .where((n) => n.isNotEmpty)
      .toSet();
  final deleted = <String>[];
  if (!await userPhotosDir.exists()) return deleted;
  await for (final entity in userPhotosDir.list()) {
    if (entity is! File) continue;
    final name = entity.path.replaceAll('\\', '/').split('/').last;
    if (protectedNames.contains(name)) continue;
    final stat = await entity.stat();
    if (now.difference(stat.modified) >= const Duration(days: 7)) {
      await entity.delete();
      deleted.add(entity.path);
    }
  }
  return deleted;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');

  late Directory sandboxDir;
  late Directory userPhotosDir;
  late Map<String, String> persistedFiles;
  late bool failLibraryWrite;

  setUp(() async {
    sandboxDir = await Directory.systemTemp.createTemp('n33_r1257_remed_');
    userPhotosDir = Directory('${sandboxDir.path}/user_photos');
    await userPhotosDir.create(recursive: true);
    persistedFiles = <String, String>{};
    failLibraryWrite = false;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, (call) async {
          final args = (call.arguments as Map?)?.cast<String, Object?>();
          final fileName = args?['fileName']?.toString() ?? '';
          switch (call.method) {
            case 'read':
              return persistedFiles[fileName];
            case 'readDetailed':
              return <String, Object?>{
                'ok': true,
                'exists': persistedFiles.containsKey(fileName),
                'content': persistedFiles[fileName],
              };
            case 'write':
              if (failLibraryWrite && fileName == 'library_state.json') {
                return false;
              }
              persistedFiles[fileName] = args?['content']?.toString() ?? '';
              return true;
            case 'writeDetailed':
              if (failLibraryWrite && fileName == 'library_state.json') {
                return <String, Object?>{'ok': false, 'errorCode': 'io_error'};
              }
              persistedFiles[fileName] = args?['content']?.toString() ?? '';
              return <String, Object?>{'ok': true};
            case 'readMemoryDeltas':
            case 'appendMemoryDeltas':
            case 'clearMemoryDeltas':
              return null;
            default:
              return null;
          }
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mediaChannel, null);
    if (await sandboxDir.exists()) {
      try {
        await sandboxDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  Future<
    ({
      AlbumLibraryStore lib,
      MemoryInteractionStore mem,
      RitualsStore rituals,
      CoupleSpaceStore couple,
    })
  >
  createLoadedStores() async {
    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore(deltaCheckpointThreshold: 1);
    final rituals = RitualsStore();
    final couple = CoupleSpaceStore();
    addTearDown(lib.dispose);
    addTearDown(mem.dispose);
    addTearDown(rituals.dispose);
    addTearDown(couple.dispose);
    await lib.load();
    await mem.load();
    await rituals.load();
    await couple.load();
    return (lib: lib, mem: mem, rituals: rituals, couple: couple);
  }

  group('R1 · 持久化回退租约、失效自动修复图库、跨重启先恢复再清孤儿（含 7 天旧照片）', () {
    test('保存期间 A 掉盘失效：即时修复两册图库回 B 并落盘，跨重启 + 7 天旧照片孤儿清理均 0 误删且摘要一致', () async {
      final s = await createLoadedStores();
      final imgBytes = List<int>.generate(6144, (i) => (i * 19 + 5) & 0xFF);
      final sha = _sha256Hex(imgBytes);
      final fileA = await _writeFile(userPhotosDir, 'r1_old_a.jpg', imgBytes);
      final fileB = await _writeFile(userPhotosDir, 'r1_old_b.jpg', imgBytes);
      // 模拟超过 7 天的旧照片修改时间，避免孤儿清理因 7 天宽限期掩盖真实缺陷
      final tenDaysAgo = DateTime.now().subtract(const Duration(days: 10));
      await fileA.setLastModified(tenDaysAgo);
      await fileB.setLastModified(tenDaysAgo);

      final albumA = s.lib.createAlbum(
        title: '旧照甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r1_p_a',
            assetPath: fileA.path,
            timeLabel: '08:00',
            dateLabel: '2026.01.01',
            caption: '甲',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      final albumB = s.lib.createAlbum(
        title: '旧照乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r1_p_b',
            assetPath: fileB.path,
            timeLabel: '08:05',
            dateLabel: '2026.01.01',
            caption: '乙',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );

      final res = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: snap.duplicateGroups.first,
        libraryStore: s.lib,
        interactionStore: s.mem,
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
        referenceGuard: s.lib.createUnifiedDuplicateReferenceGuard(
          ritualsStore: s.rituals,
          coupleSpaceStore: s.couple,
        ),
        commitLibraryRewrite: (plan) async {
          final outcome = await s.lib.applyDuplicatePhotoMergePlan(plan);
          // 保存完成瞬间 A 掉盘消失
          if (await fileA.exists()) await fileA.delete();
          return outcome;
        },
        fileDeleter: _realDiskDelete,
      );

      expect(res.deletedPhysicalFileCount, 0);
      expect(
        res.protectionReasons[fileB.path],
        'canonical_survivor_unhealthy_before_delete',
      );
      // 断言两册已自动修复回健康的 B
      expect(s.lib.albumById(albumA.albumId)!.photos.single.assetPath, fileB.path);
      expect(s.lib.albumById(albumB.albumId)!.photos.single.assetPath, fileB.path);

      // 模拟跨重启：全新 Store 从持久化 JSON 加载，按生产启动顺序先恢复租约再执行 7 天孤儿清理
      final restarted = await createLoadedStores();
      await DuplicatePhotoMergeService.instance.recoverPendingLeases(
        libraryStore: restarted.lib,
      );
      final purged = await _simulateOrphanPurge(
        userPhotosDir: userPhotosDir,
        activePaths: restarted.lib.collectAllActiveMediaPaths(),
        now: DateTime.now(),
      );
      expect(purged, isEmpty);
      expect(
        restarted.lib.albumById(albumA.albumId)!.photos.single.assetPath,
        fileB.path,
      );
      expect(
        restarted.lib.albumById(albumB.albumId)!.photos.single.assetPath,
        fileB.path,
      );
      final verifiedB = await defaultLocalMediaFileVerifier(fileB.path);
      expect(verifiedB.isHealthy, isTrue);
      expect(verifiedB.sha256, sha);
    });

    test('保存落盘后立刻崩溃跳过 Phase 4：跨重启租约持续保护 10 天旧照 B，启动先恢复再清孤儿后两册可读', () async {
      final s = await createLoadedStores();
      final imgBytes = List<int>.generate(5120, (i) => (i * 23 + 11) & 0xFF);
      final sha = _sha256Hex(imgBytes);
      final fileA = await _writeFile(userPhotosDir, 'r1_crash_a.jpg', imgBytes);
      final fileB = await _writeFile(userPhotosDir, 'r1_crash_b.jpg', imgBytes);
      final tenDaysAgo = DateTime.now().subtract(const Duration(days: 10));
      await fileA.setLastModified(tenDaysAgo);
      await fileB.setLastModified(tenDaysAgo);

      final albumA = s.lib.createAlbum(
        title: '崩溃甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'c_a',
            assetPath: fileA.path,
            timeLabel: '09:00',
            dateLabel: '2026.01.02',
            caption: '甲',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      final albumB = s.lib.createAlbum(
        title: '崩溃乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'c_b',
            assetPath: fileB.path,
            timeLabel: '09:05',
            dateLabel: '2026.01.02',
            caption: '乙',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final built = DuplicatePhotoMergeService.buildMergePlan(
        group: snap.duplicateGroups.first,
        libraryStore: s.lib,
      );
      // 模拟只执行到 Phase 3 落盘提交即断电崩溃（未进入 Phase 4），同时主副本 A 消失
      await s.lib.applyDuplicatePhotoMergePlan(built.albumPlan);
      await fileA.delete();

      // 模拟冷启动加载
      final restarted = await createLoadedStores();
      // 即使尚未恢复，持久化租约已确保 B 在 collectAllActiveMediaPaths 中受保护！
      expect(restarted.lib.pendingDuplicateMergeLeases, isNotEmpty);
      expect(restarted.lib.collectAllActiveMediaPaths(), contains(fileB.path));

      // 启动顺序：先恢复租约修复图库，再清孤儿
      final repaired = await DuplicatePhotoMergeService.instance
          .recoverPendingLeases(libraryStore: restarted.lib);
      expect(repaired, 1);
      expect(restarted.lib.pendingDuplicateMergeLeases, isEmpty);

      final purged = await _simulateOrphanPurge(
        userPhotosDir: userPhotosDir,
        activePaths: restarted.lib.collectAllActiveMediaPaths(),
        now: DateTime.now(),
      );
      expect(purged, isEmpty);
      expect(
        restarted.lib.albumById(albumA.albumId)!.photos.single.assetPath,
        fileB.path,
      );
      expect(
        restarted.lib.albumById(albumB.albumId)!.photos.single.assetPath,
        fileB.path,
      );
      final verifiedB = await defaultLocalMediaFileVerifier(fileB.path);
      expect(verifiedB.isHealthy, isTrue);
      expect(verifiedB.sha256, sha);
    });
  });

  group('R2 · 混合视频组 X/X/Y 逐摘要复验、同册/跨册暂不可读视频保护与跨重启恢复', () {
    test('三册同静图、视频 X1/X2 同内容、Y 不同：保存期间 X1 消失绝不删 X2，自动修复回 X2 且跨重启摘要一致', () async {
      final s = await createLoadedStores();
      final imgBytes = List<int>.generate(4096, (i) => (i * 7 + 3) & 0xFF);
      final imgSha = _sha256Hex(imgBytes);
      final vidXBytes = List<int>.generate(9000, (i) => (i * 11 + 1) & 0xFF);
      final vidYBytes = List<int>.generate(9000, (i) => (i * 17 + 9) & 0xFF);
      final vidXSha = _sha256Hex(vidXBytes);
      final vidYSha = _sha256Hex(vidYBytes);

      final img1 = await _writeFile(userPhotosDir, 'xxy_img_1.jpg', imgBytes);
      final img2 = await _writeFile(userPhotosDir, 'xxy_img_2.jpg', imgBytes);
      final img3 = await _writeFile(userPhotosDir, 'xxy_img_3.jpg', imgBytes);
      final vidX1 = await _writeFile(userPhotosDir, 'xxy_x1.motion.mp4', vidXBytes);
      final vidX2 = await _writeFile(userPhotosDir, 'xxy_x2.motion.mp4', vidXBytes);
      final vidY = await _writeFile(userPhotosDir, 'xxy_y.motion.mp4', vidYBytes);

      final oldTime = DateTime.now().subtract(const Duration(days: 10));
      await vidX2.setLastModified(oldTime);

      final album1 = s.lib.createAlbum(
        title: '册X1',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_x1',
            assetPath: img1.path,
            motionVideoPath: vidX1.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionDurationMs: 2200,
            timeLabel: '10:00',
            dateLabel: '2026.05.01',
            caption: 'X1',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: imgSha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      final album2 = s.lib.createAlbum(
        title: '册X2',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_x2',
            assetPath: img2.path,
            motionVideoPath: vidX2.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionDurationMs: 2200,
            timeLabel: '10:01',
            dateLabel: '2026.05.01',
            caption: 'X2',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: imgSha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      final album3 = s.lib.createAlbum(
        title: '册Y',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_y',
            assetPath: img3.path,
            motionVideoPath: vidY.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionDurationMs: 2600,
            timeLabel: '10:02',
            dateLabel: '2026.05.01',
            caption: 'Y',
            aspectHint: 'portrait',
            createdAtMs: 300,
            sha256: imgSha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );

      final res = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: snap.duplicateGroups.first,
        libraryStore: s.lib,
        interactionStore: s.mem,
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
        referenceGuard: s.lib.createUnifiedDuplicateReferenceGuard(
          ritualsStore: s.rituals,
          coupleSpaceStore: s.couple,
        ),
        commitLibraryRewrite: (plan) async {
          // 验证逐摘要保存了 X 与 Y 两条幸存视频路径（尽管 canonicalMotionVideoPath 为 null）
          expect(plan.canonicalMotionVideoPath, isNull);
          expect(plan.canonicalMotionPathsBySha[vidXSha], vidX1.path);
          expect(plan.canonicalMotionPathsBySha[vidYSha], vidY.path);
          final outcome = await s.lib.applyDuplicatePhotoMergePlan(plan);
          // 模拟保存期间 X1 消失（此时静图 img1 仍健康！）
          await vidX1.delete();
          return outcome;
        },
        fileDeleter: _realDiskDelete,
      );

      // X2 绝不能被删！应被逐摘要复验拦截并自动修复图库回 X2
      expect(
        res.protectionReasons[vidX2.path],
        'canonical_motion_unhealthy_before_delete',
      );
      expect(await vidX2.exists(), isTrue);
      expect(await vidY.exists(), isTrue);

      // 跨重启 + 7 天孤儿清理验证
      final restarted = await createLoadedStores();
      await DuplicatePhotoMergeService.instance.recoverPendingLeases(
        libraryStore: restarted.lib,
      );
      final purged = await _simulateOrphanPurge(
        userPhotosDir: userPhotosDir,
        activePaths: restarted.lib.collectAllActiveMediaPaths(),
        now: DateTime.now(),
      );
      expect(purged, isEmpty);
      expect(
        restarted.lib.albumById(album1.albumId)!.photos.single.motionVideoPath,
        vidX2.path,
      );
      expect(
        restarted.lib.albumById(album2.albumId)!.photos.single.motionVideoPath,
        vidX2.path,
      );
      expect(
        restarted.lib.albumById(album3.albumId)!.photos.single.motionVideoPath,
        vidY.path,
      );
      expect((await defaultLocalMediaFileVerifier(vidX2.path)).sha256, vidXSha);
      expect((await defaultLocalMediaFileVerifier(vidY.path)).sha256, vidYSha);
    });

    test('同册一件健康视频与一件暂不可读视频：整组拒绝合并，暂不可读视频绑定与文件 100% 保留', () async {
      final s = await createLoadedStores();
      final imgBytes = List<int>.generate(4096, (i) => (i * 5 + 7) & 0xFF);
      final imgSha = _sha256Hex(imgBytes);
      final vidBytes = List<int>.generate(6000, (i) => (i * 3 + 2) & 0xFF);

      final img1 = await _writeFile(userPhotosDir, 'unread_img1.jpg', imgBytes);
      final img2 = await _writeFile(userPhotosDir, 'unread_img2.jpg', imgBytes);
      final vidGood = await _writeFile(userPhotosDir, 'unread_good.motion.mp4', vidBytes);
      final vidTempUnreadable = await _writeFile(
        userPhotosDir,
        'unread_locked.motion.mp4',
        List<int>.generate(6000, (i) => (i * 29 + 4) & 0xFF),
      );

      final album = s.lib.createAlbum(
        title: '同册暂不可读',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'u_1',
            assetPath: img1.path,
            motionVideoPath: vidGood.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '11:00',
            dateLabel: '2026.05.02',
            caption: '健康实况',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: imgSha,
            fileSizeBytes: imgBytes.length,
          ),
          PhotoItem(
            id: 'u_2',
            assetPath: img2.path,
            motionVideoPath: vidTempUnreadable.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '11:01',
            dateLabel: '2026.05.02',
            caption: '暂不可读实况',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: imgSha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );

      final res = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: snap.duplicateGroups.first,
        libraryStore: s.lib,
        interactionStore: s.mem,
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
        referenceGuard: s.lib.createUnifiedDuplicateReferenceGuard(
          ritualsStore: s.rituals,
          coupleSpaceStore: s.couple,
        ),
        commitLibraryRewrite: s.lib.applyDuplicatePhotoMergePlan,
        fileDeleter: _realDiskDelete,
        fileVerifier: (path) async {
          if (normalizeDuplicatePathKey(path) ==
              normalizeDuplicatePathKey(vidTempUnreadable.path)) {
            return VerifiedMediaFile(
              path: path,
              exists: true,
              readable: false,
              byteLength: 0,
              failureReason: 'io_error:13',
            );
          }
          return defaultLocalMediaFileVerifier(path);
        },
      );

      expect(res.mergedGroupCount, 0);
      expect(res.skippedMotionConflictCount, 1);
      expect(
        res.protectionReasons[imgSha],
        'unreadable_motion_video_in_same_album',
      );
      expect(s.lib.albumById(album.albumId)!.photos.length, 2);
      expect(await vidTempUnreadable.exists(), isTrue);
    });
  });

  group('R5 · 操作 ID 含幸存者、持久对账防换幸存者/新增互动漏移、修订号与全路径锁定、按字段回滚', () {
    test('首次同册 A 吸收 B 的心落盘但图库失败，A 文件随后失效重试改选 B：对账不一致立即中止，A 与合计红心 0 丢失', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(4096, (i) => (i * 13 + 3) & 0xFF);
      final sha = _sha256Hex(bytes);
      final fileA = await _writeFile(userPhotosDir, 'r5_swap_a.jpg', bytes);
      final fileB = await _writeFile(userPhotosDir, 'r5_swap_b.jpg', bytes);

      final album = s.lib.createAlbum(
        title: '换幸存者测试',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_a',
            assetPath: fileA.path,
            timeLabel: '12:00',
            dateLabel: '2026.05.10',
            caption: 'A',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
          PhotoItem(
            id: 'p_b',
            assetPath: fileB.path,
            timeLabel: '12:01',
            dateLabel: '2026.05.10',
            caption: 'B',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      s.mem.addHearts('p_a', count: 5);
      s.mem.addHearts('p_b', count: 3);
      await s.mem.flush(forceFullCheckpoint: true);
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final group = snap.duplicateGroups.first;

      // 首次：互动落盘成功（p_a 吸收 p_b 共 8 颗心），图库落盘失败
      failLibraryWrite = true;
      await expectLater(
        () => DuplicatePhotoMergeService.instance.mergeGroup(
          group: group,
          libraryStore: s.lib,
          interactionStore: s.mem,
          ritualsStore: s.rituals,
          coupleSpaceStore: s.couple,
          referenceGuard: s.lib.createUnifiedDuplicateReferenceGuard(
            ritualsStore: s.rituals,
            coupleSpaceStore: s.couple,
          ),
          commitLibraryRewrite: s.lib.applyDuplicatePhotoMergePlan,
          fileDeleter: _realDiskDelete,
        ),
        throwsA(isA<StateError>()),
      );
      failLibraryWrite = false;
      expect(s.mem.extraHeartsFor('p_a'), 8);
      expect(s.mem.extraHeartsFor('p_b'), 0);

      // 随后 A 文件失效，相同成员重试时会重选 B 作为幸存者
      await fileA.delete();

      final retryRes = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: group,
        libraryStore: s.lib,
        interactionStore: s.mem,
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
        referenceGuard: s.lib.createUnifiedDuplicateReferenceGuard(
          ritualsStore: s.rituals,
          coupleSpaceStore: s.couple,
        ),
        commitLibraryRewrite: s.lib.applyDuplicatePhotoMergePlan,
        fileDeleter: _realDiskDelete,
      );

      expect(retryRes.mergedGroupCount, 0);
      expect(retryRes.abortedDriftCount, 1);
      expect(
        retryRes.protectionReasons[sha],
        'interaction_merge_survivor_mismatch',
      );
      // A 仍留在相册中，8 颗红心完好无损
      expect(s.lib.albumById(album.albumId)!.photos.length, 2);
      expect(s.mem.extraHeartsFor('p_a'), 8);
    });

    test('首次互动落盘后图库失败，幸存者 B 新增 4 颗心后重试成功，完整保留 9 颗心', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(4096, (i) => (i * 15 + 1) & 0xFF);
      final sha = _sha256Hex(bytes);
      final fileA = await _writeFile(userPhotosDir, 'r5_rev_a.jpg', bytes);
      final fileB = await _writeFile(userPhotosDir, 'r5_rev_b.jpg', bytes);

      final album = s.lib.createAlbum(
        title: '互动版本对账',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'rv_a',
            assetPath: fileA.path,
            timeLabel: '13:00',
            dateLabel: '2026.05.11',
            caption: 'A',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
          PhotoItem(
            id: 'rv_b',
            assetPath: fileB.path,
            timeLabel: '13:01',
            dateLabel: '2026.05.11',
            caption: 'B',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      s.mem.addHearts('rv_a', count: 2);
      s.mem.addHearts('rv_b', count: 3);
      await s.mem.flush(forceFullCheckpoint: true);
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final group = snap.duplicateGroups.first;

      failLibraryWrite = true;
      await expectLater(
        () => DuplicatePhotoMergeService.instance.mergeGroup(
          group: group,
          libraryStore: s.lib,
          interactionStore: s.mem,
          ritualsStore: s.rituals,
          coupleSpaceStore: s.couple,
          referenceGuard: s.lib.createUnifiedDuplicateReferenceGuard(
            ritualsStore: s.rituals,
            coupleSpaceStore: s.couple,
          ),
          commitLibraryRewrite: s.lib.applyDuplicatePhotoMergePlan,
          fileDeleter: _realDiskDelete,
        ),
        throwsA(isA<StateError>()),
      );
      failLibraryWrite = false;

      // 失败后用户给源项 rv_b 新增 4 颗心
      s.mem.addHearts('rv_b', count: 4);
      await s.mem.flush(forceFullCheckpoint: true);

      final retryRes = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: group,
        libraryStore: s.lib,
        interactionStore: s.mem,
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
        referenceGuard: s.lib.createUnifiedDuplicateReferenceGuard(
          ritualsStore: s.rituals,
          coupleSpaceStore: s.couple,
        ),
        commitLibraryRewrite: s.lib.applyDuplicatePhotoMergePlan,
        fileDeleter: _realDiskDelete,
      );

      expect(retryRes.mergedGroupCount, 1);
      expect(retryRes.abortedDriftCount, 0);
      expect(retryRes.removedSameAlbumPhotoCount, 1);
      expect(s.lib.albumById(album.albumId)!.photos.single.id, 'rv_b');
      expect(s.mem.extraHeartsFor('rv_a'), 0);
      expect(s.mem.extraHeartsFor('rv_b'), 9);
      expect(s.mem.extraHeartsFor('rv_a') + s.mem.extraHeartsFor('rv_b'), 9);
      expect(s.mem.totalExtraHeartsNotifier.value, 9);
    });

    test('expectedLibraryRevision 提交比对与同 ID 幸存者并发编辑按字段回滚', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(4096, (i) => (i * 17 + 2) & 0xFF);
      final sha = _sha256Hex(bytes);
      final fileA = await _writeFile(userPhotosDir, 'r5_fld_a.jpg', bytes);
      final fileB = await _writeFile(userPhotosDir, 'r5_fld_b.jpg', bytes);

      final albumA = s.lib.createAlbum(
        title: '字段甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'fld_a',
            assetPath: fileA.path,
            timeLabel: '14:00',
            dateLabel: '2026.05.12',
            caption: '原甲',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      final albumB = s.lib.createAlbum(
        title: '字段乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'fld_b',
            assetPath: fileB.path,
            timeLabel: '14:01',
            dateLabel: '2026.05.12',
            caption: '原标题',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final built = DuplicatePhotoMergeService.buildMergePlan(
        group: snap.duplicateGroups.first,
        libraryStore: s.lib,
      );

      // 1. 验证 expectedLibraryRevision 漂移立即被拦截
      s.lib.createAlbum(title: '并发无关相册');
      await expectLater(
        () => s.lib.applyDuplicatePhotoMergePlan(built.albumPlan),
        throwsA(
          isA<DuplicateMergeDriftException>().having(
            (e) => e.reason,
            'reason',
            'library_revision_drifted_before_commit',
          ),
        ),
      );

      // 2. 重建最新计划，在写盘失败窗口并发修改同 ID 幸存者 fld_b 的 caption，验证按字段回滚不覆盖并发编辑！
      final freshPlan = DuplicatePhotoMergeService.buildMergePlan(
        group: snap.duplicateGroups.first,
        libraryStore: s.lib,
      ).albumPlan;

      var injectedConcurrentEdit = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(storageChannel, (call) async {
            final args = (call.arguments as Map?)?.cast<String, Object?>();
            final fileName = args?['fileName']?.toString() ?? '';
            if ((call.method == 'write' || call.method == 'writeDetailed') &&
                fileName == 'library_state.json') {
              if (!injectedConcurrentEdit) {
                injectedConcurrentEdit = true;
                // 在 flushChanges 异步落盘窗口中，同期并发编辑同一幸存者 fld_b 的标题和地点！
                s.lib.updatePhotoMeta(
                  albumId: albumB.albumId,
                  photoId: 'fld_b',
                  caption: '并发新标题',
                  location: '并发新地点',
                );
              }
              return call.method == 'writeDetailed'
                  ? <String, Object?>{'ok': false, 'errorCode': 'io_error'}
                  : false;
            }
            return call.method == 'readDetailed'
                ? <String, Object?>{'ok': true, 'content': persistedFiles[fileName]}
                : persistedFiles[fileName];
          });

      await expectLater(
        () => s.lib.applyDuplicatePhotoMergePlan(freshPlan),
        throwsA(isA<StateError>()),
      );

      final rolledBackB = s.lib.albumById(albumB.albumId)!.photos.single;
      // assetPath 准确回滚回合并前的 fileB.path
      expect(rolledBackB.assetPath, fileB.path);
      // 同期并发修改的 caption 和 location 100% 保留，未被 origSurvivor 整张覆盖！
      expect(rolledBackB.caption, '并发新标题');
      expect(rolledBackB.location, '并发新地点');
      expect(s.lib.albumById(albumA.albumId)!.photos.single.assetPath, fileA.path);
    });
  });

  group('R7 · 原生区分已不存在真实释放字节 & 弹层区分漂移/冲突/无健康主件', () {
    test('原生返回 alreadyAbsent=true 时 0 字节计入 reclaimedBytes，绝不多计', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(8192, (i) => (i * 9 + 6) & 0xFF);
      final sha = _sha256Hex(bytes);
      final fileA = await _writeFile(userPhotosDir, 'r7_abs_a.jpg', bytes);
      final fileB = await _writeFile(userPhotosDir, 'r7_abs_b.jpg', bytes);

      s.lib.createAlbum(
        title: 'R7甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r7_a',
            assetPath: fileA.path,
            timeLabel: '15:00',
            dateLabel: '2026.05.13',
            caption: 'A',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      s.lib.createAlbum(
        title: 'R7乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r7_b',
            assetPath: fileB.path,
            timeLabel: '15:01',
            dateLabel: '2026.05.13',
            caption: 'B',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      await s.lib.flushChanges();

      var watchDelete = false;
      var prematureReader = false;
      late Future<void> reader;
      // Mock 原生返回新 Map 协议：文件在核验后已被其他操作先删，返回 alreadyAbsent=true, deleted=false, deletedBytes=0
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, (call) async {
            if (call.method == 'deletePhotoFile') {
              if (watchDelete) {
                reader = MediaReferenceGuard.acquireConfirmed().then((release) {
                  prematureReader = watchDelete;
                  release();
                });
                await Future<void>.delayed(Duration.zero);
                watchDelete = false;
              }
              return <String, Object?>{
                'deleted': false,
                'alreadyAbsent': true,
                'deletedBytes': 0,
                'reason': 'already_absent',
              };
            }
            return null;
          });

      final outcome = await MediaImportService.instance.deleteLocalFileDetailed(
        fileB.path,
      );
      expect(outcome.deleted, isFalse);
      expect(outcome.alreadyAbsent, isTrue);
      expect(outcome.deletedBytes, 0);
      watchDelete = true;

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final res = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: snap.duplicateGroups.first,
        libraryStore: s.lib,
        interactionStore: s.mem,
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
        referenceGuard: s.lib.createUnifiedDuplicateReferenceGuard(
          ritualsStore: s.rituals,
          coupleSpaceStore: s.couple,
        ),
        commitLibraryRewrite: s.lib.applyDuplicatePhotoMergePlan,
      );

      expect(res.deletedPhysicalFileCount, 0);
      expect(res.reclaimedBytes, 0);
      expect(res.alreadyAbsentFileCount, 1);
      await reader.timeout(const Duration(seconds: 2));
      expect(prematureReader, isFalse);
      expect(res.protectedSkippedFileCount, 0);
      expect(res.protectionReasons[fileB.path], 'candidate_already_absent');
    });

    test('弹层提示准确区分漂移中止、实况冲突与无健康主件，绝不显示「已合并 0 组且互动全部保留」', () {
      const driftOnly = DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        abortedDriftCount: 2,
        deletionExecuted: false,
      );
      final driftMsg = buildDuplicateMergeToastMessage(driftOnly);
      expect(driftMsg, contains('变动已中止'));
      expect(driftMsg, isNot(contains('已合并 0 组')));

      const motionConflict = DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        skippedMotionConflictCount: 1,
        deletionExecuted: false,
      );
      final motionMsg = buildDuplicateMergeToastMessage(motionConflict);
      expect(motionMsg, contains('不同或暂不可读实况'));
      expect(motionMsg, isNot(contains('已合并 0 组')));

      const invalidCanonical = DuplicateMergeResult(
        mergedGroupCount: 0,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 0,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        skippedInvalidCanonicalCount: 3,
        deletionExecuted: false,
      );
      final invalidMsg = buildDuplicateMergeToastMessage(invalidCanonical);
      expect(invalidMsg, contains('未检测到健康原图主件'));
      expect(invalidMsg, isNot(contains('已合并 0 组')));
    });
  });
}
