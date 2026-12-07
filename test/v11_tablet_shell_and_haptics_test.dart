import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/desk_floating_nav_rail.dart';
import 'package:couple_photo_prototype/pages/home/home_floating_dock.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/home/layouts/desk_home_view.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/viewer/viewer_display_controller.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/haptics_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/app_window_spec.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/card_swap_stack.dart';
import 'package:couple_photo_prototype/widgets/gallery_modal_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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

String _writeTempPng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_kTinyPng, flush: true);
  return file.path;
}

Future<void> _pumpFrames(WidgetTester tester, int totalMs) async {
  const int stepMs = 50;
  final int steps = (totalMs / stepMs).ceil();
  for (int i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

PhotoItem _makePhoto({
  required String id,
  required String path,
  String caption = '海风里的午后',
  String location = '大理',
  String dateLabel = '2025.05.20',
  String timeLabel = '17:20',
  int? takenAtMs,
}) {
  return PhotoItem(
    id: id,
    assetPath: path,
    aspectHint: 'portrait',
    caption: caption,
    location: location,
    dateLabel: dateLabel,
    timeLabel: timeLabel,
    takenAtMs: takenAtMs ?? DateTime(2025, 5, 20, 17, 20).millisecondsSinceEpoch,
  );
}

AdaptivePhotoTheme _testTheme() => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: GalleryThemeId.warmPaper,
  ambientTintEnabled: false,
);

Future<
  ({
    AlbumLibraryStore lib,
    MemoryInteractionStore mem,
    RitualsStore rit,
  })
> _createPopulatedStores(Directory tempDir) async {
  final p1 = _writeTempPng(tempDir, 'v11_p1.png');
  final p2 = _writeTempPng(tempDir, 'v11_p2.png');
  final p3 = _writeTempPng(tempDir, 'v11_p3.png');
  final p4 = _writeTempPng(tempDir, 'v11_p4.png');

  final lib = AlbumLibraryStore();
  await lib.load();
  lib.createAlbum(
    title: '山海同框纪念册',
    category: '旅行',
    initialPhotos: <PhotoItem>[
      _makePhoto(
        id: 'tp1',
        path: p1,
        caption: '洱海日出',
        location: '大理',
        dateLabel: '2025.05.20',
        takenAtMs: DateTime(2025, 5, 20, 7, 10).millisecondsSinceEpoch,
      ),
      _makePhoto(
        id: 'tp2',
        path: p2,
        caption: '古镇晚风',
        location: '丽江',
        dateLabel: '2025.05.20',
        takenAtMs: DateTime(2025, 5, 20, 18, 30).millisecondsSinceEpoch,
      ),
      _makePhoto(
        id: 'tp3',
        path: p3,
        caption: '西湖小舟',
        location: '杭州',
        dateLabel: '2025.08.15',
        takenAtMs: DateTime(2025, 8, 15, 16, 15).millisecondsSinceEpoch,
      ),
    ],
  );
  lib.createAlbum(
    title: '初夏茶屋日常',
    category: '日常',
    initialPhotos: <PhotoItem>[
      _makePhoto(
        id: 'tp4',
        path: p4,
        caption: '雨后抹茶',
        location: '苏州',
        dateLabel: '2024.11.03',
        takenAtMs: DateTime(2024, 11, 3, 14, 40).millisecondsSinceEpoch,
      ),
      _makePhoto(
        id: 'tp5',
        path: p1,
        caption: '书店窗边',
        location: '上海',
        dateLabel: '2024.11.03',
        takenAtMs: DateTime(2024, 11, 3, 16, 20).millisecondsSinceEpoch,
      ),
    ],
  );
  lib.createAlbum(
    title: '星夜露营记',
    category: '纪念日',
    initialPhotos: <PhotoItem>[
      _makePhoto(
        id: 'tp6',
        path: p2,
        caption: '帐篷暖灯',
        location: '莫干山',
        dateLabel: '2025.10.01',
        takenAtMs: DateTime(2025, 10, 1, 21, 5).millisecondsSinceEpoch,
      ),
    ],
  );

  final mem = MemoryInteractionStore();
  await mem.load();
  final rit = RitualsStore();
  await rit.load();
  return (lib: lib, mem: mem, rit: rit);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;
  late Map<String, String> storageMap;
  late List<String> recordedHaptics;
  late List<String> recordedSfx;
  late List<List<String>> recordedOrientationCalls;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v11_tablet_shell_');
  });

  tearDownAll(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() async {
    storageMap = <String, String>{};
    recordedHaptics = <String>[];
    recordedSfx = <String>[];
    recordedOrientationCalls = <List<String>>[];
    ViewerDisplayController.resetForTesting();
    BackgroundImportCoordinator.instance.resetForTesting();
    GlassToast.dismiss();

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      switch (call.method) {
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
    messenger.setMockMethodCallHandler(_hapticsChannel, (call) async {
      if (call.method == 'play') {
        final cue = (call.arguments as Map?)?['cue']?.toString();
        if (cue != null) recordedHaptics.add(cue);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_soundChannel, (call) async {
      if (call.method == 'playSfx') {
        final name = (call.arguments as Map?)?['name']?.toString();
        if (name != null) recordedSfx.add(name);
      }
      return null;
    });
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
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        final list = (call.arguments as List?)
            ?.map((e) => e.toString())
            .toList(growable: false);
        if (list != null) {
          recordedOrientationCalls.add(list);
        }
      }
      return null;
    });

    await SoundService.instance.setMuted(false);
  });

  tearDown(() async {
    await SoundService.instance.setMuted(false);
    ViewerDisplayController.resetForTesting();
    BackgroundImportCoordinator.instance.resetForTesting();
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_ritualsChannel, null);
    messenger.setMockMethodCallHandler(_systemUxChannel, null);
    messenger.setMockMethodCallHandler(_vaultChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  group('Group 1: AppWindowSpec 5 档响应式引擎与 6 组黄金分辨率矩阵', () {
    test('精准覆盖 6 组黄金分辨率 + 平板横屏 1024×768 + 手机横屏保护', () {
      // 1. 320×640 极窄屏手机
      final narrow = AppWindowSpec.fromSize(const Size(320, 640));
      expect(narrow.sizeClass, AppWindowSizeClass.compactNarrow);
      expect(narrow.isTabletDevice, isFalse);
      expect(narrow.useLeftNavRail, isFalse);
      expect(narrow.horizontalPadding, 16.0);
      expect(narrow.albumGridColumns, 2);
      expect(
        List<int>.generate(5, narrow.timelineColumnsForDetent),
        <int>[2, 3, 4, 1, 1],
      );

      // 2. 390×844 标准手机竖屏
      final phone390 = AppWindowSpec.fromSize(const Size(390, 844));
      expect(phone390.sizeClass, AppWindowSizeClass.compactPhone);
      expect(phone390.isStandardPhonePortrait, isTrue);
      expect(phone390.isTabletDevice, isFalse);
      expect(phone390.useLeftNavRail, isFalse);
      expect(phone390.horizontalPadding, 20.0);
      expect(phone390.contentMaxWidth, double.infinity);
      expect(
        List<int>.generate(5, phone390.timelineColumnsForDetent),
        <int>[2, 3, 4, 1, 1],
      );

      // 3. 430×932 大屏手机竖屏
      final phone430 = AppWindowSpec.fromSize(const Size(430, 932));
      expect(phone430.sizeClass, AppWindowSizeClass.compactPhone);
      expect(phone430.isTabletDevice, isFalse);
      expect(phone430.useLeftNavRail, isFalse);
      expect(
        List<int>.generate(5, phone430.timelineColumnsForDetent),
        <int>[2, 3, 4, 1, 1],
      );

      // 4. 768×1024 平板竖屏
      final tabPort = AppWindowSpec.fromSize(const Size(768, 1024));
      expect(tabPort.sizeClass, AppWindowSizeClass.tabletPortrait);
      expect(tabPort.isTabletDevice, isTrue);
      expect(tabPort.useLeftNavRail, isFalse);
      expect(tabPort.contentMaxWidth, 760.0);
      expect(tabPort.horizontalPadding, 24.0);
      expect(tabPort.albumGridColumns, 3);
      expect(
        List<int>.generate(5, tabPort.timelineColumnsForDetent),
        <int>[3, 4, 5, 2, 2],
      );

      // 5. 1024×768 平板横屏
      final tabLand = AppWindowSpec.fromSize(const Size(1024, 768));
      expect(tabLand.sizeClass, AppWindowSizeClass.tabletLandscape);
      expect(tabLand.isTabletDevice, isTrue);
      expect(tabLand.useLeftNavRail, isTrue);
      expect(tabLand.navRailWidth, 80.0);
      expect(
        List<int>.generate(5, tabLand.timelineColumnsForDetent),
        <int>[4, 6, 8, 3, 3],
      );

      // 6. 1280×800 平板横屏（超宽档）
      final ultra = AppWindowSpec.fromSize(const Size(1280, 800));
      expect(ultra.sizeClass, AppWindowSizeClass.ultraWide);
      expect(ultra.isTabletDevice, isTrue);
      expect(ultra.useLeftNavRail, isTrue);
      expect(ultra.navRailWidth, 80.0);
      expect(
        List<int>.generate(5, ultra.timelineColumnsForDetent),
        <int>[4, 6, 8, 3, 3],
      );

      // 7. 840×840 折叠屏展开态
      final foldable = AppWindowSpec.fromSize(const Size(840, 840));
      expect(foldable.sizeClass, AppWindowSizeClass.tabletPortrait);
      expect(foldable.isTabletDevice, isTrue);
      expect(foldable.useLeftNavRail, isFalse);
      expect(foldable.contentMaxWidth, 760.0);
      expect(
        List<int>.generate(5, foldable.timelineColumnsForDetent),
        <int>[3, 4, 5, 2, 2],
      );

      // 8. 手机横屏看图 844×390 不误判为平板，不启用左侧轨
      final phoneLandscape = AppWindowSpec.fromSize(const Size(844, 390));
      expect(phoneLandscape.isTabletDevice, isFalse);
      expect(phoneLandscape.useLeftNavRail, isFalse);

      // 9. LayoutBuilder 约束构造同样精准
      final fromConstraints = AppWindowSpec.fromConstraints(
        const BoxConstraints(maxWidth: 1280, maxHeight: 800),
      );
      expect(fromConstraints, ultra);
    });
  });

  group('Group 2: 屏幕方向分治（平板四向自由旋转 vs 手机日常竖屏锁）', () {
    test('平板解锁四向旋转且退出看图绝不强掰回竖屏；手机退出看图恢复竖屏锁', () async {
      // 1) 平板（1280×800）：默认四向自由旋转
      await ViewerDisplayController.applyAppDefaultOrientations(
        logicalSize: const Size(1280, 800),
      );
      expect(ViewerDisplayController.isTabletDevice, isTrue);
      expect(
        ViewerDisplayController.lastAppliedOrientations,
        ViewerDisplayController.allOrientations,
      );
      expect(recordedOrientationCalls.last, hasLength(4));

      // 进入看图页 + 退出看图页 -> 平板仍保持四向自由旋转，绝不强掰回竖屏！
      await ViewerDisplayController.acquireLandscapeSupport();
      await ViewerDisplayController.releaseLandscapeSupport();
      expect(
        ViewerDisplayController.lastAppliedOrientations,
        ViewerDisplayController.allOrientations,
      );
      expect(
        recordedOrientationCalls.last,
        containsAll(<String>[
          'DeviceOrientation.portraitUp',
          'DeviceOrientation.portraitDown',
          'DeviceOrientation.landscapeLeft',
          'DeviceOrientation.landscapeRight',
        ]),
      );

      // 2) 手机（390×844）：日常竖屏锁，进看图解锁横屏，退看图恢复竖屏锁
      recordedOrientationCalls.clear();
      await ViewerDisplayController.applyAppDefaultOrientations(
        logicalSize: const Size(390, 844),
      );
      expect(ViewerDisplayController.isTabletDevice, isFalse);
      expect(
        ViewerDisplayController.lastAppliedOrientations,
        ViewerDisplayController.portraitOnly,
      );

      await ViewerDisplayController.acquireLandscapeSupport();
      expect(
        ViewerDisplayController.lastAppliedOrientations,
        containsAll(<DeviceOrientation>[
          DeviceOrientation.portraitUp,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
      );

      await ViewerDisplayController.releaseLandscapeSupport();
      expect(
        ViewerDisplayController.lastAppliedOrientations,
        ViewerDisplayController.portraitOnly,
      );

      // 3) 折叠屏外屏 -> 展开内屏 -> 合盖外屏，方向策略自动随尺寸切换
      await ViewerDisplayController.syncDeviceLogicalSize(const Size(840, 840));
      expect(ViewerDisplayController.isTabletDevice, isTrue);
      expect(
        ViewerDisplayController.lastAppliedOrientations,
        ViewerDisplayController.allOrientations,
      );
      await ViewerDisplayController.syncDeviceLogicalSize(const Size(390, 844));
      expect(ViewerDisplayController.isTabletDevice, isFalse);
      expect(
        ViewerDisplayController.lastAppliedOrientations,
        ViewerDisplayController.portraitOnly,
      );
    });
  });

  group('Group 3: 6 组分辨率 HomeShellPage 导航轨/Dock 切换、版心与双栏零溢出', () {
    final List<({String name, Size size, bool expectRail, bool expectTablet})>
    matrix = <({String name, Size size, bool expectRail, bool expectTablet})>[
      (
        name: '320x640 极窄手机',
        size: const Size(320, 640),
        expectRail: false,
        expectTablet: false,
      ),
      (
        name: '390x844 标准手机',
        size: const Size(390, 844),
        expectRail: false,
        expectTablet: false,
      ),
      (
        name: '430x932 大屏手机',
        size: const Size(430, 932),
        expectRail: false,
        expectTablet: false,
      ),
      (
        name: '768x1024 平板竖屏',
        size: const Size(768, 1024),
        expectRail: false,
        expectTablet: true,
      ),
      (
        name: '1280x800 平板横屏',
        size: const Size(1280, 800),
        expectRail: true,
        expectTablet: true,
      ),
      (
        name: '840x840 折叠屏展开',
        size: const Size(840, 840),
        expectRail: false,
        expectTablet: true,
      ),
    ];

    for (final entry in matrix) {
      testWidgets('HomeShellPage 在 ${entry.name} 下零 overflow 且导航形态准确', (
        tester,
      ) async {
        tester.view.physicalSize = entry.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final stores = await _createPopulatedStores(tempDir);
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: HomeShellPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 450);
        expect(tester.takeException(), isNull);

        if (entry.expectRail) {
          // 平板横屏：80dp 左侧悬浮导航轨 + 48dp 轻顶栏 + 左右 40/60 双栏
          expect(find.byType(DeskFloatingNavRail), findsOneWidget);
          expect(find.byType(HomeFloatingDock), findsNothing);
          expect(
            tester.getSize(find.byKey(const Key('desk_floating_nav_rail'))).width,
            closeTo(80.0, 0.5),
          );
          expect(
            find.byKey(const Key('home_vault_secret_title')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('desk_rail_partner_presence_dot')),
            findsOneWidget,
          );
          expect(
            tester
                .getSize(find.byKey(const Key('home_compact_landscape_header')))
                .height,
            closeTo(52.0, 0.5),
          );

          // 双栏校验：左桌台 40% + 右相册墙 60%，主相框总高 <= 52% 视口高
          expect(
            find.byKey(const Key('desk_tablet_landscape_dual_pane')),
            findsOneWidget,
          );
          final leftSize = tester.getSize(
            find.byKey(const Key('desk_landscape_left_pane')),
          );
          final rightSize = tester.getSize(
            find.byKey(const Key('desk_landscape_right_pane')),
          );
          expect(
            leftSize.width / (leftSize.width + rightSize.width),
            closeTo(0.40, 0.03),
          );
          final mainFrameSize = tester.getSize(
            find.byKey(const Key('desk_main_frame_stage')),
          );
          expect(
            mainFrameSize.height,
            lessThanOrEqualTo(entry.size.height * 0.52 + 1.0),
          );

          // 验证切换全部 3 个主 Tab 均零异常
          await tester.tap(find.byKey(const Key('dock_tab_timeline')));
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(const Key('timeline_landscape_single_row_controls')),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          await tester.tap(find.byKey(const Key('dock_tab_moments')));
          await _pumpFrames(tester, 300);
          expect(tester.takeException(), isNull);

          await tester.tap(find.byKey(const Key('dock_tab_albums')));
          await _pumpFrames(tester, 300);
          expect(tester.takeException(), isNull);
        } else {
          // 手机 & 平板竖屏：底部 HomeFloatingDock
          expect(find.byType(HomeFloatingDock), findsOneWidget);
          expect(find.byType(DeskFloatingNavRail), findsNothing);
          expect(
            find.byKey(const Key('desk_tablet_landscape_dual_pane')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('home_vault_secret_title')),
            findsOneWidget,
          );

          if (entry.expectTablet) {
            // 平板竖屏：Dock 居中限宽 <= 420dp，刊头对齐 760dp，主相框限宽 <= 620dp
            expect(
              tester
                  .getSize(find.byKey(const Key('home_floating_dock_tablet_bounds')))
                  .width,
              lessThanOrEqualTo(420.5),
            );
            expect(
              tester
                  .getSize(find.byKey(const Key('home_header_tablet_bounds')))
                  .width,
              lessThanOrEqualTo(760.5),
            );
            expect(
              tester
                  .getSize(
                    find.byKey(const Key('desk_tablet_portrait_main_frame_bounds')),
                  )
                  .width,
              lessThanOrEqualTo(620.5),
            );
          } else {
            // 手机竖屏 100% 零平板约束容器入侵
            expect(
              find.byKey(const Key('home_floating_dock_tablet_bounds')),
              findsNothing,
            );
            expect(
              find.byKey(const Key('home_header_tablet_bounds')),
              findsNothing,
            );
            expect(
              find.byKey(const Key('desk_tablet_portrait_main_frame_bounds')),
              findsNothing,
            );
          }
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    }
  });

  group('Group 4: 时间线自适应多列（手机 2/3/4 · 平板竖 3/4/5 · 平板横 4/6/8 + 月/年多列）', () {
    testWidgets('平板竖屏与平板横屏时间线自动采用对应列数与月/年多列网格', (tester) async {
      final stores = await _createPopulatedStores(tempDir);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);
      final entries = stores.lib.allPhotoEntries();
      final theme = _testTheme();
      final hiddenId = ValueNotifier<String?>(null);
      addTearDown(hiddenId.dispose);

      // 1) 平板竖屏 768×1024 -> 列数胶囊显示 3列 / 4列 / 5列，按月/按年 2 列
      tester.view.physicalSize = const Size(768, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      int cols = 3;
      List<LibraryPhotoEntry> currentEntries = entries;
      late StateSetter outerSetState;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              outerSetState = setState;
              return Scaffold(
                body: HomeTimelineView(
                  theme: theme,
                  interactionStore: stores.mem,
                  filteredEntries: currentEntries,
                  entriesForFilter: (_) => currentEntries,
                  gridColumns: cols,
                  timelineFilter: TimelineFilter.all,
                  isSelecting: false,
                  selectedCompositeKeys: const <String>{},
                  hiddenSourcePhotoId: hiddenId,
                  safeBottom: 0,
                  compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
                  onGridColumnsChanged: (next) => setState(() => cols = next),
                  onToggleSelecting: () {},
                  onFilterChanged: (_) {},
                  onEmptyActionTap: () {},
                  onToggleSelectEntry: (_, _) {},
                  onStartSelectEntry: (_) {},
                ),
              );
            },
          ),
        ),
      );
      await _pumpFrames(tester, 250);
      expect(find.byKey(const Key('timeline_grid_columns_3')), findsOneWidget);
      expect(find.byKey(const Key('timeline_grid_columns_4')), findsOneWidget);
      expect(find.byKey(const Key('timeline_grid_columns_5')), findsOneWidget);

      await tester.tap(find.byKey(const Key('timeline_zoom_month')));
      await _pumpFrames(tester, 250);
      final monthGridPortrait = tester.widget<SliverGrid>(
        find.byKey(const Key('timeline_adaptive_month_grid')),
      );
      expect(
        (monthGridPortrait.gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        2,
      );

      await tester.tap(find.byKey(const Key('timeline_zoom_year')));
      await _pumpFrames(tester, 250);
      final yearGridPortrait = tester.widget<SliverGrid>(
        find.byKey(const Key('timeline_adaptive_year_grid')),
      );
      expect(
        (yearGridPortrait.gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        2,
      );

      // 2) 旋转到平板横屏 1280×800 -> 单行筛选与列数控制 + 4列/6列/8列；
      //    V11.5 防黑洞新契约：仅 2 个年份时动态收紧为 2 列（消除右侧 1/3 黑洞），>= 3 年时展开满 3 列。
      tester.view.physicalSize = const Size(1280, 800);
      await _pumpFrames(tester, 300);
      expect(
        find.byKey(const Key('timeline_landscape_single_row_controls')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('timeline_grid_columns_4')), findsOneWidget);
      expect(find.byKey(const Key('timeline_grid_columns_6')), findsOneWidget);
      expect(find.byKey(const Key('timeline_grid_columns_8')), findsOneWidget);

      final yearGridTwoYears = tester.widget<SliverGrid>(
        find.byKey(const Key('timeline_adaptive_year_grid')),
      );
      expect(
        (yearGridTwoYears.gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        2,
      );

      // 补入第 3 个年份（2023）照片，验证 >= 3 年时平板横屏完整展开 3 列
      final p2023 = _writeTempPng(tempDir, 'v11_2023.png');
      stores.lib.createAlbum(
        title: '初遇那年',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            id: 'tp_2023',
            path: p2023,
            caption: '海边夕阳',
            location: '厦门',
            dateLabel: '2023.06.01',
            takenAtMs: DateTime(2023, 6, 1, 18, 0).millisecondsSinceEpoch,
          ),
        ],
      );
      outerSetState(() {
        currentEntries = stores.lib.allPhotoEntries();
      });
      await _pumpFrames(tester, 250);

      final yearGridThreeYears = tester.widget<SliverGrid>(
        find.byKey(const Key('timeline_adaptive_year_grid')),
      );
      expect(
        (yearGridThreeYears.gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        3,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Group 5: GalleryModalSheet 自适应形态（手机底栏 / 平板竖限宽540 / 平板横弹窗560与右侧420抽屉）', () {
    test('resolveGallerySheetPresentation 纯函数覆盖全组合', () {
      final phone = AppWindowSpec.fromSize(const Size(390, 844));
      final tabPort = AppWindowSpec.fromSize(const Size(768, 1024));
      final tabLand = AppWindowSpec.fromSize(const Size(1280, 800));

      expect(
        resolveGallerySheetPresentation(
          spec: phone,
          requested: GallerySheetPresentation.dialog,
        ),
        GallerySheetPresentation.bottomSheet,
      );
      expect(
        resolveGallerySheetPresentation(
          spec: tabPort,
          requested: GallerySheetPresentation.auto,
        ),
        GallerySheetPresentation.bottomSheet,
      );
      expect(
        resolveGallerySheetPresentation(
          spec: tabLand,
          requested: GallerySheetPresentation.auto,
          maxHeightFactor: 0.68,
        ),
        GallerySheetPresentation.dialog,
      );
      expect(
        resolveGallerySheetPresentation(
          spec: tabLand,
          requested: GallerySheetPresentation.auto,
          maxHeightFactor: 0.88,
        ),
        GallerySheetPresentation.sideDrawer,
      );
      expect(
        resolveGallerySheetPresentation(
          spec: tabLand,
          requested: GallerySheetPresentation.sideDrawer,
        ),
        GallerySheetPresentation.sideDrawer,
      );
    });

    testWidgets('手机底部 Sheet / 平板竖屏 540dp 限宽 / 平板横屏 560dp 居中弹窗与 420dp 右侧全高抽屉', (
      tester,
    ) async {
      final theme = _testTheme();
      late BuildContext hostCtx;

      Future<void> pumpHost(Size size) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  hostCtx = ctx;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );
        await tester.pump();
      }

      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1) 手机 390×844：底部 Sheet 占满宽
      await pumpHost(const Size(390, 844));
      showGalleryModalSheet<void>(
        context: hostCtx,
        theme: theme,
        title: '手机弹层',
        sheetKey: const Key('test_phone_sheet'),
        builder: (_) => const SizedBox(height: 120, child: Text('手机内容')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_sheet_handle')), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('test_phone_sheet'))).width,
        closeTo(390.0, 1.0),
      );
      Navigator.of(hostCtx).pop();
      await tester.pumpAndSettle();

      // 2) 平板竖屏 768×1024：居中限宽 <= 540dp 底部 Sheet
      await pumpHost(const Size(768, 1024));
      showGalleryModalSheet<void>(
        context: hostCtx,
        theme: theme,
        title: '平板竖屏弹层',
        sheetKey: const Key('test_tab_portrait_sheet'),
        builder: (_) => const SizedBox(height: 140, child: Text('竖屏内容')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_sheet_handle')), findsOneWidget);
      final portraitRect = tester.getRect(
        find.byKey(const Key('test_tab_portrait_sheet')),
      );
      expect(portraitRect.width, lessThanOrEqualTo(540.5));
      expect(portraitRect.center.dx, closeTo(384.0, 2.0));
      Navigator.of(hostCtx).pop();
      await tester.pumpAndSettle();

      // 3) 平板横屏 1280×800：居中精装弹窗（maxWidth: 560dp）
      await pumpHost(const Size(1280, 800));
      showGalleryModalSheet<void>(
        context: hostCtx,
        theme: theme,
        title: '精装居中弹窗',
        presentation: GallerySheetPresentation.dialog,
        builder: (_) => const SizedBox(height: 180, child: Text('居中弹窗内容')),
      );
      await tester.pumpAndSettle();
      final dialogRect = tester.getRect(
        find.byKey(const Key('gallery_modal_dialog_surface')),
      );
      expect(dialogRect.width, lessThanOrEqualTo(560.5));
      expect(dialogRect.center.dx, closeTo(640.0, 2.0));
      Navigator.of(hostCtx).pop();
      await tester.pumpAndSettle();

      // 4) 平板横屏 1280×800：右侧全高滑入抽屉（width: 420dp，左缘 0.6px 描边）
      showGalleryModalSheet<void>(
        context: hostCtx,
        theme: theme,
        title: '右侧抽屉面板',
        presentation: GallerySheetPresentation.sideDrawer,
        builder: (_) => const Text('抽屉列表内容'),
      );
      await tester.pumpAndSettle();
      final drawerFinder = find.byKey(
        const Key('gallery_modal_side_drawer_surface'),
      );
      final drawerRect = tester.getRect(drawerFinder);
      expect(drawerRect.width, closeTo(420.0, 0.5));
      expect(drawerRect.height, closeTo(800.0, 0.5));
      expect(drawerRect.right, closeTo(1280.0, 0.5));
      final drawerBox =
          tester.widget<Container>(drawerFinder).decoration as BoxDecoration;
      final border = drawerBox.border as Border;
      expect(border.left.width, closeTo(0.6, 0.05));
      Navigator.of(hostCtx).pop();
      await tester.pumpAndSettle();
    });
  });

  group('Group 6: 叠牌两段式触感重塑（DeskAlbumDeckStack + CardSwapStack + 左右轻划 + 音效开关）', () {
    testWidgets('DeskAlbumDeckStack 22dp 迟滞蓄力微震 + 双脉冲落卡 + 纸片音效 + 左右轻划互不冲突', (
      tester,
    ) async {
      final p1 = _writeTempPng(tempDir, 'deck_1.png');
      final p2 = _writeTempPng(tempDir, 'deck_2.png');
      final p3 = _writeTempPng(tempDir, 'deck_3.png');
      final albums = <AlbumModel>[
        AlbumModel(
          albumId: 'a1',
          title: '第一本',
          date: '2025.01.01',
          subtitle: '',
          coupleLabel: '我们',
          coverPhotoId: 'd1',
          closingLine: '',
          photos: <PhotoItem>[_makePhoto(id: 'd1', path: p1)],
        ),
        AlbumModel(
          albumId: 'a2',
          title: '第二本',
          date: '2025.02.01',
          subtitle: '',
          coupleLabel: '我们',
          coverPhotoId: 'd2',
          closingLine: '',
          photos: <PhotoItem>[_makePhoto(id: 'd2', path: p2)],
        ),
        AlbumModel(
          albumId: 'a3',
          title: '第三本',
          date: '2025.03.01',
          subtitle: '',
          coupleLabel: '我们',
          coverPhotoId: 'd3',
          closingLine: '',
          photos: <PhotoItem>[_makePhoto(id: 'd3', path: p3)],
        ),
      ];

      final theme = _testTheme();
      final hapticsLog = <HapticCue>[];
      final soundLog = <AppSoundEffect>[];
      int focusedIdx = 0;
      bool soundEnabled = true;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Center(
                child: DeskAlbumDeckStack(
                  albums: albums,
                  focusedIndex: focusedIdx,
                  theme: theme,
                  screenWidth: 390,
                  devicePixelRatio: 1.0,
                  soundEnabled: soundEnabled,
                  onHapticCue: hapticsLog.add,
                  onSoundEffect: soundLog.add,
                  onFocusChanged: (next) => setState(() => focusedIdx = next),
                  onOpenAlbum: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final deckFinder = find.byKey(const Key('desk_album_deck'));
      final center = tester.getCenter(deckFinder);

      // 1) 垂直拖拽越过 22dp -> 仅触发 1 次 preDetentTension；边界来回微抖不重复震；松手触发 polaroidDrop + paperFlip
      final gVert = await tester.startGesture(center);
      await gVert.moveBy(const Offset(0, -19)); // 突破 slop 进入垂直拖拽
      await tester.pump();
      await gVert.moveBy(const Offset(0, -10)); // 原始位移 10dp < 22dp
      await tester.pump();
      expect(hapticsLog, isEmpty);

      await gVert.moveBy(const Offset(0, -15)); // 原始位移 25dp >= 22dp -> 命中蓄力微震！
      await tester.pump();
      expect(hapticsLog, <HapticCue>[HapticCue.preDetentTension]);

      // 在 22..29dp 间小幅抖动绝不重复震（迟滞保护）
      await gVert.moveBy(const Offset(0, 4)); // 21dp（>14dp 未重武装）
      await tester.pump();
      await gVert.moveBy(const Offset(0, -6)); // 27dp
      await tester.pump();
      expect(hapticsLog, <HapticCue>[HapticCue.preDetentTension]);

      // 松手落卡 -> 触发 polaroidDrop + paperFlip 并切至索引 1
      await gVert.up();
      await _pumpFrames(tester, 420);
      expect(
        hapticsLog,
        <HapticCue>[HapticCue.preDetentTension, HapticCue.polaroidDrop],
      );
      expect(soundLog, <AppSoundEffect>[AppSoundEffect.paperFlip]);
      expect(focusedIdx, 1);

      // 2) 左划切下一本（1 -> 2）
      hapticsLog.clear();
      soundLog.clear();
      await tester.drag(deckFinder, const Offset(-64, 0));
      await _pumpFrames(tester, 420);
      expect(focusedIdx, 2);
      expect(hapticsLog, contains(HapticCue.preDetentTension));
      expect(hapticsLog, contains(HapticCue.polaroidDrop));
      expect(soundLog, <AppSoundEffect>[AppSoundEffect.paperFlip]);

      // 3) 右划切上一本（2 -> 1）
      hapticsLog.clear();
      soundLog.clear();
      await tester.drag(deckFinder, const Offset(64, 0));
      await _pumpFrames(tester, 420);
      expect(focusedIdx, 1);
      expect(hapticsLog, contains(HapticCue.polaroidDrop));
      expect(soundLog, <AppSoundEffect>[AppSoundEffect.paperFlip]);

      // 4) 关闭音效开关（soundEnabled=false）后轻点换卡：仍震动 polaroidDrop，0 音效
      hapticsLog.clear();
      soundLog.clear();
      soundEnabled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Center(
                child: DeskAlbumDeckStack(
                  albums: albums,
                  focusedIndex: focusedIdx,
                  theme: theme,
                  screenWidth: 390,
                  devicePixelRatio: 1.0,
                  soundEnabled: soundEnabled,
                  onHapticCue: hapticsLog.add,
                  onSoundEffect: soundLog.add,
                  onFocusChanged: (next) => setState(() => focusedIdx = next),
                  onOpenAlbum: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(deckFinder);
      await _pumpFrames(tester, 420);
      expect(focusedIdx, 2);
      expect(hapticsLog, <HapticCue>[HapticCue.polaroidDrop]);
      expect(soundLog, isEmpty);

      // 5) 默认 SoundService 路径下全局静音同样零发声
      recordedHaptics.clear();
      recordedSfx.clear();
      await SoundService.instance.setMuted(true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DeskAlbumDeckStack(
                albums: albums,
                focusedIndex: 0,
                theme: theme,
                screenWidth: 390,
                devicePixelRatio: 1.0,
                soundEnabled: true,
                onFocusChanged: (_) {},
                onOpenAlbum: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.tap(deckFinder);
      await _pumpFrames(tester, 420);
      expect(recordedHaptics, contains('polaroid_drop'));
      expect(recordedSfx, isEmpty);

      // 解除静音后恢复触发 paper_flip
      await SoundService.instance.setMuted(false);
      await tester.tap(deckFinder);
      await _pumpFrames(tester, 420);
      expect(recordedSfx, contains('paper_flip'));
    });

    testWidgets('CardSwapStack 22dp 迟滞蓄力微震 + 双脉冲 polaroidDrop + paperFlip 音效', (
      tester,
    ) async {
      final p1 = _writeTempPng(tempDir, 'csw_1.png');
      final p2 = _writeTempPng(tempDir, 'csw_2.png');
      final p3 = _writeTempPng(tempDir, 'csw_3.png');
      final photos = <PhotoItem>[
        _makePhoto(id: 'c1', path: p1),
        _makePhoto(id: 'c2', path: p2),
        _makePhoto(id: 'c3', path: p3),
      ];
      final hapticsLog = <HapticCue>[];
      final soundLog = <AppSoundEffect>[];
      int frontIdx = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: CardSwapStack(
                photos: photos,
                theme: _testTheme(),
                screenWidth: 390,
                devicePixelRatio: 1.0,
                onHapticCue: hapticsLog.add,
                onSoundEffect: soundLog.add,
                onFrontPhotoChanged: (idx) => frontIdx = idx,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final stackFinder = find.byType(CardSwapStack);
      final g = await tester.startGesture(tester.getCenter(stackFinder));
      await g.moveBy(const Offset(0, -19));
      await tester.pump();
      await g.moveBy(const Offset(0, -25));
      await tester.pump();
      expect(hapticsLog, <HapticCue>[HapticCue.preDetentTension]);

      // 迟滞区小抖不重震
      await g.moveBy(const Offset(0, 4));
      await tester.pump();
      await g.moveBy(const Offset(0, -6));
      await tester.pump();
      expect(hapticsLog, <HapticCue>[HapticCue.preDetentTension]);

      await g.up();
      await _pumpFrames(tester, 420);
      expect(
        hapticsLog,
        <HapticCue>[HapticCue.preDetentTension, HapticCue.polaroidDrop],
      );
      expect(soundLog, <AppSoundEffect>[AppSoundEffect.paperFlip]);
      expect(frontIdx, 1);

      // 轻点继续切下一张并触发双脉冲与纸片音
      hapticsLog.clear();
      soundLog.clear();
      await tester.tap(stackFinder);
      await _pumpFrames(tester, 420);
      expect(hapticsLog, <HapticCue>[HapticCue.polaroidDrop]);
      expect(soundLog, <AppSoundEffect>[AppSoundEffect.paperFlip]);
      expect(frontIdx, 2);
    });
  });
}
