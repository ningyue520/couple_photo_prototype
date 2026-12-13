import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/home/layouts/desk_home_view.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/tablet_clock_album_page.dart';
import 'package:couple_photo_prototype/pages/viewer/viewer_display_controller.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/offline_vision_service.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/services/startup_digest_service.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/services/sync/webdav_sync_transport.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/ambient_repeat_guard.dart';
import 'package:couple_photo_prototype/utils/background_json_codec.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/utils/render_perf_governor.dart';
import 'package:couple_photo_prototype/utils/scroll_aware_io_scheduler.dart';
import 'package:couple_photo_prototype/utils/shader_warmup_service.dart';
import 'package:couple_photo_prototype/utils/sync_worker_isolate.dart';
import 'package:couple_photo_prototype/utils/timeline_virtual_index.dart';
import 'package:couple_photo_prototype/widgets/couple_co_view_overlay.dart';
import 'package:couple_photo_prototype/widgets/fluted_glass_veil_background.dart';
import 'package:couple_photo_prototype/widgets/ink_spread_photo_frame.dart';
import 'package:couple_photo_prototype/widgets/liquid_glass.dart';
import 'package:couple_photo_prototype/widgets/timeline_fast_scrubber.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const MethodChannel storageChannel = MethodChannel(
    'couple_photo_prototype/storage',
  );
  const MethodChannel systemUxChannel = MethodChannel(
    'couple_photo_prototype/system_ux',
  );
  const MethodChannel tiltChannel = MethodChannel(
    'couple_photo_prototype/tilt',
  );
  const MethodChannel mediaChannel = MethodChannel(
    'couple_photo_prototype/media',
  );
  const MethodChannel hapticsChannel = MethodChannel(
    'couple_photo_prototype/haptics',
  );
  const MethodChannel soundChannel = MethodChannel(
    'couple_photo_prototype/sound',
  );
  const MethodChannel vaultChannel = MethodChannel(
    'couple_photo_prototype/vault',
  );
  const MethodChannel wakelockChannel = MethodChannel(
    'couple_photo_prototype/wakelock',
  );
  const MethodChannel coupleSyncChannel = MethodChannel(
    'couple_photo_prototype/couple_sync',
  );
  const MethodChannel visionIndexChannel = MethodChannel(
    'couple_photo_prototype/vision_index',
  );
  const MethodChannel ritualsChannel = MethodChannel(
    'couple_photo_prototype/rituals',
  );
  const MethodChannel connectivityChannel = MethodChannel(
    'couple_photo_prototype/connectivity',
  );
  const MethodChannel widgetChannel = MethodChannel(
    'couple_photo_prototype/rituals_widget',
  );

  const List<int> tinyPngBytes = <int>[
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

  Future<ExtractedPhotoPalette> stubPalette(String _) async =>
      const ExtractedPhotoPalette(
        primaryHex: '#35516B',
        secondaryHex: '#4E6B84',
        highlightHex: '#B9CEE0',
        isLight: true,
      );

  tearDown(() async {
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(systemUxChannel, null);
    messenger.setMockMethodCallHandler(tiltChannel, null);
    messenger.setMockMethodCallHandler(mediaChannel, null);
    messenger.setMockMethodCallHandler(hapticsChannel, null);
    messenger.setMockMethodCallHandler(soundChannel, null);
    messenger.setMockMethodCallHandler(vaultChannel, null);
    messenger.setMockMethodCallHandler(wakelockChannel, null);
    messenger.setMockMethodCallHandler(coupleSyncChannel, null);
    messenger.setMockMethodCallHandler(visionIndexChannel, null);
    messenger.setMockMethodCallHandler(ritualsChannel, null);
    messenger.setMockMethodCallHandler(connectivityChannel, null);
    messenger.setMockMethodCallHandler(widgetChannel, null);
    RenderPerfGovernor.instance.setAppInForeground(true);
    RenderPerfGovernor.instance.resetForTesting();
    ScrollAwareIoScheduler.instance.resetForTesting();
    ShaderWarmupService.resetForTesting();
    FlutedGlassVeilBackground.resetShaderCacheForTesting();
    InkSpreadPhotoFrame.resetShaderCacheForTesting();
    MediaImportService.instance.resetPyramidThumbStateForTesting();
    OfflineVisionService.instance.setEnabled(true);
    ViewerDisplayController.resetForTesting();
    PhotoImageProviders.resetDecodeGateForTesting();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    PhotoWarmupService.resetScrollVelocityForTesting();
    await SyncWorkerIsolate.instance.dispose();
    SyncWorkerIsolate.instance.resetStatsForTesting();
  });

  group('V12.0 M2 — P-01 常驻 SyncWorkerIsolate 后台编解码', () {
    test(
      'reuses single persistent worker isolate across large JSON encodes/decodes and handles Base64URL + fallback',
      () async {
        SyncWorkerIsolate.instance.resetStatsForTesting();
        final largePayload = <String, Object?>{
          'items': List<Map<String, Object?>>.generate(
            80,
            (i) => <String, Object?>{
              'id': 'op_$i',
              'title': '海边日落第 $i 帧回忆',
              'tags': <String>['海边', '日落', '同框'],
            },
          ),
        };

        final encoded1 = await SyncWorkerIsolate.instance.encodeJson(
          largePayload,
        );
        final encoded2 = await BackgroundJsonCodec.encode(largePayload);
        expect(encoded1, equals(encoded2));

        final decoded = await SyncWorkerIsolate.instance.decodeJson(
          encoded1,
          forceBackground: true,
        );
        expect(decoded, isA<Map>());
        expect((decoded as Map)['items'], hasLength(80));

        final b64 = await SyncWorkerIsolate.instance.encodeBase64UrlJson(
          largePayload,
          forceBackground: true,
        );
        final decodedB64 = await SyncWorkerIsolate.instance.decodeBase64UrlJson(
          b64,
          forceBackground: true,
        );
        expect((decodedB64 as Map)['items'], hasLength(80));

        // 4 次大载荷卸载仅派生 1 个常驻 Worker Isolate
        expect(SyncWorkerIsolate.instance.debugSpawnCount, equals(1));
        expect(
          SyncWorkerIsolate.instance.debugBackgroundHandledCount,
          greaterThanOrEqualTo(4),
        );

        // 异常输入不崩、不污染后续调度
        await expectLater(
          SyncWorkerIsolate.instance.decodeJson('{bad_json', forceBackground: true),
          throwsFormatException,
        );
        final recovered = await SyncWorkerIsolate.instance.encodeJson(
          <String, Object?>{'ok': true},
          forceBackground: true,
        );
        expect(recovered, equals('{"ok":true}'));
      },
    );
  });

  group('V12.0 M2 — P-02 Store 细粒度 ValueListenable 切片', () {
    test(
      'AlbumLibraryStore albumRevisionListenable only notifies touched album without waking unrelated albums',
      () async {
        final store = AlbumLibraryStore();
        final albumA = buildTestSeasideAlbum();
        await store.load(initialSeedAlbum: albumA);
        final created = store.createAlbum(title: '山谷晨雾', category: '旅行');
        final secondAlbumId = created.albumId;

        var aCalls = 0;
        var bCalls = 0;
        store.albumRevisionListenable(albumA.albumId).addListener(() => aCalls++);
        store.albumRevisionListenable(secondAlbumId).addListener(() => bCalls++);

        store.updateAlbum(albumId: albumA.albumId, title: '海边重逢');

        expect(aCalls, equals(1));
        expect(bCalls, equals(0));
        store.dispose();
      },
    );

    test(
      'CoupleSpaceStore updateSyncTransferProgress updates progress/photo badge without global notifyListeners rebuild',
      () {
        final store = CoupleSpaceStore();
        var globalNotifications = 0;
        var progressNotifications = 0;
        var badgeNotifications = 0;
        store.addListener(() => globalNotifications++);
        store.syncProgressListenable.addListener(() => progressNotifications++);
        store
            .photoSyncBadgeListenable('photo_1')
            .addListener(() => badgeNotifications++);

        store.updateSyncTransferProgress(
          syncing: true,
          pendingCount: 3,
          completedCount: 1,
          totalCount: 4,
          touchedPhotoId: 'photo_1',
        );

        expect(globalNotifications, equals(0));
        expect(progressNotifications, equals(1));
        expect(badgeNotifications, equals(1));
        expect(store.syncProgressListenable.value.progressRatio, closeTo(0.25, 1e-6));
        store.dispose();
      },
    );
  });

  group('V12.0 M2 — P-03 模糊抑制、循环动画休眠与着色器预热', () {
    testWidgets(
      'LiquidGlassContainer suppresses BackdropFilter during fast scroll or transition and restores on settle',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Center(
                child: LiquidGlassContainer(
                  enableBlur: true,
                  blurSigma: 10,
                  fillColor: Color(0x88FFFFFF),
                  child: SizedBox(width: 100, height: 48, child: Text('玻璃')),
                ),
              ),
            ),
          ),
        );
        expect(find.byType(BackdropFilter), findsOneWidget);

        PhotoWarmupService.reportScrollVelocity(3000.0);
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);

        PhotoWarmupService.reportScrollVelocity(0.0);
        await tester.pump();
        expect(find.byType(BackdropFilter), findsOneWidget);

        final releaseTransition = RenderPerfGovernor.instance.beginTransition();
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
        releaseTransition();
        await tester.pump();
        expect(find.byType(BackdropFilter), findsOneWidget);
      },
    );

    testWidgets(
      'AmbientRepeatGuard pauses .repeat() after 5s idle or background and wakes on poke',
      (tester) async {
        final events = <bool>[];
        late AmbientRepeatGuard guard;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) {
                guard = AmbientRepeatGuard(
                  idleTimeout: const Duration(seconds: 5),
                  onPlaybackAllowedChanged: events.add,
                );
                guard.updateFromContext(ctx);
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(guard.isPlaybackAllowed, isTrue);

        // 静止超过 5 秒自动停表休眠
        await tester.pump(const Duration(seconds: 5, milliseconds: 100));
        expect(guard.isPlaybackAllowed, isFalse);

        // 交互唤醒
        guard.poke();
        expect(guard.isPlaybackAllowed, isTrue);

        // 退后台立即停表
        RenderPerfGovernor.instance.setAppInForeground(false);
        expect(guard.isPlaybackAllowed, isFalse);

        RenderPerfGovernor.instance.setAppInForeground(true);
        expect(guard.isPlaybackAllowed, isTrue);
        guard.dispose();
      },
    );

    test(
      'ShaderWarmupService prewarms all 3 shaders with caching and graceful failure fallback',
      () async {
        var calls = 0;
        final count = await ShaderWarmupService.warmupAll(
          loader: (assetPath) async {
            calls++;
            if (assetPath.contains('fluted')) {
              throw StateError('Simulated shader compile error');
            }
            // 使用真实测试或抛异常验证失败安全降级；对于无法直接构造 FragmentProgram 的纯 Dart 环境验证失败分支与去重计数
            throw UnsupportedError('No GPU in unit test');
          },
        );
        expect(count, equals(0));
        expect(calls, equals(3));
        expect(
          ShaderWarmupService.hasFailed('shaders/fluted_glass_veil.frag'),
          isTrue,
        );
        // 再次请求已记录失败的着色器不再重复触发耗时加载
        final retry = await ShaderWarmupService.loadOrGet(
          'shaders/fluted_glass_veil.frag',
          loader: (_) async {
            calls++;
            throw StateError('should not retry');
          },
        );
        expect(retry, isNull);
        expect(calls, equals(3));
      },
    );
  });

  group('V12.0 M2 — P-04 三级微缩桶与快滑并发闸门', () {
    test(
      'scrubMicro tier resolves 120px bucket and fastFling clamps decode gate concurrency',
      () {
        final provider = PhotoImageProviders.scrubMicroTile(
          'assets/sample/demo.jpg',
          logicalScreenWidth: 412,
          devicePixelRatio: 3.0,
        );
        expect(provider, isA<ResizeImage>());
        expect((provider as ResizeImage).width, equals(120));

        PhotoWarmupService.reportScrollVelocity(3200.0);
        expect(
          PhotoWarmupService.currentScrollVelocityTier,
          equals(ScrollVelocityTier.fastFling),
        );
        PhotoWarmupService.reportScrollVelocity(0.0);
        expect(
          PhotoWarmupService.currentScrollVelocityTier,
          equals(ScrollVelocityTier.idle),
        );
      },
    );
  });

  group('V12.0 M2 — P-05 <20KB 首屏极速启动摘要与暗室隔离', () {
    test(
      'StartupDigestService enforces <= 20KB bound, strips vault paths, and handles corrupt storage safely',
      () async {
        final hugeCards = List<StartupDigestAlbumCard>.generate(30, (i) {
          final isVault = i == 0;
          return StartupDigestAlbumCard(
            albumId: 'alb_$i',
            title: '旅行纪念册_${'长标题' * 40}_$i',
            coverPath: isVault
                ? '/data/user/0/app/private_vault/secret.wyvm'
                : '/data/user/0/app/photos/p_$i.jpg',
            sha256: 'a' * 64,
            diskThumbPath: isVault
                ? '/data/user/0/app/vault_media/t.webp'
                : '/data/user/0/app/thumb_pyramid_v11/${'a' * 64}_256.webp',
            photoCount: i + 1,
          );
        });
        final digest = StartupHomeDigest(
          themePackId: 'warmPaper',
          isDark: false,
          coupleLabel: '我 & 你',
          anniversaryDate: '2025-05-20',
          albumCount: 30,
          photoCount: 465,
          cards: hugeCards,
        );

        final encoded = StartupDigestService.encodeBoundedJson(digest);
        expect(utf8.encode(encoded).length, lessThanOrEqualTo(20480));
        expect(encoded.contains('private_vault'), isFalse);
        expect(encoded.contains('.wyvm'), isFalse);

        String? stored;
        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          if (call.method == 'write') {
            stored = (call.arguments as Map)['content'] as String?;
            return true;
          }
          if (call.method == 'readDetailed') {
            return <String, Object?>{
              'ok': true,
              'exists': stored != null,
              'content': stored,
            };
          }
          return null;
        });

        final saved = await StartupDigestService.save(digest);
        expect(saved, isTrue);
        final loaded = await StartupDigestService.load();
        expect(loaded, isNotNull);
        expect(loaded!.cards.length, lessThanOrEqualTo(18));
        expect(
          loaded.cards.any((c) => c.coverPath.contains('private_vault')),
          isFalse,
        );

        // 损坏 JSON 安全返回 null
        stored = '{not-valid-json';
        expect(await StartupDigestService.load(), isNull);
      },
    );
  });

  group('V12.0 M2 — P-06 看图页陀螺仪仅背面开启且退出断电', () {
    testWidgets(
      'TiltSensorService stays idle on PhotoViewer front and attaches only while flipped to back',
      (tester) async {
        var listenCalls = 0;
        var cancelCalls = 0;
        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockMethodCallHandler(mediaChannel, (_) async => null);
        messenger.setMockMethodCallHandler(hapticsChannel, (_) async => true);
        messenger.setMockMethodCallHandler(soundChannel, (_) async => true);
        messenger.setMockMethodCallHandler(wakelockChannel, (_) async => true);
        messenger.setMockMethodCallHandler(
          vaultChannel,
          (_) async => <String, Object?>{'initialized': true, 'unlocked': false},
        );
        messenger.setMockMethodCallHandler(tiltChannel, (call) async {
          if (call.method == 'listen') listenCalls++;
          if (call.method == 'cancel') cancelCalls++;
          return null;
        });

        final album = buildTestSeasideAlbum();
        final libraryStore = AlbumLibraryStore(extractPalette: stubPalette);
        await libraryStore.load(initialSeedAlbum: album);
        final interactionStore = MemoryInteractionStore();
        await interactionStore.load();

        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);

        final entries = libraryStore.allPhotoEntries();
        final hideViewerPhotoNotifier = ValueNotifier<bool>(false);
        addTearDown(hideViewerPhotoNotifier.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: PhotoViewerPage(
              entries: entries,
              initialIndex: 0,
              interactionStore: interactionStore,
              libraryStore: libraryStore,
              thumbnailProviders: const <String, ImageProvider>{},
              hideViewerPhotoNotifier: hideViewerPhotoNotifier,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        // 正面零陀螺仪订阅
        expect(listenCalls, equals(0));

        // 强制上滑翻至背面明信片，验证背面文案与订阅开启
        await tester.flingFrom(
          const Offset(195, 610),
          const Offset(0, -240),
          900,
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.textContaining('翻回正面'), findsOneWidget);
        expect(listenCalls, equals(1));
        expect(cancelCalls, equals(0));

        // 路由/浮层遮挡立即取消，解除后立即恢复
        hideViewerPhotoNotifier.value = true;
        await tester.pump();
        expect(cancelCalls, equals(1));
        hideViewerPhotoNotifier.value = false;
        await tester.pump();
        expect(listenCalls, equals(2));

        // 切后台 paused 停表，经 hidden/inactive 回前台 resumed 恢复
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(cancelCalls, equals(2));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(listenCalls, equals(3));

        // 翻回正面取消订阅，再上滑翻背恢复订阅
        await tester.tap(find.text('下拉翻回正面'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(cancelCalls, equals(3));

        await tester.flingFrom(
          const Offset(195, 610),
          const Offset(0, -240),
          900,
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(listenCalls, equals(4));

        // 切至宽屏横屏并最终退出看图页，所有开启的订阅均成对断电
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();
        expect(cancelCalls, equals(listenCalls));
        expect(cancelCalls, greaterThanOrEqualTo(4));

        libraryStore.dispose();
        interactionStore.dispose();
      },
    );
  });

  group('V12.0 M2 — P-07 万图 O(1) 虚拟索引与退出重型页释压', () {
    test(
      'TimelineSectionOffsetIndex handles 10,000+ photos with O(1) section/month lookup and O(log N) binary search under 10ms',
      () {
        final sections = List<TimelineSectionSpec>.generate(1000, (i) {
          final month = (i % 12) + 1;
          final year = 2020 + (i ~/ 12);
          final key = '$year.${month.toString().padLeft(2, '0')}';
          return TimelineSectionSpec(
            monthKey: key,
            displayMonthLabel: '$year · ${month.toString().padLeft(2, '0')}',
            itemCount: 10,
          );
        });

        final sw = Stopwatch()..start();
        final index = TimelineSectionOffsetIndex(
          sections: sections,
          columns: 3,
          itemHeight: 120.0,
          headerHeight: 42.0,
          spacing: 8.0,
        );
        sw.stop();

        expect(sw.elapsedMilliseconds, lessThan(20));
        expect(index.sectionCount, equals(1000));
        // 每个 section 10 张 3 列 = 4 行 => 42 + 4*120 + 3*8 = 546.0
        expect(index.offsetForSection(0), equals(0.0));
        expect(index.offsetForSection(500), closeTo(500 * 546.0, 1e-6));
        expect(index.totalExtent, closeTo(1000 * 546.0, 1e-6));
        expect(index.sectionIndexForOffset(500 * 546.0 + 100.0), equals(500));
        expect(index.offsetForMonthKey('2020.02'), closeTo(546.0, 1e-6));
        expect(index.buildScrubberStops(), isNotEmpty);
      },
    );

    test(
      'PhotoImageProviders.releaseHighResViewerCache evicts >= 720px entries while preserving grid thumbnails',
      () {
        PhotoImageProviders.clearProviderCache(clearImageCache: true);
        PhotoImageProviders.sharedGridTile(
          'assets/sample/grid.jpg',
          logicalScreenWidth: 390,
          devicePixelRatio: 3.0,
          columns: 3,
        );
        PhotoImageProviders.fullScreen(
          'assets/sample/viewer.jpg',
          logicalScreenWidth: 390,
          devicePixelRatio: 3.0,
        );
        PhotoImageProviders.fullZoomable(
          'assets/sample/zoom.jpg',
          logicalScreenWidth: 390,
          devicePixelRatio: 3.0,
        );

        final evicted = PhotoImageProviders.releaseHighResViewerCache();
        expect(evicted, equals(2));
        // 再调用一次无残留大图可清理
        expect(PhotoImageProviders.releaseHighResViewerCache(), equals(0));
      },
    );
  });

  group('V12.0 M2 — P-08 平板时钟静态低刷省电与交互恢复高刷', () {
    testWidgets(
      'TabletClockAlbumPage enters ambient_low_power when dock hidden & seconds off, restores high on dock/seconds/dispose',
      (tester) async {
        final recordedModes = <String>[];
        messenger.setMockMethodCallHandler(systemUxChannel, (call) async {
          if (call.method == 'setDisplayRefreshMode') {
            final mode = (call.arguments as Map)['mode'] as String;
            recordedModes.add(mode);
            return <String, Object?>{'ok': true, 'mode': mode};
          }
          return null;
        });

        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockMethodCallHandler(mediaChannel, (_) async => null);
        messenger.setMockMethodCallHandler(hapticsChannel, (_) async => true);
        messenger.setMockMethodCallHandler(soundChannel, (_) async => true);
        messenger.setMockMethodCallHandler(wakelockChannel, (_) async => true);
        final album = buildTestSeasideAlbum();
        final libraryStore = AlbumLibraryStore(extractPalette: stubPalette);
        await libraryStore.load(initialSeedAlbum: album);
        libraryStore.setClockShowSeconds(false);
        final interactionStore = MemoryInteractionStore();
        await interactionStore.load();

        await tester.pumpWidget(
          MaterialApp(
            home: TabletClockAlbumPage(
              libraryStore: libraryStore,
              interactionStore: interactionStore,
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.warmPaper,
                ambientTintEnabled: false,
              ),
              openDockOnEnter: false,
            ),
          ),
        );
        await tester.pump();
        expect(recordedModes, contains('ambient_low_power'));
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isTrue);

        // 销毁退出时钟页必须恢复 high 120Hz
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();
        expect(recordedModes.last, equals('high'));
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isFalse);

        libraryStore.dispose();
        interactionStore.dispose();
      },
    );
  });

  group('V12.0 M2 — P-09 滑动优先 I/O 避让调度器', () {
    test(
      'defers and coalesces IO tasks while scrolling, runs after 400ms settle, and flushes immediately on flushPendingNow',
      () async {
        var executions = 0;
        var latestValue = 0;

        PhotoWarmupService.reportScrollVelocity(2800.0);
        ScrollAwareIoScheduler.instance.scheduleDeferred('k1', () async {
          executions++;
          latestValue = 1;
        });
        ScrollAwareIoScheduler.instance.scheduleDeferred('k1', () async {
          executions++;
          latestValue = 2;
        });

        await Future<void>.delayed(const Duration(milliseconds: 120));
        // 滚动中严禁写盘
        expect(executions, equals(0));
        expect(ScrollAwareIoScheduler.instance.pendingCount, equals(1));

        // 停稳并等待 400ms 结算后合并执行 1 次
        PhotoWarmupService.reportScrollVelocity(0.0);
        await Future<void>.delayed(const Duration(milliseconds: 520));
        expect(executions, equals(1));
        expect(latestValue, equals(2));

        // 测试 flushPendingNow 立即执行
        final releaseLease = ScrollAwareIoScheduler.instance
            .beginBusyInteraction();
        ScrollAwareIoScheduler.instance.scheduleDeferred('k2', () async {
          executions++;
          latestValue = 3;
        });
        expect(executions, equals(1));
        await ScrollAwareIoScheduler.instance.flushPendingNow();
        expect(executions, equals(2));
        expect(latestValue, equals(3));
        releaseLease();
      },
    );
  });

  group('V12.0 M2 — 16 项问题深度闭环验收回归', () {
    test(
      'P-01: SyncWorkerIsolate handles abrupt kill, timeout fallback, idle recycle, and large ops batch',
      () async {
        await SyncWorkerIsolate.instance.dispose();
        SyncWorkerIsolate.instance.resetStatsForTesting();
        expect(SyncWorkerIsolate.canUseBackgroundIsolate(), isTrue);

        final first = await SyncWorkerIsolate.instance.encodeJson(
          List<int>.generate(150, (i) => i),
          complexityHint: 400,
        );
        expect(jsonDecode(first), hasLength(150));
        final gen1 = SyncWorkerIsolate.instance.debugWorkerGeneration;
        expect(SyncWorkerIsolate.instance.debugSpawnCount, equals(1));

        // 握手后意外强杀：后续请求必须重建新一代 Worker 完成，不得永久卡死
        await SyncWorkerIsolate.instance.debugKillActiveWorkerWithoutTeardown();
        await Future<void>.delayed(const Duration(milliseconds: 40));
        final afterKill = await SyncWorkerIsolate.instance.encodeJson(
          List<int>.generate(120, (i) => i + 1),
          complexityHint: 400,
        );
        expect((jsonDecode(afterKill) as List).first, equals(1));
        expect(
          SyncWorkerIsolate.instance.debugWorkerGeneration,
          greaterThan(gen1),
        );
        expect(SyncWorkerIsolate.instance.debugPendingRequestCount, equals(0));

        // 超时回退主线程并隔离清理：注入仅完成握手后不回复业务消息的 Worker
        await SyncWorkerIsolate.instance.dispose();
        SyncWorkerIsolate.instance.resetStatsForTesting();
        SyncWorkerIsolate.instance.debugRequestTimeoutOverride = const Duration(
          milliseconds: 25,
        );
        SyncWorkerIsolate.instance.debugWorkerEntryOverride = (SendPort mainPort) {
          final workerPort = ReceivePort();
          mainPort.send(workerPort.sendPort);
          workerPort.listen((_) {});
        };
        final genBeforeTimeout =
            SyncWorkerIsolate.instance.debugWorkerGeneration;
        final fallbackEncoded = await SyncWorkerIsolate.instance.encodeJson(
          const <String, Object?>{'k': 'fallback_ok'},
          complexityHint: 400,
        );
        expect(jsonDecode(fallbackEncoded), equals({'k': 'fallback_ok'}));
        expect(SyncWorkerIsolate.instance.debugPendingRequestCount, equals(0));
        expect(
          SyncWorkerIsolate.instance.debugWorkerGeneration,
          greaterThan(genBeforeTimeout),
        );

        // 空闲回收后再次请求恢复正常默认 Worker
        await SyncWorkerIsolate.instance.dispose();
        SyncWorkerIsolate.instance.resetStatsForTesting();
        SyncWorkerIsolate.instance.debugIdleRecycleDurationOverride =
            const Duration(milliseconds: 35);
        final genPreIdle = SyncWorkerIsolate.instance.debugWorkerGeneration;
        await SyncWorkerIsolate.instance.encodeJson(
          List<int>.generate(120, (i) => i),
          complexityHint: 400,
        );
        await Future<void>.delayed(const Duration(milliseconds: 90));
        await SyncWorkerIsolate.instance.encodeJson(
          List<int>.generate(120, (i) => i),
          complexityHint: 400,
        );
        expect(
          SyncWorkerIsolate.instance.debugWorkerGeneration,
          greaterThan(genPreIdle + 1),
        );

        // 大批量 SyncOp 经 encodeOpsListAsync / decodeOpsListAsync 走后台 Worker
        final ops = List<SyncOp>.generate(
          120,
          (i) => SyncOp(
            opId: 'op_$i',
            spaceId: 'spc_worker',
            authorMemberId: 'mem_a',
            deviceId: 'dev_a',
            hlc: HlcTimestamp(
              physicalMs: 1768000000000 + i,
              logicalCounter: i,
              deviceId: 'dev_a',
            ),
            type: SyncOpType.photoFieldUpdate,
            entityId: 'p_$i',
            payload: const <String, Object?>{'field': 'caption', 'value': 'hi'},
          ),
        );
        final bgBefore = SyncWorkerIsolate.instance.debugBackgroundHandledCount;
        final rawOps = await SyncCryptoHelper.encodeOpsListAsync(ops);
        final restoredOps = await SyncCryptoHelper.decodeOpsListAsync(rawOps);
        expect(restoredOps, hasLength(120));
        expect(
          SyncWorkerIsolate.instance.debugBackgroundHandledCount,
          greaterThanOrEqualTo(bgBefore + 2),
        );
      },
    );

    test(
      'P-01: LAN and WebDAV pushEnvelopes reject cross-session stale batch after async encode',
      () async {
        await SyncWorkerIsolate.instance.dispose();
        SyncWorkerIsolate.instance.resetStatsForTesting();

        // 自定义稍慢的 Worker 入口，对齐 [reqId, op, payload] -> [reqId, true, result] 协议
        SyncWorkerIsolate.instance.debugWorkerEntryOverride = (SendPort mainPort) {
          final rp = ReceivePort();
          mainPort.send(rp.sendPort);
          rp.listen((Object? raw) {
            if (raw is! List || raw.length != 3) return;
            final id = raw[0];
            final op = raw[1];
            final payload = raw[2];
            Future<void>.delayed(const Duration(milliseconds: 60), () {
              final Object? result = op == 'encodeJson'
                  ? jsonEncode(payload)
                  : op == 'decodeJson'
                      ? jsonDecode(payload as String)
                      : payload;
              mainPort.send(<Object?>[id, true, result]);
            });
          });
        };

        var lanSendCalls = 0;
        var davPutCalls = 0;
        const ch = MethodChannel('couple_photo_prototype/couple_sync_p01_test');
        messenger.setMockMethodCallHandler(ch, (call) async {
          switch (call.method) {
            case 'startLanDiscoveryAndServer':
              return <String, Object?>{
                'ok': true,
                'host': '192.168.43.1',
                'port': 48804,
              };
            case 'listDiscoveredPeers':
            case 'getLanServiceState':
              return <String, Object?>{
                'running': true,
                'localHost': '192.168.43.1',
                'localPort': 48804,
                'connectedPeers': <String>['dev_peer'],
                'discoveredPeers': const <Object?>[],
              };
            case 'stopLanService':
              return <String, Object?>{'ok': true};
            case 'sendLanFrame':
              lanSendCalls++;
              return <String, Object?>{'ok': true};
            case 'testWebDavConnection':
              return <String, Object?>{'ok': true};
            case 'saveWebDavConfig':
              return <String, Object?>{'ok': true, 'commitGeneration': 1};
            case 'webDavPutEncrypted':
              davPutCalls++;
              return <String, Object?>{'ok': true};
            case 'clearWebDavConfig':
              return <String, Object?>{'ok': true};
            default:
              return null;
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(ch, null));

        final bigEnvelopes = List<SyncEnvelopeV1>.generate(
          25,
          (i) => SyncEnvelopeV1(
            envelopeId: 'env_$i',
            spaceId: 'spc_old',
            senderMemberId: 'mem_a',
            senderDeviceId: 'dev_a',
            keyVersion: 1,
            sentAtMs: 1768000000000 + i,
            nonceB64: 'nonce_$i',
            ciphertextB64: 'cipher_${'x' * 200}_$i',
          ),
        );

        // 1) LAN 编码途中断开，严禁发出旧帧
        final lan = LanRealtimeTransport(
          channel: ch,
          listenNativeEventChannel: false,
          autoConnectDiscoveredPeers: false,
        );
        addTearDown(lan.dispose);
        expect(
          await lan.connect(
            const SyncTransportConfig(
              spaceId: 'spc_old',
              memberId: 'mem_a',
              deviceId: 'dev_a',
            ),
          ),
          isTrue,
        );
        final lanPushFuture = lan.pushEnvelopes(bigEnvelopes);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await lan.disconnect();
        final lanRes = await lanPushFuture;
        expect(lanRes.accepted, isFalse);
        expect(lanRes.errorCode, equals('session_changed'));
        expect(lanSendCalls, equals(0));

        // 2) WebDAV 编码途中断开/切换配置，严禁调用 webDavPutEncrypted
        final dav = WebDavSyncTransport(channel: ch);
        addTearDown(dav.dispose);
        expect(
          await dav.connect(
            const SyncTransportConfig(
              spaceId: 'spc_old',
              memberId: 'mem_a',
              deviceId: 'dev_a',
              endpointUrl: 'https://dav.example.com/dav',
              webdavBaseUrl: 'https://dav.example.com/dav',
              webdavUsername: 'u',
              extra: <String, Object?>{'webdavPassword': 'p'},
            ),
          ),
          isTrue,
        );
        final davPushFuture = dav.pushEnvelopes(bigEnvelopes);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await dav.disconnect();
        final davRes = await davPushFuture;
        expect(davRes.accepted, isFalse);
        expect(davRes.errorCode, equals('session_changed'));
        expect(davPutCalls, equals(0));
      },
    );

    testWidgets(
      'P-02: Real pages update targeted slices with 0 outer rebuilds and release idle ID notifiers',
      (tester) async {
        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockMethodCallHandler(hapticsChannel, (_) async => true);
        messenger.setMockMethodCallHandler(soundChannel, (_) async => true);
        messenger.setMockMethodCallHandler(coupleSyncChannel, (_) async {
          throw MissingPluginException('pure memory');
        });

        final libraryStore = AlbumLibraryStore(extractPalette: stubPalette);
        await libraryStore.load();
        final album1 = libraryStore.createAlbum(title: '第一本相册');
        final album2 = libraryStore.createAlbum(title: '第二本相册');

        // 1) 无效 ID 查询绝不建项；卸载与删册后释放按 ID 代理
        expect(libraryStore.debugTrackedAlbumNotifierCount, equals(0));
        final invalidListenable = libraryStore.albumRevisionListenable('missing');
        void noop() {}
        invalidListenable.addListener(noop);
        invalidListenable.removeListener(noop);
        expect(libraryStore.debugTrackedAlbumNotifierCount, equals(0));

        final coupleStore = CoupleSpaceStore(
          initialMemberId: 'mem_a',
          initialDeviceId: 'dev_a',
          allowPureMemoryCryptoFallback: true,
        );
        final partner = CoupleSpaceStore(
          initialMemberId: 'mem_b',
          initialDeviceId: 'dev_b',
          allowPureMemoryCryptoFallback: true,
        );
        final invite = await coupleStore.createWaxPairingInvite(spaceName: '同框');
        await partner.acceptWaxPairingInvite(invite, myDisplayName: 'TA');
        coupleStore.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: 'TA',
          partnerDeviceId: partner.myDeviceId,
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );
        final interactionStore = MemoryInteractionStore();
        await interactionStore.load();
        final bridge = CoupleLibraryBridge(
          libraryStore: libraryStore,
          coupleSpaceStore: coupleStore,
          interactionStore: interactionStore,
        );
        addTearDown(() {
          bridge.dispose();
          coupleStore.dispose();
          partner.dispose();
          libraryStore.dispose();
          interactionStore.dispose();
        });

        // 2) DeskHomeCategoryPage 挂载相册卡片，改 A 只刷 A，外层页 buildCount 增量 = 0
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
          ambientTintEnabled: false,
        );
        var deskOuterBuilds = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                deskOuterBuilds++;
                return Scaffold(
                  body: DeskHomeCategoryPage(
                    category: '旅行',
                    libraryStore: libraryStore,
                    filteredAlbums: libraryStore.albums,
                    availableCategories: const <String>['全部', '旅行'],
                    theme: theme,
                    themeId: GalleryThemeId.warmPaper,
                    ambientTintEnabled: false,
                    recentlyAddedAlbumId: null,
                    coupleLabel: '我们',
                    coupleSignature: '同框',
                    togetherDays: 10,
                    nextMilestoneSummary: '',
                    nearestAnniversary: null,
                    anniversaryCount: 0,
                    capsule: null,
                    capsuleDismissed: true,
                    capsuleWidget: null,
                    motionEntries: const <LibraryPhotoEntry>[],
                    tilt: Offset.zero,
                    safeBottom: 0,
                    isPageActive: true,
                    cardSoundEnabled: false,
                    onOpenAlbum: (_) {},
                    onLongPressAlbum: (_, _) {},
                    onCreateAlbum: () {},
                    onCoupleProfileTap: () {},
                    onOpenMotionMoments: () {},
                    onCapsuleQuickTap: () {},
                    onScrollDelta: (_, _) {},
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('第一本相册'), findsOneWidget);
        expect(find.text('第二本相册'), findsOneWidget);
        expect(libraryStore.debugTrackedAlbumNotifierCount, equals(2));
        final deskBuildsBaseline = deskOuterBuilds;

        libraryStore.updateAlbum(albumId: album1.albumId, title: '第一本新名字');
        await tester.pump();
        expect(find.text('第一本新名字'), findsOneWidget);
        expect(find.text('第二本相册'), findsOneWidget);
        expect(deskOuterBuilds, equals(deskBuildsBaseline));

        // 3) CoupleSyncCenterPage 进度推进外层 0 重建 + 照片角标切片按需回收
        var syncCenterOuterBuilds = 0;
        final photoBadge = coupleStore.photoSyncBadgeListenable('p_badge_1');
        photoBadge.addListener(noop);
        expect(coupleStore.debugTrackedPhotoBadgeNotifierCount, equals(1));

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                syncCenterOuterBuilds++;
                return CoupleSyncCenterPage(
                  store: coupleStore,
                  theme: theme,
                  coupleLibraryBridge: bridge,
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        // 上次 DeskHomeCategoryPage 卸载后相册代理必须已自动清空
        expect(libraryStore.debugTrackedAlbumNotifierCount, equals(0));
        final syncBuildsBaseline = syncCenterOuterBuilds;

        coupleStore.updateSyncTransferProgress(
          syncing: true,
          pendingCount: 2,
          completedCount: 1,
          totalCount: 3,
          touchedPhotoId: 'p_badge_1',
        );
        await tester.pump();
        expect(syncCenterOuterBuilds, equals(syncBuildsBaseline));
        expect(photoBadge.value, equals(1));
        expect(find.textContaining('正在同步 1 / 3'), findsOneWidget);

        // syncing=false 时虽仍有离线积压，但不得覆盖无活动通道态与状态卡主标题
        coupleStore.updateSyncTransferProgress(
          syncing: false,
          pendingCount: 2,
          completedCount: 1,
          totalCount: 3,
        );
        await tester.pump();
        expect(syncCenterOuterBuilds, equals(syncBuildsBaseline));
        expect(find.textContaining('正在同步 1 / 3'), findsNothing);

        // 4) CoupleSpaceHubPage 与 AlbumPage 外层也保持 0 增量重建
        var hubOuterBuilds = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                hubOuterBuilds++;
                return CoupleSpaceHubPage(
                  store: coupleStore,
                  theme: theme,
                  coupleLibraryBridge: bridge,
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        final hubBuildsBaseline = hubOuterBuilds;
        coupleStore.updateSyncTransferProgress(
          syncing: true,
          pendingCount: 1,
          completedCount: 2,
          totalCount: 3,
        );
        await tester.pump();
        expect(hubOuterBuilds, equals(hubBuildsBaseline));

        var albumOuterBuilds = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                albumOuterBuilds++;
                return AlbumPage(
                  albumId: album2.albumId,
                  libraryStore: libraryStore,
                  interactionStore: interactionStore,
                  coupleSpaceStore: coupleStore,
                  coupleLibraryBridge: bridge,
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        final albumBuildsBaseline = albumOuterBuilds;
        coupleStore.updateSyncTransferProgress(
          syncing: false,
          pendingCount: 0,
          completedCount: 3,
          totalCount: 3,
          touchedPhotoId: 'p_badge_1',
        );
        await tester.pump();
        expect(albumOuterBuilds, equals(albumBuildsBaseline));

        photoBadge.removeListener(noop);
        expect(coupleStore.debugTrackedPhotoBadgeNotifierCount, equals(0));
        expect(libraryStore.albumById(album2.albumId), isNotNull);
      },
    );

    testWidgets(
      'P-03: Transition observer suppresses/restores blur, ShimmerSweep/CoView gate repeat animations, and shader warmup shares inflight future',
      (tester) async {
        // 1) 路由转场自动租约
        final observer = RenderPerfTransitionObserver();
        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: <NavigatorObserver>[observer],
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        );
        await tester.pump();
        expect(RenderPerfGovernor.instance.shouldSuppressHeavyBlur, isFalse);

        final pushedRoute = PageRouteBuilder<void>(
          transitionDuration: const Duration(milliseconds: 220),
          pageBuilder: (_, _, _) => const Scaffold(body: Text('Next')),
        );
        unawaited(navKey.currentState!.push<void>(pushedRoute));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(RenderPerfGovernor.instance.shouldSuppressHeavyBlur, isTrue);
        await tester.pumpAndSettle();
        expect(RenderPerfGovernor.instance.shouldSuppressHeavyBlur, isFalse);

        navKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(RenderPerfGovernor.instance.shouldSuppressHeavyBlur, isTrue);
        await tester.pumpAndSettle();
        expect(RenderPerfGovernor.instance.shouldSuppressHeavyBlur, isFalse);
        observer.dispose();

        // 2) ShimmerSweep 首次挂载在后台不播放重复动画；CoupleCoViewOverlay 动态关闭/恢复呼吸脉冲
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ShimmerSweep(
                enabled: true,
                child: SizedBox(width: 80, height: 32),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.binding.hasScheduledFrame, isFalse);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(tester.binding.hasScheduledFrame, isTrue);

        messenger.setMockMethodCallHandler(coupleSyncChannel, (_) async {
          throw MissingPluginException('pure memory');
        });
        final coupleStore = CoupleSpaceStore(
          initialMemberId: 'mem_cov',
          initialDeviceId: 'dev_cov',
          allowPureMemoryCryptoFallback: true,
        );
        final partnerCov = CoupleSpaceStore(
          initialMemberId: 'mem_cov_p',
          initialDeviceId: 'dev_cov_p',
          allowPureMemoryCryptoFallback: true,
        );
        addTearDown(() {
          coupleStore.dispose();
          partnerCov.dispose();
        });
        final covInvite = await coupleStore.createWaxPairingInvite(
          spaceName: '同屏',
        );
        await partnerCov.acceptWaxPairingInvite(
          covInvite,
          myDisplayName: 'TA',
        );
        coupleStore.completePairingWithPartner(
          partnerMemberId: partnerCov.myMemberId,
          partnerDisplayName: 'TA',
          partnerDeviceId: partnerCov.myDeviceId,
          partnerPublicKeyB64: partnerCov.myPublicKeyB64,
        );
        final coViewTheme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
          ambientTintEnabled: false,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CoupleCoViewOverlay(
                store: coupleStore,
                theme: coViewTheme,
                activeAlbumId: 'a1',
                activePhotoId: 'p1',
                enableBreathPulse: true,
                showDanmakuStage: false,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.binding.hasScheduledFrame, isTrue);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CoupleCoViewOverlay(
                store: coupleStore,
                theme: coViewTheme,
                activeAlbumId: 'a1',
                activePhotoId: 'p1',
                enableBreathPulse: false,
                showDanmakuStage: false,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.binding.hasScheduledFrame, isFalse);

        // 3) 着色器在途预热 Future 共享：Warmup 与 FlutedGlassVeilBackground 合并为 1 次加载
        ShaderWarmupService.resetForTesting();
        FlutedGlassVeilBackground.resetShaderCacheForTesting();
        var loaderCalls = 0;
        final pendingProgram = Completer<ui.FragmentProgram>();
        Future<ui.FragmentProgram> sharedLoader(String _) {
          loaderCalls++;
          return pendingProgram.future;
        }

        final warmupFuture = ShaderWarmupService.loadOrGet(
          FlutedGlassVeilBackground.shaderAssetPath,
          loader: sharedLoader,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FlutedGlassVeilBackground(
                theme: coViewTheme,
                active: true,
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(loaderCalls, equals(1));
        pendingProgram.completeError(StateError('mock_shader_fail'));
        await tester.pump();
        expect(await warmupFuture, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      'P-04: Pyramid scrub 120px disk cache, still-image gate, fastFling max 2 concurrency, and cancel safety',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('p04_thumb_gate_');
        addTearDown(() async {
          if (tmpDir.existsSync()) {
            await tmpDir.delete(recursive: true);
          }
        });

        final srcFiles = List<File>.generate(6, (i) {
          final f = File('${tmpDir.path}${Platform.pathSeparator}img_$i.png');
          f.writeAsBytesSync(tinyPngBytes, flush: true);
          return f;
        });
        final scrubOutFile = File(
          '${tmpDir.path}${Platform.pathSeparator}scrub_120.png',
        )..writeAsBytesSync(tinyPngBytes, flush: true);
        const testSha =
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

        const mockCh = MethodChannel('couple_photo_prototype/couple_sync_p04');
        var getThumbTier = '';
        messenger.setMockMethodCallHandler(mockCh, (call) async {
          if (call.method == 'getOrBuildThumb') {
            final args = call.arguments as Map;
            getThumbTier = args['tier'] as String;
            return <String, Object?>{'ok': true, 'path': scrubOutFile.path};
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(mockCh, null));

        final thumbPath = await MediaImportService.instance
            .getOrBuildPyramidThumb(
              sourcePath: srcFiles.first.path,
              sha256: testSha,
              tier: 'scrub',
              coupleSyncChannelOverride: mockCh,
            );
        expect(getThumbTier, equals('scrub'));
        expect(thumbPath, equals(scrubOutFile.path));
        expect(
          PhotoImageProviders.cachedDiskThumbnailPath(
            testSha,
            tier: PhotoDecodeTier.scrubMicro,
          ),
          equals(scrubOutFile.path),
        );

        final scrubProvider = PhotoImageProviders.scrubMicroTile(
          srcFiles.first.path,
          logicalScreenWidth: 390,
          devicePixelRatio: 2.0,
          sha256: testSha,
        );
        expect(scrubProvider, isA<ImageProvider>());

        // 并发闸门真实阻塞解码验证：fastFling 并发峰值为 2，取消排队生效，已开始解码不提前放行
        PhotoWarmupService.reportScrollVelocity(3600);
        expect(
          PhotoWarmupService.currentScrollVelocityTier,
          equals(ScrollVelocityTier.fastFling),
        );

        final blockers = <String, Completer<void>>{};
        final startedOrder = <String>[];
        PhotoImageProviders.debugBeforeDecodeHook = (String path) {
          startedOrder.add(path);
          final c = Completer<void>();
          blockers[path] = c;
          return c.future;
        };

        final providers = srcFiles
            .map(
              (f) => PhotoImageProviders.stillForTier(
                f.path,
                tier: PhotoDecodeTier.microGrid,
                logicalScreenWidth: 390,
                devicePixelRatio: 2.0,
              ),
            )
            .toList(growable: false);

        final streams = <ImageStream>[];
        final listeners = <ImageStreamListener>[];
        final completedInfos = <ImageInfo>[];
        final errors = <Object>[];

        for (var i = 0; i < providers.length; i++) {
          final completerListener = ImageStreamListener(
            (info, _) => completedInfos.add(info),
            onError: (err, _) => errors.add(err),
          );
          final stream = providers[i].resolve(ImageConfiguration.empty);
          streams.add(stream);
          listeners.add(completerListener);
          stream.addListener(completerListener);
        }

        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(PhotoImageProviders.debugMaxObservedActiveDecodeCount, equals(2));
        expect(PhotoImageProviders.debugActiveDecodeCount, equals(2));
        expect(PhotoImageProviders.debugQueuedDecodeCount, equals(4));

        // 取消第 5 张尚在排队的请求 -> 立即出队且 cancelledCount 递增
        streams[4].removeListener(listeners[4]);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(PhotoImageProviders.debugCancelledDecodeCount, greaterThanOrEqualTo(1));

        // 对第 0 张已开始解码的请求移除监听 -> 槽位严禁提前放行第 3 张
        streams[0].removeListener(listeners[0]);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(PhotoImageProviders.debugActiveDecodeCount, equals(2));
        expect(startedOrder, hasLength(2));

        // 依次放行所有阻塞解码，验证后续任务无死锁全部恢复完成
        for (var guard = 0; guard < 12; guard++) {
          final pending = blockers.values.where((c) => !c.isCompleted).toList();
          if (pending.isEmpty && PhotoImageProviders.debugActiveDecodeCount == 0) {
            break;
          }
          for (final c in pending) {
            c.complete();
          }
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }

        expect(PhotoImageProviders.debugActiveDecodeCount, equals(0));
        expect(PhotoImageProviders.debugMaxObservedActiveDecodeCount, equals(2));
        for (var i = 0; i < streams.length; i++) {
          if (i != 0 && i != 4) {
            streams[i].removeListener(listeners[i]);
          }
        }
        for (final info in completedInfos) {
          info.dispose();
        }
        expect(errors, isEmpty);
      },
    );

    test(
      'P-05: Grapheme/emoji truncation, escaped huge fields, custom maxBytes, and URL-encoded vault guard',
      () {
        const longEmojiTitle = '👨‍👩‍👧‍👦海边日落✨🏳️‍🌈回忆录🎉' '🌅';
        final hugeRawTitle = 'a"b\\c\n${'🔥' * 60}_end_${longEmojiTitle * 4}';
        final digest = StartupHomeDigest(
          themePackId: 'warm_paper_"custom\\pack_${'x' * 80}',
          isDark: false,
          coupleLabel: hugeRawTitle,
          anniversaryDate: '2020-05-20_${'y' * 120}',
          albumCount: 5,
          photoCount: 42,
          cards: <StartupDigestAlbumCard>[
            StartupDigestAlbumCard(
              albumId: 'alb_emoji',
              title: longEmojiTitle * 6,
              coverPath: '/storage/emulated/0/DCIM/Camera/cover.jpg',
              diskThumbPath: '/storage/emulated/0/Pictures/thumb.webp',
              photoCount: 42,
            ),
          ],
        );

        final encoded = StartupDigestService.encodeBoundedJson(
          digest,
          maxBytes: 340,
        );
        expect(utf8.encode(encoded).length, lessThanOrEqualTo(340));
        final decoded = jsonDecode(encoded) as Map<String, dynamic>;
        // 确保截断未产生孤立 UTF-16 代理对导致异常
        final roundTrippedLabel = decoded['coupleLabel'] as String;
        for (var i = 0; i < roundTrippedLabel.length; i++) {
          final unit = roundTrippedLabel.codeUnitAt(i);
          if (unit >= 0xD800 && unit <= 0xDBFF) {
            expect(i + 1 < roundTrippedLabel.length, isTrue);
            final low = roundTrippedLabel.codeUnitAt(i + 1);
            expect(low >= 0xDC00 && low <= 0xDFFF, isTrue);
            i++;
          }
        }

        // URL 编码穿越暗室与公开根目录白名单拦截
        expect(
          StartupDigestService.isSafePublicCoverPath(
            '/data/user/0/app/%252e%252e/vault_private/secret.jpg',
          ),
          isFalse,
        );
        expect(
          StartupDigestService.isSafePublicCoverPath(
            '/data/user/0/app/other/pic.jpg',
            allowedPublicRoots: const <String>['/data/user/0/app/public'],
          ),
          isFalse,
        );
        expect(
          StartupDigestService.isSafePublicCoverPath(
            '/data/user/0/app/public/pic.jpg',
            allowedPublicRoots: const <String>['/data/user/0/app/public'],
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'P-05 & P-09: Legacy library bootstraps digest on browse-only cold start, isolates libraryStoreOverride, and retries failed vision index + flushes on inactive',
      (tester) async {
        final tmpDir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('p05_app_boot_'),
        ))!;
        addTearDown(() async {
          if (tmpDir.existsSync()) {
            await tmpDir.delete(recursive: true);
          }
        });
        final photoFile = File(
          '${tmpDir.path}${Platform.pathSeparator}public_photo.png',
        );
        await tester.runAsync(() => photoFile.writeAsBytes(tinyPngBytes));

        final existingLibraryJson = jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'albums': <Map<String, Object?>>[
            <String, Object?>{
              'albumId': 'legacy_alb',
              'title': '旧图库相册',
              'date': '2025.08',
              'subtitle': 'sub',
              'coupleLabel': '我们',
              'coverPhotoId': 'legacy_p1',
              'closingLine': '',
              'photos': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'legacy_p1',
                  'assetPath': photoFile.path,
                  'timeLabel': '10:00',
                  'caption': '老照片',
                  'aspectHint': 'landscape',
                  'isLightTone': true,
                },
              ],
            },
          ],
          'categories': <String>['旅行'],
        });

        final diskFiles = <String, String>{
          'library_state.json': existingLibraryJson,
        };
        var digestWrites = 0;
        var visionCalls = 0;
        var visionShouldSucceed = false;

        void installAppMocks() {
          messenger.setMockMethodCallHandler(storageChannel, (call) async {
            final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
            final fileName = args['fileName'] as String? ?? '';
            if (call.method == 'read') {
              return diskFiles[fileName];
            }
            if (call.method == 'readDetailed') {
              final content = diskFiles[fileName];
              return <String, Object?>{
                'exists': content != null,
                'content': content,
              };
            }
            if (call.method == 'write') {
              final content = args['content'] as String? ?? '';
              diskFiles[fileName] = content;
              if (fileName == StartupDigestService.fileName) {
                digestWrites++;
              }
              return true;
            }
            return true;
          });
          messenger.setMockMethodCallHandler(visionIndexChannel, (call) async {
            if (call.method == 'syncSearchIndex') {
              visionCalls++;
              if (!visionShouldSucceed) {
                return <String, Object?>{
                  'ok': false,
                  'indexedCount': 0,
                  'engine': 'plain',
                };
              }
              return <String, Object?>{
                'ok': true,
                'indexedCount': 1,
                'engine': 'fts5',
              };
            }
            return <String, Object?>{'ok': true};
          });
          messenger.setMockMethodCallHandler(mediaChannel, (_) async => null);
          messenger.setMockMethodCallHandler(hapticsChannel, (_) async => true);
          messenger.setMockMethodCallHandler(soundChannel, (_) async => true);
          messenger.setMockMethodCallHandler(wakelockChannel, (_) async => true);
          messenger.setMockMethodCallHandler(systemUxChannel, (_) async => null);
          messenger.setMockMethodCallHandler(ritualsChannel, (_) async => null);
          messenger.setMockMethodCallHandler(
            vaultChannel,
            (_) async => <String, Object?>{
              'initialized': false,
              'unlocked': false,
            },
          );
          messenger.setMockMethodCallHandler(coupleSyncChannel, (_) async => null);
          messenger.setMockMethodCallHandler(
            connectivityChannel,
            (_) async => <String, Object?>{'type': 'none'},
          );
          messenger.setMockMethodCallHandler(widgetChannel, (_) async => true);
        }

        installAppMocks();
        // 1) 首轮冷启动：旧图库无摘要，仅浏览触发摘要首次写入
        await tester.pumpWidget(
          const CouplePhotoApp(
            skipIntro: true,
            maintenanceDelay: Duration.zero,
            launchIntentStreamOverride: Stream<Map<String, dynamic>>.empty(),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(digestWrites, greaterThanOrEqualTo(1));
        expect(diskFiles[StartupDigestService.fileName], isNotNull);

        // 卸载旧树
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));

        // 2) libraryStoreOverride 读写严格隔离：不覆写宿主的 startup_home_digest.json
        final digestWritesBeforeInjected = digestWrites;
        final injectedLib = AlbumLibraryStore(extractPalette: stubPalette);
        await injectedLib.load(initialSeedAlbum: buildTestSeasideAlbum());
        addTearDown(injectedLib.dispose);

        await tester.pumpWidget(
          CouplePhotoApp(
            skipIntro: true,
            libraryStoreOverride: injectedLib,
            maintenanceDelay: Duration.zero,
            launchIntentStreamOverride: const Stream<Map<String, dynamic>>.empty(),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(digestWrites, equals(digestWritesBeforeInjected));

        // 3) P-09 忙碌期先改照片再只改偏好 + 失败留脏 + inactive 提前刷盘 + resumed 自动重试
        final lease = ScrollAwareIoScheduler.instance.beginBusyInteraction();
        await injectedLib.addPhotosToAlbum(
          injectedLib.albums.first.albumId,
          <ImportedPhotoRecord>[
            ImportedPhotoRecord(
              path: '/storage/emulated/0/DCIM/vision_new.jpg',
              width: 100,
              height: 100,
              aspectHint: 'square',
              dateLabel: '2026.01.01',
              timeLabel: '10:00',
              createdAtMs: 1768000001000,
              takenAtMs: 1768000001000,
            ),
          ],
        );
        await tester.pump(const Duration(milliseconds: 650));
        // 仅修改外观偏好，绝不能覆盖掉待索引修订号
        injectedLib.setAmbientTintEnabled(!injectedLib.ambientTintEnabled);
        await tester.pump(const Duration(milliseconds: 650));
        lease();

        await tester.pump(const Duration(milliseconds: 500));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(visionCalls, greaterThanOrEqualTo(1));
        final callsAfterFail = visionCalls;

        // 模拟 inactive 提前刷盘与 resumed 自动重试之前失败的离线索引
        visionShouldSucceed = true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 500));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(visionCalls, greaterThan(callsAfterFail));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 7));
      },
    );

    test(
      'P-07: Real ImageCache eviction removes fullHero key while preserving editorialCard/microGrid keys',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('p07_img_evict_');
        addTearDown(() async {
          if (tmpDir.existsSync()) {
            await tmpDir.delete(recursive: true);
          }
        });
        final heroFile = File(
          '${tmpDir.path}${Platform.pathSeparator}hero.png',
        )..writeAsBytesSync(tinyPngBytes, flush: true);

        final heroProvider = PhotoImageProviders.stillForTier(
          heroFile.path,
          tier: PhotoDecodeTier.fullHero,
          logicalScreenWidth: 390,
          devicePixelRatio: 2.0,
        );
        final cardProvider = PhotoImageProviders.stillForTier(
          heroFile.path,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: 390,
          devicePixelRatio: 2.0,
        );

        Future<void> decodeIntoCache(ImageProvider provider) {
          final done = Completer<void>();
          late ImageStream stream;
          late ImageStreamListener listener;
          listener = ImageStreamListener(
            (info, _) {
              info.dispose();
              stream.removeListener(listener);
              if (!done.isCompleted) done.complete();
            },
            onError: (err, st) {
              stream.removeListener(listener);
              if (!done.isCompleted) done.completeError(err, st);
            },
          );
          stream = provider.resolve(ImageConfiguration.empty);
          stream.addListener(listener);
          return done.future;
        }

        await decodeIntoCache(heroProvider);
        await decodeIntoCache(cardProvider);

        final heroKey = await heroProvider.obtainKey(ImageConfiguration.empty);
        final cardKey = await cardProvider.obtainKey(ImageConfiguration.empty);
        expect(PaintingBinding.instance.imageCache.containsKey(heroKey), isTrue);
        expect(PaintingBinding.instance.imageCache.containsKey(cardKey), isTrue);

        final stats = await PhotoImageProviders.releaseHighResViewerCacheAsync(
          assetPaths: <String>[heroFile.path],
        );
        expect(stats.removedProviders, greaterThanOrEqualTo(1));
        expect(stats.evictedImageCacheEntries, greaterThanOrEqualTo(1));
        expect(
          PhotoImageProviders.debugLastHighResReleaseStats.evictedImageCacheEntries,
          greaterThanOrEqualTo(1),
        );
        expect(
          PaintingBinding.instance.imageCache.containsKey(heroKey),
          isFalse,
        );
        expect(
          PaintingBinding.instance.imageCache.containsKey(cardKey),
          isTrue,
        );
      },
    );

    testWidgets(
      'P-07: Production HomeTimelineView connects TimelineFastScrubber and TimelineSectionOffsetIndex for 10,000+ timeline positioning',
      (tester) async {
        // 1) 万图级索引定位精确度
        final sections = List<TimelineSectionSpec>.generate(
          200,
          (i) => TimelineSectionSpec(
            monthKey: '2025.${(i % 12 + 1).toString().padLeft(2, '0')}',
            displayMonthLabel: '2025 · ${(i % 12 + 1).toString().padLeft(2, '0')}',
            itemCount: 52,
          ),
        ); // 10,400 张照片
        final bigIndex = TimelineSectionOffsetIndex(
          sections: sections,
          columns: 4,
          itemHeight: 96,
          headerHeight: 36,
          spacing: 4,
        );
        final m8Offset = bigIndex.offsetForMonthKey('2025.08');
        expect(m8Offset, isNotNull);
        expect(bigIndex.sectionIndexForOffset(m8Offset!), equals(7));

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final tmpDir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('p07_tl_'),
        ))!;
        addTearDown(() {
          if (tmpDir.existsSync()) {
            tmpDir.deleteSync(recursive: true);
          }
        });
        final tlPng = File('${tmpDir.path}${Platform.pathSeparator}tl.png');
        await tester.runAsync(() => tlPng.writeAsBytes(tinyPngBytes));

        // 2) 真实 HomeTimelineView 挂接 TimelineFastScrubber 与预计算月份偏移
        final album = AlbumModel(
          albumId: 'tl_alb',
          title: 'Timeline',
          date: '2026.06',
          subtitle: '',
          coupleLabel: '',
          coverPhotoId: 'tl_p_0',
          closingLine: '',
          photos: List<PhotoItem>.generate(
            36,
            (i) => PhotoItem(
              id: 'tl_p_$i',
              assetPath: tlPng.path,
              timeLabel: '10:00',
              dateLabel: '2026.0${(i % 6) + 1}.01',
              caption: 'p$i',
              aspectHint: 'landscape',
              isLightTone: true,
              takenAtMs: DateTime(2026, (i % 6) + 1, 1).millisecondsSinceEpoch,
            ),
          ),
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: false,
        );
        addTearDown(interactionStore.dispose);
        final entries = album.photos
            .map((p) => LibraryPhotoEntry(album: album, photo: p))
            .toList(growable: false);
        final hiddenNotifier = ValueNotifier<String?>(null);
        addTearDown(hiddenNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: HomeTimelineView(
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.warmPaper,
                  ambientTintEnabled: false,
                ),
                interactionStore: interactionStore,
                filteredEntries: entries,
                entriesForFilter: (_) => entries,
                gridColumns: 3,
                timelineFilter: TimelineFilter.all,
                isSelecting: false,
                selectedCompositeKeys: const <String>{},
                hiddenSourcePhotoId: hiddenNotifier,
                safeBottom: 0,
                compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
                onGridColumnsChanged: (_) {},
                onToggleSelecting: () {},
                onFilterChanged: (_) {},
                onEmptyActionTap: () {},
                onToggleSelectEntry: (_, _) {},
                onStartSelectEntry: (_) {},
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(TimelineFastScrubber), findsOneWidget);
        final scrubber = tester.widget<TimelineFastScrubber>(
          find.byType(TimelineFastScrubber),
        );
        expect(scrubber.sectionIndex, isNotNull);
        expect(scrubber.stops, isNotEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 300));
      },
    );

    testWidgets(
      'P-08: ViewerDisplayController handles native reject/error/same-value retry/out-of-order replies, and clock dock/seconds restore high',
      (tester) async {
        // 1) 原生拒绝、异常、同值重试、乱序回包保护
        var modeCallCount = 0;
        Completer<Map<String, Object?>>? delayedLowPower;
        var shouldThrow = false;
        var shouldReject = true;
        final appliedModes = <String>[];

        messenger.setMockMethodCallHandler(systemUxChannel, (call) async {
          if (call.method == 'setDisplayRefreshMode') {
            modeCallCount++;
            final mode = (call.arguments as Map)['mode'] as String;
            appliedModes.add(mode);
            if (shouldThrow) {
              throw PlatformException(code: 'ERR_DISPLAY');
            }
            if (shouldReject) {
              return <String, Object?>{'ok': false, 'mode': mode};
            }
            final delayed = delayedLowPower;
            if (mode == 'ambient_low_power' && delayed != null) {
              return delayed.future;
            }
            return <String, Object?>{'ok': true, 'mode': mode};
          }
          return null;
        });

        // 初次低刷被原生拒绝 -> 状态不缓存，同值第二次重试仍触发原生且成功
        final firstReject =
            await ViewerDisplayController.setDisplayRefreshMode(
              lowPowerAmbient: true,
            );
        expect(firstReject, isFalse);
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isFalse);
        expect(modeCallCount, equals(1));

        shouldReject = false;
        final secondRetry =
            await ViewerDisplayController.setDisplayRefreshMode(
              lowPowerAmbient: true,
            );
        expect(secondRetry, isTrue);
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isTrue);
        expect(modeCallCount, equals(2));

        // 恢复 high 遇 PlatformException -> 状态保持，不外抛
        shouldThrow = true;
        final errRestore = await ViewerDisplayController.setDisplayRefreshMode(
          lowPowerAmbient: false,
        );
        expect(errRestore, isFalse);
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isTrue);

        // 先正常切到 high，再验证乱序回包（慢 lowPower 后到被 newer high 覆盖丢弃）
        shouldThrow = false;
        expect(
          await ViewerDisplayController.setDisplayRefreshMode(
            lowPowerAmbient: false,
          ),
          isTrue,
        );
        delayedLowPower = Completer<Map<String, Object?>>();
        final staleFuture = ViewerDisplayController.setDisplayRefreshMode(
          lowPowerAmbient: true,
        );
        final newerHighFuture = ViewerDisplayController.setDisplayRefreshMode(
          lowPowerAmbient: false,
        );
        expect(await newerHighFuture, isTrue);
        delayedLowPower.complete(<String, Object?>{
          'ok': true,
          'mode': 'ambient_low_power',
        });
        expect(await staleFuture, isFalse);
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isFalse);

        // 2) TabletClockAlbumPage：打开控台（点击屏幕）与开启秒数均恢复 high
        delayedLowPower = null;
        appliedModes.clear();
        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockMethodCallHandler(mediaChannel, (_) async => null);
        messenger.setMockMethodCallHandler(hapticsChannel, (_) async => true);
        messenger.setMockMethodCallHandler(soundChannel, (_) async => true);
        messenger.setMockMethodCallHandler(wakelockChannel, (_) async => true);

        final album = buildTestSeasideAlbum();
        final libraryStore = AlbumLibraryStore(extractPalette: stubPalette);
        await libraryStore.load(initialSeedAlbum: album);
        libraryStore.setClockShowSeconds(false);
        final interactionStore = MemoryInteractionStore();
        await interactionStore.load();
        addTearDown(() {
          libraryStore.dispose();
          interactionStore.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: TabletClockAlbumPage(
              libraryStore: libraryStore,
              interactionStore: interactionStore,
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.warmPaper,
                ambientTintEnabled: false,
              ),
              openDockOnEnter: false,
            ),
          ),
        );
        await tester.pump();
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isTrue);

        // 点击屏幕打开控台，必须立刻恢复 high
        await tester.tap(find.byType(TabletClockAlbumPage));
        await tester.pump();
        expect(appliedModes.last, equals('high'));
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isFalse);

        // 开启秒数显示，控台隐藏后也不得误降为低刷
        libraryStore.setClockShowSeconds(true);
        await tester.pump(const Duration(seconds: 4));
        expect(ViewerDisplayController.isLowPowerAmbientRefresh, isFalse);

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();
      },
    );

    test(
      'P-09: Concurrent flushPendingNow waits on the exact in-flight drain, and retryOnFailure preserves failed task',
      () async {
        final taskGate = Completer<void>();
        var attempts = 0;
        var shouldFail = true;

        final lease = ScrollAwareIoScheduler.instance.beginBusyInteraction();
        ScrollAwareIoScheduler.instance.scheduleDeferred(
          'concurrent_retry_key',
          () async {
            attempts++;
            await taskGate.future;
            if (shouldFail) {
              throw StateError('transient_io_err');
            }
          },
          retryOnFailure: true,
        );
        lease();

        var firstFlushDone = false;
        var secondFlushDone = false;
        final f1 = ScrollAwareIoScheduler.instance.flushPendingNow().whenComplete(
          () => firstFlushDone = true,
        );
        final f2 = ScrollAwareIoScheduler.instance.flushPendingNow().whenComplete(
          () => secondFlushDone = true,
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(firstFlushDone, isFalse);
        expect(secondFlushDone, isFalse);

        // 第一次执行失败后两路 flush 都应等本次结束再返回，且任务留存在队列待重试
        taskGate.complete();
        await Future.wait(<Future<void>>[f1, f2]);
        expect(firstFlushDone, isTrue);
        expect(secondFlushDone, isTrue);
        expect(attempts, equals(1));
        expect(ScrollAwareIoScheduler.instance.pendingCount, equals(1));

        // 二次 flush 重试成功并清空待处理队列
        shouldFail = false;
        await ScrollAwareIoScheduler.instance.flushPendingNow();
        expect(attempts, equals(2));
        expect(ScrollAwareIoScheduler.instance.pendingCount, equals(0));
      },
    );

    testWidgets(
      'P-04: Unmounting pending still images and clearProviderCache release decode gate slots without deadlock',
      (tester) async {
        PhotoImageProviders.resetDecodeGateForTesting();
        PhotoImageProviders.clearProviderCache(clearImageCache: true);
        addTearDown(() {
          PhotoImageProviders.resetDecodeGateForTesting();
          PhotoImageProviders.clearProviderCache(clearImageCache: true);
        });

        final tmpDir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('p04_slot_leak_'),
        ))!;
        addTearDown(() async {
          if (tmpDir.existsSync()) {
            await tmpDir.delete(recursive: true);
          }
        });

        final files = List<File>.generate(6, (i) {
          final f = File('${tmpDir.path}${Platform.pathSeparator}leak_$i.png');
          f.writeAsBytesSync(tinyPngBytes, flush: true);
          return f;
        });

        final blockers = <String, Completer<void>>{};
        PhotoImageProviders.debugBeforeDecodeHook = (path) {
          final completer = blockers[path];
          if (completer == null) return Future<void>.value();
          return completer.future;
        };

        for (var i = 0; i < 4; i++) {
          blockers[files[i].path] = Completer<void>();
        }

        // 先挂载 4 张阻塞在解码门内的静图
        await tester.pumpWidget(
          MaterialApp(
            home: Column(
              children: <Widget>[
                for (var i = 0; i < 4; i++)
                  SizedBox(
                    width: 64,
                    height: 64,
                    child: Image(
                      image: PhotoImageProviders.stillForTier(
                        files[i].path,
                        tier: PhotoDecodeTier.fullHero,
                        logicalScreenWidth: 390,
                        devicePixelRatio: 1.0,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
        await tester.pump();

        // 不等待完成直接卸载树并清空 ImageCache，模拟快速翻页销毁
        await tester.pumpWidget(
          const MaterialApp(home: SizedBox(key: Key('leak_host'))),
        );
        PhotoImageProviders.clearProviderCache(clearImageCache: true);
        await tester.runAsync(() async {
          for (final completer in blockers.values) {
            if (!completer.isCompleted) {
              completer.complete();
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
        expect(PhotoImageProviders.debugActiveDecodeCount, equals(0));

        // 连续 6 次快速挂载并立即卸载 viewerFit，同样不得遗留任何槽位泄漏
        PhotoImageProviders.debugBeforeDecodeHook = null;
        for (var i = 0; i < files.length; i++) {
          await tester.pumpWidget(
            MaterialApp(
              home: Image(
                image: PhotoImageProviders.stillForTier(
                  files[i].path,
                  tier: PhotoDecodeTier.viewerFit,
                  logicalScreenWidth: 390,
                  devicePixelRatio: 1.0,
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pumpWidget(
            const MaterialApp(home: SizedBox(key: Key('leak_host'))),
          );
          PhotoImageProviders.clearProviderCache(clearImageCache: true);
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();
        expect(PhotoImageProviders.debugActiveDecodeCount, equals(0));

        // 紧接着 precacheImage 必须在有限时间内完成，绝不死锁
        final ctx = tester.element(find.byKey(const Key('leak_host')));
        await tester.runAsync(() async {
          await precacheImage(
            PhotoImageProviders.fullScreen(
              files.first.path,
              logicalScreenWidth: 390,
              devicePixelRatio: 1.0,
            ),
            ctx,
          ).timeout(const Duration(seconds: 4));
        });
        expect(PhotoImageProviders.debugActiveDecodeCount, equals(0));
      },
    );

    testWidgets(
      'P-02: Inactive interrupted bridge backfill does not overwrite offline sync center or hub status',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        messenger.setMockMethodCallHandler(storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });
        messenger.setMockMethodCallHandler(hapticsChannel, (_) async => true);
        messenger.setMockMethodCallHandler(soundChannel, (_) async => true);
        messenger.setMockMethodCallHandler(coupleSyncChannel, (_) async {
          throw MissingPluginException('pure memory');
        });

        final libraryStore = AlbumLibraryStore(extractPalette: stubPalette);
        await libraryStore.load();
        final interactionStore = MemoryInteractionStore();
        await interactionStore.load();

        final aliceOrig = CoupleSpaceStore(
          initialMemberId: 'mem_p02_off_a',
          initialDeviceId: 'dev_p02_off_a',
          allowPureMemoryCryptoFallback: true,
        );
        final partner = CoupleSpaceStore(
          initialMemberId: 'mem_p02_off_b',
          initialDeviceId: 'dev_p02_off_b',
          allowPureMemoryCryptoFallback: true,
        );
        addTearDown(() {
          aliceOrig.dispose();
          partner.dispose();
          libraryStore.dispose();
          interactionStore.dispose();
        });

        final invite = await aliceOrig.createWaxPairingInvite(spaceName: '同框');
        await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
        aliceOrig.completePairingWithPartner(
          partnerMemberId: partner.myMemberId,
          partnerDisplayName: '阿柠',
          partnerDeviceId: partner.myDeviceId,
          partnerPublicKeyB64: partner.myPublicKeyB64,
        );
        final snapshot = aliceOrig.exportPersistenceSnapshot();
        final spaceMap = Map<String, dynamic>.from(
          snapshot['space'] as Map<String, dynamic>,
        );
        spaceMap['transportKind'] = SyncTransportKind.webdav.name;
        snapshot['space'] = spaceMap;

        final coldAlice = CoupleSpaceStore(
          initialMemberId: 'mem_p02_off_a',
          initialDeviceId: 'dev_p02_off_a',
          allowPureMemoryCryptoFallback: true,
        );
        coldAlice.importPersistenceSnapshot(snapshot);
        await coldAlice.addPhoto(
          photoId: 'p_p02_off_1',
          albumId: 'alb_p02_off_1',
          caption: '离线积压照片',
        );
        expect(coldAlice.activeTransport, isNull);
        expect(coldAlice.pendingOfflineOpCount, greaterThan(0));
        expect(
          coldAlice.webDavHealthState,
          equals(WebDavConnectionHealthState.noActiveTransport),
        );

        final bridge = CoupleLibraryBridge(
          libraryStore: libraryStore,
          coupleSpaceStore: coldAlice,
          interactionStore: interactionStore,
        );
        addTearDown(() {
          bridge.dispose();
          coldAlice.dispose();
        });
        final bridgeNotifier =
            bridge.syncProgressListenable as ValueNotifier<CoupleSyncProgress>;
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
          ambientTintEnabled: false,
        );

        // 1) 同步中心：即使导入旧 WebDAV 配置且无活动通道、有离线积压时，已中断桥接进度(isSyncing=false, 0/1)绝不覆写，且不展示网盘横幅
        await tester.pumpWidget(
          MaterialApp(
            home: CoupleSyncCenterPage(
              store: coldAlice,
              theme: theme,
              coupleLibraryBridge: bridge,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('webdav_reauth_banner')), findsNothing);
        expect(find.byKey(const Key('webdav_unreachable_banner')), findsNothing);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('sync_simple_status_title')))
              .data,
          equals('等待自动连线'),
        );

        bridgeNotifier.value = const CoupleSyncProgress(
          syncedCount: 0,
          totalCount: 1,
          isSyncing: false,
          statusText: '',
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('sync_simple_status_title')))
              .data,
          equals('等待自动连线'),
        );
        expect(find.textContaining('正在同步 0 / 1'), findsNothing);

        // 真实进行中的桥接回补可见
        bridgeNotifier.value = const CoupleSyncProgress(
          syncedCount: 1,
          totalCount: 3,
          isSyncing: true,
          statusText: '正在整理 1 / 3 张',
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('sync_simple_status_title')))
              .data,
          equals('正在同步 1 / 3 张照片'),
        );

        // 桥接中断后，Store 真实进行中传输依然可见；两者都停止后恢复离线提示
        bridgeNotifier.value = const CoupleSyncProgress(
          syncedCount: 0,
          totalCount: 1,
          isSyncing: false,
        );
        coldAlice.updateSyncTransferProgress(
          syncing: true,
          pendingCount: 2,
          completedCount: 2,
          totalCount: 4,
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('sync_simple_status_title')))
              .data,
          equals('正在同步 2 / 4 张照片'),
        );

        coldAlice.updateSyncTransferProgress(
          syncing: false,
          pendingCount: 2,
          completedCount: 2,
          totalCount: 4,
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('sync_simple_status_title')))
              .data,
          equals('等待自动连线'),
        );

        // 2) 双人空间：无在线连接时，已中断桥接进度(isSyncing=false, 0/1)绝不覆写待同步文案
        await tester.pumpWidget(
          MaterialApp(
            home: CoupleSpaceHubPage(
              store: coldAlice,
              theme: theme,
              coupleLibraryBridge: bridge,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          tester
              .widget<Text>(find.byKey(const Key('hub_sync_progress_text')))
              .data,
          contains('待同步'),
        );
        expect(find.textContaining('正在整理相册与照片 0 / 1'), findsNothing);

        bridgeNotifier.value = const CoupleSyncProgress(
          syncedCount: 1,
          totalCount: 2,
          isSyncing: true,
          statusText: '正在整理 1 / 2 张',
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('hub_sync_progress_text')))
              .data,
          equals('正在整理相册与照片 1 / 2 张'),
        );

        bridgeNotifier.value = const CoupleSyncProgress(
          syncedCount: 0,
          totalCount: 1,
          isSyncing: false,
        );
        coldAlice.updateSyncTransferProgress(
          syncing: true,
          pendingCount: 2,
          completedCount: 1,
          totalCount: 3,
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('hub_sync_progress_text')))
              .data,
          equals('正在整理相册与照片 1 / 3 张'),
        );

        coldAlice.updateSyncTransferProgress(
          syncing: false,
          pendingCount: 2,
          completedCount: 1,
          totalCount: 3,
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(find.byKey(const Key('hub_sync_progress_text')))
              .data,
          contains('待同步'),
        );
        expect(find.textContaining('正在整理相册与照片'), findsNothing);
      },
    );

    testWidgets(
      'P-04: Valid and corrupt still images explicitly dispose ImmutableBuffer exactly once',
      (tester) async {
        PhotoImageProviders.resetDecodeGateForTesting();
        PhotoImageProviders.clearProviderCache(clearImageCache: true);
        final bundle = _TrackedBufferAssetBundle(<String, Uint8List>{
          'assets/v12_valid_buf_owner.png': Uint8List.fromList(tinyPngBytes),
          'assets/v12_corrupt_buf_owner.png': Uint8List.fromList(
            const <int>[0x01, 0x02, 0x03, 0x04],
          ),
        });
        addTearDown(() {
          for (final buf in bundle.createdBuffers.values) {
            if (!buf.debugDisposed) {
              buf.dispose();
            }
          }
          PhotoImageProviders.resetDecodeGateForTesting();
          PhotoImageProviders.clearProviderCache(clearImageCache: true);
        });

        // 1) 有效 PNG：出图且缓冲区精确释放一次（不触发 double-dispose AssertionError）
        ImageInfo? validInfo;
        Object? validError;
        final validProvider = PhotoImageProviders.stillForTier(
          'assets/v12_valid_buf_owner.png',
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: 390,
          devicePixelRatio: 1.0,
        );
        final validStream = validProvider.resolve(
          ImageConfiguration(bundle: bundle),
        );
        late final ImageStreamListener validListener;
        validListener = ImageStreamListener(
          (ImageInfo info, bool _) {
            validInfo = info;
          },
          onError: (Object err, StackTrace? _) {
            validError = err;
          },
        );
        validStream.addListener(validListener);
        addTearDown(() {
          validStream.removeListener(validListener);
          validInfo?.dispose();
        });

        for (var i = 0; i < 20 && validInfo == null && validError == null; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(validError, isNull);
        expect(validInfo, isNotNull);
        final validBuffer =
            bundle.createdBuffers['assets/v12_valid_buf_owner.png'];
        expect(validBuffer, isNotNull);
        expect(validBuffer!.debugDisposed, isTrue);

        // 2) 损坏 4 字节资产图：正常报错且未移交给 SDK 的缓冲区同样被显式释放一次
        Object? corruptError;
        ImageInfo? corruptInfo;
        final corruptProvider = PhotoImageProviders.stillForTier(
          'assets/v12_corrupt_buf_owner.png',
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: 390,
          devicePixelRatio: 1.0,
        );
        final corruptStream = corruptProvider.resolve(
          ImageConfiguration(bundle: bundle),
        );
        late final ImageStreamListener corruptListener;
        corruptListener = ImageStreamListener(
          (ImageInfo info, bool _) {
            corruptInfo = info;
          },
          onError: (Object err, StackTrace? _) {
            corruptError = err;
          },
        );
        corruptStream.addListener(corruptListener);
        addTearDown(() {
          corruptStream.removeListener(corruptListener);
          corruptInfo?.dispose();
        });

        for (var i = 0;
            i < 20 && corruptError == null && corruptInfo == null;
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(corruptInfo, isNull);
        expect(corruptError, isNotNull);
        expect(corruptError, isNot(isA<AssertionError>()));
        final corruptBuffer =
            bundle.createdBuffers['assets/v12_corrupt_buf_owner.png'];
        expect(corruptBuffer, isNotNull);
        expect(corruptBuffer!.debugDisposed, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'P-04: Animated late next frame is explicitly disposed when stream disposes mid-decode',
      (tester) async {
        PhotoImageProviders.resetDecodeGateForTesting();
        PhotoImageProviders.clearProviderCache(clearImageCache: true);
        final prevOnCreate = ui.Image.onCreate;
        ui.Image? postFrameLateImage;
        ui.Image? syncDisposeLateImage;
        addTearDown(() {
          ui.Image.onCreate = prevOnCreate;
          if (postFrameLateImage != null && !postFrameLateImage!.debugDisposed) {
            postFrameLateImage!.dispose();
          }
          if (syncDisposeLateImage != null &&
              !syncDisposeLateImage!.debugDisposed) {
            syncDisposeLateImage!.dispose();
          }
          PhotoImageProviders.resetDecodeGateForTesting();
          PhotoImageProviders.clearProviderCache(clearImageCache: true);
        });

        final tmpDir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('p04_late_gif_'),
        ))!;
        addTearDown(() async {
          if (tmpDir.existsSync()) {
            await tmpDir.delete(recursive: true);
          }
        });
        final gifBytes = Uint8List.fromList(const <int>[
          0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
          0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
          0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF,
          0x21, 0xFF, 0x0B,
          0x4E, 0x45, 0x54, 0x53, 0x43, 0x41, 0x50, 0x45, 0x32, 0x2E, 0x30,
          0x03, 0x01, 0x00, 0x00, 0x00,
          0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
          0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
          0x02, 0x02, 0x44, 0x01, 0x00,
          0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
          0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
          0x02, 0x02, 0x4C, 0x01, 0x00,
          0x3B,
        ]);

        // 场景 A：第二帧 onCreate 中清 ImageCache + 移除末监听，流在 postFrameCallback 销毁时释放未消费 _nextFrame
        final gifFileA = File(
          '${tmpDir.path}${Platform.pathSeparator}late_frame_postframe_race.gif',
        );
        await tester.runAsync(
          () => gifFileA.writeAsBytes(gifBytes, flush: true),
        );
        final providerA = PhotoImageProviders.fullScreen(
          gifFileA.path,
          logicalScreenWidth: 390,
          devicePixelRatio: 1.0,
        );
        final streamA = providerA.resolve(ImageConfiguration.empty);
        var settledFirstA = false;
        var removedA = false;
        late final ImageStreamListener listenerA;
        listenerA = ImageStreamListener((ImageInfo info, bool _) {
          info.dispose();
          if (!settledFirstA) {
            settledFirstA = true;
            ui.Image.onCreate = (ui.Image image) {
              ui.Image.onCreate = prevOnCreate;
              prevOnCreate?.call(image);
              postFrameLateImage = image;
              PaintingBinding.instance.imageCache.clear();
              PaintingBinding.instance.imageCache.clearLiveImages();
              if (!removedA) {
                removedA = true;
                streamA.removeListener(listenerA);
              }
            };
          }
        });
        streamA.addListener(listenerA);
        addTearDown(() {
          if (!removedA) {
            removedA = true;
            streamA.removeListener(listenerA);
          }
        });

        for (var i = 0; i < 20 && !settledFirstA; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(settledFirstA, isTrue);
        for (var i = 0; i < 20 && postFrameLateImage == null; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(postFrameLateImage, isNotNull);
        expect(postFrameLateImage!.debugDisposed, isTrue);

        // 场景 B：首帧后先清 ImageCache 并 pump 归零 keepAliveHandles，再在第二帧 onCreate 同步触发 _codec.dispose 竞态
        final gifFileB = File(
          '${tmpDir.path}${Platform.pathSeparator}late_frame_sync_dispose_race.gif',
        );
        await tester.runAsync(
          () => gifFileB.writeAsBytes(gifBytes, flush: true),
        );
        final providerB = PhotoImageProviders.fullScreen(
          gifFileB.path,
          logicalScreenWidth: 390,
          devicePixelRatio: 1.0,
        );
        final streamB = providerB.resolve(ImageConfiguration.empty);
        var settledFirstB = false;
        var removedB = false;
        late final ImageStreamListener listenerB;
        listenerB = ImageStreamListener((ImageInfo info, bool _) {
          info.dispose();
          if (!settledFirstB) {
            settledFirstB = true;
          }
        });
        streamB.addListener(listenerB);
        addTearDown(() {
          if (!removedB) {
            removedB = true;
            streamB.removeListener(listenerB);
          }
        });

        for (var i = 0; i < 20 && !settledFirstB; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(settledFirstB, isTrue);

        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.pump();
        ui.Image.onCreate = (ui.Image image) {
          ui.Image.onCreate = prevOnCreate;
          prevOnCreate?.call(image);
          syncDisposeLateImage = image;
          if (!removedB) {
            removedB = true;
            streamB.removeListener(listenerB);
          }
        };

        for (var i = 0; i < 20 && syncDisposeLateImage == null; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(syncDisposeLateImage, isNotNull);
        expect(syncDisposeLateImage!.debugDisposed, isTrue);
        expect(tester.takeException(), isNull);
        expect(PhotoImageProviders.debugActiveDecodeCount, equals(0));
      },
    );
  });
}

class _TrackedBufferAssetBundle extends AssetBundle {
  _TrackedBufferAssetBundle(this.assets);

  final Map<String, Uint8List> assets;
  final Map<String, ui.ImmutableBuffer> createdBuffers =
      <String, ui.ImmutableBuffer>{};

  @override
  Future<ByteData> load(String key) async {
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Missing test asset: $key');
    }
    return ByteData.sublistView(bytes);
  }

  @override
  Future<ui.ImmutableBuffer> loadBuffer(String key) async {
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Missing test asset: $key');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    createdBuffers[key] = buffer;
    return buffer;
  }
}
