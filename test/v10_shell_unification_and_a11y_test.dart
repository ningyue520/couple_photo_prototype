import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/quick_triage_page.dart';
import 'package:couple_photo_prototype/pages/vault_home_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_report_history_store.dart';
import 'package:couple_photo_prototype/services/burst_similarity_helper.dart';
import 'package:couple_photo_prototype/services/local_media_gallery_service.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/album_cover_crop_sheet.dart';
import 'package:couple_photo_prototype/widgets/detent_pinch_zoom_stage.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/intro_ritual_overlay.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _ritualsChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);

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

class _FakeLocalGalleryService extends LocalMediaGalleryService {
  _FakeLocalGalleryService({
    required this.assets,
    List<LocalMediaBucket>? buckets,
  }) : buckets =
           buckets ??
           <LocalMediaBucket>[
             LocalMediaBucket(
               id: LocalMediaBucket.allBucketId,
               name: '全部照片',
               count: assets.length,
             ),
           ];

  final List<LocalMediaAsset> assets;
  final List<LocalMediaBucket> buckets;

  @override
  Future<LocalGalleryPermissionStatus> checkPermission() async =>
      LocalGalleryPermissionStatus.granted;

  @override
  Future<LocalGalleryPermissionStatus> requestPermission() async =>
      LocalGalleryPermissionStatus.granted;

  @override
  Future<List<LocalMediaBucket>> listBuckets() async => buckets;

  @override
  Future<LocalMediaPage> listMedia({
    String bucketId = LocalMediaBucket.allBucketId,
    int offset = 0,
    int limit = 60,
  }) async {
    if (offset >= assets.length) {
      return const LocalMediaPage(items: <LocalMediaAsset>[], hasMore: false);
    }
    final end = (offset + limit).clamp(0, assets.length);
    return LocalMediaPage(
      items: assets.sublist(offset, end),
      hasMore: end < assets.length,
    );
  }

  @override
  Future<Map<String, String>> probeAnimatedBatch(List<String> assetIds) async =>
      const <String, String>{};

  @override
  Future<Uint8List?> loadThumbnail(
    String assetId, {
    int width = 320,
    int height = 320,
  }) async => Uint8List.fromList(_kTinyPng);
}

class _FakeVaultService extends VaultService {
  _FakeVaultService({this.unlocked = true});

  bool unlocked;
  int lockCalls = 0;

  VaultStatus _snapshot() => VaultStatus(
    initialized: true,
    unlocked: unlocked,
    mode: unlocked ? VaultMode.primary : VaultMode.none,
    biometricAvailable: false,
    biometricEnabled: false,
    screenSecureEnabled: true,
    failedAttempts: 0,
    lockoutRemainingMs: 0,
  );

  @override
  Future<VaultStatus> getVaultStatus() async => _snapshot();

  @override
  Future<VaultStatus> lockVault() async {
    lockCalls += 1;
    unlocked = false;
    return _snapshot();
  }

  @override
  Future<VaultStatus> setScreenSecure(bool enabled) async => _snapshot();

  @override
  Future<String?> readVaultState() async => null;
}

Future<void> _pumpFrames(WidgetTester tester, int totalMs) async {
  const stepMs = 50;
  final steps = (totalMs / stepMs).ceil();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

String _writeTempPng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_kTinyPng, flush: true);
  return file.path;
}

