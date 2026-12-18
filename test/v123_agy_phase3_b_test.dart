import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const List<int> _kTinyPng = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

PhotoItem _photo(String id, String path) => PhotoItem(
  id: id,
  assetPath: path,
  aspectHint: 'square',
  caption: '回忆 $id',
  location: '海边',
  dateLabel: '2026.05.20',
  timeLabel: '12:00',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  const soundChannel = MethodChannel('couple_photo_prototype/sound');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');
  const systemUxChannel = MethodChannel('couple_photo_prototype/system_ux');
  const vaultChannel = MethodChannel('couple_photo_prototype/vault');
  const ritualsChannel = MethodChannel('couple_photo_prototype/rituals_widget');

  late Directory tempDir;
  late List<String> samplePaths;
  late Map<String, String> storageMap;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v123_agy_p3b_');
    samplePaths = List<String>.generate(10, (i) {
      final f = File('${tempDir.path}${Platform.pathSeparator}img_$i.png');
      f.writeAsBytesSync(_kTinyPng, flush: true);
      return f.path;
    });
  });

  tearDownAll(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    storageMap = <String, String>{};
    PhotoWarmupService.resetScrollVelocityForTesting();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'read':
          return storageMap[(call.arguments as Map?)?['key']?.toString() ?? ''];
        case 'write':
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final key = args['key']?.toString() ?? '';
          if (key.isNotEmpty) storageMap[key] = args['value']?.toString() ?? '';
          return true;
        case 'delete':
          storageMap.remove((call.arguments as Map?)?['key']?.toString() ?? '');
          return true;
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(mediaChannel, (_) async => null);
    messenger.setMockMethodCallHandler(systemUxChannel, (_) async => null);
    messenger.setMockMethodCallHandler(ritualsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(vaultChannel, (call) async {
      if (call.method == 'getVaultStatus') {
        return <String, Object?>{
          'initialized': false,
          'unlocked': false,
          'mode': 'none',
          'biometricAvailable': false,
          'biometricEnabled': false,
          'screenSecureEnabled': true,
          'failedAttempts': 0,
          'lockoutRemainingMs': 0,
        };
      }
      return null;
    });
  });

  tearDown(() {
    PhotoWarmupService.resetScrollVelocityForTesting();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(hapticsChannel, null);
    messenger.setMockMethodCallHandler(soundChannel, null);
    messenger.setMockMethodCallHandler(mediaChannel, null);
    messenger.setMockMethodCallHandler(systemUxChannel, null);
    messenger.setMockMethodCallHandler(vaultChannel, null);
    messenger.setMockMethodCallHandler(ritualsChannel, null);
  });

  group('O-06: 万张相册懒构建与高速甩滑缩略图降级', () {
    testWidgets('万张照片相册网格仅挂载可见窗口子组件，高速甩滑自动切换微缩桶并在停稳后恢复', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final photos = List<PhotoItem>.generate(
        10000,
        (i) => _photo('p10k_$i', samplePaths[i % samplePaths.length]),
      );
      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '万张测试相册',
        category: '日常',
        initialPhotos: photos,
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: mem,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      // 切换至网格模式（若默认处于画册流）
      final gridBtn = find.byIcon(Icons.grid_view_rounded);
      if (gridBtn.evaluate().isNotEmpty) {
        await tester.tap(gridBtn.first);
        await tester.pump(const Duration(milliseconds: 200));
      }

      // 1) 严禁全量创建万张子组件：视口内仅挂载极少量 GalleryPhotoCard
      final mountedCards = find.byType(GalleryPhotoCard).evaluate().length;
      expect(mountedCards, greaterThan(0));
      expect(mountedCards, lessThan(80));

      // 2) 高速甩滑切换到微缩桶，停稳 120ms 后恢复标准清晰网格桶
      PhotoWarmupService.reportScrollVelocity(4200.0);
      await tester.pump();
      expect(
        PhotoWarmupService.currentScrollVelocityTier,
        equals(ScrollVelocityTier.fastFling),
      );
      final cardDuringFling = tester.widget<GalleryPhotoCard>(
        find.byType(GalleryPhotoCard).first,
      );
      final flingProvider = cardDuringFling.provider;
      expect(flingProvider, isA<ResizeImage>());
      expect((flingProvider as ResizeImage).width, lessThanOrEqualTo(160));

      PhotoWarmupService.reportScrollVelocity(0.0);
      await tester.pump(const Duration(milliseconds: 180));
      final cardAfterSettle = tester.widget<GalleryPhotoCard>(
        find.byType(GalleryPhotoCard).first,
      );
      expect(cardAfterSettle.provider, isNot(equals(flingProvider)));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('O-07: 停稳按内存预算预热与低内存降载', () {
    test('computeNeighborPrecacheBudget 随缓存压力和低内存信号阶梯降载', () {
      const mb = 1024 * 1024;
      // 正常预算 -> 仅预热左右紧邻 2 张，不扩大原图常驻范围
      expect(
        PhotoViewerPage.computeNeighborPrecacheBudget(
          currentSizeBytes: 20 * mb,
          maximumSizeBytes: 100 * mb,
          currentSize: 20,
          maximumSize: 200,
          lowMemoryPressure: false,
        ),
        equals((maxNeighbors: 2, maxConcurrency: 2)),
      );
      // 中高占用率 (>=65%) -> 仅预热前进方向 1 张，并发降为 1
      expect(
        PhotoViewerPage.computeNeighborPrecacheBudget(
          currentSizeBytes: 70 * mb,
          maximumSizeBytes: 100 * mb,
          currentSize: 40,
          maximumSize: 200,
          lowMemoryPressure: false,
        ),
        equals((maxNeighbors: 1, maxConcurrency: 1)),
      );
      // 极高占用率 (>=85%) -> 停止预热
      expect(
        PhotoViewerPage.computeNeighborPrecacheBudget(
          currentSizeBytes: 90 * mb,
          maximumSizeBytes: 100 * mb,
          currentSize: 40,
          maximumSize: 200,
          lowMemoryPressure: false,
        ),
        equals((maxNeighbors: 0, maxConcurrency: 0)),
      );
      // 低内存压力或极小缓存上限 -> 停止预热
      expect(
        PhotoViewerPage.computeNeighborPrecacheBudget(
          currentSizeBytes: 5 * mb,
          maximumSizeBytes: 100 * mb,
          currentSize: 5,
          maximumSize: 200,
          lowMemoryPressure: true,
        ),
        equals((maxNeighbors: 0, maxConcurrency: 0)),
      );
      expect(
        PhotoViewerPage.computeNeighborPrecacheBudget(
          currentSizeBytes: 2 * mb,
          maximumSizeBytes: 20 * mb,
          currentSize: 5,
          maximumSize: 50,
          lowMemoryPressure: false,
        ),
        equals((maxNeighbors: 0, maxConcurrency: 0)),
      );
    });
  });

  group('O-12: 重复浏览 100 张 × 5 轮资源释放与缓存稳定校验', () {
    testWidgets('连续浏览 100 张照片五轮并模拟低内存回调与销毁，无句柄/定时器泄漏且缓存有界', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final photos = List<PhotoItem>.generate(
        100,
        (i) => _photo('loop_$i', samplePaths[i % samplePaths.length]),
      );
      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '百张循环相册',
        category: '旅行',
        initialPhotos: photos,
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);
      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 0,
            interactionStore: mem,
            libraryStore: lib,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      final pageViewFinder = find.byType(ExtendedImageGesturePageView);
      expect(pageViewFinder, findsOneWidget);
      final pageController =
          tester.widget<ExtendedImageGesturePageView>(pageViewFinder).controller;

      var round1CacheBytes = 0;
      var round5CacheBytes = 0;

      for (var round = 1; round <= 5; round++) {
        for (var idx = 0; idx < 100; idx++) {
          pageController.jumpToPage(idx);
          await tester.pump();
        }
        // 停稳触发一次预算预热
        await tester.pump(const Duration(milliseconds: 220));
        if (round == 1) {
          round1CacheBytes = PaintingBinding.instance.imageCache.currentSizeBytes;
        }
        if (round == 3) {
          // 模拟系统低内存警告
          tester.binding.handleMemoryPressure();
          await tester.pump();
        }
        if (round == 5) {
          round5CacheBytes = PaintingBinding.instance.imageCache.currentSizeBytes;
        }
      }

      // 缓存字节有界且第五轮相对第一轮不出现持续失控膨胀
      expect(
        round5CacheBytes,
        lessThanOrEqualTo(PaintingBinding.instance.imageCache.maximumSizeBytes),
      );
      if (round1CacheBytes > 0) {
        expect(round5CacheBytes, lessThanOrEqualTo((round1CacheBytes * 1.15).ceil() + 4096));
      }

      // 卸载释放：Flutter 测试框架同时验证零未释放 Timer/Ticker/AnimationController
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
    });
  });
}
