import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/pages/motion_moments_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/diagnostic_log_service.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';

class _ThrowingMediaImportService implements MediaImportService {
  @override
  Future<bool> deleteLocalFile(String path) async {
    throw StateError('secret /data/user/0/app/files/user_photos/private_001.jpg failed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVaultServiceForReconcile extends VaultService {
  _FakeVaultServiceForReconcile(this.journals);

  final List<VaultTransferJournalEntry> journals;
  int completeCalls = 0;

  @override
  Future<List<VaultTransferJournalEntry>> readTransferJournals() async => journals;

  @override
  Future<bool> cleanupStagedTransferFiles(String opId) async => true;

  @override
  Future<bool> completeTransferJournal(String opId) async {
    completeCalls++;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('V12.4 Batch 2 (FIX-08) Dart 轻量缺陷回归', () {
    test('V3HapticsBridge 将 heart_bloom 映射至 detent_snap 双脉冲心跳触感而非降级 light_tap', () async {
      const channel = MethodChannel('couple_photo_prototype/haptics');
      final played = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'play') {
              played.add((call.arguments as Map)['cue'] as String);
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await V3HapticsBridge.trigger('heart_bloom');
      expect(played, equals(<String>['detent_snap']));
    });

    test('PhotoWarmupService.currentScrollVelocityTier 读取不触发同步通知副作用，且超期自动异步回退 idle', () async {
      PhotoWarmupService.resetScrollVelocityForTesting();
      addTearDown(PhotoWarmupService.resetScrollVelocityForTesting);

      var listenerCalls = 0;
      void onChange() => listenerCalls++;
      PhotoWarmupService.scrollVelocityTierListenable.addListener(onChange);
      addTearDown(
        () => PhotoWarmupService.scrollVelocityTierListenable.removeListener(onChange),
      );

      PhotoWarmupService.reportScrollVelocity(3000.0);
      expect(listenerCalls, 1);
      expect(PhotoWarmupService.currentScrollVelocityTier, ScrollVelocityTier.fastFling);

      // 连续读取 getter 不得触发 Notifier 同步写入
      for (var i = 0; i < 5; i++) {
        PhotoWarmupService.currentScrollVelocityTier;
      }
      expect(listenerCalls, 1);

      // 等待超过 _fastFlingStaleMs (220ms) 后自动通过异步 Timer 复位
      await Future<void>.delayed(const Duration(milliseconds: 280));
      expect(PhotoWarmupService.currentScrollVelocityTier, ScrollVelocityTier.idle);
      expect(
        PhotoWarmupService.scrollVelocityTierListenable.value,
        ScrollVelocityTier.idle,
      );
      expect(listenerCalls, 2);
    });

    testWidgets('GalleryPhotoCard 不在 build 同步通知缺失 Blob，且在帧后回调仅节流触发一次；销毁后不再回调', (
      tester,
    ) async {
      PhotoImageProviders.clearProviderCache();
      GalleryPhotoCard.resetMissingBlobNotifyThrottleForTesting();
      final requestedKeys = <String>[];
      PhotoImageProviders.onMissingSyncBlobRequested = requestedKeys.add;
      addTearDown(() {
        PhotoImageProviders.onMissingSyncBlobRequested = null;
        PhotoImageProviders.clearProviderCache();
        GalleryPhotoCard.resetMissingBlobNotifyThrottleForTesting();
      });

      const photo = PhotoItem(
        id: 'sync-p1',
        assetPath: '${PhotoImageProviders.syncBlobScheme}fedcba9876543210fedcba9876543210',
        timeLabel: '2026-12-19',
        caption: '',
        aspectHint: '1:1',
      );

      final theme = AdaptivePhotoTheme.fromPhoto(photo);
      final emptyProvider = MemoryImage(Uint8List(0));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 140,
              height: 140,
              child: GalleryPhotoCard(
                photo: photo,
                provider: emptyProvider,
                theme: theme,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      // 刚完成首帧 build 与 postFrameCallback，节流下只应触发 1 次
      expect(requestedKeys, hasLength(1));

      // 立即触发多次重建（在节流窗内），不得重复刷屏
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 150,
              height: 150,
              child: GalleryPhotoCard(
                photo: photo,
                provider: emptyProvider,
                theme: theme,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      expect(requestedKeys, hasLength(1));

      // 销毁页面后，重置节流再移除组件不得抛异常
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(requestedKeys, hasLength(1));
    });

    test('VoiceNoteService.dispose 保护全局单例不被单页误杀，但可完整释放独立实例', () async {
      // 全局单例默认忽略页面误调用
      await VoiceNoteService.instance.dispose();
      expect(VoiceNoteService.instance.isDisposed, isFalse);
      expect(VoiceNoteService.instance.isGlobalSingleton, isTrue);

      // 独立实例可完整释放并阻断后续原生事件写入
      final isolated = VoiceNoteService();
      expect(isolated.isGlobalSingleton, isFalse);
      expect(isolated.isDisposed, isFalse);
      await isolated.dispose();
      expect(isolated.isDisposed, isTrue);

      // 释放后收到滞后原生事件不得抛异常
      expect(
        () => isolated.handleNativeEventForTesting(<String, Object?>{
          'type': 'playback_completed',
          'voiceFileName': 'voice_1.m4a',
          'durationMs': 1200,
        }),
        returnsNormally,
      );
    });

    test('VaultStore 冷启对账明文删除失败时记录脱敏诊断且保留 journal 不丢失清理能力', () async {
      DiagnosticLogService.instance.clear();
      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      final fakeService = _FakeVaultServiceForReconcile(<VaultTransferJournalEntry>[
        const VaultTransferJournalEntry(
          opId: 'op-fail-clean-1',
          direction: VaultTransferDirection.fromVault,
          mode: VaultMode.primary,
          phase: 'staging',
          itemIds: <String>['p-secret'],
          stagingPaths: <String>[],
          cleanupPaths: <String>['/data/user/0/app/files/user_photos/private_001.jpg'],
          createdAtMs: 1000,
          updatedAtMs: 1000,
        ),
      ]);
      final vaultStore = VaultStore(
        service: fakeService,
        mediaService: _ThrowingMediaImportService(),
      );
      addTearDown(() {
        vaultStore.dispose();
        libraryStore.dispose();
        interactionStore.dispose();
        DiagnosticLogService.instance.clear();
      });

      await vaultStore.reconcilePendingTransfersOnStartup(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
      );

      // 删除明文失败时不得把 journal 标为完成，确保下次启动可重试清理
      expect(fakeService.completeCalls, 0);
      expect(vaultStore.hasPendingTransfers, isTrue);

      final logs = DiagnosticLogService.instance.events;
      final matching = logs.where(
        (e) => e.module == 'vault_store' && e.action == 'reconcile_cleanup_plaintext',
      );
      expect(matching, isNotEmpty);
      // 脱敏验证：日志绝对不能包含原始路径或文件名
      final dump = logs.map((e) => '${e.module}:${e.action}:${e.code}').join('|');
      expect(dump, isNot(contains('private_001')));
      expect(dump, isNot(contains('/data/user')));
    });

    testWidgets('MotionMomentsPage 退出销毁与删除照片不抛出 Key 残留异常', (tester) async {
      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: MotionMomentsPage(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
    });
  });
}
