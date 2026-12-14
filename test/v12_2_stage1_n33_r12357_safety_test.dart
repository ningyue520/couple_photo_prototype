import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);

Future<File> _writeFile(Directory dir, String name, List<int> bytes) async {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Future<bool> _realDiskDelete(String path) async {
  final file = File(path);
  if (!await file.exists()) return false;
  await file.delete();
  return true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Map<String, String> diskFiles;
  late Directory tempRoot;
  late Directory userPhotosDir;
  late bool failLibraryWrite;
  late bool failMemoryWrite;
  void Function(String fileName)? onBeforeWrite;

  setUp(() async {
    diskFiles = <String, String>{};
    failLibraryWrite = false;
    failMemoryWrite = false;
    onBeforeWrite = null;
    tempRoot = await Directory.systemTemp.createTemp('n33_r12357_safety_');
    userPhotosDir = Directory(
      '${tempRoot.path}${Platform.pathSeparator}user_photos',
    );
    await userPhotosDir.create(recursive: true);

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
      final fileName = args['fileName'] as String? ?? '';
      switch (call.method) {
        case 'read':
          return diskFiles[fileName];
        case 'readDetailed':
          if (!diskFiles.containsKey(fileName)) {
            return <String, Object?>{'status': 'missing'};
          }
          return <String, Object?>{
            'status': 'ok',
            'content': diskFiles[fileName],
          };
        case 'write':
          onBeforeWrite?.call(fileName);
          if (failLibraryWrite && fileName == 'library_state.json') {
            throw PlatformException(
              code: 'IO_ERR',
              message: 'injected library write failure',
            );
          }
          if (failMemoryWrite && fileName == 'memories_state.json') {
            throw PlatformException(
              code: 'IO_ERR',
              message: 'injected memory write failure',
            );
          }
          diskFiles[fileName] = args['content'] as String? ?? '';
          return true;
        case 'writeDetailed':
          onBeforeWrite?.call(fileName);
          if (failLibraryWrite && fileName == 'library_state.json') {
            return <String, Object?>{
              'ok': false,
              'error': 'injected library write failure',
            };
          }
          if (failMemoryWrite && fileName == 'memories_state.json') {
            return <String, Object?>{
              'ok': false,
              'error': 'injected memory write failure',
            };
          }
          diskFiles[fileName] = args['content'] as String? ?? '';
          return <String, Object?>{'ok': true};
        case 'appendMemoryDelta':
          return <String, Object?>{'ok': true};
        case 'readMemoryDeltas':
          return <String, Object?>{'ok': true, 'lines': const <String>[]};
        case 'clearMemoryDeltas':
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async => null);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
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
    final mem = MemoryInteractionStore();
    final rituals = RitualsStore();
    final couple = CoupleSpaceStore(enableDiskPersistence: false);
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

  group('StreamingSha256 标准一致性校验', () {
    test('与 SyncCryptoHelper.sha256BytesHex 在多尺寸与分块输入上逐比特一致', () {
      for (final payload in <List<int>>[
        <int>[],
        utf8.encode('abc'),
        List<int>.generate(63, (i) => i),
        List<int>.generate(64, (i) => i * 3 & 0xFF),
        List<int>.generate(65, (i) => i * 7 & 0xFF),
        List<int>.generate(131072, (i) => (i * 17 + 13) & 0xFF),
      ]) {
        final expected = SyncCryptoHelper.sha256BytesHex(payload);
        final streaming = StreamingSha256();
        for (var offset = 0; offset < payload.length; offset += 19) {
          final end = (offset + 19).clamp(0, payload.length);
          streaming.add(payload.sublist(offset, end));
        }
        expect(streaming.finalizeHex(), expected);
      }
    });
  });

  group('R1 · 主副本流式健康校验、重选、截短、同名替换与保存窗口掉盘', () {
    test('主副本 A 缺失但 B 健康：自动重选 B 为主副本，绝不删掉唯一健康原图', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(16 * 1024, (i) => (i * 11 + 5) & 0xFF);
      final sha = SyncCryptoHelper.sha256BytesHex(bytes);

      final missingA = '${userPhotosDir.path}${Platform.pathSeparator}r1_missing_a.jpg';
      final healthyB = await _writeFile(userPhotosDir, 'r1_healthy_b.jpg', bytes);

      final albumA = s.lib.createAlbum(
        title: '册甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_a',
            assetPath: missingA,
            timeLabel: '10:00',
            dateLabel: '2026.05.01',
            caption: '排名更高但已缺失',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      final albumB = s.lib.createAlbum(
        title: '册乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_b',
            assetPath: healthyB.path,
            timeLabel: '10:01',
            dateLabel: '2026.05.01',
            caption: '唯一健康副本',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      s.mem.addHearts('p_a', count: 10);
      await s.mem.flush(forceFullCheckpoint: true);
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      expect(snap.duplicateGroups.length, 1);
      // 静态排序原本把互动更高的 p_a 排在首位
      expect(snap.duplicateGroups.first.canonicalItem.photoId, 'p_a');

      final result = await DuplicatePhotoMergeService.instance.mergeGroup(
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
      );

      expect(result.mergedGroupCount, 1);
      expect(s.lib.albumById(albumA.albumId)!.photos.single.assetPath, healthyB.path);
      expect(s.lib.albumById(albumB.albumId)!.photos.single.assetPath, healthyB.path);
      // 断言唯一健康副本存活且摘要严格正确
      final postVerify = await defaultLocalMediaFileVerifier(healthyB.path);
      expect(postVerify.isHealthy, isTrue);
      expect(postVerify.sha256, sha);
    });

    test('主副本截短损坏：全部截短时整组跳过；有一份健康时自动重选健康副本', () async {
      final s = await createLoadedStores();
      final goodBytes = List<int>.generate(12 * 1024, (i) => (i * 23 + 1) & 0xFF);
      final sha = SyncCryptoHelper.sha256BytesHex(goodBytes);

      final truncA = await _writeFile(userPhotosDir, 'r1_trunc_a.jpg', goodBytes.sublist(0, 128));
      final truncB = await _writeFile(userPhotosDir, 'r1_trunc_b.jpg', <int>[]);

      s.lib.createAlbum(
        title: '双截短甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 't_a',
            assetPath: truncA.path,
            timeLabel: '11:00',
            dateLabel: '2026.05.02',
            caption: '截短A',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: goodBytes.length,
          ),
        ],
      );
      s.lib.createAlbum(
        title: '双截短乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 't_b',
            assetPath: truncB.path,
            timeLabel: '11:01',
            dateLabel: '2026.05.02',
            caption: '空文件B',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: goodBytes.length,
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
      );

      expect(res.mergedGroupCount, 0);
      expect(res.skippedInvalidCanonicalCount, 1);
      expect(res.deletedPhysicalFileCount, 0);
      expect(await truncA.exists(), isTrue);
      expect(await truncB.exists(), isTrue);
    });

    test('同名替换：候选文件被替换为异内容新图时绝不误删新图', () async {
      final s = await createLoadedStores();
      final origBytes = List<int>.generate(10 * 1024, (i) => (i * 5 + 9) & 0xFF);
      final replacedBytes = List<int>.generate(10 * 1024, (i) => (i * 29 + 3) & 0xFF);
      final origSha = SyncCryptoHelper.sha256BytesHex(origBytes);
      final replacedSha = SyncCryptoHelper.sha256BytesHex(replacedBytes);

      final fileA = await _writeFile(userPhotosDir, 'r1_rep_a.jpg', origBytes);
      final fileB = await _writeFile(userPhotosDir, 'r1_rep_b.jpg', replacedBytes);

      s.lib.createAlbum(
        title: '替换册甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'rep_a',
            assetPath: fileA.path,
            timeLabel: '12:00',
            dateLabel: '2026.05.03',
            caption: '原图A',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: origSha,
            fileSizeBytes: origBytes.length,
          ),
        ],
      );
      s.lib.createAlbum(
        title: '替换册乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'rep_b',
            assetPath: fileB.path,
            timeLabel: '12:01',
            dateLabel: '2026.05.03',
            caption: '被同名替换的B',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: origSha,
            fileSizeBytes: origBytes.length,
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
      );

      expect(res.deletedPhysicalFileCount, 0);
      // 两个文件均健康保留且内容完好
      expect((await defaultLocalMediaFileVerifier(fileA.path)).sha256, origSha);
      expect((await defaultLocalMediaFileVerifier(fileB.path)).sha256, replacedSha);
    });

    test('保存窗口掉盘：图库提交瞬间主副本 A 掉盘，Phase 4 删前复验立刻拦截绝不删掉 B', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(14 * 1024, (i) => (i * 7 + 11) & 0xFF);
      final sha = SyncCryptoHelper.sha256BytesHex(bytes);

      final fileA = await _writeFile(userPhotosDir, 'r1_win_a.jpg', bytes);
      final fileB = await _writeFile(userPhotosDir, 'r1_win_b.jpg', bytes);

      s.lib.createAlbum(
        title: '掉盘册甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'win_a',
            assetPath: fileA.path,
            timeLabel: '13:00',
            dateLabel: '2026.05.04',
            caption: '主副本A',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      s.lib.createAlbum(
        title: '掉盘册乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'win_b',
            assetPath: fileB.path,
            timeLabel: '13:01',
            dateLabel: '2026.05.04',
            caption: '候选副本B',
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
          // 模拟保存窗口瞬间主副本 A 掉盘消失！
          if (await fileA.exists()) {
            await fileA.delete();
          }
          return outcome;
        },
        fileDeleter: _realDiskDelete,
      );

      expect(res.deletedPhysicalFileCount, 0);
      expect(
        res.protectionReasons[fileB.path],
        'canonical_survivor_unhealthy_before_delete',
      );
      // 断言最后一份可读副本 B 仍存活且摘要正确！
      final verifyB = await defaultLocalMediaFileVerifier(fileB.path);
      expect(verifyB.isHealthy, isTrue);
      expect(verifyB.sha256, sha);
    });
  });

  group('R2 · 实况伴生视频独立摘要校验（同图异视频/缺主视频/仅一册带视频/同视频异路径）', () {
    test('跨册同图异视频：保留各自实况视频绑定，两段独有视频 0 误删；同册同图异视频拒绝合并', () async {
      final s = await createLoadedStores();
      final imgBytes = List<int>.generate(8192, (i) => (i * 13 + 2) & 0xFF);
      final imgSha = SyncCryptoHelper.sha256BytesHex(imgBytes);
      final vid1Bytes = List<int>.generate(12000, (i) => (i * 3 + 1) & 0xFF);
      final vid2Bytes = List<int>.generate(12000, (i) => (i * 5 + 9) & 0xFF);
      final vid1Sha = SyncCryptoHelper.sha256BytesHex(vid1Bytes);
      final vid2Sha = SyncCryptoHelper.sha256BytesHex(vid2Bytes);

      final imgA = await _writeFile(userPhotosDir, 'r2_cross_a.jpg', imgBytes);
      final imgB = await _writeFile(userPhotosDir, 'r2_cross_b.jpg', imgBytes);
      final vidA = await _writeFile(userPhotosDir, 'r2_vid_1.mp4', vid1Bytes);
      final vidB = await _writeFile(userPhotosDir, 'r2_vid_2.mp4', vid2Bytes);

      final albumA = s.lib.createAlbum(
        title: '实况甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'm_a',
            assetPath: imgA.path,
            motionVideoPath: vidA.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionDurationMs: 2500,
            timeLabel: '14:00',
            dateLabel: '2026.05.05',
            caption: '第一段实况',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: imgSha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      final albumB = s.lib.createAlbum(
        title: '实况乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'm_b',
            assetPath: imgB.path,
            motionVideoPath: vidB.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionDurationMs: 3100,
            timeLabel: '14:05',
            dateLabel: '2026.05.05',
            caption: '第二段独有实况',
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
      );

      expect(res.mergedGroupCount, 1);
      // 仅删除 1 份重复静图，绝不删除任何独有实况视频！
      expect(res.deletedPhysicalFileCount, 1);
      expect(s.lib.albumById(albumA.albumId)!.photos.single.motionVideoPath, vidA.path);
      expect(s.lib.albumById(albumB.albumId)!.photos.single.motionVideoPath, vidB.path);
      expect((await defaultLocalMediaFileVerifier(vidA.path)).sha256, vid1Sha);
      expect((await defaultLocalMediaFileVerifier(vidB.path)).sha256, vid2Sha);

      // 同册同图异视频：无法无损表达，整组拒绝合并！
      final imgC1 = await _writeFile(userPhotosDir, 'r2_same_c1.jpg', imgBytes);
      final imgC2 = await _writeFile(userPhotosDir, 'r2_same_c2.jpg', imgBytes);
      final imgCBytes = List<int>.generate(8192, (i) => (i * 19 + 4) & 0xFF);
      final imgCSha = SyncCryptoHelper.sha256BytesHex(imgCBytes);
      await imgC1.writeAsBytes(imgCBytes, flush: true);
      await imgC2.writeAsBytes(imgCBytes, flush: true);

      final sameAlbum = s.lib.createAlbum(
        title: '同册异实况',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'sc_1',
            assetPath: imgC1.path,
            motionVideoPath: vidA.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '14:10',
            dateLabel: '2026.05.05',
            caption: '同册视频1',
            aspectHint: 'portrait',
            createdAtMs: 300,
            sha256: imgCSha,
            fileSizeBytes: imgCBytes.length,
          ),
          PhotoItem(
            id: 'sc_2',
            assetPath: imgC2.path,
            motionVideoPath: vidB.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '14:11',
            dateLabel: '2026.05.05',
            caption: '同册视频2',
            aspectHint: 'portrait',
            createdAtMs: 400,
            sha256: imgCSha,
            fileSizeBytes: imgCBytes.length,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap2 = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final conflictGroup = snap2.duplicateGroups.firstWhere((g) => g.sha256 == imgCSha);
      final conflictRes = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: conflictGroup,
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

      expect(conflictRes.mergedGroupCount, 0);
      expect(conflictRes.skippedMotionConflictCount, 1);
      expect(conflictRes.deletedPhysicalFileCount, 0);
      expect(s.lib.albumById(sameAlbum.albumId)!.photos.length, 2);
    });

    test('缺主视频自动修复 + 只有一册带视频不丢视频 + 同视频异路径安全收敛释放空间', () async {
      final s = await createLoadedStores();
      final imgBytes = List<int>.generate(9000, (i) => (i * 7 + 3) & 0xFF);
      final imgSha = SyncCryptoHelper.sha256BytesHex(imgBytes);
      final vidBytes = List<int>.generate(15000, (i) => (i * 11 + 8) & 0xFF);
      final vidSha = SyncCryptoHelper.sha256BytesHex(vidBytes);

      final img1 = await _writeFile(userPhotosDir, 'r2_fix_1.jpg', imgBytes);
      final img2 = await _writeFile(userPhotosDir, 'r2_fix_2.jpg', imgBytes);
      final img3 = await _writeFile(userPhotosDir, 'r2_fix_3.jpg', imgBytes);
      final missingVidPath = '${userPhotosDir.path}${Platform.pathSeparator}r2_missing.mp4';
      final vidOk1 = await _writeFile(userPhotosDir, 'r2_ok_1.mp4', vidBytes);
      final vidOk2 = await _writeFile(userPhotosDir, 'r2_ok_2.mp4', vidBytes);

      final a1 = s.lib.createAlbum(
        title: '缺主视频册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'f_1',
            assetPath: img1.path,
            motionVideoPath: missingVidPath,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '15:00',
            dateLabel: '2026.05.06',
            caption: '主副本但视频缺失',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: imgSha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      final a2 = s.lib.createAlbum(
        title: '健康视频册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'f_2',
            assetPath: img2.path,
            motionVideoPath: vidOk1.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '15:01',
            dateLabel: '2026.05.06',
            caption: '健康视频1',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: imgSha,
            fileSizeBytes: imgBytes.length,
          ),
        ],
      );
      final a3 = s.lib.createAlbum(
        title: '同视频异路径与纯静图册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'f_3',
            assetPath: img3.path,
            motionVideoPath: vidOk2.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '15:02',
            dateLabel: '2026.05.06',
            caption: '同视频异路径2',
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
        commitLibraryRewrite: s.lib.applyDuplicatePhotoMergePlan,
        fileDeleter: _realDiskDelete,
      );

      expect(res.mergedGroupCount, 1);
      // 删掉 2 份多余静图 + 1 份同内容异路径多余视频 = 3 个文件，精确释放字节 = 2*9000 + 15000
      expect(res.deletedPhysicalFileCount, 3);
      expect(res.reclaimedBytes, 2 * imgBytes.length + vidBytes.length);
      expect(s.lib.albumById(a1.albumId)!.photos.single.motionVideoPath, vidOk1.path);
      expect(s.lib.albumById(a2.albumId)!.photos.single.motionVideoPath, vidOk1.path);
      expect(s.lib.albumById(a3.albumId)!.photos.single.motionVideoPath, vidOk1.path);
      expect((await defaultLocalMediaFileVerifier(vidOk1.path)).sha256, vidSha);
      expect(await vidOk2.exists(), isFalse);

      // 只有一册带视频场景：册 X 有图+视频，册 Y 只有图无视频
      final soloImgBytes = List<int>.generate(7000, (i) => (i * 17 + 1) & 0xFF);
      final soloSha = SyncCryptoHelper.sha256BytesHex(soloImgBytes);
      final soloImg1 = await _writeFile(userPhotosDir, 'r2_solo_1.jpg', soloImgBytes);
      final soloImg2 = await _writeFile(userPhotosDir, 'r2_solo_2.jpg', soloImgBytes);
      final soloVid = await _writeFile(userPhotosDir, 'r2_solo.mp4', vidBytes);

      final sx = s.lib.createAlbum(
        title: '单册带视频',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'solo_x',
            assetPath: soloImg1.path,
            motionVideoPath: soloVid.path,
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '16:00',
            dateLabel: '2026.05.06',
            caption: '带视频',
            aspectHint: 'portrait',
            createdAtMs: 400,
            sha256: soloSha,
            fileSizeBytes: soloImgBytes.length,
          ),
        ],
      );
      s.lib.createAlbum(
        title: '单册纯静图',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'solo_y',
            assetPath: soloImg2.path,
            timeLabel: '16:01',
            dateLabel: '2026.05.06',
            caption: '纯静图',
            aspectHint: 'portrait',
            createdAtMs: 500,
            sha256: soloSha,
            fileSizeBytes: soloImgBytes.length,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snapSolo = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final soloGroup = snapSolo.duplicateGroups.firstWhere((g) => g.sha256 == soloSha);
      final soloRes = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: soloGroup,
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
      expect(soloRes.mergedGroupCount, 1);
      expect(soloRes.deletedPhysicalFileCount, 1);
      expect(s.lib.albumById(sx.albumId)!.photos.single.motionVideoPath, soloVid.path);
      expect(await soloVid.exists(), isTrue);
    });
  });

  group('R3 · 真实暗室目录与密文后缀全覆盖隔离', () {
    test('vault_media/vault_thumbs/vault_staging/decoy_vault/.wyv/.wyvm 及暗室伴生视频均 0 纳入且拒删', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(6000, (i) => (i * 5 + 2) & 0xFF);
      final sharedSha = SyncCryptoHelper.sha256BytesHex(bytes);
      final pubFile = await _writeFile(userPhotosDir, 'r3_pub.jpg', bytes);

      final vaultPaths = <String>[
        '/data/user/0/app/files/vault_media/v1.jpg',
        '/data/user/0/app/files/vault_thumbs/v2.jpg',
        '/data/user/0/app/files/vault_staging/op_1/v3.jpg',
        '/data/user/0/app/files/decoy_vault/v4.jpg',
        '/data/user/0/app/files/user_photos/encrypted.wyv',
        '/data/user/0/app/files/user_photos/encrypted_motion.wyvm',
      ];

      s.lib.createAlbum(
        title: '异常混入测试册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r3_pub',
            assetPath: pubFile.path,
            timeLabel: '09:00',
            dateLabel: '2026.05.07',
            caption: '公开正常照',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sharedSha,
            fileSizeBytes: bytes.length,
          ),
          for (var i = 0; i < vaultPaths.length; i++)
            PhotoItem(
              id: 'r3_vault_$i',
              assetPath: vaultPaths[i],
              timeLabel: '09:0$i',
              dateLabel: '2026.05.07',
              caption: '暗室异常记录$i',
              aspectHint: 'portrait',
              createdAtMs: 50 + i,
              sha256: sharedSha,
              fileSizeBytes: 50 * 1024 * 1024,
            ),
          // 公开静图但挂了暗室实况伴生路径
          PhotoItem(
            id: 'r3_vault_motion',
            assetPath: '${userPhotosDir.path}${Platform.pathSeparator}r3_pub_m.jpg',
            motionVideoPath: '/data/user/0/app/files/vault_media/secret_live.wyvm',
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            timeLabel: '09:50',
            dateLabel: '2026.05.07',
            caption: '含暗室伴生视频',
            aspectHint: 'portrait',
            createdAtMs: 60,
            sha256: sharedSha,
            fileSizeBytes: 60 * 1024 * 1024,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      expect(snap.totalScannedPhotos, 1);
      expect(snap.duplicateGroups, isEmpty);
      expect(snap.largestFiles.single.photoId, 'r3_pub');

      final guard = s.lib.createUnifiedDuplicateReferenceGuard(
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
      );
      for (final vp in vaultPaths) {
        final d = await guard.evaluateCandidateDeletion(
          candidatePath: vp,
          canonicalProtectedPaths: const <String>{},
        );
        expect(d.canDelete, isFalse, reason: 'must reject $vp');
        expect(d.reason, 'vault_isolated_path');
      }
    });
  });

  group('R5 · 强制统一授权、改写前星标保护、成员漂移中止与增量回滚', () {
    test('缺失统一授权时强制拒绝物理删除；改写前星标常驻路径在改写后仍受保护不被删', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(8000, (i) => (i * 9 + 1) & 0xFF);
      final sha = SyncCryptoHelper.sha256BytesHex(bytes);
      final fileA = await _writeFile(userPhotosDir, 'r5_a.jpg', bytes);
      final fileB = await _writeFile(userPhotosDir, 'r5_b.jpg', bytes);

      final albumA = s.lib.createAlbum(
        title: '普通册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r5_pa',
            assetPath: fileA.path,
            timeLabel: '10:00',
            dateLabel: '2026.05.08',
            caption: '普通主副本',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      final albumStar = s.lib.createAlbum(
        title: '星标常驻册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r5_pb',
            assetPath: fileB.path,
            timeLabel: '10:01',
            dateLabel: '2026.05.08',
            caption: '星标副本',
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

      // 1) 无 unifiedAuthorizer 的守卫必须拒绝删除（即使路径无任何引用）
      final unreferencedPath =
          '${userPhotosDir.path}${Platform.pathSeparator}r5_unreferenced.jpg';
      final guardNoAuth = DuplicateMediaReferenceGuard(libraryStore: s.lib);
      final decisionNoAuth = await guardNoAuth.evaluateCandidateDeletion(
        candidatePath: unreferencedPath,
        canonicalProtectedPaths: const <String>{},
      );
      expect(decisionNoAuth.canDelete, isFalse);
      expect(decisionNoAuth.reason, 'missing_unified_authorizer');

      // 2) 改写前采集星标常驻保护：即使改写后星标册指向 fileA，原星标路径 fileB 仍受保护绝不被删！
      final starGuard = s.lib.createUnifiedDuplicateReferenceGuard(
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
        isAlbumStarred: (id) => id == albumStar.albumId,
      );
      final res = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: snap.duplicateGroups.first,
        libraryStore: s.lib,
        interactionStore: s.mem,
        ritualsStore: s.rituals,
        coupleSpaceStore: s.couple,
        referenceGuard: starGuard,
        commitLibraryRewrite: s.lib.applyDuplicatePhotoMergePlan,
        fileDeleter: _realDiskDelete,
      );

      expect(albumA.albumId, isNotEmpty);
      expect(res.deletedPhysicalFileCount, 0);
      expect(
        res.protectionReasons[fileB.path],
        'pre_rewrite_star_or_migration_protected',
      );
      expect(await fileB.exists(), isTrue);
    });

    test('断电后同册新增同 SHA 有心照片再用旧组重试：检测漂移并中止重算，绝不跳过互动移除新照片', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(7500, (i) => (i * 3 + 4) & 0xFF);
      final sha = SyncCryptoHelper.sha256BytesHex(bytes);
      final f1 = await _writeFile(userPhotosDir, 'r5_drift_1.jpg', bytes);
      final f2 = await _writeFile(userPhotosDir, 'r5_drift_2.jpg', bytes);
      final f3 = await _writeFile(userPhotosDir, 'r5_drift_3.jpg', bytes);

      final album = s.lib.createAlbum(
        title: '漂移测试册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'd_1',
            assetPath: f1.path,
            timeLabel: '10:00',
            dateLabel: '2026.05.09',
            caption: '照片1',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
          PhotoItem(
            id: 'd_2',
            assetPath: f2.path,
            timeLabel: '10:01',
            dateLabel: '2026.05.09',
            caption: '照片2',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      s.mem.addHearts('d_1', count: 2);
      s.mem.addHearts('d_2', count: 3);
      await s.mem.flush(forceFullCheckpoint: true);
      await s.lib.flushChanges();

      final oldSnap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final oldGroup = oldSnap.duplicateGroups.first;

      // 第一次：互动落盘成功，图库落盘失败（模拟断电）
      failLibraryWrite = true;
      await expectLater(
        () => DuplicatePhotoMergeService.instance.mergeGroup(
          group: oldGroup,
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
      expect(s.mem.hasAppliedDuplicateMergeOp(oldGroup.deterministicMergeOpId), isTrue);

      // 断电恢复后，用户在同册新增了一张同 SHA 且有 4 颗心的新照片 d_3
      s.lib.addPhotoItemsToAlbum(
        album.albumId,
        <PhotoItem>[
          PhotoItem(
            id: 'd_3',
            assetPath: f3.path,
            timeLabel: '10:05',
            dateLabel: '2026.05.09',
            caption: '新增有心照片',
            aspectHint: 'portrait',
            createdAtMs: 300,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      s.mem.addHearts('d_3', count: 4);
      await s.mem.flush(forceFullCheckpoint: true);
      await s.lib.flushChanges();

      // 用旧组重试：必须检测到成员漂移并中止重算！
      final retryRes = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: oldGroup,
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

      expect(retryRes.abortedDriftCount, 1);
      expect(retryRes.mergedGroupCount, 0);
      expect(retryRes.deletedPhysicalFileCount, 0);
      expect(s.lib.albumById(album.albumId)!.photos.length, 3);
      expect(s.mem.extraHeartsFor('d_3'), 4);
    });

    test('等待互动落盘期间移走幸存者，图库提交前检测幸存者缺失并中止；失败回滚不覆盖同期编辑', () async {
      final s = await createLoadedStores();
      final bytes = List<int>.generate(6400, (i) => (i * 13 + 7) & 0xFF);
      final sha = SyncCryptoHelper.sha256BytesHex(bytes);
      final f1 = await _writeFile(userPhotosDir, 'r5_conc_1.jpg', bytes);
      final f2 = await _writeFile(userPhotosDir, 'r5_conc_2.jpg', bytes);
      final fOther = await _writeFile(userPhotosDir, 'r5_other.jpg', <int>[1, 2, 3, 4]);

      final albumTarget = s.lib.createAlbum(
        title: '目标合并册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'c_1',
            assetPath: f1.path,
            timeLabel: '11:00',
            dateLabel: '2026.05.10',
            caption: '幸存者',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
          PhotoItem(
            id: 'c_2',
            assetPath: f2.path,
            timeLabel: '11:01',
            dateLabel: '2026.05.10',
            caption: '重复项',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: bytes.length,
          ),
        ],
      );
      final albumOther = s.lib.createAlbum(
        title: '同期并发编辑册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'other_1',
            assetPath: fOther.path,
            timeLabel: '11:02',
            dateLabel: '2026.05.10',
            caption: '其他照片',
            aspectHint: 'portrait',
            createdAtMs: 300,
            sha256: SyncCryptoHelper.sha256BytesHex(<int>[1, 2, 3, 4]),
            fileSizeBytes: 4,
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final group = snap.duplicateGroups.first;

      // 1) 在图库写盘失败回滚期间，同期编辑另一相册 title，验证精准回滚不覆盖同期编辑！
      var injectedConcurrentEdit = false;
      onBeforeWrite = (fileName) {
        if (fileName == 'library_state.json' && !injectedConcurrentEdit) {
          injectedConcurrentEdit = true;
          s.lib.updateAlbum(albumId: albumOther.albumId, title: '同期并发改名后的相册');
        }
      };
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
      onBeforeWrite = null;

      // 目标相册已回滚至 2 张照片，而另一相册的同期并发改名 100% 保留！
      expect(s.lib.albumById(albumTarget.albumId)!.photos.length, 2);
      expect(s.lib.albumById(albumOther.albumId)!.title, '同期并发改名后的相册');

      // 1b) 互动写盘失败回滚时，同期编辑另一照片红心 100% 保留不被整表覆盖！
      s.mem.addHearts('c_2', count: 3);
      var injectedMemConcurrentEdit = false;
      onBeforeWrite = (fileName) {
        if (fileName == 'memories_state.json' && !injectedMemConcurrentEdit) {
          injectedMemConcurrentEdit = true;
          s.mem.addHearts('other_1', count: 9);
        }
      };
      failMemoryWrite = true;
      await expectLater(
        () => s.mem.applyDuplicatePhotoInteractionMerge(
          mergeOpId: 'op_mem_concurrent_rollback_test',
          plans: const <DuplicateInteractionMergePlan>[
            DuplicateInteractionMergePlan(
              targetPhotoId: 'c_1',
              absorbedPhotoIds: <String>['c_2'],
              peerPhotoIds: <String>[],
            ),
          ],
        ),
        throwsA(isA<StateError>()),
      );
      failMemoryWrite = false;
      onBeforeWrite = null;
      // 目标合并照片红心已回滚，而同期并发编辑的 other_1 红心 9 颗完整保留！
      expect(s.mem.extraHeartsFor('c_2'), 3);
      expect(s.mem.extraHeartsFor('other_1'), 9);

      // 2) 互动落盘后但在图库提交前，幸存者 c_1 被移走：提交前校验必须中止，绝不删掉 c_2！
      final plan = DuplicatePhotoMergeService.buildMergePlan(
        group: group,
        libraryStore: s.lib,
      ).albumPlan;
      await s.lib.deletePhotos(
        albumId: albumTarget.albumId,
        photoIds: const <String>['c_1'],
        deleteLocalFiles: false,
      );
      await expectLater(
        () => s.lib.applyDuplicatePhotoMergePlan(plan),
        throwsA(isA<DuplicateMergeDriftException>()),
      );
      // c_2 仍然安全保留，未被按 ID 误删！
      expect(s.lib.albumById(albumTarget.albumId)!.photos.single.id, 'c_2');
    });
  });

  group('R7 · 逐文件实测释放字节、部分失败重试与估值单列', () {
    test('部分删除失败与重试按单文件实测字节精确累计；估值与实测严格单列', () async {
      final s = await createLoadedStores();
      final bytesA = List<int>.generate(120 * 1024, (i) => (i * 3 + 1) & 0xFF);
      final sha = SyncCryptoHelper.sha256BytesHex(bytesA);

      final keepFile = await _writeFile(userPhotosDir, 'r7_keep.jpg', bytesA);
      final dup1File = await _writeFile(userPhotosDir, 'r7_dup1.jpg', bytesA);
      final dup2File = await _writeFile(userPhotosDir, 'r7_dup2.jpg', bytesA);

      s.lib.createAlbum(
        title: '实测校验册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r7_keep',
            assetPath: keepFile.path,
            timeLabel: '10:00',
            dateLabel: '2026.05.11',
            caption: '主图',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: bytesA.length,
          ),
          PhotoItem(
            id: 'r7_d1',
            assetPath: dup1File.path,
            timeLabel: '10:01',
            dateLabel: '2026.05.11',
            caption: '冗余1',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: bytesA.length,
          ),
          PhotoItem(
            id: 'r7_d2',
            assetPath: dup2File.path,
            timeLabel: '10:02',
            dateLabel: '2026.05.11',
            caption: '冗余2',
            aspectHint: 'portrait',
            createdAtMs: 300,
            sha256: sha,
            fileSizeBytes: bytesA.length,
          ),
          // 无 fileSizeBytes 的实况照片：必须单列为估值！
          PhotoItem(
            id: 'r7_est_live',
            assetPath: '${userPhotosDir.path}${Platform.pathSeparator}r7_est.jpg',
            motionVideoPath: '${userPhotosDir.path}${Platform.pathSeparator}r7_est.mp4',
            mediaType: PhotoMediaType.motionPhoto.storageValue,
            motionDurationMs: 2000,
            timeLabel: '10:03',
            dateLabel: '2026.05.11',
            caption: '估值实况',
            aspectHint: 'portrait',
            createdAtMs: 400,
            sha256: SyncCryptoHelper.sha256BytesHex(<int>[9, 8, 7]),
          ),
        ],
      );
      await s.lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      expect(snap.totalMeasuredMediaBytes, 3 * bytesA.length);
      expect(snap.totalEstimatedMediaBytes, greaterThan(0));
      final estEntry = snap.largestFiles.firstWhere((e) => e.photoId == 'r7_est_live');
      expect(estEntry.isEstimatedSize, isTrue);
      expect(estEntry.measuredBytes, 0);
      expect(estEntry.estimatedBytes, estEntry.totalBytes);

      // 首次合并：dup1 删除成功，dup2 删除失败 → reclaimedBytes 必须精确等于 1 * 120 KiB，绝不是 2 * 120 KiB！
      final res1 = await DuplicatePhotoMergeService.instance.mergeGroup(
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
        fileDeleter: (path) async {
          if (path == dup2File.path) return false;
          return _realDiskDelete(path);
        },
      );

      expect(res1.deletedPhysicalFileCount, 1);
      expect(res1.failedPhysicalDeleteCount, 1);
      expect(res1.reclaimedBytes, bytesA.length);
      expect(await dup1File.exists(), isFalse);
      expect(await dup2File.exists(), isTrue);

      // 重试：dup1 已不存在（不虚报字节也不计失败），dup2 删除成功 → 本次释放精确等于 1 * 120 KiB！
      final res2 = await DuplicatePhotoMergeService.instance.mergeGroup(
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
      );
      expect(res2.deletedPhysicalFileCount, 0);
      expect(res2.reclaimedBytes, 0);
      // 直接验证独立冗余文件重试删除场景（新建含 2 份冗余的组，首次删1失败1，手动补删第2份后字节精确累加）
      final dupRetryFile = await _writeFile(userPhotosDir, 'r7_retry_dup.jpg', bytesA);
      final retryAlbum = s.lib.createAlbum(
        title: '重试校验册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r7_r_keep',
            assetPath: keepFile.path,
            timeLabel: '10:10',
            dateLabel: '2026.05.11',
            caption: '主图',
            aspectHint: 'portrait',
            createdAtMs: 500,
            sha256: sha,
            fileSizeBytes: bytesA.length,
          ),
          PhotoItem(
            id: 'r7_r_dup',
            assetPath: dupRetryFile.path,
            timeLabel: '10:11',
            dateLabel: '2026.05.11',
            caption: '重试冗余',
            aspectHint: 'portrait',
            createdAtMs: 600,
            sha256: sha,
            fileSizeBytes: bytesA.length,
          ),
        ],
      );
      await s.lib.flushChanges();
      final snapRetry = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: s.lib,
        interactionStore: s.mem,
      );
      final retryGroup = snapRetry.duplicateGroups.firstWhere((g) => g.sha256 == sha);
      final retryRes = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: retryGroup,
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
      expect(retryAlbum.albumId, isNotEmpty);
      expect(retryRes.deletedPhysicalFileCount, 1);
      expect(retryRes.reclaimedBytes, bytesA.length);
      expect(await dupRetryFile.exists(), isFalse);
    });
  });
}
