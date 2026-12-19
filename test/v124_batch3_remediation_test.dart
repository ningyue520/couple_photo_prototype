import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/widgets/private_photo_share_choice.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('V12.4 Batch 3 (SLIM-02) ThumbPyramidCache 预算驱逐与安全孤儿清理', () {
    const testChannel = MethodChannel('test/couple_sync_thumb_maintenance');
    final recordedCalls = <MethodCall>[];
    final shaA = 'a' * 64;
    final shaB = 'b' * 64;

    setUp(() {
      recordedCalls.clear();
      MediaImportService.instance.resetPyramidThumbStateForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
            recordedCalls.add(call);
            if (call.method == 'evictThumbBudget') {
              return <String, Object?>{'ok': true, 'deletedFiles': 2, 'reclaimedBytes': 8192};
            }
            if (call.method == 'pruneThumbOrphans') {
              return <String, Object?>{'ok': true, 'deletedFiles': 1, 'reclaimedBytes': 4096};
            }
            return null;
          });
    });

    tearDown(() {
      MediaImportService.instance.resetPyramidThumbStateForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, null);
    });

    test('启动早期或任一数据源未加载完成：允许预算驱逐但严禁孤儿清理', () async {
      final res = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: false,
        libraryLoadFailed: false,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: false,
        ritualsLoaded: true,
        storageFrozen: false,
        backupOrMigrationActive: false,
        hasUnindexedLocalPhotos: false,
        collectReferencedSha256s: () => <String>{shaA},
      );
      expect(res.budgetEvicted, isTrue);
      expect(res.orphansPruned, isFalse);
      expect(recordedCalls.map((c) => c.method), equals(<String>['evictThumbBudget']));
    });

    test('图库或双人空间读取失败：严禁将空集合误判为空相册执行孤儿清理', () async {
      final res1 = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: true,
        libraryLoadFailed: true,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: false,
        ritualsLoaded: true,
        storageFrozen: false,
        backupOrMigrationActive: false,
        hasUnindexedLocalPhotos: false,
        collectReferencedSha256s: () => const <String>{},
      );
      expect(res1.orphansPruned, isFalse);

      recordedCalls.clear();
      final res2 = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: true,
        libraryLoadFailed: false,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: true,
        ritualsLoaded: true,
        storageFrozen: false,
        backupOrMigrationActive: false,
        hasUnindexedLocalPhotos: false,
        collectReferencedSha256s: () => const <String>{},
      );
      expect(res2.orphansPruned, isFalse);
      expect(recordedCalls.map((c) => c.method), equals(<String>['evictThumbBudget']));
    });

    test('存储冻结或备份迁移进行中：预算驱逐与孤儿清理全部跳过', () async {
      final resFrozen = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: true,
        libraryLoadFailed: false,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: false,
        ritualsLoaded: true,
        storageFrozen: true,
        backupOrMigrationActive: false,
        hasUnindexedLocalPhotos: false,
        collectReferencedSha256s: () => <String>{shaA},
      );
      expect(resFrozen.budgetEvicted, isFalse);
      expect(resFrozen.orphansPruned, isFalse);
      expect(recordedCalls, isEmpty);

      final resMigrating = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: true,
        libraryLoadFailed: false,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: false,
        ritualsLoaded: true,
        storageFrozen: false,
        backupOrMigrationActive: true,
        hasUnindexedLocalPhotos: false,
        collectReferencedSha256s: () => <String>{shaA},
      );
      expect(resMigrating.budgetEvicted, isFalse);
      expect(resMigrating.orphansPruned, isFalse);
      expect(recordedCalls, isEmpty);
    });

    test('存在尚未计算 sha256 的本地照片：仅执行预算驱逐，严禁误删未索引照片缩略图', () async {
      final res = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: true,
        libraryLoadFailed: false,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: false,
        ritualsLoaded: true,
        storageFrozen: false,
        backupOrMigrationActive: false,
        hasUnindexedLocalPhotos: true,
        collectReferencedSha256s: () => <String>{shaA},
      );
      expect(res.budgetEvicted, isTrue);
      expect(res.orphansPruned, isFalse);
      expect(recordedCalls.map((c) => c.method), equals(<String>['evictThumbBudget']));
    });

    test('正常相册（含重复引用与双人同步摘要）及真实已加载空相册：精准去重并安全执行预算驱逐与孤儿清理', () async {
      // 1. 正常相册 + 重复大小写引用 + 非法摘要过滤
      final resNormal = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: true,
        libraryLoadFailed: false,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: false,
        ritualsLoaded: true,
        storageFrozen: false,
        backupOrMigrationActive: false,
        hasUnindexedLocalPhotos: false,
        collectReferencedSha256s: () => <String>{
          shaA,
          shaA.toUpperCase(),
          shaB,
          'not-a-valid-sha',
        },
      );
      expect(resNormal.budgetEvicted, isTrue);
      expect(resNormal.orphansPruned, isTrue);
      expect(resNormal.referencedCount, 2);
      expect(recordedCalls.map((c) => c.method), equals(<String>['evictThumbBudget', 'pruneThumbOrphans']));
      final pruneArgs = recordedCalls[1].arguments as Map<Object?, Object?>;
      expect((pruneArgs['referencedSha256s'] as List).toSet(), equals(<String>{shaA, shaB}));

      // 2. 真实已加载空相册：合法传入空引用集合清理所有孤儿
      recordedCalls.clear();
      final resEmpty = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: true,
        libraryLoadFailed: false,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: false,
        ritualsLoaded: true,
        storageFrozen: false,
        backupOrMigrationActive: false,
        hasUnindexedLocalPhotos: false,
        collectReferencedSha256s: () => const <String>{},
      );
      expect(resEmpty.budgetEvicted, isTrue);
      expect(resEmpty.orphansPruned, isTrue);
      expect(resEmpty.referencedCount, 0);
      final emptyArgs = recordedCalls[1].arguments as Map<Object?, Object?>;
      expect(emptyArgs['referencedSha256s'], isEmpty);
    });

    test('B3-03: 兼容原生 ThumbPyramidSpec.EvictionResult 字段（无 ok/deletedFiles 时仍正确识别成功）', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, (call) async {
            recordedCalls.add(call);
            if (call.method == 'evictThumbBudget') {
              return <String, Object?>{
                'evictedCount': 0,
                'reclaimedBytes': 0,
                'remainingBytes': 1024,
                'evictedFileNames': <String>[],
              };
            }
            if (call.method == 'pruneThumbOrphans') {
              return <String, Object?>{
                'evictedCount': 1,
                'reclaimedBytes': 512,
                'remainingBytes': 512,
                'evictedFileNames': <String>['${'c' * 64}_160.webp'],
              };
            }
            return null;
          });

      final res = await MediaImportService.instance.runSafeThumbPyramidMaintenance(
        coupleSyncChannelOverride: testChannel,
        libraryLoaded: true,
        libraryLoadFailed: false,
        coupleSpaceLoaded: true,
        coupleSpaceLoadFailed: false,
        ritualsLoaded: true,
        storageFrozen: false,
        backupOrMigrationActive: false,
        hasUnindexedLocalPhotos: false,
        collectReferencedSha256s: () => <String>{shaA},
      );
      expect(res.budgetEvicted, isTrue);
      expect(res.orphansPruned, isTrue);
      expect(res.referencedCount, 1);
    });
  });

  group('S13 分享授权撤回与预检拦截回归', () {
    const mediaChannel = MethodChannel('couple_photo_prototype/media');
    const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(mediaChannel, null);
      messenger.setMockMethodCallHandler(syncChannel, null);
    });

    test('S13: shareFile/shareFiles 在 canPublish() 撤回后直接拒绝，不发起原生分享调用', () async {
      var nativeShareCalls = 0;
      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        nativeShareCalls++;
        return <String, Object?>{'ok': true};
      });

      final single = await MediaImportService.instance.shareFile(
        '/tmp/sample_1.jpg',
        privacy: true,
        canPublish: () => false,
      );
      expect(single.ok, isFalse);
      expect(single.errorCode, 'permission_denied');

      final multi = await MediaImportService.instance.shareFiles(
        <String>['/tmp/sample_1.jpg', '/tmp/sample_2.jpg'],
        privacy: true,
        canPublish: () => false,
      );
      expect(multi.ok, isFalse);
      expect(multi.errorCode, 'permission_denied');
      expect(nativeShareCalls, 0);
    });

    test('S13: PhotoShareSnapshot.stillAllowed 在远端 SyncPhotoRecord.isTrashed 置位后立即失效', () async {
      messenger.setMockMethodCallHandler(syncChannel, (call) async {
        if (call.method == 'loadSpaceMasterKey') return {'hasKey': true};
        return null;
      });
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final space = CoupleSpaceStore(
        initialMemberId: 'alice',
        initialDeviceId: 'dev_a',
        enableDiskPersistence: false,
      );
      addTearDown(library.dispose);
      addTearDown(space.dispose);
      await library.load();
      await space.load();

      const photo = PhotoItem(
        id: 'p_share_1',
        assetPath: '/data/user/0/com.withyou/files/user_media/p1.jpg',
        timeLabel: '2026-12-19',
        location: '上海',
        caption: 'test',
        aspectHint: '1:1',
        sha256: '1111111111111111111111111111111111111111111111111111111111111111',
      );
      final album = library.createAlbum(title: '共享测试相册');
      final albumId = album.albumId;
      library.addPhotoItemsToAlbum(albumId, const <PhotoItem>[photo]);
      final storedPhoto = library.albumById(albumId)!.photos.firstWhere(
        (p) => p.assetPath == photo.assetPath,
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      space.mergeEngine.applyOp(
        SyncOp(
          opId: 'op_share_active',
          spaceId: space.space.spaceId,
          entityId: storedPhoto.id,
          type: SyncOpType.photoUpsert,
          hlc: HlcTimestamp(physicalMs: now, logicalCounter: 1, deviceId: 'dev_a'),
          authorMemberId: 'alice',
          deviceId: 'dev_a',
          payload: <String, dynamic>{
            'albumId': albumId,
            'sha256': storedPhoto.sha256,
            'layer': 'shared',
            'isTrashed': false,
          },
        ),
      );
      final entry = LibraryPhotoEntry(
        album: library.albumById(albumId)!,
        photo: storedPhoto,
      );
      final snapshot = PhotoShareSnapshot(entry, library, space);
      expect(snapshot.stillAllowed, isTrue);

      // 模拟远端撤回/移入回收站
      space.mergeEngine.applyOp(
        SyncOp(
          opId: 'op_share_trashed',
          spaceId: space.space.spaceId,
          entityId: storedPhoto.id,
          type: SyncOpType.photoSoftTrash,
          hlc: HlcTimestamp(physicalMs: now + 10, logicalCounter: 2, deviceId: 'dev_a'),
          authorMemberId: 'alice',
          deviceId: 'dev_a',
          payload: const <String, dynamic>{'reason': 'revoked'},
        ),
      );
      expect(snapshot.stillAllowed, isFalse);
    });
  });
}
