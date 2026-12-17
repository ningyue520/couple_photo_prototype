import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/text_highlight_span.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/settings/settings_storage_slim_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _voiceChannel = MethodChannel(
  'couple_photo_prototype/voice_note',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);

String _shaFor(int seed) {
  final hex = seed.toRadixString(16).padLeft(16, '0');
  return '$hex$hex$hex$hex';
}

/// 虚拟路径单测专用文件核验桩（构造时快照全部初始路径元数据，模拟磁盘文件在被删前内容稳定不变；
/// 真实磁盘与安全专项测试全部使用默认流式校验器）。
LocalMediaFileVerifier _buildVirtualFileVerifier(
  AlbumLibraryStore store, {
  Set<String>? deletedOnDisk,
}) {
  final snapshot = <String, ({String sha, int size, int mtime})>{};
  void capture() {
    for (final album in store.albums) {
      for (final photo in album.photos) {
        snapshot.putIfAbsent(photo.assetPath, () {
          final sha = DuplicatePhotoMergeService.normalizeSha256(photo.sha256);
          return (
            sha: sha ?? _shaFor(photo.assetPath.hashCode.abs()),
            size: photo.fileSizeBytes ?? 1024 * 1024,
            mtime: photo.createdAtMs,
          );
        });
        final mPath = photo.motionVideoPath;
        if (mPath != null && mPath.isNotEmpty) {
          snapshot.putIfAbsent(
            mPath,
            () => (
              sha: _shaFor(mPath.hashCode.abs() + 99991),
              size: 2 * 1024 * 1024,
              mtime: photo.createdAtMs,
            ),
          );
        }
      }
    }
  }

  capture();
  return (String path) async {
    capture();
    if (deletedOnDisk != null && deletedOnDisk.contains(path)) {
      return VerifiedMediaFile(
        path: path,
        exists: false,
        readable: false,
        byteLength: 0,
        failureReason: 'deleted_in_virtual_disk',
      );
    }
    final entry = snapshot[path];
    if (entry != null) {
      return VerifiedMediaFile(
        path: path,
        exists: true,
        readable: true,
        byteLength: entry.size,
        sha256: entry.sha,
        modifiedAtMs: entry.mtime,
      );
    }
    return VerifiedMediaFile(
      path: path,
      exists: true,
      readable: true,
      byteLength: 1024 * 1024,
      sha256: _shaFor(path.hashCode.abs()),
    );
  };
}

DuplicateMediaReferenceGuard _buildTestUnifiedGuard(
  AlbumLibraryStore lib, {
  RitualsStore? rituals,
  CoupleSpaceStore? couple,
}) {
  return DuplicateMediaReferenceGuard(
    libraryStore: lib,
    ritualsStore: rituals,
    coupleSpaceStore: couple,
    unifiedAuthorizer: (_) => true,
  );
}

