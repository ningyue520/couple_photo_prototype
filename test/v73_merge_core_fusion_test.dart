import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/trash_item_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/burst_similarity_helper.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/motion_player_service.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

PhotoItem _makePhoto(String id, {String? dHash, String? sha256}) {
  return PhotoItem(
    id: id,
    assetPath: '/data/user/0/app/files/user_photos/$id.photo',
    timeLabel: '14:20',
    dateLabel: '2026.05.20',
    caption: 'caption_$id',
    aspectHint: 'portrait',
    location: '海边',
    weatherTag: '晴',
    createdAtMs: 1700000000000,
    dHash: dHash,
    sha256: sha256,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');
  const backupChannel = MethodChannel('couple_photo_prototype/backup');
  const motionChannel = MethodChannel('couple_photo_prototype/motion_player');
  const vaultChannel = MethodChannel('couple_photo_prototype/vault');

  late Map<String, String> disk;
  late List<MethodCall> backupCalls;
  late List<MethodCall> motionCalls;
  late List<MethodCall> vaultCalls;

  setUp(() {
    disk = <String, String>{};
    backupCalls = <MethodCall>[];
    motionCalls = <MethodCall>[];
    vaultCalls = <MethodCall>[];

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      final fileName =
          (call.arguments as Map?)?['fileName'] as String? ?? 'library_state.json';
      switch (call.method) {
        case 'read':
          return disk[fileName];
        case 'readDetailed':
          if (!disk.containsKey(fileName)) {
            return <String, Object?>{'ok': true, 'exists': false};
          }
          return <String, Object?>{
            'ok': true,
            'exists': true,
            'content': disk[fileName],
            'recoveredFromBackup': false,
          };
        case 'write':
          disk[fileName] = (call.arguments as Map)['content'] as String;
          return true;
        case 'writeDetailed':
          disk[fileName] = (call.arguments as Map)['content'] as String;
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      switch (call.method) {
        case 'deletePhotoFile':
          return true;
        case 'saveImageToGallery':
          return <String, Object?>{
            'ok': true,
            'label': 'Pictures/WithYou',
          };
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(backupChannel, (call) async {
      backupCalls.add(call);
      switch (call.method) {
        case 'exportBackup':
          return <String, Object?>{
            'status': 'success',
            'albumCount': 1,
            'photoCount': 2,
            'isEncrypted': true,
            'hasVault': true,
            'vaultItemCount': 3,
            'trashCount': 1,
          };
        case 'unlockInspectBackup':
          return <String, Object?>{
            'status': 'ready',
            'sessionId': 'sess-1',
            'albumCount': 1,
            'photoCount': 2,
            'isEncrypted': true,
            'requiresPassphrase': false,
            'hasVault': true,
            'vaultItemCount': 3,
            'trashCount': 1,
          };
        case 'commitRestore':
          return <String, Object?>{'status': 'success'};
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(motionChannel, (call) async {
      motionCalls.add(call);
      if (call.method == 'prepare') {
        return <String, Object?>{
          'textureId': 42,
          'width': 1080,
          'height': 1920,
          'durationMs': 1800,
        };
      }
      return true;
    });

    messenger.setMockMethodCallHandler(vaultChannel, (call) async {
      vaultCalls.add(call);
      if (call.method == 'getVaultStatus') {
        return <String, Object?>{
          'initialized': false,
          'unlocked': false,
          'biometricEnabled': false,
          'biometricAvailable': false,
          'failedAttempts': 0,
          'cooldownRemainingMs': 0,
          'itemCount': 0,
          'albumCount': 0,
          'flagSecure': false,
        };
      }
      return <String, Object?>{'ok': true};
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final ch in <MethodChannel>[
      storageChannel,
      mediaChannel,
      backupChannel,
      motionChannel,
      vaultChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
  });

  group('V7.0 × 阶段 1 融合核心红线回归', () {
    test('0 分类 + 0 纪念日落盘冷重启绝不抛错且不复活默认值', () async {
      final store1 = AlbumLibraryStore();
      addTearDown(store1.dispose);
      await store1.load();

      for (final cat in List<String>.from(store1.categories)) {
        store1.deleteCategory(cat);
      }
      expect(store1.categories, isEmpty);

      final anniv = store1.addAnniversary(
        title: '初遇',
        date: '2024.06.01',
        isPrimary: true,
      );
      expect(store1.anniversaries.length, 1);
      expect(store1.deleteAnniversary(anniv.id), isTrue);
      expect(store1.anniversaries, isEmpty);
      expect(store1.anniversaryDate, isEmpty);

      final album = store1.createAlbum(
        title: '无分类相册',
        initialPhotos: <PhotoItem>[_makePhoto('p1')],
      );
      expect(album.category, '');
      expect(store1.categories, isEmpty);
      await store1.flushChanges();

      final savedJson =
          jsonDecode(disk['library_state.json']!) as Map<String, dynamic>;
      expect(savedJson['categories'], isEmpty);
      expect(savedJson['anniversaries'], isEmpty);

      // 模拟冷重启重新加载
      final store2 = AlbumLibraryStore();
      addTearDown(store2.dispose);
      await store2.load();
      expect(store2.categories, isEmpty);
      expect(store2.anniversaries, isEmpty);
      expect(store2.anniversaryDate, isEmpty);
      expect(store2.albums.single.category, '');
    });

    test('0 分类下回收站软删并跨缺失原相册恢复时绝不崩溃且不复活日常分类', () async {
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();
      for (final cat in List<String>.from(store.categories)) {
        store.deleteCategory(cat);
      }
      expect(store.categories, isEmpty);

      final p1 = _makePhoto('trash_p1');
      final p2 = _makePhoto('trash_p2');
      final album = store.createAlbum(
        title: '即将删掉的相册',
        initialPhotos: <PhotoItem>[p1, p2],
      );
      await store.flushChanges();

      // 软删单张照片至回收站
      final batchId = await store.softDeletePhotos(
        albumId: album.albumId,
        photoIds: <String>[p1.id],
      );
      expect(batchId, isNotNull);
      expect(store.trashItems.length, 1);
      expect(store.trashItems.single.kind, TrashItemKind.photo);
      final trashItemId = store.trashItems.single.id;

      // 删除原相册，迫使恢复照片时走回退相册创建路径
      await store.deleteAlbum(album.albumId, deleteLocalFiles: false);
      expect(store.albums, isEmpty);

      // 在 0 分类状态下还原回收站照片
      final restoredCount = await store.restoreTrashItems(
        <String>[trashItemId],
      );
      expect(restoredCount, 1);
      expect(store.trashItems, isEmpty);
      expect(store.categories, isEmpty);
      expect(store.albums.length, 1);
      expect(
        store.albums.single.albumId,
        AlbumLibraryStore.recoveredMemoriesAlbumId,
      );
      expect(store.albums.single.category, '');
      expect(store.albums.single.photos.single.id, p1.id);
    });

    test('0 分类下暗室单张与批量移出还原绝不崩溃且不硬塞日常分类', () async {
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();
      for (final cat in List<String>.from(store.categories)) {
        store.deleteCategory(cat);
      }
      expect(store.categories, isEmpty);

      await store.restorePhotoFromVault(
        photo: _makePhoto('vault_p1'),
        targetAlbumId: 'missing_album_1',
      );
      expect(store.categories, isEmpty);
      expect(store.albums.length, 1);
      expect(store.albums.single.category, '');

      await store.restorePhotosFromVaultBatch(
        <VaultRestorePhotoEntry>[
          VaultRestorePhotoEntry(
            photo: _makePhoto('vault_p2'),
            targetAlbumId: 'missing_album_2',
            fallbackAlbumTitle: '暗室回归相册',
            fallbackCategory: null,
          ),
        ],
        transferOpId: 'op_vault_restore_0cat',
      );
      expect(store.categories, isEmpty);
      final restoredAlbum = store.albumById('missing_album_2');
      expect(restoredAlbum, isNotNull);
      expect(restoredAlbum!.category, '');
      expect(restoredAlbum.photos.single.id, 'vault_p2');
    });

    test('服务层融合：Backup WYE1、Motion ownerToken+pausedByLifecycle、PostcardDetailed、VaultStore、Burst', () async {
      final backup = BackupArchiveService();
      final exported = await backup.exportBackup(
        passphrase: 'secret',
        includeVault: true,
      );
      expect(exported.status, BackupOpStatus.success);
      expect(exported.isEncrypted, isTrue);
      expect(exported.hasVault, isTrue);
      expect(exported.vaultItemCount, 3);
      expect(exported.trashCount, 1);

      final unlocked = await backup.unlockInspectBackup('sess-1', 'secret');
      expect(unlocked.status, BackupOpStatus.ready);
      expect(unlocked.requiresPassphrase, isFalse);

      final committed = await backup.commitRestore(
        'sess-1',
        passphrase: 'secret',
        replaceLocalVault: true,
      );
      expect(committed.status, BackupOpStatus.success);
      expect(backupCalls.map((c) => c.method), <String>[
        'exportBackup',
        'unlockInspectBackup',
        'commitRestore',
      ]);

      // MotionPlayerService: ownerToken 抢占 + V7.0 pausedByLifecycle + 尺寸旋转参数
      final motion = MotionPlayerService();
      final staleToken = motion.acquireOwnerToken();
      final activeToken = motion.acquireOwnerToken();
      final rejected = await motion.prepare(
        '/tmp/a.mp4',
        muted: true,
        ownerToken: staleToken,
      );
      expect(rejected, isNull);
      final session = await motion.prepare(
        '/tmp/a.mp4',
        muted: false,
        motionWidth: 1080,
        motionHeight: 1920,
        motionRotation: 90,
        ownerToken: activeToken,
      );
      expect(session?.textureId, 42);
      expect(
        await motion.disposeTexture(42, staleToken),
        isFalse,
      );
      expect(
        await motion.disposeTexture(42, activeToken),
        isTrue,
      );
      final lifecycleEvt = MotionPlaybackEvent.fromEvent(<String, Object?>{
        'textureId': 42,
        'type': 'paused_by_lifecycle',
      });
      expect(lifecycleEvt?.type, MotionPlayerEventType.completed);
      expect(lifecycleEvt?.pausedByLifecycle, isTrue);

      // MediaImportService: savePostcardToGalleryDetailed 兼容 .ok / .label / .errorCode
      final saveRes = await MediaImportService.instance
          .savePostcardToGalleryDetailed(
            Uint8List.fromList(<int>[1, 2, 3]),
            fileName: 'card.png',
          );
      expect(saveRes.ok, isTrue);
      expect(saveRes.label, 'Pictures/WithYou');
      expect(saveRes.errorCode, isNull);

      // VaultStore + VaultService 基础状态加载
      final vaultStore = VaultStore(service: VaultService());
      addTearDown(vaultStore.dispose);
      final status = await vaultStore.refreshStatus();
      expect(status.initialized, isFalse);
      expect(vaultCalls.single.method, 'getVaultStatus');

      // BurstSimilarityHelper 相似分组验证
      final groups = BurstSimilarityHelper.groupBurstRuns(<PhotoItem>[
        _makePhoto('b1', dHash: '0000000000000000'),
        _makePhoto('b2', dHash: '0000000000000001'),
        _makePhoto('b3', dHash: 'ffffffffffffffff'),
      ]);
      expect(groups.length, 1);
      expect(groups.single.map((p) => p.id), <String>['b1', 'b2']);
    });

    test('VaultStore._runBusy 严防并发重入且不提前复位 busy 标志', () async {
      final firstGate = Completer<Map<String, Object?>>();
      var setBiometricCalls = 0;
      var setScreenSecureCalls = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(vaultChannel, (call) async {
        if (call.method == 'setBiometricEnabled') {
          setBiometricCalls++;
          if (setBiometricCalls == 1) {
            return firstGate.future;
          }
          return <String, Object?>{
            'initialized': true,
            'unlocked': true,
            'mode': 'primary',
            'biometricEnabled': (call.arguments as Map)['enabled'] == true,
            'biometricAvailable': true,
            'failedAttempts': 0,
            'cooldownRemainingMs': 0,
            'itemCount': 0,
            'albumCount': 0,
            'screenSecureEnabled': false,
          };
        }
        if (call.method == 'setScreenSecure') {
          setScreenSecureCalls++;
          return <String, Object?>{
            'initialized': true,
            'unlocked': true,
            'mode': 'primary',
            'biometricEnabled': false,
            'biometricAvailable': true,
            'failedAttempts': 0,
            'cooldownRemainingMs': 0,
            'itemCount': 0,
            'albumCount': 0,
            'screenSecureEnabled': (call.arguments as Map)['enabled'] == true,
          };
        }
        return <String, Object?>{'ok': true};
      });

      final vaultStore = VaultStore(service: VaultService());
      addTearDown(vaultStore.dispose);

      // 0. 验证防截屏开关采用 0 延迟乐观更新且绝不阻塞 busy 锁
      final secFuture = vaultStore.setScreenSecure(true);
      expect(vaultStore.screenSecureEnabled, isTrue);
      expect(vaultStore.busy, isFalse);
      await secFuture;
      expect(setScreenSecureCalls, 1);

      // 1. 发起第一个写事务并让其悬停在原生异步调用上
      final firstFuture = vaultStore.setBiometricEnabled(true);
      await Future<void>.delayed(Duration.zero);
      expect(vaultStore.busy, isTrue);

      // 2. 并发重入第二个写事务：必须立即抛 VaultException(code: 'busy') 且绝不调用底层通道
      await expectLater(
        vaultStore.setBiometricEnabled(false),
        throwsA(
          isA<VaultException>().having((e) => e.code, 'code', 'busy'),
        ),
      );
      expect(setBiometricCalls, 1);
      // 重入失败绝不能提前把正在运行的第一个写事务的 busy 复位成 false
      expect(vaultStore.busy, isTrue);

      // 3. 放行第一个写事务后正常完成并复位 busy
      firstGate.complete(<String, Object?>{
        'initialized': true,
        'unlocked': true,
        'mode': 'primary',
        'biometricEnabled': true,
        'biometricAvailable': true,
        'failedAttempts': 0,
        'cooldownRemainingMs': 0,
        'itemCount': 0,
        'albumCount': 0,
        'screenSecureEnabled': true,
      });
      final firstRes = await firstFuture;
      expect(firstRes.biometricEnabled, isTrue);
      expect(vaultStore.busy, isFalse);

      // 4. 第一个事务结束后，后续新事务可正常执行
      final secondRes = await vaultStore.setBiometricEnabled(false);
      expect(secondRes.biometricEnabled, isFalse);
      expect(setBiometricCalls, 2);
      expect(vaultStore.busy, isFalse);
    });
  });
}
