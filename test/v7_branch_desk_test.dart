import 'dart:io';
import 'dart:math' as math;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album/desk_album_layout.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home/home_album_cards.dart';
import 'package:couple_photo_prototype/pages/home/home_floating_dock.dart';
import 'package:couple_photo_prototype/pages/home/layouts/desk_home_view.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/motion_moments_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/framed_photo_shell.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/silk_shader_canvas.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  await tester.pump();
  const step = Duration(milliseconds: 60);
  final count = (totalMs / 60).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

Future<void> _runZeroError(
  WidgetTester tester,
  String label,
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final errorLogs = <String>[];
  final prev = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
    errorLogs.add(details.toString());
  };
  try {
    await body();
  } finally {
    FlutterError.onError = prev;
  }
  final uncaught = tester.takeException();
  expect(
    errors,
    isEmpty,
    reason: '$label 捕获到 FlutterError:\n${errorLogs.join('\n---\n')}',
  );
  expect(uncaught, isNull, reason: '$label 发生未捕获异常: $uncaught');
}

Widget _wrapViewport({
  required Size size,
  required double textScale,
  required Widget child,
  bool disableAnimations = false,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      textScaler: TextScaler.linear(textScale),
      disableAnimations: disableAnimations,
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: inner ?? const SizedBox.shrink(),
      ),
      home: child,
    ),
  );
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory tempDir;
  late String photoPath;
  late List<String> recordedHaptics;
  late Map<String, String> memoryFiles;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v7_branch_desk_test_');
    photoPath = await writeTempTestPhoto(tempDir);
  });

  tearDownAll(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  setUp(() {
    recordedHaptics = <String>[];
    memoryFiles = <String, String>{};
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final file = (args?['fileName'] as String?) ?? 'default';
      if (call.method == 'read') return memoryFiles[file];
      if (call.method == 'write') {
        memoryFiles[file] = args!['content'] as String;
        return true;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (call) async {
      if (call.method == 'play') {
        final args = call.arguments as Map<dynamic, dynamic>?;
        final cue = args?['cue'];
        if (cue is String) recordedHaptics.add(cue);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'deletePhotoFile') return true;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
  });

  Future<({AlbumLibraryStore lib, MemoryInteractionStore mem})> createDeskStores({
    int albumCount = 3,
    bool withMotion = true,
    bool withCapsule = true,
    String coupleLabel = '极长情侣名星辰小满与海风阿泽并肩记',
  }) async {
    memoryFiles.clear();
    final now = DateTime.now();
    final lastYear = DateTime(
      now.year - 1,
      now.month,
      now.month == 2 && now.day == 29 ? 28 : now.day,
    );
    final lastYearDate =
        '${lastYear.year.toString().padLeft(4, '0')}.'
        '${lastYear.month.toString().padLeft(2, '0')}.'
        '${lastYear.day.toString().padLeft(2, '0')}';

    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    await lib.load();
    await mem.load();
    lib.updateCoupleProfile(
      coupleLabel: coupleLabel,
      anniversaryDate: '2024.01.01',
      signature: '阳光正好洒在桌面上，把这一刻装裱成永远不过期的实体相纸',
    );

    for (var idx = 0; idx < albumCount; idx++) {
      final isLive = withMotion && idx == 0;
      lib.createAlbum(
        title: idx == 0
            ? '海边日落相框'
            : idx == 1
                ? '山野茶屋午后'
                : '冬日窗边咖啡馆第$idx辑',
        subtitle: '第 $idx 本桌面相册副标题',
        date: withCapsule && idx == 0 ? lastYearDate : '2026.05.2${idx + 1}',
        category: idx.isEven ? '旅行' : '日常',
        isPinned: idx == 0,
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'desk_p_${idx}_0',
            assetPath: photoPath,
            timeLabel: '16:2$idx',
            dateLabel: withCapsule && idx == 0 ? lastYearDate : '2026.05.20',
            caption: '桌面相纸描述 $idx-0',
            aspectHint: 'landscape',
            location: '南澳灯塔草坪',
            mediaType: isLive ? 'motion_photo' : 'still',
            motionVideoPath:
                isLive ? '/private/user_photos/desk_live_$idx.motion.mp4' : null,
            takenTimeSource: 'exif',
            isLightTone: true,
          ),
          PhotoItem(
            id: 'desk_p_${idx}_1',
            assetPath: photoPath,
            timeLabel: '17:1$idx',
            dateLabel: '2026.05.20',
            caption: '桌面相纸描述 $idx-1',
            aspectHint: 'portrait',
            location: '木栈道转角',
            isLightTone: false,
          ),
        ],
      );
    }
    lib.clearRecentlyAddedMarkers();
    return (lib: lib, mem: mem);
  }

  testWidgets('1. 320 / 360 / 600 宽三屏幕阳光桌面陈列台与台历便签单行零溢出', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final viewports = <({Size size, double scale})>[
      (size: const Size(320, 568), scale: 1.4),
      (size: const Size(360, 780), scale: 1.3),
      (size: const Size(600, 960), scale: 1.2),
    ];

    for (final vp in viewports) {
      final label = '${vp.size.width.toInt()}x${vp.size.height.toInt()} @${vp.scale}x';
      await _runZeroError(tester, label, () async {
        tester.view.physicalSize = vp.size;
        tester.view.devicePixelRatio = 1.0;

        final stores = await createDeskStores(albumCount: 3);
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);

        await tester.pumpWidget(
          _wrapViewport(
            size: vp.size,
            textScale: vp.scale,
            child: HomeShellPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
            ),
          ),
        );
        await _pumpFrames(tester, 420);

        expect(find.byType(DeskSunlightOverlay), findsOneWidget);
        expect(find.byKey(const Key('desk_main_frame_stage')), findsOneWidget);
        expect(find.bySemanticsLabel('放映回忆'), findsOneWidget);

        // 320x568 @1.4x 极窄矮屏且存在胶囊时，下排把玩小物可能刚好在首屏下缘，先滚动进视野再校验
        final deckFinder = find.byKey(const Key('desk_album_deck'));
        await tester.scrollUntilVisible(
          deckFinder,
          120,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView).first,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await _pumpFrames(tester, 180);

        expect(deckFinder, findsOneWidget);
        final memoCardFinder = find.byKey(const Key('desk_calendar_memo_card'));
        await tester.scrollUntilVisible(
          memoCardFinder,
          120,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView).first,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await _pumpFrames(tester, 180);
        expect(memoCardFinder, findsOneWidget);

        // 在台历便签卡中能找到相伴天数数字及动态瞬间入口
        final memoTexts = tester
            .widgetList<Text>(
              find.descendant(of: memoCardFinder, matching: find.byType(Text)),
            )
            .map((t) => t.data)
            .toList();
        final memoMotionChip = find.text('动态瞬间 · 1 帧');
        expect(memoMotionChip, findsOneWidget, reason: '$label memoTexts=$memoTexts');
        await tester.ensureVisible(memoMotionChip);
        await _pumpFrames(tester, 180);
        await tester.tap(memoMotionChip);
        await _pumpFrames(tester, 400);
        expect(find.byType(MotionMomentsPage), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    }
  });

  testWidgets('2. 抽牌切换联动中央主相框 + polaroidDrop 触感 + 减弱动效兼容', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskDeckCycle', () async {
      final stores = await createDeskStores(albumCount: 3, withCapsule: false);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      final mainStage = find.byKey(const Key('desk_main_frame_stage'));
      final firstTitle = stores.lib.albums[0].title;
      final secondTitle = stores.lib.albums[1].title;
      final thirdTitle = stores.lib.albums[2].title;
      expect(
        find.descendant(of: mainStage, matching: find.text(firstTitle)),
        findsOneWidget,
      );

      // 1) 轻点左下相纸叠，抽出顶层相纸并切换中央主相框到第 2 本
      recordedHaptics.clear();
      await tester.tap(find.byKey(const Key('desk_album_deck')));
      await _pumpFrames(tester, 520);

      expect(recordedHaptics, contains('polaroid_drop'));
      expect(
        find.descendant(of: mainStage, matching: find.text(secondTitle)),
        findsOneWidget,
      );

      // 2) 垂直轻划相纸叠，继续切换到第 3 本
      recordedHaptics.clear();
      await tester.fling(
        find.byKey(const Key('desk_album_deck')),
        const Offset(0, -140),
        600,
      );
      await _pumpFrames(tester, 520);

      expect(recordedHaptics, contains('polaroid_drop'));
      expect(
        find.descendant(of: mainStage, matching: find.text(thirdTitle)),
        findsOneWidget,
      );

      // 3) 减弱动效模式下再次抽牌应直接循环回到第 1 本，无动画误差
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          disableAnimations: true,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 200);
      final titlesBeforeTap = tester
          .widgetList<Text>(
            find.descendant(of: mainStage, matching: find.byType(Text)),
          )
          .map((t) => t.data)
          .toList();
      await tester.tap(find.byKey(const Key('desk_album_deck')));
      await _pumpFrames(tester, 200);
      final titlesAfterTap = tester
          .widgetList<Text>(
            find.descendant(of: mainStage, matching: find.byType(Text)),
          )
          .map((t) => t.data)
          .toList();

      expect(
        find.descendant(of: mainStage, matching: find.text(firstTitle)),
        findsOneWidget,
        reason: 'before=$titlesBeforeTap after=$titlesAfterTap',
      );
    });
  });

  testWidgets('3. 0/1 本相册及删除当前桌立相框对应相册时的安全降级', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskBoundarySafety', () async {
      final stores = await createDeskStores(
        albumCount: 2,
        withCapsule: false,
        withMotion: false,
      );
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 先切换到第 2 本「山野茶屋午后」
      await tester.tap(find.byKey(const Key('desk_album_deck')));
      await _pumpFrames(tester, 450);

      final mainStage = find.byKey(const Key('desk_main_frame_stage'));
      expect(
        find.descendant(of: mainStage, matching: find.text('山野茶屋午后')),
        findsOneWidget,
      );

      // 删除当前正处于桌立主相框中的第 2 本相册 -> 必须安全回退到第 1 本
      final secondAlbum =
          stores.lib.albums.firstWhere((a) => a.title == '山野茶屋午后');
      await stores.lib.deleteAlbum(secondAlbum.albumId);
      await _pumpFrames(tester, 400);

      expect(stores.lib.albums.length, 1);
      expect(
        find.descendant(of: mainStage, matching: find.text('海边日落相框')),
        findsOneWidget,
      );
      expect(find.text('01/01'), findsOneWidget);

      // 删光最后 1 本 -> 必须安全降级为空分类空白相纸卡，零崩溃
      final lastAlbum = stores.lib.albums.first;
      await stores.lib.deleteAlbum(lastAlbum.albumId);
      await _pumpFrames(tester, 400);

      expect(stores.lib.albums, isEmpty);
      expect(find.byKey(const Key('desk_main_frame_stage')), findsNothing);
      expect(find.text('私人画廊还是空的'), findsOneWidget);
    });
  });

  testWidgets('4. 相册详情页摊开相纸错落流（确定性 -1.2°~+1.2° 微倾 + 点开平稳看图）', (
    tester,
  ) async {
    // 校验确定性角度分布范围与无抖动
    for (var i = 0; i < 40; i++) {
      final a1 = DeskAlbumSpreadSliver.deterministicTiltRadians('photo_$i', i);
      final a2 = DeskAlbumSpreadSliver.deterministicTiltRadians('photo_$i', i);
      expect(a1, equals(a2));
      expect(
        a1.abs(),
        lessThanOrEqualTo(DeskAlbumSpreadSliver.maxTiltRadians + 1e-9),
      );
      expect(
        a1.abs() * 180.0 / math.pi,
        inInclusiveRange(0.25, 1.21),
      );
    }

    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskAlbumSpread', () async {
      final stores = await createDeskStores(albumCount: 1, withCapsule: false);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      final album = stores.lib.albums.first;

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(360, 780),
          textScale: 1.2,
          child: AlbumPage(
            albumId: album.albumId,
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      expect(find.byType(DeskAlbumSpreadSliver), findsOneWidget);
      expect(find.text('桌面相纸描述 0-0'), findsOneWidget);

      // 点开摊开的相纸，平稳放大进入看图页
      await tester.tap(find.byType(Image).at(1));
      await _pumpFrames(tester, 450);
      expect(find.byType(PhotoViewerPage), findsOneWidget);
    });
  });

  testWidgets('5. 五套 GalleryThemePack 在阳光桌面陈列台下无缝切换零异常', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskThemePacks', () async {
      final stores = await createDeskStores(albumCount: 2, withCapsule: false);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      for (final id in GalleryThemeId.values) {
        stores.lib.setGalleryTheme(id);
        await _pumpFrames(tester, 300);
        expect(find.byType(DeskSunlightOverlay), findsOneWidget);
        expect(find.byKey(const Key('desk_main_frame_stage')), findsOneWidget);
      }
    });
  });

  testWidgets('6. 320x568 @1.5x 滚到底部末卡完全露在浮动 Dock 之上可点击，且台历无障碍放大零溢出', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskBottomClearance320', () async {
      final stores = await createDeskStores(albumCount: 2, withCapsule: false);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 校验台历便签卡确实按 1.5x 无障碍缩放渲染（未剥夺缩放）
      final memoCard = find.byKey(const Key('desk_calendar_memo_card'));
      expect(
        MediaQuery.textScalerOf(tester.element(memoCard)).scale(14.0),
        greaterThan(14.0),
      );

      // 滚到 CustomScrollView 最底部，确认末尾「收录下一本专属影集」卡片完全露在 Dock 之上
      final scrollable = find
          .descendant(
            of: find.byType(CustomScrollView).first,
            matching: find.byType(Scrollable),
          )
          .first;
      final scrollState = tester.state<ScrollableState>(scrollable);
      scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
      await _pumpFrames(tester, 200);

      final inlineTile = find.byType(HomeCreateAlbumInlineTile);
      expect(inlineTile.hitTestable(), findsOneWidget);
      final dockRect = tester.getRect(find.byType(HomeFloatingDock));
      final tileRect = tester.getRect(inlineTile);
      expect(
        tileRect.bottom,
        lessThanOrEqualTo(dockRect.top + 1.0),
        reason: '末尾卡片不得被底部浮动 Dock 遮挡',
      );
    });
  });

  testWidgets('7. 抽牌切册不丢第 1 本、外部 createAlbum 自动入框，及详情页长图注完整展示', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskDrawerSyncAndCreate', () async {
      final stores = await createDeskStores(
        albumCount: 3,
        withCapsule: false,
        withMotion: false,
      );
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      final mainStage = find.byKey(const Key('desk_main_frame_stage'));
      final firstTitle = stores.lib.albums[0].title;
      final secondTitle = stores.lib.albums[1].title;
      expect(
        find.descendant(of: mainStage, matching: find.text(firstTitle)),
        findsOneWidget,
      );

      // 抽牌切到第 2 本
      await tester.tap(find.byKey(const Key('desk_album_deck')));
      await _pumpFrames(tester, 450);

      expect(
        find.descendant(of: mainStage, matching: find.text(secondTitle)),
        findsOneWidget,
      );
      // 下方抽屉必须包含第 1 本且不重复展示当前桌立册
      final scrollable = find
          .descendant(
            of: find.byType(CustomScrollView).first,
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text(firstTitle),
        150,
        scrollable: scrollable,
      );
      await _pumpFrames(tester, 180);
      expect(find.text(firstTitle), findsOneWidget);
      expect(find.text(secondTitle), findsOneWidget);

      // 滚回顶部后，外部调用 createAlbum 新建「夜色星空露营」并包含超长 60 字图注
      tester.state<ScrollableState>(scrollable).position.jumpTo(0.0);
      await _pumpFrames(tester, 180);

      const longCaption =
          '夜晚露营时抬头看到满天星斗铺满整个山谷，营地旁的小橘灯在风里轻轻摇晃，我们把热茶端在手里聊到深夜两点依然舍不得睡去';
      final created = stores.lib.createAlbum(
        title: '夜色星空露营',
        category: '旅行',
        isPinned: false,
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'desk_new_p_0',
            assetPath: photoPath,
            timeLabel: '23:40',
            dateLabel: '2026.06.01',
            caption: longCaption,
            aspectHint: 'landscape',
            location: '山顶露营台',
            isLightTone: false,
          ),
        ],
      );
      await _pumpFrames(tester, 420);

      // 中央桌立主相框自动切换为新建的「夜色星空露营」
      expect(
        find.descendant(of: mainStage, matching: find.text('夜色星空露营')),
        findsOneWidget,
      );

      // 点开详情页验证 5 行宽容图注展示
      await tester.tap(find.descendant(of: mainStage, matching: find.text('夜色星空露营')));
      await _pumpFrames(tester, 450);
      expect(find.byType(DeskAlbumSpreadSliver), findsOneWidget);
      final captionText = tester.widget<Text>(find.text(longCaption));
      expect(captionText.maxLines, greaterThanOrEqualTo(4));
      expect(created.albumId, isNotEmpty);
    });
  });

  testWidgets('8. 260ms 内连切 Dock Tab 零重复 GlobalKey + 靠后分类删靠前分类精准校准', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskDockRapidSwitchAndCatDelete', () async {
      final stores = await createDeskStores(albumCount: 2, withCapsule: false);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 1) 260ms 内连点 Dock 切换：相册 -> 照片 -> 相册
      await tester.tap(find.text('照片'));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.text('相册'));
      await _pumpFrames(tester, 420);

      // 2) 停留在靠后分类「纪念日」并长按删除靠前分类「日常」
      await tester.tap(find.text('纪念日'));
      await _pumpFrames(tester, 420);
      expect(
        find.byKey(const PageStorageKey<String>('cat_scroll_纪念日')),
        findsOneWidget,
      );

      await tester.longPress(find.text('日常'));
      await _pumpFrames(tester, 360);
      await tester.tap(find.text('删除此分类'));
      await _pumpFrames(tester, 420);

      // 「纪念日」页码必须准确校准，保持可见且在视口 x=0 位置
      final annivPage = find.byKey(
        const PageStorageKey<String>('cat_scroll_纪念日'),
      );
      expect(annivPage, findsOneWidget);
      expect(tester.getTopLeft(annivPage).dx.abs(), lessThan(5.0));
    });
  });

  testWidgets('9. 0 本相册阳光桌面专属空态：5 主题在 320x568 @1.5x 与 600x960 零溢出且建册按钮直接可命中', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final viewports = <({Size size, double scale})>[
      (size: const Size(320, 568), scale: 1.5),
      (size: const Size(360, 680), scale: 1.3),
      (size: const Size(600, 960), scale: 1.0),
    ];

    for (final vp in viewports) {
      for (final themeId in GalleryThemeId.values) {
        final label =
            'EmptyDesk ${vp.size.width.toInt()}x${vp.size.height.toInt()} '
            '@${vp.scale}x ${themeId.name}';
        await _runZeroError(tester, label, () async {
          tester.view.physicalSize = vp.size;
          tester.view.devicePixelRatio = 1.0;

          final stores = await createDeskStores(
            albumCount: 0,
            withCapsule: false,
            withMotion: false,
          );
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          stores.lib.setGalleryTheme(themeId);

          await tester.pumpWidget(
            _wrapViewport(
              size: vp.size,
              textScale: vp.scale,
              child: HomeShellPage(
                libraryStore: stores.lib,
                interactionStore: stores.mem,
              ),
            ),
          );
          await _pumpFrames(tester, 400);

          // 专属阳光桌面空态核心组件齐全且保留 HomeEmptyCategoryState 兼容锚点
          expect(find.byType(DeskSunlightOverlay), findsOneWidget);
          expect(find.byType(HomeEmptyCategoryState), findsOneWidget);
          expect(find.byKey(const Key('desk_empty_gallery_stage')), findsOneWidget);
          expect(find.byKey(const Key('desk_empty_frame_stage')), findsOneWidget);
          expect(find.byKey(const Key('desk_frame_plinth_base')), findsOneWidget);
          expect(find.text('私人画廊还是空的'), findsOneWidget);

          // 建册按钮在首屏直接可见且可命中（不被底部 Dock 遮挡）
          final ctaFinder = find.text('创建第一本相册');
          expect(ctaFinder.hitTestable(), findsOneWidget, reason: label);
          final dockRect = tester.getRect(find.byType(HomeFloatingDock));
          expect(
            tester.getRect(ctaFinder).bottom,
            lessThanOrEqualTo(dockRect.top + 1.0),
            reason: '$label: 空态建册按钮不得被底部浮动 Dock 遮挡',
          );

          // 滚至底部后，空白相纸叠与活页双孔台历便签完整露在 Dock 之上
          final scrollable = find
              .descendant(
                of: find.byType(CustomScrollView).first,
                matching: find.byType(Scrollable),
              )
              .first;
          final scrollState = tester.state<ScrollableState>(scrollable);
          scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
          await _pumpFrames(tester, 180);

          final printStack = find.byKey(const Key('desk_empty_print_stack'));
          final memoCard = find.byKey(const Key('desk_calendar_memo_card'));
          expect(printStack, findsOneWidget);
          expect(memoCard, findsOneWidget);
          expect(
            tester.getRect(memoCard).bottom,
            lessThanOrEqualTo(dockRect.top + 1.0),
            reason: '$label: 滚到底部后空态台历便签不得被 Dock 遮挡',
          );

          // 验证主题特征标号在空装裱主相框中正确呈现
          if (themeId == GalleryThemeId.eveningCinema) {
            expect(find.text('FILM · 00A'), findsOneWidget);
          }
          if (themeId == GalleryThemeId.porcelain) {
            expect(find.text('FIG.00'), findsOneWidget);
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    }
  });

  testWidgets('10. 5 主题窗光、立体底座、几何圆角联动（含 porcelain 3px 零糊影）与抽牌/详情页验证', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskV71GeometryAndPlinth', () async {
      final stores = await createDeskStores(
        albumCount: 3,
        withCapsule: false,
        withMotion: false,
      );
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      for (final themeId in GalleryThemeId.values) {
        final pack = GalleryThemePack.of(themeId);
        stores.lib.setGalleryTheme(themeId);
        await _pumpFrames(tester, 360);

        expect(find.byType(DeskSunlightOverlay), findsOneWidget);
        expect(find.byKey(const Key('desk_main_frame_stage')), findsOneWidget);
        expect(find.byKey(const Key('desk_frame_plinth_base')), findsOneWidget);

        // 校验右侧活页台历便签卡 AnimatedContainer 精确同步 GalleryThemePack.cardRadius 与零糊影规则
        final memoContainer = tester.widget<AnimatedContainer>(
          find.byKey(const Key('desk_calendar_memo_card')),
        );
        final memoDeco = memoContainer.decoration! as BoxDecoration;
        expect(
          memoDeco.borderRadius,
          BorderRadius.circular(pack.cardRadius),
          reason: '${pack.label} 台历便签圆角应精确同步 ${pack.cardRadius}px',
        );

        final stageContainer = tester.widget<AnimatedContainer>(
          find.byKey(const Key('desk_main_frame_stage')),
        );
        final stageDeco = stageContainer.decoration! as BoxDecoration;
        // 去主框外层重复阴影：外层阶段容器在全 5 套主题均不叠加重复投影，阴影交由 FramedPhotoShell 统一收敛
        expect(stageDeco.boxShadow, isEmpty);

        if (themeId == GalleryThemeId.porcelain) {
          expect(pack.cardRadius, 3.0);
          expect(memoDeco.boxShadow, isEmpty);
          final border = memoDeco.border! as Border;
          expect(border.top.width, 1.0);
        } else {
          expect(memoDeco.boxShadow, isNotEmpty);
        }
      }

      // 在釉白画集主题下测试抽牌切换联动与进入详情页摊开相纸流
      final deckFinder = find.byKey(const Key('desk_album_deck'));
      final mainStage = find.byKey(const Key('desk_main_frame_stage'));
      final expectedNextTitle = stores.lib.albums[1].title;
      await tester.tap(deckFinder);
      await _pumpFrames(tester, 480);
      expect(
        find.descendant(of: mainStage, matching: find.text(expectedNextTitle)),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(of: mainStage, matching: find.text(expectedNextTitle)),
      );
      await _pumpFrames(tester, 450);
      expect(find.byType(DeskAlbumSpreadSliver), findsOneWidget);
      expect(find.text('NO.01'), findsOneWidget);
      // 校验详情页长列表退化为静态 FramedPhotoShell 且 GalleryPhotoCard 抑制重复糊影
      final spreadShell = tester.widget<FramedPhotoShell>(
        find.descendant(
          of: find.byType(DeskAlbumSpreadSliver),
          matching: find.byType(FramedPhotoShell),
        ).first,
      );
      expect(spreadShell.animateThemeTransition, isFalse);
      final spreadPhotoCard = tester.widget<GalleryPhotoCard>(
        find.descendant(
          of: find.byType(DeskAlbumSpreadSliver),
          matching: find.byType(GalleryPhotoCard),
        ).first,
      );
      expect(spreadPhotoCard.suppressShadow, isTrue);
    });
  });

  testWidgets('11. 320x568 @1.5x 有图态：主相框齐宽不缩水、放映回忆首屏稳居 Dock 之上、窗光 0.62x 裁剪且去叠白', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'Desk320CompactFullWidthAndSunlight', () async {
      final stores = await createDeskStores(
        albumCount: 3,
        withCapsule: false,
        withMotion: false,
      );
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 1) 启用 DeskSunlightOverlay 时，SilkShaderCanvas.tyndallIntensity 归零避免浅色三层叠白
      final silk = tester.widget<SilkShaderCanvas>(find.byType(SilkShaderCanvas));
      expect(silk.tyndallIntensity, 0.0);

      // 2) DeskSunlightOverlay 严格裁剪在顶部 0.62 高度，省离屏显存
      final sunlightRect = tester.getRect(find.byType(DeskSunlightOverlay));
      expect(sunlightRect.top, closeTo(0.0, 1.0));
      expect(sunlightRect.height, closeTo(568 * 0.62, 2.0));

      // 3) 320x568 紧凑高度下主相框与下方双小物齐宽（不再出现 38px 缩水跳变）
      final mainStageRect = tester.getRect(
        find.byKey(const Key('desk_main_frame_stage')),
      );
      final deckRect = tester.getRect(find.byKey(const Key('desk_album_deck')));
      final memoRect = tester.getRect(
        find.byKey(const Key('desk_calendar_memo_card')),
      );
      expect(mainStageRect.left, closeTo(deckRect.left, 1.5));
      expect(mainStageRect.right, closeTo(memoRect.right, 1.5));

      // 4) 放映回忆按钮稳居 568px 首屏且位于浮动 Dock 之上直接可命中
      final playBtn = find.bySemanticsLabel('放映回忆');
      final dockRect = tester.getRect(find.byType(HomeFloatingDock));
      expect(playBtn.hitTestable(), findsOneWidget);
      expect(tester.getRect(playBtn).bottom, lessThanOrEqualTo(dockRect.top + 1.0));
    });
  });

  testWidgets('12. 空态真实建册/空白相纸叠/台历交互闭环 + teaHerb/porcelain 长按分类与跨多格跳页', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'DeskEmptyActionsAndMultiCategoryJump', () async {
      final stores = await createDeskStores(
        albumCount: 0,
        withCapsule: false,
        withMotion: false,
      );
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 1) 空态真实点击「创建第一本相册」弹出新建相册抽屉
      await tester.tap(find.text('创建第一本相册'));
      await _pumpFrames(tester, 400);
      expect(find.text('新建专属相册'), findsOneWidget);
      Navigator.of(tester.element(find.text('新建专属相册'))).pop();
      await _pumpFrames(tester, 350);
      expect(find.text('新建专属相册'), findsNothing);

      // 2) 空态真实点击左下空白相纸叠同样可直达新建相册抽屉
      await tester.tap(find.byKey(const Key('desk_empty_print_stack')));
      await _pumpFrames(tester, 400);
      expect(find.text('新建专属相册'), findsOneWidget);
      Navigator.of(tester.element(find.text('新建专属相册'))).pop();
      await _pumpFrames(tester, 350);

      // 3) 空态真实点击右下活页双孔台历便签卡可打开双人档案与纪念日弹窗
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('desk_calendar_memo_card')),
          matching: find.text('相伴 '),
        ),
      );
      await _pumpFrames(tester, 400);
      expect(find.text('双人档案与纪念日'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await _pumpFrames(tester, 350);
      expect(find.text('双人档案与纪念日'), findsNothing);

      // 4) 在 teaHerb 与 porcelain 主题下验证长按分类菜单与跨多格精准跳页
      for (final themeId in const <GalleryThemeId>[
        GalleryThemeId.teaHerb,
        GalleryThemeId.porcelain,
      ]) {
        stores.lib.setGalleryTheme(themeId);
        await _pumpFrames(tester, 350);

        // 先回到「全部」，再直接跨多格跳至「纪念日」
        await tester.tap(find.text('全部'));
        await _pumpFrames(tester, 450);
        await tester.tap(find.text('纪念日'));
        await _pumpFrames(tester, 520);
        final annivPage = find.byKey(
          const PageStorageKey<String>('cat_scroll_纪念日'),
        );
        expect(annivPage, findsOneWidget);
        expect(tester.getTopLeft(annivPage).dx.abs(), lessThan(5.0));

        // 长按分类「日常」呼出分类管理菜单并安全关闭
        await tester.longPress(find.text('日常'));
        await _pumpFrames(tester, 360);
        expect(find.text('管理分类 · 日常'), findsOneWidget);
        Navigator.of(tester.element(find.text('管理分类 · 日常'))).pop();
        await _pumpFrames(tester, 300);
        expect(find.text('管理分类 · 日常'), findsNothing);
      }
    });
  });
}