/// 磁盘快照原子提交桩：按 [DuplicateAlbumRewritePlan] 原子改写 `albums_state.json` 并刷新 [AlbumLibraryStore]，
/// 用于在对接 GPT 线统一引用保护与 `AlbumLibraryStore` 共享文件前独立端到端验证全部合并语义与断电恢复。
DuplicateLibraryCommitCallback _buildInMemoryLibraryCommitter(
  AlbumLibraryStore store,
  Map<String, String> diskFiles, {
  bool Function(DuplicateAlbumRewritePlan plan)? shouldFailBeforeCommit,
}) {
  return (DuplicateAlbumRewritePlan plan) async {
    if (shouldFailBeforeCommit != null && shouldFailBeforeCommit(plan)) {
      return const DuplicateLibraryCommitOutcome(committed: false);
    }
    await store.flushChanges();
    final raw = diskFiles['library_state.json'];
    if (raw == null || raw.isEmpty) {
      return const DuplicateLibraryCommitOutcome(committed: false);
    }
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final rawAlbums = (decoded['albums'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    final rewriteByAlbum = <String, DuplicatePerAlbumRewrite>{
      for (final r in plan.albumRewrites) r.albumId: r,
    };

    var converged = 0;
    var removedSameAlbum = 0;

    for (var i = 0; i < rawAlbums.length; i++) {
      final albumMap = Map<String, dynamic>.of(rawAlbums[i]);
      final albumId = albumMap['albumId'] as String? ?? '';
      final rewrite = rewriteByAlbum[albumId];
      if (rewrite == null) continue;

      final removedSet = rewrite.removedPhotoIds.toSet();
      final photos = (albumMap['photos'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      final nextPhotos = <Map<String, dynamic>>[];

      for (final p in photos) {
        final pid = p['id'] as String? ?? '';
        if (removedSet.contains(pid)) {
          removedSameAlbum += 1;
          continue;
        }
        if (pid == rewrite.survivorPhotoId) {
          final updated = Map<String, dynamic>.of(p);
          final oldAsset = updated['assetPath'] as String? ?? '';
          final oldMotion = updated['motionVideoPath'] as String?;
          var touched = false;
          if (oldAsset != plan.canonicalAssetPath) {
            updated['assetPath'] = plan.canonicalAssetPath;
            touched = true;
          }
          if (plan.canonicalMotionVideoPath != null &&
              plan.canonicalMotionVideoPath!.isNotEmpty &&
              oldMotion != plan.canonicalMotionVideoPath) {
            updated['motionVideoPath'] = plan.canonicalMotionVideoPath;
            if (plan.canonicalMediaType != null) {
              updated['mediaType'] = plan.canonicalMediaType;
            }
            if (plan.canonicalMotionDurationMs != null) {
              updated['motionDurationMs'] = plan.canonicalMotionDurationMs;
            }
            if (plan.canonicalHasMotionAudio != null) {
              updated['hasMotionAudio'] = plan.canonicalHasMotionAudio;
            }
            if (plan.canonicalMotionWidth != null) {
              updated['motionWidth'] = plan.canonicalMotionWidth;
            }
            if (plan.canonicalMotionHeight != null) {
              updated['motionHeight'] = plan.canonicalMotionHeight;
            }
            if (plan.canonicalMotionRotation != null) {
              updated['motionRotation'] = plan.canonicalMotionRotation;
            }
            touched = true;
          }
          if (touched) converged += 1;
          nextPhotos.add(updated);
        } else {
          nextPhotos.add(p);
        }
      }

      final coverId = albumMap['coverPhotoId'] as String? ?? '';
      if (removedSet.contains(coverId)) {
        albumMap['coverPhotoId'] = rewrite.survivorPhotoId;
      }
      albumMap['photos'] = nextPhotos;
      rawAlbums[i] = albumMap;
    }

    decoded['albums'] = rawAlbums;
    diskFiles['library_state.json'] = jsonEncode(decoded);
    await store.reloadFromDisk();
    return DuplicateLibraryCommitOutcome(
      committed: true,
      convergedPhotoCount: converged,
      removedSameAlbumCount: removedSameAlbum,
    );
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Map<String, String> diskFiles;

  setUp(() {
    diskFiles = <String, String>{};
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
          diskFiles[fileName] = args['content'] as String? ?? '';
          return true;
        case 'writeDetailed':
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
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'deletePhotoFile') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(_voiceChannel, (call) async => true);
    messenger.setMockMethodCallHandler(_hapticsChannel, (call) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_voiceChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
  });

  group('N-33 1. 万图后台分组与 Top 50 空间排行性能及准确性', () {
    test('10,000 张照片单趟分组与最小堆 Top 50 排行与全排序 100% 一致且目标 < 25ms', () {
      const albumCount = 100;
      const photosPerAlbum = 100;
      final records = <DuplicateScanRecord>[];

      // 构造 10,000 张公开图，其中前 200 组存在跨册完全重复原图，并包含不同字节数与相等字节数 tie-break。
      for (var a = 0; a < albumCount; a++) {
        for (var p = 0; p < photosPerAlbum; p++) {
          final globalIdx = a * photosPerAlbum + p;
          final isDup = globalIdx < 400;
          final shaSeed = isDup ? (globalIdx % 200) : (10000 + globalIdx);
          final isMotion = globalIdx % 7 == 0;
          // 刻意制造多个相同体积的超大文件，检验 tie-break 确定性与全排序完全一致。
          final photoBytes = (globalIdx % 137 == 0)
              ? 28 * 1024 * 1024
              : (500 * 1024 + ((globalIdx * 7919) % (18 * 1024 * 1024)));
          final motionBytes = isMotion
              ? (1024 * 1024 + (globalIdx % 5) * 1024 * 1024)
              : 0;
          records.add(
            DuplicateScanRecord(
              albumId: 'album_${a.toString().padLeft(3, '0')}',
              albumTitle: '回忆册 $a',
              albumCategory: '旅行',
              photoId: 'photo_${globalIdx.toString().padLeft(5, '0')}',
              assetPath: '/data/user/0/app/files/user_photos/img_$globalIdx.jpg',
              motionVideoPath: isMotion
                  ? '/data/user/0/app/files/user_photos/mot_$globalIdx.mp4'
                  : null,
              caption: '瞬间 $globalIdx',
              dateLabel: '2026.05.01',
              timeLabel: '12:00',
              createdAtMs: 1700000000000 + globalIdx * 1000,
              effectiveTakenAtMs: 1700000000000 + globalIdx * 1000,
              sha256: _shaFor(shaSeed),
              photoBytes: photoBytes,
              motionBytes: motionBytes,
              isEstimatedSize: false,
              isLocalFile: true,
              isSyncedRemoteBlob: false,
              isMotion: isMotion,
              isLivePhoto: isMotion,
              hasLocalMotionVideo: isMotion,
            ),
          );
        }
      }

      // 预热 JIT 后正式测量 3 轮取中位数与单轮上限。
      DuplicatePhotoMergeService.analyzeFromRecordsSync(records);
      final durationsMs = <double>[];
      late StorageSlimAnalysisSnapshot snapshot;
      for (var run = 0; run < 3; run++) {
        snapshot = DuplicatePhotoMergeService.analyzeFromRecordsSync(records);
        durationsMs.add(snapshot.analysisDurationMs);
      }
      durationsMs.sort();
      final medianMs = durationsMs[1];

      expect(snapshot.totalScannedPhotos, 10000);
      expect(snapshot.totalScannedAlbums, 100);
      expect(snapshot.duplicateGroups.length, 200);
      expect(snapshot.largestFiles.length, 50);
      expect(snapshot.largestMotionFiles.length, 50);
      expect(snapshot.isDarkVaultExcluded, isTrue);

      // 校验 Top 50 与全量全排序 100% 逐项一致。
      final fullSorted = List<DuplicateScanRecord>.of(records)
        ..sort((a, b) {
          final byTotal = b.totalBytes.compareTo(a.totalBytes);
          if (byTotal != 0) return byTotal;
          final byPhoto = a.photoId.compareTo(b.photoId);
          if (byPhoto != 0) return byPhoto;
          final byAlbum = a.albumId.compareTo(b.albumId);
          if (byAlbum != 0) return byAlbum;
          return a.assetPath.compareTo(b.assetPath);
        });
      final expectedTop50 = fullSorted.take(50).toList(growable: false);
      for (var i = 0; i < 50; i++) {
        expect(snapshot.largestFiles[i].photoId, expectedTop50[i].photoId);
        expect(snapshot.largestFiles[i].totalBytes, expectedTop50[i].totalBytes);
      }

      // 校验相册占用严格单调非增。
      for (var i = 1; i < snapshot.albumRankings.length; i++) {
        expect(
          snapshot.albumRankings[i - 1].totalBytes,
          greaterThanOrEqualTo(snapshot.albumRankings[i].totalBytes),
        );
      }

      // 打印实测毫秒数便于门禁归档日志查看，同时做宿主机硬断言（< 25ms 目标，宿主机给 60ms 抗抖动上限，并在控制台明示中位数）。
      // ignore: avoid_print
      print(
        '[N-33-BENCH] 10,000 photos analyze median=${medianMs.toStringAsFixed(2)}ms '
        'runs=${durationsMs.map((v) => v.toStringAsFixed(2)).join(",")}',
      );
      expect(medianMs, lessThan(25.0));
    });

    test('暗室物理硬隔离：暗室同哈希照片 0 泄露且引用守卫拒绝删除任何暗室路径', () async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      final sharedSha = _shaFor(777);
      lib.createAlbum(
        title: '公开旅拍',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'pub_1',
            assetPath: '/data/user/0/app/files/user_photos/public_1.jpg',
            timeLabel: '10:00',
            dateLabel: '2026.04.01',
            caption: '公开海边照',
            aspectHint: 'portrait',
            sha256: sharedSha,
            fileSizeBytes: 6 * 1024 * 1024,
          ),
          // 防御性模拟异常混入的暗室路径条目：必须被彻底剔除，绝不与公开照组成重复组或上榜。
          PhotoItem(
            id: 'vault_leak_1',
            assetPath: '/data/user/0/app/files/vault/secret_1.wyvault',
            timeLabel: '10:01',
            dateLabel: '2026.04.01',
            caption: '暗室私密照',
            aspectHint: 'portrait',
            sha256: sharedSha,
            fileSizeBytes: 99 * 1024 * 1024,
          ),
        ],
      );

      final snapshot = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: lib,
        interactionStore: mem,
      );

      expect(snapshot.isDarkVaultExcluded, isTrue);
      expect(snapshot.totalScannedPhotos, 1);
      expect(snapshot.duplicateGroups, isEmpty);
      expect(snapshot.largestFiles.length, 1);
      expect(snapshot.largestFiles.first.photoId, 'pub_1');

      final guard = DuplicateMediaReferenceGuard(libraryStore: lib);
      final decision = await guard.evaluateCandidateDeletion(
        candidatePath: '/data/user/0/app/files/vault/secret_1.wyvault',
        canonicalProtectedPaths: const <String>{},
      );
      expect(decision.canDelete, isFalse);
      expect(decision.reason, 'vault_isolated_path');
    });
  });

  group('N-33 2. 同册/跨册无损合并、红心守恒、双册留声与百事志迁移', () {
    test('同相册两张同 SHA-256 照片合并：红心精准累加、2 条悄悄话与高亮完好、双留声零丢失、净删 1 副本', () async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      final rituals = RitualsStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(rituals.dispose);
      await lib.load();
      await mem.load();
      await rituals.load();

      final dupSha = _shaFor(202601);
      final album = lib.createAlbum(
        title: '京都枫叶',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_same_a',
            assetPath: '/data/user/0/app/files/user_photos/kyoto_a.jpg',
            timeLabel: '16:20',
            dateLabel: '2025.11.12',
            caption: '岚山红叶',
            aspectHint: 'landscape',
            createdAtMs: 1000,
            sha256: dupSha,
            fileSizeBytes: 8 * 1024 * 1024,
          ),
          PhotoItem(
            id: 'p_same_b',
            assetPath: '/data/user/0/app/files/user_photos/kyoto_b.jpg',
            timeLabel: '16:20',
            dateLabel: '2025.11.12',
            caption: '岚山红叶副本',
            aspectHint: 'landscape',
            createdAtMs: 2000,
            sha256: dupSha,
            fileSizeBytes: 8 * 1024 * 1024,
          ),
        ],
      );

      // 图 A：3 颗红心 + 1 条带高亮的悄悄话 + 留声 A
      mem.addHearts('p_same_a', count: 3);
      mem.addWhisper(
        photoId: 'p_same_a',
        author: '我',
        text: '那天的红叶像晚霞一样',
        noteId: 'n_a',
        highlights: const <TextHighlightSpan>[
          TextHighlightSpan(start: 3, end: 5, colorId: 'amber_wheat'),
        ],
      );
      mem.setVoiceNote(
        'p_same_a',
        const VoiceNoteAttachment(
          voiceFileName: 'vn_kyoto_voice_a01.m4a',
          durationMs: 12000,
          waveformBars: <double>[0.2, 0.6, 0.8],
          recordedAtMs: 1700001000000,
          authorLabel: '我',
        ),
      );

      // 图 B：2 颗红心 + 收藏 + 1 条悄悄话 + 留声 B + 绑定了一件百事志
      mem.addHearts('p_same_b', count: 2);
      mem.setFavorite('p_same_b', true);
      mem.addWhisper(
        photoId: 'p_same_b',
        author: '你',
        text: '下次秋天还要一起再来',
        noteId: 'n_b',
      );
      mem.setVoiceNote(
        'p_same_b',
        const VoiceNoteAttachment(
          voiceFileName: 'vn_kyoto_voice_b02.m4a',
          durationMs: 9000,
          waveformBars: <double>[0.3, 0.5, 0.9],
          recordedAtMs: 1700002000000,
          authorLabel: '你',
        ),
      );
      await rituals.completeBucketItem(
        itemId: 'bucket_001',
        photoId: 'p_same_b',
        albumId: album.albumId,
        photoPathSnapshot: '/data/user/0/app/files/user_photos/kyoto_b.jpg',
        note: '一起看红叶',
      );
      await mem.flush(forceFullCheckpoint: true);
      await lib.flushChanges();

      final deletedPaths = <String>[];
      final beforeSnapshot = await DuplicatePhotoMergeService.instance
          .analyzeLibrary(libraryStore: lib, interactionStore: mem);
      expect(beforeSnapshot.duplicateGroups.length, 1);

      final group = beforeSnapshot.duplicateGroups.first;
      await rituals.completeBucketItem(
        itemId: 'bucket_002',
        photoId: 'p_same_a',
        albumId: album.albumId,
        photoPathSnapshot: '/data/user/0/app/files/user_photos/kyoto_a.jpg',
      );
      final conflict = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: group,
        libraryStore: lib,
        interactionStore: mem,
        ritualsStore: rituals,
        referenceGuard: _buildTestUnifiedGuard(lib, rituals: rituals),
        fileVerifier: _buildVirtualFileVerifier(lib),
        commitLibraryRewrite: _buildInMemoryLibraryCommitter(lib, diskFiles),
      );
      expect(conflict.mergedGroupCount, 0);
      expect(conflict.protectionReasons[group.sha256], 'bucket_binding_conflict');
      expect(lib.albumById(album.albumId)!.photos, hasLength(2));
      expect(rituals.bucketList.completions['bucket_001']!.photoId, 'p_same_b');
      expect(rituals.bucketList.completions['bucket_002']!.photoId, 'p_same_a');
      await rituals.uncompleteBucketItem('bucket_002');
      final expectedKeepPath = group.canonicalItem.assetPath;
      final expectedDeletePath = expectedKeepPath.endsWith('kyoto_a.jpg')
          ? '/data/user/0/app/files/user_photos/kyoto_b.jpg'
          : '/data/user/0/app/files/user_photos/kyoto_a.jpg';

      final result = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: group,
        libraryStore: lib,
        interactionStore: mem,
        ritualsStore: rituals,
        referenceGuard: _buildTestUnifiedGuard(lib, rituals: rituals),
        fileVerifier: _buildVirtualFileVerifier(lib),
        commitLibraryRewrite: _buildInMemoryLibraryCommitter(lib, diskFiles),
        fileDeleter: (path) async {
          deletedPaths.add(path);
          return true;
        },
      );

      expect(result.mergedGroupCount, 1);
      expect(result.removedSameAlbumPhotoCount, 1);
      expect(result.deletedPhysicalFileCount, 1);
      expect(deletedPaths, <String>[expectedDeletePath]);

      final updatedAlbum = lib.albumById(album.albumId)!;
      expect(updatedAlbum.photos.length, 1);
      final survivor = updatedAlbum.photos.first;
      expect(survivor.id, group.canonicalItem.photoId);
      expect(survivor.assetPath, expectedKeepPath);

      // 核对红心守恒、收藏、2 条悄悄话、高亮与双留声全部完整保留。
      expect(mem.extraHeartsFor(survivor.id), 5);
      expect(mem.totalExtraHeartsNotifier.value, 5);
      expect(mem.isFavorite(survivor.id), isTrue);
      final whispers = mem.whispersFor(survivor);
      expect(whispers.length, 2);
      expect(
        whispers.map((w) => w.text),
        containsAll(<String>['那天的红叶像晚霞一样', '下次秋天还要一起再来']),
      );
      final highlightedNote = whispers.firstWhere(
        (w) => w.text == '那天的红叶像晚霞一样',
      );
      expect(
        mem.whisperHighlightsFor(survivor.id, highlightedNote),
        isNotEmpty,
      );
      final primaryVoice = mem.voiceNoteFor(survivor.id)?.voiceFileName;
      final archivedVoices = mem
          .archivedExchangeDiaryFor(survivor.id)
          .map((e) => e.voiceBlobHash)
          .toSet();
      expect(
        <String>{?primaryVoice, ...archivedVoices},
        containsAll(<String>[
          'vn_kyoto_voice_a01.m4a',
          'vn_kyoto_voice_b02.m4a',
        ]),
      );
      expect(
        mem.allVoiceFileNames,
        containsAll(<String>[
          'vn_kyoto_voice_a01.m4a',
          'vn_kyoto_voice_b02.m4a',
        ]),
      );

      // 百事志绑定已平滑迁至幸存照片与主副本路径。
      final bucketRec = rituals.bucketList.completions['bucket_001']!;
      expect(bucketRec.photoId, survivor.id);
      expect(bucketRec.photoPathSnapshot, expectedKeepPath);

      // 二次扫描重复组清零。
      final afterSnapshot = await DuplicatePhotoMergeService.instance
          .analyzeLibrary(libraryStore: lib, interactionStore: mem);
      expect(afterSnapshot.duplicateGroups, isEmpty);
    });

    test('跨相册重复合并：保留两册关系、收敛至同一健康原件、两册各自可听原留声与全部悄悄话、红心不重复计心', () async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      final dupSha = _shaFor(202602);
      final album1 = lib.createAlbum(
        title: '2025 日常',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_daily_1',
            assetPath: '/data/user/0/app/files/user_photos/daily_1.jpg',
            timeLabel: '18:10',
            dateLabel: '2025.10.01',
            caption: '海边日落',
            aspectHint: 'landscape',
            createdAtMs: 1000,
            sha256: dupSha,
            fileSizeBytes: 12 * 1024 * 1024,
            mediaType: 'motion_photo',
            motionVideoPath: '/data/user/0/app/files/user_photos/daily_1.mp4',
            motionDurationMs: 2400,
          ),
        ],
      );
      final album2 = lib.createAlbum(
        title: '国庆出游',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_trip_2',
            assetPath: '/data/user/0/app/files/user_photos/trip_2.jpg',
            timeLabel: '18:10',
            dateLabel: '2025.10.01',
            caption: '海边日落',
            aspectHint: 'landscape',
            createdAtMs: 2000,
            sha256: dupSha,
            fileSizeBytes: 12 * 1024 * 1024,
          ),
        ],
      );

      mem.addHearts('p_daily_1', count: 3);
      mem.addWhisper(
        photoId: 'p_daily_1',
        author: '我',
        text: '日常相册里的留言',
        noteId: 'w_daily',
      );
      mem.setVoiceNote(
        'p_daily_1',
        const VoiceNoteAttachment(
          voiceFileName: 'vn_daily_voice01.m4a',
          durationMs: 8000,
          waveformBars: <double>[0.4, 0.7],
          recordedAtMs: 1700010000000,
        ),
      );

      mem.addHearts('p_trip_2', count: 1);
      mem.addWhisper(
        photoId: 'p_trip_2',
        author: '你',
        text: '国庆相册里的留言',
        noteId: 'w_trip',
      );
      mem.setVoiceNote(
        'p_trip_2',
        const VoiceNoteAttachment(
          voiceFileName: 'vn_trip_voice02.m4a',
          durationMs: 11000,
          waveformBars: <double>[0.2, 0.9],
          recordedAtMs: 1700020000000,
        ),
      );

      await mem.flush(forceFullCheckpoint: true);
      await lib.flushChanges();

      final deletedPaths = <String>[];
      final before = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: lib,
        interactionStore: mem,
      );
      expect(before.duplicateGroups.length, 1);

      final result = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: before.duplicateGroups.first,
        libraryStore: lib,
        interactionStore: mem,
        referenceGuard: _buildTestUnifiedGuard(lib),
        fileVerifier: _buildVirtualFileVerifier(lib),
        commitLibraryRewrite: _buildInMemoryLibraryCommitter(lib, diskFiles),
        fileDeleter: (path) async {
          deletedPaths.add(path);
          return true;
        },
      );

      expect(result.deletedPhysicalFileCount, 1);
      expect(deletedPaths, <String>[
        '/data/user/0/app/files/user_photos/trip_2.jpg',
      ]);

      // 两本相册均保留照片关系，且物理原图与实况伴生视频全部收敛指向健康主副本。
      final p1 = lib.albumById(album1.albumId)!.photos.single;
      final p2 = lib.albumById(album2.albumId)!.photos.single;
      expect(p1.assetPath, '/data/user/0/app/files/user_photos/daily_1.jpg');
      expect(p2.assetPath, '/data/user/0/app/files/user_photos/daily_1.jpg');
      expect(
        p2.motionVideoPath,
        '/data/user/0/app/files/user_photos/daily_1.mp4',
      );

      // 两册各自保留原主留声，且互相归档另一册留声，两册都能看到全部 2 条悄悄话。
      expect(mem.voiceNoteFor(p1.id)?.voiceFileName, 'vn_daily_voice01.m4a');
      expect(mem.voiceNoteFor(p2.id)?.voiceFileName, 'vn_trip_voice02.m4a');
      expect(
        mem.archivedExchangeDiaryFor(p1.id).map((e) => e.voiceBlobHash),
        contains('vn_trip_voice02.m4a'),
      );
      expect(
        mem.archivedExchangeDiaryFor(p2.id).map((e) => e.voiceBlobHash),
        contains('vn_daily_voice01.m4a'),
      );
      expect(mem.whispersFor(p1).length, 2);
      expect(mem.whispersFor(p2).length, 2);

      // 全库总红心严格守恒（3 + 1 = 4），0 丢失、0 重复翻倍。
      expect(mem.extraHeartsFor(p1.id), 3);
      expect(mem.extraHeartsFor(p2.id), 1);
      expect(mem.totalExtraHeartsNotifier.value, 4);

      // 删掉册 1 的照片后，因册 2 仍在引用 daily_1.jpg，引用守卫必须拦截底层原图删除！
      await lib.deletePhotos(
        albumId: album1.albumId,
        photoIds: <String>[p1.id],
        deleteLocalFiles: false,
      );
      final guard = DuplicateMediaReferenceGuard(libraryStore: lib);
      final guardDecision = await guard.evaluateCandidateDeletion(
        candidatePath: '/data/user/0/app/files/user_photos/daily_1.jpg',
        canonicalProtectedPaths: const <String>{},
      );
      expect(guardDecision.canDelete, isFalse);
      expect(guardDecision.reason, 'library_or_trash_referenced');
    });
  });

  group('N-33 3. 百组合并、断电重试幂等性与全方位引用保护', () {
    test('百组合并在第 41 组互动落盘后断电重启重试：0 丢失、0 重复计心、0 误删幸存原件', () async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      const groupCount = 100;
      final albumAPhotos = <PhotoItem>[];
      final albumBPhotos = <PhotoItem>[];
      var expectedTotalHearts = 0;
      final expectedVoices = <String>{};
      final canonicalPaths = <String>{};

      for (var i = 0; i < groupCount; i++) {
        final sha = _shaFor(5000 + i);
        final pathKeep = '/data/user/0/app/files/user_photos/g${i}_keep.jpg';
        final pathDupSame = '/data/user/0/app/files/user_photos/g${i}_same.jpg';
        final pathDupCross =
            '/data/user/0/app/files/user_photos/g${i}_cross.jpg';
        canonicalPaths.add(pathKeep);

        final pKeepId = 'g${i}_p1';
        final pSameId = 'g${i}_p2';
        final pCrossId = 'g${i}_p3';

        albumAPhotos.add(
          PhotoItem(
            id: pKeepId,
            assetPath: pathKeep,
            timeLabel: '12:00',
            dateLabel: '2026.01.01',
            caption: '组 $i',
            aspectHint: 'portrait',
            createdAtMs: 1000 + i,
            sha256: sha,
            fileSizeBytes: 4 * 1024 * 1024,
          ),
        );
        albumAPhotos.add(
          PhotoItem(
            id: pSameId,
            assetPath: pathDupSame,
            timeLabel: '12:00',
            dateLabel: '2026.01.01',
            caption: '组 $i 同册副本',
            aspectHint: 'portrait',
            createdAtMs: 5000 + i,
            sha256: sha,
            fileSizeBytes: 4 * 1024 * 1024,
          ),
        );
        albumBPhotos.add(
          PhotoItem(
            id: pCrossId,
            assetPath: pathDupCross,
            timeLabel: '12:00',
            dateLabel: '2026.01.01',
            caption: '组 $i 跨册副本',
            aspectHint: 'portrait',
            createdAtMs: 9000 + i,
            sha256: sha,
            fileSizeBytes: 4 * 1024 * 1024,
          ),
        );

        final h1 = (i % 3) + 1;
        final h2 = (i % 2) + 1;
        final h3 = i % 4;
        mem.addHearts(pKeepId, count: h1);
        mem.addHearts(pSameId, count: h2);
        if (h3 > 0) mem.addHearts(pCrossId, count: h3);
        expectedTotalHearts += h1 + h2 + h3;

        mem.addWhisper(
          photoId: pSameId,
          author: '我',
          text: '同册悄悄话 $i',
          noteId: 'ws_$i',
        );
        mem.addWhisper(
          photoId: pCrossId,
          author: '你',
          text: '跨册悄悄话 $i',
          noteId: 'wc_$i',
        );

        if (i % 5 == 0) {
          final vName = 'vn_batch_voice_${i.toString().padLeft(4, '0')}.m4a';
          expectedVoices.add(vName);
          mem.setVoiceNote(
            pSameId,
            VoiceNoteAttachment(
              voiceFileName: vName,
              durationMs: 6000,
              waveformBars: const <double>[0.5, 0.7],
              recordedAtMs: 1700000000000 + i * 1000,
            ),
          );
        }
      }

      final albumA = lib.createAlbum(title: '合册甲', initialPhotos: albumAPhotos);
      final albumB = lib.createAlbum(title: '合册乙', initialPhotos: albumBPhotos);
      await mem.flush(forceFullCheckpoint: true);
      await lib.flushChanges();

      final initialSnapshot = await DuplicatePhotoMergeService.instance
          .analyzeLibrary(libraryStore: lib, interactionStore: mem);
      expect(initialSnapshot.duplicateGroups.length, groupCount);
      final expectedSurvivors = initialSnapshot.duplicateGroups
          .map((g) => g.canonicalItem.assetPath)
          .toSet();
      expect(expectedSurvivors.length, groupCount);

      final deletedOnDisk = <String>{};
      var committedCountBeforeCrash = 0;

      // 第一次执行：模拟第 41 组在 Phase 1 互动落盘后、Phase 3 图库提交前突发断电！
      Object? crashError;
      try {
        await DuplicatePhotoMergeService.instance.mergeGroups(
          groups: initialSnapshot.duplicateGroups,
          libraryStore: lib,
          interactionStore: mem,
          referenceGuard: _buildTestUnifiedGuard(lib),
          fileVerifier: _buildVirtualFileVerifier(
            lib,
            deletedOnDisk: deletedOnDisk,
          ),
          commitLibraryRewrite: _buildInMemoryLibraryCommitter(
            lib,
            diskFiles,
            shouldFailBeforeCommit: (plan) {
              if (committedCountBeforeCrash == 40) {
                return true;
              }
              committedCountBeforeCrash += 1;
              return false;
            },
          ),
          fileDeleter: (path) async {
            deletedOnDisk.add(path);
            return true;
          },
          yieldEvery: 10,
        );
      } catch (e) {
        crashError = e;
      }
      expect(crashError, isA<StateError>());
      // 断电瞬间总红心必须依然严格守恒！
      expect(mem.totalExtraHeartsNotifier.value, expectedTotalHearts);

      // 模拟进程强杀重启：从磁盘 JSON 重新加载 lib 与 mem！
      final libRestarted = AlbumLibraryStore();
      final memRestarted = MemoryInteractionStore();
      addTearDown(libRestarted.dispose);
      addTearDown(memRestarted.dispose);
      await libRestarted.load();
      await memRestarted.load();

      // 重启后总红心仍严格守恒，且第 41 组的 mergeOpId 已记录在磁盘 JSON 中。
      expect(memRestarted.totalExtraHeartsNotifier.value, expectedTotalHearts);
      final rawMemoriesJson = jsonDecode(diskFiles['memories_state.json']!)
          as Map<String, dynamic>;
      expect(
        (rawMemoriesJson['appliedDuplicateMergeOpIds'] as List).length,
        41,
      );

      // 续跑重启后的全部剩余重复组 + 刻意把最初 100 组再重放一遍验证 100% 幂等！
      final resumeSnapshot = await DuplicatePhotoMergeService.instance
          .analyzeLibrary(
            libraryStore: libRestarted,
            interactionStore: memRestarted,
          );
      expect(resumeSnapshot.duplicateGroups.length, 60);

      final resumeResult = await DuplicatePhotoMergeService.instance
          .mergeGroups(
            groups: resumeSnapshot.duplicateGroups,
            libraryStore: libRestarted,
            interactionStore: memRestarted,
            referenceGuard: _buildTestUnifiedGuard(libRestarted),
            fileVerifier: _buildVirtualFileVerifier(
              libRestarted,
              deletedOnDisk: deletedOnDisk,
            ),
            commitLibraryRewrite: _buildInMemoryLibraryCommitter(libRestarted, diskFiles),
            fileDeleter: (path) async {
              deletedOnDisk.add(path);
              return true;
            },
            yieldEvery: 10,
          );
      expect(resumeResult.mergedGroupCount, 60);

      // 刻意用旧快照再重放前 10 组，确认绝不重复计心！
      await DuplicatePhotoMergeService.instance.mergeGroups(
        groups: initialSnapshot.duplicateGroups.take(10).toList(),
        libraryStore: libRestarted,
        interactionStore: memRestarted,
        referenceGuard: _buildTestUnifiedGuard(libRestarted),
        fileVerifier: _buildVirtualFileVerifier(
          libRestarted,
          deletedOnDisk: deletedOnDisk,
        ),
        commitLibraryRewrite: _buildInMemoryLibraryCommitter(libRestarted, diskFiles),
        fileDeleter: (path) async {
          deletedOnDisk.add(path);
          return true;
        },
      );

      // 终态全量不变量核验：
      expect(memRestarted.totalExtraHeartsNotifier.value, expectedTotalHearts);
      expect(libRestarted.albumById(albumA.albumId)!.photos.length, groupCount);
      expect(libRestarted.albumById(albumB.albumId)!.photos.length, groupCount);
      for (final vName in expectedVoices) {
        expect(memRestarted.allVoiceFileNames, contains(vName));
      }
      // 任何幸存主原件误删必须为 0，且重启后两册现存全部 200 条记录的物理路径均存活！
      for (final keep in expectedSurvivors) {
        expect(deletedOnDisk.contains(keep), isFalse);
      }
      for (final photo in libRestarted.albumById(albumA.albumId)!.photos) {
        expect(deletedOnDisk.contains(photo.assetPath), isFalse);
        expect(memRestarted.whispersFor(photo).length, 2);
      }
      for (final photo in libRestarted.albumById(albumB.albumId)!.photos) {
        expect(deletedOnDisk.contains(photo.assetPath), isFalse);
        expect(memRestarted.whispersFor(photo).length, 2);
      }
      // 全部 200 个多余副本均被安全清理。
      expect(deletedOnDisk.length, groupCount * 2);
    });

    test('全方位引用保护：时光胶囊、百事志、星标/换机保护、外部统一守卫与延迟删盘开关误删全为 0', () async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      final rituals = RitualsStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(rituals.dispose);
      await lib.load();
      await mem.load();
      await rituals.load();

      const keepPath = '/data/user/0/app/files/user_photos/keep_orig.jpg';
      const capsulePath = '/data/user/0/app/files/user_photos/capsule_dup.jpg';
      const starPath = '/data/user/0/app/files/user_photos/star_dup.jpg';
      const unifiedBlockedPath =
          '/data/user/0/app/files/user_photos/unified_dup.jpg';

      final sha = _shaFor(9991);
      lib.createAlbum(
        title: '保护测试册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_keep',
            assetPath: keepPath,
            timeLabel: '09:00',
            dateLabel: '2026.06.01',
            caption: '唯一原件',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: 5 * 1024 * 1024,
          ),
          PhotoItem(
            id: 'p_cap',
            assetPath: capsulePath,
            timeLabel: '09:01',
            dateLabel: '2026.06.01',
            caption: '胶囊副本',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: 5 * 1024 * 1024,
          ),
          PhotoItem(
            id: 'p_star',
            assetPath: starPath,
            timeLabel: '09:02',
            dateLabel: '2026.06.01',
            caption: '星标/换机保护副本',
            aspectHint: 'portrait',
            createdAtMs: 300,
            sha256: sha,
            fileSizeBytes: 5 * 1024 * 1024,
          ),
          PhotoItem(
            id: 'p_uni',
            assetPath: unifiedBlockedPath,
            timeLabel: '09:03',
            dateLabel: '2026.06.01',
            caption: '统一保护拦截副本',
            aspectHint: 'portrait',
            createdAtMs: 400,
            sha256: sha,
            fileSizeBytes: 5 * 1024 * 1024,
          ),
        ],
      );

      // 时光胶囊引用了 capsulePath
      await rituals.addTimeCapsule(
        title: '给明年的信',
        body: '记得这张照片',
        unlockAt: DateTime.now().add(const Duration(days: 30)),
        attachedPhotoPaths: const <String>[capsulePath],
      );
      await lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: lib,
        interactionStore: mem,
      );
      expect(snap.duplicateGroups.length, 1);

      final actuallyDeleted = <String>[];
      final guard = DuplicateMediaReferenceGuard(
        libraryStore: lib,
        ritualsStore: rituals,
        isMigrationOrStarProtected: (p) => p == starPath,
        unifiedAuthorizer: (p) => p != unifiedBlockedPath,
      );

      final result = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: snap.duplicateGroups.first,
        libraryStore: lib,
        interactionStore: mem,
        ritualsStore: rituals,
        referenceGuard: guard,
        fileVerifier: _buildVirtualFileVerifier(lib),
        commitLibraryRewrite: _buildInMemoryLibraryCommitter(lib, diskFiles),
        fileDeleter: (path) async {
          actuallyDeleted.add(path);
          return true;
        },
      );

      expect(actuallyDeleted, isEmpty);
      expect(result.deletedPhysicalFileCount, 0);
      expect(result.protectedSkippedFileCount, 3);
      expect(result.protectionReasons[capsulePath], 'cross_module_referenced');
      expect(
        result.protectionReasons[starPath],
        'pre_rewrite_star_or_migration_protected',
      );
      expect(
        result.protectionReasons[unifiedBlockedPath],
        'unified_guard_denied',
      );
    });
  });

  group('N-33 4. 空间瘦身管家弹层 UI 与 320dp @1.5x 零溢出交互测试', () {
    testWidgets('空间瘦身弹层在 320x568 @1.5x 下三标签切换、确认合并与零溢出均通过', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      final tempDir = Directory.systemTemp.createTempSync('n33_ui_slim_');
      addTearDown(() {
        try {
          tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final userPhotosDir = Directory('${tempDir.path}/user_photos')
        ..createSync(recursive: true);
      final uiBytes = List<int>.generate(4096, (i) => (i * 31 + 7) & 0xFF);
      final uiFile1 = File('${userPhotosDir.path}/ui_1.jpg')
        ..writeAsBytesSync(uiBytes);
      final uiFile2 = File('${userPhotosDir.path}/ui_2.jpg')
        ..writeAsBytesSync(uiBytes);
      final dupSha = SyncCryptoHelper.sha256BytesHex(uiBytes);
      lib.createAlbum(
        title: '夏日海边',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'ui_p1',
            assetPath: uiFile1.path,
            timeLabel: '17:00',
            dateLabel: '2026.07.01',
            caption: '橘子海日落',
            aspectHint: 'landscape',
            createdAtMs: 1000,
            sha256: dupSha,
            fileSizeBytes: uiBytes.length,
          ),
        ],
      );
      lib.createAlbum(
        title: '精选收藏',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'ui_p2',
            assetPath: uiFile2.path,
            timeLabel: '17:00',
            dateLabel: '2026.07.01',
            caption: '橘子海日落副本',
            aspectHint: 'landscape',
            createdAtMs: 2000,
            sha256: dupSha,
            fileSizeBytes: uiBytes.length,
          ),
        ],
      );
      mem.addHearts('ui_p1', count: 2);
      await mem.flush(forceFullCheckpoint: true);
      await lib.flushChanges();

      final deletedFiles = <String>[];
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: Scaffold(
            body: SettingsStorageSlimSheet(
              theme: theme,
              libraryStore: lib,
              interactionStore: mem,
              referenceGuard: _buildTestUnifiedGuard(lib),
              commitLibraryRewrite: _buildInMemoryLibraryCommitter(lib, diskFiles),
              fileDeleter: (path) async {
                deletedFiles.add(path);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('storage_slim_summary_card')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const Key('storage_slim_dup_group_0')),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('storage_slim_dup_group_0')), findsOneWidget);
      // 确认全列表采用定高 SliverFixedExtentList 且 0 shrinkWrap
      expect(find.byType(SliverFixedExtentList), findsOneWidget);

      // 切换「相册占用」与「最大 50 文件」标签，校验零溢出。
      await tester.ensureVisible(
        find.byKey(const Key('storage_slim_tab_albums')),
      );
      await tester.tap(find.byKey(const Key('storage_slim_tab_albums')));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.scrollUntilVisible(
        find.byKey(const Key('storage_slim_album_rank_1')),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('storage_slim_album_rank_1')), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const Key('storage_slim_tab_largest')),
      );
      await tester.tap(find.byKey(const Key('storage_slim_tab_largest')));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.scrollUntilVisible(
        find.byKey(const Key('storage_slim_large_file_1')),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('storage_slim_large_file_1')), findsOneWidget);

      // 切回重复原图并触发一键合并确认弹窗
      await tester.ensureVisible(
        find.byKey(const Key('storage_slim_tab_duplicates')),
      );
      await tester.tap(find.byKey(const Key('storage_slim_tab_duplicates')));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.ensureVisible(
        find.byKey(const Key('storage_slim_merge_all_btn')),
      );
      await tester.tap(find.byKey(const Key('storage_slim_merge_all_btn')));
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        find.byKey(const Key('storage_slim_merge_confirm_dialog')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('storage_slim_merge_confirm_btn')));
      await tester.pump(const Duration(milliseconds: 250));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 25));
        if (deletedFiles.isNotEmpty) break;
      }
      await tester.pump(const Duration(milliseconds: 100));

      expect(deletedFiles, <String>[uiFile2.path]);
      expect(
        find.byKey(const Key('storage_slim_duplicates_empty')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    test('后台 Isolate.run 真跨线程万图分析与 enablePhysicalDeletion=false 延迟删盘保护', () async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      // 构造 2,000 张公开图走真实 Isolate.run 路径（验证纯值记录跨线程传输零异常）。
      final dupSha = _shaFor(424242);
      final photosA = <PhotoItem>[
        PhotoItem(
          id: 'iso_keep',
          assetPath: '/data/user/0/app/files/user_photos/iso_keep.jpg',
          timeLabel: '12:00',
          dateLabel: '2026.08.01',
          caption: '跨线程测试主图',
          aspectHint: 'landscape',
          createdAtMs: 1000,
          sha256: dupSha,
          fileSizeBytes: 9 * 1024 * 1024,
        ),
        for (var i = 0; i < 999; i++)
          PhotoItem(
            id: 'iso_a_$i',
            assetPath: '/data/user/0/app/files/user_photos/iso_a_$i.jpg',
            timeLabel: '12:01',
            dateLabel: '2026.08.01',
            caption: '普通照 A$i',
            aspectHint: 'portrait',
            createdAtMs: 2000 + i,
            sha256: _shaFor(60000 + i),
            fileSizeBytes: 2 * 1024 * 1024 + i * 1024,
          ),
      ];
      final photosB = <PhotoItem>[
        PhotoItem(
          id: 'iso_dup',
          assetPath: '/data/user/0/app/files/user_photos/iso_dup.jpg',
          timeLabel: '12:00',
          dateLabel: '2026.08.01',
          caption: '跨线程测试副本',
          aspectHint: 'landscape',
          createdAtMs: 2000,
          sha256: dupSha,
          fileSizeBytes: 9 * 1024 * 1024,
        ),
        for (var i = 0; i < 999; i++)
          PhotoItem(
            id: 'iso_b_$i',
            assetPath: '/data/user/0/app/files/user_photos/iso_b_$i.jpg',
            timeLabel: '12:02',
            dateLabel: '2026.08.02',
            caption: '普通照 B$i',
            aspectHint: 'portrait',
            createdAtMs: 3000 + i,
            sha256: _shaFor(70000 + i),
            fileSizeBytes: 3 * 1024 * 1024 + i * 1024,
          ),
      ];
      lib.createAlbum(title: '跨线程册 A', initialPhotos: photosA);
      lib.createAlbum(title: '跨线程册 B', initialPhotos: photosB);
      await lib.flushChanges();

      final snap = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: lib,
        interactionStore: mem,
        forceIsolate: true,
      );
      expect(snap.totalScannedPhotos, 2000);
      expect(snap.duplicateGroups.length, 1);
      expect(snap.largestFiles.length, 50);

      // 验证 enablePhysicalDeletion: false 时绝不调用物理删除回调。
      var deleteCalls = 0;
      final deferredRes = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: snap.duplicateGroups.first,
        libraryStore: lib,
        interactionStore: mem,
        fileVerifier: _buildVirtualFileVerifier(lib),
        commitLibraryRewrite: _buildInMemoryLibraryCommitter(lib, diskFiles),
        enablePhysicalDeletion: false,
        fileDeleter: (path) async {
          deleteCalls += 1;
          return true;
        },
      );
      expect(deleteCalls, 0);
      expect(deferredRes.deletionExecuted, isFalse);
      expect(deferredRes.deletedPhysicalFileCount, 0);
      expect(deferredRes.protectedSkippedFileCount, 1);
      expect(
        deferredRes.protectionReasons.values.single,
        'physical_deletion_deferred_pending_guard',
      );
    });

    testWidgets('实况聚焦模式（motionOnly）与 320x420 @2.0x 矮窗大字号零溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 420);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      final stillSha = _shaFor(31001);
      final motionSha = _shaFor(31002);
      lib.createAlbum(
        title: '实况合集',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'still_1',
            assetPath: '/data/user/0/app/files/user_photos/still_1.jpg',
            timeLabel: '10:00',
            dateLabel: '2026.07.10',
            caption: '纯静图重复',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: stillSha,
            fileSizeBytes: 5 * 1024 * 1024,
          ),
          PhotoItem(
            id: 'still_2',
            assetPath: '/data/user/0/app/files/user_photos/still_2.jpg',
            timeLabel: '10:00',
            dateLabel: '2026.07.10',
            caption: '纯静图重复副本',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: stillSha,
            fileSizeBytes: 5 * 1024 * 1024,
          ),
          PhotoItem(
            id: 'mot_1',
            assetPath: '/data/user/0/app/files/user_photos/mot_1.jpg',
            motionVideoPath: '/data/user/0/app/files/user_photos/mot_1.mp4',
            mediaType: 'motion_photo',
            motionDurationMs: 2600,
            timeLabel: '19:00',
            dateLabel: '2026.07.11',
            caption: '烟花实况',
            aspectHint: 'landscape',
            createdAtMs: 300,
            sha256: motionSha,
            fileSizeBytes: 6 * 1024 * 1024,
          ),
          PhotoItem(
            id: 'mot_2',
            assetPath: '/data/user/0/app/files/user_photos/mot_2.jpg',
            motionVideoPath: '/data/user/0/app/files/user_photos/mot_2.mp4',
            mediaType: 'motion_photo',
            motionDurationMs: 2600,
            timeLabel: '19:00',
            dateLabel: '2026.07.11',
            caption: '烟花实况副本',
            aspectHint: 'landscape',
            createdAtMs: 400,
            sha256: motionSha,
            fileSizeBytes: 6 * 1024 * 1024,
          ),
        ],
      );
      await lib.flushChanges();

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      final sw = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
          home: Scaffold(
            body: SettingsStorageSlimSheet(
              theme: theme,
              libraryStore: lib,
              interactionStore: mem,
              initialFocusMode: StorageSlimFocusMode.motionOnly,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      sw.stop();

      // ignore: avoid_print
      print('[N-33-UI] motionOnly first-screen render=${sw.elapsedMilliseconds}ms');

      // 实况聚焦模式下只显示 1 组含实况的重复（过滤纯静图组）。
      expect(find.text('仅实况'), findsOneWidget);
      expect(find.text('重复原图 (1)'), findsOneWidget);

      // 切换至「原图与实况」后显示全部 2 组重复。
      await tester.tap(find.byKey(const Key('storage_slim_focus_toggle')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('原图与实况'), findsOneWidget);
      expect(find.text('重复原图 (2)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('N-33 5. 端到端接线验证：AlbumLibraryStore 原子落盘 + MediaReferenceGuard 统一保护 + 设置原位展开', () {
    test('真实 AlbumLibraryStore.applyDuplicatePhotoMergePlan + MediaReferenceGuard 读锁拦截与写盘失败回滚', () async {
      var failLibraryWrite = false;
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
            if (failLibraryWrite && fileName == 'library_state.json') {
              return false;
            }
            diskFiles[fileName] = args['content'] as String? ?? '';
            return true;
          case 'writeDetailed':
            if (failLibraryWrite && fileName == 'library_state.json') {
              return <String, Object?>{'ok': false, 'errorCode': 'disk_full'};
            }
            diskFiles[fileName] = args['content'] as String? ?? '';
            return <String, Object?>{'ok': true};
          case 'appendMemoryDelta':
          case 'clearMemoryDeltas':
            return <String, Object?>{'ok': true};
          case 'readMemoryDeltas':
            return <String, Object?>{'ok': true, 'lines': const <String>[]};
          default:
            return null;
        }
      });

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

      const keepPath = '/data/user/0/app/files/user_photos/real_keep.jpg';
      const dupSamePath = '/data/user/0/app/files/user_photos/real_dup_same.jpg';
      const dupCrossPath = '/data/user/0/app/files/user_photos/real_dup_cross.jpg';
      final sha = _shaFor(515151);

      final albumA = lib.createAlbum(
        title: '主册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r_keep',
            assetPath: keepPath,
            timeLabel: '10:00',
            dateLabel: '2026.09.01',
            caption: '主原件',
            aspectHint: 'portrait',
            createdAtMs: 100,
            sha256: sha,
            fileSizeBytes: 7 * 1024 * 1024,
          ),
          PhotoItem(
            id: 'r_same_cover',
            assetPath: dupSamePath,
            timeLabel: '10:01',
            dateLabel: '2026.09.01',
            caption: '同册副本',
            aspectHint: 'portrait',
            createdAtMs: 200,
            sha256: sha,
            fileSizeBytes: 7 * 1024 * 1024,
          ),
        ],
      );
      lib.setAlbumCover(albumId: albumA.albumId, photoId: 'r_same_cover');
      final albumB = lib.createAlbum(
        title: '副册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'r_cross',
            assetPath: dupCrossPath,
            timeLabel: '10:02',
            dateLabel: '2026.09.01',
            caption: '跨册副本',
            aspectHint: 'portrait',
            createdAtMs: 300,
            sha256: sha,
            fileSizeBytes: 7 * 1024 * 1024,
          ),
        ],
      );
      mem.addHearts('r_keep', count: 5);
      mem.addHearts('r_same_cover', count: 2);
      await mem.flush(forceFullCheckpoint: true);
      await lib.flushChanges();

      final snap1 = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: lib,
        interactionStore: mem,
      );
      expect(snap1.duplicateGroups.length, 1);

      // 1) 写盘失败时必须完整回滚内存相册且绝不删除物理文件。
      final deletedOnFail = <String>[];
      failLibraryWrite = true;
      await expectLater(
        () => DuplicatePhotoMergeService.instance.mergeGroup(
          group: snap1.duplicateGroups.first,
          libraryStore: lib,
          interactionStore: mem,
          ritualsStore: rituals,
          coupleSpaceStore: couple,
          fileVerifier: _buildVirtualFileVerifier(lib),
          commitLibraryRewrite: lib.applyDuplicatePhotoMergePlan,
          referenceGuard: lib.createUnifiedDuplicateReferenceGuard(
            ritualsStore: rituals,
            coupleSpaceStore: couple,
          ),
          fileDeleter: (p) async {
            deletedOnFail.add(p);
            return true;
          },
        ),
        throwsA(isA<StateError>()),
      );
      failLibraryWrite = false;
      expect(deletedOnFail, isEmpty);
      expect(lib.albumById(albumA.albumId)!.photos.length, 2);
      expect(lib.albumById(albumA.albumId)!.coverPhotoId, 'r_same_cover');
      expect(mem.totalExtraHeartsNotifier.value, 7);

      // 2) 当外部持有 MediaReferenceGuard.acquire() 读锁时，相册改写落盘可完成，但 Phase 4 物理删盘被统一守卫严格拦截。
      final deletedWhileLocked = <String>[];
      final releaseExternalReader = MediaReferenceGuard.acquire();
      DuplicateMergeResult lockedResult;
      try {
        lockedResult = await DuplicatePhotoMergeService.instance.mergeGroup(
          group: snap1.duplicateGroups.first,
          libraryStore: lib,
          interactionStore: mem,
          ritualsStore: rituals,
          coupleSpaceStore: couple,
          fileVerifier: _buildVirtualFileVerifier(lib),
          commitLibraryRewrite: lib.applyDuplicatePhotoMergePlan,
          referenceGuard: lib.createUnifiedDuplicateReferenceGuard(
            ritualsStore: rituals,
            coupleSpaceStore: couple,
          ),
          fileDeleter: (p) async {
            deletedWhileLocked.add(p);
            return true;
          },
        );
      } finally {
        releaseExternalReader();
      }

      expect(deletedWhileLocked, isEmpty);
      expect(lockedResult.deletedPhysicalFileCount, 0);
      expect(lockedResult.protectedSkippedFileCount, 2);
      expect(
        lockedResult.protectionReasons[dupSamePath],
        'active_reader_protected',
      );
      expect(
        lockedResult.protectionReasons[dupCrossPath],
        'active_reader_protected',
      );

      // 相册封面已平滑切至幸存者 r_keep，两册物理路径均已收敛，且总红心守恒（0 重复计心）。
      expect(lib.albumById(albumA.albumId)!.photos.single.id, 'r_keep');
      expect(lib.albumById(albumA.albumId)!.coverPhotoId, 'r_keep');
      expect(lib.albumById(albumB.albumId)!.photos.single.assetPath, keepPath);
      expect(mem.extraHeartsFor('r_keep'), 7);
      expect(mem.totalExtraHeartsNotifier.value, 7);

      // Releasing the reader does not revoke the lease for denied copies.
      expect(MediaReferenceGuard.activeReaders.value, 0);
      expect(
        lib.pendingDuplicateMergeLeases.values.single.retainedProtectedPaths,
        containsAll([dupSamePath, dupCrossPath]),
      );
      final unifiedGuard = MediaReferenceGuard(lib, rituals, couple);
      expect(unifiedGuard.canDeleteLocal(keepPath), isFalse);
      expect(unifiedGuard.canDeleteLocal(dupSamePath), isFalse);
      expect(unifiedGuard.canDeleteLocal(dupCrossPath), isFalse);
    });

    testWidgets('设置抽屉默认未展开 0 变化，展开 5 舱明细后点击原图/实况行弹出空间瘦身管家并安全合并', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final deletedPaths = <String>[];
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'deletePhotoFile') {
          final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
          final p = args['path'] as String? ?? '';
          deletedPaths.add(p);
          return true;
        }
        return null;
      });
      const visionChannel = MethodChannel('couple_photo_prototype/vision');
      messenger.setMockMethodCallHandler(visionChannel, (call) async {
        return <String, Object?>{
          'supported': true,
          'indexed': 2,
          'faces': 0,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(visionChannel, null));

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      final rituals = RitualsStore();
      final couple = CoupleSpaceStore(enableDiskPersistence: false);
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(rituals.dispose);
      addTearDown(couple.dispose);
      await tester.runAsync(() async {
        await lib.load();
        await mem.load();
        await rituals.load();
        await couple.load();
      });

      final settingsTempDir = Directory.systemTemp.createTempSync('n33_set_');
      addTearDown(() {
        try {
          settingsTempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final settingsUserPhotos = Directory('${settingsTempDir.path}/user_photos')
        ..createSync(recursive: true);
      final setBytes = List<int>.generate(4096, (i) => (i * 19 + 3) & 0xFF);
      final setFile1 = File('${settingsUserPhotos.path}/set_1.jpg')
        ..writeAsBytesSync(setBytes);
      final setFile2 = File('${settingsUserPhotos.path}/set_2.jpg')
        ..writeAsBytesSync(setBytes);
      final dupSha = SyncCryptoHelper.sha256BytesHex(setBytes);
      lib.createAlbum(
        title: '设置测试册甲',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'set_p1',
            assetPath: setFile1.path,
            timeLabel: '14:00',
            dateLabel: '2026.08.08',
            caption: '湖畔合影',
            aspectHint: 'landscape',
            createdAtMs: 1000,
            sha256: dupSha,
            fileSizeBytes: setBytes.length,
          ),
        ],
      );
      lib.createAlbum(
        title: '设置测试册乙',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'set_p2',
            assetPath: setFile2.path,
            timeLabel: '14:00',
            dateLabel: '2026.08.08',
            caption: '湖畔合影副本',
            aspectHint: 'landscape',
            createdAtMs: 2000,
            sha256: dupSha,
            fileSizeBytes: setBytes.length,
          ),
        ],
      );
      await tester.runAsync(() => lib.flushChanges());

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_settings_for_n33'),
                  onPressed: () => showGallerySettingsSheet(
                    ctx,
                    libraryStore: lib,
                    interactionStore: mem,
                    ritualsStore: rituals,
                    coupleSpaceStore: couple,
                    theme: theme,
                  ),
                  child: const Text('打开设置'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_settings_for_n33')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 未展开存储明细前，绝不露出原图/实况入口按钮或瘦身弹窗（UI 红线）。
      expect(
        find.byKey(const Key('settings_storage_segment_photos_btn')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('settings_storage_segment_motion_btn')),
        findsNothing,
      );

      // 展开 5 舱明细后，原图与实况行支持原位点击呼出空间瘦身管家。
      final toggle = find.byKey(const Key('settings_storage_details_toggle'));
      await tester.ensureVisible(toggle);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(toggle);
      await tester.pump(const Duration(milliseconds: 200));

      final photosBtn = find.byKey(
        const Key('settings_storage_segment_photos_btn'),
      );
      final motionBtn = find.byKey(
        const Key('settings_storage_segment_motion_btn'),
      );
      expect(photosBtn, findsOneWidget);
      expect(motionBtn, findsOneWidget);

      await tester.ensureVisible(photosBtn);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(photosBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const Key('settings_storage_slim_sheet')),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const Key('storage_slim_merge_all_btn')),
      );
      await tester.tap(find.byKey(const Key('storage_slim_merge_all_btn')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('storage_slim_merge_confirm_btn')));
      await tester.pump(const Duration(milliseconds: 250));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 25));
        if (deletedPaths.isNotEmpty) break;
      }
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        lib.albums.map((a) => a.photos.single.assetPath).toList(),
        <String>[setFile1.path, setFile1.path],
      );
      expect(deletedPaths, <String>[setFile2.path]);
      expect(MediaReferenceGuard.activeReaders.value, 0);
      expect(tester.takeException(), isNull);
    });
  });
}
