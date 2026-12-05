import 'dart:io';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home/home_floating_dock.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/moments_theater_hub_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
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
const MethodChannel _localGalleryChannel = MethodChannel(
  'couple_photo_prototype/local_gallery',
);
const MethodChannel _ritualsWidgetChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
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
  final prev = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body();
  } finally {
    FlutterError.onError = prev;
  }
  final uncaught = tester.takeException();
  expect(
    errors,
    isEmpty,
    reason: '$label 捕获到 FlutterError:\n${errors.join('\n---\n')}',
  );
  expect(uncaught, isNull, reason: '$label 发生未捕获异常: $uncaught');
}

Widget _wrapViewport({
  required Size size,
  required double textScale,
  required Widget child,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      textScaler: TextScaler.linear(textScale),
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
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
  late String importedPhotoPath;
  late Map<String, String> memoryFiles;
  late List<MethodCall> widgetCalls;
  late Map<String, Object?>? nextDeepLink;
  late List<String> importedUrisReceived;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v80_m1_moments_dock_test_');
    photoPath = await writeTempTestPhoto(tempDir);
    final importedFile = File('${tempDir.path}${Platform.pathSeparator}imported_v80_1.png');
    await File(photoPath).copy(importedFile.path);
    importedPhotoPath = importedFile.path;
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
    memoryFiles = <String, String>{};
    widgetCalls = <MethodCall>[];
    nextDeepLink = null;
    importedUrisReceived = <String>[];

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final file = (args?['fileName'] as String?) ?? 'default';
      if (call.method == 'read') return memoryFiles[file];
      if (call.method == 'readDetailed') {
        if (!memoryFiles.containsKey(file)) {
          return <String, Object?>{'ok': true, 'exists': false};
        }
        return <String, Object?>{
          'ok': true,
          'exists': true,
          'content': memoryFiles[file],
        };
      }
      if (call.method == 'write') {
        memoryFiles[file] = args!['content'] as String;
        return true;
      }
      if (call.method == 'writeDetailed') {
        memoryFiles[file] = args!['content'] as String;
        return <String, Object?>{'ok': true};
      }
      return null;
    });

    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);

    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (call) async {
      widgetCalls.add(call);
      if (call.method == 'consumePendingDeepLink') {
        final link = nextDeepLink;
        nextDeepLink = null;
        return link;
      }
      if (call.method == 'requestPinWidget') {
        return <String, Object?>{'supported': true, 'requested': true};
      }
      if (call.method == 'requestNotificationPermission') {
        return true;
      }
      return true;
    });

    messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
      switch (call.method) {
        case 'checkPermission':
        case 'requestPermission':
          return <String, Object?>{'status': 'granted'};
        case 'listBuckets':
          return <String, Object?>{
            'buckets': <Map<String, Object?>>[
              <String, Object?>{
                'id': '__all__',
                'name': '全部照片',
                'count': 2,
                'coverId': 'media_1',
              },
              <String, Object?>{
                'id': 'bucket_wechat',
                'name': '微信',
                'count': 1,
                'coverId': 'media_1',
              },
            ],
          };
        case 'listMedia':
          return <String, Object?>{
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'media_1',
                'uri': 'content://media/external/images/media/101',
                'displayName': 'sunset_live.jpg',
                'mimeType': 'image/jpeg',
                'width': 1200,
                'height': 1600,
                'dateModifiedSec': 1779200000,
                'dateTakenMs': 1779200000000,
                'sizeBytes': 123456,
                'quickMediaKind': 'motion_photo',
              },
            ],
            'hasMore': false,
          };
        case 'loadThumbnail':
          return File(photoPath).readAsBytesSync();
        case 'probeAnimatedBatch':
          return <String, Object?>{
            'kinds': <String, String>{'media_1': 'motion_photo'},
          };
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      switch (call.method) {
        case 'listPendingImports':
          return const <Object?>[];
        case 'importUrisDetailed':
          final args = call.arguments as Map<dynamic, dynamic>;
          final uris = (args['uris'] as List<dynamic>).cast<String>();
          importedUrisReceived.addAll(uris);
          return <String, Object?>{
            'operationId': 'op_v80_1',
            'status': 'success',
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'index': 0,
                'record': <String, Object?>{
                  'path': importedPhotoPath,
                  'width': 1200,
                  'height': 1600,
                  'aspectHint': 'portrait',
                  'dateLabel': '2026.05.20',
                  'timeLabel': '18:30',
                  'mediaType': 'still',
                },
              },
            ],
          };
        case 'acknowledgeImport':
        case 'deletePhotoFile':
          return true;
        case 'pickAudio':
          return <String, Object?>{
            'status': 'success',
            'path': '/private/user_audio/moments_bgm.mp3',
            'title': '午后微风',
          };
        default:
          return null;
      }
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    for (final ch in <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _mediaChannel,
      _localGalleryChannel,
      _ritualsWidgetChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
  });

  Future<({AlbumLibraryStore lib, MemoryInteractionStore mem, RitualsStore rit})>
  createStores() async {
    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    final rit = RitualsStore();
    await lib.load();
    await mem.load();
    await rit.load();

    final now = DateTime.now();
    final todayStr =
        '${now.year.toString().padLeft(4, '0')}.'
        '${now.month.toString().padLeft(2, '0')}.'
        '${now.day.toString().padLeft(2, '0')}';

    lib.updateCoupleProfile(
      coupleLabel: '小满 & 阿泽',
      anniversaryDate: todayStr,
      signature: '与你同框的每一天',
    );
    lib.createAlbum(
      title: '海边日落相框',
      subtitle: '潮汐与风',
      date: todayStr,
      category: '旅行',
      isPinned: true,
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_today_1',
          assetPath: photoPath,
          timeLabel: '16:20',
          dateLabel: todayStr,
          caption: '今天的夕阳格外温柔',
          aspectHint: 'landscape',
          location: '南澳海边',
          initialHearts: 3,
        ),
        PhotoItem(
          id: 'p_today_2',
          assetPath: photoPath,
          timeLabel: '17:05',
          dateLabel: todayStr,
          caption: '海边晚风与汽水',
          aspectHint: 'portrait',
          location: '灯塔步道',
          initialHearts: 2,
        ),
      ],
    );
    lib.createAlbum(
      title: '山野茶屋午后',
      subtitle: '青瓷茶盏与阳光',
      date: '2026.04.10',
      category: '日常',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_tea_1',
          assetPath: photoPath,
          timeLabel: '14:15',
          dateLabel: '2026.04.10',
          caption: '窗外竹林沙沙作响',
          aspectHint: 'portrait',
          location: '莫干山',
          initialHearts: 1,
        ),
      ],
    );
    lib.clearRecentlyAddedMarkers();
    return (lib: lib, mem: mem, rit: rit);
  }

  testWidgets('1. 首页卡片彻底无 ▶ 按钮，相册页无顶栏播片钮与页脚剧场大卡，更多菜单保留放映与配乐', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'HomeAndAlbumDeclutter', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            ritualsStore: stores.rit,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 首页主相框与抽屉横卡均无深色大圆 ▶ 播放按钮
      expect(find.bySemanticsLabel('放映回忆'), findsNothing);
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);

      // 整卡点击仍可正常进入相册详情页
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('desk_main_frame_stage')),
          matching: find.text('海边日落相框'),
        ),
      );
      await _pumpFrames(tester, 450);
      expect(find.byType(AlbumPage), findsOneWidget);

      // 相册页撤掉顶栏/封面「播放回忆」大圆钮和底部「开启双模式回忆剧场」大卡片
      expect(find.bySemanticsLabel('播放回忆'), findsNothing);
      expect(find.text('开启双模式回忆剧场'), findsNothing);

      // 右上角「更多」菜单保留「剧场配乐」与「放映这本相册」并可进入剧场
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('album_more_bgm_tile')), findsOneWidget);
      expect(find.byKey(const Key('album_more_play_tile')), findsOneWidget);
      expect(find.text('放映这本相册'), findsOneWidget);

      await tester.tap(find.byKey(const Key('album_more_play_tile')));
      await _pumpFrames(tester, 500);
      expect(find.byType(MemoryPlayerPage), findsOneWidget);
    });
  });

  testWidgets('2. 320dp 窄屏 + 1.3x 大字体下 3 Tab Dock 零溢出且非激活 Tab 隐藏文字但保留语义标签', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'Narrow320Dock', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.3,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            ritualsStore: stores.rit,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      final dockFinder = find.byType(HomeFloatingDock);
      expect(dockFinder, findsOneWidget);

      // 320dp 窄屏下仅激活态「相册」显示文字，非激活「照片」「拾光」隐藏文字以防溢出
      expect(
        find.descendant(of: dockFinder, matching: find.text('相册')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dockFinder, matching: find.text('照片')),
        findsNothing,
      );
      expect(
        find.descendant(of: dockFinder, matching: find.text('拾光')),
        findsNothing,
      );
      // 但三项均保留完整 Semantics 标签且可直接点击切换
      expect(find.bySemanticsLabel('照片'), findsOneWidget);
      expect(find.bySemanticsLabel('拾光'), findsOneWidget);

      await tester.tap(find.byKey(const Key('dock_tab_moments')));
      await _pumpFrames(tester, 420);
      expect(find.byType(HomeMomentsTab), findsOneWidget);
      expect(
        find.descendant(of: dockFinder, matching: find.text('拾光')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dockFinder, matching: find.text('相册')),
        findsNothing,
      );
    });
  });

  testWidgets('3. 「拾光」Tab 杂志分层、恋爱手账月历交互、拾光放映室与配乐配置全闭环', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'MomentsTabAndTheaterHub', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            ritualsStore: stores.rit,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 切换至「拾光」Tab（默认进入方案 C 单行周日历，一屏全览且零黑底 +N 药丸）
      await tester.tap(find.byKey(const Key('dock_tab_moments')));
      await _pumpFrames(tester, 420);
      expect(find.byKey(const Key('moments_calendar_card')), findsOneWidget);
      expect(find.byKey(const Key('moments_calendar_week_grid')), findsOneWidget);
      expect(find.byKey(const Key('moments_calendar_month_grid')), findsNothing);

      // 方案 B：今天有 2 张照片，不再出现黑底 +1 药丸，改为右上角 4.5dp 迷你温润白点
      final now = DateTime.now();
      final todayKey =
          '${now.year.toString().padLeft(4, '0')}.'
          '${now.month.toString().padLeft(2, '0')}.'
          '${now.day.toString().padLeft(2, '0')}';
      expect(find.text('+1'), findsNothing);
      expect(
        find.byKey(ValueKey<String>('moments_day_multi_dot_$todayKey')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('moments_selected_day_strip')), findsOneWidget);
      expect(find.byKey(const Key('moments_play_day_btn')), findsOneWidget);

      // 方案 C：点顶部月刊号展开完整月视图，再点底部微拉手收起回周日历
      await tester.tap(find.byKey(const Key('moments_calendar_expand_toggle')));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('moments_calendar_month_grid')), findsOneWidget);
      expect(find.byKey(const Key('moments_calendar_week_grid')), findsNothing);

      // 月视图翻月与「今」快速回跳
      await tester.tap(find.byKey(const Key('moments_calendar_prev_month')));
      await _pumpFrames(tester, 240);
      await tester.tap(find.byKey(const Key('moments_calendar_today_btn')));
      await _pumpFrames(tester, 240);

      // 点底部极细拉手收起月视图回周日历，再测翻周
      await tester.tap(find.byKey(const Key('moments_calendar_drawer_handle')));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('moments_calendar_week_grid')), findsOneWidget);
      await tester.tap(find.byKey(const Key('moments_calendar_prev_month')));
      await _pumpFrames(tester, 200);
      await tester.tap(find.byKey(const Key('moments_calendar_today_btn')));
      await _pumpFrames(tester, 200);

      // 切换「有照」筛选不报错
      await tester.tap(
        find.byKey(const Key('moments_calendar_only_photos_toggle')),
      );
      await _pumpFrames(tester, 240);
      await tester.tap(
        find.byKey(const Key('moments_calendar_only_photos_toggle')),
      );
      await _pumpFrames(tester, 240);

      // 点胶片横带第一张照进入 PhotoViewerPage，再返回
      await tester.tap(find.byKey(const ValueKey<String>('moments_day_strip_photo_p_today_1')));
      await _pumpFrames(tester, 450);
      expect(find.byType(PhotoViewerPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(PhotoViewerPage))).pop();
      await _pumpFrames(tester, 400);
      expect(find.byType(PhotoViewerPage), findsNothing);

      // 点「放映这一天」进入 MemoryPlayerPage，再返回
      await tester.tap(find.byKey(const Key('moments_play_day_btn')));
      await _pumpFrames(tester, 450);
      expect(find.byType(MemoryPlayerPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(MemoryPlayerPage))).pop();
      await _pumpFrames(tester, 400);

      // 滚动检查中部 2×2 四宫格与底部小组件入口条
      final scrollable = find
          .descendant(
            of: find.byKey(const Key('home_moments_tab')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const Key('moments_widget_studio_entry')),
        140,
        scrollable: scrollable,
      );
      await _pumpFrames(tester, 240);

      expect(find.byKey(const Key('moments_card_bucket_list')), findsOneWidget);
      expect(find.byKey(const Key('moments_card_footprint')), findsOneWidget);
      expect(find.byKey(const Key('moments_card_capsule')), findsOneWidget);
      expect(find.byKey(const Key('moments_card_theater')), findsOneWidget);
      expect(find.byKey(const Key('moments_widget_studio_entry')), findsOneWidget);

      // 点击「拾光放映室」进入独立二级页 MomentsTheaterHubPage
      await tester.tap(find.byKey(const Key('moments_card_theater')));
      await _pumpFrames(tester, 450);
      expect(find.byType(MomentsTheaterHubPage), findsOneWidget);

      // 为第一本相册配置剧场配乐
      final firstAlbum = stores.lib.albums.first;
      await tester.tap(
        find.byKey(ValueKey<String>('theater_album_bgm_${firstAlbum.albumId}')),
      );
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('theater_hub_bgm_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('theater_hub_bgm_pick_btn')));
      await _pumpFrames(tester, 350);
      expect(stores.lib.albumById(firstAlbum.albumId)!.bgmTitle, '午后微风');

      // 点击「心动精选」开启 MemoryPlayerPage
      await tester.tap(find.byKey(const Key('theater_hub_hearts_card')));
      await _pumpFrames(tester, 450);
      expect(find.byType(MemoryPlayerPage), findsOneWidget);
    });
  });

  testWidgets('4. 底部 (+) 极速导图流：首项直达全分类选图器 0 套娃弹窗，选图后一步落库', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'PlusFastImportFlow', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      final initialCount = stores.lib.albums.first.photos.length;

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(390, 844),
          textScale: 1.0,
          child: HomeShellPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            ritualsStore: stores.rit,
          ),
        ),
      );
      await _pumpFrames(tester, 400);

      // 第 1 步：点底部 (+) -> 首项「从相册导入照片」
      await tester.tap(find.byKey(const Key('dock_plus_btn')));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('home_plus_creation_sheet')), findsOneWidget);
      expect(find.byKey(const Key('plus_action_import_photos')), findsOneWidget);
      expect(find.text('从相册导入照片'), findsOneWidget);

      await tester.tap(find.byKey(const Key('plus_action_import_photos')));
      await _pumpFrames(tester, 500);

      // 1 步直达内置全分类选图器，绝不出现「收录新照片」二次套娃弹窗
      expect(find.byType(LocalMediaPickerPage), findsOneWidget);
      expect(find.text('收录新照片'), findsNothing);

      // 第 2 步：勾选网格中第一张图并点「导入(1)」，一步归类落库当前相册
      await tester.tap(find.byKey(const ValueKey<String>('local_picker_tile_media_1')));
      await _pumpFrames(tester, 200);
      await tester.tap(find.byKey(const Key('local_picker_import_btn')));
      await _pumpFrames(tester, 500);

      expect(find.byType(LocalMediaPickerPage), findsNothing);
      expect(
        importedUrisReceived,
        contains('content://media/external/images/media/101'),
      );
      expect(stores.lib.albums.first.photos.length, initialCount + 1);
    });
  });

  testWidgets('5. 设置页新增「桌面杂志小组件」入口 & 消费桌面小组件深链直达拾光 Tab', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'SettingsWidgetAndDeepLink', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      // 1) 模拟冷启动带有 tab=moments 深链，启动后自动路由到「拾光」Tab
      nextDeepLink = <String, Object?>{'tab': 'moments'};
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(390, 844)),
          child: CouplePhotoApp(
            libraryStoreOverride: stores.lib,
            ritualsStoreOverride: stores.rit,
            skipIntro: true,
          ),
        ),
      );
      await _pumpFrames(tester, 550);
      expect(find.byType(HomeMomentsTab), findsOneWidget);

      // 2) 验证画廊设置面板存在「桌面杂志小组件」入口行
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: stores.lib.galleryTheme,
        ambientTintEnabled: false,
      );
      var widgetStudioTriggered = false;
      final hostCtx = tester.element(find.byType(HomeShellPage));
      showGallerySettingsSheet(
        hostCtx,
        libraryStore: stores.lib,
        interactionStore: stores.mem,
        theme: theme,
        ritualsStore: stores.rit,
        onOpenWidgetStudio: () => widgetStudioTriggered = true,
      );
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('settings_widget_studio_tile')), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings_widget_studio_tile')));
      await _pumpFrames(tester, 300);
      expect(widgetStudioTriggered, isTrue);
    });
  });

  testWidgets('6. 红队对抗：脏时间戳/非法日期/畸形深链/320dp@1.5x 拾光与放映室零崩溃零溢出', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'RedteamMomentsAndTheater320', () async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      final rit = RitualsStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(rit.dispose);
      await lib.load();
      await mem.load();
      await rit.load();

      lib.updateCoupleProfile(
        coupleLabel: '星辰小满与海风阿泽的超级漫长情侣档案名测试',
        anniversaryDate: '2024.02.29',
        signature: '对抗压测签名',
      );
      lib.createAlbum(
        title: '极端脏日期与时间戳对抗测试相册标题非常非常长',
        subtitle: '边界压测',
        date: '2026.02.31', // 非法日期应被安全忽略不漂移崩溃
        category: '旅行',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'p_dirty_ts',
            assetPath: photoPath,
            timeLabel: '99:99',
            dateLabel: '2026.02.31',
            caption: '越界时间戳测试',
            aspectHint: 'portrait',
            createdAtMs: 99999999999999999, // 远超 DateTime 上限
          ),
        ],
      );

      // 注入畸形非 String 深链 extra，不应抛 TypeError
      nextDeepLink = <String, Object?>{
        'tab': 12345,
        'albumId': true,
        'photoId': <String>['bad'],
      };

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: HomeShellPage(
            libraryStore: lib,
            interactionStore: mem,
            ritualsStore: rit,
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      // 切换到「拾光」Tab：320x568 @1.5x + 越界时间戳 + 非法日期 零红屏零溢出
      await tester.tap(find.byKey(const Key('dock_tab_moments')));
      await _pumpFrames(tester, 420);
      expect(find.byType(HomeMomentsTab), findsOneWidget);

      // 滚动并进入「拾光放映室」：320x568 @1.5x 零溢出零崩溃
      final scrollable = find
          .descendant(
            of: find.byKey(const Key('home_moments_tab')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const Key('moments_card_theater')),
        120,
        scrollable: scrollable,
      );
      await _pumpFrames(tester, 240);
      await tester.tap(find.byKey(const Key('moments_card_theater')));
      await _pumpFrames(tester, 450);
      expect(find.byType(MomentsTheaterHubPage), findsOneWidget);
    });
  });
}
