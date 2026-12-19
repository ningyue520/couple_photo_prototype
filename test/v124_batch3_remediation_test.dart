import 'package:couple_photo_prototype/services/media_import_service.dart';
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
  });
}