PhotoItem _makePhoto({
  required String id,
  required String path,
  String caption = '海边散步',
  String location = '大理',
  String dateLabel = '2025.05.20',
  String timeLabel = '17:30',
  int? takenAtMs,
  int? fileSizeBytes,
  double? focusX,
  double? focusY,
  int faceCount = 0,
  List<String> autoTags = const <String>[],
}) {
  return PhotoItem(
    id: id,
    assetPath: path,
    aspectHint: 'portrait',
    caption: caption,
    location: location,
    dateLabel: dateLabel,
    timeLabel: timeLabel,
    takenAtMs: takenAtMs,
    fileSizeBytes: fileSizeBytes,
    focusX: focusX,
    focusY: focusY,
    faceCount: faceCount,
    autoTags: autoTags,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory tempDir;
  late Map<String, String> storageMap;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v10_shell_unify_');
  });

  tearDownAll(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    storageMap = <String, String>{};
    BackgroundImportCoordinator.instance.resetForTesting();
    GlassToast.dismiss();

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      switch (call.method) {
        case 'readDetailed':
          final name = (call.arguments as Map)['fileName'] as String;
          return <String, Object?>{
            'ok': true,
            'exists': storageMap.containsKey(name),
            'content': storageMap[name],
          };
        case 'writeDetailed':
          final args = call.arguments as Map;
          storageMap[args['fileName'] as String] = args['content'] as String;
          return <String, Object?>{'ok': true};
        case 'read':
          final key = (call.arguments as Map?)?['key']?.toString() ?? '';
          return storageMap[key];
        case 'write':
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final key = args['key']?.toString() ?? '';
          final value = args['value']?.toString() ?? '';
          if (key.isNotEmpty) storageMap[key] = value;
          return true;
        case 'delete':
          final key = (call.arguments as Map?)?['key']?.toString() ?? '';
          storageMap.remove(key);
          return true;
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'listPendingImports') return const <Object?>[];
      if (call.method == 'acknowledgeImport') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_ritualsChannel, (call) async {
      if (call.method == 'consumePendingDeepLink') return null;
      return true;
    });
    messenger.setMockMethodCallHandler(_systemUxChannel, (call) async {
      if (call.method == 'consumePendingLaunchIntent') return null;
      return true;
    });
    messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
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
    BackgroundImportCoordinator.instance.resetForTesting();
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_ritualsChannel, null);
    messenger.setMockMethodCallHandler(_systemUxChannel, null);
    messenger.setMockMethodCallHandler(_vaultChannel, null);
  });

  group('Group 1: V10.0 全站静态门禁与设计大一统扫描', () {
    test('全站零 flutter/material.dart、零裸 MaterialPageRoute、零 showSnackBar 且设计语言高覆盖', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      final dartFiles = libDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList(growable: false);
      expect(dartFiles.length, greaterThan(60));

      final flutterMaterialHits = <String>[];
      final rawRouteHits = <String>[];
      final rawSnackBarHits = <String>[];
      var uiFileCount = 0;
      var typographyCount = 0;
      var motionCount = 0;
      var semanticsCount = 0;

      for (final file in dartFiles) {
        final content = file.readAsStringSync();
        final normPath = file.path.replaceAll('\\', '/');
        if (content.contains('package:flutter/material.dart')) {
          flutterMaterialHits.add(normPath);
        }
        if (RegExp(r'\bMaterialPageRoute\b').hasMatch(content)) {
          rawRouteHits.add(normPath);
        }
        if (content.contains('showSnackBar(')) {
          rawSnackBarHits.add(normPath);
        }
        if (normPath.contains('/pages/') || normPath.contains('/widgets/')) {
          uiFileCount++;
          if (content.contains('ThemeTypography')) typographyCount++;
          if (content.contains('AppMotion')) motionCount++;
          if (content.contains('Semantics(') || content.contains('tooltip:')) {
            semanticsCount++;
          }
        }
      }

      expect(
        flutterMaterialHits,
        isEmpty,
        reason: '全站严禁引入 package:flutter/material.dart',
      );
      expect(
        rawRouteHits,
        isEmpty,
        reason: '全站必须清零裸 MaterialPageRoute，统一使用 GalleryPageRoute',
      );
      expect(
        rawSnackBarHits,
        isEmpty,
        reason: '全站必须清零 showSnackBar，统一使用二代 GlassToast',
      );
      expect(typographyCount / uiFileCount, greaterThanOrEqualTo(0.70));
      expect(motionCount / uiFileCount, greaterThanOrEqualTo(0.55));
      expect(semanticsCount / uiFileCount, greaterThanOrEqualTo(0.60));
    });
  });

  group('Group 2: 冷启动日夜自适应、0 秒瞬入画廊与多任务模糊防窥遮罩', () {
    test('浅/深色系统亮度精确映射无黑闪冷启动底色与状态栏样式', () {
      expect(kColdSplashLightBg, const Color(0xFFFAF8F5));
      expect(kColdSplashDarkBg, const Color(0xFF141416));

      final lightStyle = resolveInitialSystemUiStyle(Brightness.light);
      expect(lightStyle.statusBarIconBrightness, Brightness.dark);
      expect(lightStyle.systemNavigationBarColor, const Color(0xFFFAF8F5));

      final darkStyle = resolveInitialSystemUiStyle(Brightness.dark);
      expect(darkStyle.statusBarIconBrightness, Brightness.light);
      expect(darkStyle.systemNavigationBarColor, const Color(0xFF141416));
    });

    testWidgets('日常 0 秒瞬入画廊；多任务切换触发模糊防窥遮罩，暗室解锁强制遮罩，resumed 丝滑淡出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final semantics = tester.ensureSemantics();
      bool hasSettingsSemantics() {
        bool visit(SemanticsNode node) {
          if (node.label.contains('画廊设置与备份')) return true;
          var found = false;
          node.visitChildren((child) {
            found = visit(child);
            return !found;
          });
          return found;
        }
        return visit(tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);
      }

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      lib.markIntroSeen();
      lib.setPrivacyRecentsBlurEnabled(true);
      await lib.flushChanges();

      final rit = RitualsStore();
      await rit.load();
      addTearDown(rit.dispose);

      final fakeVaultService = _FakeVaultService(unlocked: false);
      final vault = VaultStore(service: fakeVaultService);
      await vault.refreshStatus();
      addTearDown(vault.dispose);

      await tester.pumpWidget(
        CouplePhotoApp(
          libraryStoreOverride: lib,
          ritualsStoreOverride: rit,
          vaultStoreOverride: vault,
          maintenanceDelay: const Duration(hours: 1),
          nowOverride: DateTime(2026, 6, 10),
        ),
      );
      await _pumpFrames(tester, 450);

      // 日常已看过开场且非纪念日 -> 0 秒瞬入画廊首页
      expect(find.byType(HomeShellPage), findsOneWidget);
      expect(find.byKey(const Key('privacy_recents_blur_overlay')), findsNothing);

      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(highContrast: true);
      await tester.pump();
      expect(GalleryThemePack.highContrastEnabled, isTrue);
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
      await tester.pump();
      expect(GalleryThemePack.highContrastEnabled, isFalse);
      lib.setHighContrastTextEnabled(true);
      await tester.pump();
      expect(GalleryThemePack.highContrastEnabled, isTrue);
      lib.setHighContrastTextEnabled(false);
      await tester.pump();
      expect(GalleryThemePack.highContrastEnabled, isFalse);
      expect(hasSettingsSemantics(), isTrue);

      // 切入多任务后台（inactive）-> privacyRecentsBlurEnabled=true 立即呈现防窥遮罩
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _pumpFrames(tester, 200);
      expect(find.byKey(const Key('privacy_recents_blur_overlay')), findsOneWidget);
      expect(hasSettingsSemantics(), isFalse);

      // 回到前台（resumed）-> 丝滑淡出并卸载遮罩
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('privacy_recents_blur_overlay')), findsNothing);

      // 关闭普通态开关，但暗室处于解锁态 -> 依然强制覆盖防窥遮罩
      lib.setPrivacyRecentsBlurEnabled(false);
      fakeVaultService.unlocked = true;
      await vault.refreshStatus();
      expect(vault.isUnlocked, isTrue);
      await _pumpFrames(tester, 100);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _pumpFrames(tester, 200);
      expect(find.byKey(const Key('privacy_recents_blur_overlay')), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('privacy_recents_blur_overlay')), findsNothing);

      semantics.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('纪念日当日首次与开启 alwaysShowIntroRitual 时触发开场仪式', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      lib.markIntroSeen();
      lib.setAlwaysShowIntroRitual(true);

      await tester.pumpWidget(
        CouplePhotoApp(
          libraryStoreOverride: lib,
          maintenanceDelay: const Duration(hours: 1),
          nowOverride: DateTime(2026, 6, 10),
        ),
      );
      await _pumpFrames(tester, 350);
      expect(find.byType(IntroRitualOverlay), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Group 3: 系统生态直达分发（系统分享收图 / 小组件单图深链）', () {
    testWidgets('系统分享收图弹出极净选册卡并提交后台导入队列；小组件单图深链精准直达看图页', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await ImportReportHistoryStore.instance.resetForLibraryRestore();
      final imgPath = _writeTempPng(tempDir, 'deeplink_photo.png');
      final sharedPath1 = _writeTempPng(tempDir, 'shared_in_1.png');
      final sharedPath2 = _writeTempPng(tempDir, 'shared_in_2.png');
      String? importedOperationId;
      String? acknowledgedOperationId;

      // Return the operation identity provided to the native import channel.
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'listPendingImports') return const <Object?>[];
        if (call.method == 'acknowledgeImport') {
          acknowledgedOperationId = (call.arguments as Map)['operationId'] as String;
          return true;
        }
        if (call.method == 'importUrisDetailed') {
          final args = call.arguments as Map;
          importedOperationId = args['operationId'] as String;
          expect(args['uris'], <String>[
            'content://media/external/images/media/888',
            'content://media/external/images/media/889',
          ]);
          return <String, Object?>{
            'operationId': args['operationId'],
            'batchId': args['batchId'],
            'chunkIndex': args['chunkIndex'],
            'attemptId': args['attemptId'],
            'sourceIndices': args['sourceIndices'],
            'journalPersisted': true,
            'status': 'success',
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'index': 0,
                'record': <String, Object?>{
                  'path': sharedPath1,
                  'width': 1200,
                  'height': 900,
                  'aspectHint': 'landscape',
                  'dateLabel': '2026.05.20',
                  'timeLabel': '10:00',
                  'createdAtMs': DateTime(2026, 5, 20, 10, 0).millisecondsSinceEpoch,
                  'takenAtMs': DateTime(2026, 5, 20, 10, 0).millisecondsSinceEpoch,
                  'fileSizeBytes': 102400,
                },
              },
              <String, Object?>{
                'index': 1,
                'record': <String, Object?>{
                  'path': sharedPath2,
                  'width': 1200,
                  'height': 900,
                  'aspectHint': 'landscape',
                  'dateLabel': '2026.05.20',
                  'timeLabel': '10:01',
                  'createdAtMs': DateTime(2026, 5, 20, 10, 1).millisecondsSinceEpoch,
                  'takenAtMs': DateTime(2026, 5, 20, 10, 1).millisecondsSinceEpoch,
                  'fileSizeBytes': 102401,
                },
              },
            ],
          };
        }
        return null;
      });

      final photo = _makePhoto(
        id: 'p_deep_1',
        path: imgPath,
        caption: '海边日落',
        location: '青岛',
      );

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '夏日海岸',
        category: '旅行',
        initialPhotos: <PhotoItem>[photo],
      );
      lib.markIntroSeen();

      final rit = RitualsStore();
      await rit.load();
      addTearDown(rit.dispose);

      final intentCtrl = StreamController<Map<String, dynamic>>.broadcast();
      addTearDown(intentCtrl.close);

      await tester.pumpWidget(
        CouplePhotoApp(
          libraryStoreOverride: lib,
          ritualsStoreOverride: rit,
          skipIntro: true,
          maintenanceDelay: const Duration(hours: 1),
          initialLaunchIntentOverride: const <String, dynamic>{
            'type': 'share_images',
            'uris': <String>[
              'content://media/external/images/media/888',
              'content://media/external/images/media/889',
            ],
            'mimeType': 'image/*',
          },
          launchIntentStreamOverride: intentCtrl.stream,
        ),
      );
      await _pumpFrames(tester, 550);

      // 系统分享收图自动弹出选册半屏卡
      expect(
        find.byKey(const Key('share_receive_album_picker_sheet')),
        findsOneWidget,
      );
      await tester.tap(find.text('夏日海岸').last);
      await _pumpFrames(tester, 600);
      expect(
        find.byKey(const Key('share_receive_album_picker_sheet')),
        findsNothing,
      );
      // 严格校验只写入 1 次（原有 1 张 + 分享 2 张 = 3 张，绝不翻倍成 5 张）
      expect(lib.albumById(album.albumId)!.photos.length, 3);
      expect(importedOperationId, isNotEmpty);
      expect(acknowledgedOperationId, importedOperationId);
      expect(storageMap['import_report_history.json'], isNotNull);

      // 通过事件流下发桌面小组件单图 Deep-link -> 精准直达 PhotoViewerPage
      intentCtrl.add(<String, dynamic>{
        'type': 'widget_deeplink',
        'tab': 'albums',
        'albumId': album.albumId,
        'photoId': 'p_deep_1',
      });
      await _pumpFrames(tester, 650);
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      BackgroundImportCoordinator.instance.resetForTesting();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Group 4: 暗室物理级防窥（扣桌翻转 > 400ms 无声秒锁）', () {
    testWidgets('扣桌持续超过阈值静默锁暗室退出；短暂抖动或开关关闭时不误锁', (tester) async {
      final gravityZ = ValueNotifier<double>(1.0);
      addTearDown(gravityZ.dispose);

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      lib.setVaultFaceDownLockEnabled(true);

      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);

      final fakeVault = _FakeVaultService(unlocked: true);
      final vaultStore = VaultStore(service: fakeVault);
      await vaultStore.refreshStatus();
      addTearDown(vaultStore.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                key: const Key('open_vault_btn'),
                onPressed: () {
                  Navigator.of(ctx).push<void>(
                    PageRouteBuilder<void>(
                      pageBuilder: (_, _, _) => VaultHomePage(
                        libraryStore: lib,
                        interactionStore: mem,
                        vaultStore: vaultStore,
                        gravityZListenable: gravityZ,
                        faceDownHoldDuration: const Duration(milliseconds: 220),
                      ),
                    ),
                  );
                },
                child: const Text('Open Vault'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_vault_btn')));
      await _pumpFrames(tester, 300);
      expect(find.byType(VaultHomePage), findsOneWidget);

      // 1) 短暂朝下（100ms < 220ms）随即翻正 -> 不误锁
      gravityZ.value = -0.92;
      await _pumpFrames(tester, 100);
      gravityZ.value = 0.85;
      await _pumpFrames(tester, 250);
      expect(fakeVault.lockCalls, 0);
      expect(find.byType(VaultHomePage), findsOneWidget);

      // 2) 关闭扣桌防窥开关后持续朝下 -> 不触发锁定
      lib.setVaultFaceDownLockEnabled(false);
      gravityZ.value = -0.95;
      await _pumpFrames(tester, 350);
      expect(fakeVault.lockCalls, 0);
      gravityZ.value = 0.90;
      await _pumpFrames(tester, 100);

      // 3) 重新开启开关并扣桌持续 > 220ms -> 无声锁定并退出回阳光桌面（留足转场退场帧）
      lib.setVaultFaceDownLockEnabled(true);
      gravityZ.value = -0.94;
      await _pumpFrames(tester, 700);
      expect(fakeVault.lockCalls, 1);
      expect(vaultStore.isUnlocked, isFalse);
      expect(find.byType(VaultHomePage), findsNothing);
    });
  });

  group('Group 5: 首页构图锚点优先级与拾光「那年今日」静默回忆卡', () {
    test('封面构图优先级严格遵循：用户手动裁切 > AI 人脸锚点 > 居中默认', () {
      const facePhoto = PhotoItem(
        id: 'p_face',
        assetPath: 'dummy.png',
        aspectHint: 'portrait',
        caption: '',
        location: '',
        dateLabel: '2025.01.01',
        timeLabel: '12:00',
        focusX: 0.35,
        focusY: -0.42,
      );
      final albumAuto = AlbumModel(
        albumId: 'a1',
        title: '自动构图',
        date: '2025.01.01',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'p_face',
        closingLine: '',
        photos: const <PhotoItem>[facePhoto],
      );
      final autoAlign = AlbumCoverCropImage.resolveEffectiveAlignment(
        album: albumAuto,
        coverPhoto: facePhoto,
      );
      expect(autoAlign.x, closeTo(0.35, 0.001));
      expect(autoAlign.y, closeTo(-0.42, 0.001));

      final albumManual = albumAuto.copyWith(
        coverAlignmentX: -0.6,
        coverAlignmentY: 0.25,
        coverScale: 1.4,
      );
      final manualAlign = AlbumCoverCropImage.resolveEffectiveAlignment(
        album: albumManual,
        coverPhoto: facePhoto,
      );
      expect(manualAlign.x, closeTo(-0.6, 0.001));
      expect(manualAlign.y, closeTo(0.25, 0.001));
    });

    testWidgets('「那年今日」仅在有往年同日照时温润呈现并可一键进入剧场；无照时零打扰隐藏', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final imgPath = _writeTempPng(tempDir, 'on_this_day.png');
      final lastYearPhoto = _makePhoto(
        id: 'otd_1',
        path: imgPath,
        caption: '去年的今天看海',
        location: '厦门',
        dateLabel: '2025.08.15',
        takenAtMs: DateTime(2025, 8, 15, 17, 30).millisecondsSinceEpoch,
        focusX: 0.1,
        focusY: -0.25,
      );

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      lib.createAlbum(
        title: '海风信笺',
        category: '旅行',
        initialPhotos: <PhotoItem>[lastYearPhoto],
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      Widget buildMoments(DateTime now) {
        return MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => HomeMomentsTab(
                theme: theme,
                libraryStore: lib,
                interactionStore: mem,
                safeBottom: 0,
                nowOverride: now,
                onOpenPhotoEntries: (_, _) {},
                onPlayDayEntries: (dateKey, entries) {
                  final virtualAlbum = AlbumModel(
                    albumId: 'virtual_otd',
                    title: '那年今日',
                    date: dateKey,
                    subtitle: '',
                    coupleLabel: lib.coupleLabel,
                    coverPhotoId: entries.first.photo.id,
                    closingLine: '',
                    photos: entries.map((e) => e.photo).toList(growable: false),
                  );
                  Navigator.of(ctx).push<void>(
                    PageRouteBuilder<void>(
                      pageBuilder: (_, _, _) => MemoryPlayerPage(
                        album: virtualAlbum,
                        store: mem,
                        libraryStore: lib,
                      ),
                    ),
                  );
                },
                onOpenTheaterHub: (_) {},
                onOpenWidgetStudio: () {},
                onOpenAnniversaries: () {},
                onScrollDelta: (_, _) {},
              ),
            ),
          ),
        );
      }

      // 1) 非同日 -> 静默隐藏，零渲染
      await tester.pumpWidget(buildMoments(DateTime(2026, 8, 16)));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('moments_on_this_day_card')), findsNothing);

      // 2) 往年同日（2026.08.15 对应 2025.08.15）-> 呈现温润卡片并可一键进双人剧场
      await tester.pumpWidget(buildMoments(DateTime(2026, 8, 15)));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('moments_on_this_day_card')), findsOneWidget);
      await tester.tap(find.byKey(const Key('moments_on_this_day_play_btn')));
      await _pumpFrames(tester, 500);
      expect(find.byType(MemoryPlayerPage), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Group 6: 相册详情页拖拽排序、自定义/按时间切换与宽屏双栏精装画册', () {
    testWidgets('相册页支持自定义排序切换、一键恢复按时间排序与 840dp 平板双栏精装排版', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(840, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final p1 = _writeTempPng(tempDir, 'alb_p1.png');
      final p2 = _writeTempPng(tempDir, 'alb_p2.png');
      final p3 = _writeTempPng(tempDir, 'alb_p3.png');

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '精装画册测试',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            id: 'op1',
            path: p1,
            caption: '清晨',
            dateLabel: '2025.05.01',
            takenAtMs: DateTime(2025, 5, 1, 8, 0).millisecondsSinceEpoch,
          ),
          _makePhoto(
            id: 'op2',
            path: p2,
            caption: '午后',
            dateLabel: '2025.05.02',
            takenAtMs: DateTime(2025, 5, 2, 14, 0).millisecondsSinceEpoch,
          ),
          _makePhoto(
            id: 'op3',
            path: p3,
            caption: '日落',
            dateLabel: '2025.05.03',
            takenAtMs: DateTime(2025, 5, 3, 18, 0).millisecondsSinceEpoch,
          ),
        ],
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
      await _pumpFrames(tester, 450);

      // 840dp 平板视口下：故事精装模式呈现双栏对开画册零溢出
      expect(find.byKey(const Key('album_wide_spread_row_0')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 点击吸顶条「排序」胶囊进入自定义拖拽排序模式
      await tester.tap(find.byKey(const Key('album_sort_mode_chip')));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('album_reorder_guide_banner')), findsOneWidget);

      // 模拟拖拽重排照片：op3 移到首位，验证 store 标记 customOrderEnabled=true
      final ok = lib.reorderAlbumPhotos(album.albumId, 2, 0);
      expect(ok, isTrue);
      expect(lib.albumById(album.albumId)!.customOrderEnabled, isTrue);
      expect(lib.albumById(album.albumId)!.photos.first.id, 'op3');
      await _pumpFrames(tester, 250);

      // 一键切回「按时间排序」
      expect(find.byKey(const Key('album_reset_chrono_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('album_reset_chrono_btn')));
      await _pumpFrames(tester, 300);
      expect(lib.albumById(album.albumId)!.customOrderEnabled, isFalse);

      // 验证网格模式挂载 DetentPinchZoomStage（支持 2列↔3列↔4列 连续段落双指缩放）
      expect(find.byType(DetentPinchZoomStage<int>), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Group 7: 选图页已收录角标/隐藏已收录/后台队列导入与连拍最佳帧推荐', () {
    testWidgets('选图页自动标出已收录角标、支持一键隐藏已收录，并走后台队列导入秒退零全屏锁死', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final takenMs = DateTime(2025, 10, 1, 12, 0).millisecondsSinceEpoch;
      final existingPath = _writeTempPng(tempDir, 'IMG_ALREADY.jpg');
      final existingPhoto = _makePhoto(
        id: 'exist_1',
        path: existingPath,
        caption: '已收录旧照',
        dateLabel: '2025.10.01',
        takenAtMs: takenMs,
        fileSizeBytes: 2048000,
      );

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '选图测试册',
        category: '旅行',
        initialPhotos: <PhotoItem>[existingPhoto],
      );

      final fakeGallery = _FakeLocalGalleryService(
        assets: <LocalMediaAsset>[
          LocalMediaAsset(
            id: 'a_imported',
            uri: 'content://media/external/images/media/1',
            displayName: 'IMG_ALREADY.jpg',
            mimeType: 'image/jpeg',
            width: 1200,
            height: 900,
            dateModifiedSec: takenMs ~/ 1000,
            dateTakenMs: takenMs,
            sizeBytes: 2048000,
          ),
          LocalMediaAsset(
            id: 'a_fresh',
            uri: 'content://media/external/images/media/2',
            displayName: 'IMG_FRESH.jpg',
            mimeType: 'image/jpeg',
            width: 1200,
            height: 900,
            dateModifiedSec: (takenMs ~/ 1000) + 60,
            dateTakenMs: takenMs + 60000,
            sizeBytes: 3145728,
          ),
        ],
      );

      final queuedUris = <String>[];
      final bgCompleter = Completer<MediaImportResult>();
      final testCoordinator = BackgroundImportCoordinator.forTesting(
        batchImporter: (uris, {required spaceSaver, required maxCount}) {
          queuedUris.addAll(uris);
          return bgCompleter.future;
        },
        completedDisplayDuration: Duration.zero,
      );
      addTearDown(testCoordinator.dispose);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      LocalMediaPickerResult? pickerResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                key: const Key('open_v10_picker'),
                onPressed: () async {
                  pickerResult = await showLocalMediaPickerPage(
                    ctx,
                    theme: theme,
                    libraryStore: lib,
                    initialAlbumId: album.albumId,
                    enableBackgroundImport: true,
                    importCoordinator: testCoordinator,
                    galleryService: fakeGallery,
                  );
                },
                child: const Text('Open Picker'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_v10_picker')));
      await _pumpFrames(tester, 400);

      // 1) 已收录照片呈现柔和「已收录」角标，未收录无角标
      expect(
        find.byKey(const ValueKey<String>('picker_imported_badge_a_imported')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('picker_imported_badge_a_fresh')),
        findsNothing,
      );

      // 2) 点击「隐藏已收录」一键过滤已收录照片
      await tester.tap(find.byKey(const Key('picker_hide_imported_chip')));
      await _pumpFrames(tester, 200);
      expect(
        find.byKey(const ValueKey<String>('local_picker_tile_a_imported')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('local_picker_tile_a_fresh')),
        findsOneWidget,
      );

      // 3) 勾选新照并点导入 -> 后台任务尚未完成也立刻秒退回上页，零全屏锁死
      await tester.tap(
        find.byKey(const ValueKey<String>('local_picker_tile_a_fresh')),
      );
      await _pumpFrames(tester, 150);
      await tester.tap(find.byKey(const Key('local_picker_import_btn')));
      await _pumpFrames(tester, 350);

      expect(find.byType(LocalMediaPickerPage), findsNothing);
      expect(pickerResult, isNotNull);
      expect(pickerResult!.queuedInBackground, isTrue);
      expect(queuedUris, contains('content://media/external/images/media/2'));

      // 完成后台任务
      bgCompleter.complete(
        const MediaImportResult(
          operationId: 'op_test',
          status: MediaImportStatus.success,
          photos: <ImportedPhotoRecord>[],
          failureCount: 0,
        ),
      );
      await _pumpFrames(tester, 200);
    });

    testWidgets('连拍最佳帧评分准确推荐高清晰/人脸微笑帧并在 QuickTriagePage 展示微星标', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final imgA = _writeTempPng(tempDir, 'burst_a.png');
      final imgB = _writeTempPng(tempDir, 'burst_b.png');
      final baseMs = DateTime(2025, 9, 1, 16, 0, 0).millisecondsSinceEpoch;
      final pBest = _makePhoto(
        id: 'burst_best',
        path: imgA,
        caption: '清晰微笑双人',
        location: '外滩',
        dateLabel: '2025.09.01',
        takenAtMs: baseMs,
        fileSizeBytes: 5200000,
        faceCount: 2,
        autoTags: const <String>['couple', 'smile'],
      );
      final pBlurry = _makePhoto(
        id: 'burst_blurry',
        path: imgB,
        caption: '手抖模糊',
        location: '外滩',
        dateLabel: '2025.09.01',
        takenAtMs: baseMs + 1500,
        fileSizeBytes: 980000,
        faceCount: 0,
      );

      final bestIds = BurstSimilarityHelper.pickBestFrameIds(<PhotoItem>[
        pBest,
        pBlurry,
      ]);
      expect(bestIds, contains('burst_best'));
      expect(bestIds, isNot(contains('burst_blurry')));

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final album = lib.createAlbum(
        title: '外滩连拍',
        category: '日常',
        initialPhotos: <PhotoItem>[pBest, pBlurry],
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: QuickTriagePage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('triage_burst_best_badge')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Group 8: 320dp 极窄屏 @1.5x 大字号 & 840dp 平板宽屏零溢出与无障碍回归', () {
    testWidgets('HomeShellPage 在 320×568 @1.5x 与 840×900 均零溢出且具备导航无障碍语义', (
      tester,
    ) async {
      final p1 = _writeTempPng(tempDir, 'resp_1.png');
      final p2 = _writeTempPng(tempDir, 'resp_2.png');

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      lib.createAlbum(
        title: '长标题山海同框与秋日暖阳散步日记',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            id: 'r1',
            path: p1,
            caption: '秋日午后',
            location: '杭州',
            dateLabel: '2025.10.12',
          ),
          _makePhoto(
            id: 'r2',
            path: p2,
            caption: '西湖日落',
            location: '杭州',
            dateLabel: '2025.10.12',
          ),
        ],
      );
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);
      final rit = RitualsStore();
      await rit.load();
      addTearDown(rit.dispose);

      final semanticsHandle = tester.ensureSemantics();

      // 1) 320×568 @1.5x 极窄屏大字号
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              textScaler: const TextScaler.linear(1.5),
            ),
            child: child!,
          ),
          home: HomeShellPage(
            libraryStore: lib,
            interactionStore: mem,
            ritualsStore: rit,
          ),
        ),
      );
      await _pumpFrames(tester, 450);
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel(RegExp('与你同框')), findsWidgets);

      // 2) 840×900 折叠屏/平板宽屏
      tester.view.physicalSize = const Size(840, 900);
      await _pumpFrames(tester, 350);
      expect(tester.takeException(), isNull);

      semanticsHandle.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
